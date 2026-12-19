defmodule AshPPlan.Workflow.AuthorityCourtTest do
  @moduledoc """
  Authority Court: valid plans grant no authority, admit returns the highest
  declared ceiling, and `:do` or unknown authorities are refused with typed errors.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Workflow.{Authority, Model}

  defp model(auths) do
    tasks =
      auths
      |> Enum.with_index()
      |> Enum.map(fn {a, i} -> [id: :"t#{i}", capability: "Work.Select", authority: a] end)

    {:ok, m} = Model.new(name: :auth_wf, tasks: tasks)
    m
  end

  test "grants no authority and admits highest ceiling up to :construct" do
    assert Authority.granted(model([:construct, :observe])) == []
    assert {:ok, :construct} = Authority.admit(model([:observe, :construct, :select]))
    assert {:ok, :select} = Authority.admit(model([:observe, :select]))
    assert {:ok, :observe} = Authority.admit(model([]))

    for a <- [:observe, :select, :construct], do: assert({:ok, ^a} = Authority.admit(a))
    assert {:ok, :select} = Authority.admit([:observe, :select])
  end

  test "refuses :do, unknown/non-atom authorities, reports all offenders, and flips on poison" do
    assert {:error, %{reason: :authority_ceiling, authority: :do, max: :construct}} =
             Authority.admit(:do)

    assert {:error, %{reason: :authority_ceiling, authority: :do, task: :t1}} =
             Authority.admit(model([:construct, :do]))

    for bad <- [:root, "construct", [:observe, :actuate]] do
      assert {:error, %{reason: :authority_ceiling}} = Authority.admit(bad)
    end

    assert {:error, %{refused: refused}} = Authority.admit(model([:do, :construct, :do]))
    assert Enum.map(refused, & &1.task) == [:t0, :t2]

    ok = model([:construct, :select])
    assert {:ok, :construct} = Authority.admit(ok)
    poisoned = %{ok | tasks: Enum.map(ok.tasks, &%{&1 | authority: :do})}
    assert {:error, %{reason: :authority_ceiling}} = Authority.admit(poisoned)
  end
end

defmodule AshPPlan.Workflow.CrossProductE2ECourtTest do
  @moduledoc """
  End-to-end cross-product court over `CapabilityCatalog.all/0` x
  `ProviderIndex.modules/0`: every pair runs through `Runtime.run` on a fresh
  `Store.Ets` and produces either `{:ok, %{observation: %{state: :succeeded}}}`
  or a typed `{:error, map()}` refusal, never a crash. Optional env gate:
  `PPLAN_XPRODUCT_MAX`.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.Examples.ProviderIndex
  alias AshPPlan.Workflow.{CapabilityCatalog, Model, Runtime}

  @capability_count length(CapabilityCatalog.all())
  @min_capabilities 31
  @min_providers 10

  defp capped(pairs) do
    case System.get_env("PPLAN_XPRODUCT_MAX") do
      nil -> pairs
      v -> Enum.take(pairs, String.to_integer(v))
    end
  end

  defp run_pair(capability_id, provider) do
    {:ok, model} =
      Model.new(
        name: "xproduct_#{capability_id}",
        goal: "xproduct_#{capability_id}_goal",
        tasks: [
          %{
            id: :the_task,
            capability: capability_id,
            depends_on: [],
            outcomes: [:done],
            properties: [],
            authority: :observe
          }
        ],
        methods: []
      )

    {:ok, store} = Ets.start_link()

    try do
      case Runtime.run(model, %{frontier: [%{id: :the_task, status: :open, deps: []}]},
             providers: [provider],
             store: store,
             run_id: "xprod-#{capability_id}-#{inspect(provider)}",
             halt_timeout: 5_000
           ) do
        {:ok, state} -> finish(state, store, 0)
        {:error, reason} -> {:ok, :refused, reason}
      end
    catch
      kind, reason ->
        reraise "CROSS_PRODUCT_CRASH #{capability_id} x #{inspect(provider)}: " <>
                  "#{inspect(kind)} #{inspect(reason)}",
                __STACKTRACE__
    after
      GenServer.stop(store, :normal, 1_000)
    end
  end

  defp finish(_state, _store, n) when n > 4,
    do: {:ok, :refused, %{reason: :xproduct_resume_budget_exhausted}}

  defp finish(%{observation: %{state: :succeeded}} = state, _store, _n),
    do: {:ok, :succeeded, state}

  defp finish(%{observation: %{state: :halted}} = state, store, n) do
    {:ok, explained} = Runtime.explain(state)

    case explained.durable.waiting_on do
      [] ->
        {:ok, :refused, %{reason: :xproduct_halted_without_waiters}}

      [wait | _] ->
        case Runtime.resume(state, signal: {wait, %{released: true}}) do
          {:ok, next} -> finish(next, store, n + 1)
          {:error, reason} -> {:ok, :refused, reason}
        end
    end
  end

  defp finish(%{observation: %{state: :failed}} = state, _store, _n),
    do: {:ok, :refused, %{reason: :task_failed, failed_task: state.observation.failed_task}}

  defp finish(%{observation: %{state: other}}, _store, _n),
    do: {:ok, :refused, %{reason: :unexpected_observation_state, state: other}}

  defp finish(_state, _store, _n),
    do: {:ok, :refused, %{reason: :xproduct_invalid_state}}

  test "every (capability, provider) pair runs end to end with a typed outcome" do
    providers = ProviderIndex.modules() |> Enum.uniq()
    all_pairs = for cap <- CapabilityCatalog.all(), p <- providers, do: {cap.id, p}

    assert @capability_count >= @min_capabilities,
           "capability catalog shrank: #{@capability_count} < #{@min_capabilities}"

    assert length(providers) >= @min_providers,
           "provider index shrank: #{length(providers)} < #{@min_providers}"

    assert length(all_pairs) == @capability_count * length(providers)

    executed = capped(all_pairs)

    counts =
      Enum.reduce(executed, %{succeeded: 0, refused: 0}, fn {cap, prov}, acc ->
        case run_pair(cap, prov) do
          {:ok, :succeeded, %{observation: %{state: :succeeded}}} ->
            Map.update!(acc, :succeeded, &(&1 + 1))

          {:ok, :refused, reason} ->
            assert is_map(reason) and Map.has_key?(reason, :reason),
                   "untyped refusal for #{cap} x #{inspect(prov)}: #{inspect(reason)}"

            Map.update!(acc, :refused, &(&1 + 1))
        end
      end)

    assert counts.succeeded + counts.refused == length(executed)
  end
