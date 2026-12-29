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
  # Bounded-call contract (mirrors Store.{Dets,Ets,Wal}): no lane task may block on :infinity.
  @lane_timeout_ms 60_000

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
    lane_timeout_ms = Keyword.get(opts, :timeout, @lane_timeout_ms)

    if not (is_integer(lane_timeout_ms) and lane_timeout_ms > 0) do
      raise ArgumentError,
            "AshPPlan.Chronon.Parity.sweep_10m :timeout must be a positive integer (ms), got: #{inspect(lane_timeout_ms)}"
    end

    {:ok, ny} =
      tz_dir
      |> Path.join("America_New_York.tzif")
      |> File.read!()
      |> Tzif.parse(
        "ni:///sha-512;uaKrd8KFGe8-Pkf1Owmbwe7uNiS8b0QGb2NAzTOXQdEV_ZIAyi4t3F26ID6WCzBCMnxCgKSJ1G-f8EXRRymeEw"
      )

    {:ok, sofia} =
      tz_dir
      |> Path.join("Europe_Sofia.tzif")
      |> File.read!()
      |> Tzif.parse(
        "ni:///sha-512;5MiFR5EJgnj8vcEmsi-AMWzJ2wJ9kLcB8H4o1zLsh2bWnCbmjFLIG5iGO0X0iNUomgbudTHRa2vg3qu8hTuXNA"
      )

    {:ok, tripoli} =
      tz_dir
      |> Path.join("Africa_Tripoli.tzif")
      |> File.read!()
      |> Tzif.parse(
        "ni:///sha-512;QcAdpCFfAraBb5-6JOYMA3qWf2DmdXfOjCXKyrX383-Yfxb7PopWo7DR7zGDL7b3oCHq_d3E8qaSbXiWAFiIGg"
      )
    zones = {ny, sofia, tripoli}
    table = parity_schedule_table()

    t0 = System.monotonic_time(:millisecond)

    lane_digests =
      0..15
      |> Task.async_stream(
        fn lane -> sweep_lane(lane, per_lane, zones, table) end,
        max_concurrency: 16,
        ordered: true,
        timeout: lane_timeout_ms,
        on_timeout: :kill_task
      )
      |> Enum.with_index()
      |> Enum.map(fn
        {{:ok, d}, _lane} ->
          d

        {{:exit, :timeout}, lane} ->
          raise RuntimeError,
                "AshPPlan.Chronon.Parity.sweep_10m lane #{lane} exceeded timeout of #{lane_timeout_ms}ms"

        {{:exit, reason}, lane} ->
          raise RuntimeError,
                "AshPPlan.Chronon.Parity.sweep_10m lane #{lane} exited: #{inspect(reason)}"
      end)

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

