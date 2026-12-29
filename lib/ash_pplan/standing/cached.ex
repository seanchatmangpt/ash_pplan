defmodule AshPPlan.Standing.Cached do
  @max 256

  @moduledoc """
  ETS-backed memo for `AshPPlan.Standing.receipt/2` results, keyed on evidence
  identity: a Merkle-style sha512 over the exact `{run, opts}` inputs of the
  call (per-event leaf hashes combined with the serialized non-event fields),
  content-addressed, no wall clock. Same inputs reproduce the same key and
  the receipt itself is deterministic, so a cache hit is byte-identical to a
  recomputation.

  Bounded (LRU, default #{@max} entries): the least-recently-used entry is evicted
  when the table is full. The bound is concurrency-safe: all inserts serialize on a
  dedicated eviction claim, and inside it the evictor loops (over an `:ordered_set`
  tick index) until the table is under capacity before inserting — concurrent
  inserters cannot bypass the bound. `receipt/2` semantics are unchanged; this
  module only wraps it. Errors are cached too (a malformed run is deterministically
  refused).

  Cold-key fills are single-flight: concurrent callers of one key race an
  `:ets.insert_new/2` claim, exactly one computes, the rest spin on the stored
  value. A crashed or wedged claim holder costs at most one extra compute: on
  flight timeout a waiter takes over the stale claim (one bounded extension
  first if the holder is still alive), and the takeover race picks a single new
  owner. Because the receipt is deterministic, any recomputation is correct —
  the flight only exists to save the work, never to change the answer.
  """

  @table :ash_pplan_standing_receipt_cache
  @index :ash_pplan_standing_receipt_cache_lru_index
  @claims :ash_pplan_standing_receipt_cache_claims
  @memo :ash_pplan_standing_receipt_cache_leaf_memo
  @memo_cap 4096
  @run_memo :ash_pplan_standing_receipt_cache_run_memo
  @run_memo_cap 256
  @evict_lock :__ash_pplan_standing_receipt_cache_evict_lock__
  @flight_poll_ms 1
  @evict_lock_spin_tries 20_000

  @doc "Cache bound."
  def max_entries, do: @max

  @doc """
  `fun.()` on identity miss, cached result on hit. Returns
  `{:ok, %Receipt{}} | {:error, map()}` exactly as the wrapped call would.

  At most one concurrent caller per cold key runs `fun.()` under the common
  case (no crash/timeout); the rest block on the value.
  """
  @spec get_or_compute(map(), keyword(), (-> term())) :: term()
  def get_or_compute(run, opts, fun) do
    key = identity(run, opts)

    case lookup(key) do
      {:ok, value} ->
        value

      :miss ->
        ensure_tables()
        ref = make_ref()

        if :ets.insert_new(@claims, {key, {:computing, self(), ref}}) do
          compute_and_store(key, ref, fun)
        else
          await_flight(key, fun, flight_deadline())
        end
    end
  end

  defp compute_and_store(key, ref, fun) do
    try do
      value = fun.()
      insert(key, value)
      value
    after
      :ets.select_delete(@claims, [{{key, {:computing, self(), ref}}, [], [true]}])
    end
  end

  # Loser: spin on the stored value until the winner publishes. On timeout the
  # claim holder is inspected: alive holders get one bounded extension, then any
  # waiter (or a crashed holder's stale claim) is taken over — the stale claim is
  # deleted and a fresh claim race decides the one new flight owner. Losers that
  # lose the takeover race go back to spinning on the value, so a crashed or
  # wedged holder costs at most one extra compute, never N.
  defp await_flight(key, fun, deadline, extensions \\ 0) do
    case lookup(key) do
      {:ok, value} ->
        value

      :miss ->
        now = System.monotonic_time()

        cond do
          now < deadline ->
            Process.send_after(self(), :__cached_flight_poll__, @flight_poll_ms)

            receive do
              :__cached_flight_poll__ -> await_flight(key, fun, deadline, extensions)
            end

          true ->
            case :ets.lookup(@claims, key) do
              [{^key, {:computing, pid, ref}}] when is_pid(pid) and pid != self() ->
                if Process.alive?(pid) and extensions < 1 do
                  await_flight(key, fun, now + flight_deadline_offset(), extensions + 1)
                else
                  take_over(key, fun, {:computing, pid, ref})
                end

              [{^key, {:computing, pid, ref}}] ->
                take_over(key, fun, {:computing, pid, ref})

              _ ->
                take_over(key, fun, nil)
            end
        end
    end
  end

  defp take_over(key, fun, expected_claim) do
    if expected_claim do
      :ets.select_delete(@claims, [{{key, expected_claim}, [], [true]}])
    end

    ref = make_ref()

    if :ets.insert_new(@claims, {key, {:computing, self(), ref}}) do
      compute_and_store(key, ref, fun)
    else
      # another waiter took over; go back to waiting on their flight
      await_flight(key, fun, flight_deadline(), 0)
    end
  end

  defp flight_deadline,
    do: System.monotonic_time() + flight_deadline_offset()

  defp flight_deadline_offset,
    do: System.convert_time_unit(flight_timeout_ms(), :millisecond, :native)

  defp flight_timeout_ms,
    do: AshPPlan.Config.standing_flight_timeout_ms()

  @identity_tag "ash-pplan-standing-identity-v2"

  @doc """
  Deterministic evidence identity (Merkle-style, two-tier):

  1. Run-level memo: exact-`{run, opts}` term as the ETS key of a bounded memo
     table — one C-side hash+compare per call (no re-serialization) — returns a
     previously computed 64-byte identity digest for the identical inputs.
  2. On miss: Merkle combine — sha512 over a domain-tagged frame of the
     serialized non-event fields + `opts`, the event count, and one sha512 leaf
     per evidence event (leaf = sha512 of the event's `term_to_binary/2` with
     `[:deterministic]`, memoized per event term so append-only evidence
     ledgers do not re-hash unchanged events).

  Same invalidation semantics as hashing the whole `{run, opts}` term: any
  change to any field (including any single event) changes the identity, and
  equal terms produce equal identities (ETS keys compare by exact term
  equality; the leaf frame is injective over its fields). Output is a 64-byte
  digest.
  """
  @spec identity(map(), keyword()) :: binary()
  def identity(run, opts) do
    key = {run, opts}

    try do
      case :ets.lookup(@run_memo, key) do
        [{^key, digest, _stamp}] ->
          digest

        [] ->
          :miss
      end
    rescue
      ArgumentError ->
        ensure_tables()
        :miss
    end
    |> case do
      :miss ->
        digest = compute_identity(run, opts)
        run_memo_insert(key, digest)
        digest

      digest ->
        digest
    end
  end

  defp compute_identity(run, opts) do
    tag = @identity_tag

    case events_of(run) do
      :none ->
        # no (or non-list) :events field: whole-term hash, framed apart from the
        # leaf path so {rest+opts} and {rest+opts, events: []} never collide
        :crypto.hash(
          :sha512,
          [tag, <<0::8>>, :erlang.term_to_binary({run, opts}, [:deterministic])]
        )

      events ->
        rest = Map.delete(run, :events)
        rest_bin = :erlang.term_to_binary({rest, opts}, [:deterministic])

        case events do
          [] ->
            :crypto.hash(:sha512, [tag, <<1::8>>, <<0::64>>, rest_bin])

          _ ->
            leaves = Enum.map(events, &event_leaf/1)

            # rest_bin MUST stay in the frame: without it, two runs sharing
            # evidence but differing in any non-event field (run_id, head, opts)
            # collide on one cache slot — the eviction-storm court's finding.
            :crypto.hash(:sha512, [
              tag,
              <<1::8>>,
              <<length(events)::unsigned-64>>,
              rest_bin
              | leaves
            ])
        end
    end
  end

  defp events_of(run) when is_map(run) do
    case Map.get(run, :events) do
      events when is_list(events) -> events
      _ -> :none
    end
  end

  defp events_of(_), do: :none

  # Leaf: sha512 of the event's term_to_binary, memoized keyed by the event term
  # itself. ETS keys compare by exact term equality, so two semantically
  # different events can never alias one leaf (stronger than any id/projection
  # key, which would need a content re-verify on the hit path).
  defp event_leaf(event) do
    case :ets.lookup(@memo, event) do
      [{^event, digest, _stamp}] ->
        digest

      _other ->
        digest = :crypto.hash(:sha512, :erlang.term_to_binary(event, [:deterministic]))
        memo_insert(event, digest)
        digest
    end
  end

  # Bounded insert shared by the leaf memo and the run-level memo: avoids the
  # synchronous ensure_tables/0 round-trip on every cold insert, only creating
  # tables on ArgumentError if absent. Note: :set tables evict an arbitrary slot
  # via :ets.first/1 when over cap (bounded size, not strict FIFO/LRU).
  defp bounded_memo_insert(table, cap, key, digest) do
    try do
      :ets.insert(table, {key, digest, tick()})
    rescue
      ArgumentError ->
        ensure_tables()
        :ets.insert(table, {key, digest, tick()})
    end

    if :ets.info(table, :size) > cap do
      case :ets.first(table) do
        :"$end_of_table" -> :ok
        evict_key -> :ets.delete(table, evict_key)
      end
    end

    :ok
  end

  defp memo_insert(event, digest), do: bounded_memo_insert(@memo, @memo_cap, event, digest)

  defp run_memo_insert(key, digest),
    do: bounded_memo_insert(@run_memo, @run_memo_cap, key, digest)

  @doc "Drop every cached entry (and any in-flight claims)."
  def clear do
    ensure_tables()
    :ets.delete_all_objects(@table)
    :ets.delete_all_objects(@index)
    :ets.delete_all_objects(@claims)
    :ets.delete_all_objects(@memo)
    :ets.delete_all_objects(@run_memo)
    :ok
  end

  @doc "Number of cached entries."
  def size do
    case :ets.info(@table, :size) do
      n when is_integer(n) -> n
      _ -> 0
    end
  end

  defp ensure_tables do
    if :ets.whereis(@table) == :undefined do
      ensure_tables(3)
    else
      :ok
    end
  end

  defp ensure_tables(0), do: raise("standing receipt cache owner unavailable")

  defp ensure_tables(retries) do
    case ensure_owner() do
      owner when is_pid(owner) ->
        mref = Process.monitor(owner)
        ref = make_ref()
        send(owner, {:ensure_tables, self(), ref})

        receive do
          {^ref, :ok} ->
            Process.demonitor(mref, [:flush])
            :ok

          {:DOWN, ^mref, :process, ^owner, _reason} ->
            ensure_tables(retries - 1)
        after
          5_000 ->
            Process.demonitor(mref, [:flush])
            ensure_tables(retries - 1)
        end

      nil ->
        ensure_tables(retries - 1)
    end
  end

  # Named ETS tables must outlive the processes that first touch them (under
  # ExUnit every test is its own process; a table owned by a finished test dies
  # with it, and a later clear/lookup then hits a dead table). A dedicated
  # long-lived owner process owns all five tables; creation is synchronous via
  # a reply so no caller can observe a half-initialized table set.
  @owner_name :ash_pplan_standing_receipt_cache_owner

  defp ensure_owner do
    case Process.whereis(@owner_name) do
      nil ->
        # Intentionally unlinked: this process owns the five named ETS tables
        # and must survive abnormal exits of whichever caller spawned it.
        pid = spawn(fn -> owner_loop() end)

        try do
          Process.register(pid, @owner_name)
        rescue
          ArgumentError ->
            # Lost the race; kill our unlinked candidate and defer to the
            # registered owner. Table creation runs synchronously when
            # ensure_tables/1 sends {:ensure_tables, self(), ref}.
            Process.exit(pid, :kill)
        end

        Process.whereis(@owner_name)

      pid ->
        pid
    end
  end

  defp owner_loop do
    receive do
      {:ensure_tables, requester, ref} ->
        create_missing_tables()
        send(requester, {ref, :ok})
        owner_loop()
    end
  end

  defp create_missing_tables do
    if :ets.whereis(@table) == :undefined do
      :ets.new(@table, [:set, :named_table, :public, read_concurrency: true])
    end

    if :ets.whereis(@claims) == :undefined do
      :ets.new(@claims, [:set, :named_table, :public])
    end

    if :ets.whereis(@index) == :undefined do
      :ets.new(@index, [:ordered_set, :named_table, :public])
    end

    if :ets.whereis(@memo) == :undefined do
      :ets.new(@memo, [:set, :named_table, :public, read_concurrency: true])
    end

    if :ets.whereis(@run_memo) == :undefined do
      :ets.new(@run_memo, [:set, :named_table, :public, read_concurrency: true])
    end

    :ok
  end

  defp lookup(key) do
    ensure_tables()

    case :ets.lookup(@table, key) do
      [{^key, value, _old_tick}] ->
        # LRU touch: re-stamp in place without taking the eviction lock. Using
        # update_element/3 (never insert/2) ensures a racing evictor's deletion
        # cannot be resurrected and push the table over @max.
        new_tick = tick()

        if :ets.update_element(@table, key, {3, new_tick}) do
          index_delete_key(key)
          :ets.insert(@index, {{new_tick, key}})
        end

        {:ok, value}

      [] ->
        :miss
    end
  end

  defp insert(key, value) do
    ensure_tables()

    case :ets.lookup(@table, key) do
      [{^key, _, _}] ->
        # Existing key: update in place so we never resurrect an entry evicted
        # between lookup and write; fall back to the locked insert if evicted.
        new_tick = tick()

        if :ets.update_element(@table, key, [{2, value}, {3, new_tick}]) do
          index_delete_key(key)
          :ets.insert(@index, {{new_tick, key}})
        else
          insert_new_locked(key, value)
        end

      [] ->
        insert_new_locked(key, value)
    end

    :ok
  end

  defp insert_new_locked(key, value) do
    with_evict_lock(fn ->
      # Bounded under concurrency: the lock serializes every growing insert,
      # and the loop evicts until strictly under capacity before inserting,
      # so the table can never end an insert above the bound.
      new_tick = tick()

      if :ets.update_element(@table, key, [{2, value}, {3, new_tick}]) do
        index_delete_key(key)
        :ets.insert(@index, {{new_tick, key}})
      else
        evict_until_under_bound()
        :ets.insert(@index, {{new_tick, key}})
        :ets.insert(@table, {key, value, new_tick})
      end
    end)
  end

  # Evict least-recently-stamped entries (index order == tick order) until the
  # main table is strictly below capacity.
  defp evict_until_under_bound do
    if :ets.info(@table, :size) >= @max do
      evict_oldest()
      evict_until_under_bound()
    end

    :ok
  end

  defp evict_oldest do
    case :ets.first(@index) do
      :"$end_of_table" ->
        # Reconcile-back: a touch racing an evictor can resurrect a main entry
        # whose index stamp was already consumed. Such an orphan is still a real
        # cached entry, so if the table is at capacity with an empty index, purge
        # by scanning (the table is capped at #{@max}) instead of looping forever.
        case :ets.tab2list(@table) do
          [] ->
            :ok

          entries ->
            {key, _value, _tick} = Enum.min_by(entries, fn {_k, _v, t} -> t end)
            index_delete_key(key)
            :ets.delete(@table, key)
            :ok
        end

      {_tick, key} ->
        # Drop every index entry for the key (a racing touch may have left a
        # newer stamp) plus the main entry, whatever its current tick.
        index_delete_key(key)
        :ets.delete(@table, key)
        :ok
    end
  end

  defp index_delete_key(key) do
    :ets.match_delete(@index, {{:_, key}})
  end

  # The eviction lock serializes growing inserts so the LRU bound cannot be
  # bypassed by concurrent inserters (the old check-then-delete overshot: 16
  # concurrent inserts observed 441 entries against a 256 bound). The critical
  # section is short (one insert + the evictions it needs), so a bounded spin
  # with a steal-on-wedge fallback is sufficient — a stale lock holder costs
  # one stolen turn, never a hang.
  defp with_evict_lock(fun), do: with_evict_lock_after(0, fun)

  # Re-entry point that carries the backoff counter so contended spins make
  # progress (sleep after 64 tries, steal after @evict_lock_spin_tries).
  defp with_evict_lock_after(tries, fun) do
    if :ets.insert_new(@claims, {@evict_lock, self()}) do
      try do
        fun.()
      after
        :ets.delete_object(@claims, {@evict_lock, self()})
      end
    else
      case :ets.lookup(@claims, @evict_lock) do
        [{@evict_lock, pid}] when is_pid(pid) and pid == self() ->
          # Re-entrant call while already holding the lock: run directly
          # without releasing the outer frame's lock entry.
          fun.()

        [{@evict_lock, pid}] when is_pid(pid) ->
          if Process.alive?(pid) do
            evict_lock_backoff(fun, pid, tries)
          else
            steal_evict_lock(pid, fun)
          end

        _ ->
          with_evict_lock_after(tries + 1, fun)
      end
    end
  end

  defp steal_evict_lock(stale_pid, fun) do
    # CAS: delete only if stale_pid still owns the lock, then race insert_new
    # so concurrent stealers cannot both enter the critical section.
    :ets.select_delete(@claims, [{{@evict_lock, stale_pid}, [], [true]}])

    if :ets.insert_new(@claims, {@evict_lock, self()}) do
      try do
        fun.()
      after
        :ets.delete_object(@claims, {@evict_lock, self()})
      end
    else
      # Another waiter took over a fresh lock; wait with a fresh budget
      # rather than immediately stealing the new holder's lock.
      with_evict_lock_after(0, fun)
    end
  end

  defp evict_lock_backoff(fun, _stale_pid, tries) when tries < @evict_lock_spin_tries do
    # SLEEP-CLASS: POLL-STEP (bounded: steals the lock after the spin limit; observable = @evict_lock owner liveness)
    if tries > 64 do
      receive do
      after
        1 -> :ok
      end
    end

    with_evict_lock_after(tries + 1, fun)
  end

  defp evict_lock_backoff(fun, stale_pid, _tries) do
    # Wedged holder (alive but stuck): CAS-steal the lock and proceed.
    steal_evict_lock(stale_pid, fun)
  end

  defp tick, do: System.monotonic_time()
end
