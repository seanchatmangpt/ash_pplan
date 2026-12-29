defmodule AshPPlan.AtomSafetyTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.{FOND, Realization}
  alias AshPPlan.Airbus.Transpiler
  alias AshPPlan.Standing.Receipt

  @budget 50

  defp hostile(n, tag),
    do: for(i <- 1..n, do: "hostile_#{tag}_#{System.unique_integer([:positive])}_#{i}")

  test "Realization.fetch_op refuses unknown capabilities without minting atoms" do
    before = :erlang.system_info(:atom_count)

    for cap <- hostile(1_000, "cap") do
      assert {:error, {:unknown_capability, ^cap}} = Realization.fetch_op(cap)
    end

    assert :erlang.system_info(:atom_count) - before < @budget
  end

  test "Realization.fetch_op resolves a declared capability and types malformed ids" do
    assert {:ok, :file_write} = Realization.fetch_op("File.Write")
    assert {:error, {:malformed_capability, _}} = Realization.fetch_op("bad cap!")
    assert {:error, {:malformed_capability, _}} = Realization.fetch_op(String.duplicate("a", 500))
  end

  test "Realization.validate with hostile capability returns typed error, no atoms" do
    before = :erlang.system_info(:atom_count)

    for cap <- hostile(1_000, "val") do
      r = %Realization{
        capability: cap,
        provider: __MODULE__,
        binding: %{adapter: hd(Realization.adapters()), op: :file_write}
      }

      assert {:error, {:unknown_capability, ^cap}} = Realization.validate(r)
    end

    assert :erlang.system_info(:atom_count) - before < @budget
  end

  test "Receipt.new/validate/to_map treat hostile keys and values as data, minting no atoms" do
    before = :erlang.system_info(:atom_count)

    for {k, v} <- Enum.zip(hostile(1_000, "rk"), hostile(1_000, "rv")) do
      identity = %{"run_id" => v, "subject" => k, k => v}
      r = Receipt.new(%{k => v, "identity" => identity, v => %{k => v}})
      assert r.identity == identity
      assert r.authority == nil
      assert {:error, %{broken_term: "R_missing_authority"}} = Receipt.validate(r)
      assert Receipt.to_map(r)["identity"] == identity
      assert {:error, %{broken_term: "R_unknown_layer"}} = Receipt.layer_term(k)
    end

    assert :erlang.system_info(:atom_count) - before < @budget
  end

  test "Transpiler roundtrip over fresh per-iteration identifiers does not mint atoms" do
    before = :erlang.system_info(:atom_count)

    for [s, b, c, g] <- Enum.map(1..1_000, fn _ -> hostile(4, "tp") end) do
      {:ok, domain} =
        FOND.new(%{s => %{b => [b, c]}, b => %{c => [g]}, c => %{b => [g]}}, [g])

      assert :ok = Transpiler.verify_roundtrip!(domain, s, :strong)
    end

    assert :erlang.system_info(:atom_count) - before < @budget
  end
end

