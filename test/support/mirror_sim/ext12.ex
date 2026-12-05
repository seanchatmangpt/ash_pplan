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

  @engines ~w(auto native ex4pm ferroplan)
  @backends ~w(auto native ferroplan wasm_cognition)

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

  defp atomize_keys(%{} = m), do: Map.new(m, fn {k, v} -> {String.to_atom(k), v} end)
  defp atomize_keys(other), do: other

  @wf_opt_keys ~w(task_preconditions task_effects task_costs)
  defp wf_opts(%{} = o) do
    for {k, v} <- o, k in @wf_opt_keys, do: {String.to_atom(k), v}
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
      {"engine", v} when v in @engines -> [engine: String.to_atom(v)]
      {"backend", v} when v in @backends -> [backend: String.to_atom(v)]
      {"allow_stub_problem", v} when is_boolean(v) -> [allow_stub_problem: v]
      {k, v} when k in ["max_depth", "max_steps"] and is_integer(v) -> [{String.to_atom(k), v}]
      {"initial_state", v} when is_list(v) -> [initial_state: v]
      {k, _} -> raise ArgumentError, "unsupported opt #{inspect(k)}"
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

  defp dec_state(v) when is_binary(v), do: String.to_atom(v)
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
      {String.to_atom(k), if(k in @atom_valued and is_binary(v), do: String.to_atom(v), else: v)}
    end)
  end

  defp dec_error(other), do: other
end
