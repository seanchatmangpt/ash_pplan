defmodule AshPPlan.MirrorSim.Ext09 do
  @moduledoc """
  Mirror-sim area `/ext09/*`: Telemetry.Broadcaster, Telemetry.Emit, Emit.BufferingEmitter,
  Emit.Event, Telemetry.Event and Reactor.Middleware.Telemetry.

  Routes:

    * `POST /ext09/broadcaster/scenario`  start Broadcaster (unlinked from the sim, stopped
      synchronously), subscribe/broadcast/unsubscribe/dropped_count, return received envelopes
    * `GET  /ext09/child_spec/:which`     `broadcaster` | `emitter` child_spec([]) as JSON
    * `POST /ext09/emit/scenario`         BufferingEmitter + `Emit.emit/2` scenario
    * `POST /ext09/event/inspect`         `type_of/1`, `run_id_of/1`, `to_event/3`
    * `GET  /ext09/middleware`            `Reactor.Middleware.Telemetry.events/0` + `prefixes/0`

  Refusals are typed 422 `{"refused":true,"broken_term":...}`.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.Reactor.Middleware.Telemetry, as: Mw
  alias AshPPlan.Telemetry.Broadcaster
  alias AshPPlan.Telemetry.Emit
  alias AshPPlan.Telemetry.Emit.BufferingEmitter
  alias AshPPlan.Telemetry.Emit.Event, as: E
  alias AshPPlan.Telemetry.Event, as: Ev

  @original ~w(checkpoint_committed run_status_changed hazard_tripped lease_expired receipt_observed)
  @extended ~w(lease_granted lease_released invariant_refused wal_integrity)

  plug(:match)
  plug(:dispatch)

  @doc "Surfaces mirrored by this area."
  @spec surfaces() :: [map()]
  def surfaces do
    b = "/ext09/broadcaster/scenario"
    ev = "/ext09/event/inspect"
    em = "/ext09/emit/scenario"

    [
      %{module: Broadcaster, fun: :start_link, arity: 0, route: b},
      %{module: Broadcaster, fun: :start_link, arity: 1, route: b},
      %{module: Broadcaster, fun: :child_spec, arity: 1, route: "/ext09/child_spec/broadcaster"},
      %{module: Broadcaster, fun: :subscribe, arity: 1, route: b},
      %{module: Broadcaster, fun: :subscribe, arity: 2, route: b},
      %{module: Broadcaster, fun: :unsubscribe, arity: 1, route: b},
      %{module: Broadcaster, fun: :unsubscribe, arity: 2, route: b},
      %{module: Broadcaster, fun: :broadcast, arity: 2, route: b},
      %{module: Broadcaster, fun: :broadcast, arity: 3, route: b},
      %{module: Broadcaster, fun: :dropped_count, arity: 1, route: b},
      %{module: Broadcaster, fun: :dropped_count, arity: 2, route: b},
      %{module: Emit, fun: :emit, arity: 2, route: em},
      %{module: BufferingEmitter, fun: :child_spec, arity: 1, route: "/ext09/child_spec/emitter"},
      %{module: BufferingEmitter, fun: :start_link, arity: 0, route: em},
      %{module: BufferingEmitter, fun: :start_link, arity: 1, route: em},
      %{module: E, fun: :run_id_of, arity: 1, route: ev},
      %{module: E, fun: :type_of, arity: 1, route: ev},
      %{module: Ev, fun: :run_id_of, arity: 1, route: ev},
      %{module: Ev, fun: :to_event, arity: 3, route: ev},
      %{module: Ev, fun: :type_of, arity: 1, route: ev},
      %{module: Mw, fun: :events, arity: 0, route: "/ext09/middleware"},
      %{module: Mw, fun: :prefixes, arity: 0, route: "/ext09/middleware"}
    ]
  end

  # ── routes ───────────────────────────────────────────────────────────────

  get "/middleware" do
    Json.send_json(conn, 200, middleware_json())
  end

  get "/child_spec/:which" do
    case which do
      "broadcaster" -> Json.send_json(conn, 200, spec_json(Broadcaster.child_spec([])))
      "emitter" -> Json.send_json(conn, 200, spec_json(BufferingEmitter.child_spec([])))
      other -> Json.refuse(conn, "unknown_child_spec", other)
    end
  end

  post "/event/inspect" do
    p = params(conn)

    with {:ok, vocab} <- fetch(p, "vocab"),
         {:ok, type} <- fetch(p, "type"),
         {:ok, event} <- build_event(type, p, :all),
         {:ok, out} <- inspect_event(vocab, event, p) do
      Json.send_json(conn, 200, out)
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  post "/broadcaster/scenario" do
    p = params(conn)

    with {:ok, topic} <- fetch_binary(p, "topic"),
         {:ok, raw} <- fetch(p, "events"),
         {:ok, events} <- build_events(raw, :original),
         {:ok, out} <- run_broadcaster(topic, events, p) do
      Json.send_json(conn, 200, out)
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  post "/emit/scenario" do
    p = params(conn)

    with {:ok, topic} <- fetch_binary(p, "topic"),
         {:ok, raw} <- fetch(p, "events"),
         {:ok, events} <- build_events(raw, :all),
         {:ok, out} <- run_emitter(topic, events, p) do
      Json.send_json(conn, 200, out)
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  match _ do
    Json.refuse(
      conn,
      "unknown_route",
      "no ext09 route for #{conn.method} #{conn.request_path}",
      404
    )
  end

  # ── public projections (shared with the parity courts) ───────────────────

  @doc "JSON-able projection of the middleware surfaces."
  @spec middleware_json() :: map()
  def middleware_json do
    %{
      "events" => jsonable(Mw.events()),
      "prefixes" => jsonable(Mw.prefixes())
    }
  end

  @doc "JSON-able projection of a child_spec map."
  @spec spec_json(map()) :: map()
  def spec_json(%{id: id, start: {m, f, a}} = spec) do
    %{
      "id" => inspect(id),
      "start" => %{"module" => inspect(m), "fun" => to_string(f), "args" => inspect(a)},
      "keys" => spec |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort()
    }
  end

  @doc "Generic JSON-able projection (atoms to strings, structs to maps, DateTime to ISO-8601)."
  @spec jsonable(term()) :: term()
  def jsonable(%DateTime{} = d), do: DateTime.to_iso8601(d)
  def jsonable(%_{} = s), do: s |> Map.from_struct() |> jsonable()
  def jsonable(m) when is_map(m), do: Map.new(m, fn {k, v} -> {to_string(k), jsonable(v)} end)
  def jsonable(l) when is_list(l), do: Enum.map(l, &jsonable/1)
  def jsonable(v) when is_boolean(v) or is_nil(v), do: v
  def jsonable(v) when is_atom(v), do: Atom.to_string(v)
  def jsonable(v) when is_binary(v) or is_number(v), do: v
  def jsonable(v), do: inspect(v, limit: 20)

  @doc "Envelope projection without the wall-clock field."
  @spec stable_envelope(map()) :: map()
  def stable_envelope(env), do: env |> jsonable() |> strip_clock()

  @doc "Recursively drops every wall-clock key (name ending in `_at`) from a string-keyed term."
  @spec strip_clock(term()) :: term()
  def strip_clock(m) when is_map(m) do
    m
    |> Enum.reject(fn {k, _} -> is_binary(k) and String.ends_with?(k, "_at") end)
    |> Map.new(fn {k, v} -> {k, strip_clock(v)} end)
  end

  def strip_clock(l) when is_list(l), do: Enum.map(l, &strip_clock/1)
  def strip_clock(v), do: v

  @doc "Build a typed event from a string-keyed field map (`type` selects the struct)."
  @spec event_from(map()) :: {:ok, struct()} | {:refuse, String.t(), String.t()}
  def event_from(%{"type" => type} = m) when is_binary(type), do: build_event(type, m, :all)
  def event_from(_), do: {:refuse, "bad_event", "event needs a string type"}

  # ── broadcaster scenario ─────────────────────────────────────────────────

  defp run_broadcaster(topic, events, p) do
    variant = Map.get(p, "variant", "named")

    case variant do
      "named" -> broadcaster_named(topic, events, p)
      "default" -> broadcaster_default(topic, events, p)
      other -> {:refuse, "unknown_variant", inspect(other)}
    end
  end

  defp broadcaster_named(topic, events, p) do
    name = {:global, {__MODULE__, make_ref()}}

    case Broadcaster.start_link(name: name) do
      {:ok, srv} ->
        try do
          :ok = Broadcaster.subscribe(name, topic)
          :ok = Broadcaster.subscribe(name, topic)
          if p["unsubscribe_first"] == true, do: :ok = Broadcaster.unsubscribe(name, topic)
          Enum.each(events, fn ev -> :ok = Broadcaster.broadcast(name, topic, ev) end)
          received = drain_mailbox([])

          dropped =
            if p["drop_dead"] == true,
              do: drop_dead(name, topic),
              else: Broadcaster.dropped_count(name, topic)

          {:ok,
           %{
             "variant" => "named",
             "received" => Enum.map(received, &envelope_json/1),
             "dropped" => dropped
           }}
        after
          GenServer.stop(srv)
        end

      {:error, reason} ->
        {:refuse, "broadcaster_start_failed", inspect(reason, limit: 20)}
    end
  end

  # Default-name arities (start_link/0, subscribe/1, unsubscribe/1, broadcast/2,
  # dropped_count/1). When the app already runs the named broadcaster it is reused with a
  # unique topic; otherwise this request starts and synchronously stops one.
  defp broadcaster_default(topic, events, p) do
    {owned, srv} =
      case Process.whereis(Broadcaster) do
        nil ->
          case Broadcaster.start_link() do
            {:ok, pid} -> {true, pid}
            {:error, reason} -> {:error, reason}
          end

        _ ->
          {false, nil}
      end

    case owned do
      :error ->
        {:refuse, "broadcaster_start_failed", inspect(srv, limit: 20)}

      _ ->
        unique = topic <> "-" <> Integer.to_string(System.unique_integer([:positive]))

        try do
          :ok = Broadcaster.subscribe(unique)
          if p["unsubscribe_first"] == true, do: :ok = Broadcaster.unsubscribe(unique)
          Enum.each(events, fn ev -> :ok = Broadcaster.broadcast(unique, ev) end)
          received = drain_mailbox([])
          dropped = Broadcaster.dropped_count(unique)
          :ok = Broadcaster.unsubscribe(unique)

          {:ok,
           %{
             "variant" => "default",
             "received" => Enum.map(received, fn env -> envelope_json(%{env | topic: topic}) end),
             "dropped" => dropped
           }}
        after
          if owned, do: GenServer.stop(srv)
        end
    end
  end

  defp drain_mailbox(acc) do
    receive do
      {:ash_pplan_telemetry, env} -> drain_mailbox([env | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # A subscriber that subscribes then exits; the broadcaster's monitor must count the drop.
  # Bounded poll on the dropped_count observable (deadline, no sleep).
  defp drop_dead(name, topic) do
    parent = self()

    pid =
      spawn(fn ->
        :ok = Broadcaster.subscribe(name, topic)
        send(parent, {:dead_subscribed, self()})
      end)

    receive do
      {:dead_subscribed, ^pid} -> :ok
    after
      2_000 -> :ok
    end

    deadline = System.monotonic_time(:millisecond) + 2_000
    poll_dropped(name, topic, deadline)
  end

  defp poll_dropped(name, topic, deadline) do
    n = Broadcaster.dropped_count(name, topic)

    cond do
      n >= 1 -> n
      System.monotonic_time(:millisecond) >= deadline -> n
      true -> poll_dropped(name, topic, deadline)
    end
  end

  defp envelope_json(env), do: jsonable(env)

  # ── emitter scenario ─────────────────────────────────────────────────────

  defp run_emitter(topic, events, p) do
    mode = Map.get(p, "mode", "behaviour")
    variant = Map.get(p, "variant", "named")
    max = p["max"]

    with {:ok, start} <- emitter_start(variant, max) do
      {srv, name} = start

      try do
        returns = emit_all(mode, events, topic, name, p)
        counts = BufferingEmitter.counts(name)
        drained = BufferingEmitter.drain(name)

        {:ok,
         %{
           "mode" => mode,
           "returns" => returns,
           "counts" => %{
             "buffered" => counts.buffered,
             "evicted" => counts.evicted,
             "by_type" => Map.new(counts.by_type, fn {k, v} -> {to_string(k), v} end)
           },
           "envelopes" => Enum.map(drained, &envelope_json/1),
           "after_drain" =>
             jsonable(Map.take(BufferingEmitter.counts(name), [:buffered, :evicted]))
         }}
      after
        GenServer.stop(srv)
      end
    end
  end

  defp emitter_start("default", _max) do
    case Process.whereis(BufferingEmitter) do
      nil ->
        case BufferingEmitter.start_link() do
          {:ok, pid} -> {:ok, {pid, pid}}
          {:error, r} -> {:refuse, "emitter_start_failed", inspect(r, limit: 20)}
        end

      _ ->
        {:refuse, "default_name_taken", "BufferingEmitter already registered"}
    end
  end

  defp emitter_start("named", max) do
    opts = [name: {:global, {__MODULE__, make_ref()}}]
    opts = if is_integer(max) and max >= 1, do: Keyword.put(opts, :max, max), else: opts

    case BufferingEmitter.start_link(opts) do
      {:ok, pid} -> {:ok, {pid, pid}}
      {:error, r} -> {:refuse, "emitter_start_failed", inspect(r, limit: 20)}
    end
  end

  defp emitter_start(other, _), do: {:refuse, "unknown_variant", inspect(other)}

  defp emit_all("behaviour", events, topic, name, _p) do
    Enum.map(events, fn ev -> jsonable(BufferingEmitter.emit(ev, topic: topic, server: name)) end)
  end

  defp emit_all("dispatch", events, topic, name, p) do
    opts = if p["omit_topic"] == true, do: [server: name], else: [topic: topic, server: name]
    with_emit_impl(BufferingEmitter, fn -> Enum.map(events, &jsonable(Emit.emit(&1, opts))) end)
  end

  defp emit_all("noop", events, topic, name, _p) do
    with_emit_impl(Emit.Noop, fn ->
      Enum.map(events, &jsonable(Emit.emit(&1, topic: topic, server: name)))
    end)
  end

  defp emit_all(_other, _events, _topic, _name, _p), do: []

  defp with_emit_impl(impl, fun) do
    prior = Application.fetch_env(:ash_pplan, :emit_impl)
    Application.put_env(:ash_pplan, :emit_impl, impl)

    try do
      fun.()
    after
      case prior do
        {:ok, v} -> Application.put_env(:ash_pplan, :emit_impl, v)
        :error -> Application.delete_env(:ash_pplan, :emit_impl)
      end
    end
  end

  # ── event inspection ─────────────────────────────────────────────────────

  defp inspect_event("emit", event, _p) do
    {:ok,
     %{
       "vocab" => "emit",
       "type_of" => jsonable(E.type_of(event)),
       "run_id_of" => jsonable(E.run_id_of(event))
     }}
  end

  defp inspect_event("event", %mod{} = event, p) do
    if mod in original_structs() do
      base = %{
        "vocab" => "event",
        "type_of" => jsonable(Ev.type_of(event)),
        "run_id_of" => jsonable(Ev.run_id_of(event))
      }

      case {p["topic"], p["seq"]} do
        {nil, nil} ->
          {:ok, base}

        {topic, seq} when is_integer(seq) and seq >= 1 ->
          {:ok,
           Map.put(
             base,
             "to_event",
             jsonable(Map.delete(Ev.to_event(event, topic, seq), :emitted_at))
           )}

        {_, seq} ->
          {:refuse, "invalid_seq", "seq must be an integer >= 1, got #{inspect(seq)}"}
      end
    else
      {:refuse, "not_in_vocabulary", "#{inspect(mod)} is not an AshPPlan.Telemetry.Event struct"}
    end
  end

  defp inspect_event(other, _event, _p), do: {:refuse, "unknown_vocab", inspect(other)}

  defp original_structs do
    [
      Ev.CheckpointCommitted,
      Ev.RunStatusChanged,
      Ev.HazardTripped,
      Ev.LeaseExpired,
      Ev.ReceiptObserved
    ]
  end

  # ── event builders ───────────────────────────────────────────────────────

  defp build_events(list, scope) when is_list(list) do
    list
    |> Enum.reduce_while({:ok, []}, fn
      %{"type" => type} = m, {:ok, acc} when is_binary(type) ->
        case build_event(type, m, scope) do
          {:ok, ev} -> {:cont, {:ok, [ev | acc]}}
          {:refuse, _, _} = r -> {:halt, r}
        end

      _, _ ->
        {:halt, {:refuse, "bad_event", "each event needs a string type"}}
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      other -> other
    end
  end

  defp build_events(_, _), do: {:refuse, "bad_events", "events must be a list"}

  defp build_event(type, _p, :original) when type in @extended,
    do: {:refuse, "not_in_vocabulary", "#{type} is not an AshPPlan.Telemetry.Event type"}

  defp build_event(type, p, _scope) when type in @original or type in @extended,
    do: build_known(type, p)

  defp build_event(type, _p, _scope), do: {:refuse, "unknown_event_type", inspect(type)}

  defp build_known("checkpoint_committed", p) do
    with {:ok, run} <- fetch(p, "run_id"), {:ok, store} <- fetch(p, "store") do
      {:ok, E.checkpoint_committed(run, store, step_count: p["step_count"], meta: meta(p))}
    end
  end

  defp build_known("run_status_changed", p) do
    with {:ok, run} <- fetch(p, "run_id"),
         {:ok, from} <- fetch(p, "from"),
         {:ok, to} <- fetch(p, "to") do
      {:ok, E.run_status_changed(run, from, to, meta: meta(p))}
    end
  end

  defp build_known("hazard_tripped", p) do
    with {:ok, run} <- fetch(p, "run_id"), {:ok, hz} <- fetch(p, "hazard") do
      {:ok, E.hazard_tripped(run, hz, detail: p["detail"], meta: meta(p))}
    end
  end

  defp build_known("lease_expired", p) do
    with {:ok, id} <- fetch(p, "lease_id") do
      {:ok, E.lease_expired(id, owner: p["owner"], meta: meta(p))}
    end
  end

  defp build_known("receipt_observed", p) do
    with {:ok, run} <- fetch(p, "run_id"), {:ok, rid} <- fetch(p, "receipt_id") do
      {:ok, E.receipt_observed(run, rid, meta: meta(p))}
    end
  end

  defp build_known("lease_granted", p) do
    with {:ok, id} <- fetch(p, "lease_id") do
      {:ok, E.lease_granted(id, owner: p["owner"], meta: meta(p))}
    end
  end

  defp build_known("lease_released", p) do
    with {:ok, id} <- fetch(p, "lease_id") do
      {:ok, E.lease_released(id, owner: p["owner"], meta: meta(p))}
    end
  end

  defp build_known("invariant_refused", p) do
    with {:ok, run} <- fetch(p, "run_id"), {:ok, inv} <- fetch(p, "invariant") do
      {:ok, E.invariant_refused(run, inv, detail: p["detail"], meta: meta(p))}
    end
  end

  defp build_known("wal_integrity", p) do
    with {:ok, store} <- fetch(p, "store") do
      {:ok, E.wal_integrity(store, p["error"], run_id: p["run_id"], meta: meta(p))}
    end
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  defp meta(p), do: if(is_map(p["meta"]), do: p["meta"], else: nil)

  defp params(%Plug.Conn{body_params: %{} = p}) when not is_struct(p), do: p
  defp params(_), do: %{}

  defp fetch(params, key) do
    case Map.fetch(params, key) do
      {:ok, v} when not is_nil(v) -> {:ok, v}
      _ -> {:refuse, "missing_field", "#{key} required"}
    end
  end

  defp fetch_binary(params, key) do
    case fetch(params, key) do
      {:ok, v} when is_binary(v) -> {:ok, v}
      {:ok, _} -> {:refuse, "bad_field", "#{key} must be a string"}
      other -> other
    end
  end
end
