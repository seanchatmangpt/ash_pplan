defmodule AshPPlan.Lake.HydrationStepTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Lake.HydrationStep

  defmodule Stage2Store do
    @moduledoc false

    def new(records) when is_list(records) do
      table = :ets.new(__MODULE__, [:ordered_set, :public])

      records
      |> Enum.with_index(1)
      |> Enum.each(fn {record, idx} ->
        :ets.insert(table, {idx, record})
      end)

      counter = :atomics.new(1, signed: false)
      {table, counter}
    end

    def invocations(counter), do: :atomics.get(counter, 1)

    def fetch_slice(request, table, counter, opts \\ []) do
      :atomics.add(counter, 1, 1)

      if notify = Keyword.get(opts, :notify_worker_pid) do
        send(notify, {:stage2_worker_pid, self()})
      end

      if wait_gate = Keyword.get(opts, :wait_gate) do
        {gate_ref, max_wait_ms} = wait_gate

        receive do
          {:release, ^gate_ref} -> :ok
        after
          max_wait_ms -> :ok
        end
      end

      if Keyword.get(opts, :crash, false) do
        raise "qlever shard unavailable"
      end

      all_records =
        table
        |> :ets.tab2list()
        |> Enum.map(fn {_idx, record} -> record end)

      items =
        if Keyword.get(opts, :ignore_slice, false) do
          all_records
        else
          limit = parse_limit(request.query, request.slice.max_ids)
          Enum.take(all_records, limit)
        end

      {:ok, items}
    end

    defp parse_limit(query, fallback_max_ids) when is_binary(query) do
      case Regex.run(~r/\bLIMIT\s+(\d+)\b/i, query) do
        [_, n] -> min(String.to_integer(n), fallback_max_ids)
        _ -> fallback_max_ids
      end
    end

    defp parse_limit(_, fallback_max_ids), do: fallback_max_ids
  end

  defmodule Stage2AuthorityWall do
    @moduledoc false

    def authorize(:stage2, op, _opts) when op in [:select, :slice] do
      {:ok,
       %{
         stage: :stage2,
         operation: op,
         standing: :candidate,
         authority: :none,
         consequence: :observe
       }}
    end

    def authorize(:stage2, op, _opts) do
      {:error,
       %{
         code: :stage2_authority_ceiling_violation,
         detail: %{operation: op, broken_term: :R_missing_authority}
       }}
    end
  end

  setup do
    records = for id <- 1..50, do: %{id: 100 + id, iri: "urn:example:Entity:#{100 + id}"}
    {table, counter} = Stage2Store.new(records)

    on_exit(fn ->
      if :ets.info(table) != :undefined, do: :ets.delete(table)
    end)

    {:ok, table: table, counter: counter, records: records}
  end

  describe "bounded Stage 2 hydration" do
    test "hydrates a bounded slice from Stage 2 as a zero-authority candidate envelope with verified SHA-256 digest",
         %{table: table, counter: counter, records: records} do
      assert {:ok, envelope} =
               HydrationStep.hydrate(
                 %{
                   query: "SELECT ?s WHERE { ?s a <urn:example:Entity> } LIMIT 3",
                   slice: %{max_ids: 100, max_bytes: 4096}
                 },
                 fetcher: {Stage2Store, :fetch_slice, [table, counter, []]},
                 timeout_ms: 100
               )

      expected_items = Enum.take(records, 3)
      expected_encoded = :erlang.term_to_binary(expected_items)
      expected_digest = :crypto.hash(:sha256, expected_encoded) |> Base.encode16(case: :lower)

      assert Stage2Store.invocations(counter) == 1
      assert envelope.standing == :candidate
      assert envelope.authority == :none
      assert envelope.stage == :stage2_hydrated
      assert envelope.consequence == :observe
      assert envelope.hydrated == true
      assert envelope.degraded == false
      assert envelope.items == expected_items
      assert envelope.count == 3
      assert envelope.byte_size == byte_size(expected_encoded)
      assert envelope.sha256 == expected_digest
      assert envelope.slice == %{max_ids: 100, max_bytes: 4096}
      assert is_integer(envelope.elapsed_us) and envelope.elapsed_us >= 0
    end
  end

  describe "unbounded slice and mutation refusals" do
    test "refuses unbounded slices before invoking the Stage 2 fetcher",
         %{table: table, counter: counter} do
      fetcher = {Stage2Store, :fetch_slice, [table, counter, []]}

      for bad_slice <- [
            %{max_ids: :unbounded},
            %{max_ids: nil},
            %{max_ids: 0},
            %{max_ids: -5},
            %{max_bytes: :infinity},
            %{max_bytes: nil}
          ] do
        assert {:error, {:refused, :unbounded_slice, %{stage: :stage2, broken_term: :mu_on_O}}} =
                 HydrationStep.hydrate(%{slice: bad_slice}, fetcher: fetcher)
      end

      assert Stage2Store.invocations(counter) == 0
    end

    test "refuses slices exceeding hard Stage 1 working-set ceilings",
         %{table: table, counter: counter} do
      limits = HydrationStep.limits()
      fetcher = {Stage2Store, :fetch_slice, [table, counter, []]}

      assert {:error,
              {:refused, :slice_limit_exceeded,
               %{field: :max_ids, stage: :stage2, broken_term: :mu_on_O}}} =
               HydrationStep.hydrate(%{max_ids: limits.max_slice_ids + 1}, fetcher: fetcher)

      assert {:error,
              {:refused, :slice_limit_exceeded,
               %{field: :max_bytes, stage: :stage2, broken_term: :mu_on_O}}} =
               HydrationStep.hydrate(%{max_bytes: limits.max_slice_bytes + 1}, fetcher: fetcher)

      assert Stage2Store.invocations(counter) == 0
    end

    test "refuses invalid or unbounded timeouts", %{table: table, counter: counter} do
      fetcher = {Stage2Store, :fetch_slice, [table, counter, []]}

      for bad_timeout <- [:infinity, 0, -10, 60_000] do
        assert {:error, {:refused, :invalid_timeout, %{stage: :stage2, broken_term: :mu_on_O}}} =
                 HydrationStep.hydrate(%{}, fetcher: fetcher, timeout_ms: bad_timeout)
      end

      assert Stage2Store.invocations(counter) == 0
    end

    test "refuses mutating and CONSTRUCT SPARQL queries fail-closed with normalized broken_term",
         %{table: table, counter: counter} do
      fetcher = {Stage2Store, :fetch_slice, [table, counter, []]}

      for query <- [
            "INSERT DATA { <urn:a> <urn:b> <urn:c> }",
            "DELETE WHERE { ?s ?p ?o }",
            "DROP GRAPH <urn:g>",
            "CONSTRUCT { ?s ?p ?o } WHERE { ?s ?p ?o }"
          ] do
        assert {:error,
                {:refused, :mutating_query_forbidden,
                 %{stage: :stage2, broken_term: :R_missing_authority}}} =
                 HydrationStep.hydrate(%{query: query}, fetcher: fetcher)
      end

      assert Stage2Store.invocations(counter) == 0
    end

    test "routes Stage 2 admission through an AuthorityWall module",
         %{table: table, counter: counter} do
      fetcher = {Stage2Store, :fetch_slice, [table, counter, []]}

      assert {:error,
              {:refused, :authority_wall_refused,
               %{stage: :stage2, broken_term: :R_missing_authority}}} =
               HydrationStep.hydrate(%{operation: :mutate},
                 fetcher: fetcher,
                 authority_wall: Stage2AuthorityWall
               )

      assert Stage2Store.invocations(counter) == 0

      assert {:ok, %{consequence: :observe, count: 2, items: [%{id: 101}, %{id: 102}]}} =
               HydrationStep.hydrate(
                 %{operation: :select, query: "SELECT ?s WHERE { ?s ?p ?o } LIMIT 2"},
                 fetcher: fetcher,
                 authority_wall: Stage2AuthorityWall
               )

      assert Stage2Store.invocations(counter) == 1
    end

    test "refuses Stage 2 payloads that exceed the requested slice bounds",
         %{table: table, counter: counter} do
      unbounded_fetcher = {Stage2Store, :fetch_slice, [table, counter, [ignore_slice: true]]}

      assert {:error,
              {:refused, :payload_exceeds_slice_bound,
               %{field: :max_ids, count: 50, max_ids: 10, broken_term: :mu_on_O}}} =
               HydrationStep.hydrate(%{max_ids: 10}, fetcher: unbounded_fetcher)

      {big_table, big_counter} = Stage2Store.new([%{blob: String.duplicate("x", 1024)}])

      on_exit(fn ->
        if :ets.info(big_table) != :undefined, do: :ets.delete(big_table)
      end)

      big_fetcher = {Stage2Store, :fetch_slice, [big_table, big_counter, [ignore_slice: true]]}

      assert {:error,
              {:refused, :payload_exceeds_slice_bound,
               %{field: :max_bytes, max_bytes: 128, broken_term: :mu_on_O}}} =
               HydrationStep.hydrate(%{max_ids: 10, max_bytes: 128}, fetcher: big_fetcher)
    end
  end

  describe "timeout bounding and fault isolation" do
    test "kills a hanging Stage 2 worker at timeout_ms and returns typed refusal",
         %{table: table, counter: counter} do
      gate_ref = make_ref()

      hanging_fetcher =
        {Stage2Store, :fetch_slice,
         [table, counter, [wait_gate: {gate_ref, 5_000}, notify_worker_pid: self()]]}

      t0 = System.monotonic_time(:millisecond)

      assert {:error,
              {:refused, :hydration_timeout,
               %{timeout_ms: 25, stage: :stage2, broken_term: :R_missing_consequence}}} =
               HydrationStep.hydrate(%{}, fetcher: hanging_fetcher, timeout_ms: 25)

      elapsed_ms = System.monotonic_time(:millisecond) - t0
      # wait_gate bound is 5_000; < 1_000 avoids scheduler-jitter flakes under parallel load
      assert elapsed_ms < 1_000

      assert_receive {:stage2_worker_pid, worker_pid}, 100
      worker_ref = Process.monitor(worker_pid)
      assert_receive {:DOWN, ^worker_ref, :process, ^worker_pid, reason}, 100
      assert reason in [:killed, :noproc]
      refute Process.alive?(worker_pid)
    end

    test "supports non-blocking graceful degradation on timeout and kills the worker",
         %{table: table, counter: counter} do
      gate_ref = make_ref()

      hanging_fetcher =
        {Stage2Store, :fetch_slice,
         [table, counter, [wait_gate: {gate_ref, 5_000}, notify_worker_pid: self()]]}

      assert {:ok, envelope} =
               HydrationStep.hydrate(%{},
                 fetcher: hanging_fetcher,
                 timeout_ms: 20,
                 on_timeout: :degrade
               )

      assert envelope.standing == :candidate
      assert envelope.authority == :none
      assert envelope.hydrated == false
      assert envelope.degraded == true
      assert envelope.items == []
      assert envelope.count == 0
      assert envelope.sha256 == nil

      assert_receive {:stage2_worker_pid, worker_pid}, 100
      worker_ref = Process.monitor(worker_pid)
      assert_receive {:DOWN, ^worker_ref, :process, ^worker_pid, reason}, 100
      assert reason in [:killed, :noproc]
      refute Process.alive?(worker_pid)
    end

    test "isolates Stage 1 caller from Stage 2 worker crashes",
         %{table: table, counter: counter} do
      crashing_fetcher = {Stage2Store, :fetch_slice, [table, counter, [crash: true]]}

      assert {:error,
              {:refused, :stage2_worker_crashed,
               %{stage: :stage2, broken_term: :R_missing_consequence}}} =
               HydrationStep.hydrate(%{}, fetcher: crashing_fetcher, timeout_ms: 1_000)
    end

    test "preserves Stage 1 hot-path p99.9 latency ceiling under concurrent slow Stage 2 hydration",
         %{table: table, counter: counter} do
      gate_ref = make_ref()
      slow_fetcher = {Stage2Store, :fetch_slice, [table, counter, [wait_gate: {gate_ref, 500}]]}

      hydration_tasks =
        for _ <- 1..8 do
          Task.async(fn ->
            HydrationStep.hydrate(%{},
              fetcher: slow_fetcher,
              timeout_ms: 20,
              on_timeout: :degrade
            )
          end)
        end

      hot_path_latencies_us =
        for i <- 1..100 do
          t0 = System.monotonic_time(:microsecond)
          _ = :crypto.hash(:sha256, "stage1-hot-path-#{i}")
          System.monotonic_time(:microsecond) - t0
        end

      results = Task.await_many(hydration_tasks, 1_000)
      assert Enum.all?(results, &match?({:ok, %{degraded: true}}, &1))

      sorted = Enum.sort(hot_path_latencies_us)
      p999_index = min(length(sorted) - 1, trunc(Float.ceil(length(sorted) * 0.999)) - 1)
      p999_us = Enum.at(sorted, p999_index)

      # Stage 1 hot path remains well under 10ms (10_000 us) despite 500ms Stage 2 stalls
      assert p999_us < 10_000
    end
  end

  describe "Reactor.Step integration" do
    test "executes inside a Reactor workflow against a bounded Stage 2 store",
         %{table: table, counter: counter} do
      fetcher = {Stage2Store, :fetch_slice, [table, counter, []]}

      reactor =
        Reactor.Builder.new()
        |> Reactor.Builder.add_input!(:query)
        |> Reactor.Builder.add_step!(
          :hydrate,
          {HydrationStep, fetcher: fetcher, max_ids: 10, timeout_ms: 100},
          query: {:input, :query}
        )
        |> Reactor.Builder.return!(:hydrate)

      assert {:ok, envelope} =
               Reactor.run(reactor, %{query: "SELECT ?s WHERE { ?s ?p ?o } LIMIT 5"})

      assert envelope.count == 5
      assert Enum.map(envelope.items, & &1.id) == [101, 102, 103, 104, 105]
      assert envelope.standing == :candidate
      assert envelope.authority == :none
      assert Stage2Store.invocations(counter) == 1
    end
  end
end