defmodule AshPPlan.BreakerTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Breaker

  @t0 1_700_000_000

  defp breaker(opts \\ []) do
    defaults = [
      breaker_id: "urn:uuid:breaker-test",
      policy: %{minor_units: 100, outbound_count: 10},
      r_max: 3,
      cool_down: 60
    ]

    spec =
      Supervisor.child_spec(
        {Breaker, Keyword.merge(defaults, opts)},
        id: {Breaker, System.unique_integer([:positive])}
      )

    start_supervised!(spec)
  end

  def probe_pass, do: :ok
  def probe_anomaly, do: {:error, %{reason: :remediation_not_effective}}
  def probe_raises, do: raise("probe found live fault")

  def probe_reentrant(now),
    do: Breaker.request_probe(self(), {__MODULE__, :probe_pass, []}, "nested", now: now)

  describe "closed state admission" do
    test "admits within ceilings (including exact ceiling), advances window, resets refusals" do
      b = breaker()

      assert {:ok,
              %{
                state: :closed,
                projected: %{minor_units: 60, outbound_count: 4},
                admitted_at: @t0
              }} =
               Breaker.admit(b, %{minor_units: 60, outbound_count: 4}, now: @t0)

      assert {:ok, %{projected: %{minor_units: 99, outbound_count: 10}, admitted_at: t1}} =
               Breaker.admit(b, %{minor_units: 39, outbound_count: 6}, now: @t0 + 1)

      assert t1 == @t0 + 1
      assert %{state: :closed, window: %{minor_units: 99, outbound_count: 10}} = Breaker.status(b)

      {:ok, _} = Breaker.report_refusal(b, now: @t0 + 2)
      {:ok, _} = Breaker.admit(b, %{minor_units: 1}, now: @t0 + 3)
      assert %{consecutive_refusals: 0, state: :closed} = Breaker.status(b)

      exact = breaker(policy: %{minor_units: 50})

      assert {:ok, %{projected: %{minor_units: 50}}} =
               Breaker.admit(exact, %{minor_units: 50}, now: @t0)

      assert %{state: :closed} = Breaker.status(exact)
    end
  end

  describe "trips (HWC-E008 / HWC-E015)" do
    test "ceiling breach trips atomically and refuses post-trip admits" do
      b = breaker()
      {:ok, _} = Breaker.admit(b, %{minor_units: 60}, now: @t0)

      assert {:error, err} = Breaker.admit(b, %{minor_units: 60}, now: @t0 + 1)

      assert %{
               reason: :blast_radius_ceiling_breach,
               refusal_code: "HWC-E008",
               dimension: :minor_units,
               projected: 120,
               ceiling: 100
             } = err

      assert %{
               prior_state: :closed,
               new_state: :open_tripped,
               reason: :ceiling_breach,
               refusal_code: "HWC-E008",
               actuations_halted: true,
               reset_requires_purpose_trust_cosig: true,
               tripped_at: tripped_at
             } = err.trip

      assert tripped_at == @t0 + 1

      assert %{
               state: :open_tripped,
               trip_receipt: %{reason: :ceiling_breach},
               tripped_at: ^tripped_at
             } =
               Breaker.status(b)

      assert {:error,
              %{
                reason: :breaker_open_tripped,
                refusal_code: "HWC-E008",
                trip: %{reason: :ceiling_breach}
              }} = Breaker.admit(b, %{minor_units: 1}, now: @t0 + 2)
    end

    test "r_max-th consecutive refusal trips with :refusal_spike" do
      b = breaker(r_max: 3)

      assert {:ok, %{state: :closed, consecutive_refusals: 1}} =
               Breaker.report_refusal(b, now: @t0)

      assert {:ok, %{state: :closed, consecutive_refusals: 2}} =
               Breaker.report_refusal(b, now: @t0 + 1)

      assert {:ok, r3} = Breaker.report_refusal(b, now: @t0 + 2)

      assert %{state: :open_tripped, trip: %{reason: :refusal_spike, refusal_code: "HWC-E008"}} =
               r3

      assert r3.trip.tripped_at == @t0 + 2

      assert %{state: :open_tripped, consecutive_refusals: 0} = Breaker.status(b)

      assert {:error, %{reason: :breaker_open_tripped, refusal_code: "HWC-E008"}} =
               Breaker.admit(b, %{minor_units: 1}, now: @t0 + 3)
    end

    test "clearance breach trips with HWC-E015 and halts domain" do
      b = breaker()

      assert {:ok, report} =
               Breaker.report_clearance_breach(b, %{leaked_triple: "compartment-internal"},
                 now: @t0
               )

      assert %{
               state: :open_tripped,
               trip: %{
                 reason: :clearance_breach,
                 refusal_code: "HWC-E015",
                 actuations_halted: true,
                 tripped_at: @t0
               }
             } = report

      assert {:error, %{reason: :breaker_open_tripped}} =
               Breaker.admit(b, %{minor_units: 1}, now: @t0 + 1)
    end
  end

  describe "reset and probe gate (HWC-E009)" do
    test "force_reset refuses from CLOSED and OPEN_TRIPPED without changing state" do
      b = breaker()

      assert {:error, %{reason: :breaker_not_tripped, refusal_code: "HWC-E009"}} =
               Breaker.force_reset(b)

      {:error, _} = Breaker.admit(b, %{minor_units: 1_000_000}, now: @t0)

      assert {:error,
              %{
                reason: :unauthorized_breaker_reset,
                refusal_code: "HWC-E009",
                breaker_state: :open_tripped,
                required: [:cool_down_elapsed, :remediation_proof, :probe_pass]
              }} = Breaker.force_reset(b)

      assert %{state: :open_tripped} = Breaker.status(b)

      assert {:error, %{reason: :breaker_open_tripped}} =
               Breaker.admit(b, %{minor_units: 1}, now: @t0 + 1)
    end

    test "refuses probe before cool-down elapses or with malformed remediation digest" do
      b = breaker(cool_down: 60)
      {:error, _} = Breaker.admit(b, %{minor_units: 101}, now: @t0)

      assert {:error,
              %{
                reason: :cool_down_not_elapsed,
                refusal_code: "HWC-E009",
                cool_down: 60,
                elapsed: 59
              }} = Breaker.request_probe(b, {__MODULE__, :probe_pass, []}, "d1", now: @t0 + 59)

      for bad_digest <- [nil, "", 42] do
        assert {:error, %{reason: :invalid_remediation_proof, refusal_code: "HWC-E009"}} =
                 Breaker.request_probe(b, {__MODULE__, :probe_pass, []}, bad_digest,
                   now: @t0 + 60
                 )
      end

      assert %{state: :open_tripped, tripped_at: @t0} = Breaker.status(b)

      assert {:error, %{reason: :breaker_open_tripped}} =
               Breaker.admit(b, %{minor_units: 1}, now: @t0 + 61)
    end

    test "failing or raising probe re-latches OPEN_TRIPPED and restarts cool-down" do
      b = breaker(cool_down: 10)
      {:error, _} = Breaker.admit(b, %{minor_units: 101}, now: @t0)

      assert {:error,
              %{
                reason: :probe_failed,
                refusal_code: "HWC-E008",
                probe_result: {:error, %{reason: :remediation_not_effective}}
              }} = Breaker.request_probe(b, {__MODULE__, :probe_anomaly, []}, "d1", now: @t0 + 10)

      assert %{
               state: :open_tripped,
               trip_receipt: %{reason: :probe_failed, prior_state: :half_open_probe},
               tripped_at: t_relatch
             } = Breaker.status(b)

      assert t_relatch == @t0 + 10

      assert {:error, %{reason: :cool_down_not_elapsed}} =
               Breaker.request_probe(b, {__MODULE__, :probe_pass, []}, "d2", now: @t0 + 15)

      b2 = breaker(cool_down: 0)
      {:error, _} = Breaker.admit(b2, %{minor_units: 101}, now: @t0)

      assert {:error, %{reason: :probe_failed, refusal_code: "HWC-E008"}} =
               Breaker.request_probe(b2, {__MODULE__, :probe_raises, []}, "d3", now: @t0)

      assert %{state: :open_tripped, trip_receipt: %{reason: :probe_failed}} = Breaker.status(b2)
    end

    test "passing probe restores CLOSED and zeroes window counters" do
      b = breaker(cool_down: 10)
      {:ok, _} = Breaker.admit(b, %{minor_units: 40, outbound_count: 5}, now: @t0)
      {:error, _} = Breaker.admit(b, %{minor_units: 101}, now: @t0 + 1)

      assert {:ok,
              %{
                prior_state: :half_open_probe,
                state: :closed,
                remediation_digest: "digest-ok",
                recovered_at: recovered_at
              }} =
               Breaker.request_probe(b, {__MODULE__, :probe_pass, []}, "digest-ok", now: @t0 + 11)

      assert recovered_at == @t0 + 11

      assert {:ok, %{projected: %{minor_units: 30, outbound_count: 2}}} =
               Breaker.admit(b, %{minor_units: 30, outbound_count: 2}, now: @t0 + 12)

      assert %{state: :closed, window: %{minor_units: 30, outbound_count: 2}} = Breaker.status(b)
    end

    test "half_open_probe refuses concurrent probe, admit, and force_reset and contains reentrant probe" do
      b = breaker(cool_down: 10)
      {:error, _} = Breaker.admit(b, %{minor_units: 101}, now: @t0)
      :sys.replace_state(b, fn state -> %{state | state: :half_open_probe} end)

      expected = %{
        reason: :breaker_probe_in_flight,
        refusal_code: "HWC-E008",
        breaker_state: :half_open_probe
      }

      assert {:error, ^expected} =
               Breaker.request_probe(b, {__MODULE__, :probe_pass, []}, "d-in-flight",
                 now: @t0 + 10
               )

      assert {:error, ^expected} = Breaker.admit(b, %{minor_units: 1}, now: @t0 + 10)
      assert {:error, ^expected} = Breaker.force_reset(b)
      assert %{state: :half_open_probe} = Breaker.status(b)

      b2 = breaker(cool_down: 0)
      {:error, _} = Breaker.admit(b2, %{minor_units: 101}, now: @t0)

      assert {:error,
              %{
                reason: :probe_failed,
                refusal_code: "HWC-E008",
                breaker_state: :open_tripped,
                probe_result: {:error, %{reason: :probe_threw, kind: :exit, value: exit_value}},
                trip: %{reason: :probe_failed, prior_state: :half_open_probe}
              }} =
               Breaker.request_probe(b2, {__MODULE__, :probe_reentrant, [@t0]}, "d-nested",
                 now: @t0
               )

      assert exit_value =~ "calling_self"
      assert %{state: :open_tripped, trip_receipt: %{reason: :probe_failed}} = Breaker.status(b2)
    end
  end

  describe "zero-float law (HWC-E011) and input admission" do
    test "refuses float costs, float ceiling at start, undeclared dims, negative/non-map costs, and missing now" do
      b = breaker()

      assert {:error,
              %{
                reason: :float_precision_refused,
                refusal_code: "HWC-E011",
                dimension: :minor_units,
                value: 12.5
              }} = Breaker.admit(b, %{minor_units: 12.5}, now: @t0)

      assert {:error, %{reason: :float_precision_refused, refusal_code: "HWC-E011"}} =
               Breaker.admit(b, %{outbound_count: 1.0}, now: @t0)

      assert {:error, %{reason: :float_precision_refused, refusal_code: "HWC-E011"}} =
               Breaker.start_link(policy: %{minor_units: 5.0}, cool_down: 0, r_max: 1)

      assert {:error, %{reason: :undeclared_dimension, dimension: :counterparty_count}} =
               Breaker.admit(b, %{counterparty_count: 3}, now: @t0)

      assert {:error, %{reason: :invalid_cost, dimension: :minor_units}} =
               Breaker.admit(b, %{minor_units: -5}, now: @t0)

      assert {:error, %{reason: :invalid_cost_map}} = Breaker.admit(b, "spend 5", now: @t0)

      assert {:error, %{reason: :missing_injected_now}} = Breaker.admit(b, %{minor_units: 1})
      assert {:error, %{reason: :missing_injected_now}} = Breaker.report_refusal(b)
      assert {:error, %{reason: :missing_injected_now}} = Breaker.report_clearance_breach(b, :x)

      assert {:error, %{reason: :missing_injected_now}} =
               Breaker.request_probe(b, {__MODULE__, :probe_pass, []}, "d")

      assert %{state: :closed, window: %{minor_units: 0, outbound_count: 0}} = Breaker.status(b)
    end
  end
