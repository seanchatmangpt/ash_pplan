defmodule AshPPlan.Reactor.Durable.CheckpointBurstKillTest do
  @moduledoc """
  STRESS: kill window INSIDE the checkpoint write path. 4 writers hammer `Engine.attempt` on
  `Store.Dets` continuously (3-step runs) while a killer fires 4 state-gated kill/reopen rounds.

  First kill is barrier-gated (all writers ready and >=1 acked op); subsequent rounds wait for
  fresh writes in flight. Per-round courts: no zombie lock, monotone probe `seq`, zero
  acked-write loss across the entire window since the previous kill, typed-only failures.
  Final court drains every run to terminal status, asserts zero lost checkpoints, strictly
  increasing seqs, zero zombie waiters, `:ended` refusal on re-execution, and non-vacuous
  kill-exit coverage.
  """

  use ExUnit.Case, async: false

  @moduletag :slow
  @moduletag :stress
  @moduletag timeout: 60_000

  alias AshPPlan.Reactor.Durable.{Engine, Status}
  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.{Realization, Workflow.Model}
  alias AshPPlan.Test.DetsStressHelper, as: H

  import H, only: [store_exit?: 1]

  @writers 4
  @rounds 4
  @round_sync_timeout_ms 5_000
  @reopen_budget_ms 10_000
  @barrier_deadline_ms 15_000
  @steps 3
  @target_checkpoints 40
  @writer_budget_ms 25_000
  @op_timeout_ms 10_000
  @sweep_timeout_ms 15_000
  @sweep_attempts 3
  @state_tab :checkpoint_burst_kill_state
  @recovery_tab :checkpoint_burst_kill_recovery

  defmodule Fx do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts), do: {:ok, Keyword.fetch!(opts, :effect)}

    @impl true
    def undo(_v, _a, _c, _o), do: :ok
  end

  defmodule Adapter do
    @moduledoc false
    @behaviour AshPPlan.Reactor.Adapter

    @impl true
    def id, do: :cbk_fx
    @impl true
    def available?, do: true
    @impl true
    def ops, do: [:write]
    @impl true
    def step(:write, options), do: {:ok, {Fx, options}}
  end

  setup do
    H.install_extra_adapter!(:cbk_fx, Adapter)
    H.reset_ets_table!(@state_tab)
    H.reset_ets_table!(@recovery_tab)
    path = H.tmp_dets_path!("checkpoint-burst-kill")
    {:ok, dets} = Dets.start_link(path: path)

    :ets.insert(@state_tab, [
      {:dets, dets},
      {:path, path},
      {:in_flight, 0},
      {:rounds_done, 0}
    ])

    {:ok, _} =
      Agent.start_link(
        fn ->
          %{
            acks: [],
            max_seq: 0,
            last_kill_at: nil,
            ready: MapSet.new(),
            untyped: [],
            keepers: %{},
            t0: System.monotonic_time(:millisecond),
            counts: %{attempt: 0, start: 0, kill_exit: 0, typed_error: 0, untyped: 0, wedges: 0}
          }
        end,
        name: __MODULE__.Log
      )

    %{path: path, dets: dets}
  end

  test "4-writer checkpoint burst survives 4 mid-write kill/reopen rounds with zero acked loss" do
    Process.flag(:trap_exit, true)

    try do
      writers = for w <- 1..@writers, do: Task.async(fn -> writer(w) end)

      killer =
        Task.async(fn ->
          for round <- 1..@rounds do
            if round == 1, do: wait_barrier()
            wait_write_window!()
            kill_and_reopen(round)
          end

          :ets.insert(@state_tab, {:rounds_done, @rounds})
          :ok
        end)

      # Stop writers promptly if the killer dies mid-storm.
      killer_pid = killer.pid

      spawn(fn ->
        ref = Process.monitor(killer_pid)

        receive do
          {:DOWN, ^ref, _, _, _} ->
            if :ets.whereis(@state_tab) != :undefined do
              :ets.insert(@state_tab, {:rounds_done, @rounds})
            end
        end
      end)

      for {_ref, res} <- Task.yield_many(writers ++ [killer], 50_000) do
        case res do
          {:ok, :ok} ->
            :ok

          {:ok, other} ->
            flunk("writer/killer failed: #{inspect(other, limit: 20)}")

          {:exit, reason} ->
            flunk("writer/killer exited: #{inspect(reason, limit: 30)}")

          nil ->
            log = log_get(& &1)
            d = dets!()

            flunk(
              "writer/killer timed out: counts=#{inspect(log.counts)} " <>
                "rounds_done=#{rounds_done()} max_seq=#{log.max_seq} " <>
                "dets_alive=#{is_pid(d) and Process.alive?(d)}"
            )
        end
      end

      final_court()
    after
      for {_, k} <- log_get(& &1.keepers), do: H.release_keeper(k)
      H.stop_store(dets!())
    end
  end

  # -- killer -----------------------------------------------------------------------------------

  defp wait_write_window! do
    store = dets!()
    min_attempts = log_get(& &1.counts.attempt) + @writers
    base_red = H.store_reductions(store)
    deadline = System.monotonic_time(:millisecond) + @round_sync_timeout_ms
    do_wait_write_window(store, min_attempts, base_red, deadline)
  end

  defp do_wait_write_window(store, min_attempts, base_red, deadline) do
    cond do
      System.monotonic_time(:millisecond) > deadline ->
        :ok

      log_get(& &1.counts.attempt) >= min_attempts and in_flight_writes() > 0 and
          H.store_reductions(store) > base_red ->
        :ok

      true ->
        :erlang.yield()
        do_wait_write_window(store, min_attempts, base_red, deadline)
    end
  end

  defp kill_and_reopen(round) do
    old = dets!()
    {pre_max, prev_kill_at} = log_get(fn s -> {s.max_seq, s.last_kill_at} end)
    now_ms = System.monotonic_time(:millisecond)
    Agent.update(__MODULE__.Log, &%{&1 | last_kill_at: now_ms})

    H.kill_and_await_down!(old, 10_000)

    t0 = System.monotonic_time(:millisecond)

    {keeper, reopened} =
      H.open_under_keeper!(path!(),
        budget_ms: @reopen_budget_ms,
        retry?: true,
        label: "REOPEN_REFUSED[round=#{round}]"
      )

    # Release the previous round's keeper after acquiring the new handle.
    prev_keeper =
      Agent.get_and_update(__MODULE__.Log, fn s ->
        {Map.get(s.keepers, round - 1), %{s | keepers: Map.put(s.keepers, round, keeper)}}
      end)

    H.release_keeper(prev_keeper)
    :ets.insert(@state_tab, {:dets, reopened})

    reopen_ms = System.monotonic_time(:millisecond) - t0
    assert reopen_ms < @reopen_budget_ms, "round #{round}: reopen took #{reopen_ms}ms"

    {_store, {:ok, probe}} =
      sweep("round #{round} probe", fn store ->
        Dets.record(store, "probe-run", "round-#{round}", "probe", {:round, round}, %{})
      end)

    assert probe.seq > pre_max,
           "round #{round}: seq not monotone across reopen (probe=#{probe.seq}, pre=#{pre_max})"

    Agent.update(__MODULE__.Log, fn s -> %{s | max_seq: max(s.max_seq, probe.seq)} end)

    # Zero acked-write loss across the entire kill window since the previous kill, checked
    # against cumulative acked attempts per run.
    {started, window_touched, totals} = window_snapshot(prev_kill_at)

    {_store, failures} =
      sweep("round #{round} window court", fn store ->
        missing =
          for run_id <- started,
              Engine.fetch(store, run_id, store_module: Dets) == nil,
              do: "round #{round}: lost acked run #{run_id}"

        short =
          for run_id <- window_touched,
              not is_nil(Engine.fetch(store, run_id, store_module: Dets)),
              expected = Map.get(totals, run_id, 0),
              actual = map_size(Dets.checkpoints(store, run_id)),
              actual < expected,
              do: "round #{round}: run #{run_id} has #{actual} checkpoints < #{expected} acked"

        missing ++ short
      end)

    assert failures == [], "window court failures: #{inspect(failures, limit: 10)}"

    IO.puts(
      "[cbk] round=#{round} reopen_ms=#{reopen_ms} probe_seq=#{probe.seq} pre_max=#{pre_max} " <>
        "window_runs=#{MapSet.size(window_touched)}"
    )
  end

  defp window_snapshot(prev_kill_at) do
    log_get(fn s ->
      window =
        if is_nil(prev_kill_at),
          do: s.acks,
          else: Enum.filter(s.acks, &(&1.at >= prev_kill_at))

      started = window |> Enum.filter(&(&1.kind == :start)) |> MapSet.new(& &1.run)
      touched = window |> Enum.filter(&(&1.kind == :attempt)) |> MapSet.new(& &1.run)

      totals =
        Enum.reduce(s.acks, %{}, fn
          %{kind: :attempt, run: r}, acc -> Map.update(acc, r, 1, &(&1 + 1))
          _, acc -> acc
        end)

      {started, touched, totals}
    end)
  end

  # -- writers ----------------------------------------------------------------------------------

  defp writer(w) do
    :rand.seed(:exsss, {31 + w, w * 13, 7})
    writer_loop(w)
  end

  defp writer_loop(w) do
    s = log_get(& &1)
    volume_in = s.counts.attempt >= div(@target_checkpoints, 2)
    done = rounds_done() >= @rounds
    budget_spent = System.monotonic_time(:millisecond) - s.t0 > @writer_budget_ms

    if done and (volume_in or budget_spent) do
      :ok
    else
      run_one(w)
      writer_loop(w)
    end
  end

  # Drive one 3-step run. Kill-straddling exits abandon the run (its acked prefix is courted).
  defp run_one(w) do
    id = "cbk-w#{w}-#{System.unique_integer([:positive])}"

    case bounded("start #{id}", @op_timeout_ms, fn ->
           Engine.start(dets!(), spine(id), store_module: Dets)
         end) do
      {:ok, {:ok, rec}} ->
        log_ack(:start, id, rec.seq)
        mark_ready(w)
        drive(id, 0)

      {:ok, other} ->
        log_typed(other)
        mark_ready(w)

      :timeout ->
        log_wedge()
        recover_store()
    end
  rescue
    e -> log_untyped(:raised, inspect(e, limit: 15), w)
  catch
    :throw, {:store_exit, reason} ->
      if store_exit?(reason) do
        log_kill_exit()

        H.wait_until?(
          fn -> (is_pid(dets!()) and Process.alive?(dets!())) or rounds_done() >= @rounds end,
          @reopen_budget_ms
        )
      else
        log_untyped(:store_exit, reason, w)
      end
  end

  defp drive(_id, n) when n >= 2 * @steps + 3, do: log_untyped(:no_progress, :no_progress, 0)

  defp drive(id, n) do
    case bounded("attempt #{id}", @op_timeout_ms, fn ->
           Engine.attempt(dets!(), id, store_module: Dets, lease_ms: 5_000)
         end) do
      {:ok, :ended} ->
        :ok

      {:ok, {:parked, _}} ->
        :ok

      {:ok, {:ok, _rec}} ->
        log_ack(:attempt, id)
        drive(id, n + 1)

      {:ok, {:completed, _step}} ->
        log_ack(:attempt, id)

      {:ok, {:error, reason}} ->
        log_typed(reason)

      {:ok, {:failed, reason}} ->
        log_typed(reason)

      :timeout ->
        log_wedge()
        recover_store()
    end
  end

  defp bounded(label, timeout_ms, fun) do
    task =
      Task.async(fn ->
        :ets.update_counter(@state_tab, :in_flight, 1, {:in_flight, 0})

        try do
          {:ok, fun.()}
        rescue
          e -> {:raised, e}
        catch
          :exit, e -> {:exit_caught, e}
        after
          dec_in_flight()
        end
      end)

    case Task.yield(task, timeout_ms) do
      {:ok, {:ok, v}} ->
        {:ok, v}

      {:ok, {:raised, e}} ->
        raise e

      {:ok, {:exit_caught, e}} ->
        throw({:store_exit, e})

      nil ->
        Task.shutdown(task, :brutal_kill)
        dec_in_flight()
        IO.puts(:stderr, "[cbk-wedge] #{label} exceeded #{timeout_ms}ms")
        :timeout
    end
  end

  defp dec_in_flight do
    if :ets.whereis(@state_tab) != :undefined do
      :ets.update_counter(@state_tab, :in_flight, {2, -1, 0, 0}, {:in_flight, 0})
    end
  end

  defp recover_store(_dead \\ nil) do
    if :ets.insert_new(@recovery_tab, {:lock, System.unique_integer([:positive])}) do
      try do
        old = dets!()
        if is_pid(old) and Process.alive?(old) and H.wedged?(old), do: H.kill_and_await_down!(old)

        current = dets!()

        unless is_pid(current) and Process.alive?(current) and not H.wedged?(current) do
          {keeper, pid} =
            H.open_under_keeper!(path!(),
              budget_ms: @reopen_budget_ms,
              retry?: true,
              label: "RECOVERY_REFUSED"
            )

          Agent.update(__MODULE__.Log, fn s ->
            %{s | keepers: Map.put(s.keepers, {:recovery, make_ref()}, keeper)}
          end)

          :ets.insert(@state_tab, {:dets, pid})
        end
      after
        :ets.delete(@recovery_tab, :lock)
      end
    else
      H.wait_until!(fn -> :ets.lookup(@recovery_tab, :lock) == [] end, @reopen_budget_ms)
    end
  end

  # -- final court ------------------------------------------------------------------------------

  defp final_court do
    log = log_get(& &1)

    runs =
      Enum.reduce(log.acks, %{}, fn
        %{kind: :attempt, run: r}, acc -> Map.update(acc, r, 1, &(&1 + 1))
        %{kind: :start, run: r}, acc -> Map.put_new(acc, r, 0)
      end)

    IO.puts(
      "[cbk] acks=#{length(log.acks)} runs=#{map_size(runs)} kill_exits=#{log.counts.kill_exit} " <>
        "typed_errors=#{log.counts.typed_error} max_seq=#{log.max_seq}"
    )

    assert log.counts.untyped == 0 and log.untyped == [],
           "untyped failures observed: #{inspect(log.untyped, limit: 10)}"

    assert log.counts.kill_exit > 0,
           "no kill-straddling call was ever observed — kill window missed write path"

    run_ids = runs |> Map.keys() |> Enum.sort()
    drain(run_ids, @sweep_attempts, System.monotonic_time(:millisecond) + 15_000)

    # Full-court zero-loss across every acked run on the post-drain live store handle.
    court =
      Enum.reduce(run_ids, %{checked: 0, failures: []}, fn run_id, acc ->
        {_store, failures} = run_court_op(run_id, Map.fetch!(runs, run_id))
        %{checked: acc.checked + 1, failures: failures ++ acc.failures}
      end)

    assert court.checked == map_size(runs),
           "final court incomplete: #{court.checked}/#{map_size(runs)} runs checked"

    assert court.failures == [],
           "final zero-loss court failures: #{inspect(Enum.take(court.failures, 10), limit: 30)}"

    assert log.counts.attempt >= div(@target_checkpoints, 4),
           "checkpoint volume too low: #{log.counts.attempt}/#{@target_checkpoints}"

    {_store, {:ok, last}} =
      sweep("final probe", fn store ->
        Dets.record(store, "probe-run", "final", "probe", :final, %{})
      end)

    assert last.seq > log.max_seq,
           "final probe seq #{last.seq} did not advance past max acked seq #{log.max_seq}"
  end

  defp run_court_op(run_id, attempts) do
    H.bounded_sweep(
      &dets!/0,
      "final court run #{run_id}",
      10_000,
      @sweep_attempts,
      &recover_store/1,
      fn store ->
        case Engine.fetch(store, run_id, store_module: Dets) do
          nil ->
            ["lost run #{run_id}"]

          rec ->
            cps = Dets.checkpoints(store, run_id)
            seqs = cps |> Map.values() |> Enum.map(& &1.seq) |> Enum.sort()

            [
              if(map_size(cps) < attempts,
                do: "run #{run_id}: #{map_size(cps)} checkpoints < #{attempts} acked attempts"
              ),
              if(seqs != Enum.uniq(seqs),
                do: "run #{run_id}: checkpoint seqs not strictly increasing"
              ),
              if(not Status.terminal?(rec.status),
                do: "run #{run_id} non-terminal: #{inspect(rec.status)}"
              ),
              if(Dets.waiters(store, run_id) != [],
                do: "run #{run_id}: zombie waiters"
              ),
              case Engine.attempt(store, run_id, store_module: Dets) do
                :ended -> nil
                other -> "run #{run_id} did not refuse re-execution: #{inspect(other)}"
              end
            ]
            |> Enum.reject(&is_nil/1)
        end
      end
    )
  end

  defp drain(runs, min_passes, deadline) do
    {_store, all_terminal} =
      sweep("drain pass", fn store ->
        remaining = Enum.filter(runs, &(not Status.terminal?(fetch_status(store, &1))))

        Enum.each(remaining, fn id ->
          try do
            Engine.attempt(store, id, store_module: Dets, lease_ms: 5_000)
          catch
            :exit, _ -> :ok
          end
        end)

        remaining == []
      end)

    cond do
      all_terminal ->
        :ok

      min_passes <= 1 and System.monotonic_time(:millisecond) > deadline ->
        flunk("DRAIN_REFUSED{runs never reached terminal status}")

      true ->
        :erlang.yield()
        drain(runs, max(min_passes - 1, 1), deadline)
    end
  end

  defp sweep(label, fun) do
    H.bounded_sweep(&dets!/0, label, @sweep_timeout_ms, @sweep_attempts, &recover_store/1, fun)
  end

  # -- spine ------------------------------------------------------------------------------------

  defp spine(id) do
    tids = for i <- 0..(@steps - 1), do: :"s#{i}"

    specs =
      tids
      |> Enum.with_index()
      |> Enum.map(fn {tid, i} ->
        base = [id: tid, capability: "File.Write", authority: :construct]
        if i == 0, do: base, else: base ++ [after: [Enum.at(tids, i - 1)]]
      end)

    {:ok, model} = Model.new(name: "cbk-#{id}", goal: "g", tasks: specs)

    bindings =
      Map.new(tids, fn tid ->
        {tid,
         %Realization{
           capability: "File.Write",
           provider: :cbk_fx,
           binding: %{adapter: :cbk_fx, op: :write},
           options: [effect: tid]
         }}
      end)

    %{id: id, model: model, bindings: bindings, inputs: %{input: %{}}, context: %{}, parent: nil}
  end

  # -- barrier & bookkeeping --------------------------------------------------------------------

  defp wait_barrier do
    deadline = System.monotonic_time(:millisecond) + @barrier_deadline_ms
    do_wait_barrier(deadline)
  end

  defp do_wait_barrier(deadline) do
    {ready, starts, attempts} =
      log_get(fn s -> {MapSet.size(s.ready), s.counts.start, s.counts.attempt} end)

    cond do
      ready >= @writers and starts + attempts >= 1 ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk(
          "KILLER_REFUSED{:barrier_timeout, ready=#{ready}/#{@writers}, attempts=#{attempts}}"
        )

      true ->
        :erlang.yield()
        do_wait_barrier(deadline)
    end
  end

  defp log_get(fun), do: Agent.get(__MODULE__.Log, fun)

  defp log_ack(:start, id, seq) do
    now = System.monotonic_time(:millisecond)

    Agent.update(__MODULE__.Log, fn s ->
      %{s | max_seq: max(s.max_seq, seq), acks: [%{kind: :start, run: id, at: now} | s.acks]}
      |> update_in([:counts, :start], &(&1 + 1))
    end)

    :ok
  end

  defp log_ack(:attempt, id) do
    now = System.monotonic_time(:millisecond)

    Agent.update(__MODULE__.Log, fn s ->
      %{s | acks: [%{kind: :attempt, run: id, at: now} | s.acks]}
      |> update_in([:counts, :attempt], &(&1 + 1))
    end)

    :ok
  end

  defp log_typed(_reason),
    do: Agent.update(__MODULE__.Log, &update_in(&1.counts.typed_error, fn n -> n + 1 end))

  defp log_kill_exit,
    do: Agent.update(__MODULE__.Log, &update_in(&1.counts.kill_exit, fn n -> n + 1 end))

  defp log_wedge,
    do: Agent.update(__MODULE__.Log, &update_in(&1.counts.wedges, fn n -> n + 1 end))

  defp log_untyped(kind, reason, id) do
    Agent.update(__MODULE__.Log, fn s ->
      %{s | untyped: [{kind, id, inspect(reason, limit: 20)} | s.untyped]}
      |> update_in([:counts, :untyped], &(&1 + 1))
    end)
  end

  defp mark_ready(w),
    do: Agent.update(__MODULE__.Log, &%{&1 | ready: MapSet.put(&1.ready, w)})

  defp fetch_status(store, id) do
    case Engine.fetch(store, id, store_module: Dets) do
      %{status: s} -> s
      nil -> :not_found
    end
  end

  defp dets!, do: :ets.lookup_element(@state_tab, :dets, 2)
  defp path!, do: :ets.lookup_element(@state_tab, :path, 2)
  defp rounds_done, do: :ets.lookup_element(@state_tab, :rounds_done, 2)
  defp in_flight_writes, do: :ets.lookup_element(@state_tab, :in_flight, 2)
