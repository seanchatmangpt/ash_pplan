defmodule AshPPlan.Reactor.Durable.ExtraCompositeTest do
  @moduledoc """
  Court (magma-derived): composite handling in the durable engine.

  `map` and `switch` inline their children into the outer plan, so each child checkpoints
  individually, a replay re-runs no recorded child, a switch keeps the branch it took, and step
  names are stable across attempts (a rebuilt reactor replays against the same keys). Composites
  that run a private reactor (`group`) refuse a durable wait step through the Verifier, before
  anything runs.

  Real `Store.Ets` and real Reactor; effects count into a named `Effects` agent.
  Anti-vacuity mutation (run manually): make `Run.decorate_step/2` leave `map`-returned children
  undecorated -> the per-element tape/replay tests fail; make `Verifier.check/2` ignore nesting ->
  the group refusal test fails.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.{Clock, Key, Run, Verifier}
  alias AshPPlan.Reactor.Durable.Steps.Await
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.Effects

  defmodule Charge do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(%{id: id, fx: fx}, _context, _opts) do
      Effects.record(fx, {:charge, id})
      {:ok, {:charged, id}}
    end
  end

  defmodule Branch do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(%{amount: amount, fx: fx}, _context, opts) do
      Effects.record(fx, Keyword.fetch!(opts, :tag))
      {:ok, {Keyword.fetch!(opts, :tag), amount}}
    end
  end

  setup do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    fx = :"fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)
    {:ok, store} = Ets.start_link()
    {:ok, store: store, fx: fx}
  end

  defmodule Mapped do
    @moduledoc false
    use Reactor

    input(:ids)
    input(:fx)

    map :each do
      source input(:ids)
      allow_async?(false)

      step :charge, Charge do
        argument :id, element(:each)
        argument :fx, input(:fx)
      end

      return :charge
    end

    return :each
  end

  defmodule Switched do
    @moduledoc false
    use Reactor

    input(:amount)
    input(:fx)

    switch :route do
      on input(:amount)
      allow_async?(false)

      matches? &(&1 > 100) do
        step :large, {Branch, tag: :large} do
          argument :amount, input(:amount)
          argument :fx, input(:fx)
        end

        return :large
      end

      default do
        step :small, {Branch, tag: :small} do
          argument :amount, input(:amount)
          argument :fx, input(:fx)
        end

        return :small
      end
    end

    return :route
  end

  defp mapped(_fx), do: Reactor.Info.to_struct!(Mapped)
  defp switched(_fx), do: Reactor.Info.to_struct!(Switched)

  defp run_reactor(store, run_id, reactor, inputs) do
    {:ok, _} =
      Ets.start_run(store, %{id: run_id, model: nil, bindings: %{}, inputs: %{}, context: %{}})

    cps = for {k, c} <- Ets.checkpoints(store, run_id), do: {k, c.output}

    durable = %{
      store: store,
      store_module: Ets,
      run_id: run_id,
      checkpoints: Map.new(cps)
    }

    reactor |> Run.decorate(durable) |> Reactor.run(inputs, %{}, [])
  end

  defp rerun(store, run_id, reactor, inputs) do
    cps = for {k, c} <- Ets.checkpoints(store, run_id), do: {k, c.output}
    durable = %{store: store, store_module: Ets, run_id: run_id, checkpoints: Map.new(cps)}
    reactor |> Run.decorate(durable) |> Reactor.run(inputs, %{}, [])
  end

  test "each element of a map checkpoints on its own", %{store: store, fx: fx} do
    assert {:ok, results} = run_reactor(store, "m1", mapped(fx), %{ids: ["a", "b", "c"], fx: fx})
    assert Enum.sort(results) == [charged: "a", charged: "b", charged: "c"]

    for id <- ["a", "b", "c"], do: assert(Effects.count(fx, {:charge, id}) == 1)
    # the map step itself plus one checkpoint per inlined child
    assert length(Ets.standing(store, "m1")) > 3
  end

  test "a replayed map re-runs no element that already recorded", %{store: store, fx: fx} do
    {:ok, first} = run_reactor(store, "m2", mapped(fx), %{ids: ["a", "b", "c"], fx: fx})
    before = Effects.all(fx)
    keys = store |> Ets.standing("m2") |> Enum.map(& &1.step_key)

    assert {:ok, second} = rerun(store, "m2", mapped(fx), %{ids: ["a", "b", "c"], fx: fx})
    assert second == first
    assert Effects.all(fx) == before
    # names are stable across attempts: a rebuilt reactor adds no new key
    assert store |> Ets.standing("m2") |> Enum.map(& &1.step_key) == keys
  end

  test "a recorded map replays its recorded result even if its input later changes", %{
    store: store,
    fx: fx
  } do
    {:ok, _} = run_reactor(store, "m3", mapped(fx), %{ids: ["a", "b"], fx: fx})
    assert {:ok, results} = rerun(store, "m3", mapped(fx), %{ids: ["a", "b", "c"], fx: fx})
    assert Enum.sort(results) == [charged: "a", charged: "b"]
    assert Effects.count(fx, {:charge, "a"}) == 1
    assert Effects.count(fx, {:charge, "b"}) == 1
    assert Effects.count(fx, {:charge, "c"}) == 0
  end

  test "step keys are the deterministic encoding of the reactor name" do
    assert Key.for_name({:each, 1}) == Key.for_name({:each, 1})
    refute Key.for_name({:each, 1}) == Key.for_name({:each, 2})
    refute Key.for_name(:a) == Key.for_name("a")
  end

  test "the branch a switch took is what records; the other never runs", %{store: store, fx: fx} do
    case run_reactor(store, "s1", switched(fx), %{amount: 500, fx: fx}) do
      {:ok, {:large, 500}} ->
        assert Effects.count(fx, :large) == 1
        assert Effects.count(fx, :small) == 0

      other ->
        flunk("switch fixture did not run as built: #{inspect(other)}")
    end
  end

  test "a switch keeps its branch on a later attempt", %{store: store, fx: fx} do
    {:ok, first} = run_reactor(store, "s2", switched(fx), %{amount: 10, fx: fx})
    assert {:ok, ^first} = rerun(store, "s2", switched(fx), %{amount: 10, fx: fx})
    assert Effects.count(fx, :small) == 1
    assert Effects.count(fx, :large) == 0
  end

  # --- nesting composites ---------------------------------------------------

  defp step(name, impl), do: %Reactor.Step{name: name, impl: impl, arguments: []}

  test "a durable wait inside a group is refused by the Verifier" do
    group =
      step(
        :grp,
        {Reactor.Step.Group, steps: [step(:wait, {Await, [signal: "go", timeout: nil]})]}
      )

    assert {:error, %{reason: :durable_step_in_nesting_composite, composite: :grp, step: :wait}} =
             Verifier.verify(%{Reactor.Builder.new() | steps: [group]})
  end

  test "a durable wait inside a map's inlined children is admitted (they share the outer plan)" do
    inner = step(:wait, {Await, [signal: "go", timeout: nil]})
    map = step(:each, {Reactor.Step.Map, steps: [inner]})
    assert :ok = Verifier.verify(%{Reactor.Builder.new() | steps: [map]})
  end
end

defmodule AshPPlan.Reactor.Durable.HealthGateWiringTest do
  @moduledoc """
  Court for the opt-in JPL three-phase lifecycle wired into `Checkpointed.run/3`.

  Phases: (1) `pre_check` BEFORE the intent record (`Run.record/4`) and before the inner run —
  refusal is fail-closed (`{:error, {:health_gate_violation, reason}}`) with zero state mutation
  (no checkpoint, no inner effect); (2) actuate = the inner run, ending in `Run.record/4`; (3)
  `post_telemetry` AFTER `Run.record/4` success, telemetry-only (failures logged, not raised).
  The cached-output replay short-circuit skips all three phases (replay invariance).
  """

  use ExUnit.Case, async: false

  alias AshPPlan.Reactor.Durable.{Checkpointed, Engine, HealthGate}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Reactor.Durable.Testing
  alias AshPPlan.Test.Effects

  @fx Module.concat(__MODULE__, Fx)
  @log Module.concat(__MODULE__, Log)

  defmodule Gate do
    @moduledoc "Health gate counting into the lane effects agent and the ordered phase log."
    def pre_check(_arguments, _context) do
      AshPPlan.Reactor.Durable.HealthGateWiringTest.append(:pre_check)
      Effects.run(AshPPlan.Reactor.Durable.HealthGateWiringTest.Fx, :pre_check)
    end

    def post_telemetry(_value, _arguments, _context) do
      AshPPlan.Reactor.Durable.HealthGateWiringTest.append(:post_telemetry)
      Effects.run(AshPPlan.Reactor.Durable.HealthGateWiringTest.Fx, :post_telemetry)
    end
  end

  defmodule RefusingGate do
    @moduledoc "Health gate whose pre-check refuses with a typed reason."
    def pre_check(_arguments, _context) do
      AshPPlan.Reactor.Durable.HealthGateWiringTest.append(:pre_check)
      Effects.run(AshPPlan.Reactor.Durable.HealthGateWiringTest.Fx, :pre_check)
      {:error, :safety_margin_violated}
    end

    def post_telemetry(_v, _a, _c), do: :ok
  end

  defmodule Inner do
    @moduledoc "Inner step: actuation is one counted inner effect."
    use Reactor.Step

    @impl true
    def run(_arguments, _context, options) do
      AshPPlan.Reactor.Durable.HealthGateWiringTest.append(:inner_run)
      Effects.run(AshPPlan.Reactor.Durable.HealthGateWiringTest.Fx, :inner_run)
      {:ok, Keyword.get(options, :output, :payload)}
    end
  end

  defmodule UngatedInner do
    @moduledoc "Inner step for the ungated regression court."
    use Reactor.Step

    @impl true
    def run(_arguments, _context, _options) do
      AshPPlan.Reactor.Durable.HealthGateWiringTest.append(:inner_run)
      {:ok, :ungated_payload}
    end
  end

  defmodule SilentGate do
    @moduledoc "Gate module exporting neither pre_check/2 nor post_telemetry/3."
  end

  defmodule NominalDirectStep do
    def pre_check(_a, _c), do: :ok
    def actuate(args, _c), do: {:ok, {:result, args}}
    def post_telemetry(_r, _a, _c), do: :ok
  end

  defmodule RefusedDirectStep do
    def pre_check(_a, _c), do: {:error, :safety_margin_violated}
    def actuate(_a, _c), do: flunk("actuation must not run when pre_check fails")
  end

  defmodule LegacyDirectStep do
    def actuate(_a, _c), do: {:ok, :legacy_success}
  end

  @run_id "hg-wiring"

  def append(event), do: Agent.update(@log, &(&1 ++ [event]))

  def events, do: Agent.get(@log, & &1)

  defp fx_counts do
    %{
      pre_check: Effects.count(@fx, :pre_check),
      inner_run: Effects.count(@fx, :inner_run),
      post_telemetry: Effects.count(@fx, :post_telemetry)
    }
  end

  setup_all do
    # Unlinked on purpose: the setup_all process exits before tests run, and a
    # linked agent would die with it. Stopped in on_exit.
    {:ok, _} = Agent.start(fn -> %{counts: %{}, fail_after: %{}} end, name: @fx)
    {:ok, _} = Agent.start(fn -> [] end, name: @log)

    on_exit(fn ->
      Agent.stop(@fx)
      Agent.stop(@log)
    end)

    :ok
  end

  setup do
    Agent.update(@fx, &%{&1 | counts: %{}, fail_after: %{}})
    Agent.update(@log, fn _ -> [] end)
    {:ok, store} = Ets.start_link()
    {:ok, _run} = Engine.start(store, %{id: @run_id})
    Process.put(:hg_store, store)
    :ok
  end

  defp store, do: Process.get(:hg_store)

  defp context(checkpoints \\ %{}) do
    %{
      current_step: struct!(Reactor.Step, name: "gated_step", impl: Inner, arguments: []),
      durable: %{
        store: store(),
        store_module: Ets,
        run_id: @run_id,
        checkpoints: checkpoints
      }
    }
  end

  defp durable_opts,
    do: [durable_name: "gated_step", durable_inner: Inner, health_gate: Gate]

  defp refusing_opts,
    do: [durable_name: "gated_step", durable_inner: Inner, health_gate: RefusingGate]

  defp replay_context do
    cps =
      store()
      |> Ets.checkpoints(@run_id)
      |> Map.new(fn {step_key, cp} -> {step_key, cp.output} end)

    context(cps)
  end

  test "gated step admits: phases execute in order pre_check -> inner_run -> post_telemetry" do
    {:ok, out} = Checkpointed.run(%{}, context(), durable_opts())

    assert out == :payload
    assert events() == [:pre_check, :inner_run, :post_telemetry]
    assert fx_counts() == %{pre_check: 1, inner_run: 1, post_telemetry: 1}
    assert Testing.recorded(store(), @run_id, "gated_step") == :payload
  end

  test "refusal is fail-closed: typed error, zero effects, zero checkpoints" do
    result = Checkpointed.run(%{}, context(), refusing_opts())

    assert result == {:error, {:health_gate_violation, :safety_margin_violated}}
    assert events() == [:pre_check]
    assert fx_counts() == %{pre_check: 1, inner_run: 0, post_telemetry: 0}
    assert map_size(Ets.checkpoints(store(), @run_id)) == 0
  end

  test "replay bypasses all three phases (replay invariance)" do
    # Attempt 1: live execution — full lifecycle, checkpoint recorded.
    {:ok, out1} = Checkpointed.run(%{}, context(), durable_opts())
    assert events() == [:pre_check, :inner_run, :post_telemetry]
    before = fx_counts()

    # Attempt 2 (post-kill semantics: the attempt died after `record`): the store-loaded
    # checkpoint short-circuits BEFORE pre_check — no phase touches any effect.
    {:ok, out2} = Checkpointed.run(%{}, replay_context(), durable_opts())

    assert out2 == out1
    assert fx_counts() == before
    assert events() == [:pre_check, :inner_run, :post_telemetry]
  end

  test "ungated step regression: no health_gate opt -> inner runs, zero gate effects" do
    {:ok, out} =
      Checkpointed.run(%{}, context(), durable_name: "gated_step", durable_inner: UngatedInner)

    assert out == :ungated_payload
    assert events() == [:inner_run]
    assert fx_counts() == %{pre_check: 0, inner_run: 0, post_telemetry: 0}
    assert Testing.recorded(store(), @run_id, "gated_step") == :ungated_payload
  end

  test "gate module without pre_check/2 or post_telemetry/3 passes through cleanly" do
    {:ok, out} =
      Checkpointed.run(%{}, context(),
        durable_name: "gated_step",
        durable_inner: UngatedInner,
        health_gate: SilentGate
      )

    assert out == :ungated_payload
    assert events() == [:inner_run]
    assert Testing.recorded(store(), @run_id, "gated_step") == :ungated_payload
  end

  test "HealthGate.execute/4 enforces direct contract (nominal, refused, legacy, tuple, invalid)" do
    assert {:ok, {:result, %{foo: "bar"}}} =
             HealthGate.execute(
               NominalDirectStep,
               %{foo: "bar"},
               %{},
               &NominalDirectStep.actuate/2
             )

    assert {:ok, :legacy_success} =
             HealthGate.execute({NominalDirectStep, []}, %{}, %{}, fn _a, _c ->
               {:ok, :legacy_success}
             end)

    assert {:ok, :legacy_success} =
             HealthGate.execute(LegacyDirectStep, %{}, %{}, &LegacyDirectStep.actuate/2)

    assert {:error, {:refused, {:health_gate_violation, :safety_margin_violated}}} =
             HealthGate.execute(RefusedDirectStep, %{}, %{}, &RefusedDirectStep.actuate/2)

    assert {:error, {:refused, {:health_gate_invalid_impl, %{weird: true}}}} =
             HealthGate.execute(%{weird: true}, %{}, %{}, fn _a, _c -> flunk("must not run") end)
  end
end

defmodule AshPPlan.Reactor.Durable.LedgerOCELHardeningTest do
  @moduledoc """
  Hardening court for `LedgerOCEL` + `ProcessEvidence` under the burn-in workload.

  Real stores (Store.Ets, Store.Dets), real Engine, no mocks. Adversarial angles:

  1. 10k-event export memory profile — no leak, no unbounded accumulator.
  2. Export under concurrent appends — every snapshot is valid OCEL JSON, unique event ids,
     non-decreasing seqs (no torn digest, no seq gaps).
  3. Digest stability — same standing content yields the same digest across repeated calls,
     across Ets and Dets stores, and across map-key insertion order in checkpoint outputs.
  4. Malformed attributes — map/tuple/struct attribute values export instead of crashing
     (fix-forward: `value_to_s/1` inspect fallback in `ProcessEvidence.export/2`).
  5. Duplicate seqs, nil outputs and non-terminal runs don't break export/digest.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Reactor.Durable.LedgerOCEL
  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.Reactor.Durable.Store.Ets

  @subject "ni:///sha-512;" <> String.duplicate("A", 86)
  @ets_name AshPPlan.Reactor.Durable.LedgerOCELHardeningTest.Ets

  setup do
    {:ok, ets} = Ets.start_link(name: @ets_name)

    on_exit(fn ->
      case GenServer.whereis(@ets_name) do
        nil -> :ok
        pid -> stop_quiet(pid)
      end
    end)

    %{ets: ets}
  end

  # -- fixtures --------------------------------------------------------------------------------

  defp dets_store(tag \\ :plain, variant \\ 0) do
    path = dets_path_for(tag, variant)
    {:ok, pid} = Dets.start_link(path: path)

    on_exit(fn ->
      stop_quiet(pid)
      File.rm(path)
    end)

    pid
  end

  defp dets_path_for(tag, variant) do
    Path.join(
      System.tmp_dir!(),
      "ash_pplan_ocel_hard_#{tag}_#{variant}_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
    )
  end

  defp stop_quiet(pid) do
    if Process.alive?(pid) do
      try do
        GenServer.stop(pid)
      rescue
        _ -> :ok
      catch
        :exit, _ -> :ok
      end
    end
  end

  defp populate(store, store_module, id, n, key_order \\ :forward) do
    {:ok, _} = store_module.start_run(store, %{id: id, model: :m, bindings: %{a: 1}})

    outputs =
      case key_order do
        :forward -> for i <- 1..n, do: Map.new([{:z, i}, {:a, i}])
        :reverse -> for i <- 1..n, do: Map.new([{:a, i}, {:z, i}])
      end

    for i <- 1..n do
      store_module.record(store, id, "k#{i}", "step#{i}", Enum.at(outputs, i - 1), %{
        impl: Foo,
        args: %{}
      })
    end

    store_module.transition(store, id, [:pending], :completed, %{})
    :ok
  end

  defp synthetic_events(n) do
    for i <- 1..n do
      %Event{
        id: "run:x/#{i}",
        activity: "task_succeeded",
        timestamp: ~U[2026-01-01 00:00:00.000Z],
        objects: [{"WorkflowRun", "run:x", "run"}, {"Step", "step:#{i}", "step"}],
        attributes: %{task: "step#{i}", seq: i, output_digest: String.duplicate("ab", 32)},
        subject_id: @subject
      }
    end
  end

  # -- 1. 10k-event export memory profile ------------------------------------------------------

  @tag :burn_in
  @tag :slow
  test "10k-event export: bounded process-memory delta, no unbounded accumulator" do
    events = synthetic_events(10_000)

    :erlang.garbage_collect()
    {_, before} = Process.info(self(), :memory)

    assert {:ok, json} = ProcessEvidence.export(events, :ocel2_json)

    :erlang.garbage_collect()
    {_, after_b} = Process.info(self(), :memory)

    assert byte_size(json) > 1_000_000
    assert %{"events" => evs} = Jason.decode!(json)
    assert length(evs) == 10_000

    # retained delta after GC is the result itself plus noise; a leak or an unbounded
    # intermediate accumulator would retain an order of magnitude more
    assert after_b - before < 64 * 1024 * 1024
  end

  @tag :burn_in
  @tag :slow
  test "LedgerOCEL over a 10k-checkpoint run: events, export and digest all complete" do
    store = @ets_name
    populate(store, Ets, "burn10k", 10_000)

    assert {:ok, events} = LedgerOCEL.events(store, "burn10k")
    assert length(events) == 10_002

    seqs = Enum.map(events, & &1.attributes[:seq])
    assert seqs == Enum.sort(seqs)

    assert {:ok, json} = LedgerOCEL.export(store, "burn10k")
    assert {:ok, d1} = LedgerOCEL.digest(store, "burn10k")
    assert {:ok, d2} = LedgerOCEL.digest(store, "burn10k")
    assert d1 == d2

    assert {:ok, parsed} = Jason.decode(json)
    assert length(parsed["events"]) == 10_002
  end

  # -- 2. export under concurrent appends ------------------------------------------------------

  @tag :burn_in
  test "export stays consistent while checkpoints append concurrently" do
    store = @ets_name
    {:ok, _} = Ets.start_run(store, %{id: "race1", model: :m, bindings: %{}})
    parent = self()

    appender =
      spawn(fn ->
        for i <- 1..2_000 do
          Ets.record(store, "race1", "k#{i}", "step#{i}", %{i: i}, %{impl: Foo, args: %{}})
        end

        send(parent, :appends_done)
      end)

    exports =
      Stream.repeatedly(fn -> LedgerOCEL.export(store, "race1") end)
      |> Stream.take_while(fn _ -> Process.alive?(appender) end)
      |> Enum.to_list()

    got =
      receive do
        msg -> msg
      after
        30_000 -> flunk("appender never signalled completion")
      end

    assert got == :appends_done

    assert exports != []

    for {:ok, json} <- exports do
      assert {:ok, %{"events" => evs}} = Jason.decode(json)

      ids = Enum.map(evs, & &1["id"])
      assert ids == Enum.uniq(ids)

      seqs =
        for e <- evs,
            %{"value" => s} <-
              Enum.filter(e["attributes"], &(&1["name"] == "seq")),
            do: String.to_integer(s)

      assert seqs == Enum.sort(seqs)
    end

    assert {:ok, events} = LedgerOCEL.events(store, "race1")
    assert length(events) == 2_001
  end

  # -- 3. digest stability ---------------------------------------------------------------------

  test "digest is stable across repeated calls, stores and map-key insertion order" do
    # one fresh store per variant, same run id everywhere, so run-bound event ids do not
    # leak into the comparison
    results =
      for {mod, tag} <- [{Ets, :e}, {Dets, :d}], key_order <- [:forward, :reverse] do
        {:ok, store} =
          if mod == Ets do
            Ets.start_link()
          else
            path = dets_path_for(tag, key_order)
            on_exit(fn -> File.rm(path) end)
            Dets.start_link(path: path)
          end

        on_exit(fn -> stop_quiet(store) end)
        populate(store, mod, "dsame", 3, key_order)
        {:ok, d} = LedgerOCEL.digest(store, "dsame")
        {:ok, j} = LedgerOCEL.export(store, "dsame")
        {d, j}
      end

    {digests, jsons} = Enum.unzip(results)
    assert Enum.count(Enum.uniq(digests)) == 1

    # `time` fields are export-time by design; compare everything else
    assert Enum.count(Enum.uniq(Enum.map(jsons, &strip_times/1))) == 1
  end

  test "digest tracks a change to the standing set" do
    store = @ets_name
    {:ok, _} = Ets.start_run(store, %{id: "dig1", model: :m, bindings: %{}})
    Ets.record(store, "dig1", "k1", "step1", %{x: 1}, %{impl: Foo, args: %{}})
    {:ok, before} = LedgerOCEL.digest(store, "dig1")

    Ets.record(store, "dig1", "k2", "step2", %{changed: true}, %{impl: Foo, args: %{}})
    {:ok, after_b} = LedgerOCEL.digest(store, "dig1")
    refute before == after_b
  end

  test "nil checkpoint outputs export and digest cleanly" do
    store = @ets_name
    {:ok, _} = Ets.start_run(store, %{id: "nilout", model: :m, bindings: %{}})
    Ets.record(store, "nilout", "k1", "step1", nil, %{impl: Foo, args: %{}})
    Ets.transition(store, "nilout", [:pending], :completed, %{})

    assert {:ok, events} = LedgerOCEL.events(store, "nilout")
    assert Enum.any?(events, &(&1.activity == "task_succeeded"))

    assert {:ok, json} = LedgerOCEL.export(store, "nilout")
    assert json =~ "output_digest"
  end

  # -- 4. malformed attributes -----------------------------------------------------------------

  test "map/tuple attribute values export instead of crashing" do
    events = [
      %Event{
        id: "run:m/1",
        activity: "task_succeeded",
        timestamp: ~U[2026-01-01 00:00:00.000Z],
        objects: [{"WorkflowRun", "run:m", "run"}],
        attributes: %{task: "t", seq: 1, payload: %{nested: %{a: 1}}, tup: {:x, 1}},
        subject_id: @subject
      }
    ]

    assert {:ok, json} = ProcessEvidence.export(events, :ocel2_json)
    assert {:ok, %{"events" => [ev]}} = Jason.decode(json)
    assert Enum.any?(ev["attributes"], &(&1["name"] == "payload" and &1["value"] =~ "nested"))
  end

  test "nil subject_id and nil attribute values export without crashing" do
    events = [
      %Event{
        id: "run:n/1",
        activity: "run_started",
        timestamp: ~U[2026-01-01 00:00:00.000Z],
        objects: [{"WorkflowRun", "run:n", "run"}],
        attributes: %{plan: nil, seq: 0},
        subject_id: nil
      }
    ]

    assert {:ok, json} = ProcessEvidence.export(events, :ocel2_json)
    assert {:ok, %{"events" => [ev]}} = Jason.decode(json)
    assert Enum.any?(ev["attributes"], &(&1["name"] == "plan"))
  end

  # -- 5. duplicate seqs / lifecycle edges -----------------------------------------------------

  test "duplicate seq values across events export and keep event ids unique" do
    events =
      for tag <- [:a, :b] do
        %Event{
          id: "run:d/#{tag}",
          activity: "task_succeeded",
          timestamp: ~U[2026-01-01 00:00:00.000Z],
          objects: [{"WorkflowRun", "run:d", "run"}],
          attributes: %{task: to_string(tag), seq: 5},
          subject_id: @subject
        }
      end

    assert {:ok, json} = ProcessEvidence.export(events, :ocel2_json)
    assert {:ok, %{"events" => evs}} = Jason.decode(json)
    assert length(evs) == 2

    ids = Enum.map(evs, & &1["id"])
    assert ids == Enum.uniq(ids)
  end

  test "non-terminal run exports without run_ended; completed run carries seq = max + 1" do
    store = @ets_name
    {:ok, _} = Ets.start_run(store, %{id: "nt1", model: :m, bindings: %{}})
    Ets.record(store, "nt1", "k1", "step1", %{x: 1}, %{impl: Foo, args: %{}})

    assert {:ok, events} = LedgerOCEL.events(store, "nt1")
    refute Enum.any?(events, &(&1.activity == "run_ended"))

    assert {:ok, _} = Ets.transition(store, "nt1", [:pending], :completed, %{})
    assert {:ok, events2} = LedgerOCEL.events(store, "nt1")

    assert [%{activity: "run_ended", attributes: %{seq: 3}}] =
             Enum.filter(events2, &(&1.activity == "run_ended"))
  end

  test "Dets-backed run exports identically across a store restart on the same file" do
    store = dets_store()
    populate(store, Dets, "persist1", 5)
    {:ok, d_before} = LedgerOCEL.digest(store, "persist1")
    {:ok, j_before} = LedgerOCEL.export(store, "persist1")
    path = :sys.get_state(store).path

    GenServer.stop(store)
    {:ok, store2} = Dets.start_link(path: path)
    on_exit(fn -> stop_quiet(store2) end)

    # digest covers {id, activity, attributes} only, so it is byte-stable across restarts;
    # the export's `time` fields are export-time by design, so compare it time-stripped
    assert {:ok, ^d_before} = LedgerOCEL.digest(store2, "persist1")

    assert {:ok, j_after} = LedgerOCEL.export(store2, "persist1")
    assert strip_times(j_before) == strip_times(j_after)
  end

  defp strip_times(json) do
    json
    |> Jason.decode!()
    |> update_in(["events"], fn evs ->
      Enum.map(evs, &Map.delete(&1, "time"))
    end)
    |> Jason.encode!()
  end
end
