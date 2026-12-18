defmodule AshPPlan.Cron.ScheduleTest do
  @moduledoc """
  Court for `AshPPlan.Cron.Schedule.register/2` (WA-L4 capstone;
  RFC-CRON-0001 §3-§6 unified registration gate). Chicago-style: the real
  `AshPPlan.Cron.Projector`, `AshPPlan.Cron.FondPolicy` (+ the real
  StateMachine/FOND fixpoints behind it), `AshPPlan.Cron.Exclusion`, the
  Lease declared constants read through FondPolicy, and the injectable
  `AshPPlan.Digest` seam are the collaborators — no doubles anywhere, no
  wall clock (all time injected through opts), no processes. Red witnesses
  drive crafted-bad schedules through the same public `register/2` the
  positives use (anti-vacuity). Refusal shapes, tick values, and digest
  expressions are pinned BY HAND from RFC-CRON-0001 §3/§6 and the siblings'
  pinned laws — the expected values are re-derived in the court from the
  law's own seams, never from the module under test.
  """

  use ExUnit.Case, async: true

  doctest AshPPlan.Cron.Schedule

  alias AshPPlan.Cron.Exclusion
  alias AshPPlan.Cron.FondPolicy
  alias AshPPlan.Cron.Projector
  alias AshPPlan.Cron.Schedule
  alias AshPPlan.Digest

  # Hand-pinned from the Projector's pinned America/Los_Angeles law:
  # Monday 2026-01-05 14:00 UTC (06:00 PST) anchor, weekly Mondays, COUNT=4,
  # injected now at the second tick, horizon at the fourth. All exact
  # integers, all inside the pinned 2026-2029 transition table.
  @anchor 1_767_621_600
  @now 1_768_226_400
  @next_tick 1_768_831_200
  @horizon 1_769_436_000
  @first_ticks [@now, @next_tick]

  @base_schedule %{
    rrule: "FREQ=WEEKLY;BYDAY=MO;COUNT=4",
    start_utc_sec: @anchor,
    tz: "America/Los_Angeles",
    dst_policy: :skip_gap,
    recovery_policy: :skip_missed_emit_receipt,
    k_max: 0,
    exclusions: [],
    cool_down_sec: 300,
    trust_co_sig_verified: false
  }

  # Every red witness and positive leg goes through the same public
  # register/2 with the same injected opts; overrides replace per test.
  defp register(schedule, overrides \\ []) do
    [now: @now, horizon_sec: @horizon]
    |> Keyword.merge(overrides)
    |> then(&Schedule.register(schedule, &1))
  end

  # The canonical content digest expression, pinned by the repo's Digest
  # seam (the same idiom Lease uses for receipt digests): the expected
  # value is derived from the seam + term_to_binary, never from Schedule.
  defp digest(term), do: Digest.hex(Digest.hash(:erlang.term_to_binary(term)))

  # -- positive legs -----------------------------------------------------------

  describe "positive: a valid schedule registers with all four proofs" do
    test "every registration field is pinned and all four proof digests seal the sibling ok terms" do
      assert {:ok, reg} = register(@base_schedule)

      assert reg.schedule_id == digest(@base_schedule)
      assert reg.rrule == "FREQ=WEEKLY;BYDAY=MO;COUNT=4"
      assert reg.dst_policy == :skip_gap
      assert reg.recovery_policy == :skip_missed_emit_receipt
      assert reg.k_max == 0
      assert reg.exclusion_count == 0
      assert reg.first_ticks == @first_ticks
      assert reg.registered_at == @now

      assert reg.proofs |> Map.keys() |> Enum.sort() == [:dst, :exclusion, :recovery, :rrule]

      for {_capability, proof} <- reg.proofs do
        assert is_binary(proof)
        assert byte_size(proof) == 128
        assert Regex.match?(~r/^[0-9a-f]{128}$/, proof)
      end

      # Each proof digest is the canonical content digest of the exact ok
      # term the named sibling returned (recomputed here through the sibling
      # seams, not through Schedule):
      assert {:ok, rule} = Projector.parse_rrule(@base_schedule.rrule)
      assert reg.proofs.rrule == digest(rule)

      assert {:ok, ticks} = Projector.next_ticks(@base_schedule, @now, horizon_sec: @horizon)
      assert Enum.take(ticks, 2) == @first_ticks
      assert reg.proofs.dst == digest(ticks)

      assert {:ok, fond_proof} = FondPolicy.validate_schedule_policies(@base_schedule)
      assert reg.proofs.recovery == digest(fond_proof)

      assert {:ok, split} = Exclusion.admissible(@first_ticks, [])
      assert reg.proofs.exclusion == digest(split)
    end

    test "the content schedule_id is deterministic across injected nows" do
      assert {:ok, r1} = register(@base_schedule)
      assert {:ok, r2} = register(@base_schedule, now: @now + 3600)

      assert r1.schedule_id == r2.schedule_id
      assert r1.schedule_id == digest(@base_schedule)
      assert r1.registered_at == @now
      assert r2.registered_at == @now + 3600
    end

    test "an explicit opts[:schedule_id] overrides the content digest" do
      assert {:ok, reg} = register(@base_schedule, schedule_id: "explicit-id")
      assert reg.schedule_id == "explicit-id"
    end

    test "an excluded probe tick registers lawfully and seals the dominance split" do
      span = {@now, @now}
      schedule = %{@base_schedule | exclusions: [span]}

      assert {:ok, reg} = register(schedule)
      assert reg.exclusion_count == 1

      assert {:ok, split} = Exclusion.admissible(@first_ticks, [span])
      assert [%Exclusion{tick: @now, span: ^span, reason: :span}] = split.excluded
      assert split.admissible == [@next_tick]
      assert reg.proofs.exclusion == digest(split)
    end
  end

  # -- red witnesses -----------------------------------------------------------

  describe "red witnesses through register/2 (RFC-CRON-0001 §11 fail-closed)" do
    test "red: a malformed RRULE refuses CRON-E006 before any expansion" do
      assert {:error, refusal} = register(%{@base_schedule | rrule: "NOT_A_RULE"})

      assert refusal.code == "CRON-E006"
      assert refusal.reason == :refuse_invalid_or_unbounded_rrule
      assert refusal.detail == %{malformed_rrule_part: "NOT_A_RULE"}
    end

    test "red: a float horizon refuses CRON-E013 (exact-integer law, Projector shape)" do
      assert {:error, refusal} = register(@base_schedule, horizon_sec: 2.5)

      assert refusal == %{
               code: "CRON-E013",
               reason: :refuse_precision_or_duration_violation,
               detail: %{field: :horizon_sec, value: 2.5}
             }
    end

    test "red: an unknown dst_policy refuses CRON-E010 through the pre-flight expansion" do
      assert {:error, refusal} = register(%{@base_schedule | dst_policy: :always_fire})

      assert refusal == %{
               code: "CRON-E010",
               reason: :refuse_dst_ambiguity_unhandled,
               detail: %{kind: :invalid_dst_policy, policy: :always_fire}
             }
    end

    test "red: an absent dst_policy refuses the declared-presence law (CRON-E010)" do
      assert {:error, refusal} = register(Map.delete(@base_schedule, :dst_policy))

      assert refusal == %{
               code: "CRON-E010",
               reason: :missing_dst_policy,
               detail: %{field: :dst_policy, missing: true}
             }
    end

    test "red: a k_max inconsistent with Lease's declared constant refuses CRON-E011 unchanged" do
      assert {:error, refusal} = register(%{@base_schedule | k_max: 1})

      assert refusal == %{
               reason: :invalid_k_max,
               wire_code: "CRON-E011",
               policy: :skip_missed_emit_receipt,
               declared_k_max: 0,
               got_k_max: 1
             }
    end

    test "red: a float exclusion span refuses through Exclusion unchanged (CRON-E007 surface)" do
      assert {:error, refusal} = register(%{@base_schedule | exclusions: [{1.5, 9.5}]})

      assert refusal == %{
               reason: :invalid_exclusion_span,
               span: {1.5, 9.5},
               detail: :non_integer_bounds
             }
    end

    test "red: a missing cool_down_sec refuses the Ulysses presence law" do
      assert {:error, refusal} = register(Map.delete(@base_schedule, :cool_down_sec))

      assert refusal == %{
               code: "CRON-E007",
               reason: :ulysses_cool_down_missing,
               detail: %{field: :cool_down_sec, missing: true}
             }
    end

    test "red: a non-positive or float cool_down_sec refuses (E007 / E013 classes)" do
      assert {:error, refusal} = register(%{@base_schedule | cool_down_sec: 0})

      assert refusal == %{
               code: "CRON-E007",
               reason: :ulysses_cool_down_invalid,
               detail: %{field: :cool_down_sec, value: 0}
             }

      assert {:error, float_refusal} = register(%{@base_schedule | cool_down_sec: 2.5})

      assert float_refusal == %{
               code: "CRON-E013",
               reason: :refuse_precision_or_duration_violation,
               detail: %{field: :cool_down_sec, value: 2.5}
             }
    end

    test "red: an absent trust_co_sig_verified flag refuses; a declared value is never inspected" do
      assert {:error, refusal} = register(Map.delete(@base_schedule, :trust_co_sig_verified))

      assert refusal == %{
               code: "CRON-E007",
               reason: :ulysses_purpose_trust_cosig_missing,
               detail: %{field: :trust_co_sig_verified, trust_co_sig_verified: :missing}
             }

      # presence only: any declared value registers lawfully (the verified
      # co-sig is the caller's real verification at amendment time)
      assert {:ok, reg} = register(%{@base_schedule | trust_co_sig_verified: true})
      assert reg.first_ticks == @first_ticks
    end

    test "red: a non-map schedule is a typed refusal, never a raise" do
      assert {:error, refusal} = Schedule.register("schedule", now: @now, horizon_sec: @horizon)

      assert refusal.code == "CRON-E006"
      assert refusal.reason == :invalid_registration_request
      assert refusal.detail.schedule == ~s("schedule")
    end
  end

  describe "first refusal wins: the RFC composition order" do
    test "red: the RRULE law beats a float horizon (leg 1 before leg 2)" do
      schedule = %{@base_schedule | rrule: "FREQ=WEEKLY;BYDAY=NOPE"}

      assert {:error, refusal} = register(schedule, horizon_sec: 2.5)

      assert refusal.code == "CRON-E006"
      assert refusal.detail == %{invalid_byday: "NOPE"}
    end

    test "red: the DST pre-flight beats the recovery gate (leg 2 before leg 3)" do
      schedule = %{@base_schedule | dst_policy: :always_fire, k_max: 1}

      assert {:error, refusal} = register(schedule)

      assert refusal.code == "CRON-E010"
      assert refusal.detail.kind == :invalid_dst_policy
    end

    test "red: the recovery gate beats exclusion and Ulysses law (leg 3 first)" do
      schedule =
        @base_schedule
        |> Map.put(:k_max, 1)
        |> Map.put(:exclusions, [{1.5, 9.5}])
        |> Map.delete(:cool_down_sec)

      assert {:error, refusal} = register(schedule)

      assert refusal == %{
               reason: :invalid_k_max,
               wire_code: "CRON-E011",
               policy: :skip_missed_emit_receipt,
               declared_k_max: 0,
               got_k_max: 1
             }
    end

    test "red: the exclusion gate beats the Ulysses presence law (leg 4 before leg 5)" do
      schedule =
        @base_schedule
        |> Map.put(:exclusions, [{1.5, 9.5}])
        |> Map.delete(:cool_down_sec)

      assert {:error, refusal} = register(schedule)

      assert refusal.reason == :invalid_exclusion_span
      assert refusal.span == {1.5, 9.5}
    end
  end

  describe "RFC-CRON-0001 v1.0.0 RW-CRON-01..10 conformance suite" do
    alias AshPPlan.Cron.Lease

    test "RW-CRON-01: malformed / unpinned RRULE or unknown timezone rejected at registration" do
      assert {:error, %{code: "CRON-E006"}} =
               register(%{@base_schedule | rrule: "FREQ=EONS;INTERVAL=0"})

      assert {:error, %{code: "CRON-E006"}} =
               register(%{@base_schedule | tz: "Mars/Olympus_Mons"})
    end

    test "RW-CRON-02: simultaneous duplicate lease under single-writer k_max=1 refuses CRON-E008" do
      {:ok, pid} = start_supervised({Lease, name: nil})

      assert {:ok, _lease} =
               Lease.acquire(pid, "rw-cron-02", @now, tick_seq: 1, now: @now, ttl: 60)

      assert {:error, %{wire_code: "CRON-E008"}} =
               Lease.acquire(pid, "rw-cron-02", @now, tick_seq: 1, now: @now, ttl: 60)
    end

    test "RW-CRON-03: stale / replayed tick_seq after terminal seal refuses CRON-E003" do
      {:ok, pid} = start_supervised({Lease, name: nil})
      assert {:ok, _} = Lease.acquire(pid, "rw-cron-03", @now, tick_seq: 1, now: @now, ttl: 60)
      assert {:ok, receipt} = Lease.complete(pid, "rw-cron-03", @now, now: @now + 10)
      # Replay same tick and stale tick_seq=1
      assert {:error, %{wire_code: "CRON-E003"}} =
               Lease.acquire(pid, "rw-cron-03", @now,
                 tick_seq: 2,
                 now: @now + 20,
                 prev_digest: receipt.digest
               )

      assert {:error, %{wire_code: "CRON-E003"}} =
               Lease.acquire(pid, "rw-cron-03", @next_tick,
                 tick_seq: 1,
                 now: @now + 20,
                 prev_digest: receipt.digest
               )
    end

    test "RW-CRON-04: late commit after TTL expiry (61s > 60s) is refused fail-closed" do
      {:ok, pid} = start_supervised({Lease, name: nil})
      assert {:ok, _} = Lease.acquire(pid, "rw-cron-04", @now, tick_seq: 1, now: @now, ttl: 60)

      assert {:error, %{reason: :lease_already_expired}} =
               Lease.complete(pid, "rw-cron-04", @now, now: @now + 61)
    end

    test "RW-CRON-05: reachable post-initial dead-end (lease_acquired with empty transitions) refuses CRON-E011" do
      base_lc = FondPolicy.lifecycle()
      dead_transitions = Enum.reject(base_lc.transitions, &(&1.action == :run_plan))
      broken_lc = %{base_lc | transitions: dead_transitions}

      assert {:error,
              %{
                wire_code: "CRON-E011",
                detail: %{cause: :reachable_state_unsolvable, states: states}
              }} =
               FondPolicy.validate_schedule_policies(@base_schedule, broken_lc)

      assert :lease_acquired in states
    end

    test "RW-CRON-06: weakening/waiving Ulysses exclusion without cool-down + Purpose Trust co-sig refused" do
      pact = %{requested_at: @now, cool_down_sec: 3600}

      assert {:error, %{reason: reason1}} =
               Exclusion.amend_exclusion(pact, [], now: @now + 100, trust_co_sig_verified: true)

      refute reason1 == :invalid_amendment_request

      assert {:error, %{reason: reason2}} =
               Exclusion.amend_exclusion(pact, [], now: @now + 3601, trust_co_sig_verified: false)

      refute reason2 == :invalid_amendment_request

      assert {:ok, %{amended_spans: []}} =
               Exclusion.amend_exclusion(pact, [], now: @now + 3601, trust_co_sig_verified: true)
    end

    test "RW-CRON-07: missing or unhandled DST policy refuses CRON-E010" do
      assert {:error, %{code: "CRON-E010"}} = register(Map.delete(@base_schedule, :dst_policy))
    end

    test "RW-CRON-08: Saturday 10:00 Pacific blackout exclusion dominates scheduled tick" do
      # 2026-12-19 10:00 PST = 2026-12-19 18:00 UTC = 1_797_703_200
      sat_10am_pt = 1_797_703_200
      weekend_span = {1_797_667_200, 1_797_839_999}

      assert {:ok, %{admissible: [], excluded: [%Exclusion{tick: ^sat_10am_pt}]}} =
               Exclusion.admissible([sat_10am_pt], [weekend_span])
    end

    test "RW-CRON-09: missed-tick catch-up exceeding k_max refuses CRON-E012" do
      ticks = [@now, @now + 3600, @now + 7200, @now + 10_800]

      assert {:error, %{wire_code: "CRON-E012", reason: :thundering_herd_catchup_breach}} =
               Lease.classify_missed(:bounded_replay_n, ticks, 2)
    end

    test "RW-CRON-10: tampered prev_digest in receipt chain refuses CRON-E003" do
      {:ok, pid} = start_supervised({Lease, name: nil})
      assert {:ok, _} = Lease.acquire(pid, "rw-cron-10", @now, tick_seq: 1, now: @now, ttl: 60)
      assert {:ok, receipt} = Lease.complete(pid, "rw-cron-10", @now, now: @now + 5)
      tampered = String.reverse(receipt.digest)
      refute tampered == receipt.digest

      assert {:error, %{wire_code: "CRON-E003"}} =
               Lease.acquire(pid, "rw-cron-10", @next_tick,
                 tick_seq: 2,
                 now: @next_tick,
                 prev_digest: tampered
               )
    end
  end
end
