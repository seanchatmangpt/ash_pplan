defmodule AshPPlan.ProcessEvidence.XaasTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.{Event, Xaas}

  @ts ~U[2026-10-13 12:00:00.000Z]

  defp evs do
    [
      %Event{
        id: "run:r1/ingest@1",
        activity: "run_started",
        timestamp: @ts,
        objects: [{"WorkflowRun", "run:r1", "run"}],
        attributes: %{plan: "urn:p", seq: 0},
        subject_id: "s1"
      },
      %Event{
        id: "run:r1/ingest@2",
        activity: "task_succeeded",
        timestamp: @ts,
        objects: [
          {"WorkflowRun", "run:r1", "run"},
          {"Step", "step:ingest", "step"},
          {"Realization", "impl:Ingest", "realization"}
        ],
        attributes: %{task: "ingest", seq: 2, score: 0.5, ok: true},
        subject_id: "s1"
      }
    ]
  end

  test "round trip preserves event/object identity and typed attributes across envelopes" do
    {:ok, json} = ProcessEvidence.export(evs(), :ocel2_json)
    legacy_doc = Jason.decode!(json)
    {:ok, row} = Xaas.to_row(evs())

    export_events = legacy_doc["events"]
    xaas_events = row["ocel:events"]
    assert Enum.map(export_events, & &1["id"]) == Enum.map(xaas_events, & &1["id"])

    assert Enum.sort(Enum.map(export_events, & &1["type"])) ==
             Enum.sort(Enum.map(xaas_events, & &1["type"]))

    for env <- [legacy_doc, row] do
      objects = MapSet.new(env["objects"] || env["ocel:objects"], & &1["id"])

      referenced =
        (env["events"] || env["ocel:events"])
        |> Enum.flat_map(fn e -> Enum.map(e["relationships"] || [], & &1["objectId"]) end)
        |> MapSet.new()

      assert MapSet.subset?(referenced, objects)
    end

    assert MapSet.member?(MapSet.new(row["ocel:objects"], & &1["id"]), "subject:s1")

    [run_started, task_succeeded] = xaas_events

    assert task_succeeded["attributes"]["seq"] == 2 and
             is_integer(task_succeeded["attributes"]["seq"])

    assert task_succeeded["attributes"]["score"] == 0.5 and
             is_float(task_succeeded["attributes"]["score"])

    assert task_succeeded["attributes"]["ok"] == true
    assert task_succeeded["attributes"]["task"] == "ingest"
    assert run_started["attributes"]["seq"] == 0
    refute Map.has_key?(task_succeeded["attributes"], "subject_id")

    assert {"subject:s1", "subject"} in Enum.map(
             task_succeeded["relationships"],
             &{&1["objectId"], &1["qualifier"]}
           )

    # export/3 preserves types and moves subject_id out of attributes; export/2 stays legacy.
    {:ok, corrected} = ProcessEvidence.export(evs(), :ocel2_json, [])
    doc = Jason.decode!(corrected)
    [_, task_ev] = doc["events"]
    attrs = Map.new(task_ev["attributes"], &{&1["name"], &1["value"]})
    assert attrs["seq"] == 2 and is_integer(attrs["seq"])
    assert attrs["ok"] == true
    refute Map.has_key?(attrs, "subject_id")
    assert Enum.any?(task_ev["relationships"], &(&1["objectId"] == "subject:s1"))
    assert Enum.any?(doc["objects"], &(&1["id"] == "subject:s1" and &1["type"] == "Subject"))

    et = Enum.find(doc["eventTypes"], &(&1["name"] == "task_succeeded"))
    types = Map.new(et["attributes"], &{&1["name"], &1["type"]})

    assert types == %{
             "ok" => "boolean",
             "score" => "float",
             "seq" => "integer",
             "task" => "string"
           }

    [_, legacy_ev] = legacy_doc["events"]
    legacy_attrs = Map.new(legacy_ev["attributes"], &{&1["name"], &1["value"]})
    assert legacy_attrs["subject_id"] == "s1"
    assert legacy_attrs["seq"] == "2"
  end

  test "xaas ndjson line decodes to the same row" do
    {:ok, line} = Xaas.to_ndjson_line(evs())
    assert line =~ "\n"
    assert {:ok, decoded} = JSON.decode(line)
    assert {:ok, ^decoded} = Xaas.to_row(evs())
  end

  test "sabotage: missing identifiers, invalid timestamp, and non-list input are refused" do
    cases = [
      {[%Event{id: nil, activity: "task_succeeded", timestamp: @ts}],
       %{reason: :missing_identifier, field: :id, event: nil, event_index: 0}},
      {[%Event{id: "e1", activity: "", timestamp: @ts}],
       %{reason: :missing_identifier, field: :activity, event_index: 0}},
      {[
         %Event{
           id: "e1",
           activity: "task_succeeded",
           timestamp: @ts,
           objects: [{"Step", "", "step"}]
         }
       ], %{reason: :missing_identifier, field: :object_id, event_index: 0}},
      {[%Event{id: "e1", activity: "task_succeeded", timestamp: "not-a-time"}],
       %{reason: :invalid_timestamp, field: :timestamp, event_index: 0}},
      {:not_events, %{reason: :missing_identifier}}
    ]

    for {input, expected} <- cases do
      assert {:error, err} = Xaas.to_row(input)
      assert Map.take(err, Map.keys(expected)) == expected
    end

    assert {:error, %{reason: :missing_identifier, field: :id}} =
             Xaas.to_ndjson_line([%Event{id: nil, activity: "task_succeeded", timestamp: @ts}])
  end
end
