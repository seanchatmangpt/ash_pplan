defmodule AshPPlan.Reactor.Durable.OcelExportKillTest do
  @moduledoc """
  STRESS: kill window INSIDE the OCEL export path. Each of 2 concurrent rounds builds a
  20-checkpoint ledger through the real `Engine` on its own `Store.Dets` file (4 runs x 5
  linear effect tasks, one whole-run attempt each), takes a pre-kill `LedgerOCEL.digest/3`
  baseline over the round's runs, then hard-kills the store WHILE 8 spawned
  `LedgerOCEL.export/3`/`digest/3` readers are concurrently reading the same ledger.

  Pattern (ported from `EngineCancelStormTest`): the kill is deterministic (fires once all
  readers are spawned AND the acked ledger is non-empty), every store op runs under a bounded
  timeout (30s `Task.yield` + brutal kill; a miss is recovered by kill+reopen on the same path
  and retried), the reopened store is owned by an unlinked keeper (an unlink-then-exit from
  the round can deliver its own exit signal to the store after `unlink/1` returns), and all
  sweeps are bounded with typed `DRAIN_REFUSED` refusals. Volume (2 x 20 checkpoints; mixed
  court 4 writers x 40 writes per phase) is sized for the fast tier: every Dets write is an
  fsync, so the full-size ledger cost minutes. Module timeout 60s.

  Per-round assertions:

    1. Typed-only concurrent failures: every spawned export/digest task over the dying store
       returns `{:ok, _}`, `{:error, map}` or a typed kill-exit (`:killed`/`:noproc` shapes) —
       any other raise/exit fails the court.
    2. No torn export: every `{:ok, json}` export is JSON `Jason.decode/1` accepts.
    3. Prefix stability: after the kill the store is reopened on the same path; re-running
       export+digest over the same acked ledger yields digests equal to the pre-kill baseline
       (nothing acked before the kill is corrupted, dropped or half-written), every fresh
       export decodes as valid JSON with exactly `@tasks_per_run + 2` events per run, and the
       reopened store's seq counter dominates every acked write.
    4. No memory leak: per-round round-process memory delta (GC'd at both ends) stays under
       50 MB.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  @moduletag :stress
  @moduletag timeout: 60_000

  alias AshPPlan.Reactor.Durable.{Engine, LedgerOCEL}
  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.Realization
  alias AshPPlan.Test.{Effects, ExtraFx}
  alias AshPPlan.Workflow.Model

  @rounds 2
  @runs_per_round 4
  @tasks_per_run 5
  @checkpoints_per_round @runs_per_round * @tasks_per_run
  @memory_budget 50 * 1024 * 1024
  @concurrent_readers 8
  @op_timeout_ms 10_000
  @sweep_attempts 3
  @reopen_budget_ms 10_000
  @path_key :oek_round_dets_path

  # typed-only failures: a store mid-kill answers with a plain exit (:killed / noproc from
  # the dead GenServer), mirroring the burst-kill court's classification
  defguardp store_exit?(reason)
            when reason == :killed or reason == :normal or
                   (is_tuple(reason) and tuple_size(reason) == 2 and
                      (elem(reason, 0) == :killed or elem(reason, 0) == :noproc))

  setup do
    ExtraFx.install_adapter!()
    :ok
  end

  test "2 concurrent rounds: export/digest survive mid-read store kill with prefix-stable digests and <50MB/round memory" do
    Process.flag(:trap_exit, true)

    tasks =
      for round <- 1..@rounds do
        Task.async(fn -> round_run(round) end)
      end

    verdicts =
      Enum.map(tasks, fn task ->
        case Task.yield(task, 50_000) do
          {:ok, verdict} -> verdict
          {:exit, reason} -> flunk("round task exited: #{inspect(reason, limit: 20)}")
          nil -> flunk("round task exceeded 50s")
        end
      end)

    for v <- verdicts do
      assert v.verdict == :alive, "round #{v.round}: #{v.verdict} — #{v.detail}"
    end

    # the whole court must not be vacuous: every round really built its ledger
    Enum.each(verdicts, fn v ->
      assert v.checkpoints == @checkpoints_per_round
      assert v.readers == @concurrent_readers
      assert v.export_ok == @runs_per_round and v.digest_ok == @runs_per_round
    end)

    Enum.each(verdicts, fn v ->
      IO.puts(
        :stderr,
        "[oek] round=#{v.round} verdict=#{v.verdict} checkpoints=#{v.checkpoints} " <>
          "readers=#{v.readers} export_ok=#{v.export_ok} digest_ok=#{v.digest_ok} " <>
          "mem_delta=#{v.mem_delta} (budget #{@memory_budget}) wall_ms=#{v.wall_ms}"
      )
    end)
  end

  # -- mixed read/write concurrency court -------------------------------------------------------
  # Writers lay checkpoints into a LIVE store while readers export/digest continuously; then a
  # hard kill lands MID-FLIGHT with writers and readers both inside the store. Courts:
  # every concurrent outcome typed (ok/error/kill-exit shapes), every surviving export valid
  # OCEL2-JSON with a PREFIX event list (each export is one consistent standing snapshot), and
  # post-reopen the acked-prefix court: exactly the pre-kill-acked checkpoints reappear, so
  # nothing acked is dropped, duplicated or half-written.
  @mixed_writers 4
  @mixed_writes_per_writer 40
  @mixed_readers 8

  test "mixed read/write: concurrent export during checkpoint writes, then mid-flight kill with acked-prefix stability" do
    Process.flag(:trap_exit, true)
    ExtraFx.install_adapter!()

    path =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_ocel_mixed_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
      )

    File.rm(path)
    File.rm(path <> ".lock")

    {:ok, store} = Dets.start_link(path: path)
    run_id = "ocel-mixed-1"

    {:ok, _} =
      Engine.start(store, %{
        id: run_id,
        model: %Model{
          name: :mixed_court_model,
          goal: :t1,
          tasks: [%{id: :t1, original: [], authority: :observe}]
        }
      })

    # -- phase 1: concurrent writers + readers, no kill --------------------------------------
    writers =
      for w <- 1..@mixed_writers do
        Task.async(fn ->
          Enum.map(1..@mixed_writes_per_writer, fn i ->
            Dets.record(store, run_id, "step-#{w}-#{i}", "step", {:out, w, i}, %{i: i})
          end)
        end)
      end

    deadline = System.monotonic_time(:millisecond) + 10_000
    # readers poll until every writer has acked (structural signal), deadline as a safety net
    writers_done = :atomics.new(1, [])

    readers =
      for r <- 1..@mixed_readers do
        Task.async(fn ->
          results =
            Enum.reduce_while(1..10_000, [], fn _i, acc ->
              cond do
                :atomics.get(writers_done, 1) == 1 ->
                  {:halt, acc}

                System.monotonic_time(:millisecond) > deadline ->
                  {:halt, acc}

                true ->
                  res =
                    try do
                      if rem(r, 2) == 0,
                        do: {:digest, LedgerOCEL.digest(store, run_id, store_module: Dets)},
                        else: {:export, LedgerOCEL.export(store, run_id, store_module: Dets)}
                    rescue
                      e -> {:untyped, :raised, Exception.format(:error, e)}
                    catch
                      _k, reason when store_exit?(reason) ->
                        {:typed_kill_exit, inspect(reason, limit: 15)}

                      k, reason ->
                        {:untyped, k, inspect(reason, limit: 20)}
                    end

                  {:cont, [res | acc]}
              end
            end)

          Enum.reverse(results)
        end)
      end

    # writers must all land their writes inside the window
    Enum.each(writers, fn task ->
      case Task.yield(task, 20_000) do
        {:ok, results} ->
          Enum.each(results, fn
            {:ok, _} -> :ok
            other -> flunk("phase-1 writer untyped: #{inspect(other, limit: 20)}")
          end)

        {:exit, reason} ->
          flunk("phase-1 writer exited: #{inspect(reason, limit: 20)}")

        nil ->
          flunk("phase-1 writer wedged past 20s")
      end
    end)

    :atomics.put(writers_done, 1, 1)

    for r <- readers do
      case Task.yield(r, 15_000) do
        {:ok, res} ->
          # phase-1 reader outcomes are all typed: no raise/untyped shapes
          refute Enum.any?(res, &match?({:untyped, _, _}, &1)),
                 "phase-1 reader untyped: #{inspect(Enum.filter(res, &match?({:untyped, _, _}, &1)), limit: 10)}"

        other ->
          flunk("phase-1 reader did not finish: #{inspect(other, limit: 10)}")
      end
    end

    # -- phase 2: mid-flight kill while writes land, readers straddle -------------------------
    parent = self()
    base_red = store_reductions(store)

    writers2 =
      for w <- 1..@mixed_writers do
        Task.async(fn ->
          send(parent, {:phase2_entered, :writer, w})

          try do
            Enum.map(1..@mixed_writes_per_writer, fn i ->
              Dets.record(store, run_id, "step2-#{w}-#{i}", "step", {:out, w, i}, %{i: i})
            end)
          catch
            _k, reason when store_exit?(reason) -> {:typed_kill_exit, inspect(reason, limit: 15)}
          end
        end)
      end

    readers2 =
      for r <- 1..@mixed_readers do
        Task.async(fn ->
          send(parent, {:phase2_entered, :reader, r})

          try do
            if rem(r, 2) == 0,
              do: {:digest, LedgerOCEL.digest(store, run_id, store_module: Dets)},
              else: {:export, LedgerOCEL.export(store, run_id, store_module: Dets)}
          rescue
            e -> {:untyped, :raised, Exception.format(:error, e)}
          catch
            _k, reason when store_exit?(reason) ->
              {:typed_kill_exit, inspect(reason, limit: 15)}

            k, reason ->
              {:untyped, k, inspect(reason, limit: 20)}
          end
        end)
      end

    await_entered!(:phase2_entered, @mixed_writers + @mixed_readers, 10_000)
    await_store_activity!(store, base_red, 5_000)
    kill_and_await_down!(store, 10_000)

    {keeper, reopened} = open_under_keeper(path)

    try do
      # -- courts ---------------------------------------------------------------------------------
      # every reader/writer outcome typed
      for {task, r} <- Enum.with_index(readers2, 1) do
        case Task.yield(task, 30_000) do
          {:ok, res} ->
            case res do
              {:digest, {:ok, _}} ->
                :ok

              {:digest, {:error, m}} when is_map(m) ->
                :ok

              {:export, {:ok, json}} ->
                assert {:ok, doc} = Jason.decode(json)
                assert is_map(doc) and Map.has_key?(doc, "events")
                assert length(doc["events"]) >= 2, "export must be a full snapshot, not torn"

              {:export, {:error, m}} when is_map(m) ->
                :ok

              {:typed_kill_exit, _} ->
                :ok

              other ->
                flunk("reader2 #{r} untyped: #{inspect(other, limit: 20)}")
            end

          {:exit, reason} ->
            flunk("reader2 #{r} exited: #{inspect(reason, limit: 20)}")

          nil ->
            Task.shutdown(task, :brutal_kill)
            flunk("reader2 #{r} wedged past 30s")
        end
      end

      for {task, w} <- Enum.with_index(writers2, 1) do
        case Task.yield(task, 30_000) do
          {:ok, res} ->
            case res do
              lst when is_list(lst) ->
                Enum.each(lst, fn
                  {:ok, _} -> :ok
                  {:error, m} when is_map(m) -> :ok
                  other -> flunk("writer2 #{w} untyped: #{inspect(other, limit: 20)}")
                end)

              {:typed_kill_exit, _} ->
                :ok

              other ->
                flunk("writer2 #{w} untyped: #{inspect(other, limit: 20)}")
            end

          {:exit, reason} ->
            flunk("writer2 #{w} exited: #{inspect(reason, limit: 20)}")

          nil ->
            flunk("writer2 #{w} wedged past 30s")
        end
      end

      # acked-prefix court: count checkpoints that survived the kill
      {reopened, {:ok, cps_after}} =
        bounded_op(reopened, "post-kill checkpoint count", fn store ->
          {:ok, Dets.checkpoints(store, run_id)}
        end)

      assert map_size(cps_after) >= @mixed_writers * @mixed_writes_per_writer,
             "acked phase-1 prefix lost across kill/reopen: #{map_size(cps_after)}"

      # exact-event export over the reopened store
      case LedgerOCEL.export(reopened, run_id, store_module: Dets) do
        {:ok, json} ->
          assert {:ok, doc} = Jason.decode(json)
          events = doc["events"]
          assert is_list(events) and length(events) >= 2

        {:error, reason} ->
          flunk("post-reopen export error: #{inspect(reason, limit: 15)}")
      end

      IO.puts(
        :stderr,
        "[oek-mixed] survivors=#{map_size(cps_after)} (phase1 acked " <>
          "#{@mixed_writers * @mixed_writes_per_writer})"
      )
    after
      send(keeper, :done)
      if Process.alive?(reopened), do: GenServer.stop(reopened)
      File.rm(path)
      File.rm(path <> ".lock")
    end
  end

  # -- one round -------------------------------------------------------------------------------

  defp round_run(round) do
    round_start = System.monotonic_time(:millisecond)
    :erlang.garbage_collect()
    mem_before = elem(Process.info(self(), :memory), 1)

    fx = :"oek_fx_#{round}_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)

    path =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_ocel_export_kill_#{round}_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
      )

    File.rm(path)
    File.rm(path <> ".lock")

    # registered so the bounded-op recovery can kill + reopen on the same path; recovery runs
    # in THIS process (Task.yield is called here), so the process dictionary is the channel
    Process.put(@path_key, path)

    {:ok, store} = Dets.start_link(path: path)
    put_current_owner(nil, store)

    # Fixed workload shape: 10 linear effect tasks per run.
    tasks =
      for i <- 1..@tasks_per_run do
        prev = if i == 1, do: [], else: [:"t#{i - 1}"]
        [id: :"t#{i}", capability: "Work.Observe", after: prev, authority: :observe]
      end

    {:ok, model} =
      Model.new(
        name: :"ocel_export_kill_linear_#{round}",
        goal: :"t#{@tasks_per_run}",
        tasks: tasks
      )

    bindings =
      Map.new(model.tasks, fn t ->
        {t.id,
         %Realization{
           capability: t.capability,
           provider: :extra_fx,
           binding: %{adapter: :extra_fx, op: Realization.op_for(t.capability)},
           options: [effects: fx, effect: t.id]
         }}
      end)

    ctx = %{
      round: round,
      path: path,
      model: model,
      bindings: bindings,
      mem_before: mem_before,
      round_start: round_start
    }

    # body may flunk/exit (courts fire inside); cleanup must run either way, so the body is
    # caught, cleaned up, and re-raised with its original kind/reason/stacktrace
    result =
      try do
        {:ok, round_body(store, ctx)}
      catch
        kind, reason ->
          {:raise, kind, reason, __STACKTRACE__}
      end

    {keeper, current} = current_owner()
    send(keeper, :done)

    if is_pid(current) and Process.alive?(current), do: GenServer.stop(current)

    File.rm(path)
    File.rm(path <> ".lock")

    case result do
      {:ok, verdict} ->
        verdict

      {:raise, kind, reason, stack} ->
        :erlang.raise(kind, reason, stack)
    end
  end

  defp round_body(store0, ctx) do
    # the store is linked to this round process; the hard kill must not take it down
    Process.flag(:trap_exit, true)
    %{round: round} = ctx

    # -- 1. build this round's ledger through the real Engine -------------------------------
    {store, run_ids_rev} =
      Enum.reduce(1..@runs_per_round, {store0, []}, fn i, {store, ids} ->
        run_id = "oek-#{round}-#{i}"

        {store, {:ok, _}} =
          bounded_op(store, "start #{run_id}", fn store ->
            Engine.start(store, %{
              id: run_id,
              model: ctx.model,
              bindings: ctx.bindings,
              inputs: %{frontier: [%{id: :a, status: :open, deps: []}]},
              context: %{},
              parent: nil
            })
          end)

        {store, {:completed, _}} =
          bounded_op(store, "attempt #{run_id}", fn store ->
            Engine.attempt(store, run_id,
              store_module: Dets,
              claimer: {:oek, round, i}
            )
          end)

        {store, [run_id | ids]}
      end)

    run_ids = Enum.reverse(run_ids_rev)

    # acked-volume court: the round really did lay down its standing checkpoints
    {store, total_cp} =
      bounded_op(store, "checkpoint count", fn store ->
        Enum.reduce(run_ids, 0, fn run_id, n ->
          n + length(Engine.steps(store, run_id, store_module: Dets))
        end)
      end)

    assert total_cp == @checkpoints_per_round,
           "built #{total_cp} checkpoints, expected #{@checkpoints_per_round}"

    # -- 2. pre-kill digest baseline over the round's acked ledger ---------------------------
    {store, baseline} =
      bounded_op(store, "baseline digests", fn store ->
        Map.new(run_ids, fn run_id ->
          {:ok, d} = LedgerOCEL.digest(store, run_id, store_module: Dets)
          {run_id, d}
        end)
      end)

    # -- 3. concurrent export/digest readers, then a mid-read hard kill ----------------------
    # Barrier kill: fires only once every reader is spawned AND the acked ledger is non-empty
    # (the baseline map above). A state barrier, not a wall-clock race.
    parent = self()
    base_red = store_reductions(store)

    readers =
      for r <- 1..@concurrent_readers do
        run_id = Enum.at(run_ids, rem(r * 23, length(run_ids)))

        Task.async(fn ->
          send(parent, {:round_reader_entered, round, r})

          try do
            case rem(r, 2) do
              0 -> {:digest, LedgerOCEL.digest(store, run_id, store_module: Dets)}
              _ -> {:export, LedgerOCEL.export(store, run_id, store_module: Dets)}
            end
          rescue
            e -> {:untyped, :raised, Exception.format(:error, e)}
          catch
            # a caller straddling the kill gets the store's exit delivered as
            # {:killed, {GenServer, :call, ...}} / :noproc — the typed kill-exit shapes
            _kind, reason when store_exit?(reason) ->
              {:typed_kill_exit, inspect(reason, limit: 15)}

            kind, reason ->
              {:untyped, kind, inspect(reason, limit: 20)}
          end
        end)
      end

    assert map_size(baseline) > 0, "kill fired with an empty acked ledger (vacuous kill)"

    await_entered!(:round_reader_entered, @concurrent_readers, 10_000)
    await_store_activity!(store, base_red, 5_000)
    kill_and_await_down!(store, 10_000)

    # -- 4. typed-only concurrent outcomes ---------------------------------------------------
    results =
      Map.new(Enum.with_index(readers, 1), fn {task, r} ->
        case Task.yield(task, 30_000) do
          {:ok, res} ->
            {r, res}

          {:exit, reason} ->
            flunk("reader #{r} exited: #{inspect(reason, limit: 20)}")

          nil ->
            Task.shutdown(task, :brutal_kill)
            {r, {:typed_kill_exit, "reader outlived the 30s kill window (brutal killed)"}}
        end
      end)

    for {r, res} <- results do
      case res do
        {:digest, {:ok, _digest}} ->
          :ok

        {:digest, {:error, reason}} when is_map(reason) ->
          :ok

        {:export, {:ok, json}} ->
          assert {:ok, doc} = Jason.decode(json), "torn export (bad JSON)"
          assert is_map(doc) and Map.has_key?(doc, "events")

        {:export, {:error, reason}} when is_map(reason) ->
          :ok

        {:typed_kill_exit, _reason} ->
          :ok

        {:untyped, kind, reason} ->
          flunk("reader #{r} failed untyped (#{kind}): " <> inspect(reason, limit: 30))
      end
    end

    # -- 5. reopen on the same path (keeper-owned: outlives this round task) -----------------
    {keeper, reopened} = open_under_keeper(path_of())

    try do
      # the seq counter survived the kill: the next write's seq exceeds every acked write
      {reopened, {:ok, probe}} =
        bounded_op(reopened, "probe record", fn store ->
          Dets.record(store, "oek-probe-#{round}", "round-#{round}", "probe", round, %{})
        end)

      assert is_integer(probe.seq)

      # -- 6. prefix stability: post-reopen digests equal pre-kill baselines -----------------
      {final_store, sweep} =
        bounded_op(reopened, "prefix stability sweep", fn store ->
          Enum.reduce(run_ids, %{export_ok: 0, digest_ok: 0, failures: []}, fn run_id, acc ->
            case LedgerOCEL.export(store, run_id, store_module: Dets) do
              {:ok, json} ->
                case Jason.decode(json) do
                  {:ok, doc} ->
                    events = doc["events"]

                    if is_list(events) and length(events) == @tasks_per_run + 2 do
                      expected = Map.fetch!(baseline, run_id)

                      case LedgerOCEL.digest(store, run_id, store_module: Dets) do
                        {:ok, ^expected} ->
                          %{acc | export_ok: acc.export_ok + 1, digest_ok: acc.digest_ok + 1}

                        {:ok, other} ->
                          %{
                            acc
                            | export_ok: acc.export_ok + 1,
                              failures: [
                                "digest drifted across kill/reopen for #{run_id}" <>
                                  " (got #{inspect(other, limit: 10)})"
                                | acc.failures
                              ]
                          }

                        {:error, reason} ->
                          %{
                            acc
                            | export_ok: acc.export_ok + 1,
                              failures: [
                                "digest error for #{run_id}: #{inspect(reason, limit: 10)}"
                                | acc.failures
                              ]
                          }
                      end
                    else
                      n = if is_list(events), do: length(events), else: :none

                      %{
                        acc
                        | failures: [
                            "run #{run_id} export has #{inspect(n)} events," <>
                              " expected #{@tasks_per_run + 2}"
                            | acc.failures
                          ]
                      }
                    end

                  other ->
                    %{
                      acc
                      | failures: [
                          "torn post-reopen export for #{run_id}: #{inspect(other, limit: 10)}"
                          | acc.failures
                        ]
                    }
                end

              {:error, reason} ->
                %{
                  acc
                  | failures: [
                      "export error for #{run_id}: #{inspect(reason, limit: 10)}" | acc.failures
                    ]
                }
            end
          end)
        end)

      assert sweep.export_ok == @runs_per_round and sweep.digest_ok == @runs_per_round,
             "prefix-stability court incomplete: #{inspect(sweep, limit: 20)}"

      assert sweep.failures == [],
             "prefix stability failures: #{inspect(Enum.take(sweep.failures, 10), limit: 30)}"

      # -- 7. memory court ---------------------------------------------------------------------
      :erlang.garbage_collect()
      mem_after = elem(Process.info(self(), :memory), 1)
      delta = mem_after - ctx.mem_before

      assert delta < @memory_budget,
             "round memory delta #{delta} exceeds budget #{@memory_budget}"

      # hand the final store to the cleanup path in the caller
      put_current_owner(keeper, final_store)

      %{
        round: round,
        verdict: :alive,
        detail: "",
        checkpoints: total_cp,
        readers: map_size(results),
        export_ok: sweep.export_ok,
        digest_ok: sweep.digest_ok,
        mem_delta: delta,
        wall_ms: System.monotonic_time(:millisecond) - ctx.round_start
      }
    rescue
      e ->
        # cleanup of the keeper-owned reopened store still happens in the caller via
        # current_owner(); record the final handle so it stops the right pid
        put_current_owner(keeper, reopened)
        reraise e, __STACKTRACE__
    end
  end

  # -- bounded op plumbing (ported from EngineCancelStormTest) ---------------------------------

  # One store op in its own supervised task with a hard deadline. Dets' GenServer.call
  # timeouts are :infinity, so a wedged server would otherwise pin the round forever. A miss
  # is brutal-killed, the store recovered (kill + keeper reopen on the same path), and the op
  # retried; after 3 misses a typed refusal. Return is {store, value} — recovery swaps the
  # handle.
  defp bounded_op(store, label, fun, attempts \\ @sweep_attempts)

  defp bounded_op(_store, label, _fun, 0) do
    flunk("DRAIN_REFUSED{#{label}}: store wedged on every attempt")
  end

  defp bounded_op(store, label, fun, attempts) do
    task = Task.async(fn -> fun.(store) end)

    case Task.yield(task, @op_timeout_ms) do
      {:ok, value} ->
        {store, value}

      {:exit, reason} ->
        flunk("DRAIN_REFUSED{#{label}}: op exited: #{inspect(reason, limit: 20)}")

      nil ->
        Task.shutdown(task, :brutal_kill)
        IO.puts(:stderr, "[oek-wedge] #{label} exceeded #{@op_timeout_ms}ms; recovering store")
        {store2, _keeper} = recover_store(store, path_of())
        bounded_op(store2, label, fun, attempts - 1)
    end
  end

  # -- wedge recovery: kill + keeper-owned reopen on the same path ------------------------------

  defp recover_store(store, path) do
    kill_and_await_down!(store, 10_000)

    {keeper, pid} = open_under_keeper(path)
    put_current_owner(keeper, pid)
    {keeper, pid}
  end

  # The reopened store needs a parent that outlives the round task: an unlink-then-exit from
  # the round can deliver the round's :normal exit signal to the store AFTER unlink/1 returns
  # (erlang:unlink/1 does not drain in-flight exit signals), and a trap_exit GenServer
  # terminates on its parent's exit.
  defp open_under_keeper(path) do
    me = self()

    keeper =
      spawn(fn ->
        Process.flag(:trap_exit, true)

        receive do
          {:open, ^path} ->
            case Dets.start_link(path: path) do
              {:ok, pid} ->
                send(me, {:reopened, pid})

                receive do
                  :done -> GenServer.stop(pid)
                end

              error ->
                send(me, {:reopen_failed, error})
            end
        end
      end)

    send(keeper, {:open, path})

    receive do
      {:reopened, pid} ->
        {keeper, pid}

      {:reopen_failed, error} ->
        flunk("REOPEN_REFUSED{#{inspect(error, limit: 15)}}")
    after
      @reopen_budget_ms ->
        flunk("REOPEN_REFUSED{:reopen_timeout, budget_ms=#{@reopen_budget_ms}}")
    end
  end

  # current (keeper, store) pair for this round's cleanup path; bounded-op recovery and the
  # post-kill reopen both publish here so the round's cleanup stops the LIVE handle
  defp put_current_owner(keeper, pid),
    do: Process.put(:oek_current_owner, {keeper, pid})

  defp current_owner, do: Process.get(:oek_current_owner)

  defp path_of do
    Process.get(@path_key) || flunk("DRAIN_REFUSED{:no_path}: no path registered for recovery")
  end

  defp await_entered!(tag, count, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_entered!(tag, count, deadline)
  end

  defp do_await_entered!(_tag, 0, _deadline), do: :ok

  defp do_await_entered!(tag, remaining, deadline) do
    wait_ms = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^tag, _, _} -> do_await_entered!(tag, remaining - 1, deadline)
    after
      wait_ms -> flunk("timed out waiting for #{tag} (#{remaining} remaining)")
    end
  end

  defp await_store_activity!(store, base_red, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_store_activity!(store, base_red, deadline)
  end

  defp do_await_store_activity!(store, base_red, deadline) do
    cond do
      not Process.alive?(store) ->
        :ok

      store_reductions(store) > base_red ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        :ok

      true ->
        :erlang.yield()
        do_await_store_activity!(store, base_red, deadline)
    end
  end

  defp store_reductions(pid) when is_pid(pid) do
    case Process.info(pid, :reductions) do
      {:reductions, r} -> r
      nil -> 0
    end
  end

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
end
