defmodule AshPPlan.MirrorSim.Ext07 do
  @moduledoc """
  Mirror-sim ext07: wire routes for the workflow projections (`Workflow.Project.FOND`,
  `.HDDL`, `.PPlan`, `.Reactor`), `AshPPlan.Dsl.model/1`, the `Dsl.PPlan.Lift` transformer
  predicates, `Airbus.Transpiler.to_stnu/1` + `verify_roundtrip!/3`, and
  `ManufactureTargets.root/0`.

  Mounted at `/ext07/*`. Every route is `POST` + JSON and drives the REAL library
  function; no doubles. Models arrive as `{"model": {"name", "goal", "tasks": [...],
  "methods": [...]}}` and are built with the real `AshPPlan.Workflow.Model.new/1`
  (ids become atoms; test env only). `Project.Reactor.project` returns a `Reactor`
  struct, so the route returns a jsonable summary (`step_count`, sorted `steps`, `return`).

  Success `200 {"ok": enc(v)}` or `{"value": enc(v)}`; refusal `422` typed
  `{"refused":true,"broken_term":...,"detail":...}`; bad input is a typed 422, never 500.
  """

  @behaviour Plug

  alias AshPPlan.Airbus.Transpiler
  alias AshPPlan.Dsl.PPlan.Lift
  alias AshPPlan.FOND
  alias AshPPlan.ManufactureTargets
  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.Workflow.Model
  alias AshPPlan.Workflow.Project.FOND, as: ProjFOND
  alias AshPPlan.Workflow.Project.HDDL
  alias AshPPlan.Workflow.Project.PPlan, as: ProjPPlan
  alias AshPPlan.Workflow.Project.Reactor, as: ProjReactor

  @doc "Surface inventory for the router's `GET /surfaces`."
  @spec surfaces() :: [map()]
  def surfaces do
    [
      {ProjFOND, :project, 1, "fond_project"},
      {ProjFOND, :project, 2, "fond_project"},
      {ProjFOND, :split_outcomes, 1, "fond_split_outcomes"},
      {HDDL, :render, 1, "hddl_render"},
      {HDDL, :parse, 1, "hddl_parse"},
      {HDDL, :court, 2, "hddl_court"},
      {ProjPPlan, :plan_iri, 1, "pplan_plan_iri"},
      {ProjPPlan, :step_iri, 2, "pplan_step_iri"},
      {ProjPPlan, :project, 1, "pplan_project"},
      {ProjReactor, :plan, 1, "reactor_plan"},
      {ProjReactor, :plan_iri, 1, "reactor_plan_iri"},
      {ProjReactor, :step_iri, 2, "reactor_step_iri"},
      {ProjReactor, :project, 2, "reactor_project"},
      {ProjReactor, :project, 3, "reactor_project"},
      {AshPPlan.Dsl, :model, 1, "dsl_model"},
      {Lift, :after?, 1, "lift_after"},
      {Lift, :after_compile?, 0, "lift_after_compile"},
      {Transpiler, :to_stnu, 1, "stnu"},
      {Transpiler, :verify_roundtrip!, 3, "roundtrip"},
      {ManufactureTargets, :root, 0, "root"}
    ]
    |> Enum.map(fn {mod, fun, arity, route} ->
      %{module: mod, fun: fun, arity: arity, route: "/ext07/" <> route}
    end)
  end

  # ---------------------------------------------------------------------------
  # Encoding (public: parity courts compare against `normalize/1`)
  # ---------------------------------------------------------------------------

  @doc "Encodes an Elixir term into JSON-encodable data."
  @spec enc(term()) :: term()
  def enc(nil), do: nil
  def enc(v) when is_boolean(v) or is_number(v), do: v
  def enc(v) when is_atom(v), do: Atom.to_string(v)
  def enc(v) when is_binary(v), do: if(String.valid?(v), do: v, else: Base.encode64(v))
  def enc(%MapSet{} = set), do: set |> Enum.map(&enc/1) |> Enum.sort()
  def enc(%_{} = struct), do: struct |> Map.from_struct() |> enc()
  def enc(map) when is_map(map), do: Map.new(map, fn {k, v} -> {enc_key(k), enc(v)} end)
  def enc(list) when is_list(list), do: Enum.map(list, &enc/1)
  def enc(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> Enum.map(&enc/1)
  def enc(other), do: inspect(other)

  defp enc_key(k) when is_binary(k), do: k
  defp enc_key(k) when is_atom(k), do: Atom.to_string(k)
  defp enc_key(k), do: inspect(k)

  @doc "`enc/1` then a JSON round trip: exactly what a wire client decodes."
  @spec normalize(term()) :: term()
  def normalize(term), do: term |> enc() |> Jason.encode!() |> Jason.decode!()

  @doc "Jsonable summary of a compiled `Reactor` (the struct itself is not wire-safe)."
  @spec reactor_summary(term()) :: map()
  def reactor_summary(%{steps: steps} = reactor) when is_list(steps) do
    names = steps |> Enum.map(&name_str(&1.name)) |> Enum.sort()
    %{step_count: length(names), steps: names, return: name_str(Map.get(reactor, :return))}
  end

  def reactor_summary(other), do: %{unrecognized: inspect(other, limit: 20)}

  defp name_str(n) when is_binary(n), do: n
  defp name_str(n) when is_atom(n), do: Atom.to_string(n)
  defp name_str(n), do: inspect(n)

  # ---------------------------------------------------------------------------
  # Plug
  # ---------------------------------------------------------------------------

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "POST"} = conn, _opts),
    do: route(conn.path_info, conn, params(conn))

  def call(conn, _opts), do: Json.refuse(conn, "method_not_allowed", "POST only", 405)

  defp params(%Plug.Conn{body_params: %{} = p}) when not is_struct(p), do: p
  defp params(_conn), do: %{}

  defp route(["fond_project"], conn, p) do
    model_route(conn, p, fn m, p ->
      case p["mode"] do
        nil -> ProjFOND.project(m)
        mode -> ProjFOND.project(m, mode: dec_mode(mode))
      end
    end)
  end

  defp route(["fond_split_outcomes"], conn, p),
    do: model_route(conn, p, fn m, _ -> {:value, ProjFOND.split_outcomes(m)} end)

  defp route(["hddl_render"], conn, p),
    do: model_route(conn, p, fn m, _ -> {:value, HDDL.render(m)} end)

  defp route(["hddl_parse"], conn, p), do: reply(conn, safe(fn -> HDDL.parse(p["text"]) end))

  defp route(["hddl_court"], conn, p) do
    model_route(conn, p, fn m, p ->
      text = if is_binary(p["text"]), do: p["text"], else: HDDL.render(m)

      case HDDL.court(m, text) do
        :ok -> {:ok, :ok}
        {:error, _} = err -> err
      end
    end)
  end

  defp route(["pplan_plan_iri"], conn, p),
    do: model_route(conn, p, fn m, _ -> {:value, ProjPPlan.plan_iri(m)} end)

  defp route(["pplan_step_iri"], conn, p),
    do: model_route(conn, p, fn m, p -> {:value, ProjPPlan.step_iri(m, dec_id(p["task"]))} end)

  defp route(["pplan_project"], conn, p),
    do: model_route(conn, p, fn m, _ -> {:value, ProjPPlan.project(m)} end)

  defp route(["reactor_plan"], conn, p),
    do: model_route(conn, p, fn m, _ -> {:value, ProjReactor.plan(m)} end)

  defp route(["reactor_plan_iri"], conn, p),
    do: model_route(conn, p, fn m, _ -> {:value, ProjReactor.plan_iri(m)} end)

  defp route(["reactor_step_iri"], conn, p),
    do: model_route(conn, p, fn m, p -> {:value, ProjReactor.step_iri(m, dec_id(p["task"]))} end)

  defp route(["reactor_project"], conn, p) do
    model_route(conn, p, fn m, p ->
      bindings = dec_bindings(m, p["bindings"])

      result =
        if p["arity"] == 3,
          do: ProjReactor.project(m, bindings, []),
          else: ProjReactor.project(m, bindings)

      case result do
        {:ok, reactor} -> {:ok, reactor_summary(reactor)}
        {:error, _} = err -> err
      end
    end)
  end

  defp route(["dsl_model"], conn, p) do
    plain_route(conn, fn ->
      case p do
        %{"module" => "fixture"} ->
          wrap_model(AshPPlan.Dsl.model(AshPPlan.MirrorSim.Dsl.FixturePPlan))

        %{"module" => "not_a_workflow"} ->
          wrap_model(AshPPlan.Dsl.model(AshPPlan.MirrorSim.Dsl.NotAWorkflow))

        %{"model" => _} ->
          with {:ok, m} <- build_model(p), do: wrap_model(AshPPlan.Dsl.model(m))

        _ ->
          {:error, %{reason: :bad_input, exception: "need module or model"}}
      end
    end)
  end

  defp route(["lift_after"], conn, p) do
    plain_route(conn, fn ->
      case transformer(p["transformer"]) do
        {:ok, mod} -> {:value, Lift.after?(mod)}
        :error -> {:error, %{reason: :bad_input, exception: "unknown transformer"}}
      end
    end)
  end

  defp route(["lift_after_compile"], conn, _p),
    do: plain_route(conn, fn -> {:value, Lift.after_compile?()} end)

  defp route(["stnu"], conn, p),
    do: plain_route(conn, fn -> {:value, Transpiler.to_stnu(p["steps"])} end)

  defp route(["roundtrip"], conn, p) do
    plain_route(conn, fn ->
      with {:ok, d} <- FOND.new(dec_transitions(p["transitions"]), dec_goals(p["goals"])) do
        try do
          {:value, Transpiler.verify_roundtrip!(d, dec_state(p["initial"]), dec_mode(p["mode"]))}
        rescue
          e in RuntimeError -> {:error, %{reason: :roundtrip_failed, exception: e.message}}
        end
      end
    end)
  end

  defp route(["root"], conn, _p),
    do: plain_route(conn, fn -> {:value, ManufactureTargets.root()} end)

  defp route(_path, conn, _p),
    do: Json.refuse(conn, "unknown_route", "no ext07 route #{conn.request_path}", 404)

  # ---------------------------------------------------------------------------
  # Reply plumbing
  # ---------------------------------------------------------------------------

  defp model_route(conn, p, fun) do
    result =
      safe(fn ->
        case build_model(p) do
          {:ok, m} -> fun.(m, p)
          {:error, _} = err -> err
        end
      end)

    reply(conn, result)
  end

  defp plain_route(conn, fun), do: reply(conn, safe(fun))

  defp reply(conn, {:ok, v}), do: Json.send_json(conn, 200, %{"ok" => enc(v)})
  defp reply(conn, {:value, v}), do: Json.send_json(conn, 200, %{"value" => enc(v)})

  defp reply(conn, {:error, e}) do
    body =
      e
      |> broken_term()
      |> Json.refusal(inspect(e, limit: 50))
      |> Map.put("detail", enc(e))

    Json.send_json(conn, 422, body)
  end

  defp broken_term(%{reason: r}) when is_atom(r) and not is_nil(r), do: Atom.to_string(r)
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

  defp wrap_model({:ok, m}), do: {:ok, m}
  defp wrap_model({:error, _} = err), do: err

  # ---------------------------------------------------------------------------
  # Decoding
  # ---------------------------------------------------------------------------

  @task_keys ~w(id capability depends_on after outcomes terminal_outcomes properties evidence
                authority compensation)
  @method_keys ~w(id task subtasks precondition)

  defp build_model(%{"model" => %{} = m}) do
    with {:ok, tasks} <- dec_list(m["tasks"] || [], :invalid_tasks, &dec_task/1),
         {:ok, methods} <- dec_list(m["methods"] || [], :invalid_methods, &dec_method/1) do
      Model.new(%{
        name: m["name"],
        version: Map.get(m, "version", 1),
        goal: m["goal"],
        tasks: tasks,
        methods: methods
      })
    end
  end

  defp build_model(_), do: {:error, %{reason: :missing_model}}

  defp dec_list(list, _tag, fun) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn entry, {:ok, acc} ->
      case fun.(entry) do
        {:ok, v} -> {:cont, {:ok, acc ++ [v]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp dec_list(other, tag, _fun), do: {:error, %{reason: tag, value: other}}

  defp dec_task(%{} = t) do
    case Map.keys(t) -- @task_keys do
      [] -> {:ok, Map.new(t, fn {k, v} -> {String.to_atom(k), dec_task_val(k, v)} end)}
      extra -> {:error, %{reason: :unknown_task_fields, fields: Enum.sort(extra)}}
    end
  end

  defp dec_task(other), do: {:error, %{reason: :invalid_task, value: other}}

  defp dec_task_val("id", v), do: dec_id(v)
  defp dec_task_val(k, v) when k in ["depends_on", "after"], do: dec_ids(v)

  defp dec_task_val("authority", v) when is_binary(v),
    do: Enum.find(Model.authorities(), v, &(Atom.to_string(&1) == v))

  defp dec_task_val(_k, v), do: v

  defp dec_method(%{} = m) do
    case Map.keys(m) -- @method_keys do
      [] -> {:ok, Map.new(m, fn {k, v} -> {String.to_atom(k), dec_method_val(k, v)} end)}
      extra -> {:error, %{reason: :unknown_method_fields, fields: Enum.sort(extra)}}
    end
  end

  defp dec_method(other), do: {:error, %{reason: :invalid_method, value: other}}

  defp dec_method_val(k, v) when k in ["id", "task"], do: dec_id(v)
  defp dec_method_val("subtasks", v), do: dec_ids(v)
  defp dec_method_val(_k, v), do: v

  defp dec_id(v) when is_binary(v), do: String.to_atom(v)
  defp dec_id(v), do: v

  defp dec_ids(l) when is_list(l), do: Enum.map(l, &dec_id/1)
  defp dec_ids(other), do: other

  # bindings: %{"task" => %{"adapter", "op", "options"?}}; a non-map is passed through
  # so the library's own typed refusal (`invalid_bindings` / `unbound_tasks`) answers.
  defp dec_bindings(model, %{} = b) do
    caps = Map.new(model.tasks, &{Atom.to_string(&1.id), &1.capability})

    Map.new(b, fn {task, spec} ->
      {dec_id(task), dec_realization(spec, Map.get(caps, task))}
    end)
  end

  defp dec_bindings(_model, other), do: other

  defp dec_realization(%{"adapter" => a, "op" => o}, cap) do
    %AshPPlan.Realization{
      capability: cap || "mirror_sim",
      provider: :mirror_sim,
      binding: %{adapter: find_adapter(a), op: find_op(o)}
    }
  end

  defp dec_realization(other, _cap), do: other

  defp find_adapter(name) do
    Enum.find_value(AshPPlan.Reactor.adapters(), :__unknown_adapter__, fn {id, _} ->
      if Atom.to_string(id) == name, do: id
    end)
  end

  defp find_op(name) do
    AshPPlan.Reactor.adapters()
    |> Enum.flat_map(fn {_id, mod} -> mod.ops() end)
    |> Enum.find(:__unknown_op__, &(Atom.to_string(&1) == name))
  end

  defp transformer("generate_model"), do: {:ok, AshPPlan.Workflow.Dsl.Transformers.GenerateModel}
  defp transformer("lift"), do: {:ok, Lift}
  defp transformer("other"), do: {:ok, __MODULE__}
  defp transformer(_), do: :error

  defp dec_state(v) when is_binary(v), do: String.to_atom(v)
  defp dec_state(v), do: v

  defp dec_mode("strong"), do: :strong
  defp dec_mode(nil), do: :strong_cyclic
  defp dec_mode("strong_cyclic"), do: :strong_cyclic
  defp dec_mode(other), do: other

  defp dec_transitions(m) when is_map(m) do
    Map.new(m, fn {s, acts} -> {dec_state(s), dec_actions(acts)} end)
  end

  defp dec_transitions(other), do: other

  defp dec_actions(a) when is_map(a) do
    Map.new(a, fn {act, outs} -> {dec_state(act), dec_outs(outs)} end)
  end

  defp dec_actions(other), do: other

  defp dec_outs(l) when is_list(l), do: Enum.map(l, &dec_state/1)
  defp dec_outs(other), do: other

  defp dec_goals(l) when is_list(l), do: Enum.map(l, &dec_state/1)
  defp dec_goals(_), do: []
end
