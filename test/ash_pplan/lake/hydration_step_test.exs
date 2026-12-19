defmodule AshPPlan.Lake.HydrationStepTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Lake.HydrationStep

  # Real stateful ETS-backed Stage 2 collaborator passed via caller MFA.
  defmodule Stage2Store do
    @moduledoc false

    def new(records) when is_list(records) do
      table = :ets.new(__MODULE__, [:ordered_set, :public])

      records
      |> Enum.with_index(1)
      |> Enum.each(fn {rec, idx} -> :ets.insert(table, {idx, rec}) end)

      {table, :atomics.new(1, signed: false)}
    end

    def invocations(counter), do: :atomics.get(counter, 1)

    def fetch_slice(request, table, counter, opts \\ []) do
      :atomics.add(counter, 1, 1)
      if notify = opts[:notify_worker_pid], do: send(notify, {:stage2_worker_pid, self()})

      case opts[:wait_gate] do
        {gate_ref, max_wait_ms} ->
          receive do
            {:release, ^gate_ref} -> :ok
          after
            max_wait_ms -> :ok
          end

        nil ->
          :ok
      end

      if opts[:crash], do: raise("qlever shard unavailable")

      all = table |> :ets.tab2list() |> Enum.map(fn {_idx, rec} -> rec end)

      items =
        if opts[:ignore_slice] do
          all
        else
          Enum.take(all, parse_limit(request.query, request.slice.max_ids))
        end

      {:ok, items}
    end

    defp parse_limit(query, fallback) when is_binary(query) do
      case Regex.run(~r/\bLIMIT\s+(\d+)\b/i, query) do
        [_, n] -> min(String.to_integer(n), fallback)
        _ -> fallback
      end
    end

    defp parse_limit(_, fallback), do: fallback
  end

  # Real caller-supplied AuthorityWall policy module.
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
    on_exit(fn -> if :ets.info(table) != :undefined, do: :ets.delete(table) end)
    {:ok, table: table, counter: counter, records: records}
  end

  defp assert_worker_killed! do
    assert_receive {:stage2_worker_pid, worker_pid}, 100
    ref = Process.monitor(worker_pid)
    assert_receive {:DOWN, ^ref, :process, ^worker_pid, reason}, 100
    assert reason in [:killed, :noproc]
    refute Process.alive?(worker_pid)
  end

  test "hydrates a bounded slice as a zero-authority candidate envelope with SHA-512 digest", %{
    table: table,
    counter: counter,
    records: records
  } do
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
    expected_encoded = :erlang.term_to_binary(expected_items, [:deterministic])
    expected_digest = :crypto.hash(:sha512, expected_encoded) |> Base.encode16(case: :lower)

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
    assert envelope.sha512 == expected_digest
    assert envelope.slice == %{max_ids: 100, max_bytes: 4096}
    assert is_integer(envelope.elapsed_us) and envelope.elapsed_us >= 0
  end

  describe "fail-closed admission and payload bounds" do
    test "refuses unbounded slices, over-limit slices, bad timeouts, and mutating queries before fetch",
         %{table: table, counter: counter} do
      fetcher = {Stage2Store, :fetch_slice, [table, counter, []]}
      limits = HydrationStep.limits()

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

      assert {:error,
              {:refused, :slice_limit_exceeded,
               %{field: :max_ids, stage: :stage2, broken_term: :mu_on_O}}} =
               HydrationStep.hydrate(%{max_ids: limits.max_slice_ids + 1}, fetcher: fetcher)

      assert {:error,
              {:refused, :slice_limit_exceeded,
               %{field: :max_bytes, stage: :stage2, broken_term: :mu_on_O}}} =
               HydrationStep.hydrate(%{max_bytes: limits.max_slice_bytes + 1}, fetcher: fetcher)

      for bad_timeout <- [:infinity, 0, -10, 60_000] do
        assert {:error, {:refused, :invalid_timeout, %{stage: :stage2, broken_term: :mu_on_O}}} =
                 HydrationStep.hydrate(%{}, fetcher: fetcher, timeout_ms: bad_timeout)
      end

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

    test "enforces AuthorityWall admission and refuses oversized payloads", %{
      table: table,
      counter: counter
    } do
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

      unbounded = {Stage2Store, :fetch_slice, [table, counter, [ignore_slice: true]]}

      assert {:error,
              {:refused, :payload_exceeds_slice_bound,
               %{field: :max_ids, count: 50, max_ids: 10, broken_term: :mu_on_O}}} =
               HydrationStep.hydrate(%{max_ids: 10}, fetcher: unbounded)

      {big_table, big_counter} = Stage2Store.new([%{blob: String.duplicate("x", 1024)}])
      on_exit(fn -> if :ets.info(big_table) != :undefined, do: :ets.delete(big_table) end)

      assert {:error,
              {:refused, :payload_exceeds_slice_bound,
               %{field: :max_bytes, max_bytes: 128, broken_term: :mu_on_O}}} =
               HydrationStep.hydrate(%{max_ids: 10, max_bytes: 128},
                 fetcher:
                   {Stage2Store, :fetch_slice, [big_table, big_counter, [ignore_slice: true]]}
               )
    end
  end

  describe "timeout bounding, fault isolation, and concurrent degradation" do
    test "kills hanging workers on timeout (refuse and degrade) and isolates crashes", %{
      table: table,
      counter: counter
    } do
      hanging =
        {Stage2Store, :fetch_slice,
         [table, counter, [wait_gate: {make_ref(), 5_000}, notify_worker_pid: self()]]}

      t0 = System.monotonic_time(:millisecond)

      assert {:error,
              {:refused, :hydration_timeout,
               %{timeout_ms: 25, stage: :stage2, broken_term: :R_missing_consequence}}} =
               HydrationStep.hydrate(%{}, fetcher: hanging, timeout_ms: 25)

      assert System.monotonic_time(:millisecond) - t0 < 1_000
      assert_worker_killed!()

      assert {:ok, degraded} =
               HydrationStep.hydrate(%{}, fetcher: hanging, timeout_ms: 20, on_timeout: :degrade)

      assert %{
               standing: :candidate,
               authority: :none,
               hydrated: false,
               degraded: true,
               items: [],
               count: 0,
               sha512: nil
             } = degraded

      assert_worker_killed!()

      crashing = {Stage2Store, :fetch_slice, [table, counter, [crash: true]]}

      assert {:error,
              {:refused, :stage2_worker_crashed,
               %{stage: :stage2, broken_term: :R_missing_consequence}}} =
               HydrationStep.hydrate(%{}, fetcher: crashing, timeout_ms: 1_000)
    end

    test "degrades 8 concurrent slow hydrations cleanly without blocking caller", %{
      table: table,
      counter: counter
    } do
      slow = {Stage2Store, :fetch_slice, [table, counter, [wait_gate: {make_ref(), 500}]]}

      tasks =
        for _ <- 1..8 do
          Task.async(fn ->
            HydrationStep.hydrate(%{}, fetcher: slow, timeout_ms: 20, on_timeout: :degrade)
          end)
        end

      results = Task.await_many(tasks, 1_000)
      assert length(results) == 8

      assert Enum.all?(results, fn
               {:ok, %{degraded: true, authority: :none, count: 0, items: []}} -> true
               _ -> false
             end)
    end
  end

  test "executes inside a Reactor workflow against a bounded Stage 2 store", %{
    table: table,
    counter: counter
  } do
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
