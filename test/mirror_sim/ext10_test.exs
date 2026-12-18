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

  test "surfaces/0 lists every KD-16..19 function", %{base: _} do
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
