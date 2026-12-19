defmodule AshPPlan.Standing.ReceiptPortableProjectionTest do
  @moduledoc """
  Property/round-trip court for `AshPPlan.Standing.PortableProjection`
  (ash_pplan Standing vocabulary -> ggen portable receipt vocabulary,
  RFC-GPACK-001 §54-56). Real state assertions only; the sabotage twin is a
  mutation of the totality property, not a mock.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.Standing.PortableProjection
  alias AshPPlan.Standing.Receipt

  @hex40 String.duplicate("a", 40)
  @hex64 String.duplicate("b", 64)

  # ---- 1. golden projection fixture ---------------------------------------

  describe "golden projections" do
    test "direct counterparts project to themselves" do
      for s <- ~w(ALIVE PARTIAL_ALIVE BLOCKED BUILD_BROKEN UNSUPPORTED) do
        assert {:ok, ^s} = PortableProjection.project_standing(s)
      end
    end

    test "REFUSED(x) projects to REFUSED:x (ggen payload vocabulary)" do
      assert {:ok, "REFUSED:PATH_SAFETY"} =
               PortableProjection.project_standing("REFUSED:PATH_SAFETY")

      assert {:ok, "REFUSED:R7"} = PortableProjection.project_standing("REFUSED:R7")
    end

    test "golden full report for an anchored ALIVE receipt" do
      report =
        PortableProjection.projection_report("ALIVE", subject_sha: @hex64, base_sha: @hex64)

      assert report == %{
               ggen_schema: "https://ggen.dev/receipt/pack/v1",
               standing: {:ok, "ALIVE"},
               identity: %{subject_sha: @hex64, base_sha: @hex64, flags: []},
               dispositions: []
             }
    end
  end

  # ---- 2. explicit non-counterparts (never silently dropped) --------------

  describe "non-counterpart dispositions" do
    test "COMPENSATED / COMPENSATION_FAILED / UNKNOWN are dispositioned, not projected" do
      for {s, reason} <- [
            {"COMPENSATED", :compensated},
            {"COMPENSATION_FAILED", :compensation_failed},
            {"UNKNOWN", :unknown_standing}
          ] do
        assert {:no_ggen_counterpart, ^reason} = PortableProjection.project_standing(s)

        report = PortableProjection.projection_report(s)
        assert report.standing == nil

        assert [%{field: :standing, value: ^s, reason: ^reason}] = report.dispositions
      end
    end

    test "every standings/0 value is total: projected OR dispositioned, never dropped" do
      for s <- Receipt.standings() do
        case PortableProjection.project_standing(s) do
          {:ok, _projected} ->
            :ok

          {:no_ggen_counterpart, _reason} ->
            :ok

          {:error, %{broken_term: "refused_requires_ggen_payload"}} ->
            :ok

          other ->
            flunk("standing #{s} is not total (projected or dispositioned): #{inspect(other)}")
        end
      end
    end

    test "bare REFUSED is a typed refusal (ggen requires a payload), not a silent mapping" do
      assert {:error, %{broken_term: "refused_requires_ggen_payload"}} =
               PortableProjection.project_standing("REFUSED")
    end

    test "non-conforming REFUSED payload is refused, not rewritten" do
      assert {:error,
              %{broken_term: "refused_payload_not_ggen_conformant", payload: "bad-payload"}} =
               PortableProjection.project_standing("REFUSED:bad-payload")
    end
  end

  # ---- 3. identity anchors -------------------------------------------------

  describe "identity anchors" do
    test "64-hex anchors project clean with no flags" do
      assert {:ok, %{subject_sha: @hex64, base_sha: @hex64, flags: []}} =
               PortableProjection.project_identity(subject_sha: @hex64, base_sha: @hex64)
    end

    test "40-hex anchors (ExecutionReceipt convention) project UNCHANGED with a mismatch flag" do
      assert {:ok, identity} =
               PortableProjection.project_identity(subject_sha: @hex40, base_sha: @hex40)

      assert identity == %{
               subject_sha: @hex40,
               base_sha: @hex40,
               flags: [:sha_length_mismatch, :sha_length_mismatch]
             }

      assert {:ok, identity} = PortableProjection.project_identity(subject_sha: @hex40)
      assert identity == %{subject_sha: @hex40, base_sha: nil, flags: [:sha_length_mismatch]}
    end

    test "mixed 40/64 keeps each anchor's own value and flags only the 40" do
      assert {:ok, %{subject_sha: @hex40, base_sha: @hex64, flags: [:sha_length_mismatch]}} =
               PortableProjection.project_identity(%{subject_sha: @hex40, base_sha: @hex64})
    end

    test "absent anchors are honest absence" do
      assert {:ok, %{subject_sha: nil, base_sha: nil, flags: []}} =
               PortableProjection.project_identity([])
    end

    test "a present anchor that is neither 40- nor 64-hex is a typed refusal" do
      for bad <- ["", "xyz", String.upcase(@hex64), String.duplicate("a", 63)] do
        assert {:error, {:bad_identity, :subject_sha}} =
                 PortableProjection.project_identity(subject_sha: bad)
      end
    end

    test "real ExecutionReceipt hex enforcement is 40-hex (the mismatch is real, not hypothetical)" do
      receipt = %AshPPlan.ExecutionReceipt{
        plan_iri: "urn:x:p",
        run_id: "r1",
        status: :succeeded,
        started_at: DateTime.utc_now(),
        finished_at: DateTime.utc_now(),
        duration_us: 1,
        outcome_digest: @hex64
      }

      assert :ok = AshPPlan.ExecutionReceipt.validate_identity(%{receipt | subject_sha: @hex40})

      assert {:error, {:bad_identity, :subject_sha}} =
               AshPPlan.ExecutionReceipt.validate_identity(%{receipt | subject_sha: @hex64})
    end
  end

  # ---- 4. sabotage twin -----------------------------------------------------

  describe "sabotage twin (court fails on mutation)" do
    test "an invented standing value makes the report an error, not a silent pass" do
      report = PortableProjection.projection_report("OMNIPOTENT")

      assert {:error, {:unknown_standing, "OMNIPOTENT"}} = report.standing
      assert report.dispositions == []

      # Totality over the closed set does NOT admit the invented value.
      refute "OMNIPOTENT" in Receipt.standings()
    end

    test "a dropped disposition would fail the non-counterpart check" do
      # If the projection ever silently returned {:ok, _} for a
      # non-counterpart, this closed-set diff would catch it.
      projected =
        for s <- Receipt.standings(),
            match?({:ok, _}, PortableProjection.project_standing(s)),
            do: s

      assert MapSet.difference(
               MapSet.new(projected),
               MapSet.new(PortableProjection.direct_standings())
             ) ==
               MapSet.new([])
    end

    test "a truncated 40-hex anchor (classic sabotage) is detectable, not accepted as 64" do
      truncated = String.slice(@hex64, 0, 40)
      assert {:ok, identity} = PortableProjection.project_identity(subject_sha: truncated)
      assert identity == %{subject_sha: truncated, base_sha: nil, flags: [:sha_length_mismatch]}
    end
  end
end

Code.require_file("standing_fixtures.exs", __DIR__)

defmodule AshPPlan.Standing.CachedAdversarialTest do
  @moduledoc """
  Adversarial court for `AshPPlan.Standing.Cached` (receipt_cached/2).

  Attacks: identity poisoning (can two semantically different inputs share one
  cache key?), eviction storm, error-cache correctness, and monotonic-clock
  independence. Concurrent cold-fill lives in `CachedSingleFlightTest`, which
  asserts the strictly stronger single-flight bound. No sleeps; no mocks —
  the spy counts real `fun` invocations through the public `get_or_compute/3`.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Standing
  alias AshPPlan.Standing.Cached

  import AshPPlan.Standing.Fixtures

  @table :ash_pplan_standing_receipt_cache
  @index :ash_pplan_standing_receipt_cache_lru_index
  @claims :ash_pplan_standing_receipt_cache_claims
  @memo :ash_pplan_standing_receipt_cache_leaf_memo
  @run_memo :ash_pplan_standing_receipt_cache_run_memo
  @evict_lock :__ash_pplan_standing_receipt_cache_evict_lock__
  @owner_name :ash_pplan_standing_receipt_cache_owner
  @all_tables [@table, @index, @claims, @memo, @run_memo]

  setup do
    Cached.clear()
    :ok
  end

  # ---- attack 1: poisoned identity ----

  test "identity poisoning: conflicting atom/string keys, 1 vs 1.0, deep structs all hash apart" do
    # Every pair below differs semantically; if any two share an identity the
    # cache would serve one run's receipt for the other.
    variants = [
      atom_key: %{a: 1},
      string_key: %{"a" => 1},
      float_one: %{a: 1.0},
      int_one: %{b: 1},
      deep_struct: %{
        a: %AshPPlan.ProcessEvidence.Event{
          id: "x",
          activity: "task_succeeded",
          timestamp: ~U[2026-10-01 00:00:00Z],
          objects: [],
          attributes: %{},
          subject_id: "s"
        }
      },
      plain_map: %{a: %{id: "x", __struct__: AshPPlan.ProcessEvidence.Event}}
    ]

    idents =
      for {label, term} <- variants do
        {label, Cached.identity(term, [])}
      end

    assert length(Enum.uniq_by(idents, fn {_, id} -> id end)) == length(idents),
           "identity collision among semantically distinct inputs: #{inspect(idents)}"

    # Direct poison probe: identity still matches its documented spec frame
    # exactly (injectivity among these terms is what the uniq-identity
    # assertion above witnesses).
    for {label, term} <- variants do
      # spec frame: no :events list -> tagged whole-term sha512
      assert Cached.identity(term, []) ==
               :crypto.hash(
                 :sha512,
                 [
                   "ash-pplan-standing-identity-v2",
                   <<0::8>>,
                   :erlang.term_to_binary({term, []}, [:deterministic])
                 ]
               ),
             "identity drifted from its spec for #{label}"
    end

    # 1 vs 1.0 specifically: floats must never alias integers.
    refute Cached.identity(%{a: 1}, []) == Cached.identity(%{a: 1.0}, [])

    # the opts half of the {run, opts} frame: same run, different opts hash
    # apart (no slot sharing across replay commands), same {run, opts} is stable
    run = run()

    refute Cached.identity(run, opts()) == Cached.identity(run, []),
           "opts are outside the identity: receipts with different replay commands would alias"

    assert Cached.identity(run, opts()) == Cached.identity(run, opts())
  end

  test "identity poisoning at the API level: distinct real runs never share a cache slot" do
    {:ok, r4} = Standing.receipt_cached(run(4), opts())
    {:ok, r5} = Standing.receipt_cached(run(5), opts())
    refute r4 == r5

    # and the poisoned-looking variants (same head/base, different run_id) stay apart
    {:ok, other} = Standing.receipt_cached(run(4, "r2"), opts())
    refute r4 == other
  end

  test "leaf poisoning: same event id, different content never aliases; append-only extension moves identity" do
    base_run = run(4)
    ident_base = Cached.identity(base_run, opts())

    # same ids, one event's content differs -> different leaf -> different identity
    poisoned =
      update_in(base_run, [Access.key!(:events), Access.at(2), Access.key!(:activity)], fn _ ->
        "task_failed"
      end)

    refute Cached.identity(poisoned, opts()) == ident_base

    # reordering two events (same multiset of content) also moves the identity
    reordered = update_in(base_run, [Access.key!(:events)], &Enum.reverse/1)
    refute Cached.identity(reordered, opts()) == ident_base

    # append-only extension: prefix events unchanged, identity changes, and the
    # memoized leaves of the prefix stay correct (identity is stable per term)
    extended = put_in(base_run, [Access.key!(:events)], base_run.events ++ base_run.events)
    assert Cached.identity(extended, opts()) != ident_base
    assert Cached.identity(base_run, opts()) == ident_base
    assert Cached.identity(extended, opts()) == Cached.identity(extended, opts())
  end

  @doc """
  FINDING (admitted, documented): the cache key covers `{run, opts}` only — the
  computation `fun` is not part of the identity. Two *different* functions on the
  same `{run, opts}` share a slot. This is safe in production because
  `Standing.receipt_cached/2` always passes the one fixed `fun`
  (`Standing.receipt(run, opts)`); the court proves the boundary explicitly
  rather than letting it be silently rediscovered.
  """
  test "documented boundary: identity covers {run, opts}, not the closure" do
    run = run()
    {:ok, real} = Standing.receipt_cached(run, opts())

    # same {run, opts}, a DIFFERENT fun through the public get_or_compute/3:
    # served from cache, so the alien fun must NOT run.
    parent = self()

    alien = fn ->
      send(parent, :alien_ran)
      {:ok, :poisoned}
    end

    assert Cached.get_or_compute(run, opts(), alien) == {:ok, real}
    refute_received :alien_ran
  end

  # ---- attack 2: eviction storm ----

  @tag :slow
  test "eviction storm: 300 keys over a 256-entry cache evicts oldest, keeps newest, no crash" do
    max = Cached.max_entries()
    assert max == 256
    n = max + 44

    first_key =
      run()
      |> put_in([Access.key!(:run_id)], "storm-1")
      |> then(&Cached.identity(&1, opts()))

    for i <- 1..n do
      assert {:ok, _} =
               run()
               |> put_in([Access.key!(:run_id)], "storm-#{i}")
               |> Standing.receipt_cached(opts())
    end

    newest_key =
      run()
      |> put_in([Access.key!(:run_id)], "storm-#{n}")
      |> then(&Cached.identity(&1, opts()))

    assert Cached.size() == max
    assert [] = :ets.lookup(@table, first_key), "oldest entry survived the storm"

    assert [{^newest_key, {:ok, _}, _}] = :ets.lookup(@table, newest_key)

    # survivors are exactly the most recent `max` keys (LRU order held under load)
    survivor_ids =
      for i <- (n - max + 1)..n do
        run()
        |> put_in([Access.key!(:run_id)], "storm-#{i}")
        |> then(&Cached.identity(&1, opts()))
      end

    present =
      @table
      |> :ets.tab2list()
      |> MapSet.new(fn {k, _, _} -> k end)

    assert MapSet.subset?(MapSet.new(survivor_ids), present)

    # oldest one recomputes cleanly after eviction (no poisoned slot, no crash)
    assert {:ok, again} =
             run()
             |> put_in([Access.key!(:run_id)], "storm-1")
             |> Standing.receipt_cached(opts())

    assert %AshPPlan.Standing.Receipt{} = again
  end

  # ---- attack 3: error-cache correctness ----

  test "error-cache: a cached error never bleeds into a later valid run" do
    bad = run() |> Map.drop([:run_id])
    {:error, first_err} = Standing.receipt_cached(bad, opts())
    {:error, cached_err} = Standing.receipt_cached(bad, opts())
    assert first_err == cached_err

    # a VALID run with different events gets its own computed result,
    # not the cached error and not a corrupted value
    {:ok, good} = Standing.receipt_cached(run(5, "valid"), opts())
    assert %AshPPlan.Standing.Receipt{} = good
    refute good == first_err

    # the error slot is still the error, byte-identical
    {:error, still_err} = Standing.receipt_cached(bad, opts())
    assert still_err == first_err

    # and the error is deterministically the real refusal, not a cache artifact
    {:error, direct} = Standing.receipt(bad, opts())
    assert direct == first_err
  end

  # ---- attack 4: monotonic-clock independence ----

  test "monotonic-clock independence: hits depend on identity only, never on elapsed time" do
    run = run()
    {:ok, first} = Standing.receipt_cached(run, opts())

    # burn arbitrary monotonic time — advances the clock the LRU stamps with
    t0 = System.monotonic_time()

    _burn =
      Stream.repeatedly(fn -> System.monotonic_time() end)
      |> Stream.take(10_000)
      |> Enum.max()

    t1 = System.monotonic_time()
    assert t1 >= t0

    # no TTL anywhere in the module: the entry must still hit, byte-identical
    {:ok, second} = Standing.receipt_cached(run, opts())
    assert second == first

    # structural proof: identity is a pure function of {run, opts} — no clock input
    assert Cached.identity(run, opts()) == Cached.identity(run, opts())

    # the stored stamp is the only clock touch, and it orders eviction, not validity:
    # mutating no clock value, a lookup changes the value never, only the stamp.
    key = Cached.identity(run, opts())
    [{^key, value_before, stamp1}] = :ets.lookup(@table, key)
    {:ok, _} = Standing.receipt_cached(run, opts())
    [{^key, ^value_before, stamp2}] = :ets.lookup(@table, key)

    # stamps only move forward under touches (LRU order is well-defined)
    # and identity hashes carry no time-derived bytes (fixed length, deterministic)
    assert stamp2 >= stamp1
    assert byte_size(key) == 64
  end

  # ---- attack 5: empty-index eviction fallback ----

  test "evict_oldest fallback: full table with empty index evicts oldest orphan without looping" do
    max = Cached.max_entries()

    for i <- 1..max do
      assert {:ok, ^i} =
               Cached.get_or_compute(%{run_id: "orphan-#{i}"}, [], fn -> {:ok, i} end)
    end

    assert Cached.size() == max

    victim_key = Cached.identity(%{run_id: "orphan-1"}, [])

    min_tick =
      @table
      |> :ets.tab2list()
      |> Enum.map(fn {_k, _v, t} -> t end)
      |> Enum.min()

    # Give victim the strictly lowest tick and wipe @index to simulate orphans
    # whose index stamps were already consumed.
    assert :ets.update_element(@table, victim_key, {3, min_tick - 1})
    :ets.delete_all_objects(@index)
    assert :ets.info(@index, :size) == 0

    new_run = %{run_id: "orphan-new"}
    new_key = Cached.identity(new_run, [])
    assert {:ok, :new} = Cached.get_or_compute(new_run, [], fn -> {:ok, :new} end)

    assert Cached.size() == max
    assert [] = :ets.lookup(@table, victim_key)
    assert [{^new_key, {:ok, :new}, _}] = :ets.lookup(@table, new_key)
    assert [{{_, ^new_key}}] = :ets.match_object(@index, {{:_, new_key}})
  end

  # ---- attack 6: stale eviction-lock steal contention ----

  test "steal_evict_lock CAS: concurrent waiters reclaim a dead holder lock without exceeding max_entries" do
    max = Cached.max_entries()

    for i <- 1..max do
      assert {:ok, ^i} =
               Cached.get_or_compute(%{run_id: "steal-base-#{i}"}, [], fn -> {:ok, i} end)
    end

    assert Cached.size() == max

    {dead_pid, mref} = spawn_monitor(fn -> :ok end)
    assert_receive {:DOWN, ^mref, :process, ^dead_pid, :normal}
    refute Process.alive?(dead_pid)

    assert :ets.insert(@claims, {@evict_lock, dead_pid})

    parent = self()
    contenders = 16

    tasks =
      for i <- 1..contenders do
        Task.async(fn ->
          send(parent, {:ready, self()})

          receive do
            :go ->
              Cached.get_or_compute(%{run_id: "steal-#{i}"}, [], fn -> {:ok, {:new, i}} end)
          end
        end)
      end

    for %{pid: pid} <- tasks do
      assert_receive {:ready, ^pid}
    end

    for %{pid: pid} <- tasks do
      send(pid, :go)
    end

    results =
      for task <- tasks do
        assert Cached.size() <= max
        Task.await(task, 5_000)
      end

    assert results == for(i <- 1..contenders, do: {:ok, {:new, i}})
    assert Cached.size() <= max
    assert Cached.size() == max
    assert [] = :ets.lookup(@claims, @evict_lock)
  end

  # ---- attack 7: absent tables & ensure_tables idempotency ----

  test "size/0 returns 0 without crashing or recreating tables when tables are absent" do
    owner = Process.whereis(@owner_name)
    assert is_pid(owner)
    mref = Process.monitor(owner)
    Process.exit(owner, :kill)
    assert_receive {:DOWN, ^mref, :process, ^owner, :killed}

    for table <- @all_tables do
      assert :ets.whereis(table) == :undefined
    end

    assert Cached.size() == 0
    assert :ets.whereis(@table) == :undefined
    assert Process.whereis(@owner_name) == nil
  end

  test "ensure_tables is idempotent across repeated calls and recovers cleanly after owner loss" do
    owner1 = Process.whereis(@owner_name)
    assert is_pid(owner1)

    tids1 = Map.new(@all_tables, &{&1, :ets.whereis(&1)})
    assert Enum.all?(tids1, fn {_name, tid} -> tid != :undefined end)

    sample = %{run_id: "ensure-idempotent-1"}
    second = %{run_id: "ensure-idempotent-2"}
    assert {:ok, :kept} = Cached.get_or_compute(sample, [], fn -> {:ok, :kept} end)

    # Repeated public calls invoke ensure_tables/0 on both hit and miss paths.
    assert {:ok, :kept} =
             Cached.get_or_compute(sample, [], fn -> flunk("expected cache hit") end)

    assert {:ok, :second} = Cached.get_or_compute(second, [], fn -> {:ok, :second} end)

    assert Process.whereis(@owner_name) == owner1
    assert Map.new(@all_tables, &{&1, :ets.whereis(&1)}) == tids1
    assert Cached.size() == 2

    # clear/0 also calls ensure_tables/0 without replacing the owner or tables.
    assert :ok = Cached.clear()
    assert Process.whereis(@owner_name) == owner1
    assert Map.new(@all_tables, &{&1, :ets.whereis(&1)}) == tids1
    assert Cached.size() == 0

    # After owner death, ensure_tables/0 recreates all tables once and stays stable.
    mref = Process.monitor(owner1)
    Process.exit(owner1, :kill)
    assert_receive {:DOWN, ^mref, :process, ^owner1, :killed}

    recovered = %{run_id: "ensure-recovered"}
    assert {:ok, :recovered} = Cached.get_or_compute(recovered, [], fn -> {:ok, :recovered} end)

    owner2 = Process.whereis(@owner_name)
    assert is_pid(owner2)
    assert owner2 != owner1

    tids2 = Map.new(@all_tables, &{&1, :ets.whereis(&1)})
    assert Enum.all?(tids2, fn {_name, tid} -> tid != :undefined end)

    assert {:ok, :recovered} =
             Cached.get_or_compute(recovered, [], fn ->
               flunk("expected recovered cache hit")
             end)

    assert Process.whereis(@owner_name) == owner2
    assert Map.new(@all_tables, &{&1, :ets.whereis(&1)}) == tids2
    assert Cached.size() == 1
  end
