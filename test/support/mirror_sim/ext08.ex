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
  @entry_fields ~w(entry_id parent_hash phase standing subject action pending_ref seal)
  @tamper_fields @entry_fields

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
      [] -> {:ok, Map.new(@entry_fields, fn k -> {String.to_atom(k), Map.fetch!(e, k)} end)}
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
       when is_integer(i) and f in @tamper_fields and i >= 0 and i < length(chain),
       do: {:ok, List.update_at(chain, i, &Map.put(&1, String.to_atom(f), v))}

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
