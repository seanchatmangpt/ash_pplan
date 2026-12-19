defmodule AshPPlan.MirrorSim.Ext05 do
  @moduledoc """
  Mirror-sim ext lane 05 (mounted at `/ext05/*`): `AshPPlan.Workflow.Runtime`.

  Closes KD-71. Workflows, providers and run states are not JSON-able, so the wire
  names real fixtures server-side (`"ultracode"`, `"gated"`, `"bad_authority"`;
  providers `"local"`, `"flaky"`, `"durable_gate"`) and run states live in a
  server-side world (`World` agent owning one real `Durable.Store.Ets`) addressed by
  run id handle. Every route calls the real `Runtime` function and returns the
  JSON-safe `view/1` of a run state; pure projections return the encoded real term.

  Scenario knobs (simulation only, mirror the in-tree tests): `swap_registry` on
  `/run/resume` replaces the state's registry with `Registry.new(providers)` before
  resuming (the "unsealed registry" and "only provider sealed" anti-vacuity moves).

  Typed refusals: 422 `{"refused":true,"broken_term":...}`; bad input never 500s.
  """

  use Plug.Router

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.MirrorSim.State
  alias AshPPlan.Providers.{DurableGate, Registry}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Workflow.{Evidence, Model, Runtime}

  @world __MODULE__.World
  @ceiling_atoms %{
    "none" => :none,
    "observe" => :observe,
    "select" => :select,
    "plan" => :plan,
    "construct" => :construct,
    "do" => :do
  }
  @kind_atoms %{
    "pplan" => :pplan,
    "hddl" => :hddl,
    "fond" => :fond,
    "reactor" => :reactor
  }
  @frontier_status_atoms %{"open" => :open, "closed" => :closed}

  plug(:match)
  plug(Plug.Parsers, parsers: [:json], pass: ["*/*"], json_decoder: Jason)
  plug(:dispatch)

  @doc "Surface inventory for the router coverage compiler."
  def surfaces do
    r = Runtime

    [
      {:model, 1, "/ext05/model"},
      {:validate, 1, "/ext05/validate"},
      {:plan, 1, "/ext05/plan"},
      {:plan, 2, "/ext05/plan"},
      {:project, 2, "/ext05/project"},
      {:project, 3, "/ext05/project"},
      {:capabilities, 0, "/ext05/capabilities"},
      {:providers, 0, "/ext05/providers"},
      {:registry, 1, "/ext05/registry"},
      {:resolve, 1, "/ext05/resolve"},
      {:resolve, 2, "/ext05/resolve"},
      {:run, 1, "/ext05/run"},
      {:run, 2, "/ext05/run"},
      {:run, 3, "/ext05/run"},
      {:signal, 3, "/ext05/run/signal"},
      {:signal, 4, "/ext05/run/signal"},
      {:cancel, 1, "/ext05/run/cancel"},
      {:cancel, 2, "/ext05/run/cancel"},
      {:observe, 2, "/ext05/run/observe"},
      {:observe, 3, "/ext05/run/observe"},
      {:resume, 1, "/ext05/run/resume"},
      {:resume, 2, "/ext05/run/resume"},
      {:inspect, 1, "/ext05/inspect"},
      {:explain, 1, "/ext05/explain"},
      {:explain, 2, "/ext05/explain"}
    ]
    |> Enum.map(fn {f, a, route} -> %{module: r, fun: f, arity: a, route: route} end)
  end

  # ---- fixtures ------------------------------------------------------------

  @doc "UltraCode workflow with a human-release gate spliced between select and execute."
  def gated do
    base = Steps.workflow()

    tasks =
      Enum.map(base[:tasks], fn t ->
        if t[:id] == :execute, do: Keyword.put(t, :after, [:select, :gate]), else: t
      end)

    gate = [id: :gate, capability: "Human.Approve", after: [:select], authority: :observe]
    Keyword.put(base, :tasks, List.insert_at(tasks, 2, gate))
  end

  @doc "UltraCode workflow with a task above the construct ceiling."
  def bad_authority do
    Keyword.update!(
      Steps.workflow(),
      :tasks,
      &[[id: :x, capability: "Work.Observe", authority: :do] | &1]
    )
  end

  @doc "Reset the server-side world (drops run handles and the ETS ledger)."
  def reset do
    case Process.whereis(@world) do
      nil -> :ok
      pid -> Agent.stop(pid)
    end
  end

  # ---- pure projections ----------------------------------------------------

  post "/model" do
    run(conn, fn p -> with {:ok, src} <- source(p), do: Runtime.model(src) end)
  end

  post "/validate" do
    run(conn, fn p -> with {:ok, src} <- source(p), do: Runtime.validate(src) end)
  end

  post "/plan" do
    run(conn, fn p ->
      with {:ok, src} <- source(p) do
        if Map.get(p, "with_opts") == true,
          do: Runtime.plan(src, []),
          else: Runtime.plan(src)
      end
    end)
  end

  post "/inspect" do
    run(conn, fn p -> with {:ok, src} <- source(p), do: Runtime.inspect(src) end)
  end

  post "/project" do
    run(conn, fn p ->
      with {:ok, src} <- source(p),
           {:ok, kind} <- kind(p),
           {:ok, v} <- do_project(p, src, kind) do
        {:ok, project_view(kind, v)}
      end
    end)
  end

  get "/capabilities" do
    run(conn, fn _p -> {:ok, Runtime.capabilities()} end)
  end

  get "/providers" do
    run(conn, fn _p -> {:ok, Runtime.providers()} end)
  end

  post "/registry" do
    run(conn, fn p ->
      with {:ok, opts} <- opts_for(p), do: {:ok, Runtime.registry(opts)}
    end)
  end

  post "/resolve" do
    run(conn, fn p ->
      with {:ok, src} <- source(p),
           {:ok, opts} <- opts_for(p) do
        if opts == [], do: Runtime.resolve(src), else: Runtime.resolve(src, opts)
      end
    end)
  end

  post "/explain" do
    run(conn, fn p ->
      with {:ok, src} <- source(p),
           {:ok, opts} <- opts_for(p) do
        if opts == [], do: Runtime.explain(src), else: Runtime.explain(src, opts)
      end
    end)
  end

  # ---- runs ----------------------------------------------------------------

  post "/run" do
    run(conn, fn p ->
      with {:ok, src} <- source(p),
           {:ok, opts} <- run_opts(p) do
        inputs = inputs(p)

        result =
          cond do
            opts == [] and not Map.has_key?(p, "inputs") -> Runtime.run(src)
            opts == [] -> Runtime.run(src, inputs)
            true -> Runtime.run(src, inputs, opts)
          end

        with {:ok, state} <- result do
          put_run(state.run_id, state)
          {:ok, view(state)}
        end
      end
    end)
  end

  post "/run/explain" do
    run(conn, fn p ->
      with {:ok, _handle, state} <- fetch(p),
           {:ok, e} <- Runtime.explain(state) do
        {:ok, explain_run_view(e)}
      end
    end)
  end

  post "/run/resume" do
    run(conn, fn p ->
      with {:ok, handle, state} <- fetch(p),
           {:ok, state} <- swap_registry(state, p),
           {:ok, kw} <- resume_opts(p),
           {:ok, new} <- if(kw == [], do: Runtime.resume(state), else: Runtime.resume(state, kw)) do
        put_run(handle, new)
        if Map.get(new, :run_id), do: put_run(new.run_id, new)
        {:ok, view(new)}
      end
    end)
  end

  post "/run/signal" do
    run(conn, fn p ->
      with {:ok, _handle, state} <- fetch(p),
           name when is_binary(name) <- Map.get(p, "name", {:error, %{reason: :name_required}}),
           result <- do_signal(state, name, Map.get(p, "payload"), p),
           {:ok, _} <- result do
        {:ok, %{delivered: true}}
      else
        {:error, _} = e -> e
        other -> {:error, %{reason: :name_required, name: other}}
      end
    end)
  end

  post "/run/cancel" do
    run(conn, fn p ->
      with {:ok, handle, state} <- fetch(p),
           {:ok, new} <-
             if(Map.has_key?(p, "lease_ms"),
               do: Runtime.cancel(state, lease_ms: p["lease_ms"]),
               else: Runtime.cancel(state)
             ) do
        put_run(handle, new)
        {:ok, view(new)}
      end
    end)
  end

  post "/run/observe" do
    run(conn, fn p ->
      with {:ok, state} <- observe_state(p),
           {:ok, outcome} <- outcome(p),
           {:ok, new} <- do_observe(state, outcome, p) do
        {:ok, view(new)}
      end
    end)
  end

  match _ do
    refuse(conn, 404, "route_not_found", "no such /ext05 route")
  end

  # ---- view (shared with parity courts) ------------------------------------

  @doc "JSON-safe summary of a run state (atom-keyed; pass through `State.encode/1`)."
  def view(%{} = s) do
    obs = Map.get(s, :observation) || %{}
    registry = Map.get(s, :registry)

    %{
      run_id: Map.get(s, :run_id),
      attempt: Map.get(s, :attempt),
      state: Map.get(obs, :state),
      transition: Map.get(obs, :transition),
      failed_task: Map.get(obs, :failed_task),
      sealed: Map.get(obs, :sealed),
      bindings: Map.new(Map.get(s, :bindings, %{}), fn {k, r} -> {k, Map.get(r, :provider)} end),
      outcome: outcome_view(Map.get(s, :outcome)),
      evidence_verified: evidence_ok?(s),
      subject_id: dig(s, [:subject, :id]),
      registry_generation: registry && registry.generation,
      sealed_providers: registry && registry.sealed |> Map.keys() |> Enum.sort(),
      durable: Map.has_key?(s, :store)
    }
  end

  @doc "Summary of `Runtime.explain/1` over a run state (stable across clocks)."
  def explain_run_view(e) do
    %{
      durable_status: dig(e, [:durable, :status]),
      waiting_on: dig(e, [:durable, :waiting_on]),
      checkpoint_count: length(dig(e, [:durable, :checkpoints]) || []),
      failure_sealed: dig(e, [:failure, :sealed])
    }
  end

  @doc "Wire value of a projection result (reactor structs reduce to step names)."
  def project_view(:reactor, r) do
    %{steps: r |> Map.get(:steps, []) |> Enum.map(&inspect(&1.name)) |> Enum.sort()}
  end

  def project_view(_kind, v), do: v

  defp dig(e, keys) do
    Enum.reduce(keys, e, fn k, acc -> if is_map(acc), do: Map.get(acc, k), else: nil end)
  end

  defp outcome_view({:ok, r}), do: %{kind: :ok, result: r}
  defp outcome_view({:error, _}), do: %{kind: :error}
  defp outcome_view({:halted, _}), do: %{kind: :halted}
  defp outcome_view(_), do: %{kind: :none}

  defp evidence_ok?(%{evidence: ev, subject: %{id: id}}), do: Evidence.verify(ev, id) == :ok
  defp evidence_ok?(_), do: false

  # ---- handlers' helpers ---------------------------------------------------

  defp do_project(p, src, kind) do
    if Map.has_key?(p, "providers") or Map.has_key?(p, "with_opts") do
      with {:ok, opts} <- project_opts(p, src, kind), do: Runtime.project(src, kind, opts)
    else
      Runtime.project(src, kind)
    end
  end

  defp project_opts(p, src, :reactor) do
    with {:ok, mods} <- providers(Map.get(p, "providers")),
         true <- is_list(mods) or {:error, %{reason: :providers_required}},
         {:ok, r} <- Runtime.resolve(src, providers: mods) do
      {:ok, [bindings: r.bindings]}
    end
  end

  defp project_opts(_p, _src, _kind), do: {:ok, []}

  defp do_signal(state, name, payload, p) do
    if Map.has_key?(p, "lease_ms"),
      do: Runtime.signal(state, name, payload, lease_ms: p["lease_ms"]),
      else: Runtime.signal(state, name, payload)
  end

  defp do_observe(state, outcome, p) do
    case Map.get(p, "failed_task") do
      nil ->
        Runtime.observe(state, outcome)

      t when is_binary(t) ->
        task =
          case Enum.find(state.model.tasks, &(Atom.to_string(&1.id) == t)) do
            %{id: id} -> id
            nil -> t
          end

        Runtime.observe(state, outcome, failed_task: task)

      other ->
        {:error, %{reason: :failed_task_must_be_string, failed_task: other}}
    end
  end

  # An observe scenario acts on a stored run (`handle`) or on a freshly planned+resolved
  # state built exactly as the in-tree runtime tests do.
  defp observe_state(%{"handle" => _} = p) do
    with {:ok, _h, state} <- fetch(p), do: {:ok, state}
  end

  defp observe_state(p) do
    with {:ok, src} <- source(p),
         {:ok, opts} <- opts_for(p),
         {:ok, r} <- Runtime.resolve(src, opts),
         {:ok, m} <- Runtime.model(src),
         {:ok, plan} <- Runtime.plan(m) do
      {:ok,
       %{
         model: m,
         subject: plan.subject,
         registry: r.registry,
         bindings: r.bindings,
         resolutions: r.resolutions,
         attempt: 1
       }}
    end
  end

  defp outcome(p) do
    case Map.get(p, "outcome") do
      "error_boom" -> {:ok, {:error, :boom}}
      "ok_result" -> {:ok, {:ok, %{verified: true, closed: :a, open: [:b]}}}
      other -> {:error, %{reason: :unknown_outcome, outcome: other}}
    end
  end

  defp swap_registry(state, p) do
    case Map.get(p, "swap_registry") do
      nil ->
        {:ok, state}

      names when is_list(names) ->
        with {:ok, mods} <- providers(names), do: {:ok, %{state | registry: Registry.new(mods)}}

      other ->
        {:error, %{reason: :swap_registry_must_be_list, value: other}}
    end
  end

  defp resume_opts(p) do
    with {:ok, kw} <- signal_opt([], Map.get(p, "signal")),
         {:ok, kw} <- ceiling_opt(kw, Map.get(p, "ceiling")) do
      {:ok,
       if(is_integer(p["lease_ms"]), do: Keyword.put(kw, :lease_ms, p["lease_ms"]), else: kw)}
    end
  end

  defp signal_opt(kw, nil), do: {:ok, kw}

  defp signal_opt(kw, %{"name" => n} = s) when is_binary(n),
    do: {:ok, Keyword.put(kw, :signal, {n, Map.get(s, "payload")})}

  defp signal_opt(_kw, other), do: {:error, %{reason: :bad_signal, signal: other}}

  defp ceiling_opt(kw, nil), do: {:ok, kw}

  defp ceiling_opt(kw, c) do
    case Map.fetch(@ceiling_atoms, c) do
      {:ok, atom} -> {:ok, Keyword.put(kw, :ceiling, atom)}
      :error -> {:error, %{reason: :unknown_ceiling, ceiling: c}}
    end
  end

  # ---- request decoding ----------------------------------------------------

  defp named("ultracode"), do: {:ok, Steps.workflow()}
  defp named("gated"), do: {:ok, gated()}
  defp named("bad_authority"), do: {:ok, bad_authority()}
  defp named(other), do: {:error, %{reason: :unknown_workflow_name, name: other}}

  defp source(p) do
    case Map.get(p, "source", "ultracode") do
      name when is_binary(name) ->
        named(name)

      %{"module" => m} when is_binary(m) ->
        try do
          {:ok, String.to_existing_atom(m)}
        rescue
          ArgumentError -> {:error, %{reason: :unknown_workflow, module: m}}
        end

      %{"model_of" => n} when is_binary(n) ->
        with {:ok, kw} <- named(n), do: Model.new(kw)

      %{"value" => v} ->
        {:ok, v}

      other ->
        {:error, %{reason: :unknown_workflow_source, source: other}}
    end
  end

  defp kind(p) do
    case Map.get(p, "kind") do
      k when is_binary(k) -> {:ok, Map.get(@kind_atoms, k, k)}
      other -> {:error, %{reason: :kind_required, kind: other}}
    end
  end

  defp provider("local"), do: {:ok, Steps.Local}
  defp provider("flaky"), do: {:ok, Steps.Flaky}
  defp provider("durable_gate"), do: {:ok, DurableGate}
  defp provider(other), do: {:error, %{reason: :unknown_provider, provider: other}}

  defp providers(nil), do: {:ok, nil}

  defp providers(names) when is_list(names) do
    Enum.reduce_while(names, {:ok, []}, fn n, {:ok, acc} ->
      case provider(n) do
        {:ok, mod} -> {:cont, {:ok, acc ++ [mod]}}
        error -> {:halt, error}
      end
    end)
  end

  defp providers(other), do: {:error, %{reason: :providers_must_be_list, providers: other}}

  # resolve/registry/explain options: providers, ceiling, registry_of
  defp opts_for(p) do
    with {:ok, mods} <- providers(Map.get(p, "providers")),
         {:ok, reg_mods} <- providers(Map.get(p, "registry_of")),
         {:ok, kw} <- ceiling_opt([], Map.get(p, "ceiling")) do
      kw = if mods, do: Keyword.put(kw, :providers, mods), else: kw
      kw = if reg_mods, do: Keyword.put(kw, :registry, Registry.new(reg_mods)), else: kw
      {:ok, kw}
    end
  end

  defp run_opts(p) do
    with {:ok, kw} <- opts_for(Map.drop(p, ["registry_of"])) do
      kw = if is_binary(p["run_id"]), do: Keyword.put(kw, :run_id, p["run_id"]), else: kw
      kw = if p["durable"] == true, do: Keyword.put(kw, :store, store()), else: kw
      {:ok, kw}
    end
  end

  defp inputs(p) do
    case Map.get(p, "inputs") do
      %{"frontier" => list} = m when is_list(list) ->
        m |> Map.delete("frontier") |> atomize_keys() |> Map.put(:frontier, frontier(list))

      %{} = m ->
        atomize_keys(m)

      _ ->
        %{}
    end
  end

  defp atomize_keys(m), do: Map.new(m, fn {k, v} -> {to_existing_key(k), v} end)

  defp to_existing_key(k) when is_atom(k), do: k

  defp to_existing_key(k) when is_binary(k) do
    String.to_existing_atom(k)
  rescue
    ArgumentError -> k
  end

  defp frontier(list) do
    Enum.map(list, fn %{} = i ->
      status = to_string(i["status"] || "open")

      %{
        id: String.to_existing_atom(to_string(i["id"])),
        status: Map.fetch!(@frontier_status_atoms, status),
        deps: Enum.map(i["deps"] || [], &String.to_existing_atom(to_string(&1)))
      }
    end)
  end

  # ---- world ---------------------------------------------------------------

  defp world do
    case Process.whereis(@world) do
      nil ->
        case Agent.start(&init_world/0, name: @world) do
          {:ok, pid} -> pid
          {:error, {:already_started, pid}} -> pid
        end

      pid ->
        pid
    end
  end

  defp init_world do
    {:ok, store} = Ets.start_link()
    %{store: store, runs: %{}}
  end

  defp store, do: Agent.get(world(), & &1.store)

  defp put_run(id, state), do: Agent.update(world(), &put_in(&1, [:runs, id], state))

  defp fetch(p) do
    case Map.get(p, "handle") do
      h when is_binary(h) ->
        case Agent.get(world(), &Map.fetch(&1.runs, h)) do
          {:ok, state} -> {:ok, h, state}
          :error -> {:error, %{reason: :unknown_handle, handle: h}}
        end

      other ->
        {:error, %{reason: :handle_required, handle: other}}
    end
  end

  # ---- plumbing ------------------------------------------------------------

  defp run(conn, fun) do
    params =
      case conn.body_params do
        %{} = m when not is_struct(m) -> Map.merge(ensure_map(conn.query_params), m)
        _ -> ensure_map(conn.query_params)
      end

    try do
      case fun.(params) do
        {:ok, value} -> json(conn, 200, %{ok: true, result: State.encode(value)})
        {:error, err} -> refuse_term(conn, err)
        other -> refuse(conn, 422, "unexpected_result", inspect(other))
      end
    rescue
      e -> refuse(conn, 422, "exception", Exception.message(e))
    catch
      kind, value -> refuse(conn, 422, "#{kind}", inspect(value))
    end
  end

  defp ensure_map(%{} = m) when not is_struct(m), do: m
  defp ensure_map(_), do: %{}

  defp refuse_term(conn, %{reason: reason} = err) do
    json(conn, 422, %{
      refused: true,
      broken_term: State.encode(reason),
      reason: inspect(reason),
      detail: State.encode(err)
    })
  end

  defp refuse_term(conn, err) do
    json(conn, 422, %{
      refused: true,
      broken_term: "error",
      reason: inspect(err),
      detail: State.encode(err)
    })
  end

  defp refuse(conn, status, term, reason),
    do: json(conn, status, %{refused: true, broken_term: term, reason: reason})

  defp json(conn, status, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, Jason.encode!(body))
  end
