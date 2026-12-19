defmodule AshPPlan.Cron.ProjectorTest do
  @moduledoc """
  Court for `AshPPlan.Cron.Projector` (RFC-CRON-0001 Boundary 2, `TICK_PROJECTED`).
  """
  use ExUnit.Case, async: true

  doctest AshPPlan.Cron.Projector

  alias AshPPlan.Cron.Projector

  @la_tz "America/Los_Angeles"
  # 2026-01-05T06:00:00 local (PST) = 2026-01-05T14:00:00Z
  @monday_0600_pst 1_767_621_600
  # Mondays 2026-01-05/12/19/26 at 06:00 PST (14:00 UTC), 604800s apart.
  @monday_ticks [1_767_621_600, 1_768_226_400, 1_768_831_200, 1_769_436_000]
  @wide_horizon 1_900_000_000

  defp weekly_monday(count),
    do: schedule("FREQ=WEEKLY;BYDAY=MO;COUNT=#{count}", @monday_0600_pst)

  defp schedule(rrule, start_utc_sec, extra \\ []) do
    %{
      rrule: rrule,
      start_utc_sec: start_utc_sec,
      tz: @la_tz,
      dst_policy: Keyword.get(extra, :dst_policy, :skip_gap)
    }
  end

  test "pinned America/Los_Angeles transition table (2026-2029) matches ISO8601 instants" do
    expected = [
      {2026, "2026-03-08T10:00:00Z", "2026-11-01T09:00:00Z"},
      {2027, "2027-03-14T10:00:00Z", "2027-11-07T09:00:00Z"},
      {2028, "2028-03-12T10:00:00Z", "2028-11-05T09:00:00Z"},
      {2029, "2029-03-11T10:00:00Z", "2029-11-04T09:00:00Z"}
    ]

    table = Map.new(Projector.la_transition_table(), fn {y, s, f} -> {y, {s, f}} end)

    for {year, spring_iso, fall_iso} <- expected do
      {spring, fall} = Map.fetch!(table, year)
      assert spring == spring_iso |> DateTime.from_iso8601() |> elem(1) |> DateTime.to_unix()
      assert fall == fall_iso |> DateTime.from_iso8601() |> elem(1) |> DateTime.to_unix()
      assert fall - spring == 238 * 86_400 - 3600
      assert rem(spring, 86_400) == 10 * 3600
      assert rem(fall, 86_400) == 9 * 3600
    end
  end

  describe "expansion fences and FREQ coverage" do
    test "enforces horizon, COUNT, and UNTIL fences on weekly/daily schedules" do
      assert {:ok, @monday_ticks} =
               Projector.expand(weekly_monday(4), horizon_sec: 1_769_436_000)

      assert {:ok, first_three} =
               Projector.expand(weekly_monday(4), horizon_sec: 1_769_435_999)

      assert first_three == Enum.take(@monday_ticks, 3)

      assert {:ok, counted} = Projector.expand(weekly_monday(3), horizon_sec: @wide_horizon)
      assert counted == Enum.take(@monday_ticks, 3)

      # 2026-01-01..04 06:00 PST; UNTIL matches the 4th tick.
      daily_until = schedule("FREQ=DAILY;UNTIL=1767535200", 1_767_276_000)

      assert {:ok, [1_767_276_000, 1_767_362_400, 1_767_448_800, 1_767_535_200]} =
               Projector.expand(daily_until, horizon_sec: 1_767_600_000)

      assert {:ok, [1_767_276_000, 1_767_362_400]} =
               Projector.expand(
                 %{daily_until | rrule: "FREQ=DAILY;UNTIL=1767535200;COUNT=2"},
                 horizon_sec: 1_767_600_000
               )
    end

    test "expands HOURLY, DAILY+BYHOUR, WEEKLY+BYDAY, and MONTHLY on the 31st" do
      cases = [
        {"FREQ=HOURLY;INTERVAL=6;BYMINUTE=0;COUNT=3", @monday_0600_pst, @wide_horizon,
         [1_767_621_600, 1_767_643_200, 1_767_664_800]},
        {"FREQ=DAILY;BYHOUR=6,7;COUNT=4", @monday_0600_pst, @wide_horizon,
         [1_767_621_600, 1_767_625_200, 1_767_708_000, 1_767_711_600]},
        {"FREQ=WEEKLY;BYDAY=MO,FR;COUNT=3", @monday_0600_pst, @wide_horizon,
         [1_767_621_600, 1_767_967_200, 1_768_226_400]},
        # Jan 31 skips February -> Mar 31 PDT
        {"FREQ=MONTHLY;COUNT=2", 1_769_868_000, 1_780_000_000, [1_769_868_000, 1_774_962_000]}
      ]

      for {rrule, start, horizon, expected} <- cases do
        assert {:ok, ^expected} = Projector.expand(schedule(rrule, start), horizon_sec: horizon)
      end
    end
  end

  describe "DST transitions (CRON-E010)" do
    @gap_pre [1_804_847_400, 1_804_933_800]
    @after_gap_pdt 1_805_103_000
    @fold_pre [1_793_349_000, 1_793_435_400]

    test "spring-forward gap (2027-03-14): positive policies and CRON-E010 refusals" do
      assert {:ok, ticks} =
               Projector.expand(
                 schedule("FREQ=DAILY;COUNT=3", 1_804_847_400, dst_policy: :skip_gap),
                 horizon_sec: 1_810_000_000
               )

      assert ticks == @gap_pre ++ [@after_gap_pdt]

      assert {:ok, shifted} =
               Projector.expand(
                 schedule("FREQ=DAILY;COUNT=4", 1_804_847_400, dst_policy: :shift_next_valid),
                 horizon_sec: 1_810_000_000
               )

      assert shifted == @gap_pre ++ [1_805_018_400, @after_gap_pdt]

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :gap, naive_utc_sec: 1_804_991_400, policy: :refuse_ambiguous}
              }} =
               Projector.expand(
                 schedule("FREQ=DAILY;COUNT=3", 1_804_847_400, dst_policy: :refuse_ambiguous),
                 horizon_sec: 1_810_000_000
               )

      no_policy = schedule("FREQ=DAILY;COUNT=3", 1_804_847_400) |> Map.delete(:dst_policy)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :gap, missing_dst_policy: true}
              }} = Projector.expand(no_policy, horizon_sec: 1_810_000_000)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :policy_not_applicable, policy: :first_fold_only}
              }} =
               Projector.expand(
                 schedule("FREQ=DAILY;COUNT=3", 1_804_847_400, dst_policy: :first_fold_only),
                 horizon_sec: 1_810_000_000
               )
    end

    test "fall-back fold (2026-11-01): positive policies and CRON-E010 refusals" do
      assert {:ok, first} =
               Projector.expand(
                 schedule("FREQ=DAILY;COUNT=3", 1_793_349_000, dst_policy: :first_fold_only),
                 horizon_sec: 1_800_000_000
               )

      assert first == @fold_pre ++ [1_793_521_800]

      assert {:ok, second} =
               Projector.expand(
                 schedule("FREQ=DAILY;COUNT=3", 1_793_349_000, dst_policy: :second_fold_only),
                 horizon_sec: 1_800_000_000
               )

      assert second == @fold_pre ++ [1_793_525_400]

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :fold, naive_utc_sec: 1_793_496_600, policy: :refuse_ambiguous}
              }} =
               Projector.expand(
                 schedule("FREQ=DAILY;COUNT=3", 1_793_349_000, dst_policy: :refuse_ambiguous),
                 horizon_sec: 1_800_000_000
               )

      no_policy = schedule("FREQ=DAILY;COUNT=3", 1_793_349_000) |> Map.delete(:dst_policy)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :fold, missing_dst_policy: true}
              }} = Projector.expand(no_policy, horizon_sec: 1_800_000_000)
    end

    test "unknown dst_policy atom refuses CRON-E010" do
      sched = schedule("FREQ=DAILY;COUNT=2", @monday_0600_pst, dst_policy: :fire_twice)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :invalid_dst_policy, policy: :fire_twice}
              }} = Projector.expand(sched, horizon_sec: @wide_horizon)
    end
  end

  describe "red witnesses: CRON-E006 and CRON-E013" do
    test "CRON-E006 refuses malformed, unbounded, incompatible RRULEs, unknown tz, missing horizon" do
      cases = [
        {schedule("FREQ=EONS;COUNT=2", @monday_0600_pst), [horizon_sec: @wide_horizon],
         %{invalid_freq: "EONS"}},
        {schedule("COUNT=2", @monday_0600_pst), [horizon_sec: @wide_horizon],
         %{missing_freq: true}},
        {schedule("FREQ=DAILY", @monday_0600_pst), [horizon_sec: @wide_horizon],
         %{unbounded: true}},
        {schedule("FREQ=DAILY;INTERVAL=0;COUNT=2", @monday_0600_pst),
         [horizon_sec: @wide_horizon], %{invalid_interval: "0"}},
        {schedule("FREQ=WEEKLY;BYDAY=XX;COUNT=2", @monday_0600_pst), [horizon_sec: @wide_horizon],
         %{invalid_byday: "XX"}},
        {schedule("FREQ=DAILY;BYHOUR=25;COUNT=2", @monday_0600_pst), [horizon_sec: @wide_horizon],
         %{invalid_byhour: "25"}},
        {schedule("FREQ=DAILY;COUNT=2;BYSETPOS=1", @monday_0600_pst),
         [horizon_sec: @wide_horizon], %{unknown_rrule_part: "BYSETPOS=1"}},
        {schedule("FREQ=DAILY;FREQ=HOURLY;COUNT=2", @monday_0600_pst),
         [horizon_sec: @wide_horizon], %{duplicate_rrule_part: :freq}},
        {schedule("FREQ=HOURLY;BYHOUR=6;COUNT=2", @monday_0600_pst), [horizon_sec: @wide_horizon],
         %{part: :by_hour, freq: :hourly, cause: :incompatible}},
        {schedule("FREQ=MINUTELY;INTERVAL=30;BYHOUR=6;COUNT=2", @monday_0600_pst),
         [horizon_sec: @wide_horizon], %{part: :by_hour, freq: :minutely, cause: :incompatible}},
        {schedule("FREQ=MINUTELY;BYMINUTE=30;COUNT=2", @monday_0600_pst),
         [horizon_sec: @wide_horizon],
         %{part: :by_minute, freq: :minutely, cause: :incompatible}},
        {schedule("FREQ=MONTHLY;BYDAY=MO;COUNT=2", @monday_0600_pst),
         [horizon_sec: @wide_horizon], %{part: :by_day, freq: :monthly, cause: :incompatible}},
        {schedule("FREQ=HOURLY;BYDAY=MO;COUNT=2", @monday_0600_pst), [horizon_sec: @wide_horizon],
         %{part: :by_day, freq: :hourly, cause: :incompatible}},
        {%{schedule("FREQ=DAILY;COUNT=2", @monday_0600_pst) | tz: "Mars/Olympus_Mons"},
         [horizon_sec: @wide_horizon], %{unknown_timezone: "Mars/Olympus_Mons"}},
        {weekly_monday(2), [], %{missing_horizon: true}}
      ]

      for {sched, opts, detail} <- cases do
        assert {:error,
                %{code: "CRON-E006", reason: :refuse_invalid_or_unbounded_rrule, detail: ^detail}} =
                 Projector.expand(sched, opts)
      end
    end

    test "CRON-E013 refuses float syntax and non-positive horizon bounds" do
      expand_cases = [
        {weekly_monday(2), [horizon_sec: 1_769_436_000.0],
         %{field: :horizon_sec, value: 1_769_436_000.0}},
        {weekly_monday(2), [horizon_sec: 0], %{field: :horizon_sec, value: 0}},
        {weekly_monday(2), [horizon_sec: -5], %{field: :horizon_sec, value: -5}},
        {schedule("FREQ=DAILY;COUNT=2", 1_767_621_600.0), [horizon_sec: @wide_horizon],
         %{field: :start_utc_sec, value: 1_767_621_600.0}},
        {schedule("FREQ=DAILY;INTERVAL=1.5;COUNT=2", @monday_0600_pst),
         [horizon_sec: @wide_horizon], %{field: :interval, value: "1.5"}},
        {schedule("FREQ=DAILY;UNTIL=1767535200.5", 1_767_276_000), [horizon_sec: @wide_horizon],
         %{field: :until, value: "1767535200.5"}}
      ]

      for {sched, opts, detail} <- expand_cases do
        assert {:error,
                %{
                  code: "CRON-E013",
                  reason: :refuse_precision_or_duration_violation,
                  detail: ^detail
                }} = Projector.expand(sched, opts)
      end

      assert {:error, %{code: "CRON-E013", detail: %{field: :now_utc_sec, value: 1.5}}} =
               Projector.next_ticks(weekly_monday(2), 1.5, horizon_sec: 1_769_436_000)
    end
  end

  test "next_ticks filters >= now, returns [] past horizon, and passes through expand refusals" do
    assert {:ok, ticks} =
             Projector.next_ticks(weekly_monday(4), Enum.at(@monday_ticks, 1),
               horizon_sec: List.last(@monday_ticks)
             )

    assert ticks == Enum.drop(@monday_ticks, 1)

    assert {:ok, []} =
             Projector.next_ticks(weekly_monday(2), @wide_horizon, horizon_sec: 1_769_436_000)

    assert {:error, %{code: "CRON-E006", detail: %{unbounded: true}}} =
             Projector.next_ticks(schedule("FREQ=DAILY", @monday_0600_pst), 0,
               horizon_sec: @wide_horizon
             )
  end
