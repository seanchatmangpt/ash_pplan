defmodule AshPPlan.Test.Chaos.Counter do
  @moduledoc """
  Per-scenario effect counter: an unnamed `Agent` that outlives every simulated crash. Steps hold
  its pid in their options (data), so each scenario owns an isolated counter and no atom is minted.
  """

  @spec start_link() :: Agent.on_start()
  def start_link, do: Agent.start_link(fn -> %{} end)

  @doc "Bump `key`; returns the new count."
  @spec bump(pid(), term()) :: pos_integer()
  def bump(pid, key),
    do:
      Agent.get_and_update(pid, fn m ->
        n = Map.get(m, key, 0) + 1
        {n, Map.put(m, key, n)}
      end)

  @spec all(pid()) :: map()
  def all(pid), do: Agent.get(pid, & &1)

  @doc "Counts of consequential effects only (keys shaped `{:t, index}`), poll checks excluded."
  @spec effects(pid()) :: %{{:t, non_neg_integer()} => pos_integer()}
  def effects(pid), do: pid |> all() |> Map.filter(fn {k, _} -> match?({:t, _}, k) end)
end

defmodule AshPPlan.Test.Chaos.Effect do
  @moduledoc "Counting effect step for chaos workflows; `options[:effect]` is the counter key."
  use Reactor.Step

  @impl true
  def run(_arguments, _context, options) do
    effect = Keyword.fetch!(options, :effect)
    n = AshPPlan.Test.Chaos.Counter.bump(Keyword.fetch!(options, :effects), effect)
    {:ok, {effect, n}}
  end
end

defmodule AshPPlan.Test.Chaos.Cond do
  @moduledoc "Poll condition for chaos workflows: satisfied from the `k`th+1 check onward."

  @spec ready(map(), map(), pid(), non_neg_integer(), non_neg_integer()) ::
          {:ok, :ready} | :not_yet
  def ready(_arguments, _context, counter, index, k) do
    if AshPPlan.Test.Chaos.Counter.bump(counter, {:poll, index}) > k,
      do: {:ok, :ready},
      else: :not_yet
  end
end

defmodule AshPPlan.Test.Chaos.Adapter do
  @moduledoc "Test adapter mapping chaos ops to counting, Await and Poll steps."
  @behaviour AshPPlan.Reactor.Adapter

  alias AshPPlan.Reactor.Durable.Steps
  alias AshPPlan.Test.Chaos.Effect

  @impl true
  def id, do: :chaos_fx
  @impl true
  def available?, do: true
  @impl true
  def ops, do: [:count, :await, :poll]

  @impl true
  def step(op, options) do
    table = %{
      count: {Effect, []},
      await: {Steps.Await, [timeout: nil]},
      poll: {Steps.Poll, []}
    }

    AshPPlan.Reactor.Adapter.resolve(__MODULE__, table, op, options)
  end
end

