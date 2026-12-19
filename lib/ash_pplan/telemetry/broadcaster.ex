defmodule AshPPlan.Telemetry.Broadcaster do
  @moduledoc """
  Local PubSub telemetry broadcaster — OTP stdlib only (a registry GenServer
  with per-subscriber monitors; no Phoenix.PubSub, no registry dep).

  ## API

    * `subscribe/2` — subscribe the calling process to a topic.
    * `unsubscribe/2` — remove the caller's subscription.
    * `broadcast/3` — fire-and-forget publish of an event to all topic
      subscribers; each subscriber receives `{:ash_pplan_telemetry, event}`.
    * `dropped_count/1` — cumulative slow/dead-subscriber drops for a topic.

  ## Event envelope

  `broadcast/3` wraps a typed `AshPPlan.Telemetry.Event.t()` struct in:

      %{topic:, type:, run_id:, seq:, data:, emitted_at:}

  where `seq` is a per-topic monotonic counter starting at 1 (single writer =
  the GenServer, so ordering is total per topic).

  ## Backpressure / lifecycle law

  * **Fire-and-forget**: delivery is `send/2`; `broadcast/3` never blocks on a
    subscriber and never raises on subscriber failure.
  * **Dead subscriber**: each subscriber is monitored; a `:DOWN` removes it.
    As a second net, the broadcast loop also checks liveness and prunes.
  * **Slow-subscriber policy: drop-with-counter (chosen and stated)**. Before
    sending, the broadcaster reads `process_info(pid, :message_queue_len)`;
    a subscriber whose queue exceeds `@max_queue_len` (default 256) is
    unsubscribed and the drop counted — no infinite mailbox growth, no
    selective receive in the broadcaster (that would serialise the slow
    consumer against the broadcaster itself). Subscribers that need every
    event must drain faster than producers emit or observe
    `dropped_count/1` / the `:subscriber_dropped` signal.

  The broadcaster runs under the application supervision tree when
  `AshPPlan.Telemetry` is started; tests use `start_supervised/1`.
  """

  use GenServer

  alias AshPPlan.Telemetry.Event

  @max_queue_len 256
  @signal :ash_pplan_telemetry

  defstruct topics: %{}, monitors: %{}

  # ── client API ──────────────────────────────────────────────────────────

  @doc "Starts the broadcaster. `name:` registers the process (default named)."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, :ok, name: name)
  end

  @doc """
  Subscribes the calling process to `topic`. Idempotent for an already
  subscribed pid. Returns `:ok` (or `{:error, :remote_subscriber_unsupported}`).
  """
  @spec subscribe(GenServer.server(), term()) :: :ok | {:error, :remote_subscriber_unsupported}
  def subscribe(server \\ __MODULE__, topic) do
    GenServer.call(server, {:subscribe, topic, self()})
  end

  @doc "Removes the calling process's subscription to `topic`. Returns `:ok`."
  @spec unsubscribe(GenServer.server(), term()) :: :ok
  def unsubscribe(server \\ __MODULE__, topic) do
    GenServer.call(server, {:unsubscribe, topic, self()})
  end

  @doc """
  Publishes `data` (a typed `AshPPlan.Telemetry.Emit.Event.t()` struct) to all
  subscribers of `topic`. Stamps the envelope with the topic's next monotonic seq.
  """
  @spec broadcast(GenServer.server(), term(), AshPPlan.Telemetry.Emit.Event.t()) ::
          :ok | {:error, {:unsupported_event, term()}}
  def broadcast(server \\ __MODULE__, topic, %_{} = data) do
    GenServer.call(server, {:broadcast, topic, data})
  end

  @doc "Cumulative count of dropped (dead or slow) subscribers for `topic`."
  @spec dropped_count(GenServer.server(), term()) :: non_neg_integer()
  def dropped_count(server \\ __MODULE__, topic) do
    GenServer.call(server, {:dropped_count, topic})
  end

  # ── server ──────────────────────────────────────────────────────────────

  @impl GenServer
  def init(:ok), do: {:ok, %__MODULE__{}}

  @impl GenServer
  def handle_call({:subscribe, topic, pid}, _from, state) do
    if node(pid) != node() do
      {:reply, {:error, :remote_subscriber_unsupported}, state}
    else
      topic_state = topic_state(state, topic)

      if MapSet.member?(topic_state.subscribers, pid) do
        {:reply, :ok, state}
      else
        monitors = add_monitor(state.monitors, pid, topic)
        subscribers = MapSet.put(topic_state.subscribers, pid)

        {:reply, :ok,
         %{
           put_topic(state, topic, %{topic_state | subscribers: subscribers})
           | monitors: monitors
         }}
      end
    end
  end

  def handle_call({:unsubscribe, topic, pid}, _from, state) do
    case Map.fetch(state.topics, topic) do
      {:ok, topic_state} ->
        if MapSet.member?(topic_state.subscribers, pid) do
          subscribers = MapSet.delete(topic_state.subscribers, pid)
          monitors = remove_monitor(state.monitors, pid, topic, true)
          next = put_or_prune_topic(state, topic, %{topic_state | subscribers: subscribers})
          {:reply, :ok, %{next | monitors: monitors}}
        else
          {:reply, :ok, state}
        end

      :error ->
        {:reply, :ok, state}
    end
  end

  def handle_call({:broadcast, topic, data}, _from, state) do
    topic_state = topic_state(state, topic)
    seq = topic_state.seq + 1

    event =
      try do
        {:ok, Event.to_event(data, topic, seq)}
      rescue
        FunctionClauseError -> :error
      end

    case event do
      :error ->
        {:reply, {:error, {:unsupported_event, data}}, state}

      {:ok, envelope} ->
        {subscribers, monitors, dropped_now} =
          Enum.reduce(
            topic_state.subscribers,
            {topic_state.subscribers, state.monitors, 0},
            fn pid, {subs, mons, d} ->
              if alive_and_draining?(pid) do
                send(pid, {@signal, envelope})
                {subs, mons, d}
              else
                {MapSet.delete(subs, pid), remove_monitor(mons, pid, topic, true), d + 1}
              end
            end
          )

        topic_state = %{
          seq: seq,
          subscribers: subscribers,
          dropped: topic_state.dropped + dropped_now
        }

        {:reply, :ok, %{put_topic(state, topic, topic_state) | monitors: monitors}}
    end
  end

  def handle_call({:dropped_count, topic}, _from, state) do
    {:reply, topic_state(state, topic).dropped, state}
  end

  @impl GenServer
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.pop(state.monitors, pid) do
      {{^ref, pid_topics}, monitors} ->
        topics =
          Enum.reduce(pid_topics, state.topics, fn topic, acc ->
            case Map.fetch(acc, topic) do
              {:ok, ts} ->
                if MapSet.member?(ts.subscribers, pid) do
                  updated = %{
                    ts
                    | subscribers: MapSet.delete(ts.subscribers, pid),
                      dropped: ts.dropped + 1
                  }

                  Map.put(acc, topic, updated)
                else
                  acc
                end

              :error ->
                acc
            end
          end)

        {:noreply, %{state | topics: topics, monitors: monitors}}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  # ── helpers ─────────────────────────────────────────────────────────────

  defp topic_state(state, topic) do
    Map.get(state.topics, topic, %{seq: 0, subscribers: MapSet.new(), dropped: 0})
  end

  defp put_topic(state, topic, topic_state) do
    %{state | topics: Map.put(state.topics, topic, topic_state)}
  end

  defp put_or_prune_topic(state, topic, %{seq: 0, dropped: 0, subscribers: subs}) do
    if MapSet.size(subs) == 0 do
      %{state | topics: Map.delete(state.topics, topic)}
    else
      put_topic(state, topic, %{seq: 0, dropped: 0, subscribers: subs})
    end
  end

  defp put_or_prune_topic(state, topic, topic_state), do: put_topic(state, topic, topic_state)

  defp add_monitor(monitors, pid, topic) do
    case Map.fetch(monitors, pid) do
      {:ok, {ref, topics}} -> Map.put(monitors, pid, {ref, MapSet.put(topics, topic)})
      :error -> Map.put(monitors, pid, {Process.monitor(pid), MapSet.new([topic])})
    end
  end

  defp remove_monitor(monitors, pid, topic, demonitor?) do
    case Map.fetch(monitors, pid) do
      {:ok, {ref, topics}} ->
        remaining = MapSet.delete(topics, topic)

        if MapSet.size(remaining) == 0 do
          if demonitor?, do: Process.demonitor(ref, [:flush])
          Map.delete(monitors, pid)
        else
          Map.put(monitors, pid, {ref, remaining})
        end

      :error ->
        monitors
    end
  end

  # A subscriber is dropped (not merely skipped) when its process is dead or
  # its mailbox exceeds @max_queue_len — drop-with-counter backpressure law.
  defp alive_and_draining?(pid) do
    case Process.info(pid, :message_queue_len) do
      {:message_queue_len, len} -> len <= @max_queue_len
      nil -> false
    end
  end
end
