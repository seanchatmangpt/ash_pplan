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
