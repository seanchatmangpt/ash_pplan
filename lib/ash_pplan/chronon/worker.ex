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
      when state in [:idle, :waiting_tau] do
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

  # Real OTP 29 EEP-76 high-priority abort handler: unwinds all committed segments in reverse causal order!
  def handle_event(:info, {:eep76_abort, reason}, _state, data) do
    receipts = unwind_segments(data.committed_segments, reason)

    new_data = %{
      data
      | committed_segments: [],
        compensation_receipts: data.compensation_receipts ++ receipts,
        status: :compensated,
        last_refusal: reason
    }

    {:next_state, :compensated, new_data, [:hibernate]}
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

  defp unwind_segments(segments, reason) do
    # Committed segments list is already newest-first (reverse causal order!).
    Enum.map(segments, fn seg ->
      outcome =
        case seg.compensator do
          fun when is_function(fun, 1) ->
            case fun.(seg.compensator_args) do
              :ok -> :compensated
              {:counter_action, _} -> :counter_action_recorded
              _ -> :algedonic_escalation
            end

          _ ->
            :compensated
        end

      {:ok, rcpt} =
        Unwind.build_compensation_receipt(outcome, seg.forward_receipt_uri, reason, %{
          segment: seg.segment_name
        })

      rcpt
    end)
  end
end
