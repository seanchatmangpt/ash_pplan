defmodule AshPPlan.Cron.ProjectorTest do
  @moduledoc """
  Court for `AshPPlan.Cron.Projector` (RFC-CRON-0001 Boundary 2,
  `TICK_PROJECTED`): hand-computed exact integer UTC expectations, and a
  Red Witness per refusal law (CRON-E006 malformed/unbounded RRULE,
  CRON-E010 DST gap/fold ambiguity, CRON-E013 float precision) driven
  through the same public `expand/2` / `next_ticks/3` entry points the
  positive cases use (anti-vacuity).
  """

  use ExUnit.Case, async: true

  doctest AshPPlan.Cron.Projector

  alias AshPPlan.Cron.Projector

  @la_tz "America/Los_Angeles"

  # -- fixtures (hand-computed anchors; see each describe block)

  # 2026-01-05T06:00:00 local (PST) = 2026-01-05T14:00:00Z
  @monday_0600_pst 1_767_621_600

  defp weekly_monday(count) do
    %{
      rrule: "FREQ=WEEKLY;BYDAY=MO;COUNT=#{count}",
      start_utc_sec: @monday_0600_pst,
      tz: @la_tz,
      dst_policy: :skip_gap
    }
  end

  defp schedule(rrule, start_utc_sec, extra \\ []) do
    %{
      rrule: rrule,
      start_utc_sec: start_utc_sec,
      tz: @la_tz,
      dst_policy: Keyword.get(extra, :dst_policy, :skip_gap)
    }
  end

  describe "pinned America/Los_Angeles transition table (2026-2029)" do
    test "every hand-computed transition second matches its ISO8601 instant" do
      expected = %{
        {2026, "2026-03-08T10:00:00Z", "2026-11-01T09:00:00Z"} => :spring_then_fall,
        {2027, "2027-03-14T10:00:00Z", "2027-11-07T09:00:00Z"} => :spring_then_fall,
        {2028, "2028-03-12T10:00:00Z", "2028-11-05T09:00:00Z"} => :spring_then_fall,
        {2029, "2029-03-11T10:00:00Z", "2029-11-04T09:00:00Z"} => :spring_then_fall
      }

      table = Map.new(Projector.la_transition_table(), fn {y, s, f} -> {y, {s, f}} end)

      for {year, spring_iso, fall_iso} <- Map.keys(expected) do
        {spring, fall} = Map.fetch!(table, year)

        assert spring ==
                 spring_iso |> DateTime.from_iso8601() |> elem(1) |> DateTime.to_unix()

        assert fall == fall_iso |> DateTime.from_iso8601() |> elem(1) |> DateTime.to_unix()

        # 238 days apart (offset 307..310 vs 66..72, constant across the
        # leap years), with fall at 09:00 UTC and spring at 10:00 UTC.
        assert fall - spring == 238 * 86_400 - 3600
      end
    end

    test "spring instants are 10:00 UTC and fall instants 09:00 UTC (02:00 local)" do
      for {_year, spring, fall} <- Projector.la_transition_table() do
        assert rem(spring, 86_400) == 10 * 3600
        assert rem(fall, 86_400) == 9 * 3600
      end
    end
  end

  describe "weekly Monday 06:00 PST across January 2026 (hand-computed)" do
    # Mondays 2026-01-05/12/19/26 at 06:00 PST = 14:00 UTC: exactly 604800s apart.
    @ticks [1_767_621_600, 1_768_226_400, 1_768_831_200, 1_769_436_000]

    test "expands all four Mondays under COUNT=4 with the horizon at the last tick" do
      assert {:ok, @ticks} = Projector.expand(weekly_monday(4), horizon_sec: 1_769_436_000)
    end

    test "horizon fence: a horizon one second before the last tick drops it" do
      assert {:ok, [a, b, c]} =
               Projector.expand(weekly_monday(4), horizon_sec: 1_769_435_999)

      assert [a, b, c] == Enum.take(@ticks, 3)
      assert [b - a, c - b] == [604_800, 604_800]
      assert a == Enum.at(@ticks, 0)
    end

    test "COUNT fence: COUNT=3 stops at the third Monday even under a wide horizon" do
      assert {:ok, ticks} = Projector.expand(weekly_monday(3), horizon_sec: 1_900_000_000)
      assert ticks == Enum.take(@ticks, 3)
    end

    test "COUNT and UNTIL both apply: UNTIL truncates the tick COUNT would allow" do
      sched = %{
        rrule: "FREQ=DAILY;UNTIL=1767535200",
        start_utc_sec: 1_767_276_000,
        tz: @la_tz,
        dst_policy: :skip_gap
      }

      # 2026-01-01..04 06:00 PST = 14:00 UTC; UNTIL is the fourth tick itself.
      # The horizon stays inside the pinned 2026-2029 table (2026-01-08).
      assert {:ok, ticks} = Projector.expand(sched, horizon_sec: 1_767_600_000)
      assert ticks == [1_767_276_000, 1_767_362_400, 1_767_448_800, 1_767_535_200]

      bounded = %{
        sched
        | rrule: "FREQ=DAILY;UNTIL=1767535200;COUNT=2"
      }

      assert {:ok, ticks} = Projector.expand(bounded, horizon_sec: 1_767_600_000)
      assert ticks == [1_767_276_000, 1_767_362_400]
    end
  end

  describe "FREQ coverage" do
    test "HOURLY with INTERVAL and BYMINUTE" do
      # 2026-01-05 06:00 PST, every 6 hours on the hour: 06/12/18 PST.
      sched = schedule("FREQ=HOURLY;INTERVAL=6;BYMINUTE=0;COUNT=3", @monday_0600_pst)

      assert {:ok, ticks} = Projector.expand(sched, horizon_sec: 1_900_000_000)
      assert ticks == [1_767_621_600, 1_767_643_200, 1_767_664_800]
    end

    test "MINUTELY with BYHOUR filter is refused (RFC 5545 §3.3.10: BYHOUR MUST NOT be specified with FREQ=MINUTELY)" do
      # The module's incompatibility refusal is RFC-correct; this leg pins the
      # lawful refusal instead of the RFC-invalid expansion.
      sched = schedule("FREQ=MINUTELY;INTERVAL=30;BYHOUR=6;COUNT=2", @monday_0600_pst)

      assert {:error,
              %{
                code: "CRON-E006",
                reason: :refuse_invalid_or_unbounded_rrule,
                detail: %{part: :by_hour, freq: :minutely}
              }} =
               Projector.expand(sched, horizon_sec: 1_900_000_000)
    end

    test "DAILY with BYHOUR expansion emits each day's hours in ascending order" do
      # Jan 5 + Jan 6, hours 06:00 and 07:00 PST (14:00/15:00 UTC).
      sched = schedule("FREQ=DAILY;BYHOUR=6,7;COUNT=4", @monday_0600_pst)

      assert {:ok, ticks} = Projector.expand(sched, horizon_sec: 1_900_000_000)
      assert ticks == [1_767_621_600, 1_767_625_200, 1_767_708_000, 1_767_711_600]
    end

    test "WEEKLY with two BYDAY days emits Monday then Friday per week" do
      sched = schedule("FREQ=WEEKLY;BYDAY=MO,FR;COUNT=3", @monday_0600_pst)

      assert {:ok, ticks} = Projector.expand(sched, horizon_sec: 1_900_000_000)
      # Fri 2026-01-09 06:00 PST = 1767967200.
      assert ticks == [1_767_621_600, 1_767_967_200, 1_768_226_400]
    end

    test "MONTHLY on the 31st skips months without a 31st (February)" do
      # 2026-01-31 06:00 PST = 1769868000; February has no 31st; next is
      # 2026-03-31 06:00 PDT = 1774962000.
      sched = schedule("FREQ=MONTHLY;COUNT=2", 1_769_868_000)

      assert {:ok, ticks} = Projector.expand(sched, horizon_sec: 1_780_000_000)
      assert ticks == [1_769_868_000, 1_774_962_000]
    end
  end

  describe "DST spring-forward gap (2027-03-14, 02:00 -> 03:00 local)" do
    # Daily at 02:30 local from 2027-03-12 (PST). The 2027-03-14 02:30
    # candidate is naive 1804991400, inside the gap [1804989600, 1804993200).
    @pre [1_804_847_400, 1_804_933_800]
    @after_gap_pd 1_805_103_000

    test "SKIP_GAP drops the nonexistent 02:30 and fires 03/15 02:30 PDT" do
      sched = schedule("FREQ=DAILY;COUNT=3", 1_804_847_400, dst_policy: :skip_gap)

      assert {:ok, ticks} = Projector.expand(sched, horizon_sec: 1_810_000_000)
      assert ticks == @pre ++ [@after_gap_pd]
    end

    test "SHIFT_NEXT_VALID fires the gap tick at the gap end (03:00 PDT = 10:00 UTC)" do
      sched = schedule("FREQ=DAILY;COUNT=4", 1_804_847_400, dst_policy: :shift_next_valid)

      assert {:ok, ticks} = Projector.expand(sched, horizon_sec: 1_810_000_000)
      assert ticks == @pre ++ [1_805_018_400, @after_gap_pd]
    end

    test "RED WITNESS CRON-E010: REFUSE_AMBIGUOUS refuses the gap tick fail-closed" do
      sched = schedule("FREQ=DAILY;COUNT=3", 1_804_847_400, dst_policy: :refuse_ambiguous)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :gap, naive_utc_sec: 1_804_991_400, policy: :refuse_ambiguous}
              }} = Projector.expand(sched, horizon_sec: 1_810_000_000)
    end

    test "RED WITNESS CRON-E010: a schedule omitting dst_policy refuses on the gap tick" do
      sched = schedule("FREQ=DAILY;COUNT=3", 1_804_847_400)
      sched = Map.delete(sched, :dst_policy)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :gap, missing_dst_policy: true}
              }} = Projector.expand(sched, horizon_sec: 1_810_000_000)
    end
  end

  describe "DST fall-back fold (2026-11-01, 01:00 local occurs twice)" do
    # Daily at 01:30 local from 2026-10-30 (PDT). The 2026-11-01 01:30
    # candidate is naive 1793496600, inside the fold [1793494800, 1793498400).
    @pre [1_793_349_000, 1_793_435_400]

    test "FIRST_FOLD_ONLY resolves the fold tick to the PDT occurrence (08:30 UTC)" do
      sched = schedule("FREQ=DAILY;COUNT=3", 1_793_349_000, dst_policy: :first_fold_only)

      assert {:ok, ticks} = Projector.expand(sched, horizon_sec: 1_800_000_000)
      assert ticks == @pre ++ [1_793_521_800]
    end

    test "SECOND_FOLD_ONLY resolves the fold tick to the PST occurrence (09:30 UTC)" do
      sched = schedule("FREQ=DAILY;COUNT=3", 1_793_349_000, dst_policy: :second_fold_only)

      assert {:ok, ticks} = Projector.expand(sched, horizon_sec: 1_800_000_000)
      assert ticks == @pre ++ [1_793_525_400]
    end

    test "RED WITNESS CRON-E010: REFUSE_AMBIGUOUS refuses the fold tick fail-closed" do
      sched = schedule("FREQ=DAILY;COUNT=3", 1_793_349_000, dst_policy: :refuse_ambiguous)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :fold, naive_utc_sec: 1_793_496_600, policy: :refuse_ambiguous}
              }} = Projector.expand(sched, horizon_sec: 1_800_000_000)
    end

    test "RED WITNESS CRON-E010: missing dst_policy refuses on the fold tick" do
      sched = schedule("FREQ=DAILY;COUNT=3", 1_793_349_000) |> Map.delete(:dst_policy)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :fold, missing_dst_policy: true}
              }} = Projector.expand(sched, horizon_sec: 1_800_000_000)
    end

    test "RED WITNESS CRON-E010: a fold policy on a gap tick is policy_not_applicable" do
      sched = schedule("FREQ=DAILY;COUNT=3", 1_804_847_400, dst_policy: :first_fold_only)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :policy_not_applicable, policy: :first_fold_only}
              }} = Projector.expand(sched, horizon_sec: 1_810_000_000)
    end
  end

  describe "RED WITNESS CRON-E006: malformed or unbounded RRULE refuses before expansion" do
    @horizon [horizon_sec: 1_900_000_000]
    @start @monday_0600_pst

    test "bad FREQ token" do
      sched = schedule("FREQ=EONS;COUNT=2", @start)

      assert {:error,
              %{
                code: "CRON-E006",
                reason: :refuse_invalid_or_unbounded_rrule,
                detail: %{invalid_freq: "EONS"}
              }} = Projector.expand(sched, @horizon)
    end

    test "missing FREQ" do
      sched = schedule("COUNT=2", @start)

      assert {:error, %{code: "CRON-E006", detail: %{missing_freq: true}}} =
               Projector.expand(sched, @horizon)
    end

    test "unbounded rule (no COUNT, no UNTIL)" do
      sched = schedule("FREQ=DAILY", @start)

      assert {:error, %{code: "CRON-E006", detail: %{unbounded: true}}} =
               Projector.expand(sched, @horizon)
    end

    test "INTERVAL=0 (RW-06 adversarial input)" do
      sched = schedule("FREQ=DAILY;INTERVAL=0;COUNT=2", @start)

      assert {:error, %{code: "CRON-E006", detail: %{invalid_interval: "0"}}} =
               Projector.expand(sched, @horizon)
    end

    test "invalid BYDAY token" do
      sched = schedule("FREQ=WEEKLY;BYDAY=XX;COUNT=2", @start)

      assert {:error, %{code: "CRON-E006", detail: %{invalid_byday: "XX"}}} =
               Projector.expand(sched, @horizon)
    end

    test "out-of-range BYHOUR" do
      sched = schedule("FREQ=DAILY;BYHOUR=25;COUNT=2", @start)

      assert {:error, %{code: "CRON-E006", detail: %{invalid_byhour: "25"}}} =
               Projector.expand(sched, @horizon)
    end

    test "unknown RRULE part" do
      sched = schedule("FREQ=DAILY;COUNT=2;BYSETPOS=1", @start)

      assert {:error, %{code: "CRON-E006", detail: %{unknown_rrule_part: "BYSETPOS=1"}}} =
               Projector.expand(sched, @horizon)
    end

    test "duplicate RRULE part" do
      sched = schedule("FREQ=DAILY;FREQ=HOURLY;COUNT=2", @start)

      assert {:error, %{code: "CRON-E006", detail: %{duplicate_rrule_part: :freq}}} =
               Projector.expand(sched, @horizon)
    end

    test "BYHOUR incompatible with HOURLY and MINUTELY frequency" do
      for {rule, freq} <- [
            {"FREQ=HOURLY;BYHOUR=6;COUNT=2", :hourly},
            {"FREQ=MINUTELY;BYHOUR=6;COUNT=2", :minutely}
          ] do
        sched = schedule(rule, @start)

        assert {:error, %{code: "CRON-E006", detail: %{part: :by_hour, freq: ^freq}}} =
                 Projector.expand(sched, @horizon)
      end
    end

    test "BYMINUTE incompatible with MINUTELY" do
      sched = schedule("FREQ=MINUTELY;BYMINUTE=30;COUNT=2", @start)

      assert {:error, %{code: "CRON-E006", detail: %{part: :by_minute, freq: :minutely}}} =
               Projector.expand(sched, @horizon)
    end

    test "BYDAY incompatible with MONTHLY and HOURLY" do
      for {rule, freq} <- [
            {"FREQ=MONTHLY;BYDAY=MO;COUNT=2", :monthly},
            {"FREQ=HOURLY;BYDAY=MO;COUNT=2", :hourly}
          ] do
        sched = schedule(rule, @start)

        assert {:error, %{code: "CRON-E006", detail: %{part: :by_day, freq: ^freq}}} =
                 Projector.expand(sched, @horizon)
      end
    end

    test "unknown timezone string (RW-06 Mars/Olympus_Mons)" do
      sched = %{schedule("FREQ=DAILY;COUNT=2", @start) | tz: "Mars/Olympus_Mons"}

      assert {:error, %{code: "CRON-E006", detail: %{unknown_timezone: "Mars/Olympus_Mons"}}} =
               Projector.expand(sched, @horizon)
    end

    test "missing horizon_sec" do
      assert {:error, %{code: "CRON-E006", detail: %{missing_horizon: true}}} =
               Projector.expand(weekly_monday(2), [])
    end
  end

  describe "RED WITNESS CRON-E013: float syntax refuses in every time position" do
    test "float horizon_sec via expand" do
      assert {:error,
              %{
                code: "CRON-E013",
                reason: :refuse_precision_or_duration_violation,
                detail: %{field: :horizon_sec, value: 1_769_436_000.0}
              }} = Projector.expand(weekly_monday(2), horizon_sec: 1_769_436_000.0)
    end

    test "non-positive horizon bound" do
      for bad <- [0, -5] do
        assert {:error,
                %{
                  code: "CRON-E013",
                  detail: %{field: :horizon_sec, value: ^bad}
                }} = Projector.expand(weekly_monday(2), horizon_sec: bad)
      end
    end

    test "float start_utc_sec via expand" do
      sched = schedule("FREQ=DAILY;COUNT=2", 1_767_621_600.0)

      assert {:error,
              %{
                code: "CRON-E013",
                detail: %{field: :start_utc_sec, value: 1_767_621_600.0}
              }} = Projector.expand(sched, horizon_sec: 1_900_000_000)
    end

    test "float now_utc_sec via next_ticks (same public entry point as positives)" do
      assert {:error, %{code: "CRON-E013", detail: %{field: :now_utc_sec, value: 1.5}}} =
               Projector.next_ticks(weekly_monday(2), 1.5, horizon_sec: 1_769_436_000)
    end

    test "float INTERVAL and UNTIL syntax inside the RRULE string" do
      interval_sched = schedule("FREQ=DAILY;INTERVAL=1.5;COUNT=2", @monday_0600_pst)

      assert {:error, %{code: "CRON-E013", detail: %{field: :interval, value: "1.5"}}} =
               Projector.expand(interval_sched, horizon_sec: 1_900_000_000)

      until_sched = schedule("FREQ=DAILY;UNTIL=1767535200.5", 1_767_276_000)

      assert {:error, %{code: "CRON-E013", detail: %{field: :until, value: "1767535200.5"}}} =
               Projector.expand(until_sched, horizon_sec: 1_900_000_000)
    end
  end

  describe "next_ticks" do
    @ticks [1_767_621_600, 1_768_226_400, 1_768_831_200, 1_769_436_000]

    test "returns the ticks at or after now, in ascending order" do
      # the pinned expected tick list drives both the injected now and the
      # horizon so the attribute stays genuinely referenced
      assert {:ok, ticks} =
               Projector.next_ticks(weekly_monday(4), Enum.at(@ticks, 1),
                 horizon_sec: Enum.at(@ticks, -1)
               )

      assert ticks == Enum.drop(@ticks, 1)
    end

    test "a now after the whole horizon yields an empty, successful projection" do
      assert {:ok, []} =
               Projector.next_ticks(weekly_monday(2), 1_900_000_000, horizon_sec: 1_769_436_000)
    end

    test "expand refusals pass through next_ticks unchanged" do
      unbounded = schedule("FREQ=DAILY", @monday_0600_pst)

      assert {:error, %{code: "CRON-E006", detail: %{unbounded: true}}} =
               Projector.next_ticks(unbounded, 0, horizon_sec: 1_900_000_000)
    end
  end

  describe "RED WITNESS CRON-E010: invalid dst_policy enum" do
    test "an unknown policy atom refuses before expansion" do
      sched = schedule("FREQ=DAILY;COUNT=2", @monday_0600_pst, dst_policy: :fire_twice)

      assert {:error,
              %{
                code: "CRON-E010",
                reason: :refuse_dst_ambiguity_unhandled,
                detail: %{kind: :invalid_dst_policy, policy: :fire_twice}
              }} = Projector.expand(sched, horizon_sec: 1_900_000_000)
    end
  end
end
