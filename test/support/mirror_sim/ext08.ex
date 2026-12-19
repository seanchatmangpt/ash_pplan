defmodule AshPPlan.MirrorSim.Ext08 do
  @moduledoc """
  Mirror-sim ext lane 08, mounted at `/ext08/*`.

  Closes KD-05, KD-49..KD-54: `Standing.Chain` (algorithm, genesis, digest, canonical, sealed?,
  unpaired, append_pending, append_outcome, seal), `Standing.Cached` (get_or_compute, identity,
  max_entries), `Standing.PortableProjection` constants, `Standing.Receipt` (layer_term, new,
  safe_ceilings), `Standing.SjBridge`, `Standing.plan_correct/2`, `ExecutionReceipt.run_identifier/1`.

  Non-JSON-able inputs (events, funs) are built server-side from a small `scenario` object
  (`run_id`, `selection: "swapped"`). `scenario_run/1` is public so courts build the identical
  direct-call input. Typed refusals are `{"refused":true,"broken_term":...}` with HTTP 422.
  """
  use Plug.Router

  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Standing
  alias AshPPlan.Standing.{Cached, Chain, PortableProjection, SjBridge}
  alias AshPPlan.Standing.Receipt

  plug(:match)
  plug(:dispatch)

  @epoch ~U[2026-01-01 00:00:00Z]
  @head String.duplicate("a", 40)
  @base String.duplicate("b", 40)
  @entry_field_map %{
    "entry_id" => :entry_id,
    "parent_hash" => :parent_hash,
    "phase" => :phase,
    "standing" => :standing,
    "subject" => :subject,
    "action" => :action,
    "pending_ref" => :pending_ref,
    "seal" => :seal
  }
  @entry_fields Map.keys(@entry_field_map)

  @doc "Surfaces mirrored by this area."
  @spec surfaces() :: [map()]
  def surfaces do
    [
      {Chain, :algorithm, 0, "/ext08/chain/constants"},
      {Chain, :genesis, 0, "/ext08/chain/constants"},
      {Chain, :digest, 1, "/ext08/chain/digest"},
      {Chain, :canonical, 1, "/ext08/chain/canonical"},
      {Chain, :sealed?, 1, "/ext08/chain/ops"},
      {Chain, :unpaired, 1, "/ext08/chain/ops"},
      {Chain, :append_pending, 4, "/ext08/chain/ops"},
      {Chain, :append_outcome, 5, "/ext08/chain/ops"},
      {Chain, :seal, 4, "/ext08/chain/ops"},
      {Cached, :get_or_compute, 3, "/ext08/cached/get_or_compute"},
      {Cached, :identity, 2, "/ext08/cached/identity"},
      {Cached, :max_entries, 0, "/ext08/cached/max_entries"},
      {PortableProjection, :direct_standings, 0, "/ext08/projection/constants"},
      {PortableProjection, :ggen_schema, 0, "/ext08/projection/constants"},
      {PortableProjection, :no_counterpart_standings, 0, "/ext08/projection/constants"},
      {Receipt, :layer_term, 1, "/ext08/receipt/layer_term"},
      {Receipt, :new, 1, "/ext08/receipt/new"},
      {Receipt, :safe_ceilings, 0, "/ext08/receipt/safe_ceilings"},
      {SjBridge, :map, 2, "/ext08/sj/map"},
      {SjBridge, :map, 3, "/ext08/sj/map"},
      {SjBridge, :statuses, 0, "/ext08/sj/constants"},
      {SjBridge, :terminal?, 1, "/ext08/sj/terminal"},
      {SjBridge, :terminal_outcomes, 0, "/ext08/sj/constants"},
      {Standing, :plan_correct, 2, "/ext08/standing/plan_correct"},
      {ExecutionReceipt, :run_identifier, 1, "/ext08/execution_receipt/run_identifier"}
    ]
    |> Enum.map(fn {m, f, a, r} -> %{module: m, fun: f, arity: a, route: r} end)
  end

  @doc """
  The server-side run for a scenario object: two ordered events, tasks a -> b, providers p1/p2.
  `"selection" => "swapped"` swaps providers so the plan layer is lost.
  """
  @spec scenario_run(map()) :: {:ok, map()} | {:error, String.t()}
  def scenario_run(%{} = s) do
    run_id = Map.get(s, "run_id", "ext08-run")

    if is_binary(run_id) do
      selection =
        if s["selection"] == "swapped",
          do: %{"a" => "p2", "b" => "p1"},
          else: %{"a" => "p1", "b" => "p2"}

      ev = fn id, task, seq, prov ->
        %Event{
          id: id,
          activity: "task_executed",
          timestamp: DateTime.add(@epoch, seq, :second),
          objects: [],
          attributes: %{task: task, seq: seq, provider: prov, outcome: "ok"},
          subject_id: "subject-1"
        }
      end

      {:ok,
       %{
         events: [ev.("e1", "a", 1, "p1"), ev.("e2", "b", 2, "p2")],
         model: %{tasks: [%{id: "a", depends_on: []}, %{id: "b", depends_on: ["a"]}]},
         selection: selection,
         fond_gates: [],
         run_id: run_id,
         subject_id: "subject-1",
         head: @head,
         base: @base,
         repo: "ash_pplan",
         observation: %{"x" => 1},
         execution: {1, 1},
         consequence: [{"file_exists", true}]
       }}
    else
      {:error, "scenario run_id must be a string"}
    end
  end

  def scenario_run(_), do: {:error, "scenario must be an object"}

  # ---- chain ----

  get "/chain/constants" do
    ok(conn, %{"algorithm" => Chain.algorithm(), "genesis" => Chain.genesis()})
  end

  post "/chain/digest" do
    case params(conn)["text"] do
      t when is_binary(t) -> ok(conn, %{"digest" => Chain.digest(t)})
      _ -> refuse(conn, "chain_malformed", "text must be a string")
    end
  end

  post "/chain/canonical" do
    e = map(params(conn)["entry"])

    case entry_from(e) do
      {:ok, entry} ->
        try do
          text = Chain.canonical(entry)
          ok(conn, %{"canonical" => text, "hash" => Chain.digest(text)})
        rescue
          err in [ArgumentError, Protocol.UndefinedError] ->
            refuse(conn, "chain_malformed_entry", Exception.message(err))
        end

      {:error, missing} ->
        refuse(conn, "chain_malformed_entry", "missing fields: #{Enum.join(missing, ",")}")
    end
  end

  # ops: [{op: pending|outcome|seal, id, subject, action, standing}]; optional tamper edits one
  # entry field after construction WITHOUT rehashing, so verify must refuse.
  post "/chain/ops" do
    p = params(conn)

    with {:ok, chain} <- run_ops(list(p["ops"])),
         {:ok, chain} <- tamper(chain, p["tamper"]) do
      verified = safe_verify(chain)

      if verified do
        ok(conn, %{
          "entries" => chain,
          "sealed" => Chain.sealed?(chain),
          "unpaired" => Chain.unpaired(chain),
          "head" => Chain.head(chain),
          "verified" => true
        })
      else
        refuse(conn, "chain_broken", "hash chain verification failed")
      end
    else
      {:error, reason} when is_atom(reason) -> refuse(conn, "chain_#{reason}", reason)
      {:error, reason} -> refuse(conn, "chain_malformed", reason)
    end
  end

  # ---- cached ----

  get "/cached/max_entries" do
    ok(conn, %{"max_entries" => Cached.max_entries()})
  end

  post "/cached/identity" do
    p = params(conn)

    with {:ok, run} <- scenario_run(map(p["scenario"])),
         true <- is_map(p["scenario"]) or {:error, "scenario must be an object"} do
      id = Cached.identity(run, cache_opts(p["opts"]))
      ok(conn, %{"identity" => Base.encode16(id, case: :lower), "bytes" => byte_size(id)})
    else
      {:error, reason} -> refuse(conn, "malformed_scenario", reason)
    end
  end

  # First call computes (the fun reports to this request process), second is a cache hit.
  post "/cached/get_or_compute" do
    p = params(conn)

    with true <- is_map(p["scenario"]) or {:error, "scenario must be an object"},
         {:ok, run} <- scenario_run(p["scenario"]) do
      opts = cache_opts(p["opts"])
      me = self()

      fun = fn ->
        send(me, :ext08_computed)
        {:ok, %{"echo" => p["value"]}}
      end

      first = Cached.get_or_compute(run, opts, fun)
      first_computed = drain_computed()
      second = Cached.get_or_compute(run, opts, fun)
      second_computed = drain_computed()

      ok(conn, %{
        "first" => jsonable(first),
        "second" => jsonable(second),
        "first_computed" => first_computed,
        "second_computed" => second_computed
      })
    else
      {:error, reason} -> refuse(conn, "malformed_scenario", reason)
    end
  end

  # ---- projection ----

  get "/projection/constants" do
    ok(conn, %{
      "direct_standings" => PortableProjection.direct_standings(),
      "ggen_schema" => PortableProjection.ggen_schema(),
      "no_counterpart_standings" => PortableProjection.no_counterpart_standings()
    })
  end

  # ---- receipt ----

  get "/receipt/safe_ceilings" do
    ok(conn, %{"safe_ceilings" => Receipt.safe_ceilings()})
  end

  post "/receipt/layer_term" do
    case Receipt.layer_term(params(conn)["layer"]) do
      {:error, %{broken_term: t}} -> refuse(conn, t, "unknown verdict layer")
      term -> ok(conn, %{"broken_term" => term})
    end
  end

  # strict: true refuses an invalid receipt (tampered/missing field) with its R_* broken term.
  post "/receipt/new" do
    p = params(conn)

    case p["attrs"] do
      %{} = attrs ->
        r = Receipt.new(attrs)

        case {Receipt.validate(r), p["strict"] == true} do
          {{:error, %{broken_term: t} = e}, true} ->
            refuse(conn, t, inspect(Map.delete(e, :broken_term), limit: 20))

          {v, _} ->
            ok(conn, %{"receipt" => Receipt.to_map(r), "valid" => v == :ok})
        end

      _ ->
        refuse(conn, "malformed_receipt", "attrs must be an object")
    end
  end

  # ---- sj bridge ----

  get "/sj/constants" do
    ok(conn, %{
      "statuses" => SjBridge.statuses(),
      "terminal_outcomes" => SjBridge.terminal_outcomes()
    })
  end

  post "/sj/terminal" do
    ok(conn, %{"terminal" => SjBridge.terminal?(params(conn)["status"])})
  end

  post "/sj/map" do
    p = params(conn)
    opts = ladder_opts(p["opts"])

    cond do
      not is_binary(p["value"]) ->
        refuse(conn, "sj_bad_value", "value must be a string")

      Map.has_key?(p, "scenario") ->
        case scenario_run(p["scenario"]) do
          {:ok, run} -> sj_result(conn, SjBridge.map(p["value"], run, opts))
          {:error, reason} -> refuse(conn, "malformed_scenario", reason)
        end

      true ->
        sj_result(conn, SjBridge.map(p["value"], opts))
    end
  end

  # ---- standing / execution receipt ----

  post "/standing/plan_correct" do
    case scenario_run(map(params(conn)["scenario"])) do
      {:ok, run} ->
        verdict = Standing.plan_correct(run.events, Map.take(run, [:model, :selection]))
        ok(conn, %{"verdict" => verdict_json(verdict)})

      {:error, reason} ->
        refuse(conn, "malformed_scenario", reason)
    end
  end

  post "/execution_receipt/run_identifier" do
    p = params(conn)

    if Map.has_key?(p, "run_id"),
      do: ok(conn, %{"run_identifier" => ExecutionReceipt.run_identifier(p["run_id"])}),
      else: refuse(conn, "missing_run_id", "run_id is required")
  end

  match _ do
    Json.refuse(
      conn,
      "unknown_route",
      "no ext08 route for #{conn.method} #{conn.request_path}",
      404
    )
  end

  # ---- helpers ----

  defp ok(conn, data), do: Json.send_json(conn, 200, data)
  defp refuse(conn, term, reason), do: Json.refuse(conn, term, reason)

  defp params(conn) do
    case conn.body_params do
      %{} = m when not is_struct(m) -> m
      _ -> %{}
    end
  end

  defp map(m) when is_map(m), do: m
  defp map(_), do: %{}
  defp list(l) when is_list(l), do: l
  defp list(_), do: []

  defp drain_computed do
    receive do
      :ext08_computed -> true
    after
      0 -> false
    end
  end

  defp cache_opts(%{} = o) do
    cmds =
      for c <- list(o["replay_commands"]),
          is_map(c),
          do: %{cmd: c["cmd"], cwd: c["cwd"], exit: c["exit"]}

    [replay_commands: cmds]
  end

  defp cache_opts(_), do: []

  defp ladder_opts(o), do: cache_opts(o)

  defp entry_from(e) do
    case Enum.reject(@entry_fields, &Map.has_key?(e, &1)) do
      [] -> {:ok, Map.new(@entry_field_map, fn {k, atom} -> {atom, Map.fetch!(e, k)} end)}
      missing -> {:error, missing}
    end
  end

  defp run_ops(ops) do
    Enum.reduce_while(ops, {:ok, []}, fn op, {:ok, chain} ->
      case apply_op(op, chain) do
        {:ok, c} -> {:cont, {:ok, c}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp apply_op(%{"op" => "pending", "id" => i, "subject" => s, "action" => a}, chain)
       when is_binary(i) and is_binary(s) and is_binary(a),
       do: Chain.append_pending(chain, i, s, a)

  defp apply_op(
         %{"op" => "outcome", "id" => i, "standing" => st, "subject" => s, "action" => a},
         chain
       )
       when is_binary(i) and is_binary(st) and is_binary(s) and is_binary(a),
       do: Chain.append_outcome(chain, i, st, s, a)

  defp apply_op(%{"op" => "seal", "id" => i, "standing" => st, "subject" => s}, chain)
       when is_binary(i) and is_binary(st) and is_binary(s),
       do: Chain.seal(chain, i, st, s)

  defp apply_op(_, _), do: {:error, "each op needs op pending|outcome|seal with binary fields"}

  defp tamper(chain, nil), do: {:ok, chain}

  defp tamper(chain, %{"index" => i, "field" => f, "value" => v})
       when is_integer(i) and is_map_key(@entry_field_map, f) and i >= 0 and i < length(chain),
       do: {:ok, List.update_at(chain, i, &Map.put(&1, Map.fetch!(@entry_field_map, f), v))}

  defp tamper(_, _), do: {:error, "tamper needs integer index in range and a chain entry field"}

  defp safe_verify(chain) do
    Chain.verify(chain)
  rescue
    _ -> false
  end

  defp sj_result(conn, {:ok, m}), do: ok(conn, jsonable(m))

  defp sj_result(conn, {:error, %{broken_term: t} = e}),
    do: refuse(conn, t, inspect(Map.delete(e, :broken_term), limit: 20))

  defp sj_result(conn, {:error, %{reason: r} = e}), do: refuse(conn, r, inspect(e, limit: 20))
  defp sj_result(conn, {:error, e}), do: refuse(conn, "sj_refused", inspect(e, limit: 20))

  defp verdict_json(:ok), do: "ok"
  defp verdict_json({:error, t}), do: %{"error" => inspect(t, limit: 20)}

  defp jsonable(nil), do: nil
  defp jsonable(%DateTime{} = d), do: DateTime.to_iso8601(d)
  defp jsonable(%_{} = s), do: s |> Map.from_struct() |> jsonable()
  defp jsonable(m) when is_map(m), do: Map.new(m, fn {k, v} -> {to_string(k), jsonable(v)} end)
  defp jsonable(l) when is_list(l), do: Enum.map(l, &jsonable/1)
  defp jsonable(a) when is_atom(a) and a not in [true, false], do: Atom.to_string(a)
  defp jsonable(t) when is_tuple(t), do: t |> Tuple.to_list() |> jsonable()
  defp jsonable(v), do: v
end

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

defmodule AshPPlan.MirrorSim.Ext10 do
  @moduledoc """
  Mirror-sim area `/ext10/*`: process-evidence surfaces closing KD-16..KD-19.

  Routes (all JSON; events are `{"id","activity","timestamp","objects":[[t,id,q]],
  "attributes","subject_id"}`):

    * `POST /ext10/pe/events_from_receipt`  `{"receipt","subject","tasks","realizations","failed_task"}`
    * `POST /ext10/xaas/row`                `{"events"}` -> xaas OcelNdjson row
    * `POST /ext10/xaas/ndjson`             `{"events"}` -> `{"line": "..."}`
    * `GET  /ext10/ex4pm/available`
    * `POST /ext10/ex4pm/to_events`         `{"events","available"}`
    * `POST /ext10/ex4pm/to_event_log`      `{"events","available"}`
    * `GET  /ext10/ashex4pm/available` and `/ext10/ashex4pm/ex4pm_available`
    * `POST /ext10/ashex4pm/envelope|validate|ingest` `{"events","ctx"}`
    * `POST /ext10/ashex4pm/activities`     `{"resource": "Elixir.Mod"}`

  Real collaborators only. `Thing` is a real Ash resource declaring one ex4pm activity, so
  `activities/1` has a positive subject. Refusals are typed 422.
  """
  use Plug.Router

  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.{AshEx4pm, Ex4pm, Xaas}
  alias AshPPlan.ProcessEvidence.Event, as: PEvent

  defmodule Thing do
    @moduledoc false
    use Ash.Resource, domain: nil, data_layer: Ash.DataLayer.Ets, extensions: [Elixir.AshEx4pm]

    ex4pm do
      activity(:thing_created, on: :create)
    end

    attributes do
      uuid_primary_key(:id)
    end

    actions do
      defaults([:read])
      create(:create)
    end
  end

  plug(:match)
  plug(:dispatch)

  @doc "Surfaces mirrored by this area."
  @spec surfaces() :: [map()]
  def surfaces do
    pe = "/ext10/pe/events_from_receipt"

    [
      %{module: ProcessEvidence, fun: :events_from_receipt, arity: 2, route: pe},
      %{module: ProcessEvidence, fun: :events_from_receipt, arity: 3, route: pe},
      %{module: Xaas, fun: :to_row, arity: 1, route: "/ext10/xaas/row"},
      %{module: Xaas, fun: :to_ndjson_line, arity: 1, route: "/ext10/xaas/ndjson"},
      %{module: Ex4pm, fun: :available?, arity: 0, route: "/ext10/ex4pm/available"},
      %{module: Ex4pm, fun: :to_events, arity: 1, route: "/ext10/ex4pm/to_events"},
      %{module: Ex4pm, fun: :to_events, arity: 2, route: "/ext10/ex4pm/to_events"},
      %{module: Ex4pm, fun: :to_event_log, arity: 1, route: "/ext10/ex4pm/to_event_log"},
      %{module: Ex4pm, fun: :to_event_log, arity: 2, route: "/ext10/ex4pm/to_event_log"},
      %{module: AshEx4pm, fun: :available?, arity: 0, route: "/ext10/ashex4pm/available"},
      %{
        module: AshEx4pm,
        fun: :ex4pm_available?,
        arity: 0,
        route: "/ext10/ashex4pm/ex4pm_available"
      },
      %{module: AshEx4pm, fun: :envelope, arity: 1, route: "/ext10/ashex4pm/envelope"},
      %{module: AshEx4pm, fun: :envelope, arity: 2, route: "/ext10/ashex4pm/envelope"},
      %{module: AshEx4pm, fun: :validate, arity: 1, route: "/ext10/ashex4pm/validate"},
      %{module: AshEx4pm, fun: :validate, arity: 2, route: "/ext10/ashex4pm/validate"},
      %{module: AshEx4pm, fun: :ingest, arity: 1, route: "/ext10/ashex4pm/ingest"},
      %{module: AshEx4pm, fun: :ingest, arity: 2, route: "/ext10/ashex4pm/ingest"},
      %{module: AshEx4pm, fun: :activities, arity: 1, route: "/ext10/ashex4pm/activities"}
    ]
  end

  # -- ProcessEvidence --------------------------------------------------------

  post "/pe/events_from_receipt" do
    p = params(conn)

    with {:ok, receipt} <- decode_receipt(p["receipt"]),
         {:ok, subject} <- decode_subject(p["subject"]),
         {:ok, tasks} <- decode_tasks(p["tasks"]) do
      has_opts? = Enum.any?(["tasks", "realizations", "failed_task"], &Map.has_key?(p, &1))

      events =
        if has_opts? do
          opts =
            [tasks: tasks, realizations: reals(p["realizations"])] ++
              if(p["failed_task"], do: [failed_task: p["failed_task"]], else: [])

          ProcessEvidence.events_from_receipt(receipt, subject, opts)
        else
          ProcessEvidence.events_from_receipt(receipt, subject)
        end

      Json.send_json(conn, 200, %{"events" => Enum.map(events, &event_json/1)})
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  # -- Xaas -------------------------------------------------------------------

  post "/xaas/row" do
    with_events(conn, fn events ->
      case Xaas.to_row(events) do
        {:ok, row} -> Json.send_json(conn, 200, row)
        {:error, refusal} -> refuse_map(conn, refusal)
      end
    end)
  end

  post "/xaas/ndjson" do
    with_events(conn, fn events ->
      case Xaas.to_ndjson_line(events) do
        {:ok, line} -> Json.send_json(conn, 200, %{"line" => line})
        {:error, refusal} -> refuse_map(conn, refusal)
      end
    end)
  end

  # -- Ex4pm adapter ----------------------------------------------------------

  get "/ex4pm/available" do
    Json.send_json(conn, 200, %{"available" => Ex4pm.available?()})
  end

  post "/ex4pm/to_events" do
    with_events(conn, fn events ->
      result =
        case avail_opts(params(conn)) do
          nil -> Ex4pm.to_events(events)
          opts -> Ex4pm.to_events(events, opts)
        end

      case result do
        {:ok, evs} -> Json.send_json(conn, 200, %{"events" => Enum.map(evs, &ex_event_json/1)})
        {:error, e} -> refuse_map(conn, e)
      end
    end)
  end

  post "/ex4pm/to_event_log" do
    with_events(conn, fn events ->
      result =
        case avail_opts(params(conn)) do
          nil -> Ex4pm.to_event_log(events)
          opts -> Ex4pm.to_event_log(events, opts)
        end

      case result do
        {:ok, log} -> Json.send_json(conn, 200, log_json(log))
        {:error, e} -> refuse_map(conn, e)
      end
    end)
  end

  # -- AshEx4pm adapter -------------------------------------------------------

  get "/ashex4pm/available" do
    Json.send_json(conn, 200, %{"available" => AshEx4pm.available?()})
  end

  get "/ashex4pm/ex4pm_available" do
    Json.send_json(conn, 200, %{"available" => AshEx4pm.ex4pm_available?()})
  end

  post "/ashex4pm/envelope" do
    with_events_ctx(conn, fn events, ctx ->
      env = if ctx == [], do: AshEx4pm.envelope(events), else: AshEx4pm.envelope(events, ctx)
      Json.send_json(conn, 200, env)
    end)
  end

  post "/ashex4pm/validate" do
    with_events_ctx(conn, fn events, ctx ->
      result = if ctx == [], do: AshEx4pm.validate(events), else: AshEx4pm.validate(events, ctx)

      case result do
        {:ok, v} ->
          Json.send_json(conn, 200, %{
            "ok" => true,
            "schema" => v.schema,
            "event_count" => length(v.events)
          })

        {:error, e} ->
          refuse_map(conn, e)
      end
    end)
  end

  post "/ashex4pm/ingest" do
    with_events_ctx(conn, fn events, ctx ->
      ctx = ctx ++ [ingest_opts: [store: nil, miner: nil]]

      case AshEx4pm.ingest(events, ctx) do
        {:ok, r} ->
          Json.send_json(conn, 200, %{
            "status" => to_string(r.status),
            "event_count" => r.event_count,
            "object_count" => r.object_count,
            "subject_hash" => jsonable(r.subject_hash)
          })

        {:error, e} ->
          refuse_map(conn, e)
      end
    end)
  end

  post "/ashex4pm/activities" do
    case resolve_resource(params(conn)["resource"]) do
      {:ok, mod} ->
        case AshEx4pm.activities(mod) do
          {:ok, acts} ->
            Json.send_json(conn, 200, %{
              "activities" =>
                Enum.map(acts, &%{"name" => to_string(&1.name), "on" => to_string(&1.on)})
            })

          {:error, e} ->
            refuse_map(conn, e)
        end

      {:refuse, term, reason} ->
        Json.refuse(conn, term, reason)
    end
  end

  match _ do
    Json.refuse(
      conn,
      "unknown_route",
      "no ext10 route for #{conn.method} #{conn.request_path}",
      404
    )
  end

  # -- helpers ----------------------------------------------------------------

  defp params(%Plug.Conn{body_params: %{} = p}) when not is_struct(p), do: p
  defp params(_), do: %{}

  defp with_events(conn, fun) do
    case decode_events(params(conn)["events"]) do
      {:ok, events} -> fun.(events)
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  defp with_events_ctx(conn, fun) do
    p = params(conn)

    with {:ok, events} <- decode_events(p["events"]),
         {:ok, ctx} <- decode_ctx(p["ctx"]) do
      fun.(events, ctx)
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  defp avail_opts(%{"available" => false}), do: [available?: false]
  defp avail_opts(_), do: nil

  # typed adapter refusals (atom-keyed maps or Ex4pm.Refusal structs) -> 422
  defp refuse_map(conn, %{code: code, message: msg}), do: Json.refuse(conn, code, msg)

  defp refuse_map(conn, %{reason: reason} = e),
    do: Json.refuse(conn, reason, inspect(Map.delete(e, :reason), limit: 20))

  defp refuse_map(conn, other),
    do: Json.refuse(conn, "adapter_refused", inspect(other, limit: 20))

  defp resolve_resource(name) when is_binary(name) and name != "" do
    mod = Module.concat([name])

    if Code.ensure_loaded?(mod),
      do: {:ok, mod},
      else: {:refuse, "unknown_resource", "module not loaded: #{name}"}
  end

  defp resolve_resource(_), do: {:refuse, "missing_field", "resource (string) required"}

  defp decode_receipt(
         %{"plan_iri" => iri, "status" => st, "started_at" => s, "finished_at" => f} = m
       )
       when is_binary(iri) and is_binary(s) and is_binary(f) do
    with {:ok, status} <- decode_status(st),
         {:ok, sdt, _} <- iso(s),
         {:ok, fdt, _} <- iso(f) do
      {:ok,
       %ExecutionReceipt{
         plan_iri: iri,
         run_id: m["run_id"] || "run-1",
         status: status,
         started_at: sdt,
         finished_at: fdt,
         duration_us: 0,
         outcome_digest: "ni:///sha-512;mirror-sim"
       }}
    else
      _ -> {:refuse, "bad_receipt", "status or timestamps invalid"}
    end
  end

  defp decode_receipt(_),
    do: {:refuse, "bad_receipt", "receipt needs plan_iri, status, started_at, finished_at"}

  defp iso(s), do: DateTime.from_iso8601(s)

  defp decode_status(s) when s in ["succeeded", "halted", "failed", "unknown"],
    do: {:ok, String.to_existing_atom(s)}

  defp decode_status(_), do: {:error, :status}

  defp decode_subject(%{"id" => id}) when is_binary(id), do: {:ok, %{id: id}}
  defp decode_subject(nil), do: {:ok, %{}}
  defp decode_subject(_), do: {:refuse, "bad_subject", "subject must be {\"id\": string}"}

  defp decode_tasks(nil), do: {:ok, []}

  defp decode_tasks(list) when is_list(list) do
    if Enum.all?(list, &(is_map(&1) and is_binary(&1["id"]))),
      do: {:ok, Enum.map(list, &%{id: &1["id"], capability: &1["capability"]})},
      else: {:refuse, "bad_tasks", "each task needs a string id"}
  end

  defp decode_tasks(_), do: {:refuse, "bad_tasks", "tasks must be a list"}

  defp reals(m) when is_map(m), do: m
  defp reals(_), do: %{}

  defp decode_ctx(nil), do: {:ok, []}

  defp decode_ctx(m) when is_map(m) do
    with {:ok, subject} <- ctx_subject(m["subject"]),
         {:ok, realization} <- ctx_realization(m["realization"]) do
      ctx =
        [
          subject: subject,
          task: m["task"],
          realization: realization,
          authority: m["authority"],
          evidence: m["evidence"]
        ]
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)

      {:ok, ctx}
    end
  end

  defp decode_ctx(_), do: {:refuse, "bad_ctx", "ctx must be an object"}

  defp ctx_subject(nil), do: {:ok, nil}

  defp ctx_subject(%{"id" => id} = s) when is_binary(id),
    do: {:ok, %{id: id, workflow: s["workflow"], digest: s["digest"]}}

  defp ctx_subject(_), do: {:refuse, "bad_ctx", "ctx.subject needs a string id"}

  defp ctx_realization(nil), do: {:ok, nil}

  defp ctx_realization(%{"capability" => cap, "provider" => prov} = r)
       when is_binary(cap) and is_binary(prov) do
    {:ok,
     %{
       capability: cap,
       provider: prov,
       binding: %{adapter: r["adapter"], op: r["op"]}
     }}
  end

  defp ctx_realization(_),
    do: {:refuse, "bad_ctx", "ctx.realization needs capability and provider strings"}

  defp decode_events(nil), do: {:refuse, "missing_field", "events required"}

  defp decode_events(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn raw, {:ok, acc} ->
      case decode_event(raw) do
        {:ok, ev} -> {:cont, {:ok, [ev | acc]}}
        {:refuse, _, _} = r -> {:halt, r}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      other -> other
    end
  end

  defp decode_events(_), do: {:refuse, "bad_events", "events must be a list"}

  defp decode_event(%{"id" => id, "activity" => act, "timestamp" => ts} = m)
       when is_binary(id) and is_binary(act) and is_binary(ts) do
    with {:ok, dt, _} <- DateTime.from_iso8601(ts),
         {:ok, objs} <- decode_objects(m["objects"] || []) do
      {:ok,
       %PEvent{
         id: id,
         activity: act,
         timestamp: dt,
         objects: objs,
         attributes: if(is_map(m["attributes"]), do: m["attributes"], else: %{}),
         subject_id: m["subject_id"]
       }}
    else
      {:error, _} -> {:refuse, "invalid_timestamp", "event #{id}: #{ts}"}
      {:refuse, _, _} = r -> r
    end
  end

  defp decode_event(_), do: {:refuse, "bad_event", "event needs string id, activity, timestamp"}

  defp decode_objects(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn
      [t, i, q], {:ok, acc} when is_binary(t) and is_binary(i) and is_binary(q) ->
        {:cont, {:ok, [{t, i, q} | acc]}}

      _, _ ->
        {:halt, {:refuse, "bad_object", "objects are [type, id, qualifier] string triples"}}
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      other -> other
    end
  end

  defp decode_objects(_), do: {:refuse, "bad_object", "objects must be a list"}

  defp event_json(%PEvent{} = e) do
    %{
      "id" => e.id,
      "activity" => e.activity,
      "timestamp" => DateTime.to_iso8601(e.timestamp),
      "objects" => Enum.map(e.objects, fn {t, i, q} -> [t, i, q] end),
      "attributes" => jsonable(e.attributes),
      "subject_id" => e.subject_id
    }
  end

  defp ex_event_json(e) do
    %{
      "id" => e.id,
      "activity" => e.activity,
      "timestamp" => DateTime.to_iso8601(e.timestamp),
      "object_ids" => e.object_ids,
      "relationships" =>
        Enum.map(e.relationships, &%{"object_id" => &1.object_id, "qualifier" => &1.qualifier}),
      "attributes" => jsonable(e.attributes)
    }
  end

  defp log_json(log) do
    %{
      "events" => Enum.map(log.events, &ex_event_json/1),
      "objects" =>
        log.objects
        |> Map.values()
        |> Enum.sort_by(& &1.id)
        |> Enum.map(&%{"id" => &1.id, "type" => &1.type}),
      "metadata" => jsonable(log.metadata)
    }
  end

  defp jsonable(%DateTime{} = d), do: DateTime.to_iso8601(d)
  defp jsonable(%_{} = s), do: s |> Map.from_struct() |> jsonable()
  defp jsonable(m) when is_map(m), do: Map.new(m, fn {k, v} -> {to_string(k), jsonable(v)} end)
  defp jsonable(l) when is_list(l), do: Enum.map(l, &jsonable/1)
  defp jsonable(v) when is_boolean(v) or is_nil(v), do: v
  defp jsonable(v) when is_atom(v), do: Atom.to_string(v)
  defp jsonable(v) when is_binary(v) or is_number(v), do: v
  defp jsonable(v), do: inspect(v, limit: 20)
end
