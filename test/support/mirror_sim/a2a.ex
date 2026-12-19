defmodule AshPPlan.MirrorSim.A2A do
  @moduledoc """
  Mirror-sim route handlers for the A2A area: A2A-style task send/get/cancel/resume over
  HTTP, backed by the REAL `AshPPlan.A2A.Facade`, real `Durable.Store.Ets`, real Reactor
  steps; plus the SA2A owner-side surface (`Provider`, `SubjectGuard`, `Replay`,
  `Capability`) and the generated `Providers.A2a` descriptor.

  Mount at `/a2a/*` (a leading `a2a` path segment is stripped, so the module also works
  mounted at the root, e.g. directly under Bandit).

  Typed refusals: HTTP 422 `{"refused":true,"broken_term":"..","reason":".."}`.

  The sim state (one ETS store, one counting-effects agent, one test adapter) lives in a
  named Agent started lazily by the first request; `reset/0` tears it down.
  """

  use Plug.Router

  alias AshPPlan.A2A.Facade
  alias AshPPlan.Reactor.Durable.{Engine, Status}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.SA2A.{Capability, Provider, Replay, SubjectGuard}
  alias AshPPlan.Test.Effects

  defmodule Effect do
    @moduledoc "Counting Reactor step; `options[:effect]` names the counter."
    use Reactor.Step

    @impl true
    def run(_arguments, _context, options) do
      case Effects.run(Keyword.fetch!(options, :effects), Keyword.fetch!(options, :effect)) do
        {:ok, n} -> {:ok, {Keyword.fetch!(options, :effect), n}}
        {:error, _} = err -> err
      end
    end
  end

  defmodule Adapter do
    @moduledoc "Sim adapter: counting effects plus the engine's own Await/Poll durable steps."
    @behaviour AshPPlan.Reactor.Adapter

    alias AshPPlan.Reactor.Durable.Steps

    @impl true
    def id, do: :mirror_a2a_fx

    @impl true
    def available?, do: true

    @impl true
    def ops, do: [:process_prepare, :process_finish, :event_await, :state_hold]

    @impl true
    def step(op, options) do
      table = %{
        process_prepare: {Effect, [effect: :prepare]},
        process_finish: {Effect, [effect: :finish]},
        event_await: {Steps.Await, [signal: "go", timeout: nil]},
        state_hold:
          {Steps.Poll,
           [
             until: {AshPPlan.Reactor.Adapters.Durable, :argument_until, [:ready]},
             every: 3_600_000
           ]}
      }

      AshPPlan.Reactor.Adapter.resolve(__MODULE__, table, op, options)
    end
  end

  @plans ~w(simple await poll)
  @agent AshPPlan.MirrorSim.A2A.StateAgent

  # -- surfaces ----------------------------------------------------------------

  @doc "Public ash_pplan surfaces reachable through this area."
  def surfaces do
    [
      %{module: Facade, fun: :start_or_adopt, arity: 5, route: "/a2a/tasks/send"},
      %{module: Facade, fun: :status, arity: 3, route: "/a2a/tasks/:id"},
      %{module: Facade, fun: :cancel, arity: 3, route: "/a2a/tasks/:id/cancel"},
      %{module: Facade, fun: :resume, arity: 4, route: "/a2a/tasks/:id/resume"},
      %{module: Facade, fun: :attempt, arity: 3, route: "/a2a/tasks/:id/attempt"},
      %{module: Facade, fun: :signal, arity: 5, route: "/a2a/tasks/:id/signal"},
      %{module: Facade, fun: :fetch, arity: 3, route: "/a2a/tasks/:id/record"},
      %{module: Facade, fun: :waiters, arity: 3, route: "/a2a/tasks/:id/waiters"},
      %{module: Facade, fun: :to_state, arity: 1, route: "/a2a/status_map/:status"},
      %{module: Facade, fun: :run_status?, arity: 1, route: "/a2a/status_map/:status"},
      %{module: Provider, fun: :propose, arity: 2, route: "/a2a/sa2a/propose"},
      %{module: Provider, fun: :supports?, arity: 1, route: "/a2a/sa2a/supports/:formalism"},
      %{module: Capability, fun: :supported, arity: 0, route: "/a2a/sa2a/supports/:formalism"},
      %{module: SubjectGuard, fun: :fetch, arity: 1, route: "/a2a/sa2a/subject/fetch"},
      %{module: SubjectGuard, fun: :preserve, arity: 2, route: "/a2a/sa2a/subject/preserve"},
      %{module: Replay, fun: :fond, arity: 3, route: "/a2a/sa2a/replay/fond"},
      %{module: AshPPlan.Providers.A2a, fun: :capabilities, arity: 0, route: "/a2a/provider"}
    ]
  end

  # -- sim state (real collaborators) -------------------------------------------

  @doc "Boot (idempotent) and return `%{store: pid, effects: atom}`."
  def state do
    case Agent.start(&boot/0, name: @agent) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end

    Agent.get(@agent, & &1)
  end

  @doc "Facade opts bound to the sim store."
  def opts, do: [store: state().store, store_module: Ets]

  @doc "Tear down the sim state and restore adapter config. Safe when not started."
  def reset do
    case Process.whereis(@agent) do
      nil ->
        :ok

      pid ->
        s = Agent.get(pid, & &1)
        Application.put_env(:ash_pplan, :extra_adapters, s.previous)
        Agent.stop(pid)

        for p <- [s.store, Process.whereis(s.effects)], is_pid(p), do: Process.exit(p, :kill)
        :ok
    end
  end

  defp boot do
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), :mirror_a2a_fx, Adapter)
    )

    effects = :"mirror_a2a_effects_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: effects)
    {:ok, store} = Ets.start_link([])
    %{store: store, effects: effects, previous: previous}
  end

  @doc "`{model, bindings}` for a named sim plan (`simple` | `await` | `poll`), or `:error`."
  def plan(name) when name in @plans do
    {model(name), bindings(state().effects)}
  end

  def plan(_), do: :error

  defp model("simple"),
    do:
      mk("mirror_a2a_simple", [
        [id: :prepare, capability: "Process.Prepare", depends_on: []],
        [id: :finish, capability: "Process.Finish", depends_on: [:prepare]]
      ])

  defp model("await"),
    do:
      mk("mirror_a2a_await", [
        [id: :prepare, capability: "Process.Prepare", depends_on: []],
        [id: :await, capability: "Event.Await", depends_on: [:prepare]],
        [id: :finish, capability: "Process.Finish", depends_on: [:await]]
      ])

  defp model("poll"),
    do:
      mk("mirror_a2a_poll", [
        [id: :prepare, capability: "Process.Prepare", depends_on: []],
        [id: :hold, capability: "State.Hold", depends_on: [:prepare]]
      ])

  defp mk(name, tasks) do
    {:ok, m} = AshPPlan.Workflow.Model.new(name: name, goal: name, tasks: tasks)
    m
  end

  defp bindings(effects) do
    ops = [
      {:prepare, "Process.Prepare"},
      {:finish, "Process.Finish"},
      {:await, "Event.Await"},
      {:hold, "State.Hold"}
    ]

    Map.new(ops, fn {task, cap} ->
      {task,
       %AshPPlan.Realization{
         capability: cap,
         provider: :mirror_a2a_fx,
         binding: %{adapter: :mirror_a2a_fx, op: AshPPlan.Realization.op_for(cap)},
         options: [effects: effects]
       }}
    end)
  end

  @doc "JSON-safe projection of any term (atoms to strings, tuples/structs via inspect)."
  def enc(nil), do: nil
  def enc(v) when is_boolean(v) or is_number(v) or is_binary(v), do: v
  def enc(v) when is_atom(v), do: Atom.to_string(v)
  def enc(v) when is_list(v), do: Enum.map(v, &enc/1)
  def enc(v) when is_struct(v), do: inspect(v)
  def enc(v) when is_map(v), do: Map.new(v, fn {k, x} -> {key(k), enc(x)} end)
  def enc(v), do: inspect(v)

  defp key(k) when is_binary(k), do: k
  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k), do: inspect(k)

  # -- plug pipeline --------------------------------------------------------------

  plug(:strip_prefix)
  plug(:match)
  plug(:dispatch)

  def strip_prefix(%{path_info: ["a2a" | rest]} = conn, _), do: %{conn | path_info: rest}
  def strip_prefix(conn, _), do: conn

  # -- tasks ----------------------------------------------------------------------

  post "/tasks/send" do
    with {:ok, body} <- body(conn),
         id when is_binary(id) and id != "" <- body["id"] || {:bad, :missing_id},
         {model, binds} <- plan(body["plan"] || "simple") do
      inputs = if is_map(body["inputs"]), do: body["inputs"], else: %{}

      case Facade.start_or_adopt(state().store, id, model, binds, opts() ++ [inputs: inputs]) do
        {:ok, st, detail} -> ok(conn, %{id: id, state: st, detail: detail})
        {:error, r} -> error(conn, r)
      end
    else
      {:bad, term} -> refuse(conn, term, "invalid task send")
      :error -> refuse(conn, :unknown_plan, "plan must be one of #{inspect(@plans)}")
      {:error, term} -> refuse(conn, term, "bad body")
      _ -> refuse(conn, :missing_id, "id must be a non-empty string")
    end
  end

  get "/tasks/:id" do
    case Facade.status(state().store, id, opts()) do
      {:ok, st, detail} -> ok(conn, %{id: id, state: st, detail: detail})
      {:error, r} -> error(conn, r)
    end
  end

  post "/tasks/:id/cancel" do
    case Facade.cancel(state().store, id, opts()) do
      {:ok, st, detail} -> ok(conn, %{id: id, state: st, detail: detail})
      {:error, r} -> error(conn, r)
    end
  end

  post "/tasks/:id/attempt" do
    case Facade.attempt(state().store, id, opts()) do
      {:ok, st, detail} -> ok(conn, %{id: id, state: st, detail: detail})
      {:error, r} -> error(conn, r)
    end
  end

  post "/tasks/:id/resume" do
    with {:ok, body} <- body(conn) do
      o = if Map.has_key?(body, "signal"), do: [signal: body["signal"]], else: []

      case Facade.resume(state().store, id, body["payload"], opts() ++ o) do
        {:ok, st, detail} -> ok(conn, %{id: id, state: st, detail: detail})
        {:error, r} -> error(conn, r)
      end
    else
      {:error, term} -> refuse(conn, term, "bad body")
    end
  end

  post "/tasks/:id/signal" do
    with {:ok, body} <- body(conn),
         name when is_binary(name) <- body["name"] || {:bad, :missing_name} do
      case Facade.signal(state().store, id, name, body["payload"], opts()) do
        {:ok, sig} -> ok(conn, %{id: id, signal: sig})
        {:error, r} -> error(conn, r)
      end
    else
      {:bad, term} -> refuse(conn, term, "signal name required")
      {:error, term} -> refuse(conn, term, "bad body")
      _ -> refuse(conn, :missing_name, "signal name must be a string")
    end
  end

  get "/tasks/:id/record" do
    case Facade.fetch(state().store, id, opts()) do
      {:ok, rec} -> ok(conn, %{id: id, run_status: rec.status, version: rec.version})
      {:error, r} -> error(conn, r)
    end
  end

  get "/tasks/:id/waiters" do
    ok(conn, %{id: id, waiters: Facade.waiters(state().store, id, opts())})
  end

  get "/tasks/:id/tape" do
    steps = Engine.steps(state().store, id, store_module: Ets)
    ok(conn, %{id: id, step_keys: Enum.map(steps, &inspect(&1.step_key))})
  end

  get "/effects" do
    ok(conn, %{counts: Effects.all(state().effects)})
  end

  get "/status_map/:status" do
    known = Enum.find(Status.all(), &(Atom.to_string(&1) == status))

    cond do
      known != nil ->
        {:ok, st} = Facade.to_state(known)
        ok(conn, %{status: status, run_status: Facade.run_status?(known), state: st})

      true ->
        case existing_atom(status) do
          {:ok, atom} ->
            case Facade.to_state(atom) do
              {:error, {:unmapped_status, _}} = e -> error(conn, elem(e, 1))
              {:ok, st} -> ok(conn, %{status: status, state: st})
            end

          :error ->
            refuse(conn, :unmapped_status, "unknown status #{inspect(status)}")
        end
    end
  end

  # -- SA2A owner side --------------------------------------------------------------

  get "/provider" do
    p = AshPPlan.Providers.A2a

    ok(conn, %{
      id: p.id(),
      capabilities: p.capabilities(),
      authorities_above_construct_refused: true,
      cost: p.cost()
    })
  end

  get "/sa2a/supports/:formalism" do
    supported = Capability.supported()
    f = Enum.find(supported, &(Atom.to_string(&1) == formalism))

    ok(conn, %{
      formalism: formalism,
      supported: f != nil and Provider.supports?(f),
      all_supported: supported
    })
  end

  post "/sa2a/propose" do
    with {:ok, body} <- body(conn) do
      request =
        %{formalism: formalism(body["formalism"])}
        |> put_present(:subject, body, "subject")
        |> put_present(:plan_iri, body, "plan_iri")

      case Provider.propose(request, []) do
        {:ok, cand} -> ok(conn, %{candidate: cand})
        {:error, ref} -> sa2a_refusal(conn, ref)
      end
    else
      {:error, term} -> refuse(conn, term, "bad body")
    end
  end

  post "/sa2a/subject/fetch" do
    with {:ok, body} <- body(conn) do
      case SubjectGuard.fetch(put_present(%{}, :subject, body, "subject")) do
        {:ok, subject} -> ok(conn, %{subject: subject})
        {:error, ref} -> sa2a_refusal(conn, ref)
      end
    else
      {:error, term} -> refuse(conn, term, "bad body")
    end
  end

  post "/sa2a/subject/preserve" do
    with {:ok, body} <- body(conn) do
      candidate =
        case body["candidate"] do
          m when is_map(m) -> put_present(%{}, :subject, m, "subject")
          other -> other
        end

      case SubjectGuard.preserve(body["subject"], candidate) do
        {:ok, cand} -> ok(conn, %{candidate: cand})
        {:error, ref} -> sa2a_refusal(conn, ref)
      end
    else
      {:error, term} -> refuse(conn, term, "bad body")
    end
  end

  post "/sa2a/replay/fond" do
    with {:ok, body} <- body(conn) do
      request = put_present(%{}, :subject, body["request"] || %{}, "subject")

      candidate =
        case body["candidate"] do
          m when is_map(m) -> put_present(%{}, :subject, m, "subject")
          other -> other
        end

      case Replay.fond(request, candidate, []) do
        {:ok, r} -> ok(conn, %{replay: r})
        {:error, ref} -> sa2a_refusal(conn, ref)
      end
    else
      {:error, term} -> refuse(conn, term, "bad body")
    end
  end

  match _ do
    refuse(conn, :no_route, "no route #{conn.method} #{conn.request_path}", 404)
  end

  # -- helpers ----------------------------------------------------------------------

  defp body(conn) do
    case Plug.Conn.read_body(conn) do
      {:ok, "", _} ->
        {:ok, %{}}

      {:ok, raw, _} ->
        case Jason.decode(raw) do
          {:ok, m} when is_map(m) -> {:ok, m}
          {:ok, _} -> {:error, :body_not_object}
          {:error, _} -> {:error, :invalid_json}
        end

      _ ->
        {:error, :unreadable_body}
    end
  end

  defp put_present(map, key, body, jkey) when is_map(body) do
    if Map.has_key?(body, jkey), do: Map.put(map, key, body[jkey]), else: map
  end

  defp put_present(map, _key, _body, _jkey), do: map

  defp formalism("fond"), do: :fond
  defp formalism("powl"), do: :powl
  defp formalism(other), do: other

  defp existing_atom(s) do
    {:ok, String.to_existing_atom(s)}
  rescue
    ArgumentError -> :error
  end

  defp ok(conn, map), do: send_json(conn, 200, Map.put(map, :refused, false))

  defp refuse(conn, term, reason, status \\ 422) do
    send_json(conn, status, %{refused: true, broken_term: key(term), reason: reason})
  end

  defp error(conn, reason) do
    term =
      case reason do
        a when is_atom(a) -> a
        t when is_tuple(t) and is_atom(elem(t, 0)) -> elem(t, 0)
        _ -> :error
      end

    refuse(conn, term, inspect(reason))
  end

  defp sa2a_refusal(conn, %{code: code} = ref) do
    send_json(conn, 422, %{
      refused: true,
      broken_term: key(code),
      reason: inspect(Map.get(ref, :detail)),
      authority: Map.get(ref, :authority)
    })
  end

  defp send_json(conn, status, map) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, Jason.encode!(enc(map)))
  end
