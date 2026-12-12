defmodule AshPPlan.StandingMalformedEventsTest do
  @moduledoc """
  Receipt evidence over an unexportable event list still yields a status for ex4pm and never
  crashes; the ex4pm status stays in its closed vocabulary.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Standing

  test "malformed event timestamp yields no ocel2 digest and a vocabulary ex4pm status" do
    bad = %Event{
      id: "run:r1/admit",
      activity: "task_succeeded",
      timestamp: "not-a-datetime",
      objects: [{"WorkflowRun", "run:r1", "run"}],
      attributes: %{task: "admit", seq: 1, provider: "p1", outcome: nil},
      subject_id: "subject-1"
    }

    run = %{
      run_id: "r1",
      repo: "ash_pplan",
      head: String.duplicate("a", 40),
      base: String.duplicate("b", 40),
      events: [bad],
      model: %{tasks: [%{id: :admit, depends_on: []}]},
      selection: %{admit: :p1},
      fond_gates: [],
      execution: {%{}, %{}},
      consequence: [],
      observation: %{}
    }

    cmds = [%{cmd: "mix test", cwd: "/tmp", exit: 0}]

    # export returns {:error, %{reason: :invalid_timestamp}} (no raise); evidence/1 maps that
    # to %{} (no ocel2 keys at all), then adds only the ex4pm status.
    assert {:error, %{reason: :invalid_timestamp}} =
             AshPPlan.ProcessEvidence.export([bad], :ocel2_json)

    assert {:ok, receipt} = Standing.receipt(run, replay_commands: cmds)
    evidence = receipt.replay.evidence
    refute Map.has_key?(evidence, :ocel2_sha256)
    refute Map.has_key?(evidence, :ocel2_error)
    assert Map.keys(evidence) == [:ex4pm]
    assert evidence.ex4pm in ["valid", "invalid", "unsupported", "error"]
  end

  # A bad timestamp is refused by ProcessEvidence.export with a typed {:error, _} (no raise), so
  # it reaches the `_ -> %{}` clause. A valid timestamp with a malformed object tuple makes the
  # export raise FunctionClauseError inside the object-dedup fn, which safe_export narrows into
  # {:error, {:malformed_events, e}} and evidence/1 records as %{ocel2_error: message}.
  test "event whose export raises records ocel2_error instead of crashing" do
    bad = %Event{
      id: "run:r2/admit",
      activity: "task_succeeded",
      timestamp: ~U[2026-11-26 00:00:00Z],
      objects: [:not_an_object_tuple],
      attributes: %{task: "admit", seq: 1, provider: "p1", outcome: nil},
      subject_id: "subject-2"
    }

    run = %{
      run_id: "r2",
      repo: "ash_pplan",
      head: String.duplicate("a", 40),
      base: String.duplicate("b", 40),
      events: [bad],
      model: %{tasks: [%{id: :admit, depends_on: []}]},
      selection: %{admit: :p1},
      fond_gates: [],
      execution: {%{}, %{}},
      consequence: [],
      observation: %{}
    }

    cmds = [%{cmd: "mix test", cwd: "/tmp", exit: 0}]

    assert {:ok, receipt} = Standing.receipt(run, replay_commands: cmds)
    evidence = receipt.replay.evidence
    refute Map.has_key?(evidence, :ocel2_sha256)
    assert is_binary(evidence.ocel2_error) and evidence.ocel2_error != ""
    assert evidence.ex4pm in ["valid", "invalid", "unsupported", "error"]
  end
end
