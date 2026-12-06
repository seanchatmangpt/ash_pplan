defmodule AshPPlan.MirrorSim.Ext11Test do
  use ExUnit.Case, async: false

  alias AshPPlan.MirrorSim.Ext11, as: Sim
  alias AshPPlan.MirrorSim.Oban, as: SimOban
  alias AshPPlan.MirrorSim.Server
  alias AshPPlan.Reactor.GenericActionBridge, as: Bridge
  alias AshPPlan.Reactor.Middleware.Observation
  alias AshPPlan.Reactor.Middleware.Observation.Collector

  @deadline_ms 5_000

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, pid} = Server.start_link(port: 0)
    base = Server.base_url(pid)
    poll(deadline(), fn -> match?({200, _}, get(base, "/health")) end, "health")
    {:ok, base: base}
  end

  defp deadline, do: System.monotonic_time(:millisecond) + @deadline_ms

  defp poll(deadline, fun, what) do
    cond do
      fun.() -> :ok
      System.monotonic_time(:millisecond) > deadline -> flunk("poll timed out: #{what}")
      true -> poll(deadline, fun, what)
    end
  end

  defp get(base, path) do
    {:ok, {{_, status, _}, _h, body}} =
      :httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary)

    {status, decode(body)}
  end

  defp post(base, path, payload) do
    {:ok, {{_, status, _}, _h, body}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> path), [], ~c"application/json", Jason.encode!(payload)},
        [],
        body_format: :binary
      )

    {status, decode(body)}
  end

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, v} -> v
      _ -> body
    end
  end

  defp rt(term), do: term |> SimOban.jsonable() |> Jason.encode!() |> Jason.decode!()

  test "surfaces declared and listed by the router", %{base: base} do
    assert length(Sim.surfaces()) == 13
    assert {200, %{"mounted" => mounted}} = get(base, "/surfaces")
    assert Enum.any?(mounted, &(&1["area"] == "ext11"))
  end

  test "Observation.events/0 parity", %{base: base} do
    assert {200, %{"ok" => wire}} = get(base, "/ext11/observation/events")
    assert wire == rt(Observation.events())
    assert length(wire) == 7
  end

  test "Collector start/events/stop parity over a real scenario", %{base: base} do
    assert {200, %{"ok" => [[event, meas, meta]]}} =
             post(base, "/ext11/collector/scenario", %{"n" => 7})

    assert event == ["ash_pplan", "observation", "step", "start"]
    assert meas == %{"count" => 7}
    assert meta == %{"tag" => "ext11"}
    assert [[^event, ^meas, ^meta]] = Sim.collector_scenario(7) |> rt()
  end

  test "Collector.child_spec/1 parity", %{base: base} do
    assert {200, %{"ok" => wire}} = get(base, "/ext11/collector/child_spec?arg=abc")
    assert wire == rt(Collector.child_spec("abc"))
  end

  test "Collector scenario refusal", %{base: base} do
    assert {422, %{"refused" => true, "broken_term" => "invalid_n"}} =
             post(base, "/ext11/collector/scenario", %{"n" => "x"})
  end

  test "GenericActionBridge pure surfaces parity", %{base: base} do
    for {path, direct} <- [
          {"argument_names", Bridge.argument_names()},
          {"input_names", Bridge.input_names()},
          {"check_input_mapping", Bridge.check_input_mapping()},
          {"default_short_name", Bridge.default_short_name()}
        ] do
      assert {200, %{"ok" => wire}} = get(base, "/ext11/bridge/" <> path)
      assert wire == rt(direct), path
    end
  end

  test "Bridge.primary_key_matches?/2 parity and refusal", %{base: base} do
    id = Ash.UUID.generate()
    other = Ash.UUID.generate()

    for {l, r} <- [{id, id}, {id, other}] do
      direct = Bridge.primary_key_matches?(struct(Bridge, id: l), struct(Bridge, id: r))

      assert {200, %{"ok" => ^direct}} =
               post(base, "/ext11/bridge/primary_key_matches", %{"left" => l, "right" => r})
    end

    assert {422, %{"refused" => true, "broken_term" => "invalid_primary_keys"}} =
             post(base, "/ext11/bridge/primary_key_matches", %{"left" => 1, "right" => nil})
  end

  test "Charts.render parity for state, flow, default", %{base: base} do
    resource = AshPPlan.StateMachineIntegrationResource

    assert {200, %{"ok" => state}} = get(base, "/ext11/charts/render?resource=integration")
    assert {:ok, ^state} = AshPPlan.StateMachine.Charts.render(resource)

    assert {200, %{"ok" => state2}} =
             get(base, "/ext11/charts/render?resource=integration&type=state")

    assert state2 == state

    assert {200, %{"ok" => flow}} =
             get(base, "/ext11/charts/render?resource=integration&type=flow")

    assert {:ok, ^flow} = AshPPlan.StateMachine.Charts.render(resource, :flow)
  end

  test "Charts.render typed refusals", %{base: base} do
    assert {422, %{"refused" => true, "broken_term" => "unsupported_diagram_type"}} =
             get(base, "/ext11/charts/render?resource=integration&type=bogus")

    assert {422, %{"refused" => true, "broken_term" => "unknown_resource"}} =
             get(base, "/ext11/charts/render?resource=nope")

    case AshPPlan.StateMachine.Charts.render(AshPPlan.DescriptorFixtures.PlainResource) do
      {:ok, d} ->
        assert {200, %{"ok" => ^d}} = get(base, "/ext11/charts/render?resource=plain")

      {:error, %{reason: reason}} ->
        assert {422, %{"refused" => true, "broken_term" => bt}} =
                 get(base, "/ext11/charts/render?resource=plain")

        assert bt == to_string(reason)
    end
  end

  test "AshPPlan.Oban.describe/2 parity per activation", %{base: base} do
    resource = AshPPlan.ObanIntegrationResource
    {:ok, acts} = AshPPlan.Oban.activations(resource)
    assert acts != []

    structs = AshOban.Info.oban_triggers_and_scheduled_actions(resource)

    for s <- structs do
      assert {200, %{"ok" => wire}} =
               get(base, "/ext11/oban/describe?name=#{s.name}")

      assert wire == rt(AshPPlan.Oban.describe(resource, s))
      assert wire["name"] == Atom.to_string(s.name)
    end
  end

  test "Oban.describe/2 typed refusals", %{base: base} do
    assert {422, %{"refused" => true, "broken_term" => "unknown_resource_or_activation"}} =
             get(base, "/ext11/oban/describe?name=__nope__")

    assert {422, %{"refused" => true}} =
             get(base, "/ext11/oban/describe?resource=Nope&name=x")
  end

  test "unknown route is a typed 404, never 500", %{base: base} do
    assert {404, %{"refused" => true, "broken_term" => "unknown_route"}} =
             get(base, "/ext11/nope")
  end
end
