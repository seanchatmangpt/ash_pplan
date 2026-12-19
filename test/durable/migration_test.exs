defmodule AshPPlan.Reactor.Durable.MigrationTest do
  @moduledoc """
  Court: `Migration` over the real `Store.Ets`, real Reactor and the real engine.

  A parked run's workflow is renamed through subject correspondence and the run is driven to
  completion; the effect counters (an `Effects` agent outside every runner) prove the renamed
  step replayed instead of running again. Also: idempotent apply, the ledger entry in the run
  context, and the `ProcessEvidence` events / OCEL2 export of the migration.

  Anti-vacuity mutations: make `rekey!/4` skip the `record` call -> "rename replays" fails
  (observe runs twice); drop the `:migrations` update in `switch/7` -> the ledger test fails;
  make `do_apply/5` ignore `current == plan.new_subject` -> the idempotence test fails.
  """
  use ExUnit.Case, async: false

  Code.require_file("lane_b_fixture.exs", __DIR__)

  alias AshPPlan.Durable.LaneBFx
  alias AshPPlan.ProcessEvidence
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Migration, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets

  setup do
    LaneBFx.install_adapter!()
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    name = :"mig_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = AshPPlan.Test.Effects.start_link(name: name)
    {:ok, store} = Ets.start_link()
    {:ok, store: store, fx: name}
  end

  # The linear model with `observe` renamed to `observe_frontier`.
  defp renamed_model, do: LaneBFx.renamed_model()

  defp parked(store, fx, id) do
    {:ok, _} = Engine.start(store, LaneBFx.attrs(id, fx, kinds: %{integrate: :await}))
    assert {:parked, :waiting} = Engine.attempt(store, id)
    assert LaneBFx.counts(fx) == %{observe: 1, select: 1, execute: 1}
  end

  defp plan!(old, new, opts) do
    assert {:ok, plan} = Migration.plan(old, new, opts)
    plan
  end

  test "plan maps renamed tasks through subject correspondence" do
    plan = plan!(LaneBFx.model(:linear), renamed_model(), renames: %{observe: :observe_frontier})

    assert plan.mapping[:observe] == :observe_frontier
    assert plan.mapping[:select] == :select
    assert plan.renames == %{observe: :observe_frontier}
    assert plan.removed == [] and plan.added == []
    assert plan.old_subject != plan.new_subject
    step = Enum.find(plan.steps, &(&1.old_task == :observe))
    assert step.new_key == AshPPlan.Reactor.Durable.Key.for_name(step.new_name)
    assert step.new_key != step.old_key
  end

  test "a renamed step replays instead of re-running", %{store: store, fx: fx} do
    parked(store, fx, "r1")
    plan = plan!(LaneBFx.model(:linear), renamed_model(), renames: %{observe: :observe_frontier})

    assert {:ok, %{status: :migrated, entry: entry}} = Migration.apply(store, "r1", plan)
    assert [%{task: :observe, to_task: :observe_frontier}] = entry.rekeyed

    run = Engine.fetch(store, "r1")
    assert run.status == :waiting
    assert Enum.any?(run.model.tasks, &(&1.id == :observe_frontier))
    assert Enum.any?(Testing.tape(store, "r1"), &String.ends_with?(&1, "step-observe_frontier\""))
    refute Enum.any?(Testing.tape(store, "r1"), &String.ends_with?(&1, "step-observe\""))

    {:ok, _} = Engine.signal(store, "r1", "go", :now)
    assert [{"r1", {:completed, _}}] = Testing.drain(store)
    assert LaneBFx.counts(fx) == %{observe: 1, select: 1, execute: 1, verify: 1}
  end

  test "apply is idempotent", %{store: store, fx: fx} do
    parked(store, fx, "i1")
    plan = plan!(LaneBFx.model(:linear), renamed_model(), renames: %{observe: :observe_frontier})

    assert {:ok, %{status: :migrated}} = Migration.apply(store, "i1", plan)
    before = Engine.fetch(store, "i1")
    tape = Testing.tape(store, "i1")

    assert {:ok, %{status: :already_applied, entry: %{to: to}}} =
             Migration.apply(store, "i1", plan)

    assert to == plan.new_subject

    again = Engine.fetch(store, "i1")
    assert again.model == before.model and again.bindings == before.bindings
    assert again.context == before.context
    assert length(again.context.migrations) == 1
    assert Testing.tape(store, "i1") == tape
  end

  test "migration is recorded in the ledger and in process evidence", %{store: store, fx: fx} do
    parked(store, fx, "e1")
    plan = plan!(LaneBFx.model(:linear), renamed_model(), renames: %{observe: :observe_frontier})
    {:ok, _} = Migration.apply(store, "e1", plan)

    run = Engine.fetch(store, "e1")

    assert [%{from: from, to: to, renames: %{observe: :observe_frontier}}] =
             run.context.migrations

    assert from == plan.old_subject and to == plan.new_subject

    events = Migration.evidence(run)
    assert Enum.map(events, & &1.activity) == ["workflow_migrated", "task_rekeyed"]
    assert Enum.all?(events, &(&1.subject_id == plan.new_subject))

    assert {:ok, json} = ProcessEvidence.export(events, :ocel2_json)
    assert json =~ "workflow_migrated" and json =~ "task_rekeyed"
    assert json =~ plan.new_subject
  end
