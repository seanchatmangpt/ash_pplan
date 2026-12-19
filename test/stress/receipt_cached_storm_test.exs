defmodule AshPPlan.Standing.ReceiptCachedStormTest do
  @moduledoc """
  STRESS lane: storm `Standing.receipt_cached/2` (`Standing.Cached`) under a mixed access
  profile concurrent with LRU eviction churn (8 processes x 300 iterations = 2,400 calls;
  312 distinct keys > 256-entry bound).

  Courts:
    1. Hot-key determinism: byte-identical within AND across all 8 processes.
    2. Typed results only: `{:ok, struct}` or `{:error, non_empty_map}` — no untyped escape.
    3. Cache bound: `Cached.size/0 <= Cached.max_entries/0` sampled after every call (and
       non-vacuous: `max_size_seen >= @hot`).
    4. Process memory bound: per-process heap delta < 50 MB.
    5. Wall time < 50s (within the 60s module timeout).
  """

  use ExUnit.Case, async: false

  @moduletag :slow
  @moduletag :stress
  @moduletag timeout: 60_000

  alias AshPPlan.Standing
  alias AshPPlan.Standing.Cached

  @procs 8
  @iters 300
  @hot 8
  @warm 64
  @mem_limit_bytes 50 * 1024 * 1024
  @head String.duplicate("a", 40)
  @base String.duplicate("b", 40)

  @model %{
    tasks: [
      %{id: :admit, depends_on: []},
      %{id: :pay, depends_on: [:admit]},
      %{id: :ship, depends_on: [:pay]}
    ]
  }

  test "receipt_cached storm: 8x300 mixed-profile calls under LRU eviction churn" do
    Cached.clear()
    on_exit(&Cached.clear/0)

    hot = hot_runs()
    cmds = replay_cmds()
    t0 = :erlang.monotonic_time(:millisecond)

    outs =
      1..@procs
      |> Enum.map(fn w -> Task.async(fn -> storm_loop(hot, cmds, w) end) end)
      |> Task.await_many(50_000)

    wall_ms = :erlang.monotonic_time(:millisecond) - t0
    total_calls = @procs * @iters

    faults = Enum.flat_map(outs, & &1.faults)
    lats = outs |> Enum.flat_map(& &1.lats) |> Enum.sort()
    max_mem_delta = outs |> Enum.map(& &1.mem_delta) |> Enum.max()
    max_size_seen = outs |> Enum.map(& &1.max_size) |> Enum.max()
    hot_refs = Enum.map(outs, & &1.hot_ref)

    IO.puts("""
    receipt_cached storm: #{total_calls} calls, #{length(hot) * @procs} hot refs
      wall: #{wall_ms} ms  throughput: #{Float.round(total_calls / max(wall_ms, 1) * 1000, 0)} calls/s
      latency ms  p50: #{pct(lats, 50)}  p90: #{pct(lats, 90)}  p99: #{pct(lats, 99)}  max: #{List.last(lats)}
      cache size (max/final): #{max_size_seen}/#{Cached.size()}/#{Cached.max_entries()}
      max per-process memory delta: #{div(max_mem_delta, 1024)} KB
      faults: #{length(faults)}
    """)

    assert faults == [], "faults: #{inspect(Enum.take(faults, 10), limit: 10)}"
    assert length(lats) == total_calls
    assert [_only_ref] = Enum.uniq(hot_refs), "hot-key receipts drifted across processes"
    assert max_size_seen >= @hot and max_size_seen <= Cached.max_entries()
    assert Cached.size() <= Cached.max_entries()

    assert max_mem_delta < @mem_limit_bytes,
           "process memory delta #{max_mem_delta} bytes exceeds limit"

    assert wall_ms < 50_000
  end

  defp storm_loop(hot, cmds, w) do
    hot_ref =
      Map.new(Enum.with_index(hot), fn {run, i} ->
        case Standing.receipt_cached(run, replay_commands: cmds) do
          {:ok, r} when is_struct(r) -> {i, :erlang.term_to_binary(r)}
          {:error, e} when is_map(e) and map_size(e) > 0 -> {i, {:err, :erlang.term_to_binary(e)}}
          other -> {i, {:bad_ref, other}}
        end
      end)

    mem0 = :erlang.process_info(self(), [:memory])[:memory]

    {lats, faults, max_size} =
      Enum.reduce(1..@iters, {[], [], 0}, fn i, {lats_acc, faults_acc, max_s} ->
        t0 = :erlang.monotonic_time(:millisecond)
        roll = rem(i, 10)

        {run, hot_idx} =
          cond do
            roll < 6 -> {Enum.at(hot, rem(i, @hot)), rem(i, @hot)}
            roll < 9 -> {warm_run(i + w * @iters), nil}
            true -> {cold_run(i, w), nil}
          end

        result = typed(fn -> Standing.receipt_cached(run, replay_commands: cmds) end)
        faults_acc = check_result(result, hot_idx, hot_ref, w, i, faults_acc)

        size = Cached.size()

        faults_acc =
          if size > Cached.max_entries(),
            do: [{:cache_overbound, w, i, size} | faults_acc],
            else: faults_acc

        dt = :erlang.monotonic_time(:millisecond) - t0
        {[dt | lats_acc], faults_acc, max(max_s, size)}
      end)

    mem1 = :erlang.process_info(self(), [:memory])[:memory]
    %{mem_delta: mem1 - mem0, hot_ref: hot_ref, lats: lats, faults: faults, max_size: max_size}
  end

  defp check_result({:ok, r}, hot_idx, hot_ref, w, i, faults) when is_struct(r) do
    if hot_idx != nil and :erlang.term_to_binary(r) != Map.fetch!(hot_ref, hot_idx),
      do: [{:hot_key_drift, w, i, hot_idx} | faults],
      else: faults
  end

  defp check_result({:error, e}, hot_idx, hot_ref, w, i, faults)
       when is_map(e) and map_size(e) > 0 do
    if hot_idx != nil and {:err, :erlang.term_to_binary(e)} != Map.fetch!(hot_ref, hot_idx),
      do: [{:hot_key_drift_err, w, i, hot_idx} | faults],
      else: faults
  end

  defp check_result({:error, other}, _hi, _hr, w, i, faults),
    do: [{:untyped_error, w, i, other} | faults]

  defp check_result({:typed_error, class, reason}, _hi, _hr, w, i, faults),
    do: [{:raised, w, i, class, reason} | faults]

  defp check_result({:typed_exit, reason}, _hi, _hr, w, i, faults),
    do: [{:exited, w, i, reason} | faults]

  defp check_result(other, _hi, _hr, w, i, faults),
    do: [{:bad_shape, w, i, other} | faults]

  defp hot_runs do
    for w <- 1..@hot do
      {pay, drift, fail} =
        case rem(w, 4) do
          0 -> {"authorized", false, false}
          1 -> {"authorized", true, false}
          2 -> {"declined", false, false}
          _ -> {"authorized", false, true}
        end

      build_run("hot-#{w}", pay, drift, fail)
    end
  end

  defp warm_run(n), do: build_run("warm-#{rem(n, @warm)}", "authorized", rem(n, 2) == 0, false)

  defp cold_run(n, w),
    do: build_run("cold-#{w}-#{n}", "authorized", rem(n, 3) == 0, rem(n, 5) == 4)

  defp build_run(subject, pay_outcome, drift?, fail?) do
    %{
      run_id: "r-#{subject}",
      repo: "ash_pplan",
      head: @head,
      base: @base,
      events: [
        ev(subject, "admit", 1, "p1", nil),
        ev(subject, "pay", 2, "p2", pay_outcome),
        ev(subject, "ship", 3, "p3", nil)
      ],
      model: @model,
      selection: %{admit: :p1, pay: :p2, ship: :p3},
      fond_gates: [%{task: "pay", admit: ["authorized", "declined"], successors: ["ship"]}],
      execution: if(drift?, do: {%{pay: 2}, %{pay: 1}}, else: {%{pay: 1}, %{pay: 1}}),
      consequence:
        if(fail?, do: [order_fulfilled: false, one_shipment: true], else: [order_fulfilled: true]),
      observation: %{shipments: 1}
    }
  end

  defp ev(subject, task, seq, provider, outcome) do
    %AshPPlan.ProcessEvidence.Event{
      id: "run:#{subject}/#{task}",
      activity: "task_succeeded",
      timestamp: ~U[2026-10-01 00:00:00Z],
      objects: [{"WorkflowRun", "run:#{subject}", "run"}],
      attributes: %{task: task, seq: seq, provider: provider, outcome: outcome},
      subject_id: subject
    }
  end

  defp typed(fun) do
    fun.()
  catch
    :exit, reason -> {:typed_exit, reason}
    class, reason -> {:typed_error, class, reason}
  end

  defp pct(sorted, p), do: Enum.fetch!(sorted, max(0, ceil(p / 100 * length(sorted)) - 1))

  defp replay_cmds,
    do: [%{cmd: "mix test test/stress/receipt_cached_storm_test.exs", cwd: File.cwd!(), exit: 0}]
