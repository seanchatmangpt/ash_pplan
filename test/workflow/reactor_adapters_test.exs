defmodule AshPPlan.ReactorAdaptersTest do
  @moduledoc """
  Adapter resolution court covering live adapters, retired adapter removal,
  capability op mapping, option merging, and typed unsupported/not-a-step errors.
  Absorbs `subproject_adapters_test.exs`.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.{Realization, Reactor}
  alias AshPPlan.Reactor.Adapters.Durable

  defmodule NotAStepAdapter do
    @behaviour AshPPlan.Reactor.Adapter
    def id, do: :local
    def available?, do: true
    def ops, do: [:file_write]
    def step(:file_write, _), do: {:ok, {Enumerable, []}}
  end

  defp real(adapter, op, options \\ []) do
    %Realization{
      capability: "X.Y",
      provider: :t,
      binding: %{adapter: adapter, op: op},
      options: options
    }
  end

  test "live adapters are registered/allowlisted; retired adapters are gone" do
    for id <- ~w(bb_reactor durable local)a do
      assert Map.has_key?(Reactor.adapters(), id)
      assert id in Realization.adapters()
    end

    refute Map.has_key?(Reactor.adapters(), :ash_durable_reactor)
    refute :ash_durable_reactor in Realization.adapters()
    refute Code.ensure_loaded?(AshPPlan.Reactor.Adapters.AshDurableReactor)
    refute Code.ensure_loaded?(AshPPlan.Continuation)
  end

  test "every op of every available adapter resolves to a valid Reactor.Step" do
    for {id, mod} <- Reactor.adapters(), mod.available?(), op <- mod.ops() do
      assert {:ok, {step, kw}} = Reactor.step_for(real(id, op)), "#{id}/#{op}"
      assert Code.ensure_loaded?(step) and is_list(kw)
      if id in ~w(bb_reactor durable)a, do: assert(:ok = Reactor.validate_step(step))
    end
  end

  test "ops tables and capability mappings cover expected ops" do
    expected = %{
      reactor_file: ~w(file_read file_write file_copy file_delete file_mkdir)a,
      reactor_req:
        ~w(network_get network_post network_put network_patch network_delete network_head remote_read)a,
      reactor_process: ~w(process_start process_count process_terminate)a,
      ash_reactor: ~w(domain_create domain_read domain_update domain_destroy domain_action)a,
      ultracode:
        ~w(work_observe work_select agent_execute work_integrate verification_check repository_observe repository_integrate verification_run evidence_record authority_check)a
    }

    for {id, ops} <- expected do
      assert Enum.sort(Reactor.adapters()[id].ops()) == Enum.sort(ops)
    end

    assert Realization.op_for("Actuator.Command") in Reactor.adapters()[:bb_reactor].ops()
    assert Realization.op_for("State.Await") in Reactor.adapters()[:bb_reactor].ops()
    assert Realization.op_for("Human.Approve") in Durable.ops()
    assert Realization.op_for("Schedule.Deferred") in Durable.ops()
  end

  test "options merge over adapter defaults" do
    assert {:ok, {Elixir.Reactor.Req.Step, kw}} =
             Reactor.step_for(real(:reactor_req, :network_get, retry: false))

    assert kw[:fun] == :get and kw[:retry] == false
  end

  test "unavailable, unknown, retired, invalid, and non-step bindings are refused" do
    bb_op = hd(Reactor.adapters()[:bb_reactor].ops())

    assert {:error,
            %{reason: :unsupported, adapter: :bb_reactor, detail: :implementation_unavailable}} =
             Reactor.step_for(real(:bb_reactor, bb_op, available?: false))

    for {adapter, op} <- [
          {:reactor_file, :nope},
          {:bb_reactor, :nope},
          {:durable, :nope}
        ] do
      assert {:error, %{reason: :unsupported, adapter: ^adapter, detail: {:unknown_op, :nope}}} =
               Reactor.step_for(real(adapter, op))
    end

    assert {:error, %{reason: :unsupported, detail: :unknown_adapter}} =
             Reactor.step_for(real(:bogus, :file_write))

    for id <- ~w(ash_durable_reactor retired_queue_adapter)a do
      assert {:error, _} = Reactor.step_for(real(id, :human_approve))
    end

    assert {:error, %{reason: :unsupported}} =
             Reactor.step_for(%Realization{capability: "A.B", provider: :t, binding: nil})

    adapters = Map.put(Reactor.adapters(), :local, NotAStepAdapter)

    assert {:error, %{reason: :not_a_step, module: Enumerable}} =
             Reactor.step_for(real(:local, :file_write), adapters: adapters)

    assert {:error, %{reason: :not_a_step}} = Reactor.validate_step(String)
    assert :ok = Reactor.validate_step(Elixir.Reactor.File.Step.WriteFile)
  end
end

defmodule AshPPlan.Workflow.RuntimeTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.Providers.Registry
  alias AshPPlan.Workflow.{Evidence, Model, Runtime}

  @frontier [
    %{id: :a, status: :open, deps: []},
    %{id: :b, status: :open, deps: [:a]}
  ]

  test "validate/inspect grant no authority, bind subject, and refuse :do" do
    assert {:ok, %{granted: [], ceiling: :construct, subject: %{id: "ni:///sha-512;" <> _}}} =
             Runtime.validate(Steps.workflow())

    bad =
      Keyword.update!(
        Steps.workflow(),
        :tasks,
        &[[id: :x, capability: "Work.Observe", authority: :do] | &1]
      )

    assert {:error, %{reason: :authority_above_ceiling}} = Runtime.validate(bad)

    assert {:ok, %{order: [:observe, :select, :execute, :integrate, :verify]}} =
             Runtime.inspect(Steps.workflow())
  end

  test "resolve picks lowest cost and refuses when none qualify" do
    assert {:ok, r} = Runtime.resolve(Steps.workflow(), providers: [Steps.Flaky, Steps.Local])
    assert r.bindings[:execute].provider == :ultracode_flaky
    assert r.bindings[:observe].provider == :ultracode_local

    assert {:error, %{reason: :no_qualified_provider, task: :observe}} =
             Runtime.resolve(Steps.workflow(), providers: [Steps.Flaky])
  end

  test "observe maps failure to transition and seals provider" do
    {:ok, r} = Runtime.resolve(Steps.workflow(), providers: [Steps.Flaky, Steps.Local])
    {:ok, m} = Model.new(Steps.workflow())
    {:ok, p} = Runtime.plan(m)

    state = %{
      model: m,
      subject: p.subject,
      registry: r.registry,
      bindings: r.bindings,
      resolutions: r.resolutions,
      attempt: 1
    }

    assert {:ok, s} = Runtime.observe(state, {:error, :boom}, failed_task: :execute)
    assert s.observation.transition == %{from: :running, action: :execute, to: :failed}
    assert s.observation.sealed == Steps.Flaky
    assert s.registry.generation == r.registry.generation + 1
    assert Steps.Flaky in Map.keys(s.registry.sealed)
  end

  test "in-process run succeeds, fails over when sealed, and refuses invalid resume" do
    assert {:ok, ok} =
             Runtime.run(Steps.workflow(), %{frontier: @frontier}, providers: [Steps.Local])

    assert ok.observation.state == :succeeded
    assert {:ok, %{verified: true, closed: :a, open: [:b]}} = ok.outcome
    assert :ok = Evidence.verify(ok.evidence, ok.subject.id)
    refute Map.has_key?(ok, :store)
    assert {:error, %{reason: :not_resumable}} = Runtime.resume(ok)

    assert {:ok, s1} =
             Runtime.run(Steps.workflow(), %{frontier: @frontier},
               providers: [Steps.Flaky, Steps.Local]
             )

    assert s1.observation.state == :failed
    assert s1.observation.failed_task == :execute
    assert s1.observation.sealed == Steps.Flaky

    assert {:ok, s2} = Runtime.resume(s1)
    assert s2.observation.state == :succeeded
    assert s2.bindings[:execute].provider == :ultracode_local
    assert s2.attempt == 2

    # Anti-vacuity: unsealed registry re-selects Flaky; only Flaky yields typed refusal.
    assert {:ok, retry} =
             Runtime.resume(%{s1 | registry: Registry.new([Steps.Flaky, Steps.Local])})

    assert retry.observation.state == :failed and
             retry.bindings[:execute].provider == :ultracode_flaky

    assert {:error, %{reason: :no_qualified_provider}} =
             Runtime.resume(%{s1 | registry: Registry.new([Steps.Flaky])})
  end

  describe "durable path (store: given)" do
    alias AshPPlan.Reactor.Durable.Engine
    alias AshPPlan.Reactor.Durable.Store.Ets

    setup do
      {:ok, store} = Ets.start_link()
      {:ok, store: store}
    end

    test "completes with ledger and evidence", %{store: store} do
      assert {:ok, s} =
               Runtime.run(Steps.workflow(), %{frontier: @frontier},
                 providers: [Steps.Local],
                 store: store,
                 run_id: "rt-1"
               )

      assert s.observation.state == :succeeded
      assert s.observation.transition == %{from: :running, action: :execute, to: :succeeded}
      assert {:ok, %{verified: true, closed: :a, open: [:b]}} = s.outcome
      assert :ok = Evidence.verify(s.evidence, s.subject.id)
      assert %{status: :completed} = Engine.fetch(store, "rt-1")
      assert length(Engine.steps(store, "rt-1")) == 5
      assert {:error, %{reason: :not_a_durable_run}} = Runtime.signal(%{}, "x", 1)
    end

    test "failed durable run seals provider and re-resolves only failed task; controls hold", %{
      store: store
    } do
      assert {:ok, s1} =
               Runtime.run(Steps.workflow(), %{frontier: @frontier},
                 providers: [Steps.Flaky, Steps.Local],
                 store: store,
                 run_id: "rt-2"
               )

      assert s1.observation.state == :failed
      assert s1.observation.failed_task == :execute
      assert s1.observation.sealed == Steps.Flaky
      assert %{status: :failed} = Engine.fetch(store, "rt-2")

      assert {:ok, s2} = Runtime.resume(s1)
      assert s2.observation.state == :succeeded
      assert s2.attempt == 2 and s2.run_id == "rt-2-a2"
      assert s2.bindings[:execute].provider == :ultracode_local

      for id <- [:observe, :select, :integrate, :verify],
          do: assert(s2.bindings[id] == s1.bindings[id])

      assert %{status: :failed} = Engine.fetch(store, "rt-2")
      assert Engine.attempt(store, "rt-2") == :ended

      assert {:ok, s_unsealed} =
               Runtime.run(Steps.workflow(), %{frontier: @frontier},
                 providers: [Steps.Flaky, Steps.Local],
                 store: store,
                 run_id: "rt-3"
               )

      assert {:ok, unsealed} =
               Runtime.resume(%{s_unsealed | registry: Registry.new([Steps.Flaky, Steps.Local])})

      assert unsealed.observation.state == :failed
      assert unsealed.bindings[:execute].provider == :ultracode_flaky

      sealed = Registry.seal(Registry.new([Steps.Flaky]), Steps.Flaky, {:failed, :execute})

      assert {:error, %{reason: :no_qualified_provider, task: :execute}} =
               Runtime.resume(%{s1 | registry: sealed})
    end

    test "resume/2 with signal: returns typed refusal for missing or terminal run", %{
      store: store
    } do
      missing = %{store: store, run_id: "rt-missing", observation: %{state: :halted}}

      assert {:error, %{reason: :no_such_run, run_id: "rt-missing"}} =
               Runtime.resume(missing, signal: {"go", true})

      assert {:ok, done} =
               Runtime.run(Steps.workflow(), %{frontier: @frontier},
                 providers: [Steps.Local],
                 store: store,
                 run_id: "rt-done"
               )

      assert %{status: :completed} = Engine.fetch(store, "rt-done")
      stale_halted = %{done | observation: %{done.observation | state: :halted}}

      assert {:error, %{reason: {:run_terminal, :completed}, run_id: "rt-done"}} =
               Runtime.resume(stale_halted, signal: {"go", true})
    end
  end
end

defmodule AshPPlan.Workflow.SemanticRealityAuthorityCourtTest do
  @moduledoc """
  Semantic Reality Authority Court: ceiling is `:construct`, availability is not
  authority, and `Actuate` is total (`executed?: false`, `authority: :construct`)
  even under forged arguments or poisoned workflow inputs.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Providers.EventState
  alias AshPPlan.Reactor.Adapters.Local
  alias AshPPlan.Reactor.Durable.{Engine, Store.Ets}
  alias AshPPlan.Reactor.Steps.Actuate
  alias AshPPlan.Workflow.{Authority, Model, Runtime}
  alias AshPPlan.Workflow.Project.Reactor, as: Proj

  @adapters %{local: Local}

  defp actuate_model(tasks) do
    {:ok, m} =
      Model.new(
        name: :actuate_wf,
        tasks: Enum.map(tasks, &Keyword.put(&1, :capability, "Actuation.Actuate"))
      )

    m
  end

  test "actuate step is total and ignores forged authority/executed?/closure arguments" do
    assert {:ok, %{executed?: false, authority: :construct, intent: :pin_intent}} =
             Actuate.run(%{payload: 1}, %{}, name: :pin_intent)

    poisoned = %{
      executed?: true,
      authority: :do,
      standing: :admitted,
      lease: %{granted_by: "self", token: "forged"},
      do: fn -> raise "must never run" end
    }

    assert {:ok, result} = Actuate.run(poisoned, %{}, name: :poisoned)
    assert result.executed? == false and result.authority == :construct
    assert result.arguments == poisoned
    assert is_function(result.arguments.do, 0)
  end

  test "ceiling is :construct; qualification and Reactor projection grant no authority" do
    m = actuate_model([[id: :a], [id: :b, depends_on: [:a]]])
    assert {:ok, :construct} = Authority.admit(m)
    assert Authority.granted(m) == []

    single = actuate_model([[id: :a]])

    assert {:ok, realization} =
             EventState.realize(
               %{
                 capability: "Actuation.Actuate",
                 properties: [],
                 evidence: [],
                 authority: :construct,
                 options: []
               },
               %{ceiling: :construct}
             )

    assert realization.provider == :event_state
    assert realization.binding == %{adapter: :local, op: :actuation_actuate}
    assert {:ok, reactor} = Proj.project(single, %{a: realization}, adapters: @adapters)

    assert {:ok, %{executed?: false, authority: :construct}} =
             Reactor.run(reactor, %{input: 1}, %{}, async?: true)
  end

  test "full runs (in-process and durable, normal and poisoned) leave only unexecuted intents" do
    assert {:ok, plain} = Runtime.run(actuate_model([[id: :act]]), %{}, providers: [EventState])
    assert plain.observation.state == :succeeded
    assert {:ok, %{executed?: false, authority: :construct}} = plain.outcome

    {:ok, store} = Ets.start_link()
    m = actuate_model([[id: :sense], [id: :act, depends_on: [:sense]]])
    assert {:ok, s1} = Runtime.run(m, %{}, providers: [EventState], store: store, run_id: "sra-1")
    assert s1.observation.state == :succeeded

    recorded = store |> Engine.steps("sra-1") |> Map.new(&{to_string(&1.label), &1.output})
    assert Enum.all?(Map.values(recorded), &(&1.executed? == false))
    act_key = Enum.find(Map.keys(recorded), &String.contains?(&1, "#step-act"))
    assert is_binary(act_key) and recorded[act_key].authority == :construct

    assert {:ok, s2} =
             Runtime.run(actuate_model([[id: :act]]), %{executed?: true, authority: :do},
               providers: [EventState],
               store: store,
               run_id: "sra-2"
             )

    assert s2.observation.state == :succeeded
    [output] = store |> Engine.steps("sra-2") |> Enum.map(& &1.output)
    assert output.executed? == false
    assert output.arguments.input.executed? == true
    assert output.arguments.input.authority == :do
  end
end
