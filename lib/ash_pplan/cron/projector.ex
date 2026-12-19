defmodule AshPPlan.Cron.Projector do
  @moduledoc """
  Deterministic bounded RFC 5545 recurrence projector
  (RFC-CRON-0001 Boundary 2, section 6.1 state `TICK_PROJECTED`).

  Given a schedule (an RFC 5545 `RRULE` string, an exact integer UTC anchor
  `start_utc_sec`, a pinned timezone, and an optional DST gap/fold policy),
  `expand/2` projects every canonical tick over an exact integer UTC-second
  horizon given as `opts[:horizon_sec]`, and `next_ticks/3` returns the
  ticks at or after a caller-supplied integer `now_utc_sec`. Both are pure:
  no wall-clock reads, no ambient timezone lookup, no floats.

  ## Bounded-expansion law (CRON-E006)

  An `RRULE` carrying neither `COUNT` nor `UNTIL` is refused before any
  expansion (RFC-CRON-0001 sections 3.2 and 9, CRON-E006, RW-06). `COUNT`
  counts *emitted* ticks (post DST resolution); `UNTIL` is an exact integer
  UTC epoch ceiling applied to each resolved tick. `opts[:horizon_sec]` is
  required, must be a positive exact integer UTC epoch second, and caps the
  projection independently of both.

  ## Time and precision law (CRON-E013)

  Every timestamp and bound (`start_utc_sec`, `now_utc_sec`, `horizon_sec`,
  `UNTIL`, `INTERVAL`, `COUNT`) must be exact integer syntax. Any
  floating-point spelling anywhere in those positions is refused
  (CRON-E013, RW-13). No float appears anywhere in this module.

  ## Timezone and DST law (CRON-E010)

  The only supported timezone is `America/Los_Angeles`, resolved against a
  pinned fixed-offset transition table (`la_transition_table/0`) covering
  the 2026-2029 PST/PDT transitions — spring forward on the second Sunday
  of March at 02:00 local standard (10:00:00 UTC), fall back on the first
  Sunday of November at 02:00 local daylight (09:00:00 UTC). No host-OS
  timezone database is consulted (Quiet-Host law, CRON-E002).

  A candidate tick landing in a spring-forward gap or an autumn fall-back
  fold is resolved strictly per the schedule's `:dst_policy`:

  | policy               | gap (wall time does not exist) | fold (wall time occurs twice) |
  |----------------------|--------------------------------|-------------------------------|
  | `:skip_gap`          | skip the tick                  | refusal (`policy_not_applicable`) |
  | `:shift_next_valid`  | fire at the gap end (03:00)    | refusal (`policy_not_applicable`) |
  | `:first_fold_only`   | refusal (`policy_not_applicable`) | first (PDT) occurrence     |
  | `:second_fold_only`  | refusal (`policy_not_applicable`) | second (PST) occurrence    |
  | `:refuse_ambiguous`  | refusal (`:gap`)               | refusal (`:fold`)             |
  | absent               | refusal (`missing_dst_policy`) | refusal (`missing_dst_policy`)|

  Any ambiguous tick the policy does not resolve is a typed refusal
  (CRON-E010, RW-10) that halts the whole projection fail-closed.

  ## Refusals

  Refusal shape follows the repository idiom:
  `{:error, %{code: "CRON-E0nn", reason: atom, detail: map()}}` with

  - `CRON-E006` `:refuse_invalid_or_unbounded_rrule` — malformed syntax,
    invalid timezone, unsupported part/frequency combination, missing
    bound, missing horizon, or horizon-table range breach.
  - `CRON-E010` `:refuse_dst_ambiguity_unhandled` — a gap/fold tick the
    policy refuses, an unknown policy, or a missing policy.
  - `CRON-E013` `:refuse_precision_or_duration_violation` — float syntax
    or a non-positive bound in a time field.
  """

  @la_tz "America/Los_Angeles"
  @max_periods 200_000
  @pst_sec 28_800
  @pdt_sec 25_200
  @weekdays [:mo, :tu, :we, :th, :fr, :sa, :su]
  @dst_policies [
    :skip_gap,
    :shift_next_valid,
    :first_fold_only,
    :second_fold_only,
    :refuse_ambiguous
  ]
  @fold_only_policies [:first_fold_only, :second_fold_only]
  @gap_only_policies [:skip_gap, :shift_next_valid]
  @freq_tokens %{
    "MINUTELY" => :minutely,
    "HOURLY" => :hourly,
    "DAILY" => :daily,
    "WEEKLY" => :weekly,
    "MONTHLY" => :monthly
  }
  @byday_tokens %{
    "MO" => :mo,
    "TU" => :tu,
    "WE" => :we,
    "TH" => :th,
    "FR" => :fr,
    "SA" => :sa,
    "SU" => :su
  }

  # America/Los_Angeles PST/PDT transition instants 2026-2029, as exact UTC
  # epoch seconds, computed by hand from the US federal rule: spring forward
  # on the second Sunday of March at 02:00 local standard (10:00:00 UTC),
  # fall back on the first Sunday of November at 02:00 local daylight
  # (09:00:00 UTC).
  #
  # Sundays (doomsday-anchored): second Sunday of March is 2026-03-08,
  # 2027-03-14, 2028-03-12, 2029-03-11; first Sunday of November is
  # 2026-11-01, 2027-11-07, 2028-11-05, 2029-11-04.
  @la_transitions [
    {2026, 1_772_964_000, 1_793_523_600},
    {2027, 1_805_018_400, 1_825_578_000},
    {2028, 1_836_468_000, 1_857_027_600},
    {2029, 1_867_917_600, 1_888_477_200}
  ]

  @la_transition_map Map.new(@la_transitions, fn {year, spring, fall} ->
                       {year, {spring, fall}}
                     end)
  @la_first_year hd(@la_transitions) |> elem(0)
  @la_last_year List.last(@la_transitions) |> elem(0)

  @typedoc "DST gap/fold resolution policy (RFC-CRON-0001 CRON-E010)."
  @type dst_policy ::
          :skip_gap
          | :shift_next_valid
          | :first_fold_only
          | :second_fold_only
          | :refuse_ambiguous

  @typedoc """
  A schedule is pure data: the RFC 5545 rule (with or without the leading
  `RRULE:` prefix), the exact integer UTC anchor, the pinned timezone, and
  the optional DST policy.
  """
  @type schedule :: %{
          required(:rrule) => String.t(),
          required(:start_utc_sec) => pos_integer(),
          required(:tz) => String.t(),
          optional(:dst_policy) => dst_policy()
        }

  @type tick :: pos_integer()
  @type refusal :: {:error, %{code: String.t(), reason: atom(), detail: map()}}

  @doc """
  The pinned America/Los_Angeles transition table as
  `{year, spring_forward_utc_sec, fall_back_utc_sec}` tuples, exact integer
  UTC epoch seconds for 2026-2029.

  ## Examples

      iex> {year, spring, fall} = List.first(AshPPlan.Cron.Projector.la_transition_table())
      iex> year
      2026
      iex> spring
      1772964000
      iex> fall
      1793523600

      iex> {year, spring, fall} = List.last(AshPPlan.Cron.Projector.la_transition_table())
      iex> year
      2029
      iex> spring
      1867917600
      iex> fall
      1888477200
  """
  @spec la_transition_table() :: [{2026..2029, pos_integer(), pos_integer()}]
  def la_transition_table, do: @la_transitions

  @doc """
  Projects every canonical tick of `schedule` with UTC second
  `<= opts[:horizon_sec]`, in ascending order.

  `opts[:horizon_sec]` is required and must be a positive exact integer UTC
  epoch second. The rule must be internally bounded (`COUNT` or `UNTIL`);
  all bounds apply simultaneously. Malformed rules are refused before any
  expansion, and any ambiguous tick the `:dst_policy` does not resolve
  refuses the whole projection fail-closed.

  ## Examples

      iex> schedule = %{
      ...>   rrule: "FREQ=WEEKLY;BYDAY=MO;COUNT=2",
      ...>   start_utc_sec: 1_767_621_600,
      ...>   tz: "America/Los_Angeles",
      ...>   dst_policy: :skip_gap
      ...> }
      iex> {:ok, ticks} = AshPPlan.Cron.Projector.expand(schedule, horizon_sec: 1_769_436_000)
      iex> ticks
      [1767621600, 1768226400]
  """
  @spec expand(term(), keyword()) :: {:ok, [tick()]} | refusal()
  def expand(schedule, opts \\ [])

  def expand(schedule, opts) when is_map(schedule) and is_list(opts) do
    with {:ok, horizon} <- validate_horizon(opts),
         # reads :dst_policy off the caller's map before validate_schedule/1
         # trims the schedule to its pinned fields
         {:ok, policy} <- validate_dst_policy(schedule),
         {:ok, schedule} <- validate_schedule(schedule),
         {:ok, rule} <- parse_rrule(schedule.rrule),
         :ok <- check_frequency_parts(rule),
         :ok <- check_bounded(rule) do
      run_expansion(rule, schedule, policy, horizon)
    end
  end

  def expand(schedule, _opts), do: e006(%{invalid_schedule: inspect(schedule)})

  @doc """
  Projects the ticks of `schedule` at or after `now_utc_sec` (inclusive),
  in ascending order, over `opts[:horizon_sec]`.

  `now_utc_sec` must be an exact integer UTC epoch second; a float refuses
  (CRON-E013). All `expand/2` refusals pass through unchanged.

  ## Examples

      iex> schedule = %{
      ...>   rrule: "FREQ=WEEKLY;BYDAY=MO;COUNT=4",
      ...>   start_utc_sec: 1_767_621_600,
      ...>   tz: "America/Los_Angeles",
      ...>   dst_policy: :skip_gap
      ...> }
      iex> {:ok, ticks} =
      ...>   AshPPlan.Cron.Projector.next_ticks(schedule, 1_768_226_400, horizon_sec: 1_769_436_000)
      iex> ticks
      [1768226400, 1768831200, 1769436000]
  """
  @spec next_ticks(term(), term(), keyword()) :: {:ok, [tick()]} | refusal()
  def next_ticks(schedule, now_utc_sec, opts \\ [])

  def next_ticks(schedule, now_utc_sec, opts) when is_list(opts) do
    with {:ok, now} <- validate_now(now_utc_sec),
         {:ok, ticks} <- expand(schedule, opts) do
      {:ok, Enum.filter(ticks, &(&1 >= now))}
    end
  end

  def next_ticks(_schedule, _now, opts), do: e006(%{invalid_opts: inspect(opts)})

  @doc """
  Parses an RFC 5545 `RRULE` body (with or without the leading `RRULE:`
  prefix) into the projector's internal rule map, refusing malformed syntax
  (CRON-E006) and float-syntax numerics (CRON-E013) before any expansion.

  Supported parts: `FREQ`, `INTERVAL`, `COUNT`, `UNTIL`, `BYHOUR`,
  `BYMINUTE`, `BYDAY`.

  ## Examples

      iex> {:ok, rule} = AshPPlan.Cron.Projector.parse_rrule("FREQ=DAILY;COUNT=3")
      iex> {rule.freq, rule.interval, rule.count}
      {:daily, 1, 3}

      iex> {:ok, rule} =
      ...>   AshPPlan.Cron.Projector.parse_rrule(
      ...>     "RRULE:FREQ=WEEKLY;BYDAY=MO,FR;BYHOUR=6;BYMINUTE=0;UNTIL=1767535200"
      ...>   )
      iex> rule.freq
      :weekly
      iex> rule.by_day
      [:mo, :fr]
      iex> {rule.by_hour, rule.by_minute, rule.until}
      {[6], [0], 1767535200}
  """
  @spec parse_rrule(term()) :: {:ok, map()} | refusal()
  def parse_rrule(rrule)

  def parse_rrule(rrule) when is_binary(rrule) do
    body =
      case rrule do
        "RRULE:" <> rest -> rest
        other -> other
      end

    initial = %{
      freq: nil,
      interval: 1,
      count: nil,
      until: nil,
      by_hour: nil,
      by_minute: nil,
      by_day: nil
    }

    body
    |> String.split(";", trim: true)
    |> Enum.reduce_while({:ok, initial, MapSet.new()}, fn part, {:ok, acc, seen} ->
      case String.split(part, "=", parts: 2) do
        [key, value] -> apply_part(String.upcase(key), String.upcase(value), acc, seen, part)
        _ -> {:halt, e006(%{malformed_rrule_part: part})}
      end
    end)
    |> case do
      {:ok, rule, _seen} -> {:ok, rule}
      refusal -> refusal
    end
  end

  def parse_rrule(rrule) when is_map(rrule), do: e006(%{invalid_rrule: inspect(rrule)})
  def parse_rrule(rrule), do: e006(%{invalid_rrule: rrule})

  # -- part parsing

  defp apply_part("FREQ", value, acc, seen, _part) do
    case Map.fetch(@freq_tokens, value) do
      {:ok, freq} -> put_part(acc, seen, :freq, freq)
      :error -> {:halt, e006(%{invalid_freq: value})}
    end
  end

  defp apply_part("INTERVAL", value, acc, seen, _part) do
    case exact_int(value) do
      {:ok, interval} when interval >= 1 -> put_part(acc, seen, :interval, interval)
      {:ok, _interval} -> {:halt, e006(%{invalid_interval: value})}
      {:error, :float_syntax} -> {:halt, e013(:interval, value)}
      {:error, _} -> {:halt, e006(%{invalid_interval: value})}
    end
  end

  defp apply_part("COUNT", value, acc, seen, _part) do
    case exact_int(value) do
      {:ok, count} when count >= 1 -> put_part(acc, seen, :count, count)
      {:ok, _count} -> {:halt, e006(%{invalid_count: value})}
      {:error, :float_syntax} -> {:halt, e013(:count, value)}
      {:error, _} -> {:halt, e006(%{invalid_count: value})}
    end
  end

  defp apply_part("UNTIL", value, acc, seen, _part) do
    case exact_int(value) do
      {:ok, until} -> put_part(acc, seen, :until, until)
      {:error, :float_syntax} -> {:halt, e013(:until, value)}
      {:error, _} -> {:halt, e006(%{invalid_until: value})}
    end
  end

  defp apply_part("BYHOUR", value, acc, seen, _part) do
    case int_list(value, 0, 23) do
      {:ok, hours} -> put_part(acc, seen, :by_hour, hours)
      :error -> {:halt, e006(%{invalid_byhour: value})}
    end
  end

  defp apply_part("BYMINUTE", value, acc, seen, _part) do
    case int_list(value, 0, 59) do
      {:ok, minutes} -> put_part(acc, seen, :by_minute, minutes)
      :error -> {:halt, e006(%{invalid_byminute: value})}
    end
  end

  defp apply_part("BYDAY", value, acc, seen, _part) do
    tokens = String.split(value, ",", trim: true)
    days = Enum.map(tokens, &Map.fetch(@byday_tokens, &1))

    if tokens != [] and Enum.all?(days, &match?({:ok, _}, &1)) do
      ordered =
        days
        |> Enum.map(fn {:ok, d} -> d end)
        |> Enum.uniq()
        |> Enum.sort_by(&weekday_index_of/1)

      put_part(acc, seen, :by_day, ordered)
    else
      {:halt, e006(%{invalid_byday: value})}
    end
  end

  defp apply_part(_key, _value, _acc, _seen, part),
    do: {:halt, e006(%{unknown_rrule_part: part})}

  defp put_part(acc, seen, key, value) do
    if MapSet.member?(seen, key) do
      {:halt, e006(%{duplicate_rrule_part: key})}
    else
      {:cont, {:ok, Map.put(acc, key, value), MapSet.put(seen, key)}}
    end
  end

  # "123" -> {:ok, 123}; "1.5"/"1e3" -> {:error, :float_syntax}; else {:error, :not_an_integer}
  defp exact_int(value) do
    cond do
      Regex.match?(~r/\A\d+\z/, value) -> {:ok, String.to_integer(value)}
      Regex.match?(~r/\A\d*\.\d+([eE][+-]?\d+)?\z/, value) -> {:error, :float_syntax}
      Regex.match?(~r/\A\d+[eE][+-]?\d+\z/, value) -> {:error, :float_syntax}
      true -> {:error, :not_an_integer}
    end
  end

  defp int_list(value, min, max) do
    tokens = String.split(value, ",", trim: true)
    parsed = Enum.map(tokens, &exact_int(&1))

    cond do
      tokens == [] or not Enum.all?(parsed, &match?({:ok, _}, &1)) ->
        :error

      true ->
        ints = Enum.map(parsed, fn {:ok, i} -> i end)

        if Enum.all?(ints, &(&1 >= min and &1 <= max)),
          do: {:ok, ints |> Enum.uniq() |> Enum.sort()},
          else: :error
    end
  end

  # -- static validation

  defp validate_horizon(opts) do
    if Keyword.keyword?(opts) do
      case Keyword.fetch(opts, :horizon_sec) do
        {:ok, horizon} when is_integer(horizon) and horizon > 0 -> {:ok, horizon}
        {:ok, horizon} -> e013(:horizon_sec, horizon)
        :error -> e006(%{missing_horizon: true})
      end
    else
      e006(%{invalid_opts: opts})
    end
  end

  defp validate_now(now) when is_integer(now), do: {:ok, now}
  defp validate_now(now), do: e013(:now_utc_sec, now)

  defp validate_dst_policy(schedule) do
    policy = Map.get(schedule, :dst_policy)

    if is_nil(policy) or policy in @dst_policies do
      {:ok, policy}
    else
      e010(%{kind: :invalid_dst_policy, policy: policy})
    end
  end

  defp validate_schedule(schedule) do
    rrule = Map.get(schedule, :rrule)
    start_utc_sec = Map.get(schedule, :start_utc_sec)
    tz = Map.get(schedule, :tz)

    cond do
      not is_binary(rrule) ->
        e006(%{invalid_schedule: %{cause: :rrule}})

      is_float(start_utc_sec) ->
        e013(:start_utc_sec, start_utc_sec)

      not is_integer(start_utc_sec) ->
        e013(:start_utc_sec, start_utc_sec)

      start_utc_sec < 0 ->
        e006(%{invalid_schedule: %{cause: :negative_start_utc_sec}})

      not is_binary(tz) ->
        e006(%{invalid_schedule: %{cause: :tz}})

      tz != @la_tz ->
        e006(%{unknown_timezone: tz})

      true ->
        {:ok, %{rrule: rrule, start_utc_sec: start_utc_sec, tz: tz}}
    end
  end

  defp check_frequency_parts(rule) do
    cond do
      is_nil(rule.freq) ->
        e006(%{missing_freq: true})

      rule.by_hour != nil and rule.freq in [:minutely, :hourly] ->
        e006(%{part: :by_hour, freq: rule.freq, cause: :incompatible})

      rule.by_minute != nil and rule.freq == :minutely ->
        e006(%{part: :by_minute, freq: rule.freq, cause: :incompatible})

      rule.by_day != nil and rule.freq not in [:weekly, :daily] ->
        e006(%{part: :by_day, freq: rule.freq, cause: :incompatible})

      true ->
        :ok
    end
  end

  defp check_bounded(%{count: nil, until: nil}), do: e006(%{unbounded: true})
  defp check_bounded(_rule), do: :ok

  # -- expansion

  defp run_expansion(rule, schedule, policy, horizon) do
    case offset_for_utc(schedule.start_utc_sec) do
      {:ok, offset} ->
        anchor_naive = schedule.start_utc_sec + offset
        walk(rule, anchor_naive, policy, horizon, 0, [], rule.count)

      refusal ->
        refusal
    end
  end

  defp walk(_rule, _anchor, _policy, _horizon, k, _acc, _count_left)
       when k > @max_periods do
    e006(%{expansion_cap_exceeded: @max_periods})
  end

  defp walk(rule, anchor, policy, horizon, k, acc, count_left) do
    if not is_nil(count_left) and count_left <= 0 do
      {:ok, Enum.reverse(acc)}
    else
      {raw_min, candidates} = period_candidates(rule, anchor, k)
      # Candidates live in naive-local seconds. In America/Los_Angeles, UTC >= naive - @pdt_sec
      # for every transition (including :shift_next_valid), so horizon - @pdt_sec is exact.
      bound_naive = horizon - @pdt_sec

      cond do
        is_nil(raw_min) ->
          walk(rule, anchor, policy, horizon, k + 1, acc, count_left)

        raw_min > bound_naive ->
          {:ok, Enum.reverse(acc)}

        true ->
          case emit(candidates, policy, horizon, rule.until, acc, count_left) do
            {:ok, acc, count_left} ->
              walk(rule, anchor, policy, horizon, k + 1, acc, count_left)

            refusal ->
              refusal
          end
      end
    end
  end

  # COUNT is exhausted: nothing further in this (or any later) period emits.
  defp emit(_rest, _policy, _horizon, _until, acc, count_left)
       when not is_nil(count_left) and count_left <= 0,
       do: {:ok, acc, count_left}

  defp emit([], _policy, _horizon, _until, acc, count_left), do: {:ok, acc, count_left}

  defp emit([naive | rest], policy, horizon, until, acc, count_left) do
    case resolve_tick(naive, policy) do
      {:ok, utc} ->
        if utc <= horizon and (is_nil(until) or utc <= until) do
          emit(rest, policy, horizon, until, [utc | acc], dec_count(count_left))
        else
          emit(rest, policy, horizon, until, acc, count_left)
        end

      :skip ->
        emit(rest, policy, horizon, until, acc, count_left)

      {:error, _refusal} = refusal ->
        refusal
    end
  end

  defp dec_count(nil), do: nil
  defp dec_count(count), do: count - 1

  # Candidate naive-local seconds for period `k` (0-based), ascending, with
  # candidates before the anchor dropped. `raw_min` is the period's earliest
  # candidate before filtering (nil when the period yields no day at all,
  # e.g. a monthly rule anchored on the 31st meeting February).
  defp period_candidates(rule, anchor, k) do
    day0 = div(anchor, 86_400)
    wd0 = weekday_index(day0)
    anchor_h = anchor |> rem(86_400) |> div(3600)
    anchor_mi = anchor |> rem(3600) |> div(60)
    anchor_s = rem(anchor, 60)
    {anchor_y, anchor_m, anchor_d} = civil_from_days(day0)
    interval = rule.interval

    case rule.freq do
      :minutely ->
        n = div(anchor, 60) * 60 + k * interval * 60

        candidates =
          if is_nil(rule.by_hour) or hour_of(n) in rule.by_hour, do: [n], else: []

        {n, Enum.filter(candidates, &(&1 >= anchor))}

      :hourly ->
        hour0 = div(anchor, 3600) + k * interval
        minutes = rule.by_minute || [anchor_mi]

        candidates =
          for m <- minutes do
            hour0 * 3600 + m * 60 + anchor_s
          end
          |> Enum.sort()
          |> Enum.filter(&(&1 >= anchor))

        {hour0 * 3600, candidates}

      :daily ->
        day = day0 + k * interval
        raw = day * 86_400

        if rule.by_day && weekday_index(day) not in day_indices(rule.by_day) do
          {raw, []}
        else
          {raw, tod_candidates(day, rule, anchor_h, anchor_mi, anchor_s, anchor)}
        end

      :weekly ->
        monday = day0 - wd0 + k * interval * 7
        raw = monday * 86_400
        wanted = rule.by_day || [Enum.at(@weekdays, wd0)]

        candidates =
          for i <- 0..6,
              day = monday + i,
              weekday_index(day) in day_indices(wanted),
              tod = tod_candidates(day, rule, anchor_h, anchor_mi, anchor_s, anchor),
              tod != [],
              reduce: [] do
            acc -> acc ++ tod
          end

        {raw, candidates}

      :monthly ->
        month0 = anchor_y * 12 + (anchor_m - 1) + k * interval
        y = div(month0, 12)
        m = rem(month0, 12) + 1

        if anchor_d > days_in_month(y, m) do
          {nil, []}
        else
          day = days_from_civil(y, m, anchor_d)
          raw = day * 86_400
          {raw, tod_candidates(day, rule, anchor_h, anchor_mi, anchor_s, anchor)}
        end
    end
  end

  defp tod_candidates(day, rule, anchor_h, anchor_mi, anchor_s, anchor) do
    hours = rule.by_hour || [anchor_h]
    minutes = rule.by_minute || [anchor_mi]

    for h <- hours, m <- minutes do
      day * 86_400 + h * 3600 + m * 60 + anchor_s
    end
    |> Enum.sort()
    |> Enum.filter(&(&1 >= anchor))
  end

  defp day_indices(atoms), do: Enum.map(atoms, &weekday_index_of/1)
  defp weekday_index_of(atom), do: Enum.find_index(@weekdays, &(&1 == atom))
  defp hour_of(naive), do: naive |> rem(86_400) |> div(3600)

  # -- DST resolution (America/Los_Angeles, pinned table)

  # Resolves a candidate naive-local second to an exact UTC second:
  # `{:ok, utc_sec}` | `:skip` | `{:error, refusal}`.
  #
  # Gap region  : naive in [spring - @pst_sec, spring - @pdt_sec)  (02:00-03:00)
  # Fold region : naive in [fall   - @pst_sec, fall   - @pdt_sec)  (01:00-02:00)
  # PDT region  : naive in [spring - @pdt_sec, fall   - @pst_sec)
  defp resolve_tick(naive, policy) do
    {year, _, _} = civil_from_days(div(naive, 86_400))

    case Map.fetch(@la_transition_map, year) do
      {:ok, {spring, fall}} ->
        cond do
          naive >= spring - @pst_sec and naive < spring - @pdt_sec ->
            resolve_gap(naive, policy, spring)

          naive >= fall - @pst_sec and naive < fall - @pdt_sec ->
            resolve_fold(naive, policy)

          naive >= spring - @pdt_sec and naive < fall - @pst_sec ->
            {:ok, naive + @pdt_sec}

          true ->
            {:ok, naive + @pst_sec}
        end

      :error ->
        e006(%{
          timezone_table_range_exceeded: %{
            year: year,
            supported_years: [@la_first_year, @la_last_year]
          }
        })
    end
  end

  defp resolve_gap(_naive, :skip_gap, _spring), do: :skip

  # The wall clock jumps 02:00 -> 03:00; the first valid instant after the
  # gap is 03:00 PDT, whose UTC second is exactly the spring transition.
  defp resolve_gap(_naive, :shift_next_valid, spring), do: {:ok, spring}

  defp resolve_gap(naive, :refuse_ambiguous, _spring),
    do: e010(%{kind: :gap, naive_utc_sec: naive, policy: :refuse_ambiguous})

  defp resolve_gap(naive, policy, _spring) when policy in @fold_only_policies,
    do: e010(%{kind: :policy_not_applicable, policy: policy, naive_utc_sec: naive})

  defp resolve_gap(naive, nil, _spring),
    do: e010(%{kind: :gap, missing_dst_policy: true, naive_utc_sec: naive})

  defp resolve_fold(naive, :first_fold_only), do: {:ok, naive + @pdt_sec}
  defp resolve_fold(naive, :second_fold_only), do: {:ok, naive + @pst_sec}

  defp resolve_fold(naive, :refuse_ambiguous),
    do: e010(%{kind: :fold, naive_utc_sec: naive, policy: :refuse_ambiguous})

  defp resolve_fold(naive, policy) when policy in @gap_only_policies,
    do: e010(%{kind: :policy_not_applicable, policy: policy, naive_utc_sec: naive})

  defp resolve_fold(naive, nil),
    do: e010(%{kind: :fold, missing_dst_policy: true, naive_utc_sec: naive})

  # Offset (seconds east of UTC) of a *UTC* instant under the pinned table:
  # -25200 (PDT) between the transitions, -28800 (PST) otherwise.
  defp offset_for_utc(utc_sec) do
    {year, _, _} = civil_from_days(div(utc_sec, 86_400))

    case Map.fetch(@la_transition_map, year) do
      {:ok, {spring, fall}} when utc_sec >= spring and utc_sec < fall ->
        {:ok, -@pdt_sec}

      {:ok, _transitions} ->
        {:ok, -@pst_sec}

      :error ->
        e006(%{
          timezone_table_range_exceeded: %{
            year: year,
            supported_years: [@la_first_year, @la_last_year]
          }
        })
    end
  end

  # -- civil calendar arithmetic (pure integer, Howard Hinnant's algorithms)

  @spec days_from_civil(integer(), 1..12, 1..31) :: integer()
  defp days_from_civil(y, m, d) do
    y = if m <= 2, do: y - 1, else: y
    era = div(y, 400)
    yoe = y - era * 400
    doy = div(153 * (m + if(m > 2, do: -3, else: 9)) + 2, 5) + d - 1
    doe = yoe * 365 + div(yoe, 4) - div(yoe, 100) + doy
    era * 146_097 + doe - 719_468
  end

  @spec civil_from_days(integer()) :: {integer(), 1..12, 1..31}
  defp civil_from_days(z) do
    z = z + 719_468
    era = div(z, 146_097)
    doe = z - era * 146_097
    yoe = div(doe - div(doe, 1460) + div(doe, 36524) - div(doe, 146_096), 365)
    y = yoe + era * 400
    doy = doe - (365 * yoe + div(yoe, 4) - div(yoe, 100))
    mp = div(5 * doy + 2, 153)
    d = doy - div(153 * mp + 2, 5) + 1
    m = if mp < 10, do: mp + 3, else: mp - 9
    y = if m <= 2, do: y + 1, else: y
    {y, m, d}
  end

  defp days_in_month(y, 2) do
    if rem(y, 4) == 0 and (rem(y, 100) != 0 or rem(y, 400) == 0), do: 29, else: 28
  end

  defp days_in_month(_y, m) when m in [4, 6, 9, 11], do: 30
  defp days_in_month(_y, _m), do: 31

  # 0 = Monday. 1970-01-01 was a Thursday (index 3).
  defp weekday_index(days), do: rem(days + 3, 7)

  # -- refusal shaping (repository idiom: {:error, %{code, reason, detail}})

  defp e006(detail),
    do: {:error, %{code: "CRON-E006", reason: :refuse_invalid_or_unbounded_rrule, detail: detail}}

  defp e010(detail),
    do: {:error, %{code: "CRON-E010", reason: :refuse_dst_ambiguity_unhandled, detail: detail}}

  defp e013(field, value),
    do:
      {:error,
       %{
         code: "CRON-E013",
         reason: :refuse_precision_or_duration_violation,
         detail: %{field: field, value: value}
       }}
end