end

defmodule AshPPlan.Reactor.Durable.CrashStore do
  @moduledoc """
  A real `AshPPlan.Reactor.Durable.Store` that delegates every callback to the ETS store and, at
  one armed phase boundary, kills the attempt process outright (`Process.exit(pid, :kill)`).

  This is a hand-written implementation of the store interface, not a mock: all state lives in the
  real ETS store, nothing is stubbed or call-counted. The kill plan lives in a named Agent so it is
  data shared by the test and the (killed) attempt. Phases: `:after_claim`, `:after_record`,
  `:after_park`, `:before_release_claim`; `nth` fires on the nth occurrence of the phase.
  """
  @behaviour AshPPlan.Reactor.Durable.Store

  alias AshPPlan.Reactor.Durable.Key
  alias AshPPlan.Reactor.Durable.Store.Ets

  @plan __MODULE__.Plan

  def start_plan, do: Agent.start_link(fn -> %{} end, name: @plan)

  @doc "Arm one kill. The attempt process (`victim`) is killed at the nth `phase` boundary."
  def arm(phase, nth, victim),
    do: Agent.update(@plan, fn _ -> %{phase: phase, left: nth, victim: victim, fired: false} end)

  def set_victim(victim), do: Agent.update(@plan, &Map.put(&1, :victim, victim))
  def fired?, do: Agent.get(@plan, &Map.get(&1, :fired, false))
  def disarm, do: Agent.update(@plan, fn _ -> %{} end)

  defp point(phase) do
    victim =
      Agent.get_and_update(@plan, fn
        %{phase: ^phase, left: 1, victim: v} = p -> {v, %{p | phase: nil, fired: true}}
        %{phase: ^phase, left: n} = p -> {nil, %{p | left: n - 1}}
        p -> {nil, p}
      end)

    if victim do
      Process.exit(victim, :kill)
      # If the victim is another process, make sure the caller does not run on past the boundary.
      if victim != self() do
        ref = make_ref()

        receive do
          {:halt_forever, ^ref} -> :ok
        end
      end
    end

    :ok
  end

  defdelegate start_run(s, a), to: Ets
  defdelegate get_run(s, id), to: Ets
  defdelegate list_runs(s), to: Ets
  defdelegate transition(s, id, from, to, attrs), to: Ets
  defdelegate checkpoints(s, id), to: Ets
  defdelegate standing(s, id), to: Ets
  defdelegate claim_undo(s, id, key, now), to: Ets
  defdelegate mark_undone(s, id, key, now), to: Ets
  defdelegate release_undo(s, id, key), to: Ets
  defdelegate deliver_signal(s, id, name, payload), to: Ets
  defdelegate take_signal(s, id, name, key, label, meta, now), to: Ets
  defdelegate pending_signal(s, id, name), to: Ets
  defdelegate consume_signal(s, sid, now), to: Ets
  defdelegate get_waiter(s, id, name), to: Ets
  defdelegate waiters(s, id), to: Ets
  defdelegate release(s, id, name), to: Ets
  defdelegate release_all(s, id), to: Ets
  defdelegate signals(s, id), to: Ets

  @impl true
  def claim(s, id, claimer, lease, now) do
    result = Ets.claim(s, id, claimer, lease, now)
    with {:ok, _} <- result, do: point(:after_claim)
    result
  end

  @impl true
  def release_claim(s, id, claimer) do
    point(:before_release_claim)
    Ets.release_claim(s, id, claimer)
  end

  @impl true
  def record(s, id, key, label, output, meta) do
    result = Ets.record(s, id, key, label, output, meta)

    with {:ok, _} <- result do
      unless Key.intent_row?(%{label: label}), do: point(:after_record)
    end

    result
  end

  @impl true
  def park(s, id, name, kind, deadline, opts) do
    result = Ets.park(s, id, name, kind, deadline, opts)
    point(:after_park)
    result
  end
end

