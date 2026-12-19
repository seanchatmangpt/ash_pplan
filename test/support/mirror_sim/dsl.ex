defmodule AshPPlan.MirrorSim.Dsl.Step do
  @moduledoc false
  # Hand-written real Reactor.Step used as the handler for every compiled step.
  use Reactor.Step

  @impl true
  def run(arguments, _context, _options), do: {:ok, arguments}
end

defmodule AshPPlan.MirrorSim.Dsl.FixtureWorkflow do
  @moduledoc false
  use AshPPlan.Workflow

  workflow do
    goal "verified"
    task :observe, capability: "File.Read", outcomes: [:ok]
    task :verify, capability: "Verification.Run", after: [:observe]
  end
end

defmodule AshPPlan.MirrorSim.Dsl.FixturePPlan do
  @moduledoc false
  use AshPPlan.Dsl

  pplan do
    goal "ship"
    task :observe, capability: "File.Read"
  end
end

defmodule AshPPlan.MirrorSim.Dsl.NotAWorkflow do
  @moduledoc false
end

defmodule AshPPlan.MirrorSim.Dsl do
  @moduledoc """
  Mirror-sim area `dsl`: compile plans from JSON descriptors, resolve workflow
  models, and expose workflow explain/method/task/authority/subject/capability_catalog.

  Mounted at `/dsl/*`. Every route drives the real `AshPPlan.Compiler` /
  `AshPPlan.Workflow*` modules; refusals are HTTP 422
  `{"refused":true,"broken_term":...,"reason":...,"details":...}`.
  """
  use Plug.Router

  alias AshPPlan.Catalog.Plan
  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error
  alias AshPPlan.MirrorSim.Dsl.Step
  alias AshPPlan.Workflow
  alias AshPPlan.Workflow.{Authority, CapabilityCatalog, Explain, Model, Subject}

  plug(:match)

  plug(Plug.Parsers,
    parsers: [:json],
    pass: ["*/*"],
    json_decoder: Jason
  )

  plug(:dispatch)

  @task_keys ~w(id capability after depends_on outcomes terminal_outcomes properties evidence authority compensation)
  @method_keys ~w(id task subtasks precondition)
  @model_keys ~w(name goal version tasks methods)
  @step_keys ~w(iri predecessors inputs outputs)
  @authorities ~w(none observe select plan construct do)
  @kinds ~w(pplan hddl fond reactor)

  @fixture_modules %{
    "workflow" => AshPPlan.MirrorSim.Dsl.FixtureWorkflow,
    "pplan" => AshPPlan.MirrorSim.Dsl.FixturePPlan
  }

  @doc "Surface inventory for the router/coverage compiler."
  def surfaces do
    [
      %{module: Compiler, fun: :compile, arity: 2, route: "/dsl/compile_iri"},
      %{module: Compiler, fun: :compile_spec, arity: 2, route: "/dsl/compile_spec"},
      %{module: Workflow, fun: :model, arity: 1, route: "/dsl/workflow_model"},
      %{module: Model, fun: :new, arity: 1, route: "/dsl/model"},
      %{module: Model, fun: :validate, arity: 1, route: "/dsl/model"},
      %{module: Model, fun: :task, arity: 1, route: "/dsl/task"},
      %{module: Model, fun: :method, arity: 1, route: "/dsl/method"},
      %{module: Explain, fun: :workflow, arity: 2, route: "/dsl/explain"},
      %{module: Authority, fun: :admit, arity: 1, route: "/dsl/authority"},
      %{module: Subject, fun: :bind, arity: 1, route: "/dsl/subject"},
      %{module: Subject, fun: :verify_projection, arity: 3, route: "/dsl/verify_projection"},
      %{module: CapabilityCatalog, fun: :all, arity: 0, route: "/dsl/capability_catalog"},
      %{module: CapabilityCatalog, fun: :ids, arity: 0, route: "/dsl/capability_catalog"}
    ]
  end

  # -- routes ---------------------------------------------------------------

  post "/model" do
    guarded(conn, fn ->
      with {:ok, model} <- Model.new(decode_model(conn.body_params["model"])),
           :ok <- Model.validate(model) do
        {:ok, %{model: model}}
      end
    end)
  end

  post "/workflow_model" do
    guarded(conn, fn ->
      with {:ok, model} <- Workflow.model(fixture_module(conn.body_params["module"])) do
        {:ok, %{model: model}}
      end
    end)
  end

  post "/task" do
    guarded(conn, fn -> {:ok, %{task: Model.task(decode_task(conn.body_params["task"]))}} end)
  end

  post "/method" do
    guarded(conn, fn ->
      {:ok, %{method: Model.method(decode_method(conn.body_params["method"]))}}
    end)
  end

  post "/explain" do
    guarded(conn, fn ->
      with {:ok, model} <- Model.new(decode_model(conn.body_params["model"])) do
        {:ok, %{explain: Explain.workflow(model)}}
      end
    end)
  end

  post "/subject" do
    guarded(conn, fn ->
      with {:ok, model} <- Model.new(decode_model(conn.body_params["model"])) do
        {:ok, %{subject: Subject.bind(model)}}
      end
    end)
  end

  post "/authority" do
    guarded(conn, fn ->
      result =
        case conn.body_params do
          %{"model" => descriptor} ->
            with {:ok, model} <- Model.new(decode_model(descriptor)),
                 {:ok, ceiling} <- Authority.admit(model) do
              {:ok, %{ceiling: ceiling, granted: Authority.granted(model)}}
            end

          %{"authority" => authority} ->
            with {:ok, ceiling} <- Authority.admit(decode_authority(authority)) do
              {:ok, %{ceiling: ceiling}}
            end

          _ ->
            {:error, %{reason: :missing_authority_input}}
        end

      result
    end)
  end

  post "/verify_projection" do
    guarded(conn, fn ->
      params = conn.body_params
      kind = decode_kind(params["kind"])

      with {:ok, model} <- Model.new(decode_model(params["model"])),
           :ok <- Subject.verify_projection(model, kind, decode_projection(params["projection"])) do
        {:ok, %{verified: true}}
      end
    end)
  end

  get "/capability_catalog" do
    respond(conn, 200, %{
      ok: true,
      capabilities: CapabilityCatalog.all(),
      ids: CapabilityCatalog.ids()
    })
  end

  post "/compile_spec" do
    guarded(conn, fn ->
      params = conn.body_params
      spec = decode_spec(params)
      handlers = handlers_for(spec, List.wrap(params["omit_handlers"]))

      with {:ok, reactor} <- Compiler.compile_spec(spec, handlers) do
        {:ok, %{compiled: summarize_reactor(reactor)}}
      end
    end)
  end

  post "/compile_iri" do
    guarded(conn, fn ->
      iri = conn.body_params["plan_iri"]

      handlers =
        case is_binary(iri) && Plan.fetch(iri) do
          %{steps: _} = plan -> handlers_for(plan, [])
          _ -> %{}
        end

      with {:ok, reactor} <- Compiler.compile(iri, handlers) do
        {:ok, %{compiled: summarize_reactor(reactor)}}
      end
    end)
  end

  match _ do
    respond(conn, 404, %{refused: true, broken_term: "unknown_route", reason: "unknown_route"})
  end

  # -- shared helpers (public so courts can compute the direct-call side) -------

  @doc "Handlers map for a plan spec: the real step module for every step iri not omitted."
  def handlers_for(%{steps: steps}, omit) when is_list(steps) do
    steps
    |> Enum.flat_map(fn
      %{iri: iri} when is_binary(iri) -> if iri in omit, do: [], else: [{iri, Step}]
      _ -> []
    end)
    |> Map.new()
  end

  def handlers_for(_spec, _omit), do: %{}

  @doc "JSON-stable summary of a compiled Reactor."
  def summarize_reactor(reactor) do
    %{
      id: reactor.id,
      steps: Enum.map(reactor.steps, & &1.name),
      return: reactor.return,
      inputs: reactor.inputs
    }
  end

  @doc "Decode a JSON model descriptor into the attrs map `Model.new/1` takes."
  def decode_model(%{} = descriptor) do
    descriptor
    |> atomize(@model_keys)
    |> Map.update(:tasks, [], &decode_list(&1, :task))
    |> then(fn attrs ->
      case descriptor do
        %{"methods" => methods} -> Map.put(attrs, :methods, decode_list(methods, :method))
        _ -> attrs
      end
    end)
  end

  def decode_model(other), do: other

  def decode_task(%{} = task) do
    task |> atomize(@task_keys) |> decode_authority_field()
  end

  def decode_task(other), do: other

  def decode_method(%{} = method), do: atomize(method, @method_keys)
  def decode_method(other), do: other

  def decode_spec(%{} = params) do
    steps =
      case params["steps"] do
        steps when is_list(steps) -> Enum.map(steps, &decode_step/1)
        other -> other
      end

    %{iri: params["iri"], steps: steps}
  end

  def decode_step(%{} = step), do: atomize(step, @step_keys)
  def decode_step(other), do: other

  def decode_authority(value) when is_binary(value) and value in @authorities,
    do: String.to_existing_atom(value)

  def decode_authority(value), do: value

  def decode_kind(value) when is_binary(value) and value in @kinds,
    do: String.to_existing_atom(value)

  def decode_kind(value), do: value

  def decode_projection(%{"steps" => steps}) when is_list(steps) do
    %{steps: Enum.map(steps, &decode_step/1)}
  end

  def decode_projection(%{"ids" => ids}) when is_list(ids), do: ids
  def decode_projection(other), do: other

  def fixture_module(name) when is_binary(name),
    do: Map.get(@fixture_modules, name, AshPPlan.MirrorSim.Dsl.NotAWorkflow)

  def fixture_module(_), do: AshPPlan.MirrorSim.Dsl.NotAWorkflow

  @doc "Normalize any term into a Jason-encodable structure with string keys."
  def jsonable(%_{} = struct), do: struct |> Map.from_struct() |> jsonable()

  def jsonable(%{} = map), do: Map.new(map, fn {k, v} -> {key(k), jsonable(v)} end)
  def jsonable(list) when is_list(list), do: Enum.map(list, &jsonable/1)
  def jsonable(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> jsonable()
  def jsonable(value) when is_nil(value) or is_boolean(value), do: value
  def jsonable(value) when is_atom(value), do: Atom.to_string(value)
  def jsonable(value) when is_number(value), do: value

  def jsonable(value) when is_binary(value) do
    if String.valid?(value), do: value, else: inspect(value)
  end

  def jsonable(other), do: inspect(other)

  defp key(k) when is_binary(k), do: if(String.valid?(k), do: k, else: inspect(k))
  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k), do: inspect(k)

  # -- internals --------------------------------------------------------------

  defp decode_list(list, :task) when is_list(list), do: Enum.map(list, &decode_task/1)
  defp decode_list(list, :method) when is_list(list), do: Enum.map(list, &decode_method/1)
  defp decode_list(other, _), do: other

  defp decode_authority_field(%{authority: a} = task),
    do: %{task | authority: decode_authority(a)}

  defp decode_authority_field(task), do: task

  # Whitelisted keys become atoms (never String.to_atom on input); the rest stay
  # string-keyed so the real module refuses them with its own typed error.
  defp atomize(map, keys) do
    Map.new(map, fn
      {k, v} when is_binary(k) ->
        if k in keys, do: {String.to_existing_atom(k), v}, else: {k, v}

      other ->
        other
    end)
  end

  defp guarded(conn, fun) do
    case fun.() do
      {:ok, body} ->
        respond(conn, 200, Map.put(body, :ok, true))

      :ok ->
        respond(conn, 200, %{ok: true})

      {:error, %Error{reason: reason, details: details}} ->
        refuse(conn, reason, details)

      {:error, %{reason: reason} = detail} ->
        refuse(conn, reason, detail)

      {:error, reason} ->
        refuse(conn, :error, %{error: reason})
    end
  rescue
    e in [ArgumentError, KeyError, BadMapError, FunctionClauseError, MatchError] ->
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
    |> send_resp(status, Jason.encode!(jsonable(body)))
  end
