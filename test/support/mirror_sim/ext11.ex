defmodule AshPPlan.MirrorSim.Ext11 do
  @moduledoc """
  Mirror-sim area `/ext11/*`: closes KD rows for `Reactor.Middleware.Observation`,
  its `Collector`, `Reactor.GenericActionBridge`, `StateMachine.Charts` and
  `AshPPlan.Oban.describe/2`.

  Non-JSON-able inputs (AshOban structs, records, collector pids) are built
  server-side from allowlisted names; outcomes are rendered with
  `AshPPlan.MirrorSim.Oban.jsonable/1`. Real collaborators only, no fakes.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.MirrorSim.Oban, as: SimOban
  alias AshPPlan.Reactor.GenericActionBridge, as: Bridge
  alias AshPPlan.Reactor.Middleware.Observation
  alias AshPPlan.Reactor.Middleware.Observation.Collector
  alias AshPPlan.StateMachine.Charts

  @chart_resources %{
    "integration" => AshPPlan.StateMachineIntegrationResource,
    "plain" => AshPPlan.DescriptorFixtures.PlainResource
  }

  @oban_resources %{
    "AshPPlan.ObanIntegrationResource" => AshPPlan.ObanIntegrationResource,
    "AshPPlan.DescriptorFixtures.PlainResource" => AshPPlan.DescriptorFixtures.PlainResource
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
      %{module: Charts, fun: :render, arity: 2, route: "/ext11/charts/render"},
      %{module: AshPPlan.Oban, fun: :describe, arity: 2, route: "/ext11/oban/describe"}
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
    SimOban.jsonable(events)
  end

  get "/observation/events" do
    Json.send_json(conn, 200, %{"ok" => SimOban.jsonable(Observation.events())})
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
    Json.send_json(conn, 200, %{"ok" => SimOban.jsonable(Collector.child_spec(arg))})
  end

  get "/bridge/argument_names" do
    Json.send_json(conn, 200, %{"ok" => SimOban.jsonable(Bridge.argument_names())})
  end

  get "/bridge/input_names" do
    Json.send_json(conn, 200, %{"ok" => SimOban.jsonable(Bridge.input_names())})
  end

  get "/bridge/check_input_mapping" do
    Json.send_json(conn, 200, %{"ok" => SimOban.jsonable(Bridge.check_input_mapping())})
  end

  get "/bridge/default_short_name" do
    Json.send_json(conn, 200, %{"ok" => SimOban.jsonable(Bridge.default_short_name())})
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

  get "/oban/describe" do
    rname = conn.params["resource"] || "AshPPlan.ObanIntegrationResource"
    aname = conn.params["name"]

    with {:ok, resource} <- Map.fetch(@oban_resources, rname),
         {:ok, activation} <- find_activation(resource, aname) do
      Json.send_json(conn, 200, %{
        "ok" => SimOban.jsonable(AshPPlan.Oban.describe(resource, activation))
      })
    else
      :error -> Json.refuse(conn, "unknown_resource_or_activation", "#{rname}/#{inspect(aname)}")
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
    do: Json.refuse(conn, reason, SimOban.jsonable(Map.delete(err, :reason)) |> Json.encode!())

  defp chart_result(conn, {:error, other}),
    do: Json.refuse(conn, "error", inspect(other, limit: 20))

  defp find_activation(resource, name) when is_binary(name) do
    case Code.ensure_loaded(AshOban.Info) do
      {:module, _} ->
        resource
        |> AshOban.Info.oban_triggers_and_scheduled_actions()
        |> Enum.find(&(Atom.to_string(&1.name) == name))
        |> case do
          nil -> :error
          act -> {:ok, act}
        end

      _ ->
        :error
    end
  rescue
    _ -> :error
  end

  defp find_activation(_resource, _name), do: :error
end
