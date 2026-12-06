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
  @ceilings ~w(none observe select plan construct do)
  @kinds ~w(pplan hddl fond reactor)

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
      nil -> Runtime.observe(state, outcome)
      t when is_binary(t) -> Runtime.observe(state, outcome, failed_task: String.to_atom(t))
      other -> {:error, %{reason: :failed_task_must_be_string, failed_task: other}}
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

  defp ceiling_opt(kw, c) when c in @ceilings,
    do: {:ok, Keyword.put(kw, :ceiling, String.to_atom(c))}

  defp ceiling_opt(_kw, c), do: {:error, %{reason: :unknown_ceiling, ceiling: c}}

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
        {:ok, String.to_atom(m)}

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
      k when k in @kinds -> {:ok, String.to_atom(k)}
      k when is_binary(k) -> {:ok, k}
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

  defp atomize_keys(m), do: Map.new(m, fn {k, v} -> {String.to_atom(k), v} end)

  defp frontier(list) do
    Enum.map(list, fn %{} = i ->
      %{
        id: String.to_atom(to_string(i["id"])),
        status: String.to_atom(to_string(i["status"] || "open")),
        deps: Enum.map(i["deps"] || [], &String.to_atom(to_string(&1)))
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
