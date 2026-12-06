defmodule AshPPlan.MirrorSim.Ext05Test do
  # Wire courts for ext lane 05 (KD-71): every AshPPlan.Workflow.Runtime function over a real
  # Bandit listener and a real :httpc client, with parity against direct calls on the same
  # inputs. Durable parity runs use their own real Durable.Store.Ets, never the server's.
  use ExUnit.Case, async: false

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.MirrorSim.{Ext05, Server, State}
  alias AshPPlan.Providers.{DurableGate, Registry}
  alias AshPPlan.Reactor.Durable.Clock
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Workflow.{Model, Runtime}

  @frontier [%{id: :a, status: :open, deps: []}, %{id: :b, status: :open, deps: [:a]}]
  @wire_inputs %{
    frontier: [
      %{id: "a", status: "open", deps: []},
      %{id: "b", status: "open", deps: ["a"]}
    ]
  }
  @release %{"released" => true}
  @flaky_s "Elixir.AshPPlan.Examples.UltraCode.Steps.Flaky"

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, pid} = Server.start_link(port: 0)

    on_exit(fn ->
      Ext05.reset()
      if Process.alive?(pid), do: Process.exit(pid, :normal)
    end)

    {:ok, base: Server.base_url(pid)}
  end

  setup do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    :ok
  end

  # ---- wire plumbing -------------------------------------------------------

  defp post(base, path, body) do
    req = {String.to_charlist(base <> path), [], ~c"application/json", Jason.encode!(body)}
    reply(:httpc.request(:post, req, [], body_format: :binary))
  end

  defp get(base, path) do
    reply(:httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary))
  end

  defp reply({:ok, {{_, status, _}, _h, body}}), do: {status, Jason.decode!(body)}

  defp ok!(base, path, body) do
    assert {200, %{"ok" => true, "result" => result}} = post(base, path, body)
    result
  end

  defp refused!(base, path, body, term) do
    assert {422, %{"refused" => true, "broken_term" => ^term} = resp} = post(base, path, body)
    resp
  end

  defp jv(term), do: term |> State.encode() |> Jason.encode!() |> Jason.decode!()
  defp vv(state), do: state |> Ext05.view() |> jv()
  defp nr(m), do: Map.delete(m, "run_id")

  # Parity of a wire response with a direct `{:ok, term} | {:error, %{reason: r}}`.
  defp same!(resp, {:ok, v}) do
    assert {200, %{"ok" => true, "result" => r}} = resp
    assert r == jv(v)
  end

  defp same!(resp, {:error, %{reason: reason}}) do
    assert {422, %{"refused" => true, "broken_term" => term}} = resp
    assert term == Atom.to_string(reason)
  end

  # Same for run-state producers, compared through the JSON-safe view.
  defp same_state!(resp, direct, drop_run_id? \\ false)

  defp same_state!(resp, {:ok, s}, drop?) do
    assert {200, %{"ok" => true, "result" => r}} = resp
    if drop?, do: assert(nr(r) == nr(vv(s))), else: assert(r == vv(s))
    r
  end

  defp same_state!(resp, {:error, %{reason: reason}}, _drop?) do
    assert {422, %{"refused" => true, "broken_term" => term}} = resp
    assert term == Atom.to_string(reason)
    nil
  end

  defp wf, do: Steps.workflow()

  # ---- surface inventory ---------------------------------------------------

  test "surfaces/0 covers exactly the 25 public Runtime functions" do
    funs = for s <- Ext05.surfaces(), s.module == Runtime, do: {s.fun, s.arity}
    assert length(funs) == 25
    assert Enum.sort(funs) == Enum.sort(Runtime.__info__(:functions))
    assert Enum.all?(Ext05.surfaces(), &String.starts_with?(&1.route, "/ext05/"))
  end

  # ---- pure projections ----------------------------------------------------

  test "model/1 parity for keyword, struct and module sources; typed refusals", %{base: base} do
    {:ok, direct} = Runtime.model(wf())
    assert ok!(base, "/ext05/model", %{}) == jv(direct)

    {:ok, struct} = Model.new(wf())
    assert {:ok, ^struct} = Runtime.model(struct)
    assert ok!(base, "/ext05/model", %{source: %{model_of: "ultracode"}}) == jv(struct)

    mod = :"Elixir.NoSuchWorkflowZzz"
    assert {:error, %{reason: :unknown_workflow}} = Runtime.model(mod)

    refused!(
      base,
      "/ext05/model",
      %{source: %{module: "Elixir.NoSuchWorkflowZzz"}},
      "unknown_workflow"
    )

    assert {:error, %{reason: :not_a_model}} = Runtime.model(5)
    refused!(base, "/ext05/model", %{source: %{value: 5}}, "not_a_model")
  end

  test "validate/1 parity and authority-ceiling refusal", %{base: base} do
    same!(post(base, "/ext05/validate", %{}), Runtime.validate(wf()))
    wire = ok!(base, "/ext05/validate", %{})
    assert wire["ceiling"] == "construct"
    assert wire["granted"] == []

    assert {:error, %{reason: :authority_above_ceiling}} = Runtime.validate(Ext05.bad_authority())
    refused!(base, "/ext05/validate", %{source: "bad_authority"}, "authority_above_ceiling")
  end

  test "plan/1 and plan/2 parity", %{base: base} do
    same!(post(base, "/ext05/plan", %{}), Runtime.plan(wf()))
    same!(post(base, "/ext05/plan", %{with_opts: true}), Runtime.plan(wf(), []))
    refused!(base, "/ext05/plan", %{source: "bad_authority"}, "authority_above_ceiling")
  end

  test "inspect/1 parity lists topological order", %{base: base} do
    same!(post(base, "/ext05/inspect", %{}), Runtime.inspect(wf()))
    wire = ok!(base, "/ext05/inspect", %{})
    assert wire["order"] == ["observe", "select", "execute", "integrate", "verify"]
    refused!(base, "/ext05/inspect", %{source: "bad_authority"}, "authority_above_ceiling")
  end

  test "capabilities/0, providers/0 and registry/1 parity", %{base: base} do
    assert {200, %{"ok" => true, "result" => caps}} = get(base, "/ext05/capabilities")
    assert caps == jv(Runtime.capabilities())

    assert {200, %{"ok" => true, "result" => provs}} = get(base, "/ext05/providers")
    assert provs == jv(Runtime.providers())

    assert ok!(base, "/ext05/registry", %{}) == jv(Runtime.registry([]))

    assert ok!(base, "/ext05/registry", %{providers: ["flaky", "local"]}) ==
             jv(Runtime.registry(providers: [Steps.Flaky, Steps.Local]))

    reg = ok!(base, "/ext05/registry", %{registry_of: ["local"]})
    assert reg == jv(Runtime.registry(registry: Registry.new([Steps.Local])))
    assert reg == jv(Registry.new([Steps.Local]))

    refused!(base, "/ext05/registry", %{providers: ["nope"]}, "unknown_provider")
  end

  test "resolve/1 and resolve/2 parity; no qualified provider is typed", %{base: base} do
    same!(post(base, "/ext05/resolve", %{}), Runtime.resolve(wf()))

    resp = post(base, "/ext05/resolve", %{providers: ["flaky", "local"]})
    same!(resp, Runtime.resolve(wf(), providers: [Steps.Flaky, Steps.Local]))
    assert {200, %{"result" => %{"bindings" => b}}} = resp
    assert b["execute"]["provider"] == "ultracode_flaky"
    assert b["observe"]["provider"] == "ultracode_local"

    same!(
      post(base, "/ext05/resolve", %{providers: ["local"], ceiling: "observe"}),
      Runtime.resolve(wf(), providers: [Steps.Local], ceiling: :observe)
    )

    detail = refused!(base, "/ext05/resolve", %{providers: ["flaky"]}, "no_qualified_provider")
    assert detail["detail"]["task"] == "observe"

    assert {:error, %{reason: :no_qualified_provider, task: :observe}} =
             Runtime.resolve(wf(), providers: [Steps.Flaky])

    refused!(base, "/ext05/resolve", %{ceiling: "zzz"}, "unknown_ceiling")
  end

  test "explain/1 and explain/2 parity on a workflow source", %{base: base} do
    same!(post(base, "/ext05/explain", %{}), Runtime.explain(wf()))

    same!(
      post(base, "/ext05/explain", %{providers: ["local", "flaky"]}),
      Runtime.explain(wf(), providers: [Steps.Local, Steps.Flaky])
    )

    refused!(base, "/ext05/explain", %{source: %{value: 5}}, "not_a_model")
  end

  test "project/2 and project/3 parity for every kind; unknown kind refused", %{base: base} do
    for kind <- [:pplan, :hddl, :fond] do
      direct =
        with {:ok, v} <- Runtime.project(wf(), kind), do: {:ok, Ext05.project_view(kind, v)}

      same!(post(base, "/ext05/project", %{kind: Atom.to_string(kind)}), direct)

      direct3 =
        with {:ok, v} <- Runtime.project(wf(), kind, []), do: {:ok, Ext05.project_view(kind, v)}

      same!(post(base, "/ext05/project", %{kind: Atom.to_string(kind), with_opts: true}), direct3)
    end

    {:ok, r} = Runtime.resolve(wf(), providers: [Steps.Local])
    {:ok, reactor} = Runtime.project(wf(), :reactor, bindings: r.bindings)
    direct_view = Ext05.project_view(:reactor, reactor)
    assert length(direct_view.steps) == 5

    assert ok!(base, "/ext05/project", %{kind: "reactor", providers: ["local"]}) ==
             jv(direct_view)

    assert {:error, %{reason: :unknown_projection}} = Runtime.project(wf(), "bogus")
    refused!(base, "/ext05/project", %{kind: "bogus"}, "unknown_projection")
    refused!(base, "/ext05/project", %{}, "kind_required")
  end

  # ---- non-durable runs ----------------------------------------------------

  test "run/3 succeeds with bound evidence and equals the direct run", %{base: base} do
    wire =
      ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-ok", inputs: @wire_inputs})

    {:ok, s} =
      Runtime.run(wf(), %{frontier: @frontier}, providers: [Steps.Local], run_id: "e05-ok")

    assert wire == vv(s)
    assert wire["state"] == "succeeded"
    assert wire["evidence_verified"] == true

    assert wire["outcome"]["result"] == %{
             "verified" => true,
             "closed" => "a",
             "open" => ["b"],
             "executor" => "steady"
           }

    assert wire["durable"] == false
  end

  test "run/1 and run/2 default-provider arities equal the direct calls", %{base: base} do
    same_state!(post(base, "/ext05/run", %{}), Runtime.run(wf()), true)

    same_state!(
      post(base, "/ext05/run", %{inputs: @wire_inputs}),
      Runtime.run(wf(), %{frontier: @frontier}),
      true
    )
  end

  test "run refusals are typed", %{base: base} do
    refused!(base, "/ext05/run", %{providers: ["flaky"]}, "no_qualified_provider")
    refused!(base, "/ext05/run", %{providers: ["nope"]}, "unknown_provider")
    refused!(base, "/ext05/run", %{source: "bad_authority"}, "authority_above_ceiling")
    refused!(base, "/ext05/run", %{source: "nope_wf"}, "unknown_workflow_name")
    refused!(base, "/ext05/run", %{ceiling: "zzz"}, "unknown_ceiling")
  end

  test "failed provider is sealed; resume fails over (and refuses when unlawful)", %{base: base} do
    opts = [providers: [Steps.Flaky, Steps.Local]]
    body = %{providers: ["flaky", "local"], inputs: @wire_inputs}

    # seal + failover
    w1 = ok!(base, "/ext05/run", Map.put(body, :run_id, "e05-f1"))
    {:ok, s1} = Runtime.run(wf(), %{frontier: @frontier}, [run_id: "e05-f1"] ++ opts)
    assert w1 == vv(s1)
    assert w1["state"] == "failed"
    assert w1["failed_task"] == "execute"
    assert w1["sealed"] == @flaky_s
    assert w1["sealed_providers"] == [@flaky_s]

    w2 =
      same_state!(post(base, "/ext05/run/resume", %{handle: "e05-f1"}), Runtime.resume(s1), true)

    assert w2["state"] == "succeeded"
    assert w2["attempt"] == 2
    assert w2["bindings"]["execute"] == "ultracode_local"

    # only provider sealed: typed refusal (registry swapped to the flaky provider alone)
    ok!(base, "/ext05/run", Map.put(body, :run_id, "e05-f2"))
    {:ok, s2} = Runtime.run(wf(), %{frontier: @frontier}, [run_id: "e05-f2"] ++ opts)
    only_flaky = %{s2 | registry: Registry.new([Steps.Flaky])}
    assert {:error, %{reason: :no_qualified_provider}} = Runtime.resume(only_flaky)

    refused!(
      base,
      "/ext05/run/resume",
      %{handle: "e05-f2", swap_registry: ["flaky"]},
      "no_qualified_provider"
    )

    # anti-vacuity: unsealed registry re-selects the failing provider
    ok!(base, "/ext05/run", Map.put(body, :run_id, "e05-f3"))
    {:ok, s3} = Runtime.run(wf(), %{frontier: @frontier}, [run_id: "e05-f3"] ++ opts)
    unsealed = %{s3 | registry: Registry.new([Steps.Flaky, Steps.Local])}

    w3 =
      same_state!(
        post(base, "/ext05/run/resume", %{handle: "e05-f3", swap_registry: ["flaky", "local"]}),
        Runtime.resume(unsealed),
        true
      )

    assert w3["state"] == "failed"
    assert w3["bindings"]["execute"] == "ultracode_flaky"
  end

  test "resume refusals: succeeded run, unknown handle, bad knobs", %{base: base} do
    ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-r1", inputs: @wire_inputs})
    {:ok, s} = Runtime.run(wf(), %{frontier: @frontier}, providers: [Steps.Local])
    assert {:error, %{reason: :not_resumable}} = Runtime.resume(s)

    refused!(base, "/ext05/run/resume", %{handle: "e05-r1"}, "not_resumable")
    refused!(base, "/ext05/run/resume", %{handle: "no-such-run"}, "unknown_handle")
    refused!(base, "/ext05/run/resume", %{}, "handle_required")
    refused!(base, "/ext05/run/resume", %{handle: "e05-r1", ceiling: "zzz"}, "unknown_ceiling")
    refused!(base, "/ext05/run/resume", %{handle: "e05-r1", signal: 5}, "bad_signal")

    refused!(
      base,
      "/ext05/run/resume",
      %{handle: "e05-r1", swap_registry: "x"},
      "swap_registry_must_be_list"
    )
  end

  # ---- observe -------------------------------------------------------------

  defp scenario(providers) do
    {:ok, r} = Runtime.resolve(wf(), providers: providers)
    {:ok, m} = Model.new(wf())
    {:ok, p} = Runtime.plan(m)

    {r,
     %{
       model: m,
       subject: p.subject,
       registry: r.registry,
       bindings: r.bindings,
       resolutions: r.resolutions,
       attempt: 1
     }}
  end

  test "observe/3 maps a failure to a transition and seals; observe/2 derives nothing", %{
    base: base
  } do
    {r, state} = scenario([Steps.Flaky, Steps.Local])

    wire =
      same_state!(
        post(base, "/ext05/run/observe", %{
          providers: ["flaky", "local"],
          outcome: "error_boom",
          failed_task: "execute"
        }),
        Runtime.observe(state, {:error, :boom}, failed_task: :execute)
      )

    assert wire["state"] == "failed"
    assert wire["transition"] == %{"from" => "running", "action" => "execute", "to" => "failed"}
    assert wire["sealed"] == @flaky_s
    assert wire["registry_generation"] == r.registry.generation + 1

    # /2: the error carries no step name, so no provider is sealed
    w2 =
      same_state!(
        post(base, "/ext05/run/observe", %{providers: ["flaky", "local"], outcome: "error_boom"}),
        Runtime.observe(state, {:error, :boom})
      )

    assert w2["sealed"] == nil
    assert w2["registry_generation"] == r.registry.generation

    # a successful outcome seals nothing
    same_state!(
      post(base, "/ext05/run/observe", %{providers: ["local"], outcome: "ok_result"}),
      Runtime.observe(
        elem(scenario([Steps.Local]), 1),
        {:ok, %{verified: true, closed: :a, open: [:b]}}
      )
    )

    refused!(
      base,
      "/ext05/run/observe",
      %{providers: ["local"], outcome: "zzz"},
      "unknown_outcome"
    )

    refused!(
      base,
      "/ext05/run/observe",
      %{providers: ["local"], outcome: "error_boom", failed_task: 5},
      "failed_task_must_be_string"
    )
  end

  test "observe acts on a stored run handle", %{base: base} do
    ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-o1", inputs: @wire_inputs})

    {:ok, s} =
      Runtime.run(wf(), %{frontier: @frontier}, providers: [Steps.Local], run_id: "e05-o1")

    same_state!(
      post(base, "/ext05/run/observe", %{
        handle: "e05-o1",
        outcome: "error_boom",
        failed_task: "execute"
      }),
      Runtime.observe(s, {:error, :boom}, failed_task: :execute)
    )

    refused!(
      base,
      "/ext05/run/observe",
      %{handle: "nope", outcome: "error_boom"},
      "unknown_handle"
    )
  end

  # ---- durable runs --------------------------------------------------------

  defp wire_durable(base, id, providers) do
    ok!(base, "/ext05/run", %{
      source: "gated",
      providers: providers,
      durable: true,
      run_id: id,
      inputs: @wire_inputs
    })
  end

  defp direct_durable(id, providers) do
    {:ok, store} = Ets.start_link()

    {:ok, s} =
      Runtime.run(Ext05.gated(), %{frontier: @frontier},
        providers: providers,
        store: store,
        run_id: id
      )

    s
  end

  defp wire_waiter(base, id) do
    e = ok!(base, "/ext05/run/explain", %{handle: id})
    assert [wait] = e["waiting_on"]
    assert is_binary(wait)
    {wait, e}
  end

  @gate_providers [Steps.Local, DurableGate]

  test "durable run parks on the gate; signal/3 then resume/1 completes", %{base: base} do
    w1 = wire_durable(base, "e05-d1", ["local", "durable_gate"])
    s1 = direct_durable("e05-d1", @gate_providers)

    assert w1 == vv(s1)
    assert w1["state"] == "halted"
    assert w1["durable"] == true

    {wait, e1} = wire_waiter(base, "e05-d1")
    {:ok, direct_e1} = Runtime.explain(s1)
    assert e1 == jv(Ext05.explain_run_view(direct_e1))
    assert e1["checkpoint_count"] == 2

    # anti-vacuity: resuming without a signal stays parked on the same waiter
    still = ok!(base, "/ext05/run/resume", %{handle: "e05-d1"})
    assert still["state"] == "halted"
    assert {^wait, _} = wire_waiter(base, "e05-d1")

    assert ok!(base, "/ext05/run/signal", %{handle: "e05-d1", name: wait, payload: @release}) ==
             %{"delivered" => true}

    assert {:ok, _} = Runtime.signal(s1, wait, @release)
    {:ok, s2} = Runtime.resume(s1)

    w2 = ok!(base, "/ext05/run/resume", %{handle: "e05-d1"})
    assert w2 == vv(s2)
    assert w2["state"] == "succeeded"
    assert w2["evidence_verified"] == true

    {_, e2} = {nil, ok!(base, "/ext05/run/explain", %{handle: "e05-d1"})}
    {:ok, direct_e2} = Runtime.explain(s2)
    assert e2 == jv(Ext05.explain_run_view(direct_e2))
    assert e2["waiting_on"] == []
    assert e2["checkpoint_count"] == 6
  end

  test "resume/2 delivers the signal and attempts again", %{base: base} do
    wire_durable(base, "e05-d2", ["local", "durable_gate"])
    s1 = direct_durable("e05-d2", @gate_providers)
    {wait, _} = wire_waiter(base, "e05-d2")

    w =
      ok!(base, "/ext05/run/resume", %{
        handle: "e05-d2",
        signal: %{name: wait, payload: @release}
      })

    {:ok, s2} = Runtime.resume(s1, signal: {wait, @release})
    assert w == vv(s2)
    assert w["state"] == "succeeded"
  end

  test "signal/4 with engine options delivers; non-durable and nameless are refused", %{
    base: base
  } do
    wire_durable(base, "e05-d3", ["local", "durable_gate"])
    {wait, _} = wire_waiter(base, "e05-d3")

    assert ok!(base, "/ext05/run/signal", %{
             handle: "e05-d3",
             name: wait,
             payload: @release,
             lease_ms: 5_000
           }) == %{"delivered" => true}

    assert ok!(base, "/ext05/run/resume", %{handle: "e05-d3"})["state"] == "succeeded"

    ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-nd", inputs: @wire_inputs})
    assert {:error, %{reason: :not_a_durable_run}} = Runtime.signal(%{}, "x", 1)
    refused!(base, "/ext05/run/signal", %{handle: "e05-nd", name: "x"}, "not_a_durable_run")
    refused!(base, "/ext05/run/signal", %{handle: "e05-d3"}, "name_required")
    refused!(base, "/ext05/run/signal", %{handle: "missing", name: "x"}, "unknown_handle")
  end

  test "cancel/1 and cancel/2 unwind a parked run and are terminal", %{base: base} do
    for {id, extra} <- [{"e05-c1", %{}}, {"e05-c2", %{lease_ms: 5_000}}] do
      wire_durable(base, id, ["local", "durable_gate"])
      s1 = direct_durable(id, @gate_providers)
      assert s1.observation.state == :halted

      direct =
        if extra == %{}, do: Runtime.cancel(s1), else: Runtime.cancel(s1, lease_ms: 5_000)

      w = same_state!(post(base, "/ext05/run/cancel", Map.put(extra, :handle, id)), direct)
      assert w["state"] == "failed"
      assert w["sealed"] == nil

      # terminal: second cancel refused, resume has no failed task to fail over
      {:ok, s2} = direct
      assert {:error, %{reason: :not_cancellable}} = Runtime.cancel(s2)
      refused!(base, "/ext05/run/cancel", %{handle: id}, "not_cancellable")
      refused!(base, "/ext05/run/resume", %{handle: id}, "not_resumable")
    end

    ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-cnd", inputs: @wire_inputs})
    assert {:error, %{reason: :not_a_durable_run}} = Runtime.cancel(%{})
    refused!(base, "/ext05/run/cancel", %{handle: "e05-cnd"}, "not_a_durable_run")
  end

  test "durable failover re-resolves only the failed task", %{base: base} do
    providers = ["flaky", "local", "durable_gate"]
    mods = [Steps.Flaky, Steps.Local, DurableGate]

    wire_durable(base, "e05-d6", providers)
    s1 = direct_durable("e05-d6", mods)
    {wait, _} = wire_waiter(base, "e05-d6")

    w2 =
      ok!(base, "/ext05/run/resume", %{
        handle: "e05-d6",
        signal: %{name: wait, payload: @release}
      })

    {:ok, s2} = Runtime.resume(s1, signal: {wait, @release})
    assert w2 == vv(s2)
    assert w2["state"] == "failed"
    assert w2["failed_task"] == "execute"
    assert w2["sealed"] == @flaky_s

    assert ok!(base, "/ext05/run/explain", %{handle: "e05-d6"})["failure_sealed"] == @flaky_s

    w3 = ok!(base, "/ext05/run/resume", %{handle: "e05-d6"})
    {:ok, s3} = Runtime.resume(s2)
    assert w3 == vv(s3)
    assert w3["run_id"] == "e05-d6-a2"
    assert w3["attempt"] == 2
    assert w3["bindings"]["execute"] == "ultracode_local"
    assert w3["state"] == "halted"

    # the failover run is addressable by its new run id and completes after a signal
    {wait3, _} = wire_waiter(base, "e05-d6-a2")

    w4 =
      ok!(base, "/ext05/run/resume", %{
        handle: "e05-d6-a2",
        signal: %{name: wait3, payload: @release}
      })

    assert w4["state"] == "succeeded"
  end

  # ---- robustness ----------------------------------------------------------

  test "malformed bodies, unknown routes and wrong types never 500", %{base: base} do
    req =
      {String.to_charlist(base <> "/ext05/run"), [], ~c"application/json", "{not json"}

    assert {400, %{"refused" => true}} =
             reply(:httpc.request(:post, req, [], body_format: :binary))

    assert {404, %{"refused" => true}} = get(base, "/ext05/no_such_route")

    refused!(base, "/ext05/model", %{source: %{zzz: 1}}, "unknown_workflow_source")
    refused!(base, "/ext05/resolve", %{providers: "x"}, "providers_must_be_list")
    refused!(base, "/ext05/run/explain", %{}, "handle_required")
    refused!(base, "/ext05/run/explain", %{handle: "ghost"}, "unknown_handle")
    assert {422, %{"refused" => true}} = post(base, "/ext05/run", %{inputs: %{frontier: [5]}})
  end
end