end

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

  @task_key_map %{
    "id" => :id,
    "capability" => :capability,
    "depends_on" => :depends_on,
    "after" => :after,
    "outcomes" => :outcomes,
    "terminal_outcomes" => :terminal_outcomes,
    "properties" => :properties,
    "evidence" => :evidence,
    "authority" => :authority,
    "compensation" => :compensation
  }
  @method_key_map %{
    "id" => :id,
    "task" => :task,
    "subtasks" => :subtasks,
    "precondition" => :precondition
  }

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
    case Map.keys(t) -- Map.keys(@task_key_map) do
      [] -> {:ok, Map.new(t, fn {k, v} -> {Map.fetch!(@task_key_map, k), dec_task_val(k, v)} end)}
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
    case Map.keys(m) -- Map.keys(@method_key_map) do
      [] ->
        {:ok, Map.new(m, fn {k, v} -> {Map.fetch!(@method_key_map, k), dec_method_val(k, v)} end)}

      extra ->
        {:error, %{reason: :unknown_method_fields, fields: Enum.sort(extra)}}
    end
  end

  defp dec_method(other), do: {:error, %{reason: :invalid_method, value: other}}

  defp dec_method_val(k, v) when k in ["id", "task"], do: dec_id(v)
  defp dec_method_val("subtasks", v), do: dec_ids(v)
  defp dec_method_val(_k, v), do: v

  defp dec_id(v) when is_binary(v), do: String.to_existing_atom(v)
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

  defp dec_state(v) when is_binary(v), do: String.to_existing_atom(v)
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