end

defmodule AshPPlan.Reactor.Durable.StressTest do
  @moduledoc """
  Concurrency stress for the durable engine (`lib/ash_pplan/reactor/durable/`) over the real
  `Store.Ets` GenServer, real `Engine`, real `Steps.Await/Poll/Dispatch` — no mocks, no test
  clock (the real clock; the race window is the subject under stress).

  Courts:
    1. 60 concurrent independent runs complete; measured throughput reported.
    2. 32 racing attempts at one run: exactly one winner, losers `:taken`; effects run once.
    3. 40-way signal + cancel + attempt storm on parked runs: every run reaches a terminal
       status, nothing hangs.
    4. Mixed-op store hammer: claim/release/signal/park/get/list concurrently; measured
       ops/sec; the store answers after the storm.
    5. `Steps.Await` under load: 100 concurrent parkers + signallers, each payload consumed
       exactly once, waiters released.
    6. `Steps.Poll` under load: conditions flip under concurrent pollers; waiter released.
    7. `Steps.Dispatch` fan-out: parents dispatch children, children complete under concurrent
       drains, every parent completes.
    8. Soak: 200 mixed runs (half parking on Await) complete; nothing left runnable.

  Numbers print to stdout: `mix test test/stress`.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  @moduletag :stress

  Code.require_file("lane_b_fixture.exs", Path.join(__DIR__, "../durable"))

  alias AshPPlan.Test.DetsStressHelper, as: H

  # A self-contained dispatch parent fixture (prep -> Dispatch child), the same shape as
  # AshPPlan.Test.DispatchFx, so the stress suite does not load the dispatch court file.
  defmodule StressDispatchFx do
    @moduledoc false
    alias AshPPlan.Reactor.Durable.Steps
    alias AshPPlan.Realization
    alias AshPPlan.Test.DurableFx
    alias AshPPlan.Workflow.Model

    defmodule Adapter do
      @moduledoc false
      @behaviour AshPPlan.Reactor.Adapter

      @impl true
      def id, do: :stress_dispatch_fx
      @impl true
      def available?, do: true
      @impl true
      def ops, do: [:order_admit, :workflow_dispatch]

      @impl true
      def step(op, options) do
        table = %{
          order_admit: {DurableFx.Effect, [effect: :parent_prep]},
          workflow_dispatch: {Steps.Dispatch, []}
        }

        AshPPlan.Reactor.Adapter.resolve(__MODULE__, table, op, options)
      end
    end

    def child_spec(_arguments, _context, child_effects),
      do: %{model: DurableFx.model(), bindings: DurableFx.bindings(child_effects)}

    def install_adapter! do
      AshPPlan.Test.DetsStressHelper.install_extra_adapter!(:stress_dispatch_fx, Adapter)
    end

    def model do
      {:ok, m} =
        Model.new(
          name: :stress_dispatch_parent,
          goal: "stress_dispatch_parent_goal",
          methods: [%{id: :spine, task: :stress_dispatch_parent_goal, subtasks: [:prep, :child]}],
          tasks: [
            %{id: :prep, capability: "Order.Admit", depends_on: []},
            %{id: :child, capability: "Workflow.Dispatch", depends_on: [:prep]}
          ]
        )

      m
    end

    def bindings(parent_effects, child_effects) do
      %{
        prep: %Realization{
          capability: "Order.Admit",
          provider: :stress_dispatch_fx,
          binding: %{adapter: :stress_dispatch_fx, op: :order_admit},
          options: [effects: parent_effects]
        },
        child: %Realization{
          capability: "Workflow.Dispatch",
          provider: :stress_dispatch_fx,
          binding: %{adapter: :stress_dispatch_fx, op: :workflow_dispatch},
          options: [workflow: {__MODULE__, :child_spec, [child_effects]}, timeout: nil]
        }
      }
    end

    def attrs(id, parent_effects, child_effects) do
      %{
        id: id,
        model: model(),
        bindings: bindings(parent_effects, child_effects),
        inputs: %{input: %{}},
        context: %{},
        parent: nil
      }
    end
  end

  alias AshPPlan.Durable.LaneBFx
  alias AshPPlan.Reactor.Durable.{Engine, Key, Steps.Await, Steps.Poll, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  @id_key AshPPlan.Reactor.context_key()

  setup do
    LaneBFx.install_adapter!()
    DurableFx.install_adapter!()
    StressDispatchFx.install_adapter!()
    {:ok, store} = Ets.start_link()
    {:ok, store: store}
  end

  # -- harness ---------------------------------------------------------------------------------

  defp timed(n, fun) do
    t0 = System.monotonic_time(:millisecond)
    result = fun.()
    ms = System.monotonic_time(:millisecond) - t0
    {result, ms, if(ms > 0, do: round(n / (ms / 1000)), else: n * 1000)}
  end

  defp report(label, ms, per_sec),
    do: IO.puts("[stress] #{label}: #{ms} ms total, #{per_sec}/sec")

  # Run `n` tasks of `fun.(i)` concurrently and await all, re-raising the first failure.
  defp concurrently(n, fun, timeout \\ 120_000) do
    1..n
    |> Enum.map(fn i -> Task.async(fn -> fun.(i) end) end)
    |> Enum.map(&Task.await(&1, timeout))
  end

  defp statuses(store, ids), do: Enum.map(ids, &Testing.status(store, &1))

  defp until(pred, ms \\ 30_000), do: H.wait_until?(pred, ms)

  defp await_ctx(store, id),
    do: %{
      durable: %{store: store, store_module: Ets, run_id: id, checkpoints: %{}},
      current_step: %{name: :stress},
      durable_step: %{name: :stress}
    }

  # -- 1. concurrent independent runs ----------------------------------------------------------

  test "60 concurrent independent runs complete on the Ets store", %{store: store} do
    fx = :"stress_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)

    {outcomes, ms, per_sec} =
      timed(60, fn ->
        concurrently(60, fn i ->
          id = "thr-#{i}"
          {:ok, _} = Engine.start(store, LaneBFx.attrs(id, fx))
          {id, Engine.attempt(store, id)}
        end)
      end)

    report("60 concurrent linear runs", ms, per_sec)

    for {id, outcome} <- outcomes do
      assert {^id, {:completed, _}} = {id, outcome}, "run #{id}: #{inspect(outcome)}"
      assert %{status: :completed} = Engine.fetch(store, id)
      assert length(Engine.steps(store, id)) == 5
    end

    # exactly-once per step across all 60 runs
    for step <- [:observe, :select, :execute, :integrate, :verify] do
      n = Effects.count(fx, step)
      assert n == 60, "step #{step} ran #{n}x, want 60"
    end
  end

  # -- 2. racing attempts at one run ------------------------------------------------------------

  test "32 racing attempts at one run: exactly one winner, effects once", %{store: store} do
    fx = :"stress_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)
    runs = 10

    {all, ms, per_sec} =
      timed(runs * 32, fn ->
        for run <- 1..runs do
          id = "race-#{run}"
          {:ok, _} = Engine.start(store, LaneBFx.attrs(id, fx))
          {id, concurrently(32, fn _ -> Engine.attempt(store, id) end)}
        end
      end)

    report("#{runs * 32} racing attempts across #{runs} runs", ms, per_sec)

    for {id, outcomes} <- all do
      winners = Enum.count(outcomes, &match?({:completed, _}, &1))
      assert winners == 1, "#{id}: #{winners} winners in #{inspect(outcomes)}"

      assert Enum.all?(
               outcomes,
               &(match?({:completed, _}, &1) or &1 in [:taken, :ended])
             ),
             "#{id}: #{inspect(outcomes)}"

      assert %{status: :completed, claimed_by: nil} = Engine.fetch(store, id)
    end

    for step <- [:observe, :select, :execute, :integrate, :verify] do
      n = Effects.count(fx, step)
      assert n == runs, "step #{step} ran #{n}x, want #{runs}"
    end
  end

  # Cancel parks a run at :cancelling; the unwind is level-triggered, so pump attempts until
  # the run settles (what Testing.drain does for a sequential court).
  defp pump_to_terminal(store, id, budget \\ 30_000) do
    until(
      fn ->
        case Testing.status(store, id) do
          s when s in [:completed, :cancelled, :failed] ->
            true

          nil ->
            true

          _ ->
            Engine.attempt(store, id)
            false
        end
      end,
      budget
    )
  end

  # -- 3. signal + cancel + attempt storm -------------------------------------------------------

  test "signal+cancel+attempt storm on 20 parked runs ends terminal, nothing hangs", %{
    store: store
  } do
    fx = :"stress_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)

    ids =
      for i <- 1..20 do
        id = "storm-#{i}"
        {:ok, _} = Engine.start(store, LaneBFx.attrs(id, fx, kinds: %{integrate: :await}))
        assert {:parked, :waiting} = Engine.attempt(store, id)
        id
      end

    {_, ms, per_sec} =
      timed(20 * 40, fn ->
        concurrently(20, fn i ->
          id = "storm-#{i}"

          tasks =
            for _ <- 1..20, do: Task.async(fn -> Engine.signal(store, id, "go", :go) end)

          tasks =
            tasks ++ for _ <- 1..10, do: Task.async(fn -> Engine.cancel(store, id) end)

          tasks = tasks ++ for _ <- 1..10, do: Task.async(fn -> Engine.attempt(store, id) end)

          for t <- tasks, do: Task.await(t, 120_000)

          id
        end)
      end)

    report("800 mixed signal/cancel/attempt ops on 20 runs", ms, per_sec)

    for id <- ids do
      assert pump_to_terminal(store, id),
             "#{id} stuck at #{inspect(Testing.status(store, id))}"

      assert %{status: s, claimed_by: nil} = Engine.fetch(store, id)
      assert s in [:completed, :cancelled, :failed]
    end

    terminal = statuses(store, ids)
    IO.puts("[stress] storm terminal statuses: #{inspect(Enum.frequencies(terminal))}")

    # quiescent: level-triggered scheduler has nothing left to do
    assert Engine.runnable(store, DateTime.utc_now()) == []

    # every terminal run has zero zombie waiters and refuses re-execution;
    # completed runs hold a full 5-step tape (checkpoint ledger survived the storm intact)
    for {id, status} <- Enum.zip(ids, terminal) do
      assert Ets.waiters(store, id) == [], "#{id} left zombie waiters"
      assert :ended = Engine.attempt(store, id), "#{id} did not refuse re-execution"

      if status == :completed do
        assert length(Engine.steps(store, id)) == 5,
               "#{id} tape: #{inspect(Engine.steps(store, id))}"
      end
    end
  end

  # -- 4. store GenServer contention ------------------------------------------------------------

  @tag :slow
  test "store contention: 16 processes x 2000 mixed ops, no deadlock", %{store: store} do
    ids =
      for i <- 1..8 do
        id = "hammer-#{i}"

        {:ok, _} =
          Engine.start(store, %{id: id, context: %{@id_key => %{subject: "s", workflow: :w}}})

        id
      end

    {_, ms, per_sec} =
      timed(16 * 2000, fn ->
        concurrently(16, fn worker ->
          for op <- 1..2000 do
            id = Enum.at(ids, rem(worker + op, 8))

            case rem(op, 7) do
              0 -> Ets.get_run(store, id)
              1 -> Ets.list_runs(store)
              2 -> Ets.claim(store, id, "w#{worker}", 30_000, DateTime.utc_now())
              3 -> Ets.release_claim(store, id, "w#{worker}")
              4 -> Ets.deliver_signal(store, id, "sig-#{worker}", op)
              5 -> Ets.park(store, id, "w#{worker}", :signal, nil, [])
              _ -> Ets.checkpoints(store, id)
            end
          end

          :ok
        end)
      end)

    report("32_000 mixed store ops (GenServer contention)", ms, per_sec)

    for id <- ids do
      run = Ets.get_run(store, id)
      assert %{status: :pending} = run, "hammered run moved to #{inspect(run.status)}"
      assert Ets.checkpoints(store, id) == %{}
      assert length(Ets.signals(store, id)) > 0
    end
  end

  # -- 5. Steps.Await under load ------------------------------------------------------------------

  test "Await under load: 100 concurrent parkers, exactly-once signal consumption", %{
    store: store
  } do
    n = 100

    {results, ms, per_sec} =
      timed(n, fn ->
        concurrently(n, fn i ->
          id = "await-#{i}"

          task =
            Task.async(fn ->
              Await.run(%{}, await_ctx(store, id), signal: "go", block_ms: 20_000)
            end)

          assert until(fn -> Ets.get_waiter(store, id, "go") != nil end, 10_000)
          {:ok, _} = Ets.deliver_signal(store, id, "go", {:payload, i})
          assert {:ok, {:payload, ^i}} = Task.await(task, 30_000)
          assert Ets.get_waiter(store, id, "go") == nil
          assert Ets.pending_signal(store, id, "go") == nil
          :ok
        end)
      end)

    assert results == List.duplicate(:ok, n)
    report("100 concurrent Await park+signal cycles", ms, per_sec)
  end

  # -- 6. Steps.Poll under load -------------------------------------------------------------------

  # named agent the poll condition flips through: :not_yet three times, then satisfied
  defmodule PollSeen do
    @moduledoc false
    def start, do: Agent.start_link(fn -> %{} end, name: __MODULE__)

    def check(id) do
      Agent.get_and_update(__MODULE__, fn m ->
        k = Map.get(m, id, 0)

        if k >= 3 do
          {{:ok, k}, Map.put(m, id, k)}
        else
          {:not_yet, Map.put(m, id, k + 1)}
        end
      end)
    end
  end

  def poll_check(_arguments, _context, id), do: PollSeen.check(id)

  test "Poll under load: 50 concurrent pollers flip under contention, waiter released", %{
    store: store
  } do
    n = 50
    {:ok, _} = PollSeen.start()

    {results, ms, per_sec} =
      timed(n, fn ->
        concurrently(n, fn i ->
          id = "poll-#{i}"

          task =
            Task.async(fn ->
              Stream.repeatedly(fn ->
                Poll.run(%{}, await_ctx(store, id),
                  until: {__MODULE__, :poll_check, [id]},
                  every: 1
                )
              end)
              |> Enum.find(fn
                {:ok, _} -> true
                {:error, _} -> true
                _ -> false
              end)
            end)

          assert {:ok, checks} = Task.await(task, 60_000)
          assert checks == 3
          assert Ets.get_waiter(store, id, "stress") == nil
          :ok
        end)
      end)

    assert results == List.duplicate(:ok, n)
    report("50 concurrent Poll cycles", ms, per_sec)
  end

  # -- 7. Dispatch fan-out ------------------------------------------------------------------------

  # the child id is derived from the dispatch step's name (its Reactor step IRI), as in the
  # Dispatch court
  defp child_step do
    AshPPlan.Workflow.Project.Reactor.step_iri(StressDispatchFx.model(), :child)
  end

  test "Dispatch under load: 30 parents each dispatch a child that completes concurrently", %{
    store: store
  } do
    parent_fx = :"pfx_#{System.unique_integer([:positive])}"
    child_fx = :"cfx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: parent_fx)
    {:ok, _} = Effects.start_link(name: child_fx)
    n = 30

    ids =
      for i <- 1..n do
        id = "parent-#{i}"
        {:ok, _} = Engine.start(store, StressDispatchFx.attrs(id, parent_fx, child_fx))
        id
      end

    # the child id is derived from the dispatch step's name (its Reactor step IRI)
    child_of = fn parent_id -> Key.child_id(parent_id, child_step()) end

    {_, ms, per_sec} =
      timed(n, fn ->
        # children park on the DurableFx human_release gate; release each once it is parked,
        # then move on — the drain passes after this settle whatever the release woke
        releaser =
          Task.async(fn ->
            for id <- ids do
              child_id = child_of.(id)

              until(
                fn ->
                  case Testing.status(store, child_id) do
                    :waiting ->
                      {:ok, _} = Engine.signal(store, child_id, DurableFx.signal_name(), :ok)
                      true

                    s ->
                      s == :completed
                  end
                end,
                20_000
              )

              :ok
            end
          end)

        # concurrent drains race the whole parent->child->parent graph to quiescence
        drains = concurrently(n, fn _ -> Testing.drain(store, max_rounds: 500) end)
        Task.await(releaser, 60_000)
        # final passes settle anything woken by the releases
        Testing.drain(store, max_rounds: 500)
        Testing.drain(store, max_rounds: 500)
        drains
      end)

    report("#{n} parents dispatching children under #{n}-way concurrent drains", ms, per_sec)

    for id <- ids do
      assert until(fn -> Testing.status(store, id) == :completed end),
             "parent #{id} at #{inspect(Testing.status(store, id))}"

      assert %{status: :completed, claimed_by: nil} = Engine.fetch(store, id), "parent #{id}"

      assert %{status: :completed, claimed_by: nil} = Engine.fetch(store, child_of.(id)),
             "child of #{id}"
    end

    assert Engine.runnable(store, DateTime.utc_now()) == []

    assert Effects.count(parent_fx, :parent_prep) == n
    assert Effects.count(child_fx, :admit) == n
    assert Effects.count(child_fx, :commit) == n
  end

  # -- 8. whole-engine soak -----------------------------------------------------------------------

  test "soak: 200 mixed runs complete with no deadlock or lost update", %{store: store} do
    fx = :"soak_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)

    {_, ms, per_sec} =
      timed(200, fn ->
        concurrently(50, fn w ->
          for j <- 0..3 do
            id = "soak-#{w}-#{j}"
            kinds = if rem(j, 2) == 0, do: %{}, else: %{integrate: :await}
            {:ok, _} = Engine.start(store, LaneBFx.attrs(id, fx, kinds: kinds))

            case Engine.attempt(store, id) do
              {:parked, :waiting} ->
                {:ok, _} = Engine.signal(store, id, "go", :go)
                assert {:completed, _} = Engine.attempt(store, id), "#{id} did not complete"

              {:completed, _} ->
                :ok

              other ->
                flunk("#{id}: unexpected #{inspect(other)}")
            end
          end

          :ok
        end)
      end)

    report("200 mixed runs (half parking on Await)", ms, per_sec)

    ids = for w <- 1..50, j <- 0..3, do: "soak-#{w}-#{j}"
    assert Enum.all?(statuses(store, ids), &(&1 == :completed))
    assert Engine.runnable(store, DateTime.utc_now()) == []

    # integrate is the Await step in half the runs (no Effects count there)
    for step <- [:observe, :select, :execute, :verify] do
      n = Effects.count(fx, step)
      assert n == 200, "step #{step} ran #{n}x, want 200"
    end

    assert Effects.count(fx, :integrate) == 100
  end
end

defmodule AshPPlan.Reactor.Durable.EngineCancelStormTest do
  @moduledoc """
  STRESS: 4 workers hammer the real `Engine` on the real `Store.Dets` with mixed lifecycle
  churn — start -> attempt (parks on a real `Steps.Await` waiter) -> random(cancel | signal |
  attempt again) -> settle — 48 acknowledged ops total, seeded.

  Mid-storm the Dets server is hard-killed on a deterministic state barrier (all workers ready
  and >=1 acked op) and reopened on the same `:path` under an unlinked keeper. Post-drain
  courts assert: zero lost acked runs, every run terminal with `claimed_by: nil`, none left in
  `:cancelling`/`rolling_back?`, zero zombie waiters, `:ended` refusal on re-execution, and
  strictly monotone `seq` across the kill/reopen boundary.
  """

  use ExUnit.Case, async: false

  @moduletag :slow
  @moduletag :stress
  @moduletag timeout: 900_000

  alias AshPPlan.Reactor.Durable.{Engine, Status, Steps}
  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.{Realization, Workflow.Model}
  alias AshPPlan.Test.DetsStressHelper, as: H

  @workers 4
  @ops_per_worker 12
  @total_ops @workers * @ops_per_worker
  @barrier_deadline_ms 120_000
  @op_timeout_ms 30_000
  @sweep_timeout_ms 120_000
  @state_tab :engine_cancel_storm_state
  @recovery_tab :engine_cancel_storm_recovery

  defmodule Fx do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      for _ <- 1..:rand.uniform(3), do: :erlang.yield()
      {:ok, Keyword.fetch!(opts, :effect)}
    end

    @impl true
    def undo(_v, _a, _c, _o), do: :ok
  end

  defmodule Adapter do
    @moduledoc false
    @behaviour AshPPlan.Reactor.Adapter

    @impl true
    def id, do: :cancel_storm_fx
    @impl true
    def available?, do: true
    @impl true
    def ops, do: [:file_write, :human_approve]

    @impl true
    def step(op, options) do
      table = %{
        file_write: {Fx, []},
        human_approve: {Steps.Await, [signal: "go", timeout: nil]}
      }

      AshPPlan.Reactor.Adapter.resolve(__MODULE__, table, op, options)
    end
  end

  setup do
    H.install_extra_adapter!(:cancel_storm_fx, Adapter)
    H.reset_ets_table!(@state_tab)
    H.reset_ets_table!(@recovery_tab)
    path = H.tmp_dets_path!("engine-cancel-storm")
    {:ok, dets} = Dets.start_link(path: path)

    :ets.insert(@state_tab, [
      {:dets, dets},
      {:path, path},
      {:killer_done, false}
    ])

    {:ok, _} =
      Agent.start_link(
        fn ->
          %{
            ops: 0,
            seqs_pre: [],
            seqs_post: [],
            seen_ids: MapSet.new(),
            runs: MapSet.new(),
            ready: MapSet.new(),
            keepers: [],
            crashes: []
          }
        end,
        name: __MODULE__.Log
      )

    %{path: path, dets: dets}
  end

  test "4-worker cancel storm over Dets survives a hard kill and reopen with all invariants" do
    Process.flag(:trap_exit, true)

    try do
      workers = for w <- 1..@workers, do: Task.async(fn -> worker(w) end)
      worker_pids = Enum.map(workers, & &1.pid)

      killer =
        Task.async(fn ->
          t0 = System.monotonic_time(:millisecond)
          wait_barrier(t0)

          IO.puts(
            "[storm] barrier open after #{div(System.monotonic_time(:millisecond) - t0, 1000)}s"
          )

          H.kill_and_await_down!(dets!(), 10_000)

          {keeper, reopened} =
            H.open_under_keeper!(path!(),
              budget_ms: 30_000,
              retry?: false,
              label: "REOPEN_REFUSED"
            )

          Agent.update(__MODULE__.Log, &%{&1 | keepers: [keeper | &1.keepers]})
          :ets.insert(@state_tab, [{:dets, reopened}, {:killer_done, true}])
          :ok
        end)

      for {_ref, res} <- Task.yield_many(workers ++ [killer], 840_000) do
        case res do
          {:ok, :ok} -> :ok
          {:ok, other} -> flunk("worker/killer failed: #{inspect(other)}")
          {:exit, reason} -> flunk("worker/killer exited: #{inspect(reason)}")
          nil -> report_stall(worker_pids)
        end
      end

      assert killer_done?(),
             "storm ops finished but killer never reopened: ops=#{log_get(& &1.ops)}"

      storm_runs = log_get(& &1.runs) |> MapSet.to_list() |> Enum.sort()
      assert length(storm_runs) >= @workers, "too few runs started: #{inspect(storm_runs)}"

      drain_and_verify(storm_runs)
      verify_seqs()
    after
      for k <- log_get(& &1.keepers), do: H.release_keeper(k)
      H.stop_store(dets!())
    end
  end

  defp report_stall(worker_pids) do
    %{ops: ops, crashes: crashes} = log_get(& &1)
    d = dets!()

    IO.puts(
      "[stall-dump] ops=#{ops} killer_done=#{killer_done?()} " <>
        "crashes=#{inspect(Enum.take(crashes, 3), limit: 20)} " <>
        "dets=#{inspect(d)} alive=#{is_pid(d) and Process.alive?(d)}"
    )

    for pid <- [d | worker_pids], is_pid(pid) and Process.alive?(pid) do
      {:backtrace, bin} = Process.info(pid, :backtrace)
      IO.puts(["[stall-dump] #{inspect(pid)} backtrace:\n", bin])
    end

    flunk("storm did not finish: ops=#{ops} killer_done=#{killer_done?()}")
  end

  # -- workers ----------------------------------------------------------------------------------

  defp worker(w) do
    :rand.seed(:exsss, {1000 + w, w * 77, 42})
    loop(w, 0, [])
  end

  defp loop(_w, seen, _mine) when seen >= @ops_per_worker, do: :ok

  defp loop(w, seen, mine) do
    if log_get(& &1.ops) >= @total_ops do
      :ok
    else
      case bounded_churn(w, seen, mine) do
        {:acked, mine2} ->
          Agent.update(__MODULE__.Log, fn s ->
            %{s | ops: s.ops + 1, ready: MapSet.put(s.ready, w)}
          end)

          loop(w, seen + 1, mine2)

        :retry ->
          await_store_progress(dets!())
          loop(w, seen, mine)
      end
    end
  end

  defp bounded_churn(w, seen, mine) do
    task = Task.async(fn -> churn(w, seen, mine) end)

    case Task.yield(task, @op_timeout_ms) do
      {:ok, result} ->
        result

      nil ->
        Task.shutdown(task, :brutal_kill)
        log_crash(%{kind: :op_timeout, reason: "op exceeded #{@op_timeout_ms}ms"})
        recover_if_broken()
        :retry

      {:exit, reason} ->
        log_crash(%{kind: :op_exit, reason: inspect(reason, limit: 30)})
        recover_if_broken()
        :retry
    end
  end

  defp recover_if_broken(_dead \\ nil) do
    store = dets!()

    cond do
      is_pid(store) and Process.alive?(store) and H.wedged?(store) ->
        log_crash(%{kind: :store_wedge, reason: "server alive but unresponsive to health ping"})
        recover_store()

      is_pid(store) and not Process.alive?(store) and killer_done?() ->
        recover_store()

      true ->
        :ok
    end
  end

  defp await_store_progress(old_store) do
    if is_pid(old_store) and not Process.alive?(old_store) and not killer_done?() do
      H.wait_until!(fn -> dets!() != old_store or killer_done?() end, 30_000)
    else
      :erlang.yield()
    end
  end

  defp recover_store do
    if :ets.insert_new(@recovery_tab, {:lock, System.unique_integer([:positive])}) do
      try do
        H.kill_and_await_down!(dets!(), 10_000)
        current = dets!()

        unless is_pid(current) and Process.alive?(current) and not H.wedged?(current) do
          {keeper, reopened} =
            H.open_under_keeper!(path!(),
              budget_ms: 30_000,
              retry?: false,
              label: "RECOVERY_REFUSED"
            )

          Agent.update(__MODULE__.Log, &%{&1 | keepers: [keeper | &1.keepers]})
          :ets.insert(@state_tab, {:dets, reopened})
        end
      after
        :ets.delete(@recovery_tab, :lock)
      end
    else
      H.wait_until!(fn -> :ets.lookup(@recovery_tab, :lock) == [] end, 30_000)
    end
  end

  defp churn(w, seen, mine) do
    if rem(seen, 4) == 0, do: fresh_run(w, seen, mine), else: pick_existing(w, seen, mine)
  catch
    kind, reason ->
      log_crash(%{kind: kind, reason: inspect(reason, limit: 30)})
      :retry
  end

  defp fresh_run(w, seen, mine) do
    # Capture phase atomically with store handle so a pre-kill seq cannot be misfiled post-kill.
    store = dets!()
    phase = killer_done?()
    id = "storm-w#{w}-r#{seen}"
    {:ok, rec} = Engine.start(store, spine(id), store_module: Dets)
    log_run_and_seq(id, rec.seq, phase)
    settle_op(store, id)
    {:acked, [id | mine]}
  end

  defp pick_existing(w, seen, mine) do
    store = dets!()

    if Enum.all?(mine, &terminal?(store, &1)) do
      fresh_run(w, seen, mine)
    else
      rand_op(store, Enum.random(mine))
      {:acked, mine}
    end
  end

  defp rand_op(store, id) do
    case :rand.uniform(3) do
      1 -> Engine.cancel(store, id, store_module: Dets)
      2 -> Engine.signal(store, id, "go", :storm, store_module: Dets)
      _ -> settle_op(store, id)
    end
  end

  defp settle_op(store, id) do
    case Engine.attempt(store, id, store_module: Dets, lease_ms: 500) do
      {:parked, _} ->
        if :rand.uniform(2) == 1 do
          Engine.signal(store, id, "go", :storm, store_module: Dets)
          Engine.attempt(store, id, store_module: Dets, lease_ms: 500)
        end

      _other ->
        :ok
    end

    :ok
  end

  # -- drain + invariants -----------------------------------------------------------------------

  defp drain_and_verify(runs) do
    sweep("release_all pass", fn store ->
      Enum.each(runs, fn id ->
        try do
          Dets.release_all(store, id)
        catch
          :exit, _ -> :ok
        end
      end)
    end)

    drain_passes(runs, System.monotonic_time(:millisecond) + 15_000, 60)

    sweep("post-kill court scan", fn store ->
      missing = Enum.filter(runs, &(Engine.fetch(store, &1, store_module: Dets) == nil))
      assert missing == [], "lost acked runs across kill/reopen: #{inspect(missing)}"

      stuck = Enum.filter(runs, &(not terminal?(store, &1)))

      assert stuck == [],
             "#{length(stuck)} non-terminal runs: " <>
               inspect(Enum.map(Enum.take(stuck, 10), &{&1, fetch_status(store, &1)}))

      cancelling =
        Enum.filter(runs, fn id ->
          s = fetch_status(store, id)
          s == :cancelling or Status.rolling_back?(s)
        end)

      assert cancelling == [], "runs still rolling back: #{inspect(cancelling)}"

      claimed =
        for id <- runs,
            %{claimed_by: owner} = Engine.fetch(store, id, store_module: Dets),
            not is_nil(owner),
            do: {id, owner}

      assert claimed == [], "orphan claims on terminal runs: #{inspect(claimed)}"

      zombies =
        for id <- runs,
            w = Dets.waiters(store, id),
            w != [],
            into: %{},
            do: {id, w}

      assert zombies == %{}, "zombie waiters on terminal runs: #{inspect(zombies, limit: 10)}"

      for id <- runs do
        assert :ended = Engine.attempt(store, id, store_module: Dets),
               "run #{id} did not refuse re-execution"
      end
    end)
  end

  defp drain_passes(runs, deadline, min_passes) do
    {_store, done} =
      sweep("drain pass", fn store ->
        nonterminal = Enum.filter(runs, &(not terminal?(store, &1)))

        Enum.each(nonterminal, fn id ->
          try do
            # Parked Steps.Await waiters have timeout: nil, so attempt alone re-parks them;
            # deliver the expected "go" signal and re-attempt to drain genuinely to completion.
            case Engine.attempt(store, id, store_module: Dets, lease_ms: 500) do
              {:parked, _} ->
                Engine.signal(store, id, "go", :storm_drain, store_module: Dets)
                Engine.attempt(store, id, store_module: Dets, lease_ms: 500)

              _other ->
                :ok
            end
          catch
            :exit, _ -> :ok
          end
        end)

        nonterminal == []
      end)

    cond do
      done ->
        :ok

      min_passes <= 0 and System.monotonic_time(:millisecond) > deadline ->
        :ok

      true ->
        :erlang.yield()
        drain_passes(runs, deadline, max(min_passes - 1, 0))
    end
  end

  defp sweep(label, fun) do
    H.bounded_sweep(&dets!/0, label, @sweep_timeout_ms, 3, &recover_if_broken/1, fun)
  end

  defp verify_seqs do
    %{seqs_pre: pre, seqs_post: post} = log_get(& &1)

    assert pre != [] and post != [],
           "no seqs logged (pre: #{length(pre)}, post: #{length(post)})"

    assert Enum.max(pre) < Enum.min(post),
           "seq not monotone across kill/reopen: max(pre)=#{Enum.max(pre)}, min(post)=#{Enum.min(post)}"
  end

  # -- spine ------------------------------------------------------------------------------------

  defp spine(id) do
    tasks = [
      {:a, "File.Write", :file_write},
      {:b, "File.Write", :file_write},
      {:wait, "Human.Approve", :human_approve}
    ]

    specs =
      tasks
      |> Enum.with_index()
      |> Enum.map(fn {{tid, cap, _op}, i} ->
        base = [id: tid, capability: cap, authority: :construct]
        if i == 0, do: base, else: base ++ [after: [elem(Enum.at(tasks, i - 1), 0)]]
      end)

    {:ok, model} = Model.new(name: "cancel-storm-#{id}", goal: "g", tasks: specs)

    bindings =
      Map.new(tasks, fn {tid, cap, op} ->
        {tid,
         %Realization{
           capability: cap,
           provider: :cancel_storm_fx,
           binding: %{adapter: :cancel_storm_fx, op: op},
           options: [effect: tid]
         }}
      end)

    %{id: id, model: model, bindings: bindings, inputs: %{input: %{}}, context: %{}, parent: nil}
  end

  # -- barrier & plumbing -----------------------------------------------------------------------

  defp wait_barrier(t0) do
    deadline = System.monotonic_time(:millisecond) + @barrier_deadline_ms
    wait_barrier_loop(t0, deadline)
  end

  defp wait_barrier_loop(t0, deadline) do
    {ready, ops, runs} =
      log_get(fn s -> {MapSet.size(s.ready), s.ops, MapSet.size(s.runs)} end)

    cond do
      ready >= @workers and ops >= 1 ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        elapsed = div(System.monotonic_time(:millisecond) - t0, 1000)

        flunk(
          "KILLER_REFUSED{:barrier_timeout, ready=#{ready}/#{@workers}, ops=#{ops}, " <>
            "runs=#{runs}, elapsed=#{elapsed}s}"
        )

      true ->
        :erlang.yield()
        wait_barrier_loop(t0, deadline)
    end
  end

  # Nil MUST return false so a lost acked run is never silently counted as terminal.
  defp terminal?(store, id) do
    case Engine.fetch(store, id, store_module: Dets) do
      %{status: s} -> Status.terminal?(s)
      nil -> false
    end
  end

  defp fetch_status(store, id) do
    case Engine.fetch(store, id, store_module: Dets) do
      %{status: s} -> s
      nil -> :not_found
    end
  end

  defp log_run_and_seq(id, seq, phase) do
    Agent.update(__MODULE__.Log, fn s ->
      s = %{s | runs: MapSet.put(s.runs, id)}

      if id in s.seen_ids do
        s
      else
        key = if phase, do: :seqs_post, else: :seqs_pre
        %{s | seen_ids: MapSet.put(s.seen_ids, id)} |> Map.update!(key, &[seq | &1])
      end
    end)
  end

  defp log_crash(crash),
    do: Agent.update(__MODULE__.Log, &%{&1 | crashes: [crash | &1.crashes]})

  defp log_get(fun), do: Agent.get(__MODULE__.Log, fun)
  defp dets!, do: :ets.lookup_element(@state_tab, :dets, 2)
  defp path!, do: :ets.lookup_element(@state_tab, :path, 2)
  defp killer_done?, do: :ets.lookup_element(@state_tab, :killer_done, 2)
end
