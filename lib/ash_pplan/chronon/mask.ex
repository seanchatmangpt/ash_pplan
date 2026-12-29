defmodule AshPPlan.Chronon.Tzif do
  @moduledoc """
  Pure-Elixir RFC 9636 binary TZif v2/v3 parser and SHA-512 pin verifier (`0xE88A`,
  `0xE888` DST gap, `0xE889` DST fold). Bit-exact counterpart to `affidavit-core::chronon::TzifSlice`.
  """

  defstruct [:transitions, :type_indices, :utoffs, :timecnt, :typecnt, :ni_sha512]

  @type t :: %__MODULE__{
          transitions: tuple(),
          type_indices: tuple(),
          utoffs: tuple(),
          timecnt: non_neg_integer(),
          typecnt: pos_integer(),
          ni_sha512: String.t()
        }

  @spec hash_ni_sha512(binary()) :: String.t()
  def hash_ni_sha512(bytes) when is_binary(bytes) do
    "ni:///sha-512;" <> Base.url_encode64(:crypto.hash(:sha512, bytes), padding: false)
  end

  @spec parse(binary(), String.t() | nil) :: {:ok, t()} | {:error, atom()}
  def parse(data, expected_pin \\ nil)

  def parse(data, expected_pin) when is_binary(data) do
    actual_pin = hash_ni_sha512(data)

    cond do
      expected_pin != nil and (not is_binary(expected_pin) or not (byte_size(expected_pin) == byte_size(actual_pin) and :crypto.hash_equals(expected_pin, actual_pin))) ->
        {:error, :"0xE88A"}

      byte_size(data) < 44 ->
        {:error, :"0xE88A"}

      true ->
        case data do
          <<"TZif", ver, _reserved::binary-size(15), v1_isut::big-unsigned-32,
            v1_isstd::big-unsigned-32, v1_leap::big-unsigned-32, v1_time::big-unsigned-32,
            v1_type::big-unsigned-32, v1_char::big-unsigned-32, _rest::binary>>
          when ver in [?2, ?3] ->
            v2_off =
              44 + v1_time * 5 + v1_type * 6 + v1_char + v1_leap * 8 + v1_isstd + v1_isut

            parse_v2_block(data, v2_off, actual_pin)

          _ ->
            {:error, :"0xE88A"}
        end
    end
  end

  def parse(_other, _expected_pin), do: {:error, :"0xE88A"}

  defp parse_v2_block(data, v2_off, actual_pin) do
    if v2_off + 44 > byte_size(data) do
      {:error, :"0xE88A"}
    else
      case binary_part(data, v2_off, byte_size(data) - v2_off) do
        <<"TZif", ver, _res::binary-size(15), _isut::big-unsigned-32, _isstd::big-unsigned-32,
          _leap::big-unsigned-32, timecnt::big-unsigned-32, typecnt::big-unsigned-32,
          _char::big-unsigned-32, body::binary>>
        when ver in [?2, ?3] ->
          trans_len = timecnt * 8
          ttinfo_len = typecnt * 6

          if typecnt == 0 or trans_len + timecnt + ttinfo_len > byte_size(body) do
            {:error, :"0xE88A"}
          else
            <<trans_bin::binary-size(^trans_len), idx_bin::binary-size(^timecnt),
              tt_bin::binary-size(^ttinfo_len), _tail::binary>> = body

            trans_list = for(<<t::big-signed-64 <- trans_bin>>, do: t)
            idx_list = for(<<i::unsigned-8 <- idx_bin>>, do: i)

            utoffs =
              for(<<u::big-signed-32, _isdst::8, _des::8 <- tt_bin>>, do: u) |> List.to_tuple()

            if Enum.all?(idx_list, &(&1 < typecnt)) and strictly_ascending?(trans_list) do
              {:ok,
               %__MODULE__{
                 transitions: List.to_tuple(trans_list),
                 type_indices: List.to_tuple(idx_list),
                 utoffs: utoffs,
                 timecnt: timecnt,
                 typecnt: typecnt,
                 ni_sha512: actual_pin
               }}
            else
              {:error, :"0xE88A"}
            end
          end

        _ ->
          {:error, :"0xE88A"}
      end
    end
  end

  defp strictly_ascending?([]), do: true
  defp strictly_ascending?([_]), do: true
  defp strictly_ascending?([a, b | rest]), do: a < b and strictly_ascending?([b | rest])

  @spec utc_offset_at(t(), integer()) :: {:ok, integer()} | {:error, atom()}
  def utc_offset_at(%__MODULE__{timecnt: 0, utoffs: utoffs}, _unix_sec) do
    {:ok, elem(utoffs, 0)}
  end

  def utc_offset_at(
        %__MODULE__{transitions: trans, type_indices: idxs, utoffs: utoffs, timecnt: n},
        unix_sec
      ) do
    if unix_sec < elem(trans, 0) do
      {:ok, elem(utoffs, 0)}
    else
      lo = bsearch_le(trans, unix_sec, 0, n)
      tidx = elem(idxs, lo)
      {:ok, elem(utoffs, tidx)}
    end
  end

  defp bsearch_le(_trans, _target, lo, hi) when lo + 1 >= hi, do: lo

  defp bsearch_le(trans, target, lo, hi) do
    mid = lo + div(hi - lo, 2)

    if elem(trans, mid) <= target do
      bsearch_le(trans, target, mid, hi)
    else
      bsearch_le(trans, target, lo, mid)
    end
  end

  @spec local_to_utc(t(), integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, integer()} | {:error, atom()}
  def local_to_utc(%__MODULE__{} = tz, local_sec, gap_policy, fold_policy) do
    {:ok, o_before} = utc_offset_at(tz, local_sec - 86_400)
    {:ok, o_mid} = utc_offset_at(tz, local_sec)
    {:ok, o_after} = utc_offset_at(tz, local_sec + 86_400)

    matches =
      [o_before, o_mid, o_after]
      |> Enum.reduce([], fn off, acc ->
        cand_u = local_sec - off
        {:ok, actual_off} = utc_offset_at(tz, cand_u)

        if actual_off == off and cand_u not in acc do
          [cand_u | acc]
        else
          acc
        end
      end)
      |> Enum.sort()

    case matches do
      [single] ->
        {:ok, single}

      [earlier, later | _] ->
        case fold_policy do
          1 -> {:ok, earlier}
          2 -> {:ok, later}
          _ -> {:error, :"0xE889"}
        end

      [] ->
        case gap_policy do
          2 ->
            base_u = local_sec - o_after
            idx = bsearch_ge(tz.transitions, base_u, 0, tz.timecnt)

            if idx < tz.timecnt do
              {:ok, elem(tz.transitions, idx)}
            else
              {:ok, local_sec - o_after}
            end

          _ ->
            {:error, :"0xE888"}
        end
    end
  end

  defp bsearch_ge(_trans, _target, lo, hi) when lo >= hi, do: lo

  defp bsearch_ge(trans, target, lo, hi) do
    mid = lo + div(hi - lo, 2)

    if elem(trans, mid) < target do
      bsearch_ge(trans, target, mid + 1, hi)
    else
      bsearch_ge(trans, target, lo, mid)
    end
  end