end

defmodule AshPPlan.Standing.SemanticRealityCourtTest do
  @moduledoc """
  Pins the README's standing semantics to real behavior (Chicago: real runs,
  real receipts, no mocks):

    * the three-layer verdict (`AshPPlan.Standing.verdict/3`),
    * the five required receipt fields (identity/authority/consequence/replay/standing),
    * the 9-value standing vocabulary including ALIVE/BLOCKED/COMPENSATED,
    * `AshPPlan.Standing.Receipt.validate/1` typed broken terms.

  Anti-vacuity: a receipt missing every required field yields a validate/1 error
  naming each missing field (one field at a time, since validate names the first
  failing field in ontology order), and ALIVE is admitted only with all five
  fields present — never vacuously.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Standing
  alias AshPPlan.Standing.Receipt

  Code.require_file("standing_fixtures.exs", __DIR__)

  # ---- three-layer verdict ----

  describe "Standing.verdict/3" do
    test "all three layers ok is :alive" do
      assert Standing.verdict(:ok, :ok, :ok) == :alive
    end

    test "each broken layer is named, in layer order" do
      layers = Standing.layers()
      assert layers == [:plan_correct, :execution_correct, :observed_consequence_correct]

      for layer <- layers do
        args =
          Enum.map(layers, fn l -> if l == layer, do: {:error, :x}, else: :ok end)

        assert apply(&Standing.verdict/3, args) == {:lost, [layer]}
      end
    end

    test "multiple broken layers are reported together in layer order" do
      assert Standing.verdict({:error, :a}, :ok, {:error, :c}) ==
               {:lost,
                [
                  :plan_correct,
                  :observed_consequence_correct
                ]}

      assert Standing.verdict({:error, :a}, {:error, :b}, {:error, :c}) ==
               {:lost,
                [
                  :plan_correct,
                  :execution_correct,
                  :observed_consequence_correct
                ]}
    end

    test "non-:ok values count as broken, not just {:error, _}" do
      assert Standing.verdict(nil, :ok, :ok) == {:lost, [:plan_correct]}
      assert Standing.verdict(:ok, false, :ok) == {:lost, [:execution_correct]}
    end
  end

  # ---- five required fields ----

  describe "Receipt five required fields" do
    test "field list is exactly identity/authority/consequence/replay/standing in ontology order" do
      assert Receipt.fields() == ["identity", "authority", "consequence", "replay", "standing"]
    end

    test "a receipt missing every required field yields an error naming each field" do
      # validate/1 names the FIRST failing field in ontology order, so the
      # anti-vacuity check drops exactly one field at a time and requires the
      # error to name that field's broken term.
      broken_terms = %{
        "identity" => "R_missing_identity",
        "authority" => "R_missing_authority",
        "consequence" => "R_missing_consequence",
        "replay" => "R_missing_replay",
        "standing" => "R_missing_standing"
      }

      for field <- Receipt.fields() do
        receipt =
          struct(Receipt, Enum.map(Receipt.fields(), &{String.to_atom(&1), complete_field(&1)}))
          |> struct(Enum.map([field], fn f -> {String.to_atom(f), nil} end))

        assert %Receipt{} = receipt
        assert {:error, %{broken_term: term, field: ^field}} = Receipt.validate(receipt)
        assert term == Map.fetch!(broken_terms, field)
      end

      # And the fully empty receipt (every field nil) fails too, starting at identity.
      assert {:error, %{broken_term: "R_missing_identity", field: "identity"}} =
               Receipt.validate(%Receipt{})
    end

    test "present fields with empty required keys are not vacuously valid" do
      # identity present but without run_id/subject
      r =
        Receipt.new(%{
          identity: %{},
          authority: authority(),
          consequence: consequence(),
          replay: replay(),
          standing: standing("ALIVE")
        })

      assert {:error,
              %{
                broken_term: "R_missing_identity",
                field: "identity",
                reason: {:missing_keys, missing_keys}
              }} =
               Receipt.validate(r)

      assert Enum.sort(missing_keys) == ["run_id", "subject"]

      # replay with no command (identity complete so validate reaches replay)
      r2 = %{valid_receipt([]) | replay: %{commands: [], ledger_digest: "d"}}

      assert {:error, %{broken_term: "R_missing_replay", reason: :no_replay_command}} =
               Receipt.validate(r2)
    end

    test "a non-map field is refused, not coerced" do
      r = %Receipt{
        identity: "not-a-map",
        authority: authority(),
        consequence: consequence(),
        replay: replay(),
        standing: standing("ALIVE")
      }

      assert {:error, %{broken_term: "R_missing_identity", reason: {:not_a_map, "identity"}}} =
               Receipt.validate(r)
    end
  end

  # ---- 9-value standings vocabulary ----

  describe "standings ladder vocabulary" do
    test "exactly nine standings, including ALIVE, BLOCKED and COMPENSATED" do
      standings = Receipt.standings()
      assert length(standings) == 9

      for s <- ["ALIVE", "BLOCKED", "COMPENSATED"] do
        assert s in standings
      end

      assert Enum.sort(standings) ==
               Enum.sort([
                 "ALIVE",
                 "BLOCKED",
                 "BUILD_BROKEN",
                 "COMPENSATED",
                 "COMPENSATION_FAILED",
                 "PARTIAL_ALIVE",
                 "REFUSED",
                 "UNKNOWN",
                 "UNSUPPORTED"
               ])
    end

    test "each of the nine standings validates as a receipt standing value" do
      for s <- Receipt.standings() do
        r = valid_receipt(standing: standing(s))
        assert Receipt.validate(r) == :ok, "standing #{s} should validate"
      end
    end

    test "an unknown standing value is refused as unknown_standing" do
      r = valid_receipt(standing: standing("FUTURE_STATE"))

      assert {:error,
              %{broken_term: "R_missing_standing", reason: {:unknown_standing, "FUTURE_STATE"}}} =
               Receipt.validate(r)
    end

    test "REFUSED with a parenthesized layer list is an admissible standing value" do
      r = valid_receipt(standing: standing("REFUSED(plan_correct)"))
      assert Receipt.validate(r) == :ok
    end
  end

  # ---- typed broken terms ----

  describe "Receipt.validate/1 typed broken terms" do
    test "DO ceiling is refused as R_missing_authority (do_ceiling_unleased)" do
      r = valid_receipt(authority: %{actor: "a", ceiling: "DO", grant: "WRITE"})

      assert {:error,
              %{
                broken_term: "R_missing_authority",
                field: "authority",
                reason: {:do_ceiling_unleased, "DO"}
              }} = Receipt.validate(r)
    end

    test "safe ceilings CONSTRUCT/OBSERVE/SELECT validate; unknown ceiling refused" do
      for ceiling <- Receipt.safe_ceilings() do
        assert Receipt.validate(
                 valid_receipt(authority: %{actor: "a", ceiling: ceiling, grant: "NONE"})
               ) == :ok
      end

      assert {:error, %{reason: {:unknown_ceiling, "READ_WRITE"}}} =
               Receipt.validate(
                 valid_receipt(authority: %{actor: "a", ceiling: "READ_WRITE", grant: "NONE"})
               )
    end

    test "layer_term maps the three layers to their ontology terms and refuses unknown layers" do
      assert Receipt.layer_term(:plan_correct) == "mu_on_O"
      assert Receipt.layer_term(:execution_correct) == "mu_unlawful"
      assert Receipt.layer_term(:observed_consequence_correct) == "R_missing_consequence"
      assert {:error, %{broken_term: "R_unknown_layer"}} = Receipt.layer_term(:vibes)
      assert {:error, %{broken_term: "R_unknown_layer"}} = Receipt.layer_term("no-such-layer")
    end
  end

  # ---- real end-to-end: Standing.receipt/2 over a real evidenced run ----

  describe "Standing.receipt/2 end to end" do
    test "an evidenced alive run yields a validating five-field ALIVE receipt" do
      run = AshPPlan.Standing.Fixtures.run(3, "src-alive")

      assert Standing.standing(run) == :alive

      assert {:ok, receipt} = Standing.receipt(run, AshPPlan.Standing.Fixtures.opts())
      assert %Receipt{} = receipt

      for field <- Receipt.fields() do
        assert Map.fetch!(receipt, String.to_atom(field)) != nil, "field #{field} must be present"
      end

      assert Receipt.validate(receipt) == :ok
      assert receipt.standing.value == "ALIVE"
      assert receipt.standing.derived_from =~ "ledger"
      assert receipt.identity.run_id == "src-alive"
      assert receipt.identity.subject == "subject-1"
      assert receipt.authority.ceiling == "CONSTRUCT"
      assert receipt.replay.ledger_digest
      assert receipt.replay.commands != []
    end

    test "a run with a broken layer is REFUSED with the layer's typed broken term" do
      # Break layer 3: a named consequence check observes false over real post-state.
      run =
        AshPPlan.Standing.Fixtures.run(3, "src-lost")
        |> Map.put(:consequence, chain_complete: false)

      assert {:lost, [:observed_consequence_correct]} = Standing.standing(run)

      assert {:ok, receipt} = Standing.receipt(run, AshPPlan.Standing.Fixtures.opts())
      assert receipt.standing.value == "REFUSED(observed_consequence_correct)"
      assert receipt.standing.broken_term == "R_missing_consequence"

      assert {:error, %{broken_term: "R_missing_standing"}} =
               Receipt.validate(%{receipt | standing: nil})
    end

    test "ALIVE requires all five fields: dropping any one field breaks the receipt" do
      run = AshPPlan.Standing.Fixtures.run(2, "src-five")
      {:ok, receipt} = Standing.receipt(run, AshPPlan.Standing.Fixtures.opts())

      for field <- Receipt.fields() do
        stripped = Map.put(receipt, String.to_atom(field), nil)
        assert {:error, %{broken_term: term, field: ^field}} = Receipt.validate(stripped)
        assert term == "R_missing_#{field}"

        # The unstripped receipt is :ok — so the failure above is caused by the
        # missing field alone, never vacuously true.
        assert Receipt.validate(receipt) == :ok
      end
    end
  end

  # ---- helpers ----

  defp authority, do: %{actor: "ash_pplan", ceiling: "CONSTRUCT", grant: "NONE"}

  defp consequence, do: %{commits: [], files_changed: [], remote_effects: ["checks=all"]}

  defp replay,
    do: %{commands: [%{cmd: "mix test", cwd: File.cwd!(), exit: 0}], ledger_digest: "digest-1"}

  defp standing(value), do: %{value: value, derived_from: "court test"}

  defp complete_field("identity"),
    do: %{run_id: "r1", subject: "s1", repo: "ash_pplan", subject_sha: String.duplicate("a", 40)}

  defp complete_field("authority"), do: authority()
  defp complete_field("consequence"), do: consequence()
  defp complete_field("replay"), do: replay()
  defp complete_field("standing"), do: standing("ALIVE")

  defp valid_receipt(overrides) do
    base = %{
      identity: complete_field("identity"),
      authority: authority(),
      consequence: consequence(),
      replay: replay(),
      standing: standing("ALIVE")
    }

    Receipt.new(Map.merge(base, Map.new(overrides)))
  end
end