end

defmodule AshPPlan.Stress.FONDProposeStormTest do
  @moduledoc """
  Concurrency storm over the real `AshPPlan.SA2A.Provider.propose/2` (FOND) surface:
  8 processes x 20 proposals each over the full fixture corpus, mixing valid and malformed
  requests.

  Courts:
    1. Solvable fixtures return `{:ok, candidate}` with `authority: :none`,
       `standing: :candidate`, and a non-empty `planner_subject`; refused-class fixtures
       return `{:error, %{code: :planner_refused, authority: :none}}`.
    2. Determinism: identical inputs across all 8 processes yield one `planner_subject` per
       fixture.
    3. Every malformed request returns a closed `{:error, %{code: code, authority: :none}}`
       with `code in Refusal.codes/0`, and every one of the 4 malformed classes executes
       exactly `@processes` times.
    4. Zero lane-level or per-call crashes.
    5. Wall time < 50s (within the 60s module timeout).
  """

  use ExUnit.Case, async: false

  @moduletag :slow
  @moduletag :stress
  @moduletag timeout: 60_000

  alias AshPPlan.FOND
  alias AshPPlan.SA2A.{Provider, Refusal}
  alias AshPPlan.Test.FONDFixture

  @processes 8
  @per_process 20
  @codes Refusal.codes()
  @malformed_codes Enum.sort([
                     :missing_domain,
                     :missing_initial,
                     :missing_subject,
                     :unsupported_formalism
                   ])
  @fixtures_dir Path.join(File.cwd!(), "test/fixtures/fond/tla")

  setup do
    fixtures = FONDFixture.all()
    assert fixtures != [], "fixture corpus must not be empty"

    malformed_fixture =
      FONDFixture.load(Path.join(@fixtures_dir, "decision_choice_matters.json"))

    %{
      fixtures: fixtures,
      malformed_fixture: malformed_fixture,
      malformed_domain: domain!(malformed_fixture)
    }
  end

  test "8x20 propose storm: valid admitted, malformed refused, deterministic subjects", %{
    fixtures: fixtures,
    malformed_fixture: malformed_fixture,
    malformed_domain: malformed_domain
  } do
    t0 = System.monotonic_time(:millisecond)

    lanes =
      1..@processes
      |> Enum.map(fn _ ->
        Task.async(fn -> run_lane(fixtures, malformed_fixture, malformed_domain) end)
      end)
      |> Task.await_many(55_000)

    wall_ms = System.monotonic_time(:millisecond) - t0
    assert length(lanes) == @processes

    acc =
      Enum.reduce(lanes, fresh_lane(), fn lane, acc ->
        %{
          valid: acc.valid ++ lane.valid,
          refused_wellformed: acc.refused_wellformed ++ lane.refused_wellformed,
          malformed: acc.malformed ++ lane.malformed,
          crashes: acc.crashes ++ lane.crashes,
          subjects: Map.merge(acc.subjects, lane.subjects, fn _k, a, b -> Enum.uniq(a ++ b) end)
        }
      end)

    total = @processes * @per_process
    assert acc.crashes == [], "zero crashes expected, got: #{inspect(acc.crashes, limit: 10)}"
    assert length(acc.valid) + length(acc.refused_wellformed) + length(acc.malformed) == total
    assert length(acc.valid) + length(acc.refused_wellformed) == div(total, 5) * 4
    assert length(acc.malformed) == div(total, 5)
    assert acc.valid != [], "expected at least one admitted candidate (non-vacuous storm)"

    # Court 1: admitted candidates carry no authority.
    for %{result: r} <- acc.valid do
      assert %{authority: :none, standing: :candidate, planner_subject: s} = r
      assert s not in [nil, ""]
    end

    # Court 2: planner_subject is deterministic across all 8 processes.
    for {fixture_name, subjects} <- acc.subjects do
      assert [_only] = Enum.uniq(subjects),
             "planner_subject not deterministic for #{fixture_name}: #{inspect(subjects, limit: 5)}"
    end

    # Well-formed refusals are exact :planner_refused closed refusals.
    for %{result: r} <- acc.refused_wellformed do
      assert {:error, %{code: :planner_refused, authority: :none}} = r
    end

    # Court 3: malformed requests return closed refusals across all 4 classes equally.
    malformed_freqs =
      acc.malformed
      |> Enum.map(fn %{result: r} ->
        assert {:error, %{code: code, authority: :none}} = r
        assert code in @codes
        code
      end)
      |> Enum.frequencies()

    expected_freqs = Map.new(@malformed_codes, &{&1, @processes})
    assert malformed_freqs == expected_freqs

    # Court 5: latency + throughput report and wall-time bound.
    latencies =
      (acc.valid ++ acc.refused_wellformed ++ acc.malformed) |> Enum.map(& &1.ms) |> Enum.sort()

    n = length(latencies)
    q = fn p -> Enum.at(latencies, min(n - 1, trunc(p * n))) end

    IO.puts("""
    [fond_propose_storm]
      processes=#{@processes} per_process=#{@per_process} total=#{n}
      valid=#{length(acc.valid)} wellformed_refused=#{length(acc.refused_wellformed)} malformed=#{length(acc.malformed)} crashes=#{length(acc.crashes)}
      wall_ms=#{wall_ms} throughput=#{Float.round(n / (max(wall_ms, 1) / 1000), 1)} ops/s
      latency_ms: p50=#{q.(0.50)} p90=#{q.(0.90)} p99=#{q.(0.99)} max=#{List.last(latencies)}
    """)

    assert wall_ms < 50_000, "storm exceeded the 50s bound: #{wall_ms}ms"
  end

  defp run_lane(fixtures, malformed_fixture, malformed_domain) do
    n = length(fixtures)

    Enum.reduce(0..(@per_process - 1), fresh_lane(), fn i, acc ->
      outcome =
        if rem(i, 5) == 4 do
          malformed_call(rem(div(i, 5), 4), malformed_fixture, malformed_domain)
        else
          wellformed_call(Enum.at(fixtures, rem(i, n)))
        end

      case outcome do
        {:ok_result, candidate, ms, name} ->
          %{
            acc
            | valid: [%{result: candidate, ms: ms} | acc.valid],
              subjects:
                Map.update(
                  acc.subjects,
                  name,
                  [candidate.planner_subject],
                  &[candidate.planner_subject | &1]
                )
          }

        {:wellformed_refused, refusal, ms} ->
          %{acc | refused_wellformed: [%{result: refusal, ms: ms} | acc.refused_wellformed]}

        {:malformed, refusal, ms} ->
          %{acc | malformed: [%{result: refusal, ms: ms} | acc.malformed]}

        {:crash, reason, _ms} ->
          %{acc | crashes: [%{reason: reason} | acc.crashes]}
      end
    end)
  end

  defp wellformed_call(fixture) do
    case FOND.new(fixture.transitions, fixture.goals) do
      {:error, reason} ->
        {:crash, {:fond_new_failed, fixture.name, reason}, 0}

      {:ok, domain} ->
        request = %{
          subject: "storm-#{fixture.name}",
          formalism: :fond,
          domain: domain,
          initial: fixture.initial
        }

        case timed(fn -> Provider.propose(request, []) end) do
          {:ok, {:ok, candidate}, ms} ->
            {:ok_result, candidate, ms, String.to_atom(fixture.name)}

          {:ok, {:error, %{code: :planner_refused}} = refusal, ms} ->
            if solvable?(fixture),
              do: {:crash, {:unexpected_refusal_of_solvable_fixture, fixture.name, refusal}, ms},
              else: {:wellformed_refused, refusal, ms}

          {:ok, other, ms} ->
            {:crash, {:unexpected_result, fixture.name, other}, ms}

          crash ->
            crash
        end
    end
  end

  defp malformed_call(class, fixture, domain) do
    uid = "malformed-#{System.unique_integer([:positive])}"

    request =
      case class do
        0 -> %{subject: uid, formalism: :fond, initial: fixture.initial}
        1 -> %{subject: uid, formalism: :fond, domain: domain}
        2 -> %{formalism: :fond, domain: domain, initial: fixture.initial}
        3 -> %{subject: uid, formalism: :pddl, domain: domain, initial: fixture.initial}
      end

    case timed(fn -> Provider.propose(request, []) end) do
      {:ok, result, ms} -> {:malformed, result, ms}
      crash -> crash
    end
  end

  defp solvable?(%{expected: :admitted}), do: true
  defp solvable?(%{expected: :refused}), do: false
  defp solvable?(%{expected: %{strong_cyclic: :admitted}}), do: true
  defp solvable?(%{expected: other}), do: raise("unexpected fixture.expected: #{inspect(other)}")

  defp domain!(fixture) do
    case FOND.new(fixture.transitions, fixture.goals) do
      {:ok, domain} -> domain
      {:error, reason} -> raise "fixture #{fixture.name} not buildable: #{inspect(reason)}"
    end
  end

  defp timed(fun) do
    t0 = System.monotonic_time(:millisecond)

    try do
      {:ok, fun.(), System.monotonic_time(:millisecond) - t0}
    rescue
      e -> {:crash, {:rescue, e}, System.monotonic_time(:millisecond) - t0}
    catch
      :exit, reason -> {:crash, {:exit, reason}, System.monotonic_time(:millisecond) - t0}
    end
  end

  defp fresh_lane do
    %{valid: [], refused_wellformed: [], malformed: [], crashes: [], subjects: %{}}
  end
