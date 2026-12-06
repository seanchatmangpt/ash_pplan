defmodule AshPPlan.MirrorSim.Ext13 do
  @moduledoc """
  Mirror-sim ext lane 13: closes KD-02, KD-14, KD-15, KD-20, KD-21, KD-47, KD-48.

  Mounted at `/ext13/*` (a leading `/ext13` segment is tolerated for standalone serving).

  Routes (JSON in/out, typed refusals are HTTP 422 `{"refused":true,"broken_term":..}`):

  - `POST /powl/{activity,sequence,choice,loop,partial_order,choice_graph}` build a node with the
    real `AshPPlan.POWL` constructor and answer `{"node": <wire node>}`. Children are nested
    specs `{"op": ..., "id": ...}`; `loop` takes `body`/`redo`; `partial_order` takes `edges`
    `[[s,t]]`; `choice_graph` takes `edges` whose endpoints are `"start"`, `"end"`, an integer
    or `{"child": i}`.
  - `POST /reachability/simulate_bang` runs `Reachability.simulate!/1|2`; the input is
    `{"model": <wire node>}`, `{"steps": [...]}` or `{"raw": <any json>}` (raw is passed
    through verbatim, so garbage raises the real `ArgumentError`, a typed 422).
  - `GET|POST /capability/descriptor`, `/capability/supports` with `{"formalism": "fond"}`.
  - `GET /qualify/authorities`, `GET /registry/default`.
  - `POST /policy/fond` and `/policy/powl`: scenario routes. `fond` builds the real FOND domain
    server-side (`scenario`: `"retry"` default); `modes` optional list of strings; `omit` drops
    request keys (`subject|domain|initial`). `powl` takes `subject`, `plan_iri`.
  - `POST /mockscan/scan` (`dirs` optional list of repo-relative dirs, omitted = `scan/0`),
    `POST /mockscan/scan_source` (`source`, `file`).
  """
  use Plug.Router

  alias AshPPlan.Chicago.Collaborators.MockScan
  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.MirrorSim.Powl, as: PowlArea
  alias AshPPlan.POWL
  alias AshPPlan.POWL.Reachability
  alias AshPPlan.Providers.{Qualify, Registry}
  alias AshPPlan.SA2A.{Capability, PolicyCandidate}

  plug(:strip_prefix)
  plug(:match)
  plug(:dispatch)

  @formalisms %{"fond" => :fond, "powl" => :powl}
  @mode_names %{"strong" => :strong, "strong_cyclic" => :strong_cyclic}
  @max_markings_cap 5_000

  @doc "Wired surfaces (module, fun, arity, route)."
  @spec surfaces() :: [
          %{module: module(), fun: atom(), arity: non_neg_integer(), route: String.t()}
        ]
  def surfaces do
    [
      s(POWL, :activity, 1, "/ext13/powl/activity"),
      s(POWL, :activity, 2, "/ext13/powl/activity"),
      s(POWL, :sequence, 2, "/ext13/powl/sequence"),
      s(POWL, :choice, 2, "/ext13/powl/choice"),
      s(POWL, :loop, 3, "/ext13/powl/loop"),
      s(POWL, :partial_order, 3, "/ext13/powl/partial_order"),
      s(POWL, :choice_graph, 3, "/ext13/powl/choice_graph"),
      s(Reachability, :simulate!, 1, "/ext13/reachability/simulate_bang"),
      s(Reachability, :simulate!, 2, "/ext13/reachability/simulate_bang"),
      s(Capability, :descriptor, 1, "/ext13/capability/descriptor"),
      s(Capability, :supports?, 1, "/ext13/capability/supports"),
      s(PolicyCandidate, :fond, 1, "/ext13/policy/fond"),
      s(PolicyCandidate, :fond, 2, "/ext13/policy/fond"),
      s(PolicyCandidate, :powl, 1, "/ext13/policy/powl"),
      s(PolicyCandidate, :powl, 2, "/ext13/policy/powl"),
      s(Qualify, :authorities, 0, "/ext13/qualify/authorities"),
      s(Registry, :default, 0, "/ext13/registry/default"),
      s(MockScan, :scan, 0, "/ext13/mockscan/scan"),
      s(MockScan, :scan, 1, "/ext13/mockscan/scan"),
      s(MockScan, :scan_source, 2, "/ext13/mockscan/scan_source")
    ]
  end

  defp s(module, fun, arity, route), do: %{module: module, fun: fun, arity: arity, route: route}

  @doc false
  def strip_prefix(%Plug.Conn{path_info: ["ext13" | rest]} = conn, _opts),
    do: %{conn | path_info: rest}

  def strip_prefix(conn, _opts), do: conn

  # -- POWL constructors

  post "/powl/:op" do
    op = conn.path_params["op"]

    guarded(conn, "powl_builder_refused", fn ->
      node = build(op, params(conn))
      Json.send_json(conn, 200, %{"node" => PowlArea.encode_node(node)})
    end)
  end

  # -- Reachability

  post "/reachability/simulate_bang" do
    p = params(conn)

    guarded(conn, "unusable_powl_model", fn ->
      input = sim_input(p)

      verdict =
        case p do
          %{"max_markings" => n} when is_integer(n) and n > 0 ->
            Reachability.simulate!(input, max_markings: min(n, @max_markings_cap))

          _ ->
            Reachability.simulate!(input)
        end

      Json.send_json(conn, 200, verdict_json(verdict))
    end)
  end

  # -- Capability

  match "/capability/descriptor", via: [:get, :post] do
    guarded(conn, "unsupported_formalism", fn ->
      Json.send_json(conn, 200, jsonable(Capability.descriptor(formalism(params(conn)))))
    end)
  end

  match "/capability/supports", via: [:get, :post] do
    guarded(conn, "invalid_formalism", fn ->
      Json.send_json(conn, 200, %{"supported" => Capability.supports?(formalism(params(conn)))})
    end)
  end

  # -- Providers

  get "/qualify/authorities" do
    Json.send_json(conn, 200, %{"authorities" => jsonable(Qualify.authorities())})
  end

  get "/registry/default" do
    reg = Registry.default()
    Json.send_json(conn, 200, registry_json(reg))
  end

  # -- SA2A policy candidates

  post "/policy/fond" do
    p = params(conn)

    guarded(conn, "policy_scenario_refused", fn ->
      request = fond_request(p)

      result =
        case p do
          %{"modes" => modes} when is_list(modes) ->
            PolicyCandidate.fond(request, policy_opts: [modes: Enum.map(modes, &mode/1)])

          _ ->
            PolicyCandidate.fond(request)
        end

      candidate_response(conn, result)
    end)
  end

  post "/policy/powl" do
    p = params(conn)

    guarded(conn, "policy_scenario_refused", fn ->
      request =
        %{subject: p["subject"], plan_iri: p["plan_iri"]}
        |> drop_omitted(p)

      candidate_response(conn, PolicyCandidate.powl(request))
    end)
  end

  # -- MockScan

  post "/mockscan/scan" do
    p = params(conn)

    guarded(conn, "mockscan_refused", fn ->
      result =
        case p do
          %{"dirs" => dirs} when is_list(dirs) -> MockScan.scan(dirs: safe_dirs!(dirs))
          _ -> MockScan.scan()
        end

      Json.send_json(conn, 200, jsonable(result))
    end)
  end

  post "/mockscan/scan_source" do
    p = params(conn)

    guarded(conn, "mockscan_refused", fn ->
      case MockScan.scan_source(p["source"], p["file"]) do
        {:ok, found} ->
          Json.send_json(conn, 200, %{"ok" => true, "violations" => jsonable(found)})

        {:error, bad} ->
          Json.send_json(conn, 200, %{"ok" => false, "unparseable" => jsonable(bad)})
      end
    end)
  end

  match _ do
    Json.refuse(conn, "unknown_route", "no ext13 route #{conn.request_path}", 404)
  end

  # -- helpers

  defp params(%Plug.Conn{body_params: %{} = bp}) when not is_struct(bp), do: bp
  defp params(_), do: %{}

  defp guarded(conn, term, fun) do
    fun.()
  rescue
    e -> Json.refuse(conn, term, Exception.message(e))
  catch
    kind, value -> Json.refuse(conn, term, inspect({kind, value}, limit: 20))
  end

  # POWL spec -> real constructors
  defp build("activity", m) do
    id = need(m, "id")

    if Map.has_key?(m, "label"),
      do: POWL.activity(id, m["label"]),
      else: POWL.activity(id)
  end

  defp build("sequence", m), do: POWL.sequence(need(m, "id"), children(m))
  defp build("choice", m), do: POWL.choice(need(m, "id"), children(m))

  defp build("loop", m),
    do: POWL.loop(need(m, "id"), child(need(m, "body")), child(need(m, "redo")))

  defp build("partial_order", m),
    do: POWL.partial_order(need(m, "id"), children(m), pairs(Map.get(m, "edges", [])))

  defp build("choice_graph", m) do
    edges = for [a, b] <- Map.get(m, "edges", []), do: {endpoint(a), endpoint(b)}
    POWL.choice_graph(need(m, "id"), children(m), edges)
  end

  defp build(op, _), do: raise(ArgumentError, "unknown operator #{inspect(op)}")

  defp child(%{"op" => op} = m), do: build(op, m)
  defp child(other), do: raise(ArgumentError, "child needs an op: #{inspect(other)}")

  defp children(m), do: m |> Map.get("children", []) |> Enum.map(&child/1)

  defp need(m, key) do
    case Map.fetch(m, key) do
      {:ok, v} when not is_nil(v) -> v
      _ -> raise ArgumentError, "missing #{key}"
    end
  end

  defp pairs(list), do: for([a, b] <- list, do: {a, b})

  defp endpoint("start"), do: :start
  defp endpoint("end"), do: :end
  defp endpoint(%{"child" => i}) when is_integer(i), do: {:child, i}
  defp endpoint(i) when is_integer(i), do: i
  defp endpoint(other), do: raise(ArgumentError, "bad endpoint #{inspect(other)}")

  defp sim_input(%{"model" => model}) do
    case PowlArea.decode_node(model) do
      {:ok, node} -> node
      {:error, reason} -> raise ArgumentError, reason
    end
  end

  defp sim_input(%{"steps" => steps}) when is_list(steps) do
    %{
      steps:
        Enum.map(steps, fn
          %{} = st ->
            %{iri: st["iri"], label: st["label"], predecessors: st["predecessors"] || []}

          other ->
            other
        end)
    }
  end

  defp sim_input(%{"raw" => raw}), do: raw
  defp sim_input(_), do: raise(ArgumentError, "body needs model, steps or raw")

  defp verdict_json(v) do
    %{
      "outcome" => Atom.to_string(v.outcome),
      "deadlock_count" => length(v.deadlocks),
      "orphan_count" => length(v.orphans),
      "final_reachable" => v.final_reachable,
      "budget_exhausted" => v.budget_exhausted,
      "markings_explored" => v.markings_explored
    }
  end

  defp formalism(%{"formalism" => f}) when is_binary(f), do: Map.get(@formalisms, f, f)
  defp formalism(%{"formalism" => f}), do: f
  defp formalism(_), do: nil

  defp mode(name) when is_binary(name), do: Map.get(@mode_names, name, name)
  defp mode(other), do: other

  defp registry_json(%Registry{} = reg) do
    %{
      "providers" => Enum.map(reg.providers, &inspect/1),
      "sealed" => jsonable(reg.sealed),
      "generation" => reg.generation
    }
  end

  defp fond_request(p) do
    {:ok, domain} =
      AshPPlan.fond_domain(
        %{pending: %{attempt: [:pending, :succeeded]}, succeeded: %{}},
        [:succeeded]
      )

    %{subject: p["subject"], domain: domain, initial: :pending}
    |> drop_omitted(p)
  end

  defp drop_omitted(request, %{"omit" => omit}) when is_list(omit) do
    Enum.reduce(omit, request, fn
      "subject", acc -> Map.delete(acc, :subject)
      "domain", acc -> Map.delete(acc, :domain)
      "initial", acc -> Map.delete(acc, :initial)
      "plan_iri", acc -> Map.delete(acc, :plan_iri)
      _, acc -> acc
    end)
  end

  defp drop_omitted(request, _), do: request

  defp candidate_response(conn, {:ok, candidate}) do
    Json.send_json(conn, 200, %{
      "ok" => true,
      "formalism" => to_string(candidate.formalism),
      "authority" => to_string(candidate.authority),
      "standing" => to_string(candidate.standing),
      "subject" => to_string(candidate.subject),
      "candidate" => inspect(candidate, limit: :infinity, printable_limit: :infinity)
    })
  end

  defp candidate_response(conn, {:error, %{code: code} = refusal}) do
    Json.send_json(conn, 422, %{
      "refused" => true,
      "broken_term" => to_string(code),
      "reason" => inspect(refusal, limit: :infinity, printable_limit: :infinity)
    })
  end

  defp candidate_response(conn, other),
    do: Json.refuse(conn, "planner_refused", inspect(other, limit: 30))

  defp safe_dirs!(dirs) do
    Enum.each(dirs, fn d ->
      unless is_binary(d) and Path.type(d) == :relative and ".." not in Path.split(d),
        do: raise(ArgumentError, "dir must be repo-relative without '..': #{inspect(d)}")
    end)

    dirs
  end

  # generic json-able projection (atoms to strings, tuples to lists, structs/other to inspect)
  @doc false
  @spec jsonable(term()) :: term()
  def jsonable(v) when is_struct(v), do: inspect(v, limit: 20)
  def jsonable(v) when is_map(v), do: Map.new(v, fn {k, x} -> {key(k), jsonable(x)} end)
  def jsonable(v) when is_tuple(v), do: v |> Tuple.to_list() |> Enum.map(&jsonable/1)
  def jsonable(v) when is_list(v), do: Enum.map(v, &jsonable/1)
  def jsonable(v) when is_nil(v) or is_boolean(v) or is_binary(v) or is_number(v), do: v
  def jsonable(v) when is_atom(v), do: Atom.to_string(v)
  def jsonable(v), do: inspect(v, limit: 20)

  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k) when is_binary(k), do: k
  defp key(k), do: inspect(k)
end