defmodule AshPPlan.Test.Chaos.Store do
  @moduledoc """
  A real `AshPPlan.Reactor.Durable.Store` that delegates every callback to the ETS store and, at
  one armed phase boundary, kills the attempt process outright (`Process.exit(pid, :kill)`).
  Hand-written store implementation for the chaos suite (same shape as the phase-kill court).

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
  def stop_plan, do: if(Process.whereis(@plan), do: Agent.stop(@plan), else: :ok)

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
      if victim != self(), do: Process.sleep(:infinity)
    end

    :ok
  end

  @impl true
  def start_run(s, a), do: Ets.start_run(s, a)
  @impl true
  def get_run(s, id), do: Ets.get_run(s, id)
  @impl true
  def list_runs(s), do: Ets.list_runs(s)
  @impl true
  def transition(s, id, from, to, attrs), do: Ets.transition(s, id, from, to, attrs)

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
  def checkpoints(s, id), do: Ets.checkpoints(s, id)
  @impl true
  def standing(s, id), do: Ets.standing(s, id)

  @impl true
  def record(s, id, key, label, output, meta) do
    result = Ets.record(s, id, key, label, output, meta)

    with {:ok, _} <- result do
      unless Key.intent_row?(%{label: label}), do: point(:after_record)
    end

    result
  end

  @impl true
  def claim_undo(s, id, key, now), do: Ets.claim_undo(s, id, key, now)
  @impl true
  def mark_undone(s, id, key, now), do: Ets.mark_undone(s, id, key, now)
  @impl true
  def release_undo(s, id, key), do: Ets.release_undo(s, id, key)
  @impl true
  def deliver_signal(s, id, name, payload), do: Ets.deliver_signal(s, id, name, payload)
  @impl true
  def pending_signal(s, id, name), do: Ets.pending_signal(s, id, name)
  @impl true
  def consume_signal(s, sid, now), do: Ets.consume_signal(s, sid, now)

  @impl true
  def take_signal(s, id, name, step_key, label, meta, now),
    do: Ets.take_signal(s, id, name, step_key, label, meta, now)

  @impl true
  def park(s, id, name, kind, deadline, opts) do
    result = Ets.park(s, id, name, kind, deadline, opts)
    point(:after_park)
    result
  end

  @impl true
  def get_waiter(s, id, name), do: Ets.get_waiter(s, id, name)
  @impl true
  def waiters(s, id), do: Ets.waiters(s, id)
  @impl true
  def release(s, id, name), do: Ets.release(s, id, name)
  @impl true
  def release_all(s, id), do: Ets.release_all(s, id)
  @impl true
  def signals(s, id), do: Ets.signals(s, id)
end

defmodule AshPPlan.Test.Chaos.Generators do
  @moduledoc """
  Hand-written StreamData generators for chaos scenarios. A scenario is plain data:

      %{tasks: [%{kind: :count | :await | :poll, deps: [index], k: poll_checks}], ops: [op]}

  with ops `:attempt`, `{:kill, phase, nth}`, `{:signal, task_index}` (an early, late or duplicate
  delivery depending on when it lands), `{:advance, ms}` (clock jump, may cross the claim lease)
  and `:cancel`. The workflow is a DAG of 1-8 tasks; deps only point at earlier indexes.
  """
  use ExUnitProperties
  import StreamData

  @phases [:after_claim, :after_record, :after_park, :before_release_claim]

  @spec scenario() :: StreamData.t(map())
  def scenario do
    bind(integer(1..8), fn n ->
      bind(tasks(n), fn tasks ->
        map(list_of(op(tasks), max_length: 10), fn ops -> %{tasks: tasks, ops: ops} end)
      end)
    end)
  end

  @spec tasks(pos_integer()) :: StreamData.t([map()])
  def tasks(n) do
    0..(n - 1)
    |> Enum.map(fn i ->
      gen all(
            kind <-
              frequency([{4, constant(:count)}, {2, constant(:await)}, {1, constant(:poll)}]),
            picks <- list_of(boolean(), length: i),
            k <- integer(0..3)
          ) do
        deps = for {true, d} <- Enum.zip(picks, 0..(i - 1)//1), do: d
        %{kind: kind, deps: deps, k: k}
      end
    end)
    |> fixed_list()
    |> map(&single_sink/1)
  end

  # Known defect (lane m3 unresolved): `Subject.observe/3` crashes on the multi-terminal
  # `{:ash_pplan, :return}` collector step, so workflows keep exactly one terminal: the last task
  # absorbs every task nothing depends on.
  defp single_sink(tasks) do
    last = length(tasks) - 1
    used = tasks |> Enum.flat_map(& &1.deps) |> MapSet.new()
    sinks = for i <- 0..(last - 1)//1, not MapSet.member?(used, i), do: i
    List.update_at(tasks, last, &%{&1 | deps: Enum.uniq(&1.deps ++ sinks)})
  end

  defp op(tasks) do
    awaits = for {%{kind: :await}, i} <- Enum.with_index(tasks), do: i

    base = [
      {4, constant(:attempt)},
      {3, map({member_of(@phases), integer(1..3)}, fn {p, n} -> {:kill, p, n} end)},
      {3, map(integer(1..120_000), &{:advance, &1})},
      {1, constant(:cancel)}
    ]

    signals = if awaits == [], do: [], else: [{4, map(member_of(awaits), &{:signal, &1})}]
    frequency(base ++ signals)
  end
end

defmodule AshPPlan.Test.Chaos.Invariants do
  @moduledoc """
  The invariants a chaos observation (see `AshPPlan.Test.Chaos.Harness.run/1`) must satisfy. Each
  `check/2` answers `:ok` or `{:error, reason}`; the property modules in `test/durable/chaos/`
  are generated from `priv/ggen/ash-pplan-durable-chaos-pack/ontology.ttl`, which names these ids.

  `invariant_ids/0` is the single list the generated suite is checked against.
  """

  @ids ~w(at_most_once replay_identity terminal_absorbing no_lost_wakeup standing_unique cancel_sticky)a

  @spec invariant_ids() :: [atom()]
  def invariant_ids, do: @ids

  @spec check(atom(), map()) :: :ok | {:error, term()}
  def check(:at_most_once, o) do
    bad = Enum.filter(o.final_counts, fn {_, n} -> n > 1 end)
    over_trace = for %{counts: c} <- o.trace, {k, n} <- c, n > 1, do: {k, n}

    if bad == [] and over_trace == [],
      do: :ok,
      else: {:error, {:effect_repeated, bad ++ over_trace}}
  end

  def check(:replay_identity, %{final_status: :completed} = o) do
    b = o.before_probe
    a = o.after_probe

    cond do
      a.counts != b.counts -> {:error, {:replay_reexecuted, b.counts, a.counts}}
      a.outputs != b.outputs -> {:error, {:replay_outputs_differ, b.outputs, a.outputs}}
      true -> :ok
    end
  end

  def check(:replay_identity, _), do: :ok

  def check(:terminal_absorbing, o) do
    cond do
      not o.terminal? ->
        {:error, {:not_terminal_after_heal, o.final_status, o.drain_rounds}}

      o.after_probe != o.before_probe ->
        {:error, {:terminal_changed, o.before_probe, o.after_probe}}

      true ->
        :ok
    end
  end

  def check(:no_lost_wakeup, %{cancel: nil} = o) do
    w = o.wake

    cond do
      o.final_status != :completed ->
        {:error, {:stuck, o.final_status, o.wake, o.drain_rounds}}

      not (w.status in [:completed, :failed, :cancelled] or w.runnable or w.poll_waiters > 0) ->
        {:error, {:signals_delivered_but_not_runnable, w}}

      true ->
        :ok
    end
  end

  def check(:no_lost_wakeup, _), do: :ok

  def check(:standing_unique, o) do
    keys = o.after_probe.step_keys
    tapes = [o.final_tape | Enum.map(o.trace, & &1.tape)]

    cond do
      length(keys) != length(Enum.uniq(keys)) ->
        {:error, {:duplicate_step_keys, keys}}

      Enum.any?(tapes, &(length(&1) != length(Enum.uniq(&1)))) ->
        {:error, {:duplicate_standing, tapes}}

      true ->
        :ok
    end
  end

  def check(:cancel_sticky, %{cancel: nil}), do: :ok

  def check(:cancel_sticky, o) do
    after_cancel = o.trace |> Enum.drop_while(&is_nil(&1.cancel))

    bad =
      Enum.reject(
        after_cancel,
        &(&1.status in [:cancelling, :unwinding, :cancelled, :unwind_blocked])
      )

    cond do
      bad != [] ->
        {:error, {:cancel_overwritten, Enum.map(bad, &{&1.op, &1.status})}}

      o.final_status not in [:cancelled, :unwind_blocked] ->
        {:error, {:cancel_lost, o.final_status}}

      true ->
        :ok
    end
  end
end

defmodule AshPPlan.Test.Chaos.Sabotage do
  @moduledoc """
  Anti-vacuity helper: rewrites a good observation so that exactly one named invariant is
  violated. A check that still answers `:ok` for the sabotaged observation is vacuous.
  """

  @spec violate(atom(), map()) :: map()
  def violate(:at_most_once, o), do: %{o | final_counts: Map.put(o.final_counts, {:t, 0}, 2)}

  def violate(:replay_identity, o),
    do: %{o | final_status: :completed, after_probe: %{o.after_probe | counts: %{{:t, 0} => 9}}}

  def violate(:terminal_absorbing, o),
    do: %{o | after_probe: %{o.after_probe | status: :pending}}

  def violate(:no_lost_wakeup, o), do: %{o | cancel: nil, final_status: :waiting}

  def violate(:standing_unique, o),
    do: %{o | after_probe: %{o.after_probe | step_keys: [:k, :k]}}

  def violate(:cancel_sticky, o) do
    %{
      o
      | cancel: :accepted,
        trace: [%{op: :cancel, status: :completed, counts: %{}, cancel: :accepted, tape: []}],
        final_status: :completed
    }
  end
end

defmodule AshPPlan.Test.Chaos.Harness do
  @moduledoc """
  Executes one chaos scenario against the real durable engine (real `Store.Ets` behind the
  kill-capable `Chaos.Store`, real Reactor, real test `Clock`) and returns an observation map for
  `AshPPlan.Test.Chaos.Invariants`.

  Phases: (1) run the scenario's ops, taking a snapshot after each; (2) heal: disarm the kill plan,
  let the claim lease lapse, deliver every await signal never delivered, check the wake-up
  condition, drain to quiescence advancing to poll deadlines; (3) probe the terminal run: attempt,
  re-start, signal, clock jump, cancel and drain again, comparing against the pre-probe snapshot.
  """

  alias AshPPlan.Realization
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Status, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.Chaos.{Adapter, Counter, Store}
  alias AshPPlan.Workflow.Model

  @lease_lapse_ms 3_600_000
  @run_id "chaos-run"

  @doc "Register the chaos adapter for the current test; restores on exit."
  @spec install!() :: :ok
  def install! do
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), :chaos_fx, Adapter)
    )

    ExUnit.Callbacks.on_exit(fn ->
      Application.put_env(:ash_pplan, :extra_adapters, previous)
      Clock.reset()
    end)

    :ok
  end

  @doc "Number of property runs per invariant (env `ASH_PPLAN_CHAOS_RUNS`, default 20)."
  @spec runs() :: pos_integer()
  def runs do
    case Integer.parse(System.get_env("ASH_PPLAN_CHAOS_RUNS", "20")) do
      {n, _} when n > 0 -> n
      _ -> 20
    end
  end

  @spec run(map()) :: map()
  def run(scenario) do
    Clock.use_test_clock(~U[2026-01-01 00:00:00Z])
    {:ok, store} = Ets.start_link()
    {:ok, counter} = Counter.start_link()
    {:ok, _} = Store.start_plan()

    try do
      {:ok, _} = Engine.start(store, attrs(scenario, counter), store_module: Store)

      st = %{
        store: store,
        counter: counter,
        delivered: MapSet.new(),
        cancel: nil,
        trace: [],
        fired: 0
      }

      st = Enum.reduce(scenario.ops, st, &step/2)
      heal(scenario, st)
    after
      Store.stop_plan()
      if Process.alive?(counter), do: Agent.stop(counter)
    end
  end

  # -- model ---------------------------------------------------------------------------------

  def attrs(%{tasks: tasks}, counter) do
    indexed = Enum.with_index(tasks)
    ids = Enum.map(indexed, fn {_, i} -> id(i) end)

    model_tasks =
      for {t, i} <- indexed do
        %{
          id: id(i),
          capability: capability(t.kind),
          depends_on: Enum.map(t.deps, &id/1),
          authority: :construct
        }
      end

    {:ok, model} =
      Model.new(
        name: "chaos_workflow",
        goal: "chaos",
        tasks: model_tasks,
        methods: [%{id: :spine, task: :chaos, subtasks: ids}]
      )

    bindings =
      Map.new(indexed, fn {t, i} ->
        {id(i),
         %Realization{
           capability: capability(t.kind),
           provider: :chaos_fx,
           binding: %{adapter: :chaos_fx, op: t.kind},
           options: options(t, i, counter)
         }}
      end)

    %{
      id: @run_id,
      model: model,
      bindings: bindings,
      inputs: %{input: %{order: "chaos"}},
      context: %{},
      parent: nil
    }
  end

  defp options(%{kind: :count}, i, counter), do: [effects: counter, effect: {:t, i}]
  defp options(%{kind: :await}, i, _), do: [signal: signal_name(i)]

  defp options(%{kind: :poll, k: k}, i, counter),
    do: [until: {AshPPlan.Test.Chaos.Cond, :ready, [counter, i, k]}, every: 10]

  defp capability(:count), do: "Process.Count"
  defp capability(:await), do: "Event.Await"
  defp capability(:poll), do: "State.Await"

  # Generators.scenario/0 produces DAGs of 1..8 tasks (indices 0..7).
  @task_ids {:t0, :t1, :t2, :t3, :t4, :t5, :t6, :t7}

  @doc false
  def id(i) when is_integer(i) and i >= 0 and i < tuple_size(@task_ids),
    do: elem(@task_ids, i)

  @doc false
  def signal_name(i), do: "sig_#{i}"

  # -- ops -----------------------------------------------------------------------------------

  defp step(op, st), do: op |> apply_op(st) |> snap(op)

  defp apply_op(:attempt, st) do
    Engine.attempt(st.store, @run_id, store_module: Store)
    st
  end

  defp apply_op({:kill, phase, nth}, st) do
    {pid, ref} =
      spawn_monitor(fn ->
        Store.arm(phase, nth, self())
        Engine.attempt(st.store, @run_id, store_module: Store)
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, _} -> :ok
    after
      10_000 -> Process.exit(pid, :kill)
    end

    fired = if Store.fired?(), do: 1, else: 0
    Store.disarm()
    %{st | fired: st.fired + fired}
  end

  defp apply_op({:signal, i}, st) do
    # Terminal-absorbing law: a signal delivered to a terminal (e.g. cancelled) run is a
    # typed refusal, not a crash — the signal is simply not delivered (delivered-set stays
    # exact for the no-lost-wakeup invariant).
    case Engine.signal(st.store, @run_id, signal_name(i), :go, store_module: Store) do
      {:ok, _} -> %{st | delivered: MapSet.put(st.delivered, i)}
      {:error, _} -> st
    end
  end

  defp apply_op({:advance, ms}, st) do
    Clock.advance(ms)
    st
  end

  defp apply_op(:cancel, st) do
    case Engine.cancel(st.store, @run_id, store_module: Store) do
      {:ok, _} -> %{st | cancel: st.cancel || :accepted}
      {:error, _} -> st
    end
  end

  defp snap(st, op), do: %{st | trace: st.trace ++ [view(st, op)]}

  defp view(st, op) do
    %{
      op: op,
      status: Testing.status(st.store, @run_id),
      counts: Counter.effects(st.counter),
      cancel: st.cancel,
      tape: tape(st)
    }
  end

  defp tape(st), do: Testing.tape(st.store, @run_id)

  # -- heal & probe --------------------------------------------------------------------------

  defp heal(scenario, st) do
    Store.disarm()
    Clock.advance(@lease_lapse_ms)

    awaits = for {%{kind: :await}, i} <- Enum.with_index(scenario.tasks), do: i
    undelivered = Enum.reject(awaits, &MapSet.member?(st.delivered, &1))

    record = Engine.fetch(st.store, @run_id, store_module: Store)

    # Terminal-absorbing law (Status.terminal?/1; proven by the terminal-absorbing chaos
    # property): a terminal run accepts no signals — healing a cancelled run is a no-op,
    # not a lost wakeup.
    unless Status.terminal?(record.status) do
      for i <- undelivered,
          do:
            {:ok, _} = Engine.signal(st.store, @run_id, signal_name(i), :go, store_module: Store)
    end

    waiters = Store.waiters(st.store, @run_id)
    now = Clock.now()

    wake = %{
      status: record.status,
      runnable: Engine.runnable?(st.store, record, now, store_module: Store),
      poll_waiters: Enum.count(waiters, &(&1.kind == :poll))
    }

    drained =
      Testing.drain(st.store, store_module: Store, advance: :next_deadline, max_rounds: 300)

    final = Engine.fetch(st.store, @run_id, store_module: Store)
    before = freeze(st)

    probe(st)

    %{
      scenario: scenario,
      trace: st.trace,
      cancel: st.cancel,
      fired: st.fired,
      awaits: awaits,
      wake: wake,
      drain_rounds: length(drained),
      final_status: final.status,
      final_error: final.error,
      final_counts: Counter.effects(st.counter),
      final_tape: tape(st),
      before_probe: before,
      after_probe: freeze(st),
      terminal?: Status.terminal?(final.status)
    }
  end

  defp freeze(st) do
    r = Engine.fetch(st.store, @run_id, store_module: Store)
    steps = Engine.steps(st.store, @run_id, store_module: Store)

    %{
      status: r.status,
      result: r.result,
      error: r.error,
      outputs: Enum.map(steps, &{&1.label, &1.output}),
      step_keys: Enum.map(steps, & &1.step_key),
      counts: Counter.effects(st.counter)
    }
  end

  # Poke a (possibly terminal) run every way a late caller could.
  defp probe(st) do
    Engine.attempt(st.store, @run_id, store_module: Store)
    Engine.start(st.store, %{id: @run_id}, store_module: Store)
    Engine.signal(st.store, @run_id, "late", :x, store_module: Store)
    Clock.advance(@lease_lapse_ms)
    Engine.cancel(st.store, @run_id, store_module: Store)
    Testing.drain(st.store, store_module: Store, max_rounds: 5)
  end
end
