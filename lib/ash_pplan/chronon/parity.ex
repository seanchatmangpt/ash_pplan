defmodule AshPPlan.Chronon.Parity do
  @moduledoc """
  Deterministic 10,000,000-vector cross-DST + RFC 5545 §3.8.5.3 parity harness mirroring
  `affidavit-core::chronon::sweep_lane_sha512` bit for bit across 16 parallel OTP 29 lanes.
  """

  import Bitwise

  alias AshPPlan.Chronon.{Mask, Tzif}

  @u64_mask 0xFFFF_FFFF_FFFF_FFFF
  @base_ts 1_262_304_000
  @span_sec 820_000_000

  @refusal_to_u16 %{
    :"0xE887" => 0xE887,
    :"0xE888" => 0xE888,
    :"0xE889" => 0xE889,
    :"0xE88A" => 0xE88A,
    :"0xE88B" => 0xE88B,
    :"0xE88F" => 0xE88F
  }

  @spec splitmix64_step(non_neg_integer()) :: {non_neg_integer(), non_neg_integer()}
  def splitmix64_step(state) do
    s = state + 0x9E37_79B9_7F4A_7C15 &&& @u64_mask
    z = bxor(s, s >>> 30) * 0xBF58_476D_1CE4_E5B9 &&& @u64_mask
    z = bxor(z, z >>> 27) * 0x94D0_49BB_1331_11EB &&& @u64_mask
    {s, bxor(z, z >>> 31) &&& @u64_mask}
  end

  @spec parity_schedule_table() :: tuple()
  def parity_schedule_table do
    all_dom = 0xFFFF_FFFE
    all_mon = 0x1FFE
    all_dow = 0x7F
    shift_earlier = Mask.pack_dst_policy(Mask.dst_gap_shift_forward(), Mask.dst_fold_earlier())
    skip_later = Mask.pack_dst_policy(Mask.dst_gap_skip(), Mask.dst_fold_later())
    refuse_both = Mask.pack_dst_policy(Mask.dst_gap_refuse(), Mask.dst_fold_refuse())

    {
      %Mask{
        seconds: 1,
        minutes: 1 <<< 30,
        hours: 1 <<< 2,
        dom: all_dom,
        months: all_mon,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1,
        minutes: 1 <<< 30,
        hours: 1 <<< 1,
        dom: all_dom,
        months: all_mon,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1,
        minutes: 1 <<< 30,
        hours: 1 <<< 1,
        dom: all_dom,
        months: all_mon,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: skip_later
      },
      %Mask{
        seconds: 1,
        minutes: 1 <<< 30,
        hours: 1 <<< 2,
        dom: all_dom,
        months: all_mon,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: refuse_both
      },
      %Mask{
        seconds: 1,
        minutes: 1 <<< 15,
        hours: 1 <<< 3,
        dom: all_dom,
        months: all_mon,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1,
        minutes: 1,
        hours: 1,
        dom: 1 <<< 29,
        months: 1 <<< 2,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_intersect(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1,
        minutes: 1,
        hours: 1 <<< 9,
        dom: 1 <<< 13,
        months: all_mon,
        dow: 1 <<< 5,
        dom_dow_op: Mask.dom_dow_intersect(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1,
        minutes: 1,
        hours: 1 <<< 8,
        dom: 1 <<< 15,
        months: all_mon,
        dow: 1 <<< 1,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1 <<< 59,
        minutes: 1 <<< 59,
        hours: 1 <<< 23,
        dom: 1 <<< 31,
        months: all_mon,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_intersect(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1 <<< 30,
        minutes: 1 <<< 5,
        hours: 1,
        dom: 1 <<< 1,
        months: 1 <<< 1 ||| 1 <<< 4 ||| 1 <<< 7 ||| 1 <<< 10,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_intersect(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1,
        minutes: 1 <<< 0 ||| 1 <<< 15 ||| 1 <<< 30 ||| 1 <<< 45,
        hours: 0x00FF_FFFF,
        dom: all_dom,
        months: all_mon,
        dow: 0x3E,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1 <<< 0 ||| 1 <<< 10 ||| 1 <<< 20 ||| 1 <<< 30 ||| 1 <<< 40 ||| 1 <<< 50,
        minutes: 1 <<< 59,
        hours: 1 <<< 1,
        dom: all_dom,
        months: all_mon,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: skip_later
      },
      %Mask{
        seconds: 1,
        minutes: 1 <<< 30,
        hours: 1,
        dom: 1 <<< 25,
        months: 1 <<< 10,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_intersect(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1,
        minutes: 1 <<< 59,
        hours: 1 <<< 23,
        dom: 1 <<< 15,
        months: 1 <<< 4,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_intersect(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1 <<< 60 ||| 1,
        minutes: 1,
        hours: 1,
        dom: all_dom,
        months: all_mon,
        dow: all_dow,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: shift_earlier
      },
      %Mask{
        seconds: 1,
        minutes: 1,
        hours: 0x00FF_FFFF,
        dom: all_dom,
        months: all_mon,
        dow: 1 <<< 0,
        dom_dow_op: Mask.dom_dow_union(),
        dst_policy: shift_earlier
      }
    }
  end

  @spec sweep_10m(keyword()) :: %{
          vectors: pos_integer(),
          root_ni: String.t(),
          elapsed_ms: non_neg_integer()
        }
  def sweep_10m(opts \\ []) do
    per_lane = Keyword.get(opts, :per_lane, 625_000)
    tz_dir = Keyword.get(opts, :tz_dir, "/Users/sac/ash_pplan/priv/tzif")

    {:ok, ny} = tz_dir |> Path.join("America_New_York.tzif") |> File.read!() |> Tzif.parse()
    {:ok, sofia} = tz_dir |> Path.join("Europe_Sofia.tzif") |> File.read!() |> Tzif.parse()
    {:ok, tripoli} = tz_dir |> Path.join("Africa_Tripoli.tzif") |> File.read!() |> Tzif.parse()
    zones = {ny, sofia, tripoli}
    table = parity_schedule_table()

    t0 = System.monotonic_time(:millisecond)

    lane_digests =
      0..15
      |> Task.async_stream(
        fn lane -> sweep_lane(lane, per_lane, zones, table) end,
        max_concurrency: 16,
        ordered: true,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, d} -> d end)

    h =
      Enum.reduce(
        lane_digests,
        :crypto.hash_update(:crypto.hash_init(:sha512), "chronon.parity.10m.v1"),
        fn d, acc ->
          :crypto.hash_update(acc, d)
        end
      )

    root_ni = "ni:///sha-512;" <> Base.url_encode64(:crypto.hash_final(h), padding: false)
    elapsed_ms = System.monotonic_time(:millisecond) - t0
    %{vectors: per_lane * 16, root_ni: root_ni, elapsed_ms: elapsed_ms}
  end

  defp sweep_lane(lane, count, zones, table) do
    st = 0x2612_1600_0000_0001 + lane * 0x9E37_79B9_7F4A_7C15 &&& @u64_mask
    h0 = :crypto.hash_init(:sha512)

    anchors = {
      {1_382_659_100, 2, 12},
      {1_772_953_140, 0, 0},
      {1_772_953_140, 0, 3},
      {1_793_512_740, 0, 1},
      {1_793_512_740, 0, 2},
      {1_810_771_201, 0, 14}
    }

    lane_loop(lane, 0, count, st, zones, table, anchors, h0)
  end

  defp lane_loop(_lane, i, count, _st, _zones, _table, _anchors, h) when i >= count do
    :crypto.hash_final(h)
  end

  defp lane_loop(lane, i, count, st, zones, table, anchors, h) do
    {ts, z_idx, m_idx, st_next} =
      if lane == 0 and i < 6 do
        {a_ts, a_z, a_m} = elem(anchors, i)
        {a_ts, a_z, a_m, st}
      else
        {s1, r1} = splitmix64_step(st)
        {s2, r2} = splitmix64_step(s1)
        {@base_ts + rem(r1, @span_sec), rem(r2, 3), r2 >>> 8 &&& 0x0F, s2}
      end

    mask = elem(table, m_idx)
    tz = elem(zones, z_idx)

    {tag, val} =
      case Mask.next_tick_in_zone(mask, tz, ts) do
        {:ok, v} -> {1, v}
        {:error, code} -> {0, Map.fetch!(@refusal_to_u16, code)}
      end

    rec = <<ts::big-signed-64, tag::unsigned-8, val::big-signed-64>>
    lane_loop(lane, i + 1, count, st_next, zones, table, anchors, :crypto.hash_update(h, rec))
  end
end