end

defmodule AshPPlan.MirrorSim.Capability do
  @moduledoc """
  Mirror-sim area `capability`: wire surface over the real
  `AshPPlan.Capability`, `CapabilityPack`, `PolicyClosure.AuthorityCeiling`,
  `ManufactureTargets`, `Catalog.Plan`, `Catalog.Projection`, `Airbus.Turtle`,
  `Airbus.Transpiler` and the `ash_pplan.gen.workflow` / `ash_pplan.dsl_docs` Mix tasks.

  Every response is a pure function of the request (sorted, no clocks), so replay is
  byte-identical. Typed refusals are HTTP 422 `{"refused":true,...}`.
  """
  use Plug.Router

  alias AshPPlan.Airbus.{Transpiler, Turtle}
  alias AshPPlan.{Capability, CapabilityPack, ManufactureTargets}
  alias AshPPlan.Catalog
  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.PolicyClosure.AuthorityCeiling

  plug(:match)
  plug(:dispatch)

  @subprocess_timeout_ms 180_000
  @name_re ~r/^[a-z][a-z0-9_]*$/
  @provider_re ~r/^[a-z][a-z0-9_,]*$/

  @doc "Surfaces mirrored by this area."
  @spec surfaces() :: [
          %{module: module(), fun: atom(), arity: non_neg_integer(), route: String.t()}
        ]
  def surfaces do
    [
      %{module: Capability, fun: :families, arity: 0, route: "/capability/families"},
      %{module: Capability, fun: :parse, arity: 1, route: "/capability/parse"},
      %{module: Capability, fun: :valid?, arity: 1, route: "/capability/valid"},
      %{module: Capability, fun: :normalize, arity: 1, route: "/capability/normalize"},
      %{module: CapabilityPack, fun: :load, arity: 1, route: "/capability/pack/load"},
      %{module: CapabilityPack, fun: :validate, arity: 1, route: "/capability/pack/validate"},
      %{module: AuthorityCeiling, fun: :admit, arity: 1, route: "/capability/ceiling"},
      %{module: ManufactureTargets, fun: :targets, arity: 0, route: "/capability/targets"},
      %{module: ManufactureTargets, fun: :providers, arity: 0, route: "/capability/providers"},
      %{
        module: ManufactureTargets,
        fun: :generated_dirs,
        arity: 0,
        route: "/capability/generated_dirs"
      },
      %{module: Catalog.Plan, fun: :all, arity: 0, route: "/capability/catalog/plans"},
      %{module: Catalog.Plan, fun: :fetch, arity: 1, route: "/capability/catalog/plans/fetch"},
      %{
        module: Catalog.Projection,
        fun: :all,
        arity: 0,
        route: "/capability/catalog/projections"
      },
      %{
        module: Catalog.Projection,
        fun: :fetch,
        arity: 1,
        route: "/capability/catalog/projections/fetch"
      },
      %{
        module: Catalog.Projection,
        fun: :by_role,
        arity: 1,
        route: "/capability/catalog/projections/by_role"
      },
      %{module: Turtle, fun: :parse, arity: 1, route: "/capability/airbus/parse"},
      %{module: Turtle, fun: :to_fond_domain, arity: 2, route: "/capability/airbus/fond"},
      %{module: Transpiler, fun: :to_oracle_fond, arity: 3, route: "/capability/airbus/oracle"},
      %{module: Transpiler, fun: :to_pddl, arity: 3, route: "/capability/airbus/pddl"},
      %{
        module: Mix.Tasks.AshPplan.DslDocs,
        fun: :render,
        arity: 1,
        route: "/capability/dsl_docs/render"
      },
      %{
        module: Mix.Tasks.AshPplan.DslDocs,
        fun: :run,
        arity: 1,
        route: "/capability/dsl_docs/check"
      },
      %{
        module: Mix.Tasks.AshPplan.Gen.Workflow,
        fun: :igniter,
        arity: 1,
        route: "/capability/gen_workflow"
      }
    ]
  end

  # -- Capability ------------------------------------------------------------

  get "/families" do
    ok(conn, %{"families" => Enum.map(Capability.families(), &Atom.to_string/1)})
  end

  post "/parse" do
    conn |> param("id") |> Capability.parse() |> result(conn, &cap_json/1)
  end

  post "/valid" do
    ok(conn, %{"valid" => Capability.valid?(param(conn, "id"))})
  end

  post "/normalize" do
    conn |> param("id") |> Capability.normalize() |> result(conn, &%{"id" => &1})
  end

  # -- CapabilityPack / AuthorityCeiling ---------------------------------------

  post "/pack/load" do
    conn |> body_map() |> CapabilityPack.load() |> result(conn, &pack_json/1)
  end

  post "/pack/validate" do
    case CapabilityPack.load(body_map(conn)) do
      {:ok, pack} ->
        pack |> CapabilityPack.validate() |> result(conn, fn :ok -> %{"valid" => true} end)

      {:error, _} = err ->
        result(err, conn, & &1)
    end
  end

  post "/ceiling" do
    case param(conn, "authority") do
      "observe" ->
        AuthorityCeiling.admit(:observe) |> result(conn, &%{"admitted" => to_string(&1)})

      "select" ->
        AuthorityCeiling.admit(:select) |> result(conn, &%{"admitted" => to_string(&1)})

      "construct" ->
        AuthorityCeiling.admit(:construct) |> result(conn, &%{"admitted" => to_string(&1)})

      other ->
        other |> AuthorityCeiling.admit() |> result(conn, & &1)
    end
  end

  # -- ManufactureTargets --------------------------------------------------------

  get "/targets" do
    ok(conn, %{"targets" => Enum.map(ManufactureTargets.targets(), &target_json/1)})
  end

  get "/providers" do
    ok(conn, %{"providers" => ManufactureTargets.providers()})
  end

  get "/generated_dirs" do
    ok(conn, %{"generated_dirs" => ManufactureTargets.generated_dirs()})
  end

  # -- Catalog --------------------------------------------------------------------

  get "/catalog/plans" do
    ok(conn, %{"plans" => Catalog.Plan.all()})
  end

  get "/catalog/plans/fetch" do
    conn = fetch_query_params(conn)

    case Catalog.Plan.fetch(conn.query_params["iri"]) do
      nil -> Json.refuse(conn, "unknown_plan", "no plan for iri")
      plan -> ok(conn, %{"plan" => plan})
    end
  end

  get "/catalog/projections" do
    ok(conn, %{"projections" => Catalog.Projection.all()})
  end

  get "/catalog/projections/fetch" do
    conn = fetch_query_params(conn)

    case Catalog.Projection.fetch(conn.query_params["source"]) do
      nil -> Json.refuse(conn, "unknown_projection", "no projection for source")
      p -> ok(conn, %{"projection" => p})
    end
  end

  get "/catalog/projections/by_role" do
    conn = fetch_query_params(conn)
    ok(conn, %{"projections" => Catalog.Projection.by_role(conn.query_params["role"])})
  end

  # -- Airbus ----------------------------------------------------------------------

  post "/airbus/parse" do
    case param(conn, "text") do
      text when is_binary(text) ->
        text |> Turtle.parse() |> result(conn, &graph_json/1)

      _ ->
        Json.refuse(conn, "invalid_text", "text must be a string")
    end
  end

  post "/airbus/fond" do
    with_domain(conn, fn %{domain: d, initial: i, mode: m} ->
      %{"initial" => i, "mode" => Atom.to_string(m), "domain" => inspect(d, limit: :infinity)}
    end)
  end

  post "/airbus/oracle" do
    with_domain(conn, fn %{domain: d, initial: i, mode: m} ->
      Transpiler.to_oracle_fond(d, i, m)
    end)
  end

  post "/airbus/pddl" do
    with_domain(conn, fn %{domain: d, initial: i} ->
      {:ok, {dom, prob}} = Transpiler.to_pddl(d, i)
      %{"domain" => dom, "problem" => prob}
    end)
  end

  # -- Mix tasks (real subprocesses) ---------------------------------------------------

  get "/dsl_docs/render" do
    conn = fetch_query_params(conn)

    case conn.query_params["extension"] do
      "workflow" -> render_ext(conn, AshPPlan.Workflow.Dsl)
      "pplan" -> render_ext(conn, AshPPlan.Dsl.PPlan)
      _ -> Json.refuse(conn, "unknown_extension", "extension must be workflow|pplan")
    end
  end

  # `--check` writes nothing: exit code + output are the observable.
  post "/dsl_docs/check" do
    subprocess(conn, ["ash_pplan.dsl_docs", "--check"])
  end

  # `--dry-run` (Igniter): the scaffold is rendered, nothing is written to disk.
  post "/gen_workflow" do
    name = param(conn, "name")
    goal = param(conn, "goal")
    providers = param(conn, "providers")

    cond do
      not (is_binary(name) and Regex.match?(@name_re, name)) ->
        Json.refuse(conn, "invalid_workflow_name", "name must match #{inspect(@name_re.source)}")

      not (is_nil(goal) or (is_binary(goal) and not String.starts_with?(goal, "-"))) ->
        Json.refuse(conn, "invalid_goal", "goal must be a string not starting with '-'")

      not (is_nil(providers) or (is_binary(providers) and Regex.match?(@provider_re, providers))) ->
        Json.refuse(
          conn,
          "invalid_providers",
          "providers must be a comma list of snake_case names"
        )

      true ->
        args =
          ["ash_pplan.gen.workflow", name, "--dry-run"] ++
            if(goal, do: ["--goal", goal], else: []) ++
            if(providers, do: ["--providers", providers], else: [])

        subprocess(conn, args)
    end
  end

  match _ do
    Json.refuse(
      conn,
      "unknown_route",
      "no capability route for #{conn.method} #{conn.request_path}",
      404
    )
  end

  # -- helpers -------------------------------------------------------------------------

  defp ok(conn, data), do: Json.send_json(conn, 200, data)

  defp result({:ok, v}, conn, f), do: ok(conn, f.(v))
  defp result(:ok, conn, f), do: ok(conn, f.(:ok))

  defp result({:error, %{reason: reason} = e}, conn, _f),
    do: Json.refuse(conn, reason, inspect(Map.delete(e, :reason), limit: 20))

  defp result({:error, reason}, conn, _f), do: Json.refuse(conn, reason, "refused")

  defp body_map(conn) do
    case conn.body_params do
      %{} = m -> Map.delete(m, "_json")
      _ -> %{}
    end
  end

  defp param(conn, key), do: Map.get(body_map(conn), key)

  defp cap_json(%Capability{id: id, family: f, name: n}),
    do: %{"id" => id, "family" => Atom.to_string(f), "name" => n}

  defp pack_json(%CapabilityPack{} = p) do
    %{
      "id" => p.id,
      "version" => p.version,
      "capabilities" => p.capabilities,
      "properties" => Enum.map(p.properties, &to_string/1),
      "evidence" => Enum.map(p.evidence, &to_string/1),
      "authority" => to_string(p.authority)
    }
  end

  defp target_json(%{template: t, out: o, module: m}),
    do: %{"template" => t, "out" => o, "module" => inspect(m)}

  defp graph_json(%{prefixes: p, triples: ts}) do
    %{
      "prefixes" => p,
      "triples" => Enum.map(ts, fn {s, pr, o} -> [term_json(s), term_json(pr), term_json(o)] end)
    }
  end

  defp term_json({:iri, i}), do: %{"iri" => i}
  defp term_json({:literal, v, d, l}), do: %{"literal" => v, "datatype" => d, "lang" => l}

  defp with_domain(conn, f) do
    with text when is_binary(text) <- param(conn, "text"),
         {:ok, graph} <- Turtle.parse(text) do
      graph |> Turtle.to_fond_domain() |> result(conn, f)
    else
      {:error, _} = err -> result(err, conn, & &1)
      _ -> Json.refuse(conn, "invalid_text", "text must be a string")
    end
  end

  defp render_ext(conn, ext),
    do: ok(conn, %{"markdown" => Mix.Tasks.AshPplan.DslDocs.render(ext)})

  defp subprocess(conn, args) do
    case run_mix(args) do
      {:ok, out, code} -> ok(conn, %{"args" => args, "exit" => code, "output" => out})
      {:error, reason} -> Json.refuse(conn, "subprocess_#{reason}", "mix #{Enum.join(args, " ")}")
    end
  end

  defp run_mix(args) do
    case System.find_executable("mix") do
      nil ->
        {:error, :mix_not_found}

      mix ->
        env = [{"MIX_ENV", "test"}, {"MIX_BUILD_PATH", Mix.Project.build_path()}]

        task =
          Task.async(fn ->
            System.cmd(mix, args, cd: ManufactureTargets.root(), env: env, stderr_to_stdout: true)
          end)

        case Task.yield(task, @subprocess_timeout_ms) || Task.shutdown(task, :brutal_kill) do
          {:ok, {out, code}} -> {:ok, out, code}
          _ -> {:error, :timeout}
        end
    end
  end
