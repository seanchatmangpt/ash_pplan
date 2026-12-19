defmodule AshPPlan.MirrorSim.Ext11 do
  @moduledoc """
  Mirror-sim area `/ext11/*`: closes KD rows for `Reactor.Middleware.Observation`,
  its `Collector`, `Reactor.GenericActionBridge` and `StateMachine.Charts`.

  Non-JSON-able inputs (records, collector pids) are built
  server-side from allowlisted names; outcomes are rendered with
  `AshPPlan.MirrorSim.Run.jsonable/1`. Real collaborators only, no fakes.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.MirrorSim.Run, as: SimRun
  alias AshPPlan.Reactor.GenericActionBridge, as: Bridge
  alias AshPPlan.Reactor.Middleware.Observation
  alias AshPPlan.Reactor.Middleware.Observation.Collector
  alias AshPPlan.StateMachine.Charts

  @chart_resources %{
    "integration" => AshPPlan.StateMachineIntegrationResource,
    "plain" => AshPPlan.DescriptorFixtures.PlainResource
  }

  plug(:match)
  plug(:dispatch)

  @doc "Routes mounted by this area."
  @spec surfaces() :: [map()]
  def surfaces do
    [
      %{module: Observation, fun: :events, arity: 0, route: "/ext11/observation/events"},
      %{module: Collector, fun: :start, arity: 0, route: "/ext11/collector/scenario"},
      %{module: Collector, fun: :events, arity: 1, route: "/ext11/collector/scenario"},
      %{module: Collector, fun: :stop, arity: 1, route: "/ext11/collector/scenario"},
      %{module: Collector, fun: :child_spec, arity: 1, route: "/ext11/collector/child_spec"},
      %{module: Bridge, fun: :argument_names, arity: 0, route: "/ext11/bridge/argument_names"},
      %{module: Bridge, fun: :input_names, arity: 0, route: "/ext11/bridge/input_names"},
      %{
        module: Bridge,
        fun: :check_input_mapping,
        arity: 0,
        route: "/ext11/bridge/check_input_mapping"
      },
      %{
        module: Bridge,
        fun: :default_short_name,
        arity: 0,
        route: "/ext11/bridge/default_short_name"
      },
      %{
        module: Bridge,
        fun: :primary_key_matches?,
        arity: 2,
        route: "/ext11/bridge/primary_key_matches"
      },
      %{module: Charts, fun: :render, arity: 1, route: "/ext11/charts/render"},
      %{module: Charts, fun: :render, arity: 2, route: "/ext11/charts/render"}
    ]
  end

  @doc """
  Server-side collector scenario: start a real collector, emit one observation
  telemetry event carrying `n`, read, stop. Returns the jsonable event list.
  """
  @spec collector_scenario(integer()) :: [term()]
  def collector_scenario(n) when is_integer(n) do
    {:ok, pid} = Collector.start()

    :telemetry.execute(
      [:ash_pplan, :observation, :step, :start],
      %{count: n},
      %{tag: "ext11"}
    )

    events = Collector.events(pid)
    :ok = Collector.stop(pid)
    SimRun.jsonable(events)
  end

  get "/observation/events" do
    Json.send_json(conn, 200, %{"ok" => SimRun.jsonable(Observation.events())})
  end

  post "/collector/scenario" do
    case conn.params["n"] do
      n when is_integer(n) ->
        Json.send_json(conn, 200, %{"ok" => collector_scenario(n)})

      other ->
        Json.refuse(conn, "invalid_n", inspect(other))
    end
  end

  get "/collector/child_spec" do
    arg = conn.params["arg"] || "ext11"
    Json.send_json(conn, 200, %{"ok" => SimRun.jsonable(Collector.child_spec(arg))})
  end

  get "/bridge/argument_names" do
    Json.send_json(conn, 200, %{"ok" => SimRun.jsonable(Bridge.argument_names())})
  end

  get "/bridge/input_names" do
    Json.send_json(conn, 200, %{"ok" => SimRun.jsonable(Bridge.input_names())})
  end

  get "/bridge/check_input_mapping" do
    Json.send_json(conn, 200, %{"ok" => SimRun.jsonable(Bridge.check_input_mapping())})
  end

  get "/bridge/default_short_name" do
    Json.send_json(conn, 200, %{"ok" => SimRun.jsonable(Bridge.default_short_name())})
  end

  post "/bridge/primary_key_matches" do
    left = conn.params["left"]
    right = conn.params["right"]

    if is_binary(left) and is_binary(right) do
      result = Bridge.primary_key_matches?(struct(Bridge, id: left), struct(Bridge, id: right))
      Json.send_json(conn, 200, %{"ok" => result})
    else
      Json.refuse(conn, "invalid_primary_keys", inspect({left, right}))
    end
  end

  get "/charts/render" do
    name = conn.params["resource"] || "integration"

    case Map.fetch(@chart_resources, name) do
      {:ok, resource} ->
        case chart_type(conn.params["type"]) do
          {:ok, :default} -> chart_result(conn, Charts.render(resource))
          {:ok, type} -> chart_result(conn, Charts.render(resource, type))
          :error -> chart_result(conn, Charts.render(resource, :__unsupported__))
        end

      :error ->
        Json.refuse(conn, "unknown_resource", name)
    end
  end

  match _ do
    Json.refuse(conn, "unknown_route", "no ext11 route #{conn.method} #{conn.request_path}", 404)
  end

  defp chart_type(nil), do: {:ok, :default}
  defp chart_type("state"), do: {:ok, :state}
  defp chart_type("flow"), do: {:ok, :flow}
  defp chart_type(_), do: :error

  defp chart_result(conn, {:ok, diagram}), do: Json.send_json(conn, 200, %{"ok" => diagram})

  defp chart_result(conn, {:error, %{reason: reason} = err}),
    do: Json.refuse(conn, reason, SimRun.jsonable(Map.delete(err, :reason)) |> Json.encode!())

  defp chart_result(conn, {:error, other}),
    do: Json.refuse(conn, "error", inspect(other, limit: 20))
end

defmodule AshPPlan.MirrorSim.Ext12 do
  @moduledoc """
  Mirror-sim extension lane 12: closes the HTN, FOND and `PolicySupervisor.Offers`
  divergences (KD-07 .. KD-11 and the Offers row).

  Mounted by the router at `/ext12/*` (the router strips the prefix, so this plug
  dispatches on `conn.path_info`). Every route is `POST` + JSON and drives the REAL
  library function; there are no doubles.

  Routes:

    * `/htn/action_new`, `/htn/method_new` - `HTN.Action.new/1`, `HTN.Method.new/1`
    * `/htn/from_workflow` - `HTN.from_workflow/1,2` (workflow model built server-side)
    * `/htn/hddl_solve` - `HTN.hddl_solve/2,3,4` (arity chosen by `limits`/`opts` keys)
    * `/htn/hierarchical_plan` - `HTN.hierarchical_plan/1,2,3` (same arity rule)
    * `/fond/strict_sort`, `/fond/differential_compare` - `FOND.strict_sort/1`,
      `FOND.Differential.compare/3`
    * `/offers/select`, `/offers/run` - `PolicySupervisor.Offers.*` (a scenario route
      threads the struct through a list of ops)

  Encoding reuses `AshPPlan.MirrorSim.Fond.enc/1` / `normalize/1`. Success is
  `200 {"ok": ...}` or `{"value": ...}`; refusal is `422` with `broken_term`.
  Malformed input is a typed `bad_input` 422, never a 500.
  """

  @behaviour Plug

  alias AshPPlan.FOND
  alias AshPPlan.FOND.{Differential, Subject}
  alias AshPPlan.FOND.PolicySupervisor.Offers
  alias AshPPlan.HTN
  alias AshPPlan.MirrorSim.{Fond, Json}
  alias AshPPlan.Workflow.Model

  @engine_atoms %{
    "auto" => :auto,
    "native" => :native,
    "ex4pm" => :ex4pm,
    "ferroplan" => :ferroplan
  }
  @backend_atoms %{
    "auto" => :auto,
    "native" => :native,
    "ferroplan" => :ferroplan,
    "wasm_cognition" => :wasm_cognition
  }

  @doc "Surface inventory for the router's `GET /surfaces`."
  @spec surfaces() :: [map()]
  def surfaces do
    [
      {HTN.Action, :new, 1, "htn/action_new"},
      {HTN.Method, :new, 1, "htn/method_new"},
      {HTN, :from_workflow, 1, "htn/from_workflow"},
      {HTN, :from_workflow, 2, "htn/from_workflow"},
      {HTN, :hddl_solve, 2, "htn/hddl_solve"},
      {HTN, :hddl_solve, 3, "htn/hddl_solve"},
      {HTN, :hddl_solve, 4, "htn/hddl_solve"},
      {HTN, :hierarchical_plan, 1, "htn/hierarchical_plan"},
      {HTN, :hierarchical_plan, 2, "htn/hierarchical_plan"},
      {HTN, :hierarchical_plan, 3, "htn/hierarchical_plan"},
      {FOND, :strict_sort, 1, "fond/strict_sort"},
      {Differential, :compare, 3, "fond/differential_compare"},
      {Offers, :new, 3, "offers/run"},
      {Offers, :select, 3, "offers/select"},
      {Offers, :next_action, 1, "offers/run"},
      {Offers, :observe, 4, "offers/run"},
      {Offers, :provider_down, 2, "offers/run"},
      {Offers, :add_provider, 2, "offers/run"},
      {Offers, :reselect, 1, "offers/run"},
      {Offers, :event, 3, "offers/run"},
      {Offers, :event, 2, "offers/run"}
    ]
    |> Enum.map(fn {mod, fun, arity, route} ->
      %{module: mod, fun: fun, arity: arity, route: "/ext12/" <> route}
    end)
  end

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "POST"} = conn, _opts),
    do: route(conn.path_info, conn, params(conn))

  def call(conn, _opts), do: Json.refuse(conn, "method_not_allowed", "POST only", 405)

  defp params(%Plug.Conn{body_params: %{} = p}) when not is_struct(p), do: p
  defp params(_conn), do: %{}

  # --- routes -----------------------------------------------------------------

  defp route(["htn", "action_new"], conn, p),
    do: plain(conn, fn -> {:ok, HTN.Action.new(p["action"])} end)

  defp route(["htn", "method_new"], conn, p),
    do: plain(conn, fn -> {:ok, HTN.Method.new(p["method"])} end)

  defp route(["htn", "from_workflow"], conn, p), do: plain(conn, fn -> run_from_workflow(p) end)
  defp route(["htn", "hddl_solve"], conn, p), do: plain(conn, fn -> run_hddl(p) end)

  defp route(["htn", "hierarchical_plan"], conn, p),
    do: plain(conn, fn -> run_hierarchical(p) end)

  defp route(["fond", "strict_sort"], conn, p),
    do: plain(conn, fn -> {:value, FOND.strict_sort(p["terms"])} end)

  defp route(["fond", "differential_compare"], conn, p),
    do: plain(conn, fn -> run_compare(p) end)

  defp route(["offers", "select"], conn, p), do: plain(conn, fn -> run_select(p) end)
  defp route(["offers", "run"], conn, p), do: plain(conn, fn -> run_offers(p) end)

  defp route(_path, conn, _p),
    do: Json.refuse(conn, "unknown_route", "no ext12 route #{conn.request_path}", 404)

  # --- reply plumbing ---------------------------------------------------------

  defp plain(conn, fun), do: reply(conn, safe(fun))

  defp reply(conn, {:ok, v}), do: Json.send_json(conn, 200, %{"ok" => Fond.enc(v)})
  defp reply(conn, {:value, v}), do: Json.send_json(conn, 200, %{"value" => Fond.enc(v)})
  defp reply(conn, {:error, e}), do: Json.send_json(conn, 422, refusal_body(e))

  defp refusal_body(e) do
    e
    |> broken_term()
    |> Json.refusal(inspect(e, limit: 50))
    |> Map.put("detail", Fond.enc(e))
  end

  defp broken_term(%{reason: r}) when is_atom(r) and not is_nil(r), do: Atom.to_string(r)
  defp broken_term(e) when is_atom(e) and not is_nil(e), do: Atom.to_string(e)

  defp broken_term(t) when is_tuple(t) and tuple_size(t) > 0 and is_atom(elem(t, 0)),
    do: Atom.to_string(elem(t, 0))

  defp broken_term(_), do: "error"

  defp safe(fun) do
    case fun.() do
      {tag, _} = result when tag in [:ok, :error, :value] -> result
      other -> {:value, other}
    end
  rescue
    e -> {:error, %{reason: :bad_input, exception: Exception.message(e)}}
  catch
    kind, reason ->
      {:error, %{reason: :bad_input, exception: "#{kind}: #{inspect(reason, limit: 10)}"}}
  end

  # --- HTN --------------------------------------------------------------------

  defp run_from_workflow(p) do
    with {:ok, model} <- Model.new(model_attrs(p["workflow"])) do
      result =
        if Map.has_key?(p, "opts"),
          do: HTN.from_workflow(model, wf_opts(p["opts"])),
          else: HTN.from_workflow(model)

      case result do
        {:ok, domain, roots} -> {:ok, %{domain: domain, roots: roots}}
        {:error, _} = err -> err
      end
    end
  end

  defp model_attrs(%{} = w) do
    %{
      name: w["name"],
      goal: w["goal"],
      tasks: atomize_all(w["tasks"]),
      methods: atomize_all(w["methods"])
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp model_attrs(other), do: other

  defp atomize_all(nil), do: nil
  defp atomize_all(list) when is_list(list), do: Enum.map(list, &atomize_keys/1)
  defp atomize_all(other), do: other

  defp atomize_keys(%{} = m) do
    Map.new(m, fn
      {k, v} when is_binary(k) -> {String.to_existing_atom(k), v}
      {k, v} -> {k, v}
    end)
  end

  defp atomize_keys(other), do: other

  @wf_opt_key_map %{
    "task_preconditions" => :task_preconditions,
    "task_effects" => :task_effects,
    "task_costs" => :task_costs
  }
  defp wf_opts(%{} = o) do
    for {k, v} <- o, is_map_key(@wf_opt_key_map, k), do: {Map.fetch!(@wf_opt_key_map, k), v}
  end

  defp wf_opts(other), do: raise(ArgumentError, "opts must be an object, got #{inspect(other)}")

  defp run_hddl(p) do
    domain = p["domain"]
    problem = p["problem"]

    cond do
      Map.has_key?(p, "opts") ->
        HTN.hddl_solve(domain, problem, p["limits"], hddl_opts(p["opts"]))

      Map.has_key?(p, "limits") ->
        HTN.hddl_solve(domain, problem, p["limits"])

      true ->
        HTN.hddl_solve(domain, problem)
    end
  end

  defp run_hierarchical(p) do
    problem = p["problem"]

    cond do
      Map.has_key?(p, "opts") ->
        HTN.hierarchical_plan(problem, p["limits"], hddl_opts(p["opts"]))

      Map.has_key?(p, "limits") ->
        HTN.hierarchical_plan(problem, p["limits"])

      true ->
        HTN.hierarchical_plan(problem)
    end
  end

  defp hddl_opts(%{} = o) do
    Enum.flat_map(o, fn
      {"engine", v} when is_map_key(@engine_atoms, v) ->
        [engine: Map.fetch!(@engine_atoms, v)]

      {"backend", v} when is_map_key(@backend_atoms, v) ->
        [backend: Map.fetch!(@backend_atoms, v)]

      {"allow_stub_problem", v} when is_boolean(v) ->
        [allow_stub_problem: v]

      {"max_depth", v} when is_integer(v) ->
        [max_depth: v]

      {"max_steps", v} when is_integer(v) ->
        [max_steps: v]

      {"initial_state", v} when is_list(v) ->
        [initial_state: v]

      {k, _} ->
        raise ArgumentError, "unsupported opt #{inspect(k)}"
    end)
  end

  defp hddl_opts(other), do: raise(ArgumentError, "opts must be an object, got #{inspect(other)}")

  # --- Differential.compare/3 -------------------------------------------------

  defp run_compare(p) do
    with {:ok, domain} <- build_domain(p["subject"]) do
      s = p["subject"]

      subject =
        Subject.bind(
          domain,
          dec_policy(s["policy"]),
          dec_state(s["initial"]),
          dec_mode(s["mode"])
        )

      Differential.compare(subject, dec_validator(p["validator"]), dec_error(p["checker"]))
    end
  end

  defp dec_validator(%{"ok" => v}), do: {:ok, dec_error(v)}
  defp dec_validator(%{"error" => v}), do: {:error, dec_error(v)}
  defp dec_validator(other), do: other

  defp build_domain(%{} = s) do
    FOND.new(dec_transitions(s["transitions"]), dec_goals(s["goals"]))
  end

  defp build_domain(other), do: {:error, %{reason: :invalid_subject, subject: other}}

  # --- Offers -----------------------------------------------------------------

  defp run_select(p) do
    with {:ok, domain} <- build_domain(p) do
      Offers.select(domain, dec_state(p["initial"]), dec_offers(p["offers"]))
    end
  end

  defp run_offers(p) do
    with {:ok, domain} <- build_domain(p),
         {:ok, offers} <- Offers.new(domain, dec_state(p["initial"]), dec_offers(p["offers"])) do
      {results, final} = drive(offers, List.wrap(p["ops"]), [])
      {:ok, %{results: results, final: final}}
    end
  end

  defp drive(s, [], acc), do: {Enum.reverse(acc), s}

  defp drive(s, [op | rest], acc) do
    result = safe_op(fn -> offers_op(s, op) end)

    next =
      case result do
        {:ok, %Offers{} = n} -> n
        {:ok, _, %Offers{} = n} -> n
        _ -> s
      end

    drive(next, rest, [result | acc])
  end

  defp safe_op(fun) do
    fun.()
  rescue
    e -> {:error, %{reason: :bad_input, exception: Exception.message(e)}}
  catch
    kind, reason ->
      {:error, %{reason: :bad_input, exception: "#{kind}: #{inspect(reason, limit: 10)}"}}
  end

  defp offers_op(s, %{"op" => "next_action"}), do: Offers.next_action(s)
  defp offers_op(s, %{"op" => "reselect"}), do: Offers.reselect(s)
  defp offers_op(s, %{"op" => "provider_down", "provider" => pr}), do: Offers.provider_down(s, pr)

  defp offers_op(s, %{"op" => "add_provider", "offer" => o}),
    do: Offers.add_provider(s, dec_offer(o))

  defp offers_op(s, %{"op" => "observe"} = op) do
    Offers.observe(
      s,
      Map.get(op, "epoch", s.epoch),
      dec_state(op["action"]),
      dec_state(op["outcome"])
    )
  end

  defp offers_op(s, %{"op" => "event", "attrs" => attrs} = op),
    do: Offers.event(s, dec_state(op["activity"]), attrs)

  defp offers_op(s, %{"op" => "event"} = op), do: Offers.event(s, dec_state(op["activity"]))
  defp offers_op(_s, op), do: {:error, {:unknown_op, op}}

  defp dec_offers(l) when is_list(l), do: Enum.map(l, &dec_offer/1)
  defp dec_offers(other), do: other

  defp dec_offer(%{} = m) do
    Enum.reduce(m, %{}, fn
      {"provider", v}, a -> Map.put(a, :provider, v)
      {"policy", v}, a -> Map.put(a, :policy, dec_policy(v))
      {"mode", v}, a -> Map.put(a, :mode, dec_mode(v))
      {"cost", v}, a -> Map.put(a, :cost, v)
      {"authority", v}, a -> Map.put(a, :authority, dec_state(v))
      _, a -> a
    end)
  end

  defp dec_offer(other), do: other

  # --- FOND decoding (mirrors the fond area's conventions) ---------------------

  defp dec_state(v) when is_binary(v), do: String.to_existing_atom(v)
  defp dec_state(v), do: v

  defp dec_transitions(m) when is_map(m),
    do: Map.new(m, fn {s, acts} -> {dec_state(s), dec_actions(acts)} end)

  defp dec_transitions(other), do: other

  defp dec_actions(a) when is_map(a),
    do: Map.new(a, fn {act, outs} -> {dec_state(act), dec_outs(outs)} end)

  defp dec_actions(other), do: other

  defp dec_outs(l) when is_list(l), do: Enum.map(l, &dec_state/1)
  defp dec_outs(other), do: other

  defp dec_goals(nil), do: []
  defp dec_goals(l) when is_list(l), do: Enum.map(l, &dec_state/1)
  defp dec_goals(other), do: other

  defp dec_policy(nil), do: %{}
  defp dec_policy(m) when is_map(m), do: Map.new(m, fn {k, v} -> {dec_state(k), dec_state(v)} end)
  defp dec_policy(other), do: other

  defp dec_mode(nil), do: :strong_cyclic
  defp dec_mode("strong"), do: :strong
  defp dec_mode("strong_cyclic"), do: :strong_cyclic
  defp dec_mode(other), do: other

  @atom_valued ~w(reason kind verdict)

  defp dec_error(m) when is_map(m) do
    Map.new(m, fn {k, v} ->
      key = if is_binary(k), do: String.to_existing_atom(k), else: k
      val = if k in @atom_valued and is_binary(v), do: String.to_existing_atom(v), else: v
      {key, val}
    end)
  end

  defp dec_error(other), do: other
end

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