defmodule AshPPlan.Reactor.Durable.PhaseKillTest do
  @moduledoc """
  Kill-at-each-phase-boundary court for the durable engine.

  An attempt process is killed (untrappable) at four boundaries: right after the claim is taken,
  right after a checkpoint is recorded, right after the waiter is parked but before the run status
  is written, and right before the claim is released. After each kill the court lets the lease
  lapse (test clock), delivers the human-release signal and drains the engine. Convergence means:
  the run reaches `:completed`, every consequential effect (`admit`, `authorize`, `commit`) ran
  exactly once, and the standing tape holds each step exactly once.

  Anti-vacuity: (1) every scenario asserts the kill actually fired (a plan that never fires
  fails); (2) a second run of the same plan under a fresh id repeats the effects (counters reach
  2), proving the exactly-once assertion can fail.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.{Clock, CrashStore, Engine, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  @lease_lapse_ms 3_600_000

  setup do
    DurableFx.install_adapter!()
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, store} = Ets.start_link()
    {:ok, _} = Effects.start_link()
    {:ok, _} = CrashStore.start_plan()
    {:ok, store: store}
  end

  defp attempt_killed(store, run_id, phase, nth) do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        send(parent, {:victim, self()})
        CrashStore.arm(phase, nth, self())
        Engine.attempt(store, run_id, store_module: CrashStore)
        send(parent, :attempt_survived)
      end)

    assert_receive {:DOWN, ^ref, :process, ^pid, reason}, 15_000
    reason
  end

  defp converge(store, run_id) do
    CrashStore.disarm()
    Clock.advance(@lease_lapse_ms)
    # a completed run lawfully refuses new signals (terminal gate)
    case Engine.signal(store, run_id, DurableFx.signal_name(), :approved) do
      {:ok, _} -> :ok
      {:error, {:run_terminal, :completed}} -> :ok
    end

    Testing.drain(store, store_module: CrashStore, max_rounds: 20)
  end

  defp assert_converged(store, run_id) do
    assert Testing.status(store, run_id) == :completed
    assert Effects.all() == %{admit: 1, authorize: 1, commit: 1}
    tape = Testing.tape(store, run_id)
    assert length(tape) == length(Enum.uniq(tape)), "a step is standing twice: #{inspect(tape)}"
    assert length(tape) == 4
  end

  # {phase, nth, whether the signal is delivered before the killed attempt}
  scenarios = [
    {:after_claim, 1, :signal_after},
    {:after_claim, 1, :signal_before},
    {:after_record, 1, :signal_after},
    {:after_record, 2, :signal_after},
    {:after_park, 1, :signal_after},
    {:before_release_claim, 1, :signal_after},
    {:before_release_claim, 1, :signal_before}
  ]

  for {phase, nth, order} <- scenarios do
    test "killed #{phase} (##{nth}, #{order}): state converges, no effect repeats", %{
      store: store
    } do
      phase = unquote(phase)
      id = "kill-#{phase}-#{unquote(nth)}-#{unquote(order)}"
      {:ok, _} = Engine.start(store, DurableFx.attrs(id))

      if unquote(order) == :signal_before do
        {:ok, _} = Engine.signal(store, id, DurableFx.signal_name(), :approved)
      end

      assert :killed = attempt_killed(store, id, phase, unquote(nth))
      assert CrashStore.fired?(), "kill plan never fired at #{phase}"
      refute_received :attempt_survived

      # The killed attempt left a non-terminal run behind, except when the outcome was already
      # written and only the claim release was lost (completed is then legitimate and absorbing).
      if unquote(phase) == :before_release_claim and unquote(order) == :signal_before do
        assert Testing.status(store, id) == :completed
      else
        refute Testing.status(store, id) in [:completed, :failed, :cancelled]
      end

      converge(store, id)
      assert_converged(store, id)
    end
  end

  test "a terminal run is not re-run after a late kill", %{store: store} do
    id = "kill-terminal"
    {:ok, _} = Engine.start(store, DurableFx.attrs(id))
    {:ok, _} = Engine.signal(store, id, DurableFx.signal_name(), :approved)
    Testing.drain(store, store_module: CrashStore)
    assert Testing.status(store, id) == :completed

    counts = Effects.all()
    assert Engine.attempt(store, id, store_module: CrashStore) == :ended
    assert Effects.all() == counts
  end

  test "anti-vacuity: a fresh run of the same plan repeats the effects", %{store: store} do
    {:ok, _} = Engine.start(store, DurableFx.attrs("fresh-a"))
    {:ok, _} = Engine.signal(store, "fresh-a", DurableFx.signal_name(), :approved)
    Testing.drain(store, store_module: CrashStore)
    assert Effects.all() == %{admit: 1, authorize: 1, commit: 1}

    {:ok, _} = Engine.start(store, DurableFx.attrs("fresh-b"))
    {:ok, _} = Engine.signal(store, "fresh-b", DurableFx.signal_name(), :approved)
    Testing.drain(store, store_module: CrashStore)
    assert Effects.all() == %{admit: 2, authorize: 2, commit: 2}
  end

  test "anti-vacuity: an unarmed plan does not kill", %{store: store} do
    {:ok, _} = Engine.start(store, DurableFx.attrs("unarmed"))
    CrashStore.disarm()
    assert {:parked, _} = Engine.attempt(store, "unarmed", store_module: CrashStore)
    refute CrashStore.fired?()
  end
end
