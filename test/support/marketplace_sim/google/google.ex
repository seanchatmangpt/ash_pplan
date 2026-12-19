defmodule AshPPlan.Sim.Marketplace.Google.ProcurementApi do
  @moduledoc """
  In-process simulation of the Google Cloud Commerce Partner Procurement API.

  Real state in the GenServer: accounts and entitlements with the 13-event
  entitlement state fold (ported from beam4pm-pro-entitlement-pack semantics,
  simplified to a sequence-ordered log). Every state transition publishes a
  lifecycle event to the simulated Pub/Sub topic.
  """

  use GenServer

  # The 13 Google event types and the status they fold to.
  @event_transitions %{
    "ENTITLEMENT_CREATION_REQUESTED" => "ENTITLEMENT_ACTIVATION_REQUESTED",
    "ENTITLEMENT_OFFER_ACCEPTED" => "ENTITLEMENT_ACTIVATION_REQUESTED",
    "ENTITLEMENT_ACTIVE" => "ENTITLEMENT_ACTIVE",
    "ENTITLEMENT_PLAN_CHANGE_REQUESTED" => "ENTITLEMENT_PENDING_PLAN_CHANGE_APPROVAL",
    "ENTITLEMENT_PLAN_CHANGED" => "ENTITLEMENT_ACTIVE",
    "ENTITLEMENT_PLAN_CHANGE_CANCELLED" => "ENTITLEMENT_ACTIVE",
    "ENTITLEMENT_PENDING_CANCELLATION" => "ENTITLEMENT_PENDING_CANCELLATION",
    "ENTITLEMENT_CANCELLING" => "ENTITLEMENT_PENDING_CANCELLATION",
    "ENTITLEMENT_CANCELLATION_REVERTED" => "ENTITLEMENT_ACTIVE",
    "ENTITLEMENT_RENEWED" => "ENTITLEMENT_ACTIVE",
    "ENTITLEMENT_CANCELLED" => "ENTITLEMENT_CANCELLED",
    "ENTITLEMENT_OFFER_ENDED" => :unchanged,
    "ENTITLEMENT_DELETED" => :unchanged
  }

  def event_transitions, do: Map.keys(@event_transitions)

  # -- client API --

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def create_account(api, account_id, attrs \\ %{}) do
    GenServer.call(api, {:create_account, account_id, attrs})
  end

  def approve_account(api, account_id) do
    GenServer.call(api, {:approve_account, account_id})
  end

  def reject_account(api, account_id, reason) do
    GenServer.call(api, {:reject_account, account_id, reason})
  end

  def get_account(api, account_id) do
    GenServer.call(api, {:get_account, account_id})
  end

  def get_entitlement(api, entitlement_id) do
    GenServer.call(api, {:get_entitlement, entitlement_id})
  end

  def apply_entitlement_event(api, entitlement_id, event_type, event_id, attrs \\ %{}) do
    GenServer.call(api, {:apply_event, entitlement_id, event_type, event_id, attrs})
  end

  def event_journal(api) do
    GenServer.call(api, :event_journal)
  end

  # -- server --

  @impl true
  def init(opts) do
    {:ok,
     %{
       pubsub: Keyword.get(opts, :pubsub),
       accounts: %{},
       entitlements: %{},
       journal: [],
       seq: 0
     }}
  end

  @impl true
  def handle_call({:create_account, id, attrs}, _from, st) do
    if Map.has_key?(st.accounts, id) do
      {:reply, {:error, :already_exists}, st}
    else
      account = %{
        id: id,
        state: "ACCOUNT_CREATED",
        customer_id: attrs[:customer_id] || "customer-" <> id,
        approved?: false
      }

      st = %{st | accounts: Map.put(st.accounts, id, account)}
      {:reply, {:ok, account}, st}
    end
  end

  def handle_call({:approve_account, id}, _from, st) do
    case Map.fetch(st.accounts, id) do
      {:ok, acct} ->
        acct = %{acct | state: "ACCOUNT_ACTIVE", approved?: true}
        {:reply, {:ok, acct}, %{st | accounts: Map.put(st.accounts, id, acct)}}

      :error ->
        {:reply, {:error, :not_found}, st}
    end
  end

  def handle_call({:reject_account, id, reason}, _from, st) do
    case Map.fetch(st.accounts, id) do
      {:ok, acct} ->
        acct = %{acct | state: "ACCOUNT_REJECTED", rejected_reason: reason}
        {:reply, {:ok, acct}, %{st | accounts: Map.put(st.accounts, id, acct)}}

      :error ->
        {:reply, {:error, :not_found}, st}
    end
  end

  def handle_call({:get_account, id}, _from, st) do
    {:reply, Map.fetch(st.accounts, id), st}
  end

  def handle_call({:get_entitlement, id}, _from, st) do
    {:reply, Map.fetch(st.entitlements, id), st}
  end

  def handle_call({:apply_event, ent_id, event_type, event_id, attrs}, _from, st) do
    cond do
      not Map.has_key?(@event_transitions, event_type) ->
        {:reply, {:error, {:unknown_event_type, event_type}}, st}

      st.journal |> Enum.any?(&match?(%{event_id: ^event_id}, &1)) ->
        # idempotent redelivery: exact no-op
        {:reply, {:ok, :duplicate}, st}

      true ->
        ent =
          Map.get(st.entitlements, ent_id, %{
            id: ent_id,
            account_id: attrs[:account_id],
            plan_id: attrs[:plan_id] || "edp-committed-tier-1",
            product_id: attrs[:product_id] || "ecosystem-enterprise-bundle",
            status: "ENTITLEMENT_STATE_UNSPECIFIED",
            last_event_id: nil
          })

        case transition(ent.status, event_type) do
          :unchanged ->
            ent = %{ent | last_event_id: event_id}
            st = record(st, ent_id, event_type, event_id)
            {:reply, {:ok, ent}, %{st | entitlements: Map.put(st.entitlements, ent_id, ent)}}

          new_status when is_binary(new_status) ->
            ent = %{ent | status: new_status, last_event_id: event_id}
            st = record(st, ent_id, event_type, event_id)
            st = %{st | entitlements: Map.put(st.entitlements, ent_id, ent)}

            publish(st, %{
              "eventType" => event_type,
              "entitlement" => %{"id" => ent_id, "plan" => ent.plan_id},
              "status" => ent.status
            })

            {:reply, {:ok, ent}, st}
        end
    end
  end

  def handle_call(:event_journal, _from, st) do
    {:reply, Enum.reverse(st.journal), st}
  end

  defp transition(status, event_type) do
    new = Map.fetch!(@event_transitions, event_type)

    cond do
      new == :unchanged ->
        :unchanged

      # CANCELLED/SUSPENDED are terminal-ish: refuse reactivation folds
      status == "ENTITLEMENT_CANCELLED" and new != "ENTITLEMENT_CANCELLED" ->
        {:error, :terminal_state}

      true ->
        new
    end
  end

  defp record(st, ent_id, event_type, event_id) do
    %{
      st
      | seq: st.seq + 1,
        journal: [
          %{seq: st.seq + 1, entitlement_id: ent_id, event_type: event_type, event_id: event_id}
          | st.journal
        ]
    }
  end

  defp publish(%{pubsub: nil}, _event), do: :ok

  defp publish(%{pubsub: pubsub}, event) do
    GenServer.cast(pubsub, {:publish, "google-procurement", event})
    :ok
  end