end

defmodule AshPPlan.Cron.ScheduleTest do
  @moduledoc """
  Court for `AshPPlan.Cron.Schedule.register/2` (RFC-CRON-0001 §3-§6 unified gate).
  """
  use ExUnit.Case, async: true

  doctest AshPPlan.Cron.Schedule

  alias AshPPlan.Cron.{Exclusion, FondPolicy, Lease, Projector, Schedule}
  alias AshPPlan.Digest

  # Monday 2026-01-05 14:00 UTC (06:00 PST), weekly Mondays, COUNT=4.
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

  defp register(schedule, overrides \\ []) do
    [now: @now, horizon_sec: @horizon]
    |> Keyword.merge(overrides)
    |> then(&Schedule.register(schedule, &1))
  end

  defp digest(term), do: Digest.hex(Digest.hash(:erlang.term_to_binary(term, [:deterministic])))

  describe "positive registration" do
    test "pins registration fields and seals all four sibling proof digests" do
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

      for {_cap, proof} <- reg.proofs do
        assert Regex.match?(~r/^[0-9a-f]{128}$/, proof)
      end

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

    test "schedule_id is deterministic across nows, overridable, and seals exclusion splits" do
      assert {:ok, r1} = register(@base_schedule)
      assert {:ok, r2} = register(@base_schedule, now: @now + 3600)
      assert r1.schedule_id == r2.schedule_id
      assert r1.registered_at == @now
      assert r2.registered_at == @now + 3600

      assert {:ok, overridden} = register(@base_schedule, schedule_id: "explicit-id")
      assert overridden.schedule_id == "explicit-id"

      span = {@now, @now}
      assert {:ok, excl_reg} = register(%{@base_schedule | exclusions: [span]})
      assert excl_reg.exclusion_count == 1
      assert {:ok, split} = Exclusion.admissible(@first_ticks, [span])
      assert [%Exclusion{tick: @now, span: ^span, reason: :span}] = split.excluded
      assert split.admissible == [@next_tick]
      assert excl_reg.proofs.exclusion == digest(split)
    end
  end

  describe "red witnesses through register/2" do
    test "refuses invalid schedules with exact RFC-CRON-0001 refusal maps" do
      cases = [
        {%{@base_schedule | rrule: "NOT_A_RULE"}, [],
         %{
           code: "CRON-E006",
           reason: :refuse_invalid_or_unbounded_rrule,
           detail: %{malformed_rrule_part: "NOT_A_RULE"}
         }},
        {@base_schedule, [horizon_sec: 2.5],
         %{
           code: "CRON-E013",
           reason: :refuse_precision_or_duration_violation,
           detail: %{field: :horizon_sec, value: 2.5}
         }},
        {%{@base_schedule | dst_policy: :always_fire}, [],
         %{
           code: "CRON-E010",
           reason: :refuse_dst_ambiguity_unhandled,
           detail: %{kind: :invalid_dst_policy, policy: :always_fire}
         }},
        {Map.delete(@base_schedule, :dst_policy), [],
         %{
           code: "CRON-E010",
           reason: :missing_dst_policy,
           detail: %{field: :dst_policy, missing: true}
         }},
        {%{@base_schedule | k_max: 1}, [],
         %{
           reason: :invalid_k_max,
           wire_code: "CRON-E011",
           policy: :skip_missed_emit_receipt,
           declared_k_max: 0,
           got_k_max: 1
         }},
        {%{@base_schedule | exclusions: [{1.5, 9.5}]}, [],
         %{reason: :invalid_exclusion_span, span: {1.5, 9.5}, detail: :non_integer_bounds}},
        {Map.delete(@base_schedule, :cool_down_sec), [],
         %{
           code: "CRON-E007",
           reason: :ulysses_cool_down_missing,
           detail: %{field: :cool_down_sec, missing: true}
         }},
        {%{@base_schedule | cool_down_sec: 0}, [],
         %{
           code: "CRON-E007",
           reason: :ulysses_cool_down_invalid,
           detail: %{field: :cool_down_sec, value: 0}
         }},
        {%{@base_schedule | cool_down_sec: 2.5}, [],
         %{
           code: "CRON-E013",
           reason: :refuse_precision_or_duration_violation,
           detail: %{field: :cool_down_sec, value: 2.5}
         }},
        {Map.delete(@base_schedule, :trust_co_sig_verified), [],
         %{
           code: "CRON-E007",
           reason: :ulysses_purpose_trust_cosig_missing,
           detail: %{field: :trust_co_sig_verified, trust_co_sig_verified: :missing}
         }}
      ]

      for {schedule, opts, expected} <- cases do
        assert {:error, ^expected} = register(schedule, opts)
      end

      assert {:ok, reg} = register(%{@base_schedule | trust_co_sig_verified: true})
      assert reg.first_ticks == @first_ticks

      assert {:error, refusal} = Schedule.register("schedule", now: @now, horizon_sec: @horizon)
      assert refusal.code == "CRON-E006"
      assert refusal.reason == :invalid_registration_request
      assert refusal.detail.schedule == ~s("schedule")
    end

    test "first refusal wins in RFC composition order" do
      assert {:error, %{code: "CRON-E006", detail: %{invalid_byday: "NOPE"}}} =
               register(%{@base_schedule | rrule: "FREQ=WEEKLY;BYDAY=NOPE"}, horizon_sec: 2.5)

      assert {:error, %{code: "CRON-E010", detail: %{kind: :invalid_dst_policy}}} =
               register(%{@base_schedule | dst_policy: :always_fire, k_max: 1})

      assert {:error,
              %{
                reason: :invalid_k_max,
                wire_code: "CRON-E011",
                policy: :skip_missed_emit_receipt,
                declared_k_max: 0,
                got_k_max: 1
              }} =
               @base_schedule
               |> Map.put(:k_max, 1)
               |> Map.put(:exclusions, [{1.5, 9.5}])
               |> Map.delete(:cool_down_sec)
               |> register()

      assert {:error, %{reason: :invalid_exclusion_span, span: {1.5, 9.5}}} =
               @base_schedule
               |> Map.put(:exclusions, [{1.5, 9.5}])
               |> Map.delete(:cool_down_sec)
               |> register()
    end
  end

  describe "RFC-CRON-0001 v1.0.0 RW-CRON-01..10 conformance suite" do
    test "RW-CRON-01: malformed RRULE or unknown timezone rejected" do
      assert {:error, %{code: "CRON-E006"}} =
               register(%{@base_schedule | rrule: "FREQ=EONS;INTERVAL=0"})

      assert {:error, %{code: "CRON-E006"}} =
               register(%{@base_schedule | tz: "Mars/Olympus_Mons"})
    end

    test "RW-CRON-02: duplicate lease refuses CRON-E008" do
      pid = start_supervised!({Lease, name: nil})
      assert {:ok, _} = Lease.acquire(pid, "rw-cron-02", @now, tick_seq: 1, now: @now, ttl: 60)

      assert {:error, %{wire_code: "CRON-E008"}} =
               Lease.acquire(pid, "rw-cron-02", @now, tick_seq: 1, now: @now, ttl: 60)
    end

    test "RW-CRON-03: replayed or stale tick_seq after seal refuses CRON-E003" do
      pid = start_supervised!({Lease, name: nil})
      assert {:ok, _} = Lease.acquire(pid, "rw-cron-03", @now, tick_seq: 1, now: @now, ttl: 60)
      assert {:ok, receipt} = Lease.complete(pid, "rw-cron-03", @now, now: @now + 10)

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

    test "RW-CRON-04: late commit after TTL expiry refuses" do
      pid = start_supervised!({Lease, name: nil})
      assert {:ok, _} = Lease.acquire(pid, "rw-cron-04", @now, tick_seq: 1, now: @now, ttl: 60)

      assert {:error, %{reason: :lease_already_expired}} =
               Lease.complete(pid, "rw-cron-04", @now, now: @now + 61)
    end

    test "RW-CRON-05: reachable post-initial dead-end refuses CRON-E011" do
      base_lc = FondPolicy.lifecycle()

      broken_lc = %{
        base_lc
        | transitions: Enum.reject(base_lc.transitions, &(&1.action == :run_plan))
      }

      assert {:error,
              %{
                wire_code: "CRON-E011",
                detail: %{cause: :reachable_state_unsolvable, states: states}
              }} = FondPolicy.validate_schedule_policies(@base_schedule, broken_lc)

      assert :lease_acquired in states
    end

    test "RW-CRON-06: weakening Ulysses exclusion without cool-down + co-sig refused" do
      pact = %{requested_at: @now, cool_down_sec: 3600}

      assert {:error, %{reason: :ulysses_cool_down_active}} =
               Exclusion.amend_exclusion(pact, [], now: @now + 100, trust_co_sig_verified: true)

      assert {:error, %{reason: :ulysses_purpose_trust_cosig_missing}} =
               Exclusion.amend_exclusion(pact, [], now: @now + 3601, trust_co_sig_verified: false)

      assert {:ok, %{amended_spans: []}} =
               Exclusion.amend_exclusion(pact, [], now: @now + 3601, trust_co_sig_verified: true)
    end

    test "RW-CRON-07: missing DST policy refuses CRON-E010" do
      assert {:error, %{code: "CRON-E010"}} = register(Map.delete(@base_schedule, :dst_policy))
    end

    test "RW-CRON-08: Saturday 10:00 PT blackout exclusion dominates scheduled tick" do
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
      pid = start_supervised!({Lease, name: nil})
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
