defmodule AshPPlan.MirrorSim.Ext10Test do
  @moduledoc """
  Wire courts for `/ext10`: process-evidence surfaces (KD-16..KD-19). Each court drives the real
  adapters over a real Bandit socket and compares with a direct call on the same inputs
  (JSON round trip), plus typed 422 refusals. No mocks; no sleeps.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.MirrorSim.{Ext10, Server}
  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.{AshEx4pm, Ex4pm, Xaas}
  alias AshPPlan.ProcessEvidence.Event, as: PEvent

  # One real Bandit socket for the whole module; every court is stateless over HTTP.
  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    {:ok, base: Server.base_url(pid)}
  end

  defp http(method, base, path, body \\ nil) do
    url = String.to_charlist(base <> path)

    req =
      case method do
        :get -> {url, []}
        :post -> {url, [], ~c"application/json", body}
      end

    {:ok, {{_, status, _}, _h, resp}} = :httpc.request(method, req, [], body_format: :binary)
    {status, Jason.decode!(resp)}
  end

  defp post(base, path, map), do: http(:post, base, path, Jason.encode!(map))

  defp rt(term), do: term |> Jason.encode!() |> Jason.decode!()

  defp wire_events do
    [
      %{
        "id" => "e1",
        "activity" => "task_attempted",
        "timestamp" => "2026-09-30T00:00:00Z",
        "objects" => [["WorkflowRun", "run:1", "run"], ["Capability", "cap:x", "capability"]],
        "attributes" => %{"task" => "t", "n" => 3},
        "subject_id" => "ni:///sha-512;abc"
      },
      %{
        "id" => "e2",
        "activity" => "task_succeeded",
        "timestamp" => "2026-09-30T00:00:01Z",
        "objects" => [["WorkflowRun", "run:1", "run"]],
        "attributes" => %{"task" => "t"},
        "subject_id" => nil
      }
    ]
  end

  defp direct_events do
    for m <- wire_events() do
      {:ok, dt, _} = DateTime.from_iso8601(m["timestamp"])

      %PEvent{
        id: m["id"],
        activity: m["activity"],
        timestamp: dt,
        objects: Enum.map(m["objects"], fn [t, i, q] -> {t, i, q} end),
        attributes: m["attributes"],
        subject_id: m["subject_id"]
      }
    end
  end

  defp event_proj(e) do
    %{
      "id" => e.id,
      "activity" => e.activity,
      "timestamp" => DateTime.to_iso8601(e.timestamp),
      "objects" => Enum.map(e.objects, fn {t, i, q} -> [t, i, q] end),
      "attributes" => e.attributes,
      "subject_id" => e.subject_id
    }
  end

  defp wire_receipt(status \\ "succeeded") do
    %{
      "plan_iri" => "urn:plan:1",
      "run_id" => "r7",
      "status" => status,
      "started_at" => "2026-09-30T00:00:00Z",
      "finished_at" => "2026-09-30T00:00:05Z"
    }
  end

  defp direct_receipt(status) do
    %ExecutionReceipt{
      plan_iri: "urn:plan:1",
      run_id: "r7",
      status: status,
      started_at: ~U[2026-09-30 00:00:00Z],
      finished_at: ~U[2026-09-30 00:00:05Z],
      duration_us: 0,
      outcome_digest: "ni:///sha-512;mirror-sim"
    }
  end

  defp assert_refused(resp, term) do
    assert %{"refused" => true, "broken_term" => ^term} = resp
  end

  test "surfaces/0 lists every KD-16..19 function" do
    declared = MapSet.new(Ext10.surfaces(), &{&1.module, &1.fun, &1.arity})

    for {m, f, a} <- [
          {ProcessEvidence, :events_from_receipt, 2},
          {ProcessEvidence, :events_from_receipt, 3},
          {Xaas, :to_row, 1},
          {Xaas, :to_ndjson_line, 1},
          {Ex4pm, :available?, 0},
          {Ex4pm, :to_events, 1},
          {Ex4pm, :to_events, 2},
          {Ex4pm, :to_event_log, 1},
          {Ex4pm, :to_event_log, 2},
          {AshEx4pm, :activities, 1},
          {AshEx4pm, :available?, 0},
          {AshEx4pm, :envelope, 1},
          {AshEx4pm, :envelope, 2},
          {AshEx4pm, :ex4pm_available?, 0},
          {AshEx4pm, :ingest, 1},
          {AshEx4pm, :ingest, 2},
          {AshEx4pm, :validate, 1},
          {AshEx4pm, :validate, 2}
        ] do
      assert MapSet.member?(declared, {m, f, a}), "missing #{inspect({m, f, a})}"
    end
  end

  describe "ProcessEvidence.events_from_receipt" do
    test "arity 3 parity with direct call", %{base: base} do
      tasks = [
        %{"id" => "t1", "capability" => "File.Write"},
        %{"id" => "t2", "capability" => "X"}
      ]

      body = %{
        "receipt" => wire_receipt(),
        "subject" => %{"id" => "ni:///sha-512;abc"},
        "tasks" => tasks,
        "realizations" => %{"t1" => "file_write"}
      }

      assert {200, %{"events" => got}} = post(base, "/ext10/pe/events_from_receipt", body)

      direct =
        ProcessEvidence.events_from_receipt(
          direct_receipt(:succeeded),
          %{id: "ni:///sha-512;abc"},
          tasks: [%{id: "t1", capability: "File.Write"}, %{id: "t2", capability: "X"}],
          realizations: %{"t1" => "file_write"}
        )

      assert got == rt(Enum.map(direct, &event_proj/1))

      assert Enum.map(got, & &1["activity"]) ==
               ["task_attempted", "task_succeeded", "task_attempted", "task_succeeded"]
    end

    test "failed_task halts later tasks", %{base: base} do
      body = %{
        "receipt" => wire_receipt(),
        "subject" => %{"id" => "s"},
        "tasks" => [%{"id" => "t1"}, %{"id" => "t2"}],
        "failed_task" => "t1"
      }

      assert {200, %{"events" => got}} = post(base, "/ext10/pe/events_from_receipt", body)
      assert Enum.map(got, & &1["activity"]) == ["task_attempted", "task_failed"]
    end

    test "arity 2 (no opts) yields no events, as direct", %{base: base} do
      body = %{"receipt" => wire_receipt(), "subject" => %{"id" => "s"}}
      assert {200, %{"events" => []}} = post(base, "/ext10/pe/events_from_receipt", body)
      assert [] == ProcessEvidence.events_from_receipt(direct_receipt(:succeeded), %{id: "s"})
    end

    test "typed refusals", %{base: base} do
      {422, r} =
        post(base, "/ext10/pe/events_from_receipt", %{"receipt" => wire_receipt("bogus")})

      assert_refused(r, "bad_receipt")

      {422, r} = post(base, "/ext10/pe/events_from_receipt", %{})
      assert_refused(r, "bad_receipt")

      {422, r} =
        post(base, "/ext10/pe/events_from_receipt", %{
          "receipt" => wire_receipt(),
          "tasks" => "nope"
        })

      assert_refused(r, "bad_tasks")
    end
  end

  describe "Xaas" do
    test "to_row parity", %{base: base} do
      assert {200, got} = post(base, "/ext10/xaas/row", %{"events" => wire_events()})
      assert {:ok, row} = Xaas.to_row(direct_events())
      assert got == rt(row)
      assert length(got["ocel:events"]) == 2
      assert Enum.any?(got["ocel:objects"], &(&1["id"] == "subject:ni:///sha-512;abc"))
    end

    test "to_ndjson_line parity", %{base: base} do
      assert {200, %{"line" => line}} =
               post(base, "/ext10/xaas/ndjson", %{"events" => wire_events()})

      assert {:ok, direct} = Xaas.to_ndjson_line(direct_events())
      assert Jason.decode!(line) == Jason.decode!(direct)
      assert String.ends_with?(line, "\n")
    end

    test "empty event id refused with typed term", %{base: base} do
      bad = [Map.put(hd(wire_events()), "id", "")]
      assert {422, r} = post(base, "/ext10/xaas/row", %{"events" => bad})
      assert_refused(r, "missing_identifier")
      assert {422, r} = post(base, "/ext10/xaas/ndjson", %{"events" => bad})
      assert_refused(r, "missing_identifier")
      assert {422, r} = post(base, "/ext10/xaas/row", %{})
      assert_refused(r, "missing_field")
    end
  end

  describe "Ex4pm adapter" do
    test "available? parity", %{base: base} do
      assert {200, %{"available" => got}} = http(:get, base, "/ext10/ex4pm/available")
      assert got == Ex4pm.available?()
    end

    test "to_events parity", %{base: base} do
      assert {200, %{"events" => got}} =
               post(base, "/ext10/ex4pm/to_events", %{"events" => wire_events()})

      assert {:ok, evs} = Ex4pm.to_events(direct_events())
      assert Enum.map(got, & &1["id"]) == Enum.map(evs, & &1.id)
      assert Enum.map(got, & &1["object_ids"]) == Enum.map(evs, & &1.object_ids)
      assert Enum.map(got, & &1["activity"]) == Enum.map(evs, & &1.activity)
      assert hd(got)["attributes"]["subject_id"] == "ni:///sha-512;abc"
    end

    test "to_event_log parity", %{base: base} do
      assert {200, got} = post(base, "/ext10/ex4pm/to_event_log", %{"events" => wire_events()})
      assert {:ok, log} = Ex4pm.to_event_log(direct_events())
      assert got["metadata"]["event_count"] == log.metadata.event_count
      assert got["metadata"]["object_count"] == log.metadata.object_count
      assert Enum.map(got["objects"], & &1["id"]) == log.objects |> Map.keys() |> Enum.sort()
    end

    test "available: false refused as unsupported", %{base: base} do
      for path <- ["/ext10/ex4pm/to_events", "/ext10/ex4pm/to_event_log"] do
        assert {422, r} = post(base, path, %{"events" => wire_events(), "available" => false})
        assert_refused(r, "unsupported")
      end

      assert {422, r} = post(base, "/ext10/ex4pm/to_events", %{"events" => [%{"id" => 1}]})
      assert_refused(r, "bad_event")
    end
  end

  describe "AshEx4pm adapter" do
    defp ctx_wire do
      %{
        "subject" => %{"id" => "ni:///sha-512;abc", "workflow" => "wf", "digest" => "abc"},
        "task" => "t",
        "realization" => %{
          "capability" => "File.Write",
          "provider" => "file",
          "adapter" => "reactor_file",
          "op" => "file_write"
        },
        "authority" => "construct",
        "evidence" => %{"receipt" => "r1"}
      }
    end

    defp ctx_direct do
      [
        subject: %{id: "ni:///sha-512;abc", workflow: "wf", digest: "abc"},
        task: "t",
        realization: %{
          capability: "File.Write",
          provider: "file",
          binding: %{adapter: "reactor_file", op: "file_write"}
        },
        authority: "construct",
        evidence: %{"receipt" => "r1"}
      ]
    end

    test "availability predicates parity", %{base: base} do
      assert {200, %{"available" => a}} = http(:get, base, "/ext10/ashex4pm/available")
      assert a == AshEx4pm.available?()
      assert {200, %{"available" => b}} = http(:get, base, "/ext10/ashex4pm/ex4pm_available")
      assert b == AshEx4pm.ex4pm_available?()
      assert AshEx4pm.available?()
    end

    test "envelope arity 1 and 2 parity (sequence is wall-clock, dropped)", %{base: base} do
      assert {200, got1} = post(base, "/ext10/ashex4pm/envelope", %{"events" => wire_events()})

      assert Map.delete(got1, "sequence") ==
               direct_events() |> AshEx4pm.envelope() |> Map.delete("sequence") |> rt()

      body = %{"events" => wire_events(), "ctx" => ctx_wire()}
      assert {200, got2} = post(base, "/ext10/ashex4pm/envelope", body)

      assert Map.delete(got2, "sequence") ==
               direct_events()
               |> AshEx4pm.envelope(ctx_direct())
               |> Map.delete("sequence")
               |> rt()

      assert got2["objects"]["ni:///sha-512;abc"]["type"] == "WorkflowSubject"
    end

    test "validate arity 1 and 2 admit through real Ex4pm.OCEL", %{base: base} do
      assert {:ok, v} = AshEx4pm.validate(direct_events())

      assert {200, %{"ok" => true, "schema" => "ash_ex4pm/1", "event_count" => n}} =
               post(base, "/ext10/ashex4pm/validate", %{"events" => wire_events()})

      assert n == length(v.events)

      assert {200, %{"ok" => true}} =
               post(base, "/ext10/ashex4pm/validate", %{
                 "events" => wire_events(),
                 "ctx" => ctx_wire()
               })
    end

    test "ingest arity 1 and 2 parity (store/miner nil)", %{base: base} do
      opts = [ingest_opts: [store: nil, miner: nil]]
      assert {:ok, d1} = AshEx4pm.ingest(direct_events(), opts)

      assert {200, g1} = post(base, "/ext10/ashex4pm/ingest", %{"events" => wire_events()})
      assert g1["status"] == to_string(d1.status)
      assert g1["event_count"] == d1.event_count
      assert g1["object_count"] == d1.object_count
      assert g1["subject_hash"] == d1.subject_hash

      assert {:ok, d2} = AshEx4pm.ingest(direct_events(), ctx_direct() ++ opts)

      assert {200, g2} =
               post(base, "/ext10/ashex4pm/ingest", %{
                 "events" => wire_events(),
                 "ctx" => ctx_wire()
               })

      assert g2["subject_hash"] == d2.subject_hash
      assert g2["status"] == "ingested"
    end

    # First introspection of the Ash resource + module-existence probes measured 0.28s.
    @tag :slow
    test "activities of a real ex4pm resource, and typed refusals", %{base: base} do
      assert {200, %{"activities" => acts}} =
               post(base, "/ext10/ashex4pm/activities", %{
                 "resource" => "AshPPlan.MirrorSim.Ext10.Thing"
               })

      assert {:ok, direct} = AshEx4pm.activities(Ext10.Thing)

      assert acts ==
               Enum.map(direct, &%{"name" => to_string(&1.name), "on" => to_string(&1.on)})

      assert [%{"name" => "thing_created", "on" => "create"}] = acts

      assert {422, r} =
               post(base, "/ext10/ashex4pm/activities", %{"resource" => "AshPPlan.Realization"})

      assert_refused(r, "not_an_ex4pm_resource")

      assert {422, r} =
               post(base, "/ext10/ashex4pm/activities", %{"resource" => "No.Such.Module.Ext10"})

      assert_refused(r, "unknown_resource")

      assert {422, r} = post(base, "/ext10/ashex4pm/activities", %{})
      assert_refused(r, "missing_field")
    end

    test "bad input is refused, never 500", %{base: base} do
      assert {422, r} = post(base, "/ext10/ashex4pm/envelope", %{})
      assert_refused(r, "missing_field")

      assert {422, r} =
               post(base, "/ext10/ashex4pm/validate", %{"events" => wire_events(), "ctx" => 5})

      assert_refused(r, "bad_ctx")
    end
  end
end

defmodule AshPPlan.MirrorSim.Ext11Test do
  use ExUnit.Case, async: true

  alias AshPPlan.MirrorSim.Ext11, as: Sim
  alias AshPPlan.MirrorSim.Run, as: SimRun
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

  defp rt(term), do: term |> SimRun.jsonable() |> Jason.encode!() |> Jason.decode!()

  test "surfaces declared and listed by the router", %{base: base} do
    assert length(Sim.surfaces()) == 12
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

  test "unknown route is a typed 404, never 500", %{base: base} do
    assert {404, %{"refused" => true, "broken_term" => "unknown_route"}} =
             get(base, "/ext11/nope")
  end
end

defmodule AshPPlan.MirrorSim.Ext12Test do
  @moduledoc """
  Wire courts for mirror-sim lane Ext12 (HTN, FOND strict_sort, Differential.compare,
  PolicySupervisor.Offers). Every court talks to the real listening socket (`:httpc`)
  and compares the response with a direct call into the real library on the same inputs.
  No doubles; no sleeps.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.FOND.{Differential, Subject}
  alias AshPPlan.FOND.PolicySupervisor.Offers
  alias AshPPlan.HTN
  alias AshPPlan.MirrorSim.{Ext12, Fond, Server}
  alias AshPPlan.Workflow.Model

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid)}
  end

  setup %{base: base} do
    Process.put(:mirror_base, base)
    :ok
  end

  # -- wire helpers -------------------------------------------------------------

  defp post_raw(path, raw) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(Process.get(:mirror_base) <> path), [], ~c"application/json", raw},
        [],
        body_format: :binary
      )

    {status, resp}
  end

  defp post(path, map) do
    {status, resp} = post_raw("/ext12" <> path, Jason.encode!(map))
    {status, Jason.decode!(resp)}
  end

  defp norm(term), do: Fond.normalize(term)

  # Parity against a direct {:ok, v} | {:error, e} result.
  defp parity(path, body, direct) do
    {status, resp} = post(path, body)

    case direct do
      {:ok, v} ->
        assert {path, status, resp["ok"]} == {path, 200, norm(v)}

      {:error, e} ->
        assert {path, status} == {path, 422}
        assert resp["detail"] == norm(e)
    end

    resp
  end

  defp refused(path, body, term) do
    {status, resp} = post(path, body)
    assert {path, status} == {path, 422}
    assert resp["refused"] == true
    assert resp["broken_term"] == term
    resp
  end

  defp parity_refused(path, body, direct, term) do
    resp = parity(path, body, direct)
    assert resp["refused"] == true
    assert resp["broken_term"] == term
    resp
  end

  # -- fixtures -----------------------------------------------------------------

  @transitions %{
    pending: %{attempt: [:pending, :succeeded], fast: [:succeeded]},
    succeeded: %{}
  }

  defp fond_wire do
    %{"transitions" => Fond.enc(@transitions), "goals" => ["succeeded"]}
  end

  defp fond_domain do
    {:ok, d} = FOND.new(@transitions, [:succeeded])
    d
  end

  defp o1,
    do: %{
      provider: "p1",
      policy: %{pending: :attempt},
      mode: :strong_cyclic,
      cost: 1,
      authority: :none
    }

  defp o2,
    do: %{provider: "p2", policy: %{pending: :fast}, mode: :strong, cost: 5, authority: :none}

  defp o3,
    do: %{provider: "p3", policy: %{pending: :fast}, mode: :strong, cost: 0, authority: :select}

  defp stub_hddl do
    {:ok, model} =
      Model.new(
        name: "stub_wf",
        goal: "stub_wf",
        tasks: [[id: :only_task, capability: "C", depends_on: []]],
        methods: []
      )

    {:ok, text} = AshPPlan.workflow_project(model, :hddl)
    text
  end

  @stub_problem "(define (problem p) (:domain wf-stub_wf))"

  defp wf_tasks_wire do
    [
      %{"id" => "a", "capability" => "C", "depends_on" => []},
      %{"id" => "b", "capability" => "C", "depends_on" => ["a"]}
    ]
  end

  defp wf_direct(name, tasks, methods, opts) do
    with {:ok, model} <- Model.new(name: name, goal: name, tasks: tasks, methods: methods) do
      case HTN.from_workflow(model, opts) do
        {:ok, d, roots} -> {:ok, %{domain: d, roots: roots}}
        {:error, _} = err -> err
      end
    end
  end

  defp plan_problem do
    %{
      "actions" => [
        %{"name" => "a", "preconditions" => ["p"], "add_list" => ["q"]},
        %{"name" => "b", "preconditions" => ["q"], "add_list" => ["r"]}
      ],
      "methods" => [%{"id" => "m", "task" => "t", "subtasks" => ["a", "b"]}],
      "tasks" => ["t"],
      "initial_state" => ["p"]
    }
  end

  # -- surfaces -------------------------------------------------------------------

  describe "surfaces" do
    test "every declared surface is an exported function of its module" do
      for %{module: mod, fun: fun, arity: arity} <- Ext12.surfaces() do
        assert Code.ensure_loaded?(mod), "#{inspect(mod)} not loaded"
        assert function_exported?(mod, fun, arity), "#{inspect(mod)}.#{fun}/#{arity} missing"
      end
    end

    test "declares the 21 KD surfaces" do
      assert length(Ext12.surfaces()) == 21
    end

    test "every route answers 200/422 on an empty body and never 5xx on garbage" do
      routes = Ext12.surfaces() |> Enum.map(& &1.route) |> Enum.uniq()

      for route <- routes do
        {status, resp} = post_raw(route, "{}")
        assert status in [200, 422], "#{route} -> #{status}"
        refute Jason.decode!(resp)["broken_term"] == "unknown_route", route

        for raw <- [~s({"x":5}), "[1,2]", ~s("str"), "null", "{bad"] do
          {st, _} = post_raw(route, raw)
          assert st in 200..499, "#{route} #{raw} -> #{st}"
        end
      end
    end

    test "unknown ext12 route is a typed 404" do
      {404, resp} = post_raw("/ext12/no_such", "{}")
      assert Jason.decode!(resp)["broken_term"] == "unknown_route"
    end
  end

  # -- HTN.Action / HTN.Method -------------------------------------------------

  describe "Action.new/1 and Method.new/1" do
    test "Action.new parity" do
      attrs = %{"name" => "a", "preconditions" => ["p"], "add_list" => ["q"], "cost" => 2}
      resp = parity("/htn/action_new", %{"action" => attrs}, {:ok, HTN.Action.new(attrs)})
      assert resp["ok"]["cost"] == 2.0
      assert resp["ok"]["add_list"] == ["q"]
    end

    test "Action.new without a name is a typed refusal" do
      refused("/htn/action_new", %{"action" => %{}}, "bad_input")
    end

    test "Method.new parity" do
      attrs = %{"id" => "m", "task" => "t", "subtasks" => ["a"], "preconditions" => ["p"]}
      resp = parity("/htn/method_new", %{"method" => attrs}, {:ok, HTN.Method.new(attrs)})
      assert resp["ok"]["subtasks"] == ["a"]
      assert resp["ok"]["preconditions"] == ["p"]
    end

    test "Method.new without an id is a typed refusal" do
      refused("/htn/method_new", %{"method" => %{"task" => "t"}}, "bad_input")
    end
  end

  # -- HTN.from_workflow --------------------------------------------------------

  describe "from_workflow/1,2" do
    test "arity 1 parity" do
      body = %{
        "workflow" => %{
          "name" => "wf12",
          "goal" => "wf12",
          "tasks" => wf_tasks_wire(),
          "methods" => []
        }
      }

      direct =
        wf_direct(
          "wf12",
          [
            [id: "a", capability: "C", depends_on: []],
            [id: "b", capability: "C", depends_on: ["a"]]
          ],
          [],
          []
        )

      resp = parity("/htn/from_workflow", body, direct)
      assert Map.keys(resp["ok"]["domain"]["actions"]) |> Enum.sort() == ["a", "b"]
    end

    test "arity 2 (task_effects) parity and the effect is visible" do
      opts = %{"task_effects" => %{"a" => ["x"]}}

      body = %{
        "workflow" => %{
          "name" => "wf12",
          "goal" => "wf12",
          "tasks" => wf_tasks_wire(),
          "methods" => []
        },
        "opts" => opts
      }

      direct =
        wf_direct(
          "wf12",
          [
            [id: "a", capability: "C", depends_on: []],
            [id: "b", capability: "C", depends_on: ["a"]]
          ],
          [],
          task_effects: %{"a" => ["x"]}
        )

      resp = parity("/htn/from_workflow", body, direct)
      assert "x" in resp["ok"]["domain"]["actions"]["a"]["add_list"]
    end

    test "cyclic methods are a typed refusal with parity" do
      body = %{
        "workflow" => %{
          "name" => "cyc",
          "goal" => "cyc",
          "tasks" => [],
          "methods" => [
            %{"id" => "m1", "task" => "r", "subtasks" => ["s"]},
            %{"id" => "m2", "task" => "s", "subtasks" => ["r"]}
          ]
        }
      }

      direct =
        wf_direct(
          "cyc",
          [],
          [[id: "m1", task: "r", subtasks: ["s"]], [id: "m2", task: "s", subtasks: ["r"]]],
          []
        )

      parity_refused("/htn/from_workflow", body, direct, "cyclic_methods")
    end

    test "garbage workflow is a typed refusal" do
      refused("/htn/from_workflow", %{"workflow" => 5}, "invalid_workflow_attrs")
    end
  end

  # -- HTN.hddl_solve -----------------------------------------------------------

  describe "hddl_solve/2,3,4" do
    test "arity 4: native stub problem refused, allow_stub admitted, both with parity" do
      text = stub_hddl()

      refusal =
        parity(
          "/htn/hddl_solve",
          %{
            "domain" => text,
            "problem" => @stub_problem,
            "limits" => nil,
            "opts" => %{"engine" => "native"}
          },
          HTN.hddl_solve(text, @stub_problem, nil, engine: :native)
        )

      assert refusal["broken_term"] == "invalid_problem_file"

      ok =
        parity(
          "/htn/hddl_solve",
          %{
            "domain" => text,
            "problem" => @stub_problem,
            "limits" => nil,
            "opts" => %{"engine" => "native", "allow_stub_problem" => true}
          },
          HTN.hddl_solve(text, @stub_problem, nil, engine: :native, allow_stub_problem: true)
        )

      assert ok["ok"]["status"] == "solved"
      assert ok["ok"]["problem_file_used"] == false
    end

    @tag :slow
    test "arities 2 and 3 parity" do
      text = stub_hddl()

      for {body, direct} <- [
            {%{"domain" => text, "problem" => @stub_problem, "limits" => nil},
             HTN.hddl_solve(text, @stub_problem, nil)},
            {%{"domain" => text, "problem" => @stub_problem}, HTN.hddl_solve(text, @stub_problem)}
          ] do
        parity("/htn/hddl_solve", body, direct)
      end
    end

    test "unparseable problem is a typed refusal with parity" do
      body = %{
        "domain" => "(define (domain d))",
        "problem" => "(define (problem p) (:domain",
        "limits" => nil,
        "opts" => %{"engine" => "native"}
      }

      parity_refused(
        "/htn/hddl_solve",
        body,
        HTN.hddl_solve("(define (domain d))", "(define (problem p) (:domain", nil,
          engine: :native
        ),
        "invalid_problem_file"
      )
    end

    test "non-string domain and unsupported opts are typed bad_input" do
      refused("/htn/hddl_solve", %{"domain" => 5, "problem" => "x"}, "bad_input")

      refused(
        "/htn/hddl_solve",
        %{"domain" => "a", "problem" => "b", "opts" => %{"bogus" => 1}},
        "bad_input"
      )
    end
  end

  # -- HTN.hierarchical_plan ----------------------------------------------------

  describe "hierarchical_plan/1,2,3" do
    test "arity 3 (native backend) parity and plan content" do
      problem = plan_problem()

      resp =
        parity(
          "/htn/hierarchical_plan",
          %{"problem" => problem, "limits" => nil, "opts" => %{"backend" => "native"}},
          HTN.hierarchical_plan(problem, nil, backend: :native)
        )

      assert resp["ok"]["plan"] == ["a", "b"]
    end

    @tag :slow
    test "arities 1 and 2 parity" do
      problem = plan_problem()

      for {body, direct} <- [
            {%{"problem" => problem, "limits" => nil}, HTN.hierarchical_plan(problem, nil)},
            {%{"problem" => problem}, HTN.hierarchical_plan(problem)}
          ] do
        parity("/htn/hierarchical_plan", body, direct)
      end
    end

    test "unmet precondition is a typed refusal with parity" do
      problem = Map.put(plan_problem(), "initial_state", [])

      parity_refused(
        "/htn/hierarchical_plan",
        %{"problem" => problem, "limits" => nil, "opts" => %{"backend" => "native"}},
        HTN.hierarchical_plan(problem, nil, backend: :native),
        "preconditions_not_met"
      )
    end

    test "non-map problem is typed bad_input" do
      refused("/htn/hierarchical_plan", %{"problem" => 5}, "bad_input")
    end
  end

  # -- FOND.strict_sort ---------------------------------------------------------

  describe "FOND.strict_sort/1" do
    test "parity and canonical spelling" do
      terms = [3, 1.0, 1, "b", "a", 2.5, 1]
      {200, resp} = post("/fond/strict_sort", %{"terms" => terms})
      decoded = terms |> Jason.encode!() |> Jason.decode!()
      assert resp["value"] == norm(FOND.strict_sort(decoded))
      assert resp["value"] == [1, 2.5, 3, "a", "b"]
    end

    test "non-list terms are typed bad_input" do
      refused("/fond/strict_sort", %{"terms" => 5}, "bad_input")
    end
  end

  # -- Differential.compare/3 ---------------------------------------------------

  describe "Differential.compare/3" do
    defp subject_wire do
      %{
        "transitions" => %{"pending" => %{"attempt" => ["pending", "succeeded"]}},
        "goals" => ["succeeded"],
        "policy" => %{"pending" => "attempt"},
        "initial" => "pending",
        "mode" => "strong_cyclic"
      }
    end

    defp subject_direct do
      {:ok, d} = FOND.new(%{pending: %{attempt: [:pending, :succeeded]}}, [:succeeded])
      Subject.bind(d, %{pending: :attempt}, :pending, :strong_cyclic)
    end

    test "admitted/admitted agrees" do
      resp =
        parity(
          "/fond/differential_compare",
          %{
            "subject" => subject_wire(),
            "validator" => %{"ok" => %{}},
            "checker" => %{"verdict" => "admitted"}
          },
          Differential.compare(subject_direct(), {:ok, %{}}, %{verdict: :admitted})
        )

      assert resp["ok"]["agreement"] == true
      assert resp["ok"]["verdict"] == "admitted"
    end

    test "refused/refused with the same class agrees and carries counterexamples" do
      resp =
        parity(
          "/fond/differential_compare",
          %{
            "subject" => subject_wire(),
            "validator" => %{"error" => %{"reason" => "not_strong_cyclic"}},
            "checker" => %{"verdict" => "refused", "kind" => "liveness"}
          },
          Differential.compare(
            subject_direct(),
            {:error, %{reason: :not_strong_cyclic}},
            %{verdict: :refused, kind: :liveness}
          )
        )

      assert resp["ok"]["verdict"] == "refused"
      assert length(resp["ok"]["counterexamples"]) == 2
    end

    test "verdict disagreement is a typed differential_mismatch" do
      body = %{
        "subject" => subject_wire(),
        "validator" => %{"ok" => %{}},
        "checker" => %{"verdict" => "refused", "kind" => "liveness"}
      }

      parity_refused(
        "/fond/differential_compare",
        body,
        Differential.compare(subject_direct(), {:ok, %{}}, %{verdict: :refused, kind: :liveness}),
        "differential_mismatch"
      )
    end

    test "garbage subject is a typed refusal" do
      refused("/fond/differential_compare", %{"subject" => 5}, "invalid_subject")
    end
  end

  # -- PolicySupervisor.Offers --------------------------------------------------

  describe "Offers.select/3" do
    test "parity: strong offer outranks cheaper strong_cyclic" do
      body = Map.merge(fond_wire(), %{"initial" => "pending", "offers" => Fond.enc([o1(), o2()])})
      resp = parity("/offers/select", body, Offers.select(fond_domain(), :pending, [o1(), o2()]))
      assert resp["ok"]["provider"] == "p2"
    end

    test "only an authority-bearing offer is a typed no_admissible_policy" do
      body = Map.merge(fond_wire(), %{"initial" => "pending", "offers" => Fond.enc([o3()])})

      parity_refused(
        "/offers/select",
        body,
        Offers.select(fond_domain(), :pending, [o3()]),
        "no_admissible_policy"
      )
    end
  end

  describe "Offers scenario (new/next_action/observe/provider_down/add_provider/reselect/event)" do
    defp wire_ops do
      [
        %{"op" => "next_action"},
        %{"op" => "event", "activity" => "started"},
        %{"op" => "event", "activity" => "noted", "attrs" => %{"k" => 1}},
        %{"op" => "add_provider", "offer" => Fond.enc(o3())},
        %{"op" => "observe", "epoch" => 5, "action" => "fast", "outcome" => "succeeded"},
        %{"op" => "provider_down", "provider" => "p2"},
        %{"op" => "next_action"},
        %{"op" => "observe", "action" => "attempt", "outcome" => "pending"},
        %{"op" => "reselect"}
      ]
    end

    defp direct_ops do
      [
        :next_action,
        {:event, :started},
        {:event, :noted, %{"k" => 1}},
        {:add_provider, o3()},
        {:observe, 5, :fast, :succeeded},
        {:provider_down, "p2"},
        :next_action,
        {:observe, nil, :attempt, :pending},
        :reselect
      ]
    end

    defp direct_op(s, :next_action), do: Offers.next_action(s)
    defp direct_op(s, :reselect), do: Offers.reselect(s)
    defp direct_op(s, {:event, a}), do: Offers.event(s, a)
    defp direct_op(s, {:event, a, attrs}), do: Offers.event(s, a, attrs)
    defp direct_op(s, {:add_provider, o}), do: Offers.add_provider(s, o)
    defp direct_op(s, {:provider_down, p}), do: Offers.provider_down(s, p)
    defp direct_op(s, {:observe, e, a, o}), do: Offers.observe(s, e || s.epoch, a, o)

    defp direct_run(initial, offers, ops) do
      {:ok, s} = Offers.new(fond_domain(), initial, offers)

      {results, final} =
        Enum.map_reduce(ops, s, fn op, s ->
          r = direct_op(s, op)

          next =
            case r do
              {:ok, %Offers{} = n} -> n
              {:ok, _, %Offers{} = n} -> n
              _ -> s
            end

          {r, next}
        end)

      %{results: results, final: final}
    end

    test "full op sequence has wire/direct parity on every result and the final struct" do
      body =
        Map.merge(fond_wire(), %{
          "initial" => "pending",
          "offers" => Fond.enc([o1(), o2()]),
          "ops" => wire_ops()
        })

      resp = parity("/offers/run", body, {:ok, direct_run(:pending, [o1(), o2()], direct_ops())})
      results = resp["ok"]["results"]

      assert hd(results) == [
               "ok",
               %{"action" => "fast", "authority" => "none", "provider" => "p2", "epoch" => 0}
             ]

      assert Enum.at(results, 4) == ["error", ["stale_epoch", 5, 0]]
      assert resp["ok"]["final"]["epoch"] == 2
      assert resp["ok"]["final"]["provider"] == "p1"
      assert [_ | _] = resp["ok"]["final"]["history"]
    end

    test "unknown initial state and empty offers are typed refusals with parity" do
      ghost = Map.merge(fond_wire(), %{"initial" => "ghost", "offers" => Fond.enc([o1()])})

      parity_refused(
        "/offers/run",
        ghost,
        Offers.new(fond_domain(), :ghost, [o1()]),
        "unknown_state"
      )

      none = Map.merge(fond_wire(), %{"initial" => "pending", "offers" => []})
      refused("/offers/run", none, "no_admissible_policy")
    end

    test "invalid add_provider and unknown op are typed results, not 5xx" do
      body =
        Map.merge(fond_wire(), %{
          "initial" => "pending",
          "offers" => Fond.enc([o1()]),
          "ops" => [%{"op" => "add_provider", "offer" => %{"cost" => 1}}, %{"op" => "nope"}]
        })

      {200, resp} = post("/offers/run", body)

      assert [["error", ["invalid_offer", _]], ["error", ["unknown_op", _]]] =
               resp["ok"]["results"]
    end
  end
