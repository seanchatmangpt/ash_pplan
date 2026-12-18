defmodule AshPPlan.MirrorSim.Ext06.NamedWorkflow do
  @moduledoc false
  # Real Spark DSL module with an explicit name/version/method, so Dsl.Info readers
  # have non-default values to report over the wire.
  use AshPPlan.Workflow

  workflow do
    name "named_flow"
    goal "delivered"
    version 3
    task :observe, capability: "File.Read", outcomes: [:ok]
    task :verify, capability: "Verification.Run", after: [:observe]
    method :decompose, task: :verify, subtasks: [:observe]
  end
end

defmodule AshPPlan.MirrorSim.Ext06 do
  @moduledoc """
  Mirror-sim ext06, mounted at `/ext06/*`: the Workflow introspection, evidence,
  explain, model, subject and authority surfaces that no base area route reached
  (KD-61..66, KD-72).

  Non-JSON-able inputs (Spark DSL modules, receipts, durable run state) are built
  server-side by named scenarios. Refusals are HTTP 422
  `{"refused":true,"broken_term":...,"reason":...,"details":...}`.

  INFEASIBLE over the wire: none; the Spark transformer hooks `after?/1`,
  `before?/1`, `after_compile?/0` are plain generated functions and are mirrored
  by `/ext06/transformer_hooks`. `GenerateModel.transform/1` is a compile-time
  callback and is not part of this lane.
  """
  use Plug.Router

  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.MirrorSim.Dsl, as: DslArea
  alias AshPPlan.MirrorSim.Durable.Host
  alias AshPPlan.Reactor.Durable.Engine
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.DurableFx
  alias AshPPlan.Workflow.{Authority, Evidence, Explain, Model, Subject}
  alias AshPPlan.Workflow.Dsl.Info
  alias AshPPlan.Workflow.Dsl.Transformers.GenerateModel

  plug(:match)
  plug(:dispatch)

  @info_modules %{
    "workflow" => AshPPlan.MirrorSim.Dsl.FixtureWorkflow,
    "named" => AshPPlan.MirrorSim.Ext06.NamedWorkflow
  }
  @override_module AshPPlan.MirrorSim.Ext06.Override

  @hook_modules %{
    "info" => Info,
    "generate_model" => GenerateModel,
    "authority" => Authority,
    "extension" => AshPPlan.Workflow.Dsl
  }

  @kinds ~w(pplan hddl fond reactor)
  @forbidden_metadata ~w(authority do actuate standing token credential)
  @slots %{
    "plan_iri" => :plan_iri,
    "status" => :status,
    "outcome_digest" => :outcome_digest,
    "duration_us" => :duration_us,
    "started_at" => :started_at,
    "finished_at" => :finished_at
  }
  @default_started_at ~U[2026-01-01 00:00:00Z]

  @doc "Surface inventory for the router/coverage compiler."
  def surfaces do
    [
      {Info, :tasks, 1, "/ext06/info"},
      {Info, :methods, 1, "/ext06/info"},
      {Info, :goal, 1, "/ext06/info"},
      {Info, :name, 1, "/ext06/info"},
      {Info, :name, 2, "/ext06/info"},
      {Info, :version, 1, "/ext06/info"},
      {Info, :build, 1, "/ext06/info"},
      {Info, :build, 2, "/ext06/info"},
      {GenerateModel, :after?, 1, "/ext06/transformer_hooks"},
      {GenerateModel, :before?, 1, "/ext06/transformer_hooks"},
      {GenerateModel, :after_compile?, 0, "/ext06/transformer_hooks"},
      {Evidence, :bind, 1, "/ext06/evidence/bind"},
      {Evidence, :bind, 2, "/ext06/evidence/bind"},
      {Evidence, :kinds, 0, "/ext06/evidence/kinds"},
      {Evidence, :telemetry_event, 0, "/ext06/evidence/kinds"},
      {Evidence, :plan_iri, 1, "/ext06/evidence/plan_iri"},
      {Evidence, :profile, 1, "/ext06/evidence/profile"},
      {Evidence, :prov, 2, "/ext06/evidence/prov"},
      {Evidence, :prov, 3, "/ext06/evidence/prov"},
      {Evidence, :verify, 2, "/ext06/evidence/verify"},
      {Explain, :run, 1, "/ext06/explain_run"},
      {Explain, :counterfactual, 2, "/ext06/counterfactual"},
      {Explain, :counterfactual, 3, "/ext06/counterfactual"},
      {Model, :authorities, 0, "/ext06/model_view"},
      {Model, :canonical, 1, "/ext06/model_view"},
      {Model, :topological_order, 1, "/ext06/topological_order"},
      {Subject, :correspondence, 2, "/ext06/correspondence"},
      {Subject, :same?, 2, "/ext06/same"},
      {Subject, :verify_correspondence, 3, "/ext06/verify_correspondence"},
      {Authority, :check_metadata, 1, "/ext06/check_metadata"},
      {Authority, :granted, 1, "/ext06/granted"}
    ]
    |> Enum.map(fn {m, f, a, r} -> %{module: m, fun: f, arity: a, route: r} end)
  end

  # -- Workflow.Dsl.Info -------------------------------------------------------

  post "/info" do
    guarded(conn, fn ->
      case Map.fetch(@info_modules, conn.body_params["module"]) do
        {:ok, mod} ->
          {:ok,
           %{
             tasks: Info.tasks(mod),
             methods: Info.methods(mod),
             goal: Info.goal(mod),
             name: Info.name(mod),
             name_with_module: Info.name(mod, @override_module),
             version: Info.version(mod),
             build: Info.build(mod),
             build_with_module: Info.build(mod, @override_module)
           }}

        :error ->
          {:error, %{reason: :unknown_workflow_module, module: conn.body_params["module"]}}
      end
    end)
  end

  # -- GenerateModel Spark hooks -------------------------------------------------

  post "/transformer_hooks" do
    guarded(conn, fn ->
      case Map.fetch(@hook_modules, conn.body_params["target"]) do
        {:ok, mod} ->
          {:ok,
           %{
             after: GenerateModel.after?(mod),
             before: GenerateModel.before?(mod),
             after_compile: GenerateModel.after_compile?()
           }}

        :error ->
          {:error, %{reason: :unknown_hook_target, target: conn.body_params["target"]}}
      end
    end)
  end

  # -- Workflow.Evidence ---------------------------------------------------------

  get "/evidence/kinds" do
    respond(conn, 200, %{
      ok: true,
      kinds: Evidence.kinds(),
      telemetry_event: Evidence.telemetry_event()
    })
  end

  post "/evidence/plan_iri" do
    guarded(conn, fn ->
      case conn.body_params["subject_id"] do
        "ni:///sha-512;" <> _ = id -> {:ok, %{plan_iri: Evidence.plan_iri(id)}}
        other -> {:error, %{reason: :unbound_subject, subject_id: other}}
      end
    end)
  end

  post "/evidence/profile" do
    guarded(conn, fn ->
      with {:ok, model} <- model_from(conn.body_params) do
        {:ok, %{profile: Evidence.profile(model)}}
      end
    end)
  end

  post "/evidence/bind" do
    guarded(conn, fn ->
      params = conn.body_params

      with {:ok, model} <- model_from(params),
           {:ok, evidence} <- bind_evidence(model, params) do
        {:ok, %{evidence: summarize(evidence)}}
      end
    end)
  end

  post "/evidence/prov" do
    guarded(conn, fn ->
      params = conn.body_params

      with {:ok, model} <- model_from(params) do
        subject = Subject.bind(model)
        receipt = scenario_receipt(model, params)

        result =
          if is_list(params["steps"]),
            do: Evidence.prov(receipt, subject.id, params["steps"]),
            else: Evidence.prov(receipt, subject.id)

        with {:ok, nt} <- result, do: {:ok, %{prov: nt}}
      end
    end)
  end

  post "/evidence/verify" do
    guarded(conn, fn ->
      with {:ok, model} <- model_from(conn.body_params),
           {:ok, evidence, expected} <- tampered_evidence(model, conn.body_params),
           :ok <- Evidence.verify(evidence, expected) do
        {:ok, %{verified: true}}
      end
    end)
  end

  # -- Workflow.Explain ----------------------------------------------------------

  post "/explain_run" do
    guarded(conn, fn ->
      params = conn.body_params

      with {:ok, model} <- model_from(params),
           {:ok, state} <- run_state(model, params) do
        {:ok, %{explain: Explain.run(state)}}
      end
    end)
  end

  post "/seed_durable" do
    guarded(conn, fn ->
      case conn.body_params["id"] do
        id when is_binary(id) and id != "" ->
          Host.ensure()
          store = Host.store()
          sm = [store_module: Ets]

          with {:ok, _rec} <- Engine.start(store, DurableFx.attrs(id, effects: Host.fx()), sm) do
            Engine.attempt(store, id, sm)
            Engine.signal(store, id, DurableFx.signal_name(), %{released: true}, sm)
            {:ok, %{run_id: id, outcome: Engine.attempt(store, id, sm)}}
          end

        other ->
          {:error, %{reason: :bad_id, id: other}}
      end
    end)
  end

  post "/counterfactual" do
    guarded(conn, fn ->
      params = conn.body_params

      with {:ok, change} <- decode_change(params["change"] || %{}) do
        state =
          case params["run_id"] do
            id when is_binary(id) -> %{store: Host.store(), run_id: id}
            _ -> %{}
          end

        result =
          if params["with_opts"],
            do: Explain.counterfactual(state, change, store_module: Ets),
            else: Explain.counterfactual(state, change)

        with {:ok, summary} <- result, do: {:ok, %{counterfactual: summary}}
      end
    end)
  end

  # -- Workflow.Model ------------------------------------------------------------

  post "/model_view" do
    guarded(conn, fn ->
      with {:ok, model} <- model_from(conn.body_params),
           {:ok, order} <- Model.topological_order(model) do
        {:ok,
         %{
           authorities: Model.authorities(),
           canonical: Model.canonical(model),
           topological_order: order
         }}
      end
    end)
  end

  post "/topological_order" do
    guarded(conn, fn ->
      case conn.body_params["tasks"] do
        tasks when is_list(tasks) ->
          with {:ok, order} <- tasks |> raw_tasks() |> Model.topological_order() do
            {:ok, %{order: order}}
          end

        other ->
          {:error, %{reason: :invalid_tasks, value: other}}
      end
    end)
  end

  # -- Workflow.Subject ----------------------------------------------------------

  post "/correspondence" do
    guarded(conn, fn ->
      case {conn.body_params["workflow"], conn.body_params["task"]} do
        {wf, task} when is_binary(wf) and is_binary(task) ->
          {:ok, %{correspondence: Subject.correspondence(wf, task)}}

        other ->
          {:error, %{reason: :invalid_correspondence_input, input: inspect(other)}}
      end
    end)
  end

  post "/same" do
    guarded(conn, fn ->
      with {:ok, a} <- model_from(conn.body_params["a"]),
           {:ok, b} <- model_from(conn.body_params["b"]) do
        {:ok, %{same: Subject.same?(Subject.bind(a), Subject.bind(b))}}
      end
    end)
  end

  post "/verify_correspondence" do
    guarded(conn, fn ->
      params = conn.body_params

      with {:ok, model} <- model_from(params),
           {:ok, kind} <- kind_from(params["kind"]) do
        case Subject.verify_correspondence(
               model,
               kind,
               DslArea.decode_projection(params["projection"])
             ) do
          :ok -> :ok
          {:error, detail} -> {:error, Map.put_new(detail, :reason, :correspondence_drift)}
        end
      end
    end)
  end

  # -- Workflow.Authority --------------------------------------------------------

  post "/check_metadata" do
    guarded(conn, fn ->
      case Authority.check_metadata(metadata_from(conn.body_params["metadata"])) do
        :ok -> :ok
        {:error, {reason, key}} -> {:error, %{reason: reason, key: key}}
        {:error, reason} -> {:error, %{reason: reason}}
      end
    end)
  end

  post "/granted" do
    guarded(conn, fn ->
      with {:ok, model} <- model_from(conn.body_params) do
        {:ok, %{granted: Authority.granted(model)}}
      end
    end)
  end

  match _ do
    respond(conn, 404, %{refused: true, broken_term: "unknown_route", reason: "unknown_route"})
  end

  # -- scenario builders (public: courts compute the direct-call side with them) ---

  @doc "Decode `params[\"model\"]`-style descriptor (or a bare descriptor) into a validated-shape Model."
  def model_from(%{"model" => descriptor}), do: model_from(descriptor)
  def model_from(descriptor), do: descriptor |> DslArea.decode_model() |> Model.new()

  @doc "Evidence.bind/1 without a `run_id`, Evidence.bind/2 with fixed run id and start time."
  def bind_evidence(model, params) do
    case params["run_id"] do
      nil ->
        Evidence.bind(model)

      run_id ->
        Evidence.bind(
          model,
          [run_id: run_id, started_at: started_at(params)] ++ steps_opt(params)
        )
    end
  end

  @doc "Deterministic, JSON-stable view of an evidence map (no wall-clock fields)."
  def summarize(evidence) do
    {event, _measurements, metadata} = evidence.telemetry

    %{
      subject_id: evidence.subject_id,
      workflow: evidence.workflow,
      plan_iri: evidence.receipt.plan_iri,
      run_id: evidence.receipt.run_id,
      status: evidence.receipt.status,
      ocel_id: evidence.ocel.id,
      ocel_type: evidence.ocel.type,
      ocel_attributes: evidence.ocel.attributes,
      telemetry_event: event,
      telemetry_metadata: metadata,
      bound: Evidence.verify(evidence, evidence.subject_id) == :ok
    }
  end

  @doc "A receipt with fixed timestamps (and optionally one nil literal slot) for `Evidence.prov`."
  def scenario_receipt(model, params) do
    subject = Subject.bind(model)
    at = started_at(params)

    receipt =
      ExecutionReceipt.observe(
        Evidence.plan_iri(subject.id),
        params["run_id"] || "run-ext06",
        {:ok, %{}},
        at,
        System.monotonic_time(:microsecond),
        []
      )

    receipt = Map.merge(receipt, %{finished_at: at, duration_us: 0})

    case Map.fetch(@slots, params["nil_slot"]) do
      {:ok, slot} -> Map.put(receipt, slot, nil)
      :error -> receipt
    end
  end

  @doc "Bind evidence then apply a named tamper; returns `{:ok, evidence, expected_subject_id}`."
  def tampered_evidence(model, params) do
    with {:ok, evidence} <-
           Evidence.bind(model,
             run_id: params["run_id"] || "run-ext06",
             started_at: started_at(params)
           ) do
      id = evidence.subject_id

      case params["tamper"] do
        "missing" -> {:ok, Map.delete(evidence, :ocel), id}
        "subject" -> {:ok, Map.put(evidence, :subject_id, "ni:///sha-512;other"), id}
        "unbound" -> {:ok, put_in(evidence.ocel.attributes.subject_id, "ni:///sha-512;other"), id}
        "wrong_expected" -> {:ok, evidence, "ni:///sha-512;other"}
        _ -> {:ok, evidence, id}
      end
    end
  end

  @doc "Plain run-state map for `Explain.run/1` from a wire descriptor."
  def run_state(model, %{"observation" => %{} = obs} = params) do
    {:ok,
     %{
       model: model,
       observation: %{
         state: obs["state"],
         transition: obs["transition"],
         failed_task: obs["failed_task"],
         sealed: obs["sealed"]
       },
       registry: %{generation: params["generation"] || 0, sealed: %{}},
       run_id: params["run_id"],
       attempt: params["attempt"]
     }}
  end

  def run_state(_model, _params), do: {:error, %{reason: :invalid_run_state}}

  # -- internals -------------------------------------------------------------------

  defp steps_opt(%{"steps" => steps}) when is_list(steps), do: [corresponds_to_steps: steps]
  defp steps_opt(_), do: []

  defp started_at(%{"started_at" => iso}) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> dt
      _ -> @default_started_at
    end
  end

  defp started_at(_), do: @default_started_at

  defp raw_tasks(tasks), do: Enum.map(tasks, &Model.task(DslArea.decode_task(&1)))

  defp kind_from(kind) when is_binary(kind) and kind in @kinds,
    do: {:ok, String.to_existing_atom(kind)}

  defp kind_from(kind), do: {:error, %{reason: :unknown_projection, kind: kind}}

  defp metadata_from(%{} = map) do
    Map.new(map, fn
      {k, v} when k in @forbidden_metadata -> {String.to_existing_atom(k), v}
      other -> other
    end)
  end

  defp metadata_from(other), do: other

  defp decode_change(%{} = change) do
    Enum.reduce_while(change, {:ok, %{}}, fn
      {"outputs", %{} = outs}, {:ok, acc} ->
        {:cont,
         {:ok, Map.put(acc, :outputs, Map.new(outs, fn {k, v} -> {existing_atom(k), v} end))}}

      {key, _}, _ ->
        {:halt, {:error, %{reason: :invalid_change, key: key}}}
    end)
  rescue
    ArgumentError -> {:error, %{reason: :invalid_change, key: "unknown_task"}}
  end

  defp decode_change(other), do: {:error, %{reason: :invalid_change, key: inspect(other)}}

  defp existing_atom(k), do: String.to_existing_atom(k)

  defp guarded(conn, fun) do
    case fun.() do
      {:ok, body} -> respond(conn, 200, Map.put(body, :ok, true))
      :ok -> respond(conn, 200, %{ok: true})
      {:error, %{reason: reason} = detail} -> refuse(conn, reason, detail)
      {:error, reason} -> refuse(conn, :error, %{error: reason})
    end
  rescue
    e in [
      ArgumentError,
      KeyError,
      BadMapError,
      FunctionClauseError,
      MatchError,
      Protocol.UndefinedError
    ] ->
      refuse(conn, :invalid_descriptor, %{exception: inspect(e.__struct__)})
  end

  defp refuse(conn, reason, details) do
    respond(conn, 422, %{
      refused: true,
      broken_term: to_string(reason),
      reason: to_string(reason),
      details: details
    })
  end

  defp respond(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(DslArea.jsonable(body)))
  end
end
