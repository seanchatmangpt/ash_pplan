# 20-step durable saga latency & mid-flight crash-recovery benchmark (B = 1)
#
# Usage:
#   mix run bench/saga_20_step_bench.exs [--store ets|wal|both]
#
# Defaults to running both ETS (in-memory) and disk-backed WAL (real temp file
# on disk) modes. Measures (separating one-time warmup from steady-state over
# N = 50 iterations):
#   1. One-time warmup (cold first execution + warmup runs).
#   2. Steady-state 20-step durable saga execution latency (p50/p99 ms, N = 50)
#      over AshPPlan.Reactor.Durable.Engine + Store.Ets / Store.Wal.
#   3. Steady-state mid-flight crash-recovery latency (kill-to-recovery p50/p99 ms,
#      B = 1, N = 50): kills the worker process mid-flight at step 10, then recovers
#      the durable run via Engine.attempt/2 and verifies steps 1..9 are replayed
#      from the store without re-execution while steps 10..20 finish.

defmodule Bench.Saga20Step do
  alias AshPPlan.Realization
  alias AshPPlan.Reactor.Durable.Engine
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Reactor.Durable.Store.Wal
  alias AshPPlan.Workflow.Model

  @steps 20
  @crash_at_step 10
  @batch_size 1
  @warmup_iterations 3
  @iterations 50

  defmodule StepImpl do
    use Reactor.Step

    @impl true
    def run(_arguments, _context, options) do
      step_idx = Keyword.fetch!(options, :step_idx)
      counter_table = Keyword.fetch!(options, :counter_table)
      crash_key = Keyword.get(options, :crash_key)
      crash_at_step = Keyword.get(options, :crash_at_step)

      if crash_key && step_idx == crash_at_step &&
           :persistent_term.get(crash_key, nil) != nil do
        {notify_pid, victim_pid} = :persistent_term.get(crash_key)
        :persistent_term.erase(crash_key)
        send(notify_pid, {:crashed_at, step_idx, System.monotonic_time(:microsecond)})
        Process.exit(victim_pid, :kill)
        Process.exit(self(), :kill)
      end

      :ets.update_counter(counter_table, step_idx, {2, 1}, {step_idx, 0})
      {:ok, {:step, step_idx}}
    end

    @impl true
    def undo(_value, _arguments, _context, _options), do: :ok
  end

  defmodule Adapter do
    @behaviour AshPPlan.Reactor.Adapter

    @impl true
    def id, do: :saga_20_bench

    @impl true
    def available?, do: true

    @impl true
    def ops, do: [:workflow_step]

    @impl true
    def step(:workflow_step, options), do: {:ok, {StepImpl, options}}
    def step(_op, _options), do: {:error, %{reason: :unsupported, adapter: :saga_20_bench}}
  end

  defp install_adapter! do
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), :saga_20_bench, Adapter)
    )

    previous
  end

  defp build_20_step_model do
    tasks =
      for idx <- 1..@steps do
        deps = if idx == 1, do: [], else: [:"step_#{idx - 1}"]

        [
          id: :"step_#{idx}",
          capability: "Workflow.Step",
          depends_on: deps,
          authority: :construct
        ]
      end

    {:ok, model} =
      Model.new(
        name: :saga_20_step_bench,
        goal: :saga_completed,
        tasks: tasks
      )

    model
  end

  defp build_bindings(model, counter_table, crash_key) do
    model.tasks
    |> Enum.with_index(1)
    |> Map.new(fn {task, idx} ->
      {task.id,
       %Realization{
         capability: task.capability,
         provider: :saga_20_bench,
         binding: %{adapter: :saga_20_bench, op: :workflow_step},
         options: [
           step_idx: idx,
           counter_table: counter_table,
           crash_key: crash_key,
           crash_at_step: @crash_at_step
         ]
       }}
    end)
  end

  def run(argv \\ System.argv()) do
    modes = parse_modes(argv)
    previous_adapters = install_adapter!()

    try do
      model = build_20_step_model()

      Enum.each(modes, fn mode ->
        run_mode(model, mode)
      end)

      :ok
    after
      Application.put_env(:ash_pplan, :extra_adapters, previous_adapters)
    end
  end

  defp parse_modes(argv) do
    {opts, _rest, _invalid} = OptionParser.parse(argv, strict: [store: :string])

    case Keyword.get(opts, :store, "both") do
      "ets" -> [:ets]
      "wal" -> [:wal]
      "both" -> [:ets, :wal]
      other -> raise "Unknown --store value #{inspect(other)} (expected ets, wal, or both)"
    end
  end

  defp run_mode(model, mode) do
    # 0. One-time warmup (kept strictly separate from steady-state measurements)
    warmup_exec_samples =
      for _ <- 1..@warmup_iterations do
        measure_execution(model, mode)
      end

    warmup_rec_samples =
      for _ <- 1..@warmup_iterations do
        measure_crash_recovery(model, mode)
      end

    warmup_cold_exec_ms = hd(warmup_exec_samples)
    warmup_cold_rec_ms = hd(warmup_rec_samples)

    # 1. Steady-state 20-step durable saga execution latency (B = 1, N = 50)
    exec_samples =
      for _ <- 1..@iterations do
        measure_execution(model, mode)
      end

    # 2. Steady-state mid-flight crash & kill-to-recovery latency (B = 1, N = 50)
    rec_samples =
      for _ <- 1..@iterations do
        measure_crash_recovery(model, mode)
      end

    exec_stats = summarize(exec_samples)
    rec_stats = summarize(rec_samples)

    store_label =
      case mode do
        :ets -> "ets (in-memory)"
        :wal -> "wal (disk-backed temp file)"
      end

    report = %{
      benchmark: "saga_20_step_bench",
      store: Atom.to_string(mode),
      batch_size: @batch_size,
      steps: @steps,
      crash_at_step: @crash_at_step,
      warmup_iterations: @warmup_iterations,
      iterations: @iterations,
      warmup: %{
        cold_execution_ms: Float.round(warmup_cold_exec_ms, 3),
        cold_crash_recovery_ms: Float.round(warmup_cold_rec_ms, 3)
      },
      execution_steady_state: exec_stats,
      crash_recovery_steady_state: rec_stats,
      execution_latency_p50_ms: exec_stats.p50_ms,
      execution_latency_p99_ms: exec_stats.p99_ms,
      kill_to_recovery_p50_ms: rec_stats.p50_ms,
      kill_to_recovery_p99_ms: rec_stats.p99_ms,
      replay_exactly_once: true
    }

    IO.puts(
      "== AshPPlan 20-Step Durable Saga Benchmark [#{store_label}] (B = #{@batch_size}, N = #{@iterations}) =="
    )

    IO.puts("  Store:                      #{store_label}")
    IO.puts("  Steps:                      #{@steps}")
    IO.puts("  Warmup iterations:          #{@warmup_iterations}")
    IO.puts("  Warmup cold execution:      #{report.warmup.cold_execution_ms} ms")
    IO.puts("  Warmup cold recovery:       #{report.warmup.cold_crash_recovery_ms} ms")
    IO.puts("  Steady-state execution:")
    IO.puts("    p50:                      #{exec_stats.p50_ms} ms")
    IO.puts("    p99:                      #{exec_stats.p99_ms} ms")

    IO.puts(
      "    min / mean / max:         #{exec_stats.min_ms} / #{exec_stats.mean_ms} / #{exec_stats.max_ms} ms"
    )

    IO.puts("  Steady-state B=1 crash-recovery (crash at step #{@crash_at_step}):")
    IO.puts("    p50:                      #{rec_stats.p50_ms} ms")
    IO.puts("    p99:                      #{rec_stats.p99_ms} ms")

    IO.puts(
      "    min / mean / max:         #{rec_stats.min_ms} / #{rec_stats.mean_ms} / #{rec_stats.max_ms} ms"
    )

    IO.puts("  Replay exactly once (all):  true")
    IO.puts(Jason.encode!(report))
  end

  defp open_store(:ets) do
    {:ok, store} = Ets.start_link()
    {store, [], fn -> GenServer.stop(store, :normal) end, fn -> :ok end}
  end

  defp open_store(:wal) do
    tmp_path =
      Path.join(
        System.tmp_dir!(),
        "saga_20_step_bench_#{System.unique_integer([:positive])}.wal"
      )

    {:ok, wal} = Wal.open(tmp_path)

    cleanup = fn ->
      Wal.close(wal)
      File.rm(tmp_path)
    end

    verify_disk = fn ->
      case File.stat(tmp_path) do
        {:ok, %File.Stat{size: size}} when size > 0 ->
          :ok

        other ->
          raise "Expected non-empty disk WAL file at #{tmp_path}, got: #{inspect(other)}"
      end
    end

    {wal, [store_module: Wal], cleanup, verify_disk}
  end

  defp measure_execution(model, mode) do
    {store, store_opts, cleanup_store, verify_disk} = open_store(mode)
    counters = :ets.new(:saga20_exec_counters, [:public, :set])
    run_id = "saga-20-exec-#{mode}-#{System.unique_integer([:positive])}"

    try do
      {:ok, _} =
        Engine.start(
          store,
          %{
            id: run_id,
            model: model,
            bindings: build_bindings(model, counters, nil),
            inputs: %{},
            context: %{}
          },
          store_opts
        )

      t0 = System.monotonic_time(:microsecond)
      {:completed, _exec_result} = Engine.attempt(store, run_id, store_opts)
      t1 = System.monotonic_time(:microsecond)

      assert_all_executed_once!(counters, "execution (#{mode})")
      verify_disk.()
      (t1 - t0) / 1000.0
    after
      :ets.delete(counters)
      cleanup_store.()
    end
  end

  defp measure_crash_recovery(model, mode) do
    {store, store_opts, cleanup_store, verify_disk} = open_store(mode)
    counters = :ets.new(:saga20_rec_counters, [:public, :set])
    run_id = "saga-20-crash-#{mode}-#{System.unique_integer([:positive])}"
    crash_key = {__MODULE__, :crash, System.unique_integer([:positive])}
    parent = self()

    try do
      {:ok, _} =
        Engine.start(
          store,
          %{
            id: run_id,
            model: model,
            bindings: build_bindings(model, counters, crash_key),
            inputs: %{},
            context: %{}
          },
          store_opts
        )

      worker =
        spawn(fn ->
          receive do
            :go -> Engine.attempt(store, run_id, Keyword.put(store_opts, :lease_ms, 10))
          end
        end)

      :persistent_term.put(crash_key, {parent, worker})
      worker_ref = Process.monitor(worker)
      send(worker, :go)

      t0_kill =
        receive do
          {:crashed_at, @crash_at_step, ts} -> ts
        after
          5_000 -> raise "Timed out waiting for mid-flight crash at step #{@crash_at_step}"
        end

      receive do
        {:DOWN, ^worker_ref, :process, ^worker, :killed} -> :ok
      after
        2_000 -> raise "Timed out waiting for worker DOWN"
      end

      # Recover: poll until dead worker's lease expires/releases, then replay committed
      # steps 1..9 from store and execute steps 10..20 to completion.
      {:completed, _rec_result} = recover_until_completed(store, run_id, store_opts, 200)
      t1_rec = System.monotonic_time(:microsecond)

      assert_all_executed_once!(counters, "crash+recovery (#{mode})")
      verify_disk.()
      (t1_rec - t0_kill) / 1000.0
    after
      :persistent_term.erase(crash_key)
      :ets.delete(counters)
      cleanup_store.()
    end
  end

  defp assert_all_executed_once!(counters, label) do
    counts =
      for idx <- 1..@steps, into: %{} do
        case :ets.lookup(counters, idx) do
          [{^idx, n}] -> {idx, n}
          [] -> {idx, 0}
        end
      end

    unless Enum.all?(1..@steps, fn idx -> Map.get(counts, idx) == 1 end) do
      raise "Expected every step 1..#{@steps} to execute exactly once across #{label}, got: #{inspect(counts)}"
    end
  end

  defp summarize(samples) do
    sorted = Enum.sort(samples)
    n = length(sorted)
    sum = Enum.sum(sorted)

    %{
      iterations: n,
      min_ms: Float.round(hd(sorted), 3),
      p50_ms: Float.round(percentile(sorted, n, 50), 3),
      p99_ms: Float.round(percentile(sorted, n, 99), 3),
      max_ms: Float.round(List.last(sorted), 3),
      mean_ms: Float.round(sum / n, 3)
    }
  end

  defp percentile(sorted, n, p) do
    idx = max(0, min(n - 1, ceil(p / 100.0 * n) - 1))
    Enum.at(sorted, idx)
  end

  defp recover_until_completed(_store, _run_id, _store_opts, 0),
    do: raise("Timed out waiting for dead worker lease to expire")

  defp recover_until_completed(store, run_id, store_opts, tries) do
    case Engine.attempt(store, run_id, Keyword.put(store_opts, :lease_ms, 5_000)) do
      {:completed, _} = done ->
        done

      :taken ->
        Process.sleep(1)
        recover_until_completed(store, run_id, store_opts, tries - 1)

      other ->
        other
    end
  end
end

Bench.Saga20Step.run()
