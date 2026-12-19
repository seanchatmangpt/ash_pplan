defmodule AshPPlan.MirrorSim.Telemetry do
  @moduledoc """
  Mirror-sim area `/telemetry/*`: drives the real `AshPPlan.Telemetry.Emit.Event`
  constructors, a real `AshPPlan.Telemetry.Emit.BufferingEmitter`, the real
  `AshPPlan.ProcessEvidence.export/3` and the real `AshPPlan.ProcessEvidence.Ex4pm` adapter.

  Routes:

    * `POST /telemetry/emit`          body `{"type", "topic", ...fields}` -> envelope seq
    * `GET  /telemetry/drain`         NDJSON, one envelope per line (empties the ring)
    * `GET  /telemetry/counts`        buffered/evicted/by_type
    * `POST /telemetry/ocel/export`   body `{"events":[...], "legacy":bool}` -> OCEL 2.0 JSON
    * `POST /telemetry/ocel/ex4pm`    body `{"events":[...]}` -> OCEL 2.0 JSON via Ex4pm
    * `POST /telemetry/ocel/parse`    body `{"json": "<ocel>"}` -> events read by Ex4pm.OCEL

  The buffer is a named, unlinked `BufferingEmitter` owned by the sim (`stop_buffer/0` ends it).
  Refusals are typed 422 `{"refused":true,...}`.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.Ex4pm
  alias AshPPlan.ProcessEvidence.Event, as: PEvent
  alias AshPPlan.Telemetry.Emit.BufferingEmitter
  alias AshPPlan.Telemetry.Emit.Event, as: E

  @buffer __MODULE__.Buffer

  plug(:match)
  plug(:dispatch)

  @doc "Surfaces mirrored by this area."
  @spec surfaces() :: [map()]
  def surfaces do
    [
      %{module: E, fun: :checkpoint_committed, arity: 3, route: "/telemetry/emit"},
      %{module: E, fun: :run_status_changed, arity: 4, route: "/telemetry/emit"},
      %{module: E, fun: :hazard_tripped, arity: 3, route: "/telemetry/emit"},
      %{module: E, fun: :lease_expired, arity: 2, route: "/telemetry/emit"},
      %{module: E, fun: :receipt_observed, arity: 3, route: "/telemetry/emit"},
      %{module: E, fun: :lease_granted, arity: 2, route: "/telemetry/emit"},
      %{module: E, fun: :lease_released, arity: 2, route: "/telemetry/emit"},
      %{module: E, fun: :invariant_refused, arity: 3, route: "/telemetry/emit"},
      %{module: E, fun: :wal_integrity, arity: 3, route: "/telemetry/emit"},
      %{module: BufferingEmitter, fun: :emit, arity: 2, route: "/telemetry/emit"},
      %{module: BufferingEmitter, fun: :drain, arity: 1, route: "/telemetry/drain"},
      %{module: BufferingEmitter, fun: :counts, arity: 1, route: "/telemetry/counts"},
      %{module: ProcessEvidence, fun: :export, arity: 3, route: "/telemetry/ocel/export"},
      %{module: Ex4pm, fun: :export, arity: 3, route: "/telemetry/ocel/ex4pm"},
      %{module: Ex4pm, fun: :parse, arity: 2, route: "/telemetry/ocel/parse"}
    ]
  end

  @doc "Stop the sim-owned buffer if running (test cleanup)."
  @spec stop_buffer() :: :ok
  def stop_buffer do
    case Process.whereis(@buffer) do
      nil -> :ok
      pid -> if Process.alive?(pid), do: GenServer.stop(pid), else: :ok
    end
  catch
    :exit, _ -> :ok
  end

  @doc "Name of the sim-owned buffer."
  @spec buffer_name() :: atom()
  def buffer_name, do: @buffer

  post "/emit" do
    params = params(conn)

    with {:ok, type} <- fetch(params, "type"),
         {:ok, topic} <- fetch(params, "topic"),
         {:ok, event} <- build_event(type, params) do
      ensure_buffer()
      :ok = BufferingEmitter.emit(event, topic: topic, server: @buffer)
      %{buffered: n} = BufferingEmitter.counts(@buffer)
      Json.send_json(conn, 200, %{"emitted" => true, "type" => type, "buffered" => n})
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  get "/drain" do
    ensure_buffer()

    body =
      @buffer
      |> BufferingEmitter.drain()
      |> Enum.map_join("", fn env -> Json.encode!(envelope(env)) <> "\n" end)

    conn
    |> put_resp_content_type("application/x-ndjson")
    |> send_resp(200, body)
  end

  get "/counts" do
    ensure_buffer()
    c = BufferingEmitter.counts(@buffer)

    Json.send_json(conn, 200, %{
      "buffered" => c.buffered,
      "evicted" => c.evicted,
      "by_type" => Map.new(c.by_type, fn {k, v} -> {to_string(k), v} end)
    })
  end

  post "/ocel/export" do
    params = params(conn)

    with {:ok, raw} <- fetch(params, "events"),
         {:ok, events} <- decode_events(raw) do
      result =
        case params["legacy"] do
          true -> ProcessEvidence.export(events, :ocel2_json, legacy: true)
          _ -> ProcessEvidence.export(events, :ocel2_json, [])
        end

      respond_export(conn, result)
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  post "/ocel/ex4pm" do
    params = params(conn)

    with {:ok, raw} <- fetch(params, "events"),
         {:ok, events} <- decode_events(raw) do
      respond_export(conn, Ex4pm.export(events, :ocel2_json, []))
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  post "/ocel/parse" do
    case params(conn)["json"] do
      json when is_binary(json) ->
        case Ex4pm.parse(json, []) do
          {:ok, log} ->
            Json.send_json(conn, 200, %{
              "events" => Enum.map(log.events, &%{"id" => &1.id, "activity" => &1.activity})
            })

          {:error, %{reason: reason} = e} ->
            Json.refuse(conn, reason, inspect(Map.get(e, :detail)))

          {:error, other} ->
            Json.refuse(conn, "ocel_parse_failed", inspect(other, limit: 20))
        end

      _ ->
        Json.refuse(conn, "missing_field", "json (string) required")
    end
  end

  match _ do
    Json.refuse(
      conn,
      "unknown_route",
      "no telemetry route for #{conn.method} #{conn.request_path}",
      404
    )
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  defp respond_export(conn, {:ok, json}) when is_binary(json) do
    conn |> put_resp_content_type("application/json") |> send_resp(200, json)
  end

  defp respond_export(conn, {:error, %{reason: reason} = e}),
    do: Json.refuse(conn, reason, inspect(Map.delete(e, :reason), limit: 20))

  defp respond_export(conn, {:error, other}),
    do: Json.refuse(conn, "export_failed", inspect(other, limit: 20))

  defp params(%Plug.Conn{body_params: %{} = p}) when not is_struct(p), do: p
  defp params(_), do: %{}

  defp fetch(params, key) do
    case Map.fetch(params, key) do
      {:ok, v} when not is_nil(v) -> {:ok, v}
      _ -> {:refuse, "missing_field", "#{key} required"}
    end
  end

  defp ensure_buffer do
    case Process.whereis(@buffer) do
      nil ->
        case GenServer.start(BufferingEmitter, [], name: @buffer) do
          {:ok, _} -> :ok
          {:error, {:already_started, _}} -> :ok
        end

      _ ->
        :ok
    end
  end

  defp meta(params), do: if(is_map(params["meta"]), do: params["meta"], else: nil)

  defp build_event("checkpoint_committed", p) do
    with {:ok, run} <- fetch(p, "run_id"), {:ok, store} <- fetch(p, "store") do
      {:ok, E.checkpoint_committed(run, store, step_count: p["step_count"], meta: meta(p))}
    end
  end

  defp build_event("run_status_changed", p) do
    with {:ok, run} <- fetch(p, "run_id"),
         {:ok, from} <- fetch(p, "from"),
         {:ok, to} <- fetch(p, "to") do
      {:ok, E.run_status_changed(run, from, to, meta: meta(p))}
    end
  end

  defp build_event("hazard_tripped", p) do
    with {:ok, run} <- fetch(p, "run_id"), {:ok, hz} <- fetch(p, "hazard") do
      {:ok, E.hazard_tripped(run, hz, detail: p["detail"], meta: meta(p))}
    end
  end

  defp build_event("lease_expired", p) do
    with {:ok, id} <- fetch(p, "lease_id") do
      {:ok, E.lease_expired(id, owner: p["owner"], meta: meta(p))}
    end
  end

  defp build_event("receipt_observed", p) do
    with {:ok, run} <- fetch(p, "run_id"), {:ok, rid} <- fetch(p, "receipt_id") do
      {:ok, E.receipt_observed(run, rid, meta: meta(p))}
    end
  end

  defp build_event("lease_granted", p) do
    with {:ok, id} <- fetch(p, "lease_id") do
      {:ok, E.lease_granted(id, owner: p["owner"], meta: meta(p))}
    end
  end

  defp build_event("lease_released", p) do
    with {:ok, id} <- fetch(p, "lease_id") do
      {:ok, E.lease_released(id, owner: p["owner"], meta: meta(p))}
    end
  end

  defp build_event("invariant_refused", p) do
    with {:ok, run} <- fetch(p, "run_id"), {:ok, inv} <- fetch(p, "invariant") do
      {:ok, E.invariant_refused(run, inv, detail: p["detail"], meta: meta(p))}
    end
  end

  defp build_event("wal_integrity", p) do
    with {:ok, store} <- fetch(p, "store") do
      {:ok, E.wal_integrity(store, p["error"], run_id: p["run_id"], meta: meta(p))}
    end
  end

  defp build_event(type, _p), do: {:refuse, "unknown_event_type", inspect(type)}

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

  defp envelope(env) do
    %{
      "seq" => env.seq,
      "topic" => jsonable(env.topic),
      "type" => to_string(env.type),
      "run_id" => jsonable(env.run_id),
      "emitted_at" => DateTime.to_iso8601(env.emitted_at),
      "data" => jsonable(env.data)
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

defmodule AshPPlan.MirrorSim.TLA do
  @moduledoc """
  Mirror-sim routes (mounted at `/tla/*`) over the real FOND -> TLA+ surface:
  `AshPPlan.FOND.to_tla/5` (`AshPPlan.FOND.TLA.render/5`), `AshPPlan.FOND.validate_policy/4`,
  `AshPPlan.FOND.TLA.{JSON, Manifest, Mutation}`, the in-process `AshPPlan.Test.TLAReader`
  checker, the optional external checkers (`AshPPlan.Test.NativeTLA`, `AshPPlan.Test.TLCCourt`)
  and `AshPPlan.Test.FONDTLABench`.

  Wire domain request (JSON): `{"transitions": {"s": {"act": ["t", ...]}}, "goals": [...],
  "policy": {"s": "act"}, "initial": "s", "mode": "strong" | "strong_cyclic",
  "module_name": optional}`. State and action names are mapped to existing atoms with
  `String.to_existing_atom/1` (leaving unknown strings as strings).

  Responses: 200 with data; typed refusal 422 (`refused`, `broken_term`, `reason`); 503
  `{"unavailable": true, "reason": ...}` when an optional external checker is absent. A checker
  verdict (`admitted`/`refused`) is an observation and is returned with 200; only a refused
  *request* (including a policy refused by `validate_policy/4`) is 422.

  `/read` and `/mutate` interpret the rendered cfg: when `PROPERTY GoalReached` is absent the
  liveness verdict is not checked (the in-process reader itself sees only module text).
  """
  use Plug.Router

  import Plug.Conn

  alias AshPPlan.FOND
  alias AshPPlan.FOND.TLA.{JSON, Manifest, Mutation}
  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.Test.{FONDTLABench, NativeTLA, TLAReader, TLCCourt}

  @default_cfg "SPECIFICATION Spec\nINVARIANT TypeOK\nPROPERTY GoalReached\n"
  @bench_cap 200
  @bench_families %{
    "retry_chain" => :retry_chain,
    "fanout" => :fanout,
    "terminal_chain" => :terminal_chain
  }

  plug(:match)
  plug(:dispatch)

  post("/render", do: handle(conn, &render/1))
  post("/validate", do: handle(conn, &validate/1))
  post("/read", do: handle(conn, &read/1))
  post("/envelope", do: handle(conn, &envelope/1))
  post("/decode", do: handle(conn, &decode/1))
  post("/manifest", do: handle(conn, &manifest/1))
  post("/manifest/matches", do: handle(conn, &manifest_matches/1))
  post("/mutate", do: handle(conn, &mutate/1))
  post("/native", do: handle(conn, &native/1))
  post("/tlc", do: handle(conn, &tlc/1))
  post("/bench", do: handle(conn, &bench/1))

  match _ do
    Json.refuse(conn, "unknown_tla_route", conn.request_path, 404)
  end

  @doc "Surfaces reachable through this area."
  @spec surfaces() :: [
          %{module: module(), fun: atom(), arity: non_neg_integer(), route: String.t()}
        ]
  def surfaces do
    [
      %{module: FOND, fun: :to_tla, arity: 5, route: "/tla/render"},
      %{module: FOND.TLA, fun: :render, arity: 5, route: "/tla/render"},
      %{module: FOND, fun: :new, arity: 2, route: "/tla/render"},
      %{module: FOND, fun: :validate_policy, arity: 4, route: "/tla/validate"},
      %{module: JSON, fun: :encode_map, arity: 1, route: "/tla/envelope"},
      %{module: JSON, fun: :decode_map, arity: 1, route: "/tla/decode"},
      %{module: Manifest, fun: :from_rendered, arity: 1, route: "/tla/manifest"},
      %{module: Manifest, fun: :matches?, arity: 2, route: "/tla/manifest/matches"},
      %{module: Mutation, fun: :suite, arity: 1, route: "/tla/mutate"},
      %{module: TLAReader, fun: :check!, arity: 1, route: "/tla/read"},
      %{module: NativeTLA, fun: :check_string!, arity: 3, route: "/tla/native"},
      %{module: TLCCourt, fun: :check!, arity: 1, route: "/tla/tlc"},
      %{module: FONDTLABench, fun: :measure, arity: 4, route: "/tla/bench"},
      %{module: FONDTLABench, fun: :measure_projection, arity: 2, route: "/tla/bench"}
    ]
  end

  @doc """
  Maps any term to a JSON-encodable one: atoms to strings, `MapSet` to lists, map keys to
  strings, tuples and other terms to `inspect/1` strings.
  """
  @spec jsonable(term()) :: term()
  def jsonable(nil), do: nil
  def jsonable(true), do: true
  def jsonable(false), do: false
  def jsonable(v) when is_atom(v), do: Atom.to_string(v)
  def jsonable(v) when is_binary(v) or is_number(v), do: v
  def jsonable(%MapSet{} = v), do: v |> Enum.map(&jsonable/1) |> Enum.sort()
  def jsonable(v) when is_list(v), do: Enum.map(v, &jsonable/1)

  def jsonable(v) when is_map(v) and not is_struct(v),
    do: Map.new(v, fn {k, x} -> {key_text(k), jsonable(x)} end)

  def jsonable(v), do: inspect(v, limit: 50)

  defp key_text(k) when is_atom(k), do: Atom.to_string(k)
  defp key_text(k) when is_binary(k), do: k
  defp key_text(k), do: inspect(k, limit: 20)

  # -- request plumbing -------------------------------------------------------

  defp handle(conn, fun) do
    case params(conn) do
      {:ok, p, conn} ->
        case safe(fun, p) do
          {:ok, data} ->
            Json.send_json(conn, 200, data)

          {:refuse, term, reason, extra} ->
            Json.send_json(conn, 422, Map.merge(Json.refusal(term, reason), extra))

          {:unavailable, reason} ->
            Json.send_json(conn, 503, %{"unavailable" => true, "reason" => reason})
        end

      {:error, conn} ->
        Json.refuse(conn, "invalid_json", "request body is not a JSON object")
    end
  end

  defp safe(fun, p) do
    fun.(p)
  rescue
    e -> {:refuse, "checker_exception", Exception.message(e), %{}}
  end

  defp params(conn) do
    case conn.body_params do
      %Plug.Conn.Unfetched{} -> read_params(conn)
      map when is_map(map) and map_size(map) > 0 -> {:ok, Map.delete(map, "_json"), conn}
      _ -> read_params(conn)
    end
  end

  defp read_params(conn) do
    case read_body(conn) do
      {:ok, "", conn} ->
        {:ok, %{}, conn}

      {:ok, body, conn} ->
        case Jason.decode(body) do
          {:ok, %{} = map} -> {:ok, map, conn}
          _ -> {:error, conn}
        end

      {_, _, conn} ->
        {:error, conn}
    end
  end

  # -- domain decoding --------------------------------------------------------

  defp build(p) do
    transitions =
      case p["transitions"] do
        %{} = m ->
          Map.new(m, fn {s, acts} ->
            {atom!(s),
             acts |> map!(:transitions) |> Map.new(fn {a, ts} -> {atom!(a), atoms!(ts)} end)}
          end)

        other ->
          throw({:bad, %{reason: :invalid_transition_relation, value: other}})
      end

    goals = atoms!(p["goals"] || [])

    policy =
      (p["policy"] || %{}) |> map!(:policy) |> Map.new(fn {s, a} -> {atom!(s), atom!(a)} end)

    initial = atom!(p["initial"])

    with {:ok, mode} <- mode(p["mode"]),
         {:ok, domain} <- FOND.new(transitions, goals) do
      {:ok, domain, policy, initial, mode}
    end
  catch
    {:bad, m} -> {:error, m}
  end

  defp mode(nil), do: {:ok, :strong_cyclic}
  defp mode("strong"), do: {:ok, :strong}
  defp mode("strong_cyclic"), do: {:ok, :strong_cyclic}
  defp mode(other), do: {:error, %{reason: :invalid_mode, mode: other}}

  defp atom!(v) when is_binary(v) do
    String.to_existing_atom(v)
  rescue
    ArgumentError -> v
  end

  defp atom!(v), do: throw({:bad, %{reason: :invalid_name, value: v}})

  defp atoms!(v) when is_list(v), do: Enum.map(v, &atom!/1)
  defp atoms!(v), do: throw({:bad, %{reason: :invalid_name_list, value: v}})

  defp map!(%{} = m, _what), do: m
  defp map!(v, what), do: throw({:bad, %{reason: :"invalid_#{what}", value: v}})

  defp render_opts(p) do
    case p["module_name"] do
      name when is_binary(name) -> [module_name: name]
      _ -> []
    end
  end

  defp fail(%{reason: reason} = m),
    do: {:refuse, reason, inspect(m, limit: 50), %{"detail" => jsonable(m)}}

  defp fail(other), do: {:refuse, "invalid_request", inspect(other, limit: 50), %{}}

  defp rendered(p) do
    with {:ok, d, pol, init, mode} <- build(p),
         {:ok, r} <- FOND.TLA.render(d, pol, init, mode, render_opts(p)) do
      {:ok, r}
    else
      {:error, m} -> fail(m)
    end
  end

  # Module text and cfg: raw `module` text if given, else rendered from the domain request.
  defp source(p) do
    case p["module"] do
      text when is_binary(text) ->
        name =
          p["module_name"] ||
            case Regex.run(~r/---- MODULE ([A-Za-z][A-Za-z0-9_]*) ----/, text) do
              [_, n] -> n
              _ -> "FONDPolicy"
            end

        {:ok, name, text, p["cfg"] || @default_cfg}

      _ ->
        case rendered(p) do
          {:ok, r} -> {:ok, r.module_name, r.module, r.cfg}
          other -> other
        end
    end
  end

  # -- routes -----------------------------------------------------------------

  defp render(p) do
    with {:ok, r} <- rendered(p) do
      {:ok,
       r
       |> JSON.encode_map()
       |> Map.put("state_names", Map.new(r.state_names, fn {k, v} -> {inspect(k), v} end))}
    end
  end

  defp validate(p) do
    case build(p) do
      {:ok, d, pol, init, mode} ->
        case FOND.validate_policy(d, pol, init, mode) do
          {:ok, report} ->
            {:ok, %{"verdict" => "admitted", "report" => jsonable(report)}}

          {:error, m} ->
            {:refuse, Map.get(m, :reason, :refused), inspect(m, limit: 50),
             %{"verdict" => "refused", "detail" => jsonable(m)}}
        end

      {:error, m} ->
        fail(m)
    end
  end

  defp read(p) do
    with {:ok, _name, module, cfg} <- source(p) do
      {:ok, reader_result(module, cfg)}
    end
  end

  defp envelope(p) do
    with {:ok, r} <- rendered(p), do: {:ok, JSON.encode_map(r)}
  end

  defp decode(p) do
    case p["envelope"] do
      %{} = env ->
        case JSON.decode_map(env) do
          {:ok, r} -> {:ok, %{"decoded" => jsonable(Map.delete(r, :state_names))}}
          {:error, m} -> fail(m)
        end

      other ->
        fail(%{reason: :invalid_tla_json, value: other})
    end
  end

  defp manifest(p) do
    with {:ok, r} <- rendered(p), do: {:ok, jsonable(Manifest.from_rendered(r))}
  end

  defp manifest_matches(p) do
    with {:ok, r} <- rendered(p) do
      candidate = %{r | module: r.module <> to_string(p["module_suffix"] || "")}
      {:ok, %{"matches" => Manifest.matches?(Manifest.from_rendered(r), candidate)}}
    end
  end

  defp mutate(p) do
    with {:ok, r} <- rendered(p) do
      baseline = classify(r.module, r.cfg)

      mutants =
        for {name, m} <- Mutation.suite(r) do
          result = classify(m.module, m.cfg)
          %{"name" => Atom.to_string(name), "result" => result, "flipped" => result != baseline}
        end

      {:ok, %{"baseline" => baseline, "mutants" => mutants}}
    end
  end

  defp native(p) do
    with {:ok, name, module, cfg} <- source(p) do
      case NativeTLA.availability() do
        :ok ->
          try do
            r = NativeTLA.check_string!(name, module, cfg)

            {:ok,
             %{
               "verdict" => Atom.to_string(r.verdict),
               "kind" => Atom.to_string(r.kind),
               "stats" => jsonable(r.stats)
             }}
          rescue
            e in RuntimeError ->
              # NativeTLA.classify!/1 only recognizes "violated!" + "Counterexample trace";
              # tla-rs v0.11.1 reports a liveness violation as "Liveness property violated:
              # <name>". That explicit tla-rs message is a refusal; anything else re-raises.
              if Exception.message(e) =~ "Liveness property violated:" do
                {:ok,
                 %{
                   "verdict" => "refused",
                   "kind" => "liveness_violation",
                   "stats" => %{},
                   "classified_by" => "sim_liveness_message"
                 }}
              else
                reraise e, __STACKTRACE__
              end
          end

        {:unavailable, reason} ->
          {:unavailable, reason}
      end
    end
  end

  defp tlc(p) do
    with {:ok, name, module, cfg} <- source(p) do
      case TLCCourt.availability() do
        :ok ->
          r = TLCCourt.check!(%{module_name: name, module: module, cfg: cfg})

          {:ok,
           %{
             "verdict" => Atom.to_string(r.verdict),
             "kind" => Atom.to_string(r.kind),
             "exit_status" => r.exit_status
           }}

        {:unavailable, reason} ->
          {:unavailable, reason}
      end
    end
  end

  defp bench(p) do
    family = Map.get(@bench_families, p["family"])
    n = p["n"]

    cond do
      family == nil ->
        fail(%{reason: :unknown_bench_family, family: p["family"]})

      not (is_integer(n) and n >= 2 and n <= @bench_cap) ->
        fail(%{reason: :bench_size_out_of_range, n: n, max: @bench_cap})

      family == :terminal_chain ->
        r = FONDTLABench.measure_projection(:terminal_chain, n)
        {:ok, jsonable(Map.take(r, [:family, :n, :mode, :states, :verdict, :refusal]))}

      true ->
        case mode(p["mode"]) do
          {:ok, mode} ->
            r = FONDTLABench.measure(family, n, mode, 1)

            {:ok,
             jsonable(
               Map.take(r, [:family, :n, :mode, :states, :module_bytes, :verdict, :reader_verdict])
             )}

          {:error, m} ->
            fail(m)
        end
    end
  end

  # -- reader classification --------------------------------------------------

  defp reader_result(module, cfg) do
    r = TLAReader.check!(module)

    {r, dropped?} =
      if r.kind == :liveness and not String.contains?(cfg, "PROPERTY GoalReached") do
        {%{verdict: :admitted, kind: :no_error, witness: nil}, true}
      else
        {r, false}
      end

    %{
      "verdict" => Atom.to_string(r.verdict),
      "kind" => Atom.to_string(r.kind),
      "witness" => jsonable(r.witness),
      "property_dropped" => dropped?
    }
  end

  defp classify(module, cfg) do
    r = reader_result(module, cfg)
    %{"verdict" => r["verdict"], "kind" => r["kind"]}
  rescue
    _ -> %{"verdict" => "error", "kind" => "outside_fragment"}
  end
end

defmodule AshPPlan.MirrorSim.Wire do
  @moduledoc """
  Wire-level commit/replay/verify routes over the real `AshPPlan.RuntimeContract.*` modules.

  Mounted at `/wire/*`. Holds a receipt ledger in a named Agent (`Wire.Ledger`) so that
  tests can read state back after a refusal. The duplicate-replay-key rule and the digest
  tamper check are sim-level policy layered over the real modules.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.RuntimeContract.{AuthorityGate, ExactSubject, Receipt, Replay}

  @max_body 65_536

  plug(:match)
  plug(:dispatch)

  defmodule Ledger do
    @moduledoc false
    use Agent

    def start_link(_opts \\ []), do: Agent.start_link(fn -> %{} end, name: __MODULE__)
    def up?, do: Process.whereis(__MODULE__) != nil
    def get(key), do: Agent.get(__MODULE__, &Map.fetch(&1, key))
    def all, do: Agent.get(__MODULE__, & &1)

    @doc "Atomic insert-if-absent."
    def put_new(key, val) do
      Agent.get_and_update(__MODULE__, fn m ->
        if Map.has_key?(m, key), do: {:exists, m}, else: {:ok, Map.put(m, key, val)}
      end)
    end
  end

  @doc "Surface inventory for the router/parity compiler."
  def surfaces do
    [
      %{module: ExactSubject, fun: :exact?, arity: 1, route: "/wire/commit"},
      %{module: AuthorityGate, fun: :authorize, arity: 1, route: "/wire/commit"},
      %{module: Receipt, fun: :new, arity: 4, route: "/wire/commit"},
      %{module: Replay, fun: :replay, arity: 2, route: "/wire/replay"}
    ]
  end

  get "/state" do
    if Ledger.up?() do
      keys = Ledger.all() |> Map.keys() |> Enum.sort()
      Json.send_json(conn, 200, %{"count" => length(keys), "keys" => keys})
    else
      Json.refuse(conn, "ledger_down", "ledger not started", 503)
    end
  end

  post "/commit" do
    with :ok <- ledger(),
         {:ok, body, conn} <- body(conn),
         {:ok, key} <- replay_key(body),
         :ok <- subject(body),
         :ok <- authority(body) do
      receipt =
        Receipt.new(
          Map.fetch!(body, "subject"),
          Map.get(body, "action"),
          Map.get(body, "result"),
          key
        )

      stored = %{
        "subject" => receipt.subject,
        "action" => receipt.action,
        "result" => receipt.result,
        "replay_key" => key,
        "recorded_at" => DateTime.to_iso8601(receipt.recorded_at)
      }

      stored = Map.put(stored, "digest", digest(stored))

      case Ledger.put_new(key, stored) do
        :ok -> Json.send_json(conn, 201, stored)
        :exists -> Json.refuse(conn, "duplicate_replay_key", "receipt already committed")
      end
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  post "/replay" do
    with :ok <- ledger(),
         {:ok, body, conn} <- body(conn) do
      case Replay.replay(atomize_key(body), fn key ->
             case Ledger.get(key) do
               {:ok, stored} -> {:ok, stored}
               :error -> {:error, {:refused, :unknown_replay_key}}
             end
           end) do
        {:ok, stored} ->
          Json.send_json(conn, 200, stored)

        {:error, {:refused, :missing_replay_key}} ->
          Json.refuse(conn, "missing_replay_key", "replay_key absent or null")

        {:error, {:refused, term}} ->
          Json.refuse(conn, to_string(term), "replay refused")
      end
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  post "/verify" do
    with :ok <- ledger(),
         {:ok, body, conn} <- body(conn),
         {:ok, presented} <- object(Map.get(body, "receipt"), "receipt"),
         {:ok, key} <- replay_key(presented),
         {:ok, stored} <- fetch_stored(key) do
      fields = Map.take(presented, ["subject", "action", "result", "replay_key"])
      claimed = Map.get(presented, "digest")

      if digest(fields) == stored["digest"] and (claimed == nil or claimed == stored["digest"]) do
        Json.send_json(conn, 200, %{"verified" => true})
      else
        Json.refuse(conn, "tampered_receipt", "presented receipt differs from ledger")
      end
    else
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  end

  match _ do
    Json.refuse(conn, "no_route", "no wire route", 404)
  end

  # -- helpers ---------------------------------------------------------------

  defp ledger do
    if Ledger.up?(), do: :ok, else: {:refuse, "ledger_down", "ledger not started"}
  end

  defp body(conn) do
    # The router has already run Plug.Parsers; read the decoded body_params.
    declared =
      case Plug.Conn.get_req_header(conn, "content-length") do
        [n] -> String.to_integer(n)
        _ -> 0
      end

    cond do
      declared > @max_body ->
        {:refuse, "payload_too_large", "body exceeds #{@max_body} bytes"}

      match?(%Plug.Conn.Unfetched{}, conn.body_params) ->
        {:refuse, "malformed_json", "body not parsed"}

      match?(%{"_json" => _}, conn.body_params) and map_size(conn.body_params) == 1 ->
        {:refuse, "not_object", "body must be a JSON object"}

      true ->
        {:ok, conn.body_params, conn}
    end
  rescue
    ArgumentError -> {:refuse, "malformed_json", "bad content-length"}
  end

  defp object(%{} = m, _), do: {:ok, m}
  defp object(_, name), do: {:refuse, "not_object", "#{name} must be an object"}

  defp replay_key(body) do
    case Map.get(body, "replay_key") do
      k when is_binary(k) and byte_size(k) > 0 and byte_size(k) <= 256 -> {:ok, k}
      _ -> {:refuse, "missing_replay_key", "replay_key must be a non-empty string"}
    end
  end

  defp subject(body) do
    case Map.get(body, "subject") do
      %{"repo" => r, "base" => b, "head" => h}
      when is_binary(r) and is_binary(b) and is_binary(h) ->
        if ExactSubject.exact?(%{repo: r, base: b, head: h}),
          do: :ok,
          else: {:refuse, "subject_not_exact", "subject differs from exact identity"}

      _ ->
        {:refuse, "subject_not_exact", "subject missing or malformed"}
    end
  end

  defp authority(body) do
    gate_input =
      case Map.get(body, "authority") do
        %{"action" => a, "policy" => p} -> %{action: a, policy: p}
        %{"action" => a} -> %{action: a}
        _ -> %{}
      end

    case AuthorityGate.authorize(gate_input) do
      :ok -> :ok
      {:error, {:refused, :authority, action}} -> {:refuse, "authority", inspect(action)}
    end
  end

  defp fetch_stored(key) do
    case Ledger.get(key) do
      {:ok, s} -> {:ok, s}
      :error -> {:refuse, "unknown_replay_key", "no such receipt"}
    end
  end

  defp atomize_key(body) do
    case Map.fetch(body, "replay_key") do
      {:ok, k} -> %{replay_key: k}
      :error -> %{}
    end
  end

  defp digest(fields) do
    canon =
      Jason.encode!([
        fields["subject"],
        fields["action"],
        fields["result"],
        fields["replay_key"]
      ])

    :crypto.hash(:sha512, canon) |> Base.encode16(case: :lower)
  end
end