end

defmodule AshPPlan.MirrorSim.Ext13Test do
  @moduledoc """
  Real-socket parity and refusal courts for ext lane 13 (KD-02, KD-14, KD-15, KD-20,
  KD-21, KD-47, KD-48). Each court compares the wire answer with a direct call on the same
  inputs; collaborators are the real AshPPlan modules (no doubles).
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Chicago.Collaborators.MockScan
  alias AshPPlan.MirrorSim.{Ext13, Json, Server}
  alias AshPPlan.MirrorSim.Powl, as: PowlArea
  alias AshPPlan.POWL
  alias AshPPlan.POWL.Reachability
  alias AshPPlan.Providers.{Qualify, Registry}
  alias AshPPlan.SA2A.{Capability, PolicyCandidate}

  @plan "https://w3id.org/ash-pplan#SubscriptionRenewal"

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid)}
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

  defp get(base, path) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary)

    {status, Jason.decode!(resp)}
  end

  defp rt(term), do: term |> Json.encode!() |> Jason.decode!()

  defp refused?({422, %{"refused" => true, "broken_term" => term}}, term), do: true
  defp refused?(_, _), do: false

  defp act(id), do: %{"op" => "activity", "id" => id, "label" => id}

  # -- surfaces

  test "router lists ext13 as mounted", %{base: base} do
    {200, body} = get(base, "/surfaces")
    assert Enum.any?(body["mounted"], &(&1["area"] == "ext13"))
  end

  # -- POWL constructors (KD-14)

  test "activity/1 and activity/2 parity", %{base: base} do
    {200, %{"node" => n1}} = post(base, "/ext13/powl/activity", %{"id" => "a"})
    assert n1 == rt(PowlArea.encode_node(POWL.activity("a")))

    {200, %{"node" => n2}} = post(base, "/ext13/powl/activity", %{"id" => 7, "label" => "seven"})
    assert n2 == rt(PowlArea.encode_node(POWL.activity(7, "seven")))
    assert n2["id"] == "7"
  end

  test "sequence/2 and choice/2 parity", %{base: base} do
    kids = [POWL.activity("a", "a"), POWL.activity("b", "b")]
    spec = %{"id" => "s", "children" => [act("a"), act("b")]}

    {200, %{"node" => seq}} = post(base, "/ext13/powl/sequence", spec)
    assert seq == rt(PowlArea.encode_node(POWL.sequence("s", kids)))

    {200, %{"node" => ch}} = post(base, "/ext13/powl/choice", spec)
    assert ch == rt(PowlArea.encode_node(POWL.choice("s", kids)))
    assert seq["operator"] == "sequence" and ch["operator"] == "choice"
  end

  test "loop/3 parity", %{base: base} do
    spec = %{"id" => "l", "body" => act("a"), "redo" => act("b")}
    {200, %{"node" => n}} = post(base, "/ext13/powl/loop", spec)

    direct = POWL.loop("l", POWL.activity("a", "a"), POWL.activity("b", "b"))
    assert n == rt(PowlArea.encode_node(direct))
  end

  test "partial_order/3 parity", %{base: base} do
    spec = %{"id" => "p", "children" => [act("a"), act("b")], "edges" => [["a", "b"]]}
    {200, %{"node" => n}} = post(base, "/ext13/powl/partial_order", spec)

    direct =
      POWL.partial_order("p", [POWL.activity("a", "a"), POWL.activity("b", "b")], [{"a", "b"}])

    assert n == rt(PowlArea.encode_node(direct))
    assert n["order_edges"] == [["a", "b"]]
  end

  test "choice_graph/3 parity", %{base: base} do
    spec = %{
      "id" => "g",
      "children" => [act("a")],
      "edges" => [["start", %{"child" => 0}], [0, "end"]]
    }

    {200, %{"node" => n}} = post(base, "/ext13/powl/choice_graph", spec)

    direct =
      POWL.choice_graph("g", [POWL.activity("a", "a")], [
        {:start, {:child, 0}},
        {{:child, 0}, :end}
      ])

    assert n == rt(PowlArea.encode_node(direct))
  end

  test "constructor refusals are typed 422, never 500", %{base: base} do
    assert refused?(
             post(base, "/ext13/powl/loop", %{"id" => "l", "body" => act("a")}),
             "powl_builder_refused"
           )

    assert refused?(post(base, "/ext13/powl/nonsense", %{"id" => "x"}), "powl_builder_refused")
    assert refused?(post(base, "/ext13/powl/activity", %{}), "powl_builder_refused")

    assert refused?(
             post(base, "/ext13/powl/choice_graph", %{
               "id" => "g",
               "children" => [act("a")],
               "edges" => [["start", -3]]
             }),
             "powl_builder_refused"
           )
  end

  # -- Reachability.simulate! (KD-15)

  defp verdict_fields(v) do
    %{
      "outcome" => Atom.to_string(v.outcome),
      "deadlock_count" => length(v.deadlocks),
      "orphan_count" => length(v.orphans),
      "final_reachable" => v.final_reachable,
      "budget_exhausted" => v.budget_exhausted,
      "markings_explored" => v.markings_explored
    }
  end

  test "simulate!/1 parity on a sound sequence", %{base: base} do
    node = POWL.sequence("s", [POWL.activity("a", "a"), POWL.activity("b", "b")])

    {200, wire} =
      post(base, "/ext13/reachability/simulate_bang", %{"model" => PowlArea.encode_node(node)})

    assert wire == verdict_fields(Reachability.simulate!(node))
    assert wire["outcome"] == "sound"
  end

  test "simulate!/1 parity on the known-unsound loop(choice) class", %{base: base} do
    node =
      POWL.loop(
        "l",
        POWL.choice("c", [POWL.activity("a", "a"), POWL.activity("b", "b")]),
        POWL.activity("r", "r")
      )

    {200, wire} =
      post(base, "/ext13/reachability/simulate_bang", %{"model" => PowlArea.encode_node(node)})

    assert wire == verdict_fields(Reachability.simulate!(node))
    assert wire["outcome"] == "deadlock"
    assert wire["deadlock_count"] > 0
  end

  test "simulate!/2 parity with an explicit marking budget", %{base: base} do
    node = POWL.sequence("s", [POWL.activity("a", "a"), POWL.activity("b", "b")])

    {200, wire} =
      post(base, "/ext13/reachability/simulate_bang", %{
        "model" => PowlArea.encode_node(node),
        "max_markings" => 1
      })

    # the budget trips as soon as the seen set exceeds max 1 (MapSet.size, not map_size).
    assert wire == verdict_fields(Reachability.simulate!(node, max_markings: 1))
    assert wire["budget_exhausted"] == true
    assert wire["markings_explored"] == 2
  end

  test "simulate! catalog steps parity", %{base: base} do
    steps = [
      %{"iri" => "urn:s:a", "label" => "a", "predecessors" => []},
      %{"iri" => "urn:s:b", "label" => "b", "predecessors" => ["urn:s:a"]}
    ]

    direct =
      Reachability.simulate!(%{
        steps: [
          %{iri: "urn:s:a", label: "a", predecessors: []},
          %{iri: "urn:s:b", label: "b", predecessors: ["urn:s:a"]}
        ]
      })

    assert {200, verdict_fields(direct)} ==
             post(base, "/ext13/reachability/simulate_bang", %{"steps" => steps})
  end

  test "simulate! refuses unusable models with a typed 422", %{base: base} do
    assert_raise ArgumentError, fn -> Reachability.simulate!(5) end

    assert refused?(
             post(base, "/ext13/reachability/simulate_bang", %{"raw" => 5}),
             "unusable_powl_model"
           )

    assert refused?(post(base, "/ext13/reachability/simulate_bang", %{}), "unusable_powl_model")
  end

  # -- Capability (KD-47)

  test "descriptor/1 and supports?/1 parity", %{base: base} do
    for {name, atom} <- [{"fond", :fond}, {"powl", :powl}] do
      {200, wire} = post(base, "/ext13/capability/descriptor", %{"formalism" => name})
      assert wire == rt(Ext13.jsonable(Capability.descriptor(atom)))
      assert wire["authority"] == "none" and wire["do"] == false

      assert {200, %{"supported" => true}} ==
               post(base, "/ext13/capability/supports", %{"formalism" => name})
    end

    assert {200, %{"supported" => false}} ==
             post(base, "/ext13/capability/supports", %{"formalism" => "bpmn"})

    assert Capability.supports?("bpmn") == false
  end

  test "descriptor/1 refuses unsupported formalisms", %{base: base} do
    assert refused?(
             post(base, "/ext13/capability/descriptor", %{"formalism" => "bpmn"}),
             "unsupported_formalism"
           )

    assert refused?(post(base, "/ext13/capability/descriptor", %{}), "unsupported_formalism")
  end

  # -- Providers (KD-20, KD-21)

  test "Qualify.authorities/0 parity", %{base: base} do
    {200, wire} = get(base, "/ext13/qualify/authorities")
    assert wire == rt(%{"authorities" => Enum.map(Qualify.authorities(), &Atom.to_string/1)})
    assert List.last(wire["authorities"]) == "construct"
  end

  test "Registry.default/0 parity", %{base: base} do
    reg = Registry.default()
    {200, wire} = get(base, "/ext13/registry/default")

    assert wire == %{
             "providers" => Enum.map(reg.providers, &inspect/1),
             "sealed" => %{},
             "generation" => reg.generation
           }
  end

  # -- PolicyCandidate (KD-48)

  defp direct_fond_request(subject) do
    {:ok, domain} =
      AshPPlan.fond_domain(%{pending: %{attempt: [:pending, :succeeded]}, succeeded: %{}}, [
        :succeeded
      ])

    %{subject: subject, domain: domain, initial: :pending}
  end

  test "fond/1 parity", %{base: base} do
    {:ok, direct} = PolicyCandidate.fond(direct_fond_request("subj-1"))
    {200, wire} = post(base, "/ext13/policy/fond", %{"subject" => "subj-1"})

    assert wire["candidate"] == inspect(direct, limit: :infinity, printable_limit: :infinity)
    assert wire["formalism"] == "fond" and wire["authority"] == "none"
    assert wire["standing"] == "candidate" and wire["subject"] == "subj-1"
  end

  test "fond/2 parity with restricted modes refuses like the direct call", %{base: base} do
    request = direct_fond_request("subj-2")

    assert {:error, %{code: code}} =
             PolicyCandidate.fond(request, policy_opts: [modes: [:strong]])

    assert {422, %{"refused" => true, "broken_term" => term}} =
             post(base, "/ext13/policy/fond", %{"subject" => "subj-2", "modes" => ["strong"]})

    assert term == Atom.to_string(code)

    {:ok, direct} =
      PolicyCandidate.fond(request, policy_opts: [modes: [:strong_cyclic]])

    {200, wire} =
      post(base, "/ext13/policy/fond", %{"subject" => "subj-2", "modes" => ["strong_cyclic"]})

    assert wire["candidate"] == inspect(direct, limit: :infinity, printable_limit: :infinity)
  end

  test "fond refusals are typed 422 and match the direct code", %{base: base} do
    for {omit, code} <- [
          {"subject", :missing_subject},
          {"domain", :missing_domain},
          {"initial", :missing_initial}
        ] do
      request = Map.delete(direct_fond_request("s"), String.to_existing_atom(omit))
      assert {:error, %{code: ^code}} = PolicyCandidate.fond(request)

      assert refused?(
               post(base, "/ext13/policy/fond", %{"subject" => "s", "omit" => [omit]}),
               Atom.to_string(code)
             )
    end
  end

  test "powl/1 and powl/2 parity over a real catalog plan", %{base: base} do
    request = %{subject: "subj-p", plan_iri: @plan}
    {:ok, direct} = PolicyCandidate.powl(request)
    {:ok, direct2} = PolicyCandidate.powl(request, [])
    assert direct == direct2

    {200, wire} = post(base, "/ext13/policy/powl", %{"subject" => "subj-p", "plan_iri" => @plan})
    assert wire["candidate"] == inspect(direct, limit: :infinity, printable_limit: :infinity)
    assert wire["formalism"] == "powl" and wire["standing"] == "candidate"
  end

  test "powl refusals are typed 422", %{base: base} do
    assert {:error, %{code: :plan_not_found}} =
             PolicyCandidate.powl(%{subject: "s", plan_iri: "urn:plan:absent"})

    assert refused?(
             post(base, "/ext13/policy/powl", %{"subject" => "s", "plan_iri" => "urn:plan:absent"}),
             "plan_not_found"
           )

    assert refused?(post(base, "/ext13/policy/powl", %{"plan_iri" => @plan}), "missing_subject")
    assert refused?(post(base, "/ext13/policy/powl", %{"subject" => "s"}), "missing_plan_iri")
  end

  # -- MockScan (KD-02)

  @mirror_dirs ["test/support/mirror_sim", "test/mirror_sim"]

  @tag :slow
  test "scan/1 parity and the mirror-sim files themselves are mock-free", %{base: base} do
    direct = MockScan.scan(dirs: @mirror_dirs)
    {200, wire} = post(base, "/ext13/mockscan/scan", %{"dirs" => @mirror_dirs})

    assert wire == rt(Ext13.jsonable(direct))
    assert direct.files > 0
    assert wire["outcome"] == "clean"
    assert wire["violations"] == []
    assert wire["unparseable"] == []
  end

  @tag :slow
  test "scan/0 parity over the default tree", %{base: base} do
    direct = MockScan.scan()
    {200, wire} = post(base, "/ext13/mockscan/scan", %{})
    assert wire == rt(Ext13.jsonable(direct))
    assert wire["files"] == direct.files
  end

  test "scan_source/2 parity and the court can flip", %{base: base} do
    mock_src =
      "defmodule T do\n  def t, do: " <> "Mo" <> "x.expect(Foo, :bar, fn -> :ok end)\nend\n"

    {:ok, direct} = MockScan.scan_source(mock_src, "t.ex")
    assert direct != []

    {200, wire} =
      post(base, "/ext13/mockscan/scan_source", %{"source" => mock_src, "file" => "t.ex"})

    assert wire == %{"ok" => true, "violations" => rt(Ext13.jsonable(direct))}
    assert [%{"file" => "t.ex", "line" => 2}] = wire["violations"]

    clean_src = "defmodule T do\n  def t, do: 1\nend\n"
    assert {:ok, []} = MockScan.scan_source(clean_src, "c.ex")

    assert {200, %{"ok" => true, "violations" => []}} ==
             post(base, "/ext13/mockscan/scan_source", %{"source" => clean_src, "file" => "c.ex"})

    {:error, bad} = MockScan.scan_source("def (", "bad.ex")

    assert {200, %{"ok" => false, "unparseable" => rt(Ext13.jsonable(bad))}} ==
             post(base, "/ext13/mockscan/scan_source", %{"source" => "def (", "file" => "bad.ex"})
  end

  test "mockscan refusals are typed 422", %{base: base} do
    assert refused?(
             post(base, "/ext13/mockscan/scan", %{"dirs" => ["../etc"]}),
             "mockscan_refused"
           )

    assert refused?(post(base, "/ext13/mockscan/scan", %{"dirs" => ["/etc"]}), "mockscan_refused")

    assert refused?(
             post(base, "/ext13/mockscan/scan_source", %{"source" => nil}),
             "mockscan_refused"
           )
  end
end