end

defmodule AshPPlan.Workflow.CrossProjectionSubjectCourtTest do
  @moduledoc """
  Same Subject Court across the projections of every generated workflow: P-PLAN (iri), HDDL
  (`t_<task>`), FOND (action key) and, once `AshPPlan.Reactor.step_for/1` is wired, Reactor
  (step names via `Project.Reactor.project`) must each carry exactly the correspondence id
  `Subject.bind/1` derives per task: no extra, no missing. Anti-vacuity mutation: swapping one
  task id inside a projection is reported as drift.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Workflow.{Model, Subject}
  alias AshPPlan.Workflow.Project.{FOND, HDDL, PPlan}

  @workflows [AshPPlan.Examples.Workflows.Ultracode, AshPPlan.Examples.Workflows.FileRelease]

  defp fond_ids(model) do
    {:ok, fond} = FOND.project(model)

    Map.get(fond, :domain, fond).transitions
    |> Map.values()
    |> Enum.flat_map(&Map.keys/1)
    |> Enum.map(fn
      {:run, t} -> to_string(t)
      a -> to_string(a)
    end)
    |> Enum.uniq()
  end

  defp pplan_ids(model), do: for(s <- PPlan.project(model).steps, do: s.iri)

  defp hddl_ids(model),
    do: ~r/\bt_[A-Za-z0-9_\-]+/ |> Regex.scan(HDDL.render(model)) |> List.flatten() |> Enum.uniq()

  for wf <- @workflows do
    test "#{inspect(wf)}: every projection carries exactly the correspondence ids" do
      model = unquote(wf).model()
      assert :ok = Model.validate(model)
      subject = Subject.bind(model)
      assert map_size(subject.correspondence) == length(model.tasks)
      assert subject.id == unquote(wf).subject().id

      for t <- model.tasks do
        c = Map.fetch!(subject.correspondence, t.id)
        assert c.pplan in pplan_ids(model)
        assert c.hddl in hddl_ids(model)
        assert c.fond in fond_ids(model)
      end

      for {kind, ids} <- [pplan: pplan_ids(model), fond: fond_ids(model)] do
        expected = for {_, c} <- subject.correspondence, do: Map.fetch!(c, kind)
        assert Enum.sort(ids) == Enum.sort(expected), "#{kind} not exactly the correspondence"
        assert :ok = Subject.verify_correspondence(model, kind, ids)
      end

      assert :ok = Subject.verify_correspondence(model, :hddl, HDDL.render(model))
      assert :ok = Subject.verify_projection(model, :pplan, PPlan.project(model))
      assert :ok = Subject.verify_projection(model, :hddl, HDDL.render(model))
      assert {:ok, fond} = FOND.project(model)
      assert :ok = Subject.verify_projection(model, :fond, fond)
    end
  end

  test "mutation: swapping one task id in a projection is reported as drift" do
    for wf <- @workflows do
      model = wf.model()
      [first | rest] = ids = pplan_ids(model)
      swapped = [first <> "-swapped" | rest]
      assert ids != swapped

      assert {:error, %{missing: [^first], extra: [extra], drift: [{^first, extra}]}} =
               Subject.verify_correspondence(model, :pplan, swapped)

      assert extra == first <> "-swapped"
    end
  end

  test "mutation: dropping or adding a task is reported as missing or extra" do
    model = AshPPlan.Examples.Workflows.Ultracode.model()
    ids = fond_ids(model)

    assert {:error, %{missing: [_], extra: []}} =
             Subject.verify_correspondence(model, :fond, tl(ids))

    assert {:error, %{missing: [], extra: ["ghost"]}} =
             Subject.verify_correspondence(model, :fond, ["ghost" | ids])

    mutated = %{model | tasks: Enum.drop(model.tasks, -1)}
    refute Subject.bind(model).id == Subject.bind(mutated).id
    assert {:error, _} = Subject.verify_projection(model, :pplan, PPlan.project(mutated))
  end

  test "reactor projection carries the correspondence once step_for is wired" do
    assert Code.ensure_loaded?(AshPPlan.Reactor) and
             function_exported?(AshPPlan.Reactor, :step_for, 1)

    alias AshPPlan.Workflow.Project.Reactor, as: RProj
    model = AshPPlan.Examples.Workflows.FileRelease.model()
    bindings = reactor_bindings(model)

    assert {:ok, reactor} = RProj.project(model, bindings)
    names = for s <- reactor.steps, do: to_string(s.name)
    expected = for t <- model.tasks, do: to_string(RProj.step_iri(model, t.id))
    assert Enum.sort(names) == Enum.sort(expected)
  end

  defp reactor_bindings(model) do
    reg = AshPPlan.Providers.Registry.new(AshPPlan.Test.Examples.ProviderIndex.modules())

    Map.new(model.tasks, fn t ->
      assert {:ok, r} = AshPPlan.Providers.Registry.resolve(reg, %{capability: t.capability})
      {t.id, r.realization}
    end)
  end
end