end

defmodule AshPPlan.MirrorSim.Durable.Host do
  @moduledoc """
  Owns the real collaborators behind the mirror-sim durable routes: one `Store.Ets`, one
  `AshPPlan.Test.Effects` counter and one `LeaseMonitor`, plus the lease-holder processes the
  wire can spawn and kill. Started lazily (unlinked from the request process) and stopped by
  `reset/0`; `terminate/2` stops every child synchronously so names are free on return.
  """
  use GenServer

  @store :mirror_sim_durable_store
  @fx :mirror_sim_durable_effects
  @lease :mirror_sim_durable_lease

  def store, do: @store
  def fx, do: @fx
  def lease, do: @lease

  @spec ensure() :: :ok
  def ensure do
    case GenServer.start(__MODULE__, [], name: __MODULE__) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end
  end

  @spec reset() :: :ok
  def reset do
    if Process.whereis(__MODULE__), do: GenServer.stop(__MODULE__)
    ensure()
  end

  @spec new_holder() :: String.t()
  def new_holder, do: GenServer.call(__MODULE__, :new_holder)

  @spec holder(String.t()) :: pid() | nil
  def holder(name), do: GenServer.call(__MODULE__, {:holder, name})

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    {:ok, store} = AshPPlan.Reactor.Durable.Store.Ets.start_link(name: @store)
    {:ok, fx} = AshPPlan.Test.Effects.start_link(name: @fx)
    {:ok, lease} = AshPPlan.Reactor.Durable.LeaseMonitor.start_link(name: @lease)
    {:ok, %{store: store, fx: fx, lease: lease, holders: %{}, n: 0}}
  end

  @impl true
  def handle_call(:new_holder, _from, s) do
    n = s.n + 1
    name = "h#{n}"
    pid = spawn(fn -> receive(do: (:stop -> :ok)) end)
    {:reply, name, %{s | n: n, holders: Map.put(s.holders, name, pid)}}
  end

  def handle_call({:holder, name}, _from, s), do: {:reply, Map.get(s.holders, name), s}

  @impl true
  def handle_info(_msg, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s) do
    Enum.each(s.holders, fn {_, pid} -> Process.exit(pid, :kill) end)
    if Process.alive?(s.lease), do: GenServer.stop(s.lease)
    if Process.alive?(s.fx), do: Agent.stop(s.fx)
    if Process.alive?(s.store), do: GenServer.stop(s.store)
    :ok
  end