end

defmodule AshPPlan.MirrorSim.Coverage do
  @moduledoc """
  Coverage compiler for the mirror-sim. Derives the public surface inventory of `lib/ash_pplan`
  mechanically (exported functions of every `AshPPlan.*` module in the application, minus
  `@doc false`/hidden and compiler-generated functions), unions every mirror area's
  `surfaces/0`, and classifies each inventory cell as:

    * `:pass` - some mirror area declares the surface
    * `:divergence` - a valid `KD-nn` row in `docs/MIRROR-SIM-KNOWN-DIVERGENCES.md` covers it
    * `:missing` - neither (loud; the gate exits 1)

  A KD row only registers if surface, divergence, evidence and close condition are all
  non-empty. Mirror surfaces naming a nonexistent `AshPPlan.*` function are `phantom`
  and also fail the gate.

  Mounted at `/coverage/*`: `GET /report`, `/inventory`, `/divergences`, `/missing`.
  """
  use Plug.Router
  alias AshPPlan.MirrorSim.Json

  plug(:match)
  plug(:dispatch)

  @type key :: {module(), atom(), non_neg_integer()}
  @type kd :: %{
          id: String.t(),
          surface: String.t(),
          divergence: String.t(),
          evidence: String.t(),
          close: String.t()
        }

  @register_path "docs/MIRROR-SIM-KNOWN-DIVERGENCES.md"
  @generated ~w(__info__ module_info behaviour_info __struct__ __changeset__ __spark_metadata__
                exception __exception__)a

  ## ---- pure compiler ----

  @doc "Default KD register path (relative to project root)."
  @spec register_path() :: String.t()
  def register_path, do: @register_path

  @doc """
  Parse KD rows from markdown text. Returns `{valid, invalid}`; a row is invalid when any
  of its four cells is blank.

      iex> text = "| KD-01 | `A.b/1` | differs | receipt x | when fixed |"
      iex> {[row], []} = AshPPlan.MirrorSim.Coverage.parse_register(text)
      iex> row.surface
      "A.b/1"
  """
  @spec parse_register(String.t()) :: {[kd()], [kd()]}
  def parse_register(text) when is_binary(text) do
    rows =
      text
      |> String.split("\n")
      |> Enum.filter(&String.starts_with?(String.trim(&1), "| KD-"))
      |> Enum.map(&parse_row/1)

    Enum.split_with(rows, fn r ->
      Enum.all?([r.surface, r.divergence, r.evidence, r.close], &(&1 != ""))
    end)
  end

  defp parse_row(line) do
    cells =
      line
      |> String.trim()
      |> String.trim("|")
      |> String.split("|")
      |> Enum.map(&String.trim/1)

    [id, surface, divergence, evidence, close] = Enum.take(cells ++ List.duplicate("", 5), 5)

    %{
      id: id,
      surface: String.replace(surface, "`", ""),
      divergence: divergence,
      evidence: evidence,
      close: close
    }
  end

  @doc """
  Expand a KD surface cell into matchers: `{:exact, key}` or `{:module, mod}`.
  Comma-separated; forms `Mod.fun/arity` and `Mod.*`.
  """
  @spec matchers(String.t()) :: [{:exact, key()} | {:module, module()}]
  def matchers(cell) do
    cell
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.flat_map(fn s ->
      cond do
        m = Regex.run(~r/^(.+)\.\*$/, s) ->
          [{:module, Module.concat([Enum.at(m, 1)])}]

        m = Regex.run(~r/^(.+)\.([^.\/]+)\/(\d+)$/, s) ->
          [_, mod, fun, ar] = m

          try do
            [
              {:exact,
               {Module.concat([mod]), String.to_existing_atom(fun), String.to_integer(ar)}}
            ]
          rescue
            ArgumentError -> []
          end

        true ->
          []
      end
    end)
  end

  @doc """
  Classify inventory keys against mirror surface keys and valid KD rows.

  Returns `%{cells: [%{key:, status:, kd:}], phantoms: [key]}` where `kd` is the covering
  row id for `:divergence` cells.

      iex> inv = [{A, :f, 1}, {A, :g, 0}, {B, :h, 2}]
      iex> kds = [%{id: "KD-01", surface: "B.*", divergence: "d", evidence: "e", close: "c"}]
      iex> r = AshPPlan.MirrorSim.Coverage.classify(inv, [{A, :f, 1}], kds)
      iex> Enum.map(r.cells, & &1.status)
      [:pass, :missing, :divergence]
  """
  @spec classify([key()], [key()], [kd()]) :: %{cells: [map()], phantoms: [key()]}
  def classify(inventory, mirror_keys, kds) do
    # a mirror name/N covers inventory name/M for M <= N (default-arg arities)
    max_arity =
      Enum.reduce(mirror_keys, %{}, fn {m, f, a}, acc ->
        Map.update(acc, {m, f}, a, &max(&1, a))
      end)

    expanded = Enum.map(kds, fn kd -> {kd.id, matchers(kd.surface)} end)

    cells =
      Enum.map(inventory, fn {mod, f, a} = key ->
        cond do
          a <= Map.get(max_arity, {mod, f}, -1) ->
            %{key: key, status: :pass, kd: nil}

          kd = covering(expanded, key, mod) ->
            %{key: key, status: :divergence, kd: kd}

          true ->
            %{key: key, status: :missing, kd: nil}
        end
      end)

    phantoms =
      mirror_keys
      |> Enum.filter(fn {mod, _, _} -> ashpplan_module?(mod) end)
      |> Enum.reject(fn {m, f, a} -> Code.ensure_loaded?(m) and function_exported?(m, f, a) end)
      |> Enum.uniq()
      |> Enum.sort()

    %{cells: cells, phantoms: phantoms}
  end

  defp covering(expanded, key, mod) do
    Enum.find_value(expanded, fn {id, ms} ->
      if Enum.any?(ms, &(&1 == {:exact, key} or &1 == {:module, mod})), do: id
    end)
  end

  defp ashpplan_module?(mod) do
    s = Atom.to_string(mod)

    String.starts_with?(s, "Elixir.AshPPlan.") and
      not String.starts_with?(s, "Elixir.AshPPlan.MirrorSim")
  end

  ## ---- inventory derivation ----

  @doc "Public `{module, fun, arity}` inventory of `lib/ash_pplan`, sorted."
  @spec inventory() :: [key()]
  def inventory do
    {:ok, mods} = :application.get_key(:ash_pplan, :modules) |> ok_modules()

    mods
    |> Enum.filter(&inventory_module?/1)
    |> Enum.flat_map(&module_keys/1)
    |> Enum.sort()
  end

  defp ok_modules({:ok, mods}), do: {:ok, mods}
  defp ok_modules(_), do: {:ok, []}

  defp inventory_module?(mod) do
    s = Atom.to_string(mod)

    String.starts_with?(s, "Elixir.AshPPlan.") and
      not String.starts_with?(s, "Elixir.AshPPlan.MirrorSim") and
      not String.contains?(s, ".ProcessWorker") and
      Code.ensure_loaded?(mod) and under_lib?(mod)
  end

  # compile source must live under the repo lib/ dir
  defp under_lib?(mod) do
    case mod.module_info(:compile)[:source] do
      nil ->
        false

      src ->
        String.starts_with?(Path.expand(to_string(src)), Path.join(File.cwd!(), "lib") <> "/")
    end
  rescue
    _ -> false
  end

  defp generated_framework?(mod),
    do:
      function_exported?(mod, :__ash_resource__, 0) or
        function_exported?(mod, :__spark_dsl_config__, 0)

  defp module_keys(mod) do
    {mod_hidden, docs} = doc_info(mod)
    framework? = generated_framework?(mod)

    for {f, a} <- mod.__info__(:functions),
        not mod_hidden,
        f not in @generated,
        not String.starts_with?(Atom.to_string(f), "_"),
        doc_ok?(Map.get(docs, {f, a}), framework?),
        do: {mod, f, a}
  end

  # hidden docs are never inventory; on Ash/Spark modules only explicitly documented functions are
  defp doc_ok?(:hidden, _), do: false
  defp doc_ok?(doc, true), do: is_map(doc)
  defp doc_ok?(_, false), do: true

  defp doc_info(mod) do
    case Code.fetch_docs(mod) do
      {:docs_v1, _, _, _, mdoc, _, docs} ->
        {mdoc == :hidden,
         for({{:function, f, a}, _, _, d, _} <- docs, into: %{}, do: {{f, a}, d})}

      _ ->
        {false, %{}}
    end
  end

  @doc "Union of every mirror area's declared surfaces as `{module, fun, arity}`."
  @spec mirror_keys() :: [key()]
  def mirror_keys do
    AshPPlan.MirrorSim.Router.areas()
    |> Enum.reject(fn {name, _} -> name == "coverage" end)
    |> Enum.flat_map(fn {_name, mod} -> area_surfaces(mod) end)
    |> Enum.uniq()
  end

  defp area_surfaces(mod) do
    if Code.ensure_loaded?(mod) and function_exported?(mod, :surfaces, 0) do
      for %{module: m, fun: f, arity: a} <- mod.surfaces(), do: {m, f, a}
    else
      []
    end
  rescue
    _ -> []
  end

  @doc "Load the KD register from `path`; a missing file is an empty register."
  @spec load_register(Path.t()) :: {[kd()], [kd()]}
  def load_register(path \\ @register_path) do
    case File.read(path) do
      {:ok, text} -> parse_register(text)
      {:error, _} -> {[], []}
    end
  end

  @doc "Full report over the live tree."
  @spec report(Path.t()) :: map()
  def report(path \\ @register_path) do
    inv = inventory()
    {valid, invalid} = load_register(path)
    %{cells: cells, phantoms: phantoms} = classify(inv, mirror_keys(), valid)

    by = Enum.group_by(cells, & &1.status)
    count = fn s -> length(Map.get(by, s, [])) end

    covered =
      cells |> Enum.map(& &1.kd) |> Enum.reject(&is_nil/1) |> MapSet.new()

    %{
      total: length(cells),
      pass: count.(:pass),
      divergence: count.(:divergence),
      missing: count.(:missing),
      missing_cells: by |> Map.get(:missing, []) |> Enum.map(&fmt(&1.key)),
      divergence_cells:
        by |> Map.get(:divergence, []) |> Enum.map(&%{surface: fmt(&1.key), kd: &1.kd}),
      phantoms: Enum.map(phantoms, &fmt/1),
      invalid_kd_rows: Enum.map(invalid, & &1.id),
      stale_kd_rows: valid |> Enum.map(& &1.id) |> Enum.reject(&MapSet.member?(covered, &1)),
      ok: count.(:missing) == 0 and phantoms == []
    }
  end

  @doc "Render `Mod.fun/arity`."
  @spec fmt(key()) :: String.t()
  def fmt({m, f, a}), do: "#{inspect(m)}.#{f}/#{a}"

  ## ---- routes ----

  get "/report" do
    Json.send_json(conn, 200, report())
  end

  get "/inventory" do
    Json.send_json(conn, 200, %{"inventory" => Enum.map(inventory(), &fmt/1)})
  end

  get "/divergences" do
    {valid, invalid} = load_register()
    Json.send_json(conn, 200, %{"valid" => valid, "invalid" => invalid})
  end

  get "/missing" do
    r = report()
    Json.send_json(conn, 200, %{"missing" => r.missing_cells, "phantoms" => r.phantoms})
  end

  match _ do
    Json.refuse(
      conn,
      "unknown_route",
      "no coverage route #{conn.method} #{conn.request_path}",
      404
    )
  end

  @doc "Surfaces this area itself exposes (none of lib/ash_pplan)."
  @spec surfaces() :: [map()]
  def surfaces, do: []
end
