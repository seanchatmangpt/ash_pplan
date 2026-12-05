defmodule AshPPlan.MirrorSim.Ext09Test do
  use ExUnit.Case, async: false

  alias AshPPlan.MirrorSim.Ext09
  alias AshPPlan.MirrorSim.Server
  alias AshPPlan.Reactor.Middleware.Telemetry, as: Mw
  alias AshPPlan.Telemetry.Broadcaster
  alias AshPPlan.Telemetry.Emit.BufferingEmitter
  alias AshPPlan.Telemetry.Emit.Event, as: E
  alias AshPPlan.Telemetry.Event, as: Ev

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid)}
  end

  defp get(base, path) do
    {:ok, {{_, status, _}, _h, body}} =
      :httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary)

    {status, Jason.decode!(body)}
  end

  defp post(base, path, map) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> path), [], ~c"application/json", Jason.encode!(map)},
        [],
        body_format: :binary
      )

    {status, Jason.decode!(resp)}
  end

  defp roundtrip(term), do: term |> Jason.encode!() |> Jason.decode!()

  defp events_json do
    [
      %{"type" => "run_status_changed", "run_id" => "r1", "from" => "queued", "to" => "running"},
      %{"type" => "hazard_tripped", "run_id" => "r1", "hazard" => "overspend", "detail" => "x"},
      %{"type" => "lease_expired", "lease_id" => "l1", "owner" => "w1"}
    ]
  end

  defp build!(raw) do
    {:ok, ev} = Ext09.event_from(raw)
    ev
  end

  defp strip(env), do: Ext09.strip_clock(env)

  defp unique_name, do: {:global, {__MODULE__, make_ref()}}

  describe "middleware" do
    test "events/0 and prefixes/0 parity", %{base: base} do
      {200, body} = get(base, "/ext09/middleware")
      assert body == roundtrip(Ext09.middleware_json())
      assert body["events"] == roundtrip(Ext09.jsonable(Mw.events()))
      assert body["prefixes"] == roundtrip(Ext09.jsonable(Mw.prefixes()))
      assert ["ash_pplan", "reactor", "run", "start"] in body["events"]
    end
  end

  describe "child_spec" do
    test "broadcaster and emitter specs match the direct call", %{base: base} do
      {200, b} = get(base, "/ext09/child_spec/broadcaster")
      assert b == roundtrip(Ext09.spec_json(Broadcaster.child_spec([])))
      {200, e} = get(base, "/ext09/child_spec/emitter")
      assert e == roundtrip(Ext09.spec_json(BufferingEmitter.child_spec([])))
      assert e["start"]["module"] =~ "BufferingEmitter"
    end

    test "unknown child spec is a typed refusal", %{base: base} do
      assert {422, %{"refused" => true, "broken_term" => "unknown_child_spec"}} =
               get(base, "/ext09/child_spec/nope")
    end
  end

  describe "event inspect" do
    @emit_cases [
      %{"type" => "checkpoint_committed", "run_id" => "r", "store" => "s"},
      %{"type" => "run_status_changed", "run_id" => "r", "from" => "a", "to" => "b"},
      %{"type" => "hazard_tripped", "run_id" => "r", "hazard" => "h"},
      %{"type" => "lease_expired", "lease_id" => "l"},
      %{"type" => "receipt_observed", "run_id" => "r", "receipt_id" => "x"},
      %{"type" => "lease_granted", "lease_id" => "l"},
      %{"type" => "lease_released", "lease_id" => "l"},
      %{"type" => "invariant_refused", "run_id" => "r", "invariant" => "i"},
      %{"type" => "wal_integrity", "store" => "s", "run_id" => "r"}
    ]

    test "Emit.Event.type_of/1 and run_id_of/1 parity over both vocabularies", %{base: base} do
      for c <- @emit_cases do
        {200, body} = post(base, "/ext09/event/inspect", Map.put(c, "vocab", "emit"))
        ev = build!(c)
        assert body["type_of"] == roundtrip(Ext09.jsonable(E.type_of(ev)))
        assert body["run_id_of"] == roundtrip(Ext09.jsonable(E.run_id_of(ev)))
      end
    end

    test "Event.type_of/1, run_id_of/1, to_event/3 parity", %{base: base} do
      for c <- Enum.take(@emit_cases, 5) do
        req = Map.merge(c, %{"vocab" => "event", "topic" => "t1", "seq" => 7})
        {200, body} = post(base, "/ext09/event/inspect", req)
        ev = build!(c)
        assert body["type_of"] == roundtrip(Ext09.jsonable(Ev.type_of(ev)))
        assert body["run_id_of"] == roundtrip(Ext09.jsonable(Ev.run_id_of(ev)))

        direct = ev |> Ev.to_event("t1", 7) |> Map.delete(:emitted_at) |> Ext09.jsonable()
        assert body["to_event"] == roundtrip(direct)
        assert body["to_event"]["seq"] == 7
      end
    end

    test "typed refusals, never 500", %{base: base} do
      assert {422, %{"broken_term" => "not_in_vocabulary"}} =
               post(base, "/ext09/event/inspect", %{
                 "vocab" => "event",
                 "type" => "lease_granted",
                 "lease_id" => "l"
               })

      assert {422, %{"broken_term" => "invalid_seq"}} =
               post(base, "/ext09/event/inspect", %{
                 "vocab" => "event",
                 "type" => "lease_expired",
                 "lease_id" => "l",
                 "topic" => "t",
                 "seq" => 0
               })

      assert {422, %{"broken_term" => "unknown_event_type"}} =
               post(base, "/ext09/event/inspect", %{"vocab" => "emit", "type" => "zzz"})

      assert {422, %{"broken_term" => "unknown_vocab"}} =
               post(base, "/ext09/event/inspect", %{
                 "vocab" => "zzz",
                 "type" => "lease_expired",
                 "lease_id" => "l"
               })

      assert {422, %{"broken_term" => "missing_field"}} =
               post(base, "/ext09/event/inspect", %{"type" => "lease_expired"})

      assert {422, %{"broken_term" => "missing_field"}} =
               post(base, "/ext09/event/inspect", %{
                 "vocab" => "emit",
                 "type" => "run_status_changed",
                 "run_id" => "r"
               })
    end
  end

  describe "broadcaster scenario" do
    defp direct_broadcast(topic, raw_events) do
      name = unique_name()
      {:ok, srv} = Broadcaster.start_link(name: name)

      try do
        :ok = Broadcaster.subscribe(name, topic)
        Enum.each(raw_events, fn raw -> :ok = Broadcaster.broadcast(name, topic, build!(raw)) end)
        collect([])
      after
        GenServer.stop(srv)
      end
    end

    defp collect(acc) do
      receive do
        {:ash_pplan_telemetry, env} -> collect([env | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    test "named variant: sim envelopes == direct envelopes (minus emitted_at)", %{base: base} do
      {200, body} =
        post(base, "/ext09/broadcaster/scenario", %{
          "topic" => "run-1",
          "events" => events_json(),
          "variant" => "named"
        })

      direct = "run-1" |> direct_broadcast(events_json()) |> Enum.map(&Ext09.stable_envelope/1)
      assert Enum.map(body["received"], &strip/1) == roundtrip(direct)
      assert Enum.map(body["received"], & &1["seq"]) == [1, 2, 3]
      assert body["dropped"] == 0
    end

    test "default-name arities deliver the same envelopes", %{base: base} do
      {200, body} =
        post(base, "/ext09/broadcaster/scenario", %{
          "topic" => "run-2",
          "events" => events_json(),
          "variant" => "default"
        })

      direct = "run-2" |> direct_broadcast(events_json()) |> Enum.map(&Ext09.stable_envelope/1)
      assert Enum.map(body["received"], &strip/1) == roundtrip(direct)
      assert body["variant"] == "default"
    end

    test "unsubscribe_first yields no deliveries", %{base: base} do
      for variant <- ["named", "default"] do
        {200, body} =
          post(base, "/ext09/broadcaster/scenario", %{
            "topic" => "run-3",
            "events" => events_json(),
            "variant" => variant,
            "unsubscribe_first" => true
          })

        assert body["received"] == []
      end
    end

    test "a dead subscriber is counted as dropped", %{base: base} do
      {200, body} =
        post(base, "/ext09/broadcaster/scenario", %{
          "topic" => "run-4",
          "events" => events_json(),
          "variant" => "named",
          "drop_dead" => true
        })

      assert body["dropped"] >= 1
    end

    test "typed refusals, never 500", %{base: base} do
      path = "/ext09/broadcaster/scenario"

      assert {422, %{"broken_term" => "not_in_vocabulary"}} =
               post(base, path, %{
                 "topic" => "t",
                 "events" => [%{"type" => "lease_granted", "lease_id" => "l"}]
               })

      assert {422, %{"broken_term" => "missing_field"}} = post(base, path, %{"events" => []})

      assert {422, %{"broken_term" => "bad_events"}} =
               post(base, path, %{"topic" => "t", "events" => "x"})

      assert {422, %{"broken_term" => "unknown_variant"}} =
               post(base, path, %{"topic" => "t", "events" => [], "variant" => "zzz"})

      assert {422, %{"broken_term" => "bad_field"}} =
               post(base, path, %{"topic" => 5, "events" => []})
    end
  end

  describe "emitter scenario" do
    defp direct_emit(topic, raw_events, max \\ nil) do
      opts = [name: unique_name()]
      opts = if max, do: Keyword.put(opts, :max, max), else: opts
      {:ok, srv} = BufferingEmitter.start_link(opts)

      try do
        Enum.each(raw_events, fn raw ->
          :ok = BufferingEmitter.emit(build!(raw), topic: topic, server: srv)
        end)

        counts = BufferingEmitter.counts(srv)
        {counts, BufferingEmitter.drain(srv)}
      after
        GenServer.stop(srv)
      end
    end

    defp all_events do
      events_json() ++
        [
          %{"type" => "lease_granted", "lease_id" => "l2", "owner" => "o"},
          %{"type" => "wal_integrity", "store" => "s", "run_id" => "r9"}
        ]
    end

    test "behaviour mode parity (counts + envelopes)", %{base: base} do
      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t-emit",
          "events" => all_events(),
          "mode" => "behaviour",
          "variant" => "named"
        })

      {counts, drained} = direct_emit("t-emit", all_events())
      assert body["counts"]["buffered"] == counts.buffered
      assert body["counts"]["evicted"] == counts.evicted
      assert body["counts"]["by_type"] == roundtrip(Ext09.jsonable(counts.by_type))

      assert Enum.map(body["envelopes"], &strip/1) ==
               roundtrip(Enum.map(drained, &Ext09.stable_envelope/1))

      assert body["returns"] == List.duplicate("ok", 5)
      assert body["after_drain"] == %{"buffered" => 0, "evicted" => 0}
    end

    test "dispatch mode routes Emit.emit/2 through the configured impl", %{base: base} do
      before_env = Application.fetch_env(:ash_pplan, :emit_impl)

      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t-disp",
          "events" => all_events(),
          "mode" => "dispatch"
        })

      assert body["counts"]["buffered"] == 5
      assert Enum.map(body["envelopes"], & &1["seq"]) == [1, 2, 3, 4, 5]
      assert body["returns"] == List.duplicate("ok", 5)
      assert Application.fetch_env(:ash_pplan, :emit_impl) == before_env
    end

    test "Emit.emit/2 never raises: missing topic buffers nothing and returns ok", %{base: base} do
      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t",
          "events" => events_json(),
          "mode" => "dispatch",
          "omit_topic" => true
        })

      assert body["returns"] == ["ok", "ok", "ok"]
      assert body["counts"]["buffered"] == 0
      assert body["envelopes"] == []
    end

    test "noop impl buffers nothing", %{base: base} do
      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t",
          "events" => events_json(),
          "mode" => "noop"
        })

      assert body["returns"] == ["ok", "ok", "ok"]
      assert body["counts"]["buffered"] == 0
    end

    test "max bound evicts the oldest and matches the direct run", %{base: base} do
      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t-max",
          "events" => all_events(),
          "mode" => "behaviour",
          "max" => 2
        })

      {counts, drained} = direct_emit("t-max", all_events(), 2)
      assert body["counts"]["buffered"] == 2
      assert body["counts"]["evicted"] == 3
      assert counts.evicted == 3

      assert Enum.map(body["envelopes"], &strip/1) ==
               roundtrip(Enum.map(drained, &Ext09.stable_envelope/1))

      assert hd(body["envelopes"])["seq"] == 4
    end

    test "default-name start_link/0 variant", %{base: base} do
      case Process.whereis(BufferingEmitter) do
        nil ->
          {200, body} =
            post(base, "/ext09/emit/scenario", %{
              "topic" => "t-def",
              "events" => events_json(),
              "variant" => "default"
            })

          assert body["counts"]["buffered"] == 3
          assert Process.whereis(BufferingEmitter) == nil

        _pid ->
          assert {422, %{"broken_term" => "default_name_taken"}} =
                   post(base, "/ext09/emit/scenario", %{
                     "topic" => "t-def",
                     "events" => events_json(),
                     "variant" => "default"
                   })
      end
    end

    test "typed refusals, never 500", %{base: base} do
      path = "/ext09/emit/scenario"

      assert {422, %{"broken_term" => "unknown_event_type"}} =
               post(base, path, %{"topic" => "t", "events" => [%{"type" => "zzz"}]})

      assert {422, %{"broken_term" => "bad_event"}} =
               post(base, path, %{"topic" => "t", "events" => [%{"x" => 1}]})

      assert {422, %{"broken_term" => "unknown_variant"}} =
               post(base, path, %{"topic" => "t", "events" => [], "variant" => "zzz"})

      assert {422, %{"broken_term" => "missing_field"}} = post(base, path, %{"events" => []})
    end
  end

  test "surfaces/0 lists every assigned function" do
    listed = for %{module: m, fun: f, arity: a} <- Ext09.surfaces(), do: {m, f, a}
    assert length(listed) == 22

    assert Enum.all?(listed, fn {m, f, a} ->
             Code.ensure_loaded!(m)
             function_exported?(m, f, a)
           end)
  end
end