end

defmodule AshPPlan.MirrorSim.Durable do
  @moduledoc """
  Mirror-sim routes for `AshPPlan.Reactor.Durable.*`, mounted at `/durable/*` (paths here are
  relative to the mount). Every route drives the real `Engine`, `Store.Ets`, `Unwind`,
  `Counterfactual`, `LedgerOCEL`, `LeaseMonitor`, `Portable`, `Verifier` and the test `Clock`.
  Runs use `AshPPlan.Test.DurableFx` (the test adapter must be installed by the caller via
  `DurableFx.install_adapter!/0`). Typed refusals are HTTP 422
  `{"refused":true,"broken_term":...,"reason":...}`; no route answers 500 on bad input.
  """
  use Plug.Router

  alias AshPPlan.Reactor.Durable.{
    Clock,
    Counterfactual,
    Engine,
    LeaseMonitor,
    LedgerOCEL,
    Portable,
    Run,
    Unwind,
    Verifier
  }

  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.MirrorSim.Durable.Host
  alias AshPPlan.Test.{DurableFx, Effects}

  plug(:parse_body)
  plug(:match)
  plug(:dispatch)

  @sm [store_module: Ets]

  @doc "Surfaces mirrored by this area."
  def surfaces do
    [
      {Engine, :start, 3, "/durable/runs"},
      {Engine, :fetch, 3, "/durable/runs/:id"},
      {Engine, :attempt, 3, "/durable/runs/:id/attempt"},
      {Engine, :signal, 5, "/durable/runs/:id/signal"},
      {Engine, :cancel, 3, "/durable/runs/:id/cancel"},
      {Engine, :wake, 3, "/durable/runs/:id/wake"},
      {Engine, :runnable?, 4, "/durable/runs/:id/runnable"},
      {Engine, :steps, 3, "/durable/runs/:id/steps"},
      {Ets, :claim, 5, "/durable/runs/:id/claim"},
      {Unwind, :run, 3, "/durable/runs/:id/unwind"},
      {Verifier, :verify, 1, "/durable/runs/:id/verify"},
      {LedgerOCEL, :export, 3, "/durable/runs/:id/ocel"},
      {LedgerOCEL, :digest, 3, "/durable/runs/:id/ocel"},
      {Counterfactual, :replay, 3, "/durable/runs/:id/counterfactual"},
      {Counterfactual, :ledger_digest, 3, "/durable/runs/:id/ledger_digest"},
      {Clock, :advance, 1, "/durable/clock/advance"},
      {LeaseMonitor, :claim, 3, "/durable/lease/claim"},
      {LeaseMonitor, :heartbeat, 3, "/durable/lease/heartbeat"},
      {LeaseMonitor, :release, 3, "/durable/lease/release"},
      {LeaseMonitor, :status, 2, "/durable/lease/status"},
      {Portable, :portable?, 1, "/durable/portable/check"},
      {Portable, :encode, 1, "/durable/portable/check"}
    ]
    |> Enum.map(fn {m, f, a, r} -> %{module: m, fun: f, arity: a, route: r} end)
  end

  # ---- body parsing ---------------------------------------------------------------------

  def parse_body(conn, _opts) do
    case Plug.Conn.read_body(conn) do
      {:ok, "", conn} ->
        Plug.Conn.assign(conn, :body, %{})

      {:ok, raw, conn} ->
        case Jason.decode(raw) do
          {:ok, %{} = map} -> Plug.Conn.assign(conn, :body, map)
          _ -> conn |> refuse("bad_json", "body is not a JSON object") |> Plug.Conn.halt()
        end

      _ ->
        conn |> refuse("bad_body", "unreadable body") |> Plug.Conn.halt()
    end
  end

  # ---- runs -----------------------------------------------------------------------------

  post "/runs" do
    safe(conn, fn ->
      case body(conn)["id"] do
        id when is_binary(id) and id != "" ->
          {:ok, rec} = Engine.start(Host.store(), DurableFx.attrs(id, effects: Host.fx()), @sm)
          reply(conn, 200, %{"run" => summary(rec)})

        other ->
          refuse(conn, "bad_id", other)
      end
    end)
  end

  get "/runs/:id" do
    safe(conn, fn ->
      case Engine.fetch(Host.store(), id(conn), @sm) do
        nil -> refuse(conn, "no_such_run", id(conn))
        rec -> reply(conn, 200, %{"run" => summary(rec)})
      end
    end)
  end

  post "/runs/:id/attempt" do
    safe(conn, fn ->
      b = body(conn)
      opts = @sm ++ attempt_opts(b)
      reply(conn, 200, outcome(Engine.attempt(Host.store(), id(conn), opts)))
    end)
  end

  post "/runs/:id/signal" do
    safe(conn, fn ->
      b = body(conn)
      name = b["name"] || DurableFx.signal_name()

      case Engine.signal(Host.store(), id(conn), name, b["payload"], @sm) do
        {:ok, _} -> reply(conn, 200, %{"delivered" => true})
        {:error, reason} -> refuse(conn, "signal_refused", reason)
      end
    end)
  end

  post "/runs/:id/cancel" do
    safe(conn, fn ->
      case Engine.cancel(Host.store(), id(conn), @sm) do
        {:ok, rec} -> reply(conn, 200, %{"run" => summary(rec)})
        {:error, reason} -> refuse(conn, "cancel_refused", reason)
      end
    end)
  end

  post "/runs/:id/wake" do
    safe(conn, fn ->
      reply(conn, 200, outcome(Engine.wake(Host.store(), id(conn), @sm)))
    end)
  end

  get "/runs/:id/runnable" do
    safe(conn, fn ->
      case Engine.fetch(Host.store(), id(conn), @sm) do
        nil ->
          refuse(conn, "no_such_run", id(conn))

        rec ->
          now = Clock.now()

          reply(conn, 200, %{
            "runnable" => Engine.runnable?(Host.store(), rec, now, @sm),
            "in_runnable_set" => id(conn) in Engine.runnable(Host.store(), now, @sm)
          })
      end
    end)
  end

  get "/runs/:id/steps" do
    safe(conn, fn ->
      steps = Engine.steps(Host.store(), id(conn), @sm)
      reply(conn, 200, %{"steps" => Enum.map(steps, & &1.label)})
    end)
  end

  post "/runs/:id/claim" do
    safe(conn, fn ->
      b = body(conn)
      claimer = b["claimer"] || "wire-claimer"
      lease = b["lease_ms"] || Engine.lease_ms()

      case Ets.claim(Host.store(), id(conn), claimer, lease, Clock.now()) do
        {:ok, rec} -> reply(conn, 200, %{"claimed" => true, "run" => summary(rec)})
        :taken -> refuse(conn, "claim_taken", id(conn))
      end
    end)
  end

  post "/runs/:id/unwind" do
    safe(conn, fn ->
      case Unwind.run(Host.store(), id(conn), @sm) do
        {:ok, unresolved} -> reply(conn, 200, %{"unresolved" => enc(unresolved)})
        {:error, errors} -> refuse(conn, "unwind_failed", errors)
      end
    end)
  end

  get "/runs/:id/verify" do
    safe(conn, fn ->
      with %{} = rec <- Engine.fetch(Host.store(), id(conn), @sm),
           {:ok, reactor} <- Run.reactor_for(rec) do
        case Verifier.verify(reactor) do
          :ok -> reply(conn, 200, %{"verified" => true})
          {:error, detail} -> refuse(conn, "verifier_refused", detail)
        end
      else
        nil -> refuse(conn, "no_such_run", id(conn))
        {:error, reason} -> refuse(conn, "reactor_unbuildable", reason)
      end
    end)
  end

  get "/runs/:id/ocel" do
    safe(conn, fn ->
      with {:ok, json} <- LedgerOCEL.export(Host.store(), id(conn), @sm),
           {:ok, digest} <- LedgerOCEL.digest(Host.store(), id(conn), @sm) do
        reply(conn, 200, %{"digest" => digest, "bytes" => byte_size(json), "ocel" => json})
      else
        {:error, detail} -> refuse(conn, "ocel_refused", detail)
      end
    end)
  end

  get "/runs/:id/ledger_digest" do
    safe(conn, fn ->
      digest = Counterfactual.ledger_digest(Host.store(), id(conn), @sm)
      reply(conn, 200, %{"digest" => Base.encode16(digest, case: :lower)})
    end)
  end

  post "/runs/:id/counterfactual" do
    safe(conn, fn ->
      with {:ok, change} <- decode_change(body(conn)["change"] || %{}) do
        case Counterfactual.replay(Host.store(), id(conn), @sm ++ [change: change]) do
          {:ok, r} -> reply(conn, 200, %{"replay" => replay_summary(r)})
          {:error, %{reason: reason} = detail} -> refuse(conn, to_string(reason), detail)
        end
      else
        {:error, detail} -> refuse(conn, "invalid_change", detail)
      end
    end)
  end

  # ---- clock / effects ------------------------------------------------------------------

  post "/clock/advance" do
    safe(conn, fn ->
      case body(conn)["ms"] do
        ms when is_integer(ms) and ms >= 0 ->
          now = Clock.advance(ms)
          reply(conn, 200, %{"now" => DateTime.to_iso8601(now)})

        other ->
          refuse(conn, "bad_ms", other)
      end
    end)
  end

  get "/effects" do
    safe(conn, fn -> reply(conn, 200, %{"counts" => enc(Effects.all(Host.fx()))}) end)
  end

  post "/effects/fail_after" do
    safe(conn, fn ->
      b = body(conn)

      case {b["effect"], b["n"]} do
        {e, n} when e in ["admit", "authorize", "commit"] and is_integer(n) and n >= 0 ->
          :ok = Effects.fail_after(Host.fx(), String.to_existing_atom(e), n)
          reply(conn, 200, %{"armed" => true})

        other ->
          refuse(conn, "bad_effect", other)
      end
    end)
  end

  # ---- lease monitor --------------------------------------------------------------------

  post "/lease/holders" do
    safe(conn, fn -> reply(conn, 200, %{"holder" => Host.new_holder()}) end)
  end

  post "/lease/claim" do
    lease_call(conn, fn run, pid -> LeaseMonitor.claim(Host.lease(), run, pid) end)
  end

  post "/lease/heartbeat" do
    lease_call(conn, fn run, pid -> LeaseMonitor.heartbeat(Host.lease(), run, pid) end)
  end

  post "/lease/release" do
    lease_call(conn, fn run, pid -> LeaseMonitor.release(Host.lease(), run, pid) end)
  end

  post "/lease/kill" do
    safe(conn, fn ->
      case Host.holder(to_string(body(conn)["holder"])) do
        nil ->
          refuse(conn, "no_such_holder", body(conn)["holder"])

        pid ->
          Process.exit(pid, :kill)
          reply(conn, 200, %{"killed" => true})
      end
    end)
  end

  get "/lease/status" do
    safe(conn, fn ->
      conn = Plug.Conn.fetch_query_params(conn)

      case LeaseMonitor.status(Host.lease(), conn.query_params["run_id"] || "") do
        :vacant -> reply(conn, 200, %{"status" => "vacant"})
        {:held, _pid, epoch} -> reply(conn, 200, %{"status" => "held", "epoch" => epoch})
      end
    end)
  end

  # ---- portable -------------------------------------------------------------------------

  post "/portable/check" do
    safe(conn, fn ->
      b = body(conn)

      term =
        case b["probe"] do
          "pid" -> %{runtime: self()}
          "fun" -> %{runtime: fn -> :ok end}
          _ -> b["term"]
        end

      case Portable.encode(term) do
        {:ok, blob} ->
          {:ok, back} = Portable.decode(blob)

          reply(conn, 200, %{
            "portable" => Portable.portable?(term),
            "bytes" => byte_size(blob),
            "roundtrip" => back == term
          })

        {:error, reason} ->
          refuse(conn, to_string(reason), %{"portable" => Portable.portable?(term)})
      end
    end)
  end

  match _ do
    refuse(conn, "unknown_route", conn.request_path, 404)
  end

  # ---- helpers --------------------------------------------------------------------------

  defp lease_call(conn, fun) do
    safe(conn, fn ->
      b = body(conn)

      case Host.holder(to_string(b["holder"])) do
        nil ->
          refuse(conn, "no_such_holder", b["holder"])

        pid ->
          case fun.(to_string(b["run_id"]), pid) do
            {:ok, epoch} -> reply(conn, 200, %{"ok" => true, "epoch" => epoch})
            :ok -> reply(conn, 200, %{"ok" => true})
            {:error, reason} -> refuse(conn, lease_term(reason), reason)
          end
      end
    end)
  end

  defp lease_term({:claimed, _, _}), do: "claimed"
  defp lease_term(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp lease_term(_), do: "lease_refused"

  defp id(conn), do: conn.path_params["id"]

  defp body(conn) do
    case conn.assigns[:body] do
      %{} = m -> m
      _ -> %{}
    end
  end

  defp attempt_opts(b) do
    []
    |> maybe(:claimer, b["claimer"])
    |> maybe(:lease_ms, b["lease_ms"])
  end

  defp maybe(opts, _k, nil), do: opts
  defp maybe(opts, k, v), do: Keyword.put(opts, k, v)

  defp decode_change(change) when is_map(change) do
    Enum.reduce_while(change, {:ok, %{}}, fn
      {"outputs", outs}, {:ok, acc} when is_map(outs) ->
        case atom_keys(outs) do
          {:ok, m} -> {:cont, {:ok, Map.put(acc, :outputs, m)}}
          {:error, _} = e -> {:halt, e}
        end

      {k, _}, _ ->
        {:halt, {:error, {:unsupported_change, k}}}
    end)
  end

  defp decode_change(other), do: {:error, {:bad_change, enc(other)}}

  defp atom_keys(map) do
    {:ok, Map.new(map, fn {k, v} -> {String.to_existing_atom(k), v} end)}
  rescue
    ArgumentError -> {:error, {:unknown_task, Map.keys(map)}}
  end

  defp replay_summary(r) do
    d = r.diff

    %{
      "empty" => d.empty?,
      "tasks_reexecuted" => enc(d.tasks_reexecuted),
      "outcome" => enc(d.outcome),
      "standing" => enc(d.standing),
      "result_changed" => d.result.changed?,
      "events" => %{
        "added" => enc(d.events.added),
        "removed" => enc(d.events.removed),
        "changed" => length(d.events.changed)
      },
      "untouched" => r.untouched?,
      "original_status" => enc(r.original.status),
      "counterfactual_status" => enc(r.counterfactual.status)
    }
  end

  defp summary(rec) do
    %{
      "id" => Map.get(rec, :id),
      "status" => enc(Map.get(rec, :status)),
      "result" => enc(Map.get(rec, :result)),
      "error" => enc(Map.get(rec, :error)),
      "claimed_by" => enc(Map.get(rec, :claimed_by)),
      "lease_until" => enc(Map.get(rec, :lease_until))
    }
  end

  defp outcome(o) when is_atom(o), do: %{"outcome" => Atom.to_string(o)}

  defp outcome({tag, detail}) when is_atom(tag),
    do: %{"outcome" => Atom.to_string(tag), "detail" => enc(detail)}

  defp outcome(other), do: %{"outcome" => "unknown", "detail" => enc(other)}

  @doc false
  def enc(nil), do: nil
  def enc(v) when is_boolean(v) or is_number(v), do: v
  def enc(v) when is_atom(v), do: Atom.to_string(v)
  def enc(v) when is_binary(v), do: if(String.valid?(v), do: v, else: inspect(v))
  def enc(%DateTime{} = v), do: DateTime.to_iso8601(v)
  def enc(%_{} = v), do: inspect(v, limit: 50)
  def enc(v) when is_list(v), do: Enum.map(v, &enc/1)
  def enc(v) when is_tuple(v), do: v |> Tuple.to_list() |> Enum.map(&enc/1)
  def enc(v) when is_map(v), do: Map.new(v, fn {k, x} -> {key(k), enc(x)} end)
  def enc(v), do: inspect(v, limit: 50)

  defp key(k) when is_binary(k), do: k
  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k), do: inspect(k)

  defp safe(conn, fun) do
    Host.ensure()
    fun.()
  rescue
    e -> refuse(conn, "exception", Exception.message(e))
  catch
    :exit, reason -> refuse(conn, "exit", inspect(reason))
  end

  defp reply(conn, status, map) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, Jason.encode!(map))
  end

  defp refuse(conn, term, reason, status \\ 422) do
    reply(conn, status, %{
      "refused" => true,
      "broken_term" => to_string(term),
      "reason" => enc(reason)
    })
  end