end

defmodule AshPPlan.CgapBridgeTest do
  use ExUnit.Case, async: true

  alias AshPPlan.CgapBridge

  @zero32 <<0::256>>
  @origin32 :binary.copy(<<0xAB>>, 32)
  @parent32 :binary.copy(<<0xCD>>, 32)

  defp valid_root_p28 do
    %{
      license_magic: "P28S",
      version: 1,
      attestation_flags: 0x0001,
      safe_harbor_ceiling_cents: 5_000_000_000,
      origin_authority_digest: @origin32,
      upstream_receipt: @zero32
    }
  end

  describe "cgap-p28 wire codec, intrinsic validation, transpile, and header span" do
    test "round-trips 80-byte attestation, refuses bad sizes and all §5 violations with :spoliation" do
      att = valid_root_p28()
      assert {:ok, bytes} = CgapBridge.encode_p28_attestation(att)
      assert byte_size(bytes) == 80
      assert {:ok, ^att} = CgapBridge.decode_p28_attestation(bytes)
      assert :ok = CgapBridge.validate_p28_intrinsic(bytes)

      assert {:error, :spoliation} = CgapBridge.decode_p28_attestation(<<0::632>>)
      assert {:error, :spoliation} = CgapBridge.decode_p28_attestation(<<0::648>>)

      bad_cases = [
        %{att | license_magic: "NOPE"},
        %{att | version: 2},
        %{att | attestation_flags: 0x0000},
        %{att | attestation_flags: 0x0003},
        %{att | attestation_flags: 0x0009},
        %{att | upstream_receipt: @parent32},
        %{att | attestation_flags: 0x0002},
        %{att | safe_harbor_ceiling_cents: 5_000_000_001}
      ]

      for bad <- bad_cases do
        assert {:error, :spoliation} = CgapBridge.validate_p28_intrinsic(bad)
      end
    end

    test "transpile_p28/2, instrument_header_span/1, and validate_p28_full/2" do
      doc = "title: P28-SIL\n---\nbody"
      hash_fun = &binary_part(:crypto.hash(:sha512, &1), 0, 32)
      assert {:ok, "title: P28-SIL\n---\n" = span} = CgapBridge.instrument_header_span(doc)

      assert {:ok, "title: P28-SIL\r\n---\r\n"} =
               CgapBridge.instrument_header_span("title: P28-SIL\r\n---\r\nbody")

      assert :error = CgapBridge.instrument_header_span("no separator here\n")

      root = %{valid_root_p28() | origin_authority_digest: hash_fun.(span)}
      assert :ok = CgapBridge.validate_p28_full(root, instrument: doc, hash_fun: hash_fun)

      assert {:error, :spoliation} =
               CgapBridge.validate_p28_full(root, instrument: "other\n---\n", hash_fun: hash_fun)

      assert {:ok, child} = CgapBridge.transpile_p28(root, @parent32)
      assert child.attestation_flags == 0x0004
      assert child.upstream_receipt == @parent32
      assert :ok = CgapBridge.validate_p28_intrinsic(child)

      assert :ok =
               CgapBridge.validate_p28_full(child,
                 instrument: doc,
                 hash_fun: hash_fun,
                 expected_upstream_receipt: @parent32
               )

      assert {:error, :spoliation} =
               CgapBridge.validate_p28_full(child, expected_upstream_receipt: @origin32)
    end
  end

  describe "cgap-ocel2 projection, view DDL, tap row, and session oracle" do
    test "ocel2_ddl/0 names required tables, flat view, and no-wall-clock invariant" do
      ddl = CgapBridge.ocel2_ddl()

      for needle <- [
            "CREATE TABLE event_table",
            "CREATE TABLE object_table",
            "CREATE TABLE event_object_table",
            "CREATE VIEW ocel_flat",
            "JOIN event_object_table",
            "JOIN object_table",
            "NOT a wall clock"
          ] do
        assert ddl.full =~ needle
      end
    end

    test "round-trips 64-byte AoqEventRow and refuses non-zero reserved bytes" do
      row = %{ordinal: 7, state: 2, kind: 2, epoch: 1, budget: 1024, fingerprint: @origin32}
      assert {:ok, bin} = CgapBridge.encode_tap_row(row)
      assert byte_size(bin) == 64
      assert {:ok, ^row} = CgapBridge.decode_tap_row(bin)

      tampered = binary_part(bin, 0, 44) <> <<1>> <> binary_part(bin, 45, 19)
      assert {:error, :reserved_not_zero} = CgapBridge.decode_tap_row(tampered)
    end

    test "verify_session_transition/2 enforces the 4x5 Session::step oracle" do
      for {s, e, next} <- [
            {0, 0, 1},
            {1, 1, 2},
            {2, 2, 2},
            {2, 3, 2},
            {0, 4, 3},
            {1, 4, 3},
            {2, 4, 3}
          ] do
        assert {:ok, ^next} = CgapBridge.verify_session_transition(s, e)
      end

      assert {:error, :invalid_transition} = CgapBridge.verify_session_transition(3, 4)
      assert {:error, :invalid_transition} = CgapBridge.verify_session_transition(0, 2)
    end

    test "project_ocel2 verifies live digests, projects witnesses, and refuses invalid chains" do
      hash_fun = &binary_part(:crypto.hash(:sha512, &1), 0, 32)
      b0_raw = "sealed-block-0"
      h0 = :binary.copy(<<0x11>>, 32)
      r0_live = %{index: 0, hash: h0, block_digest: hash_fun.(b0_raw), prev_hash: @zero32}

      assert {:ok, %{events: [%{event_id: 0, activity: "receipt.append"}]}} =
               CgapBridge.project_ocel2([r0_live], valid_root_p28(), [%{lease_id: 1}],
                 blocks: [b0_raw],
                 hash_fun: hash_fun
               )

      assert {:error, :spoliation} =
               CgapBridge.project_ocel2([r0_live], valid_root_p28(), [%{lease_id: 1}],
                 blocks: ["tampered-block-0"],
                 hash_fun: hash_fun
               )

      b0 = :binary.copy(<<0xAA>>, 32)
      h1 = :binary.copy(<<0x22>>, 32)
      b1 = :binary.copy(<<0xBB>>, 32)

      receipts = [
        %{index: 0, hash: h0, block_digest: b0, prev_hash: @zero32},
        %{index: 1, hash: h1, block_digest: b1, prev_hash: h0}
      ]

      witnesses = [
        %{lease_id: 10, file: nil},
        %{lease_id: 11, file: %{dev: 42, ino: 99}}
      ]

      assert {:ok, %{events: events, objects: objects, e2o: e2o}} =
               CgapBridge.project_ocel2(receipts, valid_root_p28(), witnesses)

      assert Enum.map(events, & &1.event_id) == [0, 1]
      assert Enum.all?(events, &(&1.activity == "receipt.append"))

      assert Enum.map(objects, & &1.object_id) == [
               "block:aaaaaaaa",
               "block:bbbbbbbb",
               "file:42:99"
             ]

      assert Enum.map(e2o, & &1.qualifier) == ["committed_block", "committed_block", "witness"]

      r0 = hd(receipts)
      broken_r1 = %{index: 1, hash: @parent32, block_digest: b0, prev_hash: @zero32}

      assert {:error, :empty_chain} = CgapBridge.project_ocel2([], valid_root_p28(), [])

      assert {:error, :witness_count_mismatch} =
               CgapBridge.project_ocel2([r0], valid_root_p28(), [])

      assert {:error, :spoliation} =
               CgapBridge.project_ocel2([r0], %{valid_root_p28() | license_magic: "XXXX"}, [
                 %{lease_id: 1}
               ])

      assert {:error, :spoliation} =
               CgapBridge.project_ocel2([r0, broken_r1], valid_root_p28(), [
                 %{lease_id: 1},
                 %{lease_id: 2}
               ])
    end
  end

  describe "journal-export SMAL frames, sealed segments, and IPC1 window carrier" do
    test "window_len64/1, rows_carrier/1, and decode_u32_column/2" do
      assert CgapBridge.window_len64(0) == 8 + 120 + 0 + 0 + 8
      assert CgapBridge.window_len64(8) == 8 + 120 + 8 + 64 + 8
      assert CgapBridge.window_len64(64) == 8 + 120 + 64 + 64 + 8

      assert {:ok, 42} = CgapBridge.rows_carrier(<<0::832, 42::little-unsigned-64, 0::64>>)

      assert {:error, :rows_carrier_missing} =
               CgapBridge.rows_carrier(<<0::832, 0::little-unsigned-64, 0::64>>)

      assert {:error, :rows_carrier_missing} = CgapBridge.rows_carrier(<<0::80>>)

      body = <<10::little-unsigned-32, 20::little-unsigned-32, 30::little-unsigned-32>>
      assert {:ok, [10, 20, 30]} = CgapBridge.decode_u32_column(body, 3)
      assert {:error, {:body_layout, 12, 4}} = CgapBridge.decode_u32_column(body, 4)
    end

    test "encode_journal_frame/1 and parse_journal_frames/1 enforce fail-closed order" do
      f1 = %{seq_id: 1, ts: 1000, event_type: 1, table_id: 2, key: "k1", payload: "p1"}
      f2 = %{seq_id: 2, ts: 1001, event_type: 1, table_id: 2, key: "k2", payload: "p2"}
      bin = CgapBridge.encode_journal_frame(f1) <> CgapBridge.encode_journal_frame(f2)

      assert {:ok, [^f1, ^f2]} = CgapBridge.parse_journal_frames(bin)
      assert {:error, {:bad_magic, 0}} = CgapBridge.parse_journal_frames("NOPE" <> <<0::32>>)
      assert {:error, {:truncated_tail, 0, 3}} = CgapBridge.parse_journal_frames("SMA")

      tampered = binary_part(bin, 0, byte_size(bin) - 1) <> <<Bitwise.bxor(:binary.last(bin), 1)>>
      assert {:error, {:crc_mismatch, 1}} = CgapBridge.parse_journal_frames(tampered)

      bad_seq_bin =
        CgapBridge.encode_journal_frame(f1) <> CgapBridge.encode_journal_frame(%{f2 | seq_id: 5})

      assert {:error, {:seq_regression, 2, 5}} = CgapBridge.parse_journal_frames(bad_seq_bin)
    end

    test "read_sealed_segment/1 enforces .seal, .meta.json, sha512, and size caps" do
      tmp_dir = Path.join(System.tmp_dir!(), "cgap_bridge_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      seg_path = Path.join(tmp_dir, "0001.journal")
      f1 = %{seq_id: 1, ts: 1000, event_type: 1, table_id: 2, key: "k1", payload: "p1"}
      bin = CgapBridge.encode_journal_frame(f1)
      File.write!(seg_path, bin)

      assert {:error, :not_sealed} = CgapBridge.read_sealed_segment(seg_path)

      File.write!(seg_path <> ".seal", "")
      assert {:error, :missing_meta} = CgapBridge.read_sealed_segment(seg_path)

      wrong_hex = String.duplicate("ff", 64)
      File.write!(seg_path <> ".meta.json", Jason.encode!(%{"sha512" => wrong_hex}))
      assert {:error, {:manifest_mismatch, _, _}} = CgapBridge.read_sealed_segment(seg_path)

      # Red Witness: all-zero and uppercase sha512 manifest hex must fail closed
      File.write!(
        seg_path <> ".meta.json",
        Jason.encode!(%{"sha512" => String.duplicate("00", 64)})
      )

      assert {:error, :invalid_manifest_hex} = CgapBridge.read_sealed_segment(seg_path)

      actual_sha = :crypto.hash(:sha512, bin)
      valid_hex = Base.encode16(actual_sha, case: :lower)
      upper_hex = Base.encode16(actual_sha, case: :upper)
      File.write!(seg_path <> ".meta.json", Jason.encode!(%{"sha512" => upper_hex}))
      assert {:error, :invalid_manifest_hex} = CgapBridge.read_sealed_segment(seg_path)

      File.write!(seg_path <> ".meta.json", Jason.encode!(%{"sha512" => valid_hex}))

      assert {:ok, %{frames: [^f1], sha512: ^actual_sha}} =
               CgapBridge.read_sealed_segment(seg_path)

      # Oversize meta and sparse segment past 256 MiB cap
      File.write!(seg_path <> ".meta.json", String.duplicate(" ", 65_537))
      assert {:error, {:too_large, 65_536}} = CgapBridge.read_sealed_segment(seg_path)

      File.write!(seg_path <> ".meta.json", Jason.encode!(%{"sha512" => wrong_hex}))
      cap = 268_435_456
      {:ok, fd} = :file.open(seg_path, [:write, :raw, :binary])
      :ok = :file.pwrite(fd, cap, <<0>>)
      :ok = :file.close(fd)
      assert {:error, {:too_large, ^cap}} = CgapBridge.read_sealed_segment(seg_path)
    end
  end
end

defmodule AshPPlan.GraphLawBridgeTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.GraphLawBridge
  alias AshPPlan.Workflow.Model

  defp sample_workflow_model do
    {:ok, model} =
      Model.new(%{
        name: :board_briefing_saga,
        version: "1.0.0",
        goal: "verified_saga",
        tasks: [
          %{id: :observe, capability: "Repository.Observe", depends_on: []},
          %{id: :verify, capability: "Verification.Run", depends_on: [:observe]}
        ]
      })

    model
  end

  # Honest optional-dependency court: AshGraphLaw is not declared in mix.exs.
  test "fails closed with {:error, {:unsupported, :ash_graphlaw}} when AshGraphLaw is unloaded" do
    refute GraphLawBridge.available?()
    refute GraphLawBridge.available?(graphlaw_module: AshPPlan.NonExistentGraphLaw)

    assert {:error, {:unsupported, :ash_graphlaw}} = GraphLawBridge.capabilities()

    assert {:error, {:unsupported, :ash_graphlaw}} =
             GraphLawBridge.capabilities(graphlaw_module: AshPPlan.NonExistentGraphLaw)

    assert {:error, {:unsupported, :ash_graphlaw}} =
             GraphLawBridge.verify_workflow(sample_workflow_model())

    assert {:error, {:unsupported, :ash_graphlaw}} =
             GraphLawBridge.verify_standing(%{run_id: "r1", standing: "ALIVE"})

    assert {:error, {:unsupported, :ash_graphlaw}} =
             GraphLawBridge.verify_invariants("@prefix ex: <http://example.org/> .", [])
  end
end