end

defmodule AshPPlan.Chronon.Mask do
  @moduledoc """
  Pure-Elixir Ring 1 counterpart to Ring 0 `affidavit-core::chronon` (`24B CronMask5`,
  `32B CronMask6`, Neri-Schneider EAF civil calendar math, and branchless bitmask
  next-tick stepping). Refuses 16-byte lossy masks (`0xE887`), impossible dates
  (`Feb 30`, `SKIP` without `RSCALE`, undeclared DOM/DOW -> `0xE887`), and post-May 20,
  2027 Continuous UTC `:60` leap-second predictions (`0xE88B`).
  """

  import Bitwise

  alias AshPPlan.Chronon.Tzif

  @dom_dow_union 1
  @dom_dow_intersect 2

  @dst_gap_refuse 0
  @dst_gap_skip 1
  @dst_gap_shift_forward 2

  @dst_fold_refuse 0
  @dst_fold_earlier 1
  @dst_fold_later 2

  @flag_rscale 0x01
  @flag_skip 0x02
  @flag_unseparated_tai 0x04

  @continuous_utc_cutover_unix_sec 1_810_771_200
  @horizon_years_max 400

  defstruct seconds: 1,
            minutes: 1,
            hours: 1,
            dom: 0xFFFF_FFFE,
            months: 0x1FFE,
            dow: 0x7F,
            dom_dow_op: @dom_dow_union,
            dst_policy: 0x06,
            flags: 0,
            reserved: 0

  @type t :: %__MODULE__{
          seconds: non_neg_integer(),
          minutes: non_neg_integer(),
          hours: non_neg_integer(),
          dom: non_neg_integer(),
          months: non_neg_integer(),
          dow: non_neg_integer(),
          dom_dow_op: non_neg_integer(),
          dst_policy: non_neg_integer(),
          flags: non_neg_integer(),
          reserved: non_neg_integer()
        }

  def dom_dow_union, do: @dom_dow_union
  def dom_dow_intersect, do: @dom_dow_intersect
  def dst_gap_refuse, do: @dst_gap_refuse
  def dst_gap_skip, do: @dst_gap_skip
  def dst_gap_shift_forward, do: @dst_gap_shift_forward
  def dst_fold_refuse, do: @dst_fold_refuse
  def dst_fold_earlier, do: @dst_fold_earlier
  def dst_fold_later, do: @dst_fold_later
  def flag_rscale, do: @flag_rscale
  def flag_skip, do: @flag_skip
  def flag_unseparated_tai, do: @flag_unseparated_tai
  def continuous_utc_cutover_unix_sec, do: @continuous_utc_cutover_unix_sec

  @spec pack_dst_policy(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def pack_dst_policy(gap_policy, fold_policy) do
    (gap_policy &&& 0x03) ||| (fold_policy &&& 0x03) <<< 2
  end

  @spec gap_policy_of(non_neg_integer()) :: non_neg_integer()
  def gap_policy_of(dst_policy), do: dst_policy &&& 0x03

  @spec fold_policy_of(non_neg_integer()) :: non_neg_integer()
  def fold_policy_of(dst_policy), do: dst_policy >>> 2 &&& 0x03

  @spec encode_mask5(t()) :: {:ok, <<_::192>>} | {:error, atom()}
  def encode_mask5(%__MODULE__{} = m) do
    with :ok <- validate_mask6(%{m | seconds: 1}) do
      {:ok,
       <<m.minutes::little-unsigned-64, m.hours::little-unsigned-32, m.dom::little-unsigned-32,
         m.months::little-unsigned-16, m.dow::unsigned-8, m.dom_dow_op::unsigned-8,
         m.dst_policy::unsigned-8, m.flags::unsigned-8, m.reserved::little-unsigned-16>>}
    end
  end

  @spec encode_mask6(t()) :: {:ok, <<_::256>>} | {:error, atom()}
  def encode_mask6(%__MODULE__{} = m) do
    with :ok <- validate_mask6(m) do
      {:ok,
       <<m.seconds::little-unsigned-64, m.minutes::little-unsigned-64,
         m.hours::little-unsigned-32, m.dom::little-unsigned-32, m.months::little-unsigned-16,
         m.dow::unsigned-8, m.dom_dow_op::unsigned-8, m.dst_policy::unsigned-8,
         m.flags::unsigned-8, m.reserved::little-unsigned-16>>}
    end
  end

  @doc "Decode 24-byte `CronMask5` or 32-byte `CronMask6`; refuse 16-byte lossy masks (`0xE887`)."
  @spec decode_wire(binary()) :: {:ok, t()} | {:error, atom()}
  def decode_wire(<<_::binary-size(16)>>), do: {:error, :"0xE887"}

  def decode_wire(
        <<minutes::little-unsigned-64, hours::little-unsigned-32, dom::little-unsigned-32,
          months::little-unsigned-16, dow::unsigned-8, dom_dow_op::unsigned-8,
          dst_policy::unsigned-8, flags::unsigned-8, reserved::little-unsigned-16>>
      ) do
    m = %__MODULE__{
      seconds: 1,
      minutes: minutes,
      hours: hours,
      dom: dom,
      months: months,
      dow: dow,
      dom_dow_op: dom_dow_op,
      dst_policy: dst_policy,
      flags: flags,
      reserved: reserved
    }

    with :ok <- validate_mask6(m), do: {:ok, m}
  end

  def decode_wire(
        <<seconds::little-unsigned-64, minutes::little-unsigned-64, hours::little-unsigned-32,
          dom::little-unsigned-32, months::little-unsigned-16, dow::unsigned-8,
          dom_dow_op::unsigned-8, dst_policy::unsigned-8, flags::unsigned-8,
          reserved::little-unsigned-16>>
      ) do
    m = %__MODULE__{
      seconds: seconds,
      minutes: minutes,
      hours: hours,
      dom: dom,
      months: months,
      dow: dow,
      dom_dow_op: dom_dow_op,
      dst_policy: dst_policy,
      flags: flags,
      reserved: reserved
    }

    with :ok <- validate_mask6(m), do: {:ok, m}
  end

  def decode_wire(_other), do: {:error, :"0xE887"}

  @spec is_leap_year(integer()) :: boolean()
  def is_leap_year(year) do
    (rem(year, 4) == 0 and rem(year, 100) != 0) or rem(year, 400) == 0
  end

  @spec days_in_month(integer(), integer()) :: non_neg_integer()
  def days_in_month(_year, m) when m in [1, 3, 5, 7, 8, 10, 12], do: 31
  def days_in_month(_year, m) when m in [4, 6, 9, 11], do: 30
  def days_in_month(year, 2), do: if(is_leap_year(year), do: 29, else: 28)
  def days_in_month(_year, _m), do: 0

  defp max_days_in_month(m) when m in [1, 3, 5, 7, 8, 10, 12], do: 31
  defp max_days_in_month(m) when m in [4, 6, 9, 11], do: 30
  defp max_days_in_month(2), do: 29
  defp max_days_in_month(_), do: 0

  @doc "Neri-Schneider Euclidean Affine Function: Unix days -> `{year, month, day, dow_sun0}`."
  @spec unix_days_to_civil(integer()) ::
          {integer(), pos_integer(), pos_integer(), non_neg_integer()}
  def unix_days_to_civil(z) do
    n = z + 719_468
    era = Integer.floor_div(n, 146_097)
    doe = Integer.mod(n, 146_097)
    yoe = div(doe - div(doe, 1_460) + div(doe, 36_524) - div(doe, 146_096), 365)
    doy = doe - (365 * yoe + div(yoe, 4) - div(yoe, 100))
    mp = div(5 * doy + 2, 153)
    day = doy - div(153 * mp + 2, 5) + 1
    month = if mp < 10, do: mp + 3, else: mp - 9
    year = yoe + era * 400 + if(month <= 2, do: 1, else: 0)
    dow = Integer.mod(z + 4, 7)
    {year, month, day, dow}
  end

  @doc "Neri-Schneider Euclidean Affine Function: civil `{year, month, day}` -> Unix days."
  @spec civil_to_unix_days(integer(), integer(), integer()) :: {:ok, integer()} | {:error, atom()}
  def civil_to_unix_days(year, month, day) when month >= 1 and month <= 12 do
    dim = days_in_month(year, month)

    if day >= 1 and day <= dim do
      y = year - if(month <= 2, do: 1, else: 0)
      era = Integer.floor_div(y, 400)
      yoe = Integer.mod(y, 400)
      m_adj = if month > 2, do: month - 3, else: month + 9
      doy = div(153 * m_adj + 2, 5) + day - 1
      doe = yoe * 365 + div(yoe, 4) - div(yoe, 100) + doy
      {:ok, era * 146_097 + doe - 719_468}
    else
      {:error, :"0xE887"}
    end
  end

  def civil_to_unix_days(_year, _month, _day), do: {:error, :"0xE887"}

  @spec validate_mask6(t()) :: :ok | {:error, atom()}
  def validate_mask6(%__MODULE__{} = m) do
    cond do
      m.reserved != 0 ->
        {:error, :"0xE887"}

      (m.flags &&& @flag_unseparated_tai) != 0 ->
        {:error, :"0xE88B"}

      (m.flags &&& @flag_skip) != 0 and (m.flags &&& @flag_rscale) == 0 ->
        {:error, :"0xE887"}

      m.dom_dow_op not in [@dom_dow_union, @dom_dow_intersect] ->
        {:error, :"0xE887"}

      m.seconds == 0 or m.minutes == 0 or m.hours == 0 or m.dom == 0 or m.months == 0 or
          m.dow == 0 ->
        {:error, :"0xE887"}

      m.seconds >>> 61 != 0 or m.minutes >>> 60 != 0 or m.hours >>> 24 != 0 or
        (m.dom &&& 1) != 0 or m.dom >>> 32 != 0 or (m.months &&& 1) != 0 or m.months >>> 13 != 0 or
          m.dow >>> 7 != 0 ->
        {:error, :"0xE887"}

      not any_valid_month_day?(m.months, m.dom, 1) ->
        {:error, :"0xE887"}

      true ->
        :ok
    end
  end

  defp any_valid_month_day?(_months, _dom, month) when month > 12, do: false

  defp any_valid_month_day?(months, dom, month) do
    if (months &&& 1 <<< month) != 0 do
      max_d = max_days_in_month(month)

      valid_day_mask =
        if max_d == 31, do: 0xFFFF_FFFE, else: (1 <<< (max_d + 1)) - 1 &&& bnot(1)

      if (dom &&& valid_day_mask) != 0 do
        true
      else
        any_valid_month_day?(months, dom, month + 1)
      end
    else
      any_valid_month_day?(months, dom, month + 1)
    end
  end

  @spec next_tick_in_zone(t(), Tzif.t(), integer()) :: {:ok, integer()} | {:error, atom()}
  def next_tick_in_zone(%__MODULE__{} = mask, %Tzif{} = tz, after_utc)
      when is_integer(after_utc) do
    with :ok <- validate_mask6(mask) do
      if (mask.seconds &&& 1 <<< 60) != 0 and after_utc >= @continuous_utc_cutover_unix_sec do
        {:error, :"0xE88B"}
      else
        sec_mask = mask.seconds &&& 0x0FFF_FFFF_FFFF_FFFF

        if sec_mask == 0 do
          {:error, :"0xE88B"}
        else
          gap_pol = gap_policy_of(mask.dst_policy)
          fold_pol = fold_policy_of(mask.dst_policy)
          start_utc = after_utc + 1
          {:ok, start_off} = Tzif.utc_offset_at(tz, start_utc)
          local_cursor = start_utc + start_off
          {start_year, _, _, _} = unix_days_to_civil(Integer.floor_div(local_cursor, 86_400))
          max_year = start_year + @horizon_years_max

          case resolve_loop(
                 mask,
                 sec_mask,
                 tz,
                 after_utc,
                 local_cursor,
                 max_year,
                 gap_pol,
                 fold_pol,
                 0
               ) do
            {:ok, utc_t} ->
              if (mask.seconds &&& 1 <<< 60) != 0 and utc_t >= @continuous_utc_cutover_unix_sec do
                {:error, :"0xE88B"}
              else
                {:ok, utc_t}
              end

            {:error, _} = err ->
              err
          end
        end
      end
    end
  end

  defp resolve_loop(_mask, _sec_mask, _tz, _after_utc, _local_cursor, _max_year, _gap, _fold, 8),
    do: {:error, :"0xE88F"}

  defp resolve_loop(mask, sec_mask, tz, after_utc, local_cursor, max_year, gap_pol, fold_pol, att) do
    case find_next_local_match(mask, sec_mask, local_cursor, max_year) do
      {:ok, matched_local} ->
        case Tzif.local_to_utc(tz, matched_local, gap_pol, fold_pol) do
          {:ok, utc_t} when utc_t > after_utc ->
            {:ok, utc_t}

          {:ok, _} ->
            resolve_loop(
              mask,
              sec_mask,
              tz,
              after_utc,
              matched_local + 1,
              max_year,
              gap_pol,
              fold_pol,
              att + 1
            )

          {:error, :"0xE888"} when gap_pol == @dst_gap_skip ->
            resolve_loop(
              mask,
              sec_mask,
              tz,
              after_utc,
              matched_local + 60,
              max_year,
              gap_pol,
              fold_pol,
              att + 1
            )

          {:error, code} ->
            {:error, code}
        end

      {:error, code} ->
        {:error, code}
    end
  end

  defp find_next_local_match(mask, sec_mask, local_start, max_year) do
    days = Integer.floor_div(local_start, 86_400)
    sod = Integer.mod(local_start, 86_400)
    {year, month, day, dow} = unix_days_to_civil(days)
    hour = div(sod, 3_600)
    rem_h = rem(sod, 3_600)
    minute = div(rem_h, 60)
    second = rem(rem_h, 60)
    step_local(mask, sec_mask, year, month, day, dow, days, hour, minute, second, max_year, 0)
  end

  defp step_local(_mask, _sec, year, _m, _d, _dow, _days, _h, _min, _s, max_year, _g)
       when year > max_year,
       do: {:error, :"0xE88F"}

  defp step_local(_mask, _sec, _year, _m, _d, _dow, _days, _h, _min, _s, _max_year, 160_000),
    do: {:error, :"0xE88F"}

  defp step_local(
         mask,
         sec_mask,
         year,
         month,
         day,
         dow,
         days,
         hour,
         minute,
         second,
         max_year,
         guard
       ) do
    if (mask.months &&& 1 <<< month) == 0 do
      case next_set_bit(mask.months, month + 1) do
        {:ok, next_m} ->
          {:ok, new_days} = civil_to_unix_days(year, next_m, 1)
          new_dow = Integer.mod(new_days + 4, 7)

          step_local(
            mask,
            sec_mask,
            year,
            next_m,
            1,
            new_dow,
            new_days,
            0,
            0,
            0,
            max_year,
            guard + 1
          )

        :none ->
          next_year = year + 1

          if next_year > max_year do
            {:error, :"0xE88F"}
          else
            {:ok, first_m} = next_set_bit(mask.months, 1)
            {:ok, new_days} = civil_to_unix_days(next_year, first_m, 1)
            new_dow = Integer.mod(new_days + 4, 7)

            step_local(
              mask,
              sec_mask,
              next_year,
              first_m,
              1,
              new_dow,
              new_days,
              0,
              0,
              0,
              max_year,
              guard + 1
            )
          end
      end
    else
      dim = days_in_month(year, month)

      cond do
        day > dim ->
          {ny, nm} = if month == 12, do: {year + 1, 1}, else: {year, month + 1}

          if ny > max_year do
            {:error, :"0xE88F"}
          else
            {:ok, new_days} = civil_to_unix_days(ny, nm, 1)
            new_dow = Integer.mod(new_days + 4, 7)
            step_local(mask, sec_mask, ny, nm, 1, new_dow, new_days, 0, 0, 0, max_year, guard + 1)
          end

        not day_matches?(mask, day, dow) ->
          step_local(
            mask,
            sec_mask,
            year,
            month,
            day + 1,
            rem(dow + 1, 7),
            days + 1,
            0,
            0,
            0,
            max_year,
            guard + 1
          )

        true ->
          case next_set_bit(mask.hours, hour) do
            :none ->
              step_local(
                mask,
                sec_mask,
                year,
                month,
                day + 1,
                rem(dow + 1, 7),
                days + 1,
                0,
                0,
                0,
                max_year,
                guard + 1
              )

            {:ok, nh} ->
              {m_cur, s_cur} = if nh == hour, do: {minute, second}, else: {0, 0}

              case next_set_bit(mask.minutes, m_cur) do
                :none ->
                  nh2 = nh + 1

                  if nh2 >= 24 do
                    step_local(
                      mask,
                      sec_mask,
                      year,
                      month,
                      day + 1,
                      rem(dow + 1, 7),
                      days + 1,
                      0,
                      0,
                      0,
                      max_year,
                      guard + 1
                    )
                  else
                    step_local(
                      mask,
                      sec_mask,
                      year,
                      month,
                      day,
                      dow,
                      days,
                      nh2,
                      0,
                      0,
                      max_year,
                      guard + 1
                    )
                  end

                {:ok, nm} ->
                  s_cur2 = if nm == m_cur, do: s_cur, else: 0

                  case next_set_bit(sec_mask, s_cur2) do
                    {:ok, ns} ->
                      {:ok, days * 86_400 + nh * 3_600 + nm * 60 + ns}

                    :none ->
                      nm2 = nm + 1

                      cond do
                        nm2 < 60 ->
                          step_local(
                            mask,
                            sec_mask,
                            year,
                            month,
                            day,
                            dow,
                            days,
                            nh,
                            nm2,
                            0,
                            max_year,
                            guard + 1
                          )

                        nh + 1 < 24 ->
                          step_local(
                            mask,
                            sec_mask,
                            year,
                            month,
                            day,
                            dow,
                            days,
                            nh + 1,
                            0,
                            0,
                            max_year,
                            guard + 1
                          )

                        true ->
                          step_local(
                            mask,
                            sec_mask,
                            year,
                            month,
                            day + 1,
                            rem(dow + 1, 7),
                            days + 1,
                            0,
                            0,
                            0,
                            max_year,
                            guard + 1
                          )
                      end
                  end
              end
          end
      end
    end
  end

  defp day_matches?(mask, day, dow) do
    dom_hit = (mask.dom &&& 1 <<< day) != 0
    dow_hit = (mask.dow &&& 1 <<< dow) != 0
    dom_all = (mask.dom &&& 0xFFFF_FFFE) == 0xFFFF_FFFE
    dow_all = (mask.dow &&& 0x7F) == 0x7F

    cond do
      dom_all and dow_all -> true
      dom_all -> dow_hit
      dow_all -> dom_hit
      mask.dom_dow_op == @dom_dow_union -> dom_hit or dow_hit
      true -> dom_hit and dow_hit
    end
  end

  # Fast trailing-zero scan using de Bruijn-free halving (6 integer checks max).
  defp next_set_bit(mask, start_bit) when start_bit < 64 do
    shifted = mask >>> start_bit

    if shifted == 0 do
      :none
    else
      {:ok, start_bit + ctz64(shifted)}
    end
  end

  defp next_set_bit(_mask, _start_bit), do: :none

  defp ctz64(x) do
    {x, n} = if (x &&& 0xFFFF_FFFF) == 0, do: {x >>> 32, 32}, else: {x, 0}
    {x, n} = if (x &&& 0xFFFF) == 0, do: {x >>> 16, n + 16}, else: {x, n}
    {x, n} = if (x &&& 0xFF) == 0, do: {x >>> 8, n + 8}, else: {x, n}
    {x, n} = if (x &&& 0xF) == 0, do: {x >>> 4, n + 4}, else: {x, n}
    {x, n} = if (x &&& 0x3) == 0, do: {x >>> 2, n + 2}, else: {x, n}
    if (x &&& 0x1) == 0, do: n + 1, else: n
  end
end