end

defmodule AshPPlan.Reactor.Durable.OcelExportKillTest do
  @moduledoc """
  STRESS: kill window INSIDE the OCEL export path.

  Courts:
    1. Two concurrent rounds each build a 20-checkpoint ledger (4 runs x 5 linear effect tasks)
       on `Store.Dets`, capture a pre-kill `LedgerOCEL.digest/3` baseline, then hard-kill the
       store while 8 export/digest readers are in flight. Asserts typed-only outcomes, zero torn
       or wrong-length exports, exact post-reopen digest stability, monotone probe `seq`, and
       per-round memory delta < 50 MB.
    2. Mixed read/write concurrency: phase 1 (live writes + continuous readers, zero errors),
       phase 2 (mid-flight kill with writers + readers straddling). Asserts exact conservation
       of every phase-1 and phase-2 acked checkpoint key across reopen, unique event IDs, and
       deterministic post-reopen OCEL digest.
  """

  use ExUnit.Case, async: false

  @moduletag :slow
  @moduletag :stress
  @moduletag timeout: 60_000

  alias AshPPlan.Reactor.Durable.{Engine, LedgerOCEL}
  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.Realization
  alias AshPPlan.Test.DetsStressHelper, as: H
  alias AshPPlan.Test.{Effects, ExtraFx}
  alias AshPPlan.Workflow.Model

  import H, only: [store_exit?: 1]

  @rounds 2
  @runs_per_round 4
  @tasks_per_run 5
  @checkpoints_per_round @runs_per_round * @tasks_per_run
  @expected_events_per_run @tasks_per_run + 2
  @memory_budget 50 * 1024 * 1024
  @concurrent_readers 8
  @op_timeout_ms 10_000
  @sweep_attempts 3
  @reopen_budget_ms 10_000
  @mixed_writers 4
  @mixed_writes_per_writer 40
  @mixed_readers 8
  @path_key :oek_round_dets_path
  @owner_key :oek_current_owner

  setup do
    ExtraFx.install_adapter!()
    :ok
  end

  test "2 concurrent rounds: export/digest survive mid-read store kill with prefix-stable digests and <50MB/round memory" do
    Process.flag(:trap_exit, true)

    tasks = for round <- 1..@rounds, do: Task.async(fn -> round_run(round) end)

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
      assert v.checkpoints == @checkpoints_per_round
      assert v.readers == @concurrent_readers
      assert v.export_ok == @runs_per_round and v.digest_ok == @runs_per_round

      IO.puts(
        :stderr,
        "[oek] round=#{v.round} verdict=#{v.verdict} checkpoints=#{v.checkpoints} " <>
          "readers=#{v.readers} export_ok=#{v.export_ok} digest_ok=#{v.digest_ok} " <>
          "mem_delta=#{v.mem_delta} (budget #{@memory_budget}) wall_ms=#{v.wall_ms}"
      )
    end
  end

  test "mixed read/write: concurrent export during checkpoint writes, then mid-flight kill with acked-prefix stability" do
    Process.flag(:trap_exit, true)

    path = H.tmp_dets_path!("ash_pplan_ocel_mixed")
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

    # -- phase 1: live writers + readers, no kill -> zero errors allowed ---------------------
    writers =
      for w <- 1..@mixed_writers do
        Task.async(fn ->
          Enum.map(1..@mixed_writes_per_writer, fn i ->
            key = "step-#{w}-#{i}"
            {:ok, _} = Dets.record(store, run_id, key, "step", {:out, w, i}, %{i: i})
            key
          end)
        end)
      end

    deadline = System.monotonic_time(:millisecond) + 10_000
    writers_done = :atomics.new(1, [])

    readers =
      for r <- 1..@mixed_readers do
        Task.async(fn -> read_until(store, run_id, r, writers_done, deadline, []) end)
      end

    phase1_keys =
      Enum.flat_map(writers, fn task ->
        case Task.yield(task, 20_000) do
          {:ok, keys} -> keys
          {:exit, reason} -> flunk("phase-1 writer exited: #{inspect(reason, limit: 20)}")
          nil -> flunk("phase-1 writer wedged past 20s")
        end
      end)

    :atomics.put(writers_done, 1, 1)

    phase1_reads =
      Enum.reduce(readers, 0, fn r, acc ->
        case Task.yield(r, 15_000) do
          {:ok, res} ->
            Enum.each(res, &assert_live_read!/1)
            acc + length(res)

          other ->
            flunk("phase-1 reader did not finish: #{inspect(other, limit: 10)}")
        end
      end)

    assert phase1_reads > 0, "phase-1 readers executed 0 reads (vacuous concurrency court)"

    # -- phase 2: mid-flight kill while writes land and readers straddle ----------------------
    acked_p2 = :ets.new(:oek_acked_p2, [:public, :set])
    parent = self()
    base_red = H.store_reductions(store)

    writers2 =
      for w <- 1..@mixed_writers do
        Task.async(fn ->
          send(parent, {:phase2_entered, :writer, w})

          try do
            Enum.map(1..@mixed_writes_per_writer, fn i ->
              key = "step2-#{w}-#{i}"
              res = Dets.record(store, run_id, key, "step", {:out, w, i}, %{i: i})
              if match?({:ok, _}, res), do: :ets.insert(acked_p2, {key})
              res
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
          safe_read(store, run_id, r)
        end)
      end

    H.await_entered!(:phase2_entered, @mixed_writers + @mixed_readers, 10_000)
    H.await_store_activity!(store, base_red, 5_000)
    H.kill_and_await_down!(store, 10_000)

    {keeper, reopened} =
      H.open_under_keeper!(path, budget_ms: @reopen_budget_ms, retry?: false)

    try do
      for {task, r} <- Enum.with_index(readers2, 1) do
        case Task.yield(task, 30_000) do
          {:ok, res} ->
            assert_straddle_read!(r, res, nil)

          {:exit, reason} ->
            flunk("reader2 #{r} exited: #{inspect(reason, limit: 20)}")

          nil ->
            Task.shutdown(task, :brutal_kill)
            flunk("reader2 #{r} wedged past 30s")
        end
      end

      for {task, w} <- Enum.with_index(writers2, 1) do
        case Task.yield(task, 30_000) do
          {:ok, lst} when is_list(lst) ->
            Enum.each(lst, fn
              {:ok, _} -> :ok
              {:error, m} when is_map(m) and map_size(m) > 0 -> :ok
              other -> flunk("writer2 #{w} untyped: #{inspect(other, limit: 20)}")
            end)

          {:ok, {:typed_kill_exit, _}} ->
            :ok

          {:ok, other} ->
            flunk("writer2 #{w} untyped: #{inspect(other, limit: 20)}")

          {:exit, reason} ->
            flunk("writer2 #{w} exited: #{inspect(reason, limit: 20)}")

          nil ->
            flunk("writer2 #{w} wedged past 30s")
        end
      end

      # Exact acked-write conservation: every phase-1 and acked phase-2 key must survive reopen.
      p2_keys = for {k} <- :ets.tab2list(acked_p2), do: k
      expected_keys = MapSet.new(phase1_keys ++ p2_keys)

      Process.put(@path_key, path)
      put_current_owner(keeper, reopened)

      {reopened, cps_after} =
        bounded_op(reopened, "post-kill checkpoint count", fn s -> Dets.checkpoints(s, run_id) end)

      actual_keys = MapSet.new(Map.keys(cps_after))
      missing = MapSet.difference(expected_keys, actual_keys)

      assert MapSet.size(missing) == 0,
             "acked checkpoint keys lost across kill/reopen: #{inspect(Enum.take(missing, 10))}"

      assert {:ok, json} = LedgerOCEL.export(reopened, run_id, store_module: Dets)
      assert {:ok, doc} = Jason.decode(json)
      events = doc["events"]
      assert is_list(events) and length(events) >= 2
      event_ids = events |> Enum.map(& &1["id"]) |> Enum.reject(&is_nil/1)
      assert event_ids == Enum.uniq(event_ids), "duplicate event IDs in post-reopen OCEL export"

      assert {:ok, d1} = LedgerOCEL.digest(reopened, run_id, store_module: Dets)
      assert {:ok, ^d1} = LedgerOCEL.digest(reopened, run_id, store_module: Dets)

      IO.puts(
        :stderr,
        "[oek-mixed] survivors=#{map_size(cps_after)} phase1=#{length(phase1_keys)} " <>
          "p2_acked=#{length(p2_keys)} p1_reads=#{phase1_reads}"
      )
    after
      :ets.delete(acked_p2)
      {cur_keeper, cur_store} = current_owner() || {keeper, reopened}
      H.release_keeper(cur_keeper)
      H.stop_store(cur_store)
    end
  end

  # -- one round --------------------------------------------------------------------------------

  defp round_run(round) do
    round_start = System.monotonic_time(:millisecond)
    :erlang.garbage_collect()
    mem_before = elem(Process.info(self(), :memory), 1)

    fx = :"oek_fx_#{round}_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)
    path = H.raw_tmp_dets_path("ash_pplan_ocel_export_kill_#{round}")
    Process.put(@path_key, path)

    {:ok, store} = Dets.start_link(path: path)
    put_current_owner(nil, store)

    # Fixed workload shape: @tasks_per_run linear effect tasks per run.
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
      model: model,
      bindings: bindings,
      mem_before: mem_before,
      round_start: round_start
    }

    result =
      try do
        {:ok, round_body(store, ctx)}
      catch
        kind, reason -> {:raise, kind, reason, __STACKTRACE__}
      end

    {keeper, current} = current_owner() || {nil, nil}
    H.release_keeper(keeper)
    H.stop_store(current)
    H.rm_dets_files(path)

    case result do
      {:ok, verdict} -> verdict
      {:raise, kind, reason, stack} -> :erlang.raise(kind, reason, stack)
    end
  end

  defp round_body(store0, ctx) do
    Process.flag(:trap_exit, true)
    %{round: round} = ctx

    {store, run_ids_rev, max_seq} =
      Enum.reduce(1..@runs_per_round, {store0, [], 0}, fn i, {store, ids, mseq} ->
        run_id = "oek-#{round}-#{i}"

        {store, {:ok, start_rec}} =
          bounded_op(store, "start #{run_id}", fn s ->
            Engine.start(s, %{
              id: run_id,
              model: ctx.model,
              bindings: ctx.bindings,
              inputs: %{frontier: [%{id: :a, status: :open, deps: []}]},
              context: %{},
              parent: nil
            })
          end)

        {store, {:completed, _}} =
          bounded_op(store, "attempt #{run_id}", fn s ->
            Engine.attempt(s, run_id, store_module: Dets, claimer: {:oek, round, i})
          end)

        {store, [run_id | ids], max(mseq, start_rec.seq)}
      end)

    run_ids = Enum.reverse(run_ids_rev)

    {store, total_cp} =
      bounded_op(store, "checkpoint count", fn s ->
        Enum.reduce(run_ids, 0, fn run_id, n ->
          n + length(Engine.steps(s, run_id, store_module: Dets))
        end)
      end)

    assert total_cp == @checkpoints_per_round,
           "built #{total_cp} checkpoints, expected #{@checkpoints_per_round}"

    {store, baseline} =
      bounded_op(store, "baseline digests", fn s ->
        Map.new(run_ids, fn run_id ->
          {:ok, d} = LedgerOCEL.digest(s, run_id, store_module: Dets)
          {run_id, d}
        end)
      end)

    parent = self()
    base_red = H.store_reductions(store)

    readers =
      for r <- 1..@concurrent_readers do
        run_id = Enum.at(run_ids, rem(r * 23, length(run_ids)))

        Task.async(fn ->
          send(parent, {:round_reader_entered, round, r})
          safe_read(store, run_id, r)
        end)
      end

    assert map_size(baseline) == @runs_per_round, "baseline incomplete"

    H.await_entered!(:round_reader_entered, @concurrent_readers, 10_000)
    H.await_store_activity!(store, base_red, 5_000)
    H.kill_and_await_down!(store, 10_000)

    results =
      Enum.with_index(readers, 1)
      |> Map.new(fn {task, r} ->
        case Task.yield(task, 30_000) do
          {:ok, res} ->
            {r, res}

          {:exit, reason} ->
            flunk("reader #{r} exited: #{inspect(reason, limit: 20)}")

          nil ->
            Task.shutdown(task, :brutal_kill)
            flunk("reader #{r} wedged past 30s after store kill")
        end
      end)

    # Runs were already complete before the kill, so every surviving export must have the exact
    # event count @expected_events_per_run.
    for {r, res} <- results, do: assert_straddle_read!(r, res, @expected_events_per_run)

    {keeper, reopened} =
      H.open_under_keeper!(path_of(), budget_ms: @reopen_budget_ms, retry?: false)

    put_current_owner(keeper, reopened)

    {reopened, {:ok, probe}} =
      bounded_op(reopened, "probe record", fn s ->
        Dets.record(s, "oek-probe-#{round}", "round-#{round}", "probe", round, %{})
      end)

    assert is_integer(probe.seq) and
             probe.seq > max(@checkpoints_per_round + @runs_per_round, max_seq)

    {final_store, sweep} =
      bounded_op(reopened, "prefix stability sweep", fn s ->
        verify_prefix_stability(s, run_ids, baseline)
      end)

    assert sweep.export_ok == @runs_per_round and sweep.digest_ok == @runs_per_round,
           "prefix-stability court incomplete: #{inspect(sweep, limit: 20)}"

    assert sweep.failures == [],
           "prefix stability failures: #{inspect(Enum.take(sweep.failures, 10), limit: 30)}"

    :erlang.garbage_collect()
    delta = elem(Process.info(self(), :memory), 1) - ctx.mem_before
    assert delta < @memory_budget, "round memory delta #{delta} exceeds budget #{@memory_budget}"

    put_current_owner(elem(current_owner(), 0), final_store)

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
  end

  defp verify_prefix_stability(store, run_ids, baseline) do
    Enum.reduce(run_ids, %{export_ok: 0, digest_ok: 0, failures: []}, fn run_id, acc ->
      with {:ok, json} <- LedgerOCEL.export(store, run_id, store_module: Dets),
           {:ok, doc} <- Jason.decode(json),
           events when is_list(events) and length(events) == @expected_events_per_run <-
             doc["events"],
           expected = Map.fetch!(baseline, run_id),
           {:ok, ^expected} <- LedgerOCEL.digest(store, run_id, store_module: Dets) do
        %{acc | export_ok: acc.export_ok + 1, digest_ok: acc.digest_ok + 1}
      else
        other ->
          %{acc | failures: ["run #{run_id}: #{inspect(other, limit: 10)}" | acc.failures]}
      end
    end)
  end

  # -- reader helpers ---------------------------------------------------------------------------

  defp read_until(store, run_id, r, writers_done, deadline, acc) do
    if :atomics.get(writers_done, 1) == 1 or System.monotonic_time(:millisecond) > deadline do
      Enum.reverse(acc)
    else
      read_until(store, run_id, r, writers_done, deadline, [safe_read(store, run_id, r) | acc])
    end
  end

  defp safe_read(store, run_id, r) do
    if rem(r, 2) == 0,
      do: {:digest, LedgerOCEL.digest(store, run_id, store_module: Dets)},
      else: {:export, LedgerOCEL.export(store, run_id, store_module: Dets)}
  rescue
    e -> {:untyped, :raised, Exception.format(:error, e)}
  catch
    _k, reason when store_exit?(reason) -> {:typed_kill_exit, inspect(reason, limit: 15)}
    k, reason -> {:untyped, k, inspect(reason, limit: 20)}
  end

  defp assert_live_read!({:digest, {:ok, digest}}) when not is_nil(digest), do: :ok

  defp assert_live_read!({:export, {:ok, json}}) do
    assert {:ok, %{"events" => events}} = Jason.decode(json)
    assert is_list(events)
  end

  defp assert_live_read!(other),
    do: flunk("phase-1 reader returned non-ok result with no kill: #{inspect(other, limit: 20)}")

  defp assert_straddle_read!(_r, {:digest, {:ok, _}}, _exact), do: :ok

  defp assert_straddle_read!(_r, {:digest, {:error, m}}, _exact)
       when is_map(m) and map_size(m) > 0, do: :ok

  defp assert_straddle_read!(_r, {:export, {:error, m}}, _exact)
       when is_map(m) and map_size(m) > 0, do: :ok

  defp assert_straddle_read!(_r, {:typed_kill_exit, _}, _exact), do: :ok

  defp assert_straddle_read!(r, {:export, {:ok, json}}, exact_events) do
    assert {:ok, %{"events" => events}} = Jason.decode(json), "reader #{r}: torn export JSON"
    assert is_list(events)

    if is_integer(exact_events) do
      assert length(events) == exact_events,
             "reader #{r}: expected #{exact_events} events, got #{length(events)}"
    else
      assert length(events) >= 2, "reader #{r}: export must be a full snapshot, not torn"
    end
  end

  defp assert_straddle_read!(r, other, _exact),
    do: flunk("reader #{r} untyped outcome: #{inspect(other, limit: 20)}")

  # -- bounded op plumbing ----------------------------------------------------------------------

  defp bounded_op(store, label, fun) do
    H.bounded_sweep(
      fn ->
        case current_owner() do
          {_, pid} when is_pid(pid) -> pid
          _ -> store
        end
      end,
      label,
      @op_timeout_ms,
      @sweep_attempts,
      fn dead ->
        old_keeper =
          case current_owner() do
            {k, _} -> k
            _ -> nil
          end

        H.kill_and_await_down!(dead, 10_000)

        {keeper, pid} =
          H.open_under_keeper!(path_of(), budget_ms: @reopen_budget_ms, retry?: false)

        put_current_owner(keeper, pid)
        H.release_keeper(old_keeper)
      end,
      fun
    )
  end

  defp put_current_owner(keeper, pid), do: Process.put(@owner_key, {keeper, pid})
  defp current_owner, do: Process.get(@owner_key)

  defp path_of do
    Process.get(@path_key) || flunk("DRAIN_REFUSED{:no_path}: no path registered for recovery")
  end
end