end

defmodule AshPPlan.MirrorSim.Ext01 do
  @moduledoc """
  Mirror-sim ext lane 01, mounted at `/ext01/*`: `AshPPlan.Reactor.Durable.Run`,
  `.Status` and `.Key` (KD-28, KD-35, KD-36).

  `Key` and `Status` routes are pure and take JSON terms. `Run` routes are named scenarios: each
  builds a private real `Store.Ets` + `AshPPlan.Test.Effects` counter + a started
  `AshPPlan.Test.DurableFx` run server-side (the caller must have installed the `:durable_fx`
  adapter), executes the real function, and tears the collaborators down before replying.
  Typed refusals are HTTP 422 `{"refused":true,"broken_term":...,"reason":...}`.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Durable, as: DurableArea
  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.Reactor.Durable.{Engine, Key, Run, Status}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  plug(:match)
  plug(:dispatch)

  @sm [store_module: Ets]

  @doc "Surfaces mirrored by this area."
  def surfaces do
    [
      {Key, :child_id, 2, "/ext01/key/child_id"},
      {Key, :for_name, 1, "/ext01/key/for_name"},
      {Key, :intent_id, 2, "/ext01/key/intent_id"},
      {Key, :intent_label_prefix, 0, "/ext01/key/intent_label_prefix"},
      {Key, :intent_row?, 1, "/ext01/key/intent_row"},
      {Key, :label, 1, "/ext01/key/label"},
      {Status, :all, 0, "/ext01/status/all"},
      {Status, :can?, 2, "/ext01/status/can"},
      {Status, :cancellable?, 1, "/ext01/status/cancellable"},
      {Status, :parked?, 1, "/ext01/status/parked"},
      {Status, :rolling_back?, 1, "/ext01/status/rolling_back"},
      {Status, :terminal?, 1, "/ext01/status/terminal"},
      {Run, :store_module, 0, "/ext01/run/store_module"},
      {Run, :store_module, 1, "/ext01/run/store_module"},
      {Run, :reactor_for, 1, "/ext01/run/reactor_for"},
      {Run, :decorate, 2, "/ext01/run/decorate"},
      {Run, :decorate_step, 2, "/ext01/run/decorate_step"},
      {Run, :run, 2, "/ext01/run/run"},
      {Run, :run, 3, "/ext01/run/run"},
      {Run, :record, 3, "/ext01/run/record"},
      {Run, :record, 4, "/ext01/run/record"},
      {Run, :record_intent, 2, "/ext01/run/record_intent"},
      {Run, :record_error, 2, "/ext01/run/record_error"},
      {Run, :recorded, 2, "/ext01/run/recorded"},
      {Run, :mark_undone, 2, "/ext01/run/mark_undone"},
      {Run, :assert_own_step!, 2, "/ext01/run/assert_own_step"}
    ]
    |> Enum.map(fn {m, f, a, r} -> %{module: m, fun: f, arity: a, route: r} end)
  end

  # ---- Key ------------------------------------------------------------------------------------

  post "/key/for_name" do
    with_name(conn, fn name ->
      send_json(conn, 200, %{"key" => Base.encode16(Key.for_name(name), case: :lower)})
    end)
  end

  post "/key/intent_id" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, run_id} <- fetch_binary(b, "run_id"),
           {:ok, name} <- name_term(b) do
        send_json(conn, 200, %{"intent_id" => Key.intent_id(run_id, name)})
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/key/child_id" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, parent} <- fetch_binary(b, "parent_id"),
           {:ok, name} <- name_term(b) do
        send_json(conn, 200, %{"child_id" => Key.child_id(parent, name)})
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  get "/key/intent_label_prefix" do
    send_json(conn, 200, %{"prefix" => Key.intent_label_prefix()})
  end

  post "/key/intent_row" do
    safe(conn, fn ->
      b = params(conn)

      if Map.has_key?(b, "label") do
        send_json(conn, 200, %{"intent_row" => Key.intent_row?(%{label: b["label"]})})
      else
        Json.refuse(conn, "missing_label", "body needs a label")
      end
    end)
  end

  post "/key/label" do
    with_name(conn, fn name -> send_json(conn, 200, %{"label" => Key.label(name)}) end)
  end

  # ---- Status ---------------------------------------------------------------------------------

  get "/status/all" do
    send_json(conn, 200, %{"all" => Enum.map(Status.all(), &Atom.to_string/1)})
  end

  post("/status/terminal", do: status_pred(conn, "terminal", &Status.terminal?/1))
  post("/status/parked", do: status_pred(conn, "parked", &Status.parked?/1))
  post("/status/rolling_back", do: status_pred(conn, "rolling_back", &Status.rolling_back?/1))
  post("/status/cancellable", do: status_pred(conn, "cancellable", &Status.cancellable?/1))

  post "/status/can" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, from} <- to_status(b["from"]),
           {:ok, to} <- to_status(b["to"]) do
        send_json(conn, 200, %{"can" => Status.can?(from, to)})
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  # ---- Run ------------------------------------------------------------------------------------

  post "/run/store_module" do
    safe(conn, fn ->
      b = params(conn)

      try do
        mod =
          cond do
            not Map.has_key?(b, "store_module") -> Run.store_module()
            b["store_module"] == "ets" -> Run.store_module(store_module: Ets)
            true -> Run.store_module(store_module: b["store_module"])
          end

        send_json(conn, 200, %{"store_module" => inspect(mod)})
      rescue
        e in ArgumentError -> Json.refuse(conn, "invalid_store_module", Exception.message(e))
      end
    end)
  end

  post "/run/reactor_for" do
    scenario(conn, fn _store, _fx, rec ->
      rec = if params(conn)["break"] == "model", do: %{rec | model: nil}, else: rec

      case Run.reactor_for(rec) do
        {:ok, reactor} -> send_json(conn, 200, %{"steps" => step_names(reactor)})
        {:error, reason} -> Json.refuse(conn, "reactor_unbuildable", DurableArea.enc(reason))
      end
    end)
  end

  post "/run/decorate" do
    scenario(conn, fn store, _fx, rec ->
      {:ok, reactor} = Run.reactor_for(rec)
      decorated = Run.decorate(reactor, durable(store, rec))

      send_json(conn, 200, %{
        "middleware_head" => inspect(hd(decorated.middleware)),
        "steps" => step_impls(decorated),
        "context_run_id" => decorated.context.durable.run_id
      })
    end)
  end

  post "/run/decorate_step" do
    scenario(conn, fn store, _fx, rec ->
      {:ok, reactor} = Run.reactor_for(rec)
      step = reactor.steps |> Enum.sort_by(&inspect(&1.name)) |> hd()

      step =
        if params(conn)["compose"] == true, do: %{step | name: {:compose, :ext01}}, else: step

      ctx = %{durable: durable(store, rec)}
      once = Run.decorate_step(step, ctx)
      twice = Run.decorate_step(once, ctx)
      {_impl, opts} = once.impl

      send_json(conn, 200, %{
        "impl" => inspect(elem(once.impl, 0)),
        "inner_module" => inner_module(Keyword.get(opts, :durable_inner)),
        "inner_effect" => inner_effect(Keyword.get(opts, :durable_inner)),
        "intent_only" => Keyword.get(opts, :intent_only, false),
        "idempotent" => once == twice
      })
    end)
  end

  post "/run/run" do
    scenario(conn, fn store, fx, rec ->
      b = params(conn)

      with {:ok, opts} <- run_opts(b["opts"] || %{}) do
        outcome =
          if b["arity"] == 2,
            do: Run.run(store, rec),
            else: Run.run(store, rec, @sm ++ opts)

        case outcome do
          {:halted, _} ->
            send_json(conn, 200, %{"outcome" => "halted", "effects" => counts(fx)})

          {:ok, result} ->
            send_json(conn, 200, %{
              "outcome" => "ok",
              "result" => DurableArea.enc(result),
              "effects" => counts(fx)
            })

          {:error, {:invalid_option, key, value}} ->
            Json.refuse(conn, "invalid_option", %{
              "key" => DurableArea.enc(key),
              "value" => DurableArea.enc(value)
            })

          {:error, reason} ->
            Json.refuse(conn, "run_error", DurableArea.enc(reason))
        end
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/record" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)

      with {:ok, name} <- name_term(b) do
        if b["terminal"] == true, do: _ = fail_run(store, rec)
        ctx = %{durable: durable(store, rec)}
        meta = %{}

        first =
          if b["arity"] == 3,
            do: Run.record(ctx, name, b["output"]),
            else: Run.record(ctx, name, b["output"], meta)

        case first do
          {:ok, stood} ->
            {:ok, again} = Run.record(ctx, name, %{"second" => "writer"}, meta)

            send_json(conn, 200, %{
              "first" => DurableArea.enc(stood),
              "second" => DurableArea.enc(again),
              "checkpoints" => length(step_rows(store, rec))
            })

          {:error, reason} ->
            Json.refuse(conn, Atom.to_string(reason), "record refused: #{reason}")
        end
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/record_intent" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)

      with {:ok, name} <- name_term(b) do
        if b["terminal"] == true, do: _ = fail_run(store, rec)
        ctx = %{durable: durable(store, rec)}

        case Run.record_intent(ctx, name) do
          {:ok, token} ->
            {:ok, adopted} = Run.record_intent(ctx, name)

            send_json(conn, 200, %{
              "token" => token,
              "adopted" => adopted,
              "no_context" => DurableArea.enc(Run.record_intent(%{}, name)),
              "intent_rows" => length(Enum.filter(all_rows(store, rec), &Key.intent_row?/1))
            })

          {:error, reason} ->
            Json.refuse(conn, Atom.to_string(reason), "intent refused: #{reason}")
        end
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/recorded" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)

      with {:ok, name} <- name_term(b) do
        ctx = %{durable: durable(store, rec)}
        {:ok, _} = Run.record(ctx, name, b["output"])
        loaded = %{durable: %{ctx.durable | checkpoints: loaded_checkpoints(store, rec)}}

        send_json(conn, 200, %{
          "hit" => DurableArea.enc(Run.recorded(loaded, name)),
          "miss" => DurableArea.enc(Run.recorded(loaded, {:other, name})),
          "unloaded" => DurableArea.enc(Run.recorded(ctx, name)),
          "no_context" => DurableArea.enc(Run.recorded(%{}, name))
        })
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/record_error" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)
      ctx = %{durable: durable(store, rec)}
      ok = Run.record_error(ctx, b["error"])
      no_ctx = Run.record_error(%{}, b["error"])
      run = Ets.get_run(store, rec.id)

      send_json(conn, 200, %{
        "return" => DurableArea.enc(ok),
        "no_context" => DurableArea.enc(no_ctx),
        "status" => DurableArea.enc(run.status),
        "error" => DurableArea.enc(run.error)
      })
    end)
  end

  post "/run/mark_undone" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)

      with {:ok, name} <- name_term(b) do
        ctx = %{durable: durable(store, rec)}
        {:ok, _} = Run.record(ctx, name, b["output"])
        ret = Run.mark_undone(ctx, name)
        run = Ets.get_run(store, rec.id)
        cp = Enum.find(all_rows(store, rec), &(&1.step_key == Key.for_name(name)))

        send_json(conn, 200, %{
          "return" => DurableArea.enc(ret),
          "undone" => cp.undone_at != nil,
          "status" => DurableArea.enc(run.status),
          "no_context" => DurableArea.enc(Run.mark_undone(%{}, name))
        })
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/assert_own_step" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, own} <- step_ref(b, "own"),
           {:ok, current} <- step_ref(b, "current") do
        ctx = %{durable_step: own, current_step: current}

        try do
          :ok = Run.assert_own_step!(ctx, to_string(b["entity"] || "Step"))
          send_json(conn, 200, %{"own" => true})
        rescue
          e in RuntimeError -> Json.refuse(conn, "nested_step", Exception.message(e))
        end
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  match _ do
    Json.refuse(conn, "unknown_route", conn.request_path, 404)
  end

  # ---- helpers --------------------------------------------------------------------------------

  defp send_json(conn, status, data), do: Json.send_json(conn, status, data)

  defp params(conn) do
    case conn.body_params do
      %{} = m when not is_struct(m) -> m
      _ -> %{}
    end
  end

  defp safe(conn, fun) do
    fun.()
  rescue
    e -> Json.refuse(conn, "exception", Exception.message(e))
  catch
    :exit, reason -> Json.refuse(conn, "exit", inspect(reason, limit: 20))
  end

  # Private real collaborators for one request; always torn down before replying.
  defp scenario(conn, fun) do
    safe(conn, fn ->
      b = params(conn)
      id = if is_binary(b["id"]) and b["id"] != "", do: b["id"], else: "ext01-run"
      {:ok, store} = Ets.start_link()
      {:ok, fx} = Effects.start_link(name: :"ext01_fx_#{System.unique_integer([:positive])}")

      try do
        {:ok, rec} = Engine.start(store, DurableFx.attrs(id, effects: fx), @sm)
        fun.(store, fx, rec)
      after
        Agent.stop(fx)
        GenServer.stop(store)
      end
    end)
  end

  defp durable(store, rec),
    do: %{store: store, store_module: Ets, run_id: rec.id, checkpoints: %{}}

  defp fail_run(store, rec), do: Ets.transition(store, rec.id, :any, :failed, %{})

  defp all_rows(store, rec), do: store |> Ets.checkpoints(rec.id) |> Enum.map(&row/1)
  defp step_rows(store, rec), do: Enum.reject(all_rows(store, rec), &Key.intent_row?/1)

  defp row({_k, cp}), do: cp
  defp row(cp), do: cp

  defp loaded_checkpoints(store, rec) do
    store
    |> Ets.checkpoints(rec.id)
    |> Enum.reject(fn {_k, cp} -> Key.intent_row?(cp) end)
    |> Map.new(fn {k, cp} -> {k, cp.output} end)
  end

  # Structural shape of a step impl: module and effect key, never the effects handle.
  defp inner_module({mod, _opts}), do: inspect(mod)
  defp inner_module(mod), do: inspect(mod)

  defp inner_effect({_mod, opts}) when is_list(opts),
    do: DurableArea.enc(Keyword.get(opts, :effect))

  defp inner_effect(_), do: nil

  defp counts(fx), do: DurableArea.enc(Effects.all(fx))

  defp step_names(reactor), do: reactor.steps |> Enum.map(&inspect(&1.name)) |> Enum.sort()

  defp step_impls(reactor) do
    reactor.steps
    |> Enum.map(fn s -> %{"name" => inspect(s.name), "impl" => inspect(elem(s.impl, 0))} end)
    |> Enum.sort_by(& &1["name"])
  end

  defp run_opts(opts) when is_map(opts) do
    Enum.reduce_while(opts, {:ok, []}, fn
      {"halt_timeout", v}, {:ok, acc} -> {:cont, {:ok, [{:halt_timeout, v} | acc]}}
      {"max_concurrency", v}, {:ok, acc} -> {:cont, {:ok, [{:max_concurrency, v} | acc]}}
      {k, _}, _ -> {:halt, {:error, "unknown_option", k}}
    end)
  end

  defp run_opts(_), do: {:error, "bad_opts", "opts must be an object"}

  defp with_name(conn, fun) do
    safe(conn, fn ->
      case name_term(params(conn)) do
        {:ok, name} -> fun.(name)
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  # `name` is the JSON term itself; `as_atom: true` turns a string into an existing atom.
  defp name_term(b) do
    case {Map.fetch(b, "name"), b["as_atom"]} do
      {:error, _} ->
        {:error, "missing_name", "body needs a name"}

      {{:ok, n}, true} when is_binary(n) ->
        try do
          {:ok, String.to_existing_atom(n)}
        rescue
          ArgumentError -> {:error, "unknown_atom", n}
        end

      {{:ok, n}, _} ->
        {:ok, n}
    end
  end

  defp fetch_binary(b, key) do
    case b[key] do
      v when is_binary(v) -> {:ok, v}
      other -> {:error, "bad_#{key}", inspect(other)}
    end
  end

  defp step_ref(b, key) do
    case Map.fetch(b, key) do
      {:ok, v} -> {:ok, %{name: v}}
      :error -> {:error, "missing_#{key}", "body needs #{key}"}
    end
  end

  defp status_pred(conn, name, fun) do
    safe(conn, fn ->
      case to_status(params(conn)["status"]) do
        {:ok, s} -> send_json(conn, 200, %{name => fun.(s)})
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  defp to_status(s) when is_binary(s) do
    case Enum.find(Status.all(), &(Atom.to_string(&1) == s)) do
      nil -> {:error, "unknown_status", s}
      atom -> {:ok, atom}
    end
  end

  defp to_status(other), do: {:error, "unknown_status", inspect(other)}
end