defmodule AshPPlan.Chronon.Worker do
  @moduledoc """
  Segmented `Ash.Reactor` / OTP 29 `:gen_statem` worker hibernating across `:tau` waits and
  `INPUT_REQUIRED` / `AUTH_REQUIRED` pauses with:
  - `:proc_lib.set_label({:chronon_worker, lease_id})`
  - `{:state_timeout, abs_ms, :chronon_tick, [abs: true]}` + `:hibernate`
  - `:erlang.monitor(:time_offset, :clock_service)` for `multi_time_warp` (`+/- 3600 s`)
  - Real OTP 29 EEP-76 high-priority abort alias (`:erlang.alias([:priority])` +
    `:erlang.send(alias, {:eep76_abort, reason}, [:priority])`) triggering reverse-causal
    compensation hydration without keeping a volatile Reactor stack across waits.
  """

  @behaviour :gen_statem

  require Logger

  alias AshPPlan.Chronon.Gate
  alias AshPPlan.Reactor.Durable.Unwind

  defstruct [
    :lease_id,
    :priority_alias,
    :time_offset_mon,
    :committed_segments,
    :compensation_receipts,
    :clock_offset_jumps,
    :status,
    :last_refusal
  ]

  @spec start_link(keyword()) :: {:ok, pid()} | {:error, term()}
  def start_link(opts \\ []) do
    :gen_statem.start_link(__MODULE__, opts, [])
  end

  @spec priority_alias(pid()) :: reference()
  def priority_alias(pid), do: :gen_statem.call(pid, :get_priority_alias)

  @spec state_snapshot(pid()) :: map()
  def state_snapshot(pid), do: :gen_statem.call(pid, :state_snapshot)

  @doc "Execute Segment `j`, persist its compensator payload & `FORWARD` receipt, and hibernate on `:tau`."
  @spec commit_segment_and_wait(pid(), map(), integer()) :: {:ok, map()} | {:error, atom()}
  def commit_segment_and_wait(pid, segment_proposal, wake_abs_ms) do
    :gen_statem.call(pid, {:commit_segment, segment_proposal, wake_abs_ms})
  end

  @doc "Send an EEP-76 high-priority abort preempting queued normal messages."
  @spec abort_high_priority(reference(), atom() | String.t()) :: :ok
  def abort_high_priority(prio_alias, reason) when is_reference(prio_alias) do
    :erlang.send(prio_alias, {:eep76_abort, reason}, [:priority])
    :ok
  end

  @impl :gen_statem
  def callback_mode, do: [:handle_event_function]

  @impl :gen_statem
  def init(opts) do
    lease_id = Keyword.get(opts, :lease_id, "chronon-default")
    :proc_lib.set_label({:chronon_worker, lease_id})
    prio_alias = :erlang.alias([:priority])
    mon = :erlang.monitor(:time_offset, :clock_service)

    data = %__MODULE__{
      lease_id: lease_id,
      priority_alias: prio_alias,
      time_offset_mon: mon,
      committed_segments: [],
      compensation_receipts: [],
      clock_offset_jumps: 0,
      status: :idle,
      last_refusal: nil
    }

    {:ok, :idle, data, [:hibernate]}
  end

  @impl :gen_statem
  def handle_event({:call, from}, :get_priority_alias, _state, data) do
    {:keep_state_and_data, [{:reply, from, data.priority_alias}]}
  end

  def handle_event({:call, from}, :state_snapshot, state, data) do
    snap = %{
      state: state,
      lease_id: data.lease_id,
      committed_count: length(data.committed_segments),
      compensation_receipts: data.compensation_receipts,
      clock_offset_jumps: data.clock_offset_jumps,
      last_refusal: data.last_refusal
    }

    {:keep_state_and_data, [{:reply, from, snap}]}
  end

  def handle_event({:call, from}, {:commit_segment, proposal, wake_abs_ms}, state, data)
      when state in [:idle, :waiting_tau, :ready_next_segment] do
    case Gate.evaluate(proposal) do
      {:admit, %{receipt: receipt} = admitted} ->
        seg = %{
          segment_name: Map.get(proposal, :segment_name, :segment),
          compensator: Map.get(proposal, :compensator),
          compensator_args: Map.get(proposal, :compensator_args, %{}),
          forward_receipt_uri: receipt.envelope_digest_ni,
          receipt: receipt
        }

        new_data = %{
          data
          | committed_segments: [seg | data.committed_segments],
            status: :waiting_tau
        }

        actions = [
          {:reply, from, {:ok, admitted}},
          {:state_timeout, wake_abs_ms, :chronon_tick, [abs: true]},
          :hibernate
        ]

        {:next_state, :waiting_tau, new_data, actions}

      {:partial, info} ->
        {:keep_state, %{data | status: :waiting_tau},
         [{:reply, from, {:partial, info}}, :hibernate]}

      {:refuse, %{code: code}} ->
        {:keep_state, %{data | last_refusal: code}, [{:reply, from, {:error, code}}]}
    end
  end

  def handle_event({:call, from}, {:commit_segment, _proposal, _wake_abs_ms}, :compensated, _data) do
    {:keep_state_and_data, [{:reply, from, {:error, :already_compensated}}]}
  end

  def handle_event(
        {:call, from},
        {:commit_segment, _proposal, _wake_abs_ms},
        :escalation_required,
        _data
      ) do
    {:keep_state_and_data, [{:reply, from, {:error, :escalation_required}}]}
  end

  # Real OTP 29 EEP-76 high-priority abort handler: unwinds all committed segments in reverse causal order!
  def handle_event(:info, {:eep76_abort, _reason}, :compensated, _data) do
    {:keep_state_and_data, [:hibernate]}
  end

  def handle_event(:info, {:eep76_abort, reason}, _state, data) do
    {receipts, remaining, escalated?} =
      unwind_segments(data.committed_segments, reason, data.lease_id)

    next_status = if escalated?, do: :escalation_required, else: :compensated

    new_data = %{
      data
      | committed_segments: remaining,
        compensation_receipts: data.compensation_receipts ++ receipts,
        status: next_status,
        last_refusal: reason
    }

    {:next_state, next_status, new_data, [:hibernate]}
  end

  # Real :clock_service multi_time_warp notification handler
  def handle_event(
        :info,
        {:CHANGE, _ref, :time_offset, :clock_service, _new_offset},
        _state,
        data
      ) do
    {:keep_state, %{data | clock_offset_jumps: data.clock_offset_jumps + 1}, [:hibernate]}
  end

  # Simulated virtual-clock multi_time_warp jump (+/- 3600 s) without losing lease monotonicity
  def handle_event({:call, from}, {:simulate_time_warp, delta_sec}, _state, data)
      when is_integer(delta_sec) do
    new_data = %{data | clock_offset_jumps: data.clock_offset_jumps + 1}

    {:keep_state, new_data,
     [{:reply, from, {:ok, %{jumps: new_data.clock_offset_jumps, delta_sec: delta_sec}}}]}
  end

  def handle_event(:state_timeout, :chronon_tick, :waiting_tau, data) do
    {:next_state, :ready_next_segment, %{data | status: :ready_next_segment}, [:hibernate]}
  end

  def handle_event(:info, _other, _state, _data) do
    {:keep_state_and_data, [:hibernate]}
  end

  defp unwind_segments(segments, reason, lease_id) do
    # Committed segments list is already newest-first (reverse causal order!).
    {receipts_rev, remaining_rev, escalated?} =
      Enum.reduce(segments, {[], [], false}, fn seg, {rcpts, rem, esc?} ->
        outcome =
          case seg.compensator do
            fun when is_function(fun, 1) ->
              invoke_segment_comp(lease_id, seg.segment_name, fn ->
                fun.(seg.compensator_args)
              end)

            {m, f, args} when is_atom(m) and is_atom(f) and is_list(args) ->
              invoke_segment_comp(lease_id, seg.segment_name, fn ->
                apply(m, f, args ++ [seg.compensator_args])
              end)

            other ->
              Logger.warning(
                "AshPPlan.Chronon.Worker invalid compensator " <>
                  "(lease_id=#{inspect(lease_id)} segment=#{inspect(seg.segment_name)}): " <>
                  inspect(other)
              )

              :algedonic_escalation
          end

        {:ok, rcpt} =
          Unwind.build_compensation_receipt(outcome, seg.forward_receipt_uri, reason, %{
            segment: seg.segment_name
          })

        if outcome == :algedonic_escalation do
          {[rcpt | rcpts], [seg | rem], true}
        else
          {[rcpt | rcpts], rem, esc?}
        end
      end)

    {Enum.reverse(receipts_rev), Enum.reverse(remaining_rev), escalated?}
  end

  defp invoke_segment_comp(lease_id, segment_name, thunk) do
    case thunk.() do
      :ok ->
        :compensated

      {:counter_action, _} ->
        :counter_action_recorded

      other ->
        Logger.warning(
          "AshPPlan.Chronon.Worker compensator returned unexpected result " <>
            "(lease_id=#{inspect(lease_id)} segment=#{inspect(segment_name)}): #{inspect(other)}"
        )

        :algedonic_escalation
    end
  rescue
    exception ->
      Logger.error(
        "AshPPlan.Chronon.Worker compensator raised " <>
          "(lease_id=#{inspect(lease_id)} segment=#{inspect(segment_name)}): " <>
          Exception.format(:error, exception, __STACKTRACE__)
      )

      :algedonic_escalation
  catch
    kind, reason ->
      Logger.error(
        "AshPPlan.Chronon.Worker compensator #{kind} " <>
          "(lease_id=#{inspect(lease_id)} segment=#{inspect(segment_name)}): " <>
          Exception.format(kind, reason, __STACKTRACE__)
      )

      :algedonic_escalation
  end
end
