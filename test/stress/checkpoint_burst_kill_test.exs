defmodule AshPPlan.Reactor.Durable.CheckpointBurstKillTest do
  @moduledoc """
  STRESS: kill window INSIDE the checkpoint write path. 8 writers hammer `Engine.attempt` on
  `Store.Dets` continuously (5-step runs) while a killer fires 12 kill/reopen rounds at 250ms
  intervals. Because every Dets `handle_call` is `:dets.insert` + `:dets.sync`, a wall-clock
  kill under that load lands mid-`record`/mid-`:dets.sync` with high probability.

  Pattern (ported from `EngineCancelStormTest`): the FIRST kill is gated on a barrier (every
  writer has acked at least one op AND the acked-op counter is >= 1) with a killer-owned
  deadline — a miss is a typed `KILLER_REFUSED`, never a hang; later rounds fire on the
  interval under full write load. Writers run each op under a bounded timeout (30s
  `Task.yield` + brutal kill; a miss is counted as a wedge and recovered by kill+reopen on
  the same path). The reopened store is owned by an unlinked keeper, and the final court runs
  in bounded sweeps with typed `DRAIN_REFUSED` refusals. Volume (writers stop once 400 acked
  attempts are in — court floor 200) is sized to the measured cost curve: the prior unbounded
  "writer spins until 1000 attempts" gate stalled past the 600s batch budget under store
  contention.

  Per-round assertions (in the killer, immediately after each reopen):

    1. No zombie lock: the reopen completes in <30s (typed refusal naming the round otherwise).
    2. Seq monotone across reopen: the post-reopen probe checkpoint's seq strictly exceeds the
       max seq acked before the kill (no counter reset, no lost synced write ahead of it).
    3. Zero acked-write loss for the kill window: every run that acked a write since the
       previous kill still exists with all of its acked attempts' checkpoints intact.
    4. Typed-only failures: writer failures observed in the window are kill-exits or typed
       `{:error, reason}`; a raise/throw is logged as an untyped crash and fails the test.

  A full-court final pass verifies ALL acked writes across all 12 rounds (not just windows),
  drains every run to terminal status, asserts no zombie waiters and `:ended` refusal on
  re-execution — every drain/sweep bounded, never skipped.
  """

  use ExUnit.Case, async: false

  @moduletag :stress
  # 600s was calibrated on a solo run (~250s) and repeatedly timed out when the full
  # stress suite shared the machine (783s wall under contention, W23-7 soak): the
  # test itself is correct, the cap was solo-calibrated. 1200s absorbs loaded runs.
  @moduletag timeout: 1_200_000

  alias AshPPlan.Reactor.Durable.{Engine, Status}
  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.{Realization, Workflow.Model}

  @writers 8
  @rounds 12
  @round_sync_timeout_ms 10_000
  @reopen_budget_ms 30_000
  @barrier_deadline_ms 120_000
  @steps 5
  @target_checkpoints 800
  @writer_budget_ms 180_000
  # Proven per-op bound (EngineCancelStormTest @op_timeout_ms): every Dets handle_call is
  # insert + :dets.sync, so at 8 writers the server serialises a sync backlog and an op can
  # legitimately take tens of seconds under load. The prior 10s bound misclassified
  # healthy-but-slow ops as wedges, and each false wedge fired a kill+reopen recovery that
  # made every subsequent op slower still — the wedge spiral behind "writer/killer timed out".
  @op_timeout_ms 30_000
  @sweep_timeout_ms 120_000
  @sweep_attempts 3
  @pt :checkpoint_burst_kill
  @keeper_tab :checkpoint_burst_kill_keepers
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
    def step(:write, options),
      do: {:ok, {AshPPlan.Reactor.Durable.CheckpointBurstKillTest.Fx, options}}
  end

  setup do
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(
        Map.new(previous),
        :cbk_fx,
        AshPPlan.Reactor.Durable.CheckpointBurstKillTest.Adapter
      )
    )

    on_exit(fn -> Application.put_env(:ash_pplan, :extra_adapters, previous) end)

    :ets.new(@keeper_tab, [:named_table, :public, :set]) || :ok

    :ets.new(@recovery_tab, [:named_table, :public, :set]) || :ok

    path =
      Path.join(
        System.tmp_dir!(),
        "checkpoint-burst-kill-#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
      )

    File.rm(path)
    File.rm(path <> ".lock")

    {:ok, dets} = Dets.start_link(path: path)

    :persistent_term.put(@pt, %{
      dets: dets,
      path: path,
      rounds_done: 0,
      last_kill_at: 0,
      untyped: [],
      ready: MapSet.new(),
      t0: System.monotonic_time(:millisecond)
    })

    {:ok, _} =
      Agent.start_link(
        fn ->
          %{
            acks: [],
            max_seq: 0,
            counts: %{attempt: 0, start: 0, kill_exit: 0, typed_error: 0, untyped: 0, wedges: 0}
          }
        end,
        name: __MODULE__.Log
      )

    on_exit(fn ->
      :persistent_term.erase(@pt)
      File.rm(path)
      File.rm(path <> ".lock")
    end)

    %{path: path, dets: dets}
  end

  test "8-writer checkpoint burst survives 12 mid-write kill/reopen rounds with zero acked loss" do
    Process.flag(:trap_exit, true)

    writers = for w <- 1..@writers, do: Task.async(fn -> writer(w) end)

    killer =
      Task.async(fn ->
        for round <- 1..@rounds do
          if round == 1 do
            # Barrier: every writer has acked at least one op (its readiness) AND the acked-op
            # counter is >= 1. A state barrier, not a wall-clock race; a killer-owned deadline
            # turns a wedged pipeline into a typed refusal, never a hang.
            wait_barrier()
            IO.puts("[cbk] barrier open (all writers ready, >=1 acked op)")
          end

          wait_write_window!(round)
          kill_and_reopen(round)
        end

        put_pt(rounds_done: @rounds)
        :ok
      end)

    # if the killer dies mid-storm, writers must stop instead of spinning to the 540s timeout
    killer_mon = Process.monitor(killer.pid)

    spawn(fn ->
      receive do
        {:DOWN, ^killer_mon, _, _, _} -> put_pt(rounds_done: @rounds)
      end
    end)

    tasks = writers ++ [killer]

    for {_ref, res} <- Task.yield_many(tasks, 540_000) do
      case res do
        {:ok, :ok} ->
          :ok

        {:ok, other} ->
          flunk("writer/killer failed: #{inspect(other, limit: 20)}")

        {:exit, reason} ->
          flunk("writer/killer exited: #{inspect(reason, limit: 30)}")

        nil ->
          log = Agent.get(log_name(), & &1)

          IO.puts("""
          [stall-dump] counts=#{inspect(log.counts)} rounds_done=#{pt().rounds_done} max_seq=#{log.max_seq} dets_alive=#{is_pid(dets!()) and Process.alive?(dets!())}
          """)

          flunk("writer/killer timed out")
      end
    end

    final_court()
  end

  # -- killer ------------------------------------------------------------------------------------

  # Retry open with yield inside the monotonic budget; a mid-sync kill can transiently leave the
  # file unopenable. Reports the FIRST transient failure observed so the court keeps the evidence.
  defp reopen_with_retry(me, round, path, deadline, first_error \\ nil) do
    res =
      try do
        Dets.start_link(path: path)
      rescue
        e -> {:raised, e}
      end

    case res do
      {:ok, pid} ->
        IO.puts(
          :stderr,
          "[cbk-keeper] round=#{round} res={:ok, #{inspect(pid)}} retries_used=#{not is_nil(first_error)} " <>
            "first_error=#{inspect(first_error, limit: 6)}"
        )

        send(me, {:reopened, pid})

        receive do
          :done -> GenServer.stop(pid)
        end

      {:error, reason} = other ->
        if System.monotonic_time(:millisecond) < deadline do
          :erlang.yield()
          reopen_with_retry(me, round, path, deadline, first_error || reason)
        else
          send(me, {:reopen_failed, round, first_error || other})
        end

      other ->
        send(me, {:reopen_failed, round, other})
    end
  end

  defp wait_write_window!(_round) do
    store = dets!()
    base_attempts = attempt_acks()
    base_red = store_reductions(store)
    min_attempts = base_attempts + @writers
    deadline = System.monotonic_time(:millisecond) + @round_sync_timeout_ms
    do_wait_write_window(store, min_attempts, base_red, deadline)
  end

  defp do_wait_write_window(store, min_attempts, base_red, deadline) do
    cond do
      System.monotonic_time(:millisecond) > deadline ->
        :ok

      attempt_acks() >= min_attempts and in_flight_writes() > 0 and
          store_reductions(store) > base_red ->
        :ok

      true ->
        :erlang.yield()
        do_wait_write_window(store, min_attempts, base_red, deadline)
    end
  end

  defp attempt_acks do
    Agent.get(log_name(), fn s -> s.counts.attempt end)
  end

  defp in_flight_writes do
    case :ets.lookup(@keeper_tab, :in_flight) do
      [{:in_flight, n}] -> n
      [] -> 0
    end
  end

  defp store_reductions(pid) when is_pid(pid) do
    case Process.info(pid, :reductions) do
      {:reductions, r} -> r
      nil -> 0
    end
  end

  defp store_reductions(_), do: 0

  # One kill/reopen round. After the barrier-gated first kill, kills fire once fresh writes
  # have landed and writers are actively in flight, so they land inside the checkpoint write
  # path (insert + sync) rather than between ops.
  defp kill_and_reopen(round) do
    old = dets!()
    pre_max = Agent.get(log_name(), & &1.max_seq)
    now_ms = System.monotonic_time(:millisecond)
    put_pt(last_kill_at: now_ms)

    kill_and_await_down!(old, 10_000)

    # Reopen under an unlinked keeper: the keeper's link must not tear the reopened store
    # down with the killer task, and the reopen timing IS the zombie-lock assertion.
    t0 = System.monotonic_time(:millisecond)
    me = self()

    keeper =
      spawn(fn ->
        # trap BEFORE start_link: if the open fails (init {:stop, ...}), the store's exit
        # signal would otherwise kill this keeper silently and the killer would see only a
        # timeout instead of the typed open-failure reason.
        Process.flag(:trap_exit, true)

        receive do
          {:open, path} ->
            # A kill inside the write path can transiently leave the file unopenable
            # ({:not_a_dets_file, ...}) while the dead owner's tail flush settles; a real
            # supervisor retries. Retry inside the zombie-lock budget.
            reopen_with_retry(
              me,
              round,
              path,
              System.monotonic_time(:millisecond) + @reopen_budget_ms
            )
        end
      end)

    :ets.insert(@keeper_tab, {round, keeper})

    # release the previous round's keeper (its store was the one just killed)
    case round > 1 && :ets.lookup(@keeper_tab, round - 1) do
      [{_, prev_keeper}] when is_pid(prev_keeper) -> send(prev_keeper, :done)
      _ -> :ok
    end

    send(keeper, {:open, pt().path})

    reopened =
      receive do
        {:reopened, pid} ->
          put_pt(dets: pid)
          pid

        {:reopen_failed, ^round, {:error, {:path_in_use, _}}} ->
          tab = AshPPlan.Reactor.Durable.Store.Dets.PathLock
          :erlang.yield()

          slots =
            case :ets.whereis(tab) do
              :undefined ->
                []

              t ->
                Enum.map(:ets.tab2list(t), fn {p, owner, _tick} ->
                  {p, owner, alive: Process.alive?(owner)}
                end)
            end

          flunk(
            "REOPEN_REFUSED{:path_in_use, round=#{round}} old_alive=#{is_pid(old) and Process.alive?(old)} " <>
              "dets=#{inspect(dets!())} dets_alive=#{is_pid(dets!()) and Process.alive?(dets!())} " <>
              "slots=#{inspect(slots, limit: 20)}"
          )

        {:reopen_failed, ^round, reason} ->
          flunk("REOPEN_REFUSED{:open_failed, round=#{round}, reason=#{inspect(reason)}}")
      after
        @reopen_budget_ms ->
          {:backtrace, bin} =
            case Process.info(keeper, :backtrace) do
              nil -> {:backtrace, "keeper DEAD (was it killed?)"}
              bt -> bt
            end

          flunk(
            "REOPEN_REFUSED{:zombie_lock, round=#{round}, budget_ms=#{@reopen_budget_ms}}\n" <>
              "keeper alive=#{Process.alive?(keeper)} backtrace:\n" <> bin
          )
      end

    reopen_ms = System.monotonic_time(:millisecond) - t0

    assert reopen_ms < @reopen_budget_ms,
           "round #{round}: reopen took #{reopen_ms}ms (zombie lock)"

    # All killer-side store ops are bounded sweeps: a reopened store that wedges is killed,
    # recovered and the check redone -- the killer must never hang on an :infinity call.
    {reopened, probe} =
      bounded_sweep(reopened, "round #{round} probe", fn store ->
        {:ok, probe} =
          Dets.record(store, "probe-run", "round-#{round}", "probe", {:round, round}, %{})

        {store, probe}
      end)

    assert probe.seq > pre_max,
           "round #{round}: seq not monotone across reopen (probe=#{probe.seq}, pre-kill max=#{pre_max})"

    Agent.update(log_name(), fn s -> %{s | max_seq: max(s.max_seq, probe.seq)} end)

    # zero acked-write loss in the kill window: everything acked since the previous kill must
    # already be durable and present on the reopened store. Starts demand existence; attempts
    # demand checkpoints. The whole window court is one bounded sweep; failures are collected
    # and asserted HERE, on a completed sweep.
    window =
      Agent.get(log_name(), fn s -> Enum.filter(s.acks, fn a -> a.at > now_ms end) end)

    started = window |> Enum.filter(&(&1.kind == :start)) |> MapSet.new(& &1.run)
    attempt_runs = window_runs(window)

    {^reopened, failures} =
      bounded_sweep(reopened, "round #{round} window court", fn store ->
        f =
          for run_id <- started,
              Engine.fetch(store, run_id, store_module: Dets) == nil,
              do: "round #{round}: lost acked run #{run_id}"

        f =
          f ++
            for {run_id, attempts} <- attempt_runs,
                not is_nil(Engine.fetch(store, run_id, store_module: Dets)),
                cps = Dets.checkpoints(store, run_id),
                map_size(cps) < attempts,
                do:
                  "round #{round}: run #{run_id} has #{map_size(cps)} checkpoints, " <>
                    "#{attempts} attempts were acked before the kill"

        {store, f}
      end)

    assert failures == [], "window court failures: #{inspect(failures, limit: 10)}"

    IO.puts(
      "[cbk] round=#{round} reopen_ms=#{reopen_ms} probe_seq=#{probe.seq} pre_max=#{pre_max} " <>
        "window_runs=#{map_size(window_runs(window))}"
    )
  end

  # -- writers -----------------------------------------------------------------------------------

  defp writer(w) do
    :rand.seed(:exsss, {31 + w, w * 13, 7})
    writer_loop(w)
  end

  # Writers stop when the killer is done AND the volume floor is in (or the writer budget is
  # spent — a typed, bounded stop, never an unbounded spin to the module timeout).
  defp writer_loop(w) do
    log = Agent.get(log_name(), & &1)

    volume_in = log.counts.attempt >= @target_checkpoints / 2
    rounds_done = pt().rounds_done >= @rounds
    budget_spent = System.monotonic_time(:millisecond) - pt().t0 > @writer_budget_ms

    cond do
      rounds_done and volume_in ->
        :ok

      rounds_done and budget_spent ->
        IO.puts(
          :stderr,
          "[cbk-writer] writer #{w} stopping on budget: attempts=#{log.counts.attempt} " <>
            "(floor #{div(@target_checkpoints, 2)})"
        )

        :ok

      true ->
        run_one(w)
        writer_loop(w)
    end
  end

  # One full 5-step run, continuously. Kill-straddling calls exit; the run is abandoned (its
  # acked prefix is courted in the window check and the final court) and the writer starts a
  # fresh run against the reopened store.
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
        log_typed(:start, id, other)
        mark_ready(w)

      :timeout ->
        log_wedge()
        recover_store()
    end
  rescue
    e ->
      log_untyped(:raised, inspect(e, limit: 15), w)
  catch
    :throw, {:store_exit, reason} ->
      if store_exit?(reason) do
        log_kill_exit()

        wait_until(
          fn -> (is_pid(dets!()) and Process.alive?(dets!())) or pt().rounds_done >= @rounds end,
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
        log_typed(:attempt, id, reason)

      {:ok, {:failed, reason}} ->
        log_typed(:failed, id, reason)

      :timeout ->
        log_wedge()
        recover_store()
    end
  end

  # bounded/3: run fun in a supervised task; a store wedge (alive server, :infinity call that
  # never replies) pins a writer forever otherwise. A timeout is brutal-killed, counted as a
  # wedge, and triggers recovery — never an untyped failure of the writer itself.
  defp bounded(label, timeout_ms, fun) do
    task =
      Task.async(fn ->
        :ets.update_counter(@keeper_tab, :in_flight, 1, {:in_flight, 0})

        try do
          {:ok, fun.()}
        rescue
          e -> {:raised, e}
        catch
          :exit, e -> {:exit_caught, e}
        after
          :ets.update_counter(@keeper_tab, :in_flight, -1, {:in_flight, 0})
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
        :ets.update_counter(@keeper_tab, :in_flight, -1, {:in_flight, 0})
        IO.puts(:stderr, "[cbk-wedge] #{label} exceeded #{timeout_ms}ms")
        :timeout
    end
  end

  defp log_wedge, do: Agent.update(log_name(), fn s -> update_in(s.counts.wedges, &(&1 + 1)) end)

  # -- wedge recovery -----------------------------------------------------------------------------

  defp wedged?(store) do
    try do
      GenServer.call(store, {:get_run, "__ping__"}, 2_000)
      false
    catch
      :exit, _ -> true
    end
  end

  # One recovery at a time via an ETS lock; everyone else keeps retrying against pt().dets,
  # which the recovery swaps atomically. Mirrors the killer's keeper-open path.
  defp recover_store do
    unless :ets.insert_new(@recovery_tab, {:lock, System.unique_integer([:positive])}) do
      wait_until(fn -> :ets.lookup(@recovery_tab, :lock) == [] end, @reopen_budget_ms)
    else
      try do
        old = dets!()

        if is_pid(old) and Process.alive?(old) and wedged?(old) do
          kill_and_await_down!(old, 10_000)
        end

        unless is_pid(dets!()) and Process.alive?(dets!()) and not wedged?(dets!()) do
          me = self()

          keeper =
            spawn(fn ->
              Process.flag(:trap_exit, true)

              receive do
                {:open, path} ->
                  case Dets.start_link(path: path) do
                    {:ok, pid} ->
                      send(me, {:reopened, pid})

                      receive do
                        :done -> GenServer.stop(pid)
                      end

                    other ->
                      send(me, {:reopen_failed, other})
                  end
              end
            end)

          send(keeper, {:open, pt().path})

          receive do
            {:reopened, pid} ->
              :ets.insert(@keeper_tab, {:recovery, keeper})
              put_pt(dets: pid)

            {:reopen_failed, reason} ->
              flunk("RECOVERY_REFUSED{:open_failed, reason=#{inspect(reason, limit: 10)}}")
          after
            @reopen_budget_ms ->
              flunk("RECOVERY_REFUSED{:reopen_timeout}")
          end
        end
      after
        :ets.delete(@recovery_tab, :lock)
      end
    end
  end

  # typed-only failures: a store mid-kill answers with a plain exit (:killed / noproc from the
  # dead GenServer). Anything else is untyped and fails the court.
  defp store_exit?(reason) do
    case reason do
      {:killed, _} -> true
      :killed -> true
      {:noproc, _} -> true
      :noproc -> true
      :normal -> true
      _ -> false
    end
  end

  # -- final court -------------------------------------------------------------------------------

  defp final_court do
    store = dets!()
    log = Agent.get(log_name(), & &1)
    acks = Enum.reverse(log.acks)

    runs =
      Enum.reduce(acks, %{}, fn
        %{kind: :attempt, run: r}, acc -> Map.update(acc, r, 1, &(&1 + 1))
        %{kind: :start, run: r}, acc -> Map.put(acc, r, Map.get(acc, r, 0))
      end)

    IO.puts(
      "[cbk] acks=#{length(acks)} runs=#{map_size(runs)} kill_exits=#{log.counts.kill_exit} " <>
        "typed_errors=#{log.counts.typed_error} max_seq=#{log.max_seq}"
    )

    assert log.counts.untyped == 0 and pt().untyped == [],
           "untyped failures observed: #{inspect(pt().untyped, limit: 10)}"

    assert log.counts.kill_exit > 0,
           "no kill-straddling call was ever observed - the kill window missed the write path"

    # drain every run to terminal, bounded: each pass is a supervised sweep; a wedged store
    # times out, is recovered (kill + reopen on the same path) and the pass is redone
    drain(runs |> Map.keys() |> Enum.sort(), @sweep_attempts)

    # full-court zero-loss: every acked write across all rounds is present and intact. Each
    # run is one bounded 30s op (fetch/checkpoints/waiters/attempt): a poison run that wedges
    # the server costs one recovery + retry, not the whole court. Court failures are
    # collected and asserted HERE, on completed per-run ops.
    {store, court} =
      Enum.reduce(Enum.sort(Map.keys(runs)), {store, %{checked: 0, failures: []}}, fn run_id,
                                                                                      {store, acc} ->
        {store, failures} = run_court_op(store, run_id, Map.fetch!(runs, run_id))
        {store, %{acc | checked: acc.checked + 1, failures: failures ++ acc.failures}}
      end)

    assert court.checked == map_size(runs),
           "final court incomplete: #{court.checked}/#{map_size(runs)} runs checked"

    assert court.failures == [],
           "final zero-loss court failures: #{inspect(Enum.take(court.failures, 10), limit: 30)}"

    assert log.counts.attempt >= @target_checkpoints / 4,
           "checkpoint volume too low: #{log.counts.attempt} acked attempts (~1+ checkpoint each)/#{@target_checkpoints}"

    # final store still serves and its seq counter dominates every acked seq
    {store, {:ok, last}} =
      bounded_sweep(store, "final probe", fn store ->
        res = Dets.record(store, "probe-run", "final", "probe", :final, %{})
        {store, res}
      end)

    assert last.seq >= log.max_seq

    # release keepers + final store
    for {_, k} <- :ets.tab2list(@keeper_tab), is_pid(k), do: send(k, :done)

    if is_pid(d = store) and Process.alive?(d), do: GenServer.stop(d)
  end

  # One run's slice of the final court: bounded 30s op, brutal-kill + store recovery + retry
  # on a wedge; after 3 misses a typed refusal NAMING the run.
  defp run_court_op(store, run_id, attempts, try \\ @sweep_attempts)

  defp run_court_op(_store, run_id, _attempts, 0) do
    flunk("DRAIN_REFUSED{final court run #{run_id}}: store wedged on every attempt")
  end

  defp run_court_op(store, run_id, attempts, try) do
    task =
      Task.async(fn ->
        case Engine.fetch(store, run_id, store_module: Dets) do
          nil ->
            ["lost run #{run_id}"]

          rec ->
            cps = Dets.checkpoints(store, run_id)
            seqs = cps |> Map.values() |> Enum.map(& &1.seq) |> Enum.sort()

            [
              if(map_size(cps) < attempts,
                do: "run #{run_id}: #{map_size(cps)} checkpoints < #{attempts} acked attempts",
                else: nil
              ),
              if(seqs != Enum.uniq(seqs),
                do: "run #{run_id}: checkpoint seqs not strictly increasing",
                else: nil
              ),
              if(not Status.terminal?(rec.status),
                do: "run #{run_id} never reached a terminal status: #{inspect(rec.status)}",
                else: nil
              ),
              if(Dets.waiters(store, run_id) != [],
                do: "run #{run_id}: zombie waiters",
                else: nil
              ),
              case Engine.attempt(store, run_id, store_module: Dets) do
                :ended -> nil
                other -> "run #{run_id} did not refuse re-execution: #{inspect(other)}"
              end
            ]
            |> Enum.reject(&is_nil/1)
        end
      end)

    case Task.yield(task, 30_000) do
      {:ok, failures} ->
        {store, failures}

      {:exit, reason} ->
        flunk("DRAIN_REFUSED{final court run #{run_id}}: exited: #{inspect(reason, limit: 20)}")

      nil ->
        Task.shutdown(task, :brutal_kill)
        IO.puts(:stderr, "[cbk-wedge] court op #{run_id} wedged; recovering")
        recover_store()
        run_court_op(dets!(), run_id, attempts, try - 1)
    end
  end

  defp drain(runs, passes),
    do: drain(runs, passes, System.monotonic_time(:millisecond) + 15_000)

  defp drain(runs, min_passes, deadline) do
    {store, {all_terminal, _remaining}} =
      bounded_sweep(dets!(), "drain pass", fn store ->
        remaining = Enum.filter(runs, &(not Status.terminal?(fetch_status(store, &1))))

        Enum.each(remaining, fn id ->
          try do
            Engine.attempt(store, id, store_module: Dets, lease_ms: 5_000)
          catch
            :exit, _ -> :ok
          end
        end)

        {store, {remaining == [], remaining}}
      end)

    cond do
      all_terminal ->
        put_pt(dets: store)
        :ok

      min_passes <= 1 and System.monotonic_time(:millisecond) > deadline ->
        flunk("DRAIN_REFUSED{runs never reached terminal status}")

      true ->
        :erlang.yield()
        drain(runs, max(min_passes - 1, 1), deadline)
    end
  end

  # bounded_sweep: run fun in a supervised task; a store wedge (alive server, :infinity call
  # that never replies) would otherwise hang the court to the module timeout. A timeout is
  # brutal-killed, the store recovered, and the sweep redone; after @sweep_attempts a typed
  # refusal. An exited sweep is a typed refusal — a court failure inside the sweep must never
  # be laundered into a retry.
  defp bounded_sweep(_store, label, _fun, 0) do
    flunk("DRAIN_REFUSED{#{label}}: store wedged on every attempt")
  end

  defp bounded_sweep(store, label, fun, attempts) do
    task = Task.async(fn -> fun.(store) end)

    case Task.yield(task, @sweep_timeout_ms) do
      {:ok, {store2, value}} ->
        {store2, value}

      {:exit, reason} ->
        flunk("DRAIN_REFUSED{#{label}}: sweep exited: #{inspect(reason, limit: 20)}")

      nil ->
        Task.shutdown(task, :brutal_kill)
        IO.puts(:stderr, "[cbk-wedge] sweep #{label} exceeded #{@sweep_timeout_ms}ms; recovering")
        recover_store()
        bounded_sweep(dets!(), label, fun, attempts - 1)
    end
  end

  defp bounded_sweep(store, label, fun), do: bounded_sweep(store, label, fun, @sweep_attempts)

  # -- bookkeeping ---------------------------------------------------------------------------------

  defp log_ack(:start, id, seq) do
    now = System.monotonic_time(:millisecond)

    Agent.update(log_name(), fn s ->
      %{s | max_seq: max(s.max_seq, seq), acks: [%{kind: :start, run: id, at: now} | s.acks]}
    end)

    Agent.update(log_name(), fn s -> update_in(s.counts.start, &(&1 + 1)) end)
  end

  defp log_ack(:attempt, id) do
    now = System.monotonic_time(:millisecond)

    Agent.update(log_name(), fn s ->
      %{s | acks: [%{kind: :attempt, run: id, at: now} | s.acks]}
    end)

    Agent.update(log_name(), fn s -> update_in(s.counts.attempt, &(&1 + 1)) end)
  end

  defp log_typed(_op, _id, _reason),
    do: Agent.update(log_name(), fn s -> update_in(s.counts.typed_error, &(&1 + 1)) end)

  defp log_kill_exit,
    do: Agent.update(log_name(), fn s -> update_in(s.counts.kill_exit, &(&1 + 1)) end)

  defp log_untyped(kind, reason, id) do
    Agent.update(log_name(), fn s -> update_in(s.counts.untyped, &(&1 + 1)) end)
    put_pt(untyped: [{kind, id, inspect(reason, limit: 20)} | pt().untyped])
  end

  # collapse attempt acks into %{run_id => acked attempt count}
  defp window_runs(window) do
    window
    |> Enum.filter(&(&1.kind == :attempt))
    |> Enum.reduce(%{}, fn %{run: run}, acc -> Map.update(acc, run, 1, &(&1 + 1)) end)
  end

  # -- spine --------------------------------------------------------------------------------------

  defp spine(id) do
    tids = for i <- 0..(@steps - 1), do: String.to_atom("s#{i}")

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

  # -- kill barrier ------------------------------------------------------------------------------

  defp mark_ready(w), do: put_pt(ready: MapSet.put(pt().ready, w))

  defp ready_count, do: MapSet.size(pt().ready)

  # Killer-owned barrier deadline: a miss refuses with a typed reason instead of hanging to
  # the module timeout, so a wedged pipeline surfaces in <= @barrier_deadline_ms.
  defp wait_barrier do
    deadline = System.monotonic_time(:millisecond) + @barrier_deadline_ms
    wait_barrier_loop(deadline)
  end

  defp wait_barrier_loop(deadline) do
    cond do
      barrier_open?() ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        attempts = Agent.get(log_name(), & &1.counts.attempt)

        flunk(
          "KILLER_REFUSED{:barrier_timeout, ready=#{ready_count()}/#{@writers}, attempts=#{attempts}}"
        )

      true ->
        :erlang.yield()
        wait_barrier_loop(deadline)
    end
  end

  defp barrier_open? do
    %{start: starts, attempt: attempts} = Agent.get(log_name(), & &1.counts)
    ready_count() >= @writers and starts + attempts >= 1
  end

  # -- plumbing -------------------------------------------------------------------------------------

  defp log_name, do: __MODULE__.Log

  defp fetch_status(store, id) do
    case Engine.fetch(store, id, store_module: Dets) do
      %{status: s} -> s
      nil -> :not_found
    end
  end

  defp dets!, do: pt().dets

  defp pt, do: :persistent_term.get(@pt)

  defp put_pt(kvs), do: :persistent_term.put(@pt, Map.merge(pt(), Map.new(kvs)))

  defp kill_and_await_down!(pid, timeout_ms) when is_pid(pid) do
    if Process.alive?(pid) do
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        timeout_ms -> flunk("process #{inspect(pid)} did not exit within #{timeout_ms}ms")
      end
    else
      :ok
    end
  end

  defp kill_and_await_down!(_other, _timeout_ms), do: :ok

  defp wait_until(fun, ms) do
    wait_until_loop(fun, System.monotonic_time(:millisecond) + ms)
  end

  defp wait_until_loop(fun, deadline) do
    if fun.() do
      :ok
    else
      if System.monotonic_time(:millisecond) > deadline, do: flunk("wait_until timed out")
      :erlang.yield()
      wait_until_loop(fun, deadline)
    end
  end
end
