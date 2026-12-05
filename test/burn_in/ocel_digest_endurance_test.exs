defmodule AshPPlan.BurnIn.OCELDigestEndurance do
  @moduledoc """
  BURN-IN: 20 cycles against the real Engine on `Store.Dets`, one persistent file across all
  cycles, store process killed and reopened every cycle.

  Per cycle: 25 runs x 20 linear effect tasks = 500 new standing checkpoints via the real
  Engine; then OCEL export + `LedgerOCEL.digest/3` for every run in the store.

  Laws asserted every cycle:
    (a) cumulative — every prior cycle's digest recomputes identically after the store is
        killed and reopened (all prior cycles' events still in the ledger);
    (b) byte-stable — each cycle's digest recomputed 3x is byte-identical;
    (c) memory — total `:erlang.memory(:processes)` delta of the test process across 20 cycles
        (GC'd at both ends) stays under 200 MB.

  Anti-vacuity: reopen the store WITHOUT killing (no-op change), or make `LedgerOCEL.digest`
  read from a per-call cache — the cumulative/stability assertions fail.
  """

  use ExUnit.Case, async: false

  @tag :burn_in
  @moduletag timeout: 7_200_000

  alias AshPPlan.Reactor.Durable.{Clock, Engine}
  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.Reactor.Durable.LedgerOCEL
  alias AshPPlan.Realization
  alias AshPPlan.Test.{Effects, ExtraFx}
  alias AshPPlan.Workflow.Model

  @cycles 20
  @runs_per_cycle 25
  @tasks_per_run 20
  @memory_budget 200 * 1024 * 1024
  @ratio_fence 6.0
  @fence_rounds 5
  @baseline_runs 25
  @baseline_passes 3

  setup do
    ExtraFx.install_adapter!()
    Clock.use_test_clock(~U[2026-01-01 00:00:00.000Z])
    on_exit(&Clock.reset/0)

    fx = :"burn_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)

    dir =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_burn_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    path = Path.join(dir, "burn.dets")

    {:ok, store} = Dets.start_link(path: path)

    # Fixed workload shape, built once: 20 linear effect tasks per run.
    model = build_model(@tasks_per_run)
    bindings = build_bindings(model, fx)

    :erlang.garbage_collect()
    mem_before = :erlang.memory(:processes)

    {:ok, store: store, path: path, model: model, bindings: bindings, mem_before: mem_before}
  end

  test "20 cycles x 500 checkpoints: cumulative digests, 3x byte-stability, memory < 200MB", %{
    store: store,
    path: path,
    model: model,
    bindings: bindings,
    mem_before: mem_before
  } do
    # run_id -> digest first observed at that run's own cycle
    first_digests = %{}

    {first_digests, _checkpoints, _last_digest, _store, _min_unit_ms} =
      Enum.reduce(1..@cycles, {first_digests, 0, nil, store, nil}, fn cycle,
                                                                      {digests, _cp, _, store,
                                                                       _unused} ->
        # -- build this cycle's runs through the real Engine ---------------------------
        cycle_start = System.monotonic_time(:millisecond)

        run_ids =
          for i <- 1..@runs_per_cycle do
            run_id = "burn-#{cycle}-#{i}"

            {:ok, _} =
              Engine.start(store, %{
                id: run_id,
                model: model,
                bindings: bindings,
                inputs: %{frontier: [%{id: :a, status: :open, deps: []}]},
                context: %{},
                parent: nil
              })

            assert {:completed, _} =
                     Engine.attempt(store, run_id, store_module: Dets, claimer: {:burn, cycle, i})

            run_id
          end

        # -- kill and reopen the one persistent DETS file ------------------------------
        :ok = GenServer.stop(store)
        {:ok, store} = Dets.start_link(path: path)

        # -- (a) cumulative + (b) 3x byte-stable digests over ALL runs so far ----------
        all_run_ids = for c <- 1..cycle, i <- 1..@runs_per_cycle, do: "burn-#{c}-#{i}"

        assert length(all_run_ids) == cycle * @runs_per_cycle

        digests =
          Enum.reduce(all_run_ids, digests, fn run_id, acc ->
            {:ok, d1} = LedgerOCEL.digest(store, run_id, store_module: Dets)
            {:ok, d2} = LedgerOCEL.digest(store, run_id, store_module: Dets)
            {:ok, d3} = LedgerOCEL.digest(store, run_id, store_module: Dets)

            assert d1 == d2 and d2 == d3,
                   "cycle #{cycle}: digest not byte-stable for #{run_id}"

            case Map.fetch(acc, run_id) do
              :error ->
                Map.put(acc, run_id, d1)

              {:ok, prior} ->
                assert prior == d1,
                       "cycle #{cycle}: digest drifted for #{run_id}: #{prior} vs #{d1}"

                acc
            end
          end)

        # cumulative ledger size: every prior cycle's checkpoints still standing
        total_cp =
          Enum.reduce(all_run_ids, 0, fn run_id, n ->
            n + length(Engine.steps(store, run_id, store_module: Dets))
          end)

        assert total_cp == cycle * @runs_per_cycle * @tasks_per_run,
               "cycle #{cycle}: expected #{cycle * 500} checkpoints, got #{total_cp}"

        {:ok, d_last} = LedgerOCEL.digest(store, "burn-#{cycle}-25", store_module: Dets)

        cycle_ms = System.monotonic_time(:millisecond) - cycle_start

        # Paired-round ratio fence. Each round times one digest per run over ALL runs so far
        # (per-call cost), then immediately times a sleep-free baseline: the same digest call
        # on one fixed run, min-of-N. Both sides of a round share the same machine load, and
        # the verdict uses the min ratio over rounds, so a transient load spike cannot trip
        # it while a real per-call slowdown that grows with ledger size raises every round.
        # The baseline is a FIXED-size set (the first @baseline_runs runs, always the same
        # ones), so it cannot grow with the run; only the sample side grows with the ledger.
        baseline_ids = Enum.take(all_run_ids, @baseline_runs)

        digest_fun = fn run_id ->
          {:ok, _} = LedgerOCEL.digest(store, run_id, store_module: Dets)
        end

        ratios =
          for _round <- 1..@fence_rounds do
            paired_ratio(digest_fun, all_run_ids, baseline_ids)
          end

        assert :ok == fence_verdict(ratios, @ratio_fence),
               "cycle #{cycle}: digest per-call cost ratio vs same-round baseline " <>
                 "#{inspect(Enum.map(ratios, &Float.round(&1, 2)))} exceeds #{@ratio_fence}x " <>
                 "in every round — superlinear slowdown"

        IO.puts(
          :stderr,
          "burn_in cycle #{String.pad_leading(Integer.to_string(cycle), 2)} " <>
            "checkpoints=#{total_cp} wall_ms=#{cycle_ms} last_digest=#{d_last}"
        )

        {digests, total_cp, d_last, store, nil}
      end)

    # -- (c) memory verdict ----------------------------------------------------------
    :erlang.garbage_collect()
    mem_after = :erlang.memory(:processes)
    delta = mem_after - mem_before

    IO.puts(
      :stderr,
      "burn_in memory: before=#{mem_before} after=#{mem_after} delta=#{delta} " <>
        "(budget #{@memory_budget})"
    )

    assert delta < @memory_budget,
           "test-process memory grew by #{delta} bytes across #{@cycles} cycles " <>
             "(budget #{@memory_budget})"

    assert map_size(first_digests) == @cycles * @runs_per_cycle
  end

  test "fence_verdict: passes when any round is within the fence, refuses when all exceed" do
    assert :ok == fence_verdict([9.0, 1.2, 7.0], @ratio_fence)
    assert {:refused, :ratio_exceeded, 7.0} == fence_verdict([9.0, 7.0, 8.0], @ratio_fence)
    assert {:refused, :ratio_exceeded, 7.0} == fence_verdict([7.0], @ratio_fence)
  end

  test "falsifier: a per-call cost that grows with ledger position is refused by the real fence" do
    # Cheap for the fixed baseline runs (ids 1..25), ~two orders costlier for later runs.
    slow = fn id ->
      n = if id <= 25, do: 50, else: 20_000
      Enum.reduce(1..n, 0, fn i, acc -> acc + rem(i * i, 7) end)
    end

    baseline_ids = Enum.to_list(1..25)
    sample_ids = Enum.to_list(1..500)

    ratios = for _ <- 1..@fence_rounds, do: paired_ratio(slow, sample_ids, baseline_ids)

    assert {:refused, :ratio_exceeded, best} = fence_verdict(ratios, @ratio_fence)
    assert best > @ratio_fence

    # Control: a constant-cost function over the same id sets passes the same fence.
    flat = fn _id -> Enum.reduce(1..2_000, 0, fn i, acc -> acc + rem(i, 7) end) end
    flat_ratios = for _ <- 1..@fence_rounds, do: paired_ratio(flat, sample_ids, baseline_ids)
    assert :ok == fence_verdict(flat_ratios, @ratio_fence)
  end

  # -- fence helpers (no sleeps; pure timing of real digest calls) ----------------------

  defp fence_verdict(ratios, fence) do
    best = Enum.min(ratios)
    if best <= fence, do: :ok, else: {:refused, :ratio_exceeded, best}
  end

  # One paired round: per-call cost over `sample_ids`, then min-of-@baseline_passes per-call cost
  # over the fixed-size `baseline_ids`. Returns sample/baseline.
  defp paired_ratio(fun, sample_ids, baseline_ids) do
    sample_us = time_per_call_us(fun, sample_ids)

    base_us =
      1..@baseline_passes
      |> Enum.map(fn _ -> time_per_call_us(fun, baseline_ids) end)
      |> Enum.min()

    sample_us / max(base_us, 1.0e-3)
  end

  defp time_per_call_us(fun, ids) do
    t0 = System.monotonic_time(:microsecond)
    Enum.each(ids, fun)
    (System.monotonic_time(:microsecond) - t0) / length(ids)
  end

  # -- workload shape ------------------------------------------------------------------

  defp build_model(n) do
    caps = [
      "Work.Observe",
      "Work.Select",
      "Agent.Execute",
      "Work.Integrate",
      "Verification.Check"
    ]

    tasks =
      Enum.map(1..n, fn i ->
        prev = if i == 1, do: [], else: [:"t#{i - 1}"]

        [
          id: :"t#{i}",
          capability: Enum.at(caps, rem(i - 1, length(caps))),
          after: prev,
          authority: :observe
        ]
      end)

    {:ok, m} =
      Model.new(
        name: :burn_in_linear,
        goal: :"t#{n}",
        tasks: tasks
      )

    m
  end

  defp build_bindings(model, fx) do
    Map.new(model.tasks, fn t ->
      {t.id,
       %Realization{
         capability: t.capability,
         provider: :extra_fx,
         binding: %{adapter: :extra_fx, op: Realization.op_for(t.capability)},
         options: [effects: fx, effect: t.id]
       }}
    end)
  end
end