end

defmodule AshPPlan.Sim.Marketplace.Google.Pubsub do
  @moduledoc """
  In-process simulation of Google Cloud Pub/Sub: ordered per-topic fan-out
  to named subscriber processes.

  Envelopes are JSON-shaped maps: `%{id: monotonic_seq, "data" => base64(JSON),
  "publishTime" => given timestamp}`. Delivery is `GenServer.cast` to each
  subscriber; redeliveries per {subscriber, id} are counted and exposed via
  `redeliveries/1` so courts can simulate duplicate delivery.
  """

  use GenServer

  # -- client API --

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Publish a JSON-encodable payload to a topic at the given timestamp. Returns the assigned id."
  def publish(pubsub, topic, payload, publish_time) do
    GenServer.call(pubsub, {:publish, topic, payload, publish_time})
  end

  @doc "Subscribe a process (default: self) to a topic. Messages are cast to it."
  def subscribe(pubsub, topic, subscriber \\ self()) do
    GenServer.call(pubsub, {:subscribe, topic, subscriber})
  end

  @doc "Redeliver every envelope on the topic to a subscriber (duplicate-delivery simulation)."
  def redeliver(pubsub, topic, subscriber \\ self()) do
    GenServer.call(pubsub, {:redeliver, topic, subscriber})
  end

  @doc "Count of duplicate (redelivered) envelopes received per subscriber."
  def redeliveries(pubsub) do
    GenServer.call(pubsub, :redeliveries)
  end

  @doc "Drain all envelopes on a topic, oldest first."
  def drain(pubsub, topic) do
    GenServer.call(pubsub, {:drain, topic})
  end

  # -- server --

  @impl true
  def init(_opts) do
    {:ok, %{topics: %{}, redeliveries: %{}}}
  end

  @impl true
  def handle_call({:publish, topic, payload, publish_time}, _from, st) do
    t = topic_state(st, topic)
    id = t.seq + 1

    envelope = %{
      id: id,
      data: payload |> Jason.encode!() |> Base.encode64(),
      publishTime: publish_time
    }

    for pid <- t.subscribers, is_pid(pid) do
      GenServer.cast(pid, {:pubsub_message, topic, envelope})
    end

    t = %{t | seq: id, messages: t.messages ++ [envelope]}
    st = %{st | topics: Map.put(st.topics, topic, t)}

    {:reply, {:ok, id}, st}
  end

  def handle_call({:subscribe, topic, pid}, _from, st) do
    t = topic_state(st, topic)
    t = %{t | subscribers: Enum.uniq(t.subscribers ++ [pid])}
    st = %{st | topics: Map.put(st.topics, topic, t)}
    {:reply, :ok, st}
  end

  def handle_call({:redeliver, topic, pid}, _from, st) do
    t = topic_state(st, topic)

    st =
      Enum.reduce(t.messages, st, fn envelope, st_acc ->
        GenServer.cast(pid, {:pubsub_message, topic, envelope})
        bump_redelivery(st_acc, pid, envelope.id)
      end)

    {:reply, {:ok, length(t.messages)}, st}
  end

  def handle_call({:drain, topic}, _from, st) do
    {:reply, {:ok, Map.get(st.topics, topic, %{messages: []}).messages}, st}
  end

  def handle_call(:redeliveries, _from, st) do
    {:reply, {:ok, st.redeliveries}, st}
  end

  defp topic_state(st, topic) do
    Map.get(st.topics, topic, %{seq: 0, subscribers: [], messages: []})
  end

  defp bump_redelivery(st, pid, id) do
    key = {pid, id}
    %{st | redeliveries: Map.update(st.redeliveries, key, 1, &(&1 + 1))}
  end
end
