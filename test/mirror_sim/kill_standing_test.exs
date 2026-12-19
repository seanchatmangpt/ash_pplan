defmodule AshPPlan.MirrorSim.KillStandingTest do
  @moduledoc """
  Kills the surviving mirror-sim mutants of `AshPPlan.Standing` and `AshPPlan.Obligation`
  (STD-07/10/11/15/17/18, OBL-01/03/04). Real modules, final-state assertions only.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Obligation
  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Standing
  alias AshPPlan.Standing.Chain

  @model %{
    tasks: [
      %{id: :admit, depends_on: []},
      %{id: :pay, depends_on: [:admit]},
      %{id: :ship, depends_on: [:pay]}
    ]
  }
  @selection %{admit: :p1, pay: :p2, ship: :p3}

  defp event(task, seq, provider, outcome \\ nil) do
    %Event{
      id: "run:r1/#{task}",
      activity: "task_succeeded",
      timestamp: ~U[2026-10-01 00:00:00Z],
      objects: [{"WorkflowRun", "run:r1", "run"}],
      attributes: %{task: task, seq: seq, provider: provider, outcome: outcome},
      subject_id: "subject-1"
    }
  end

  defp events do
    [event("admit", 1, "p1"), event("pay", 2, "p2", "authorized"), event("ship", 3, "p3")]
  end

  defp run(overrides \\ %{}) do
    Map.merge(
      %{
        run_id: "r1",
        repo: "ash_pplan",
        head: String.duplicate("a", 40),
        base: String.duplicate("b", 40),
        events: events(),
        model: @model,
        selection: @selection,
        fond_gates: [],
        execution: {%{pay: 1}, %{pay: 1}},
        consequence: [order_fulfilled: true],
        observation: %{shipments: 1}
      },
      overrides
    )
  end

  defp cmds, do: [%{cmd: "mix test", cwd: File.cwd!(), exit: 0}]

  # STD-07: `:error -> true` => `false` in dependency_after?. A dependency with no
  # executed event must be refused; the mutant lets the plan through (:ok).
  test "STD-07 a task whose dependency never executed is refused as dependency_order" do
    r = run(%{events: [event("pay", 1, "p2", "authorized")]})
    assert Standing.plan_correct(r) == {:error, {:dependency_order, "pay"}}
  end

  # STD-10: Enum.sort_by(events, seq) => events. Events listed out of seq order but with
  # correct seq numbers are a lawful plan; the mutant positions by list order and refuses.
  test "STD-10 events are ordered by seq, not by list order" do
    shuffled = [event("pay", 2, "p2", "authorized"), event("admit", 1, "p1")]
    assert Standing.plan_correct(run(%{events: shuffled})) == :ok
  end

  # STD-11: seal standing forced to "ALIVE". The refused run's ledger digest must equal the
  # chain head sealed with REFUSED and differ from the ALIVE-sealed head.
  test "STD-11 a refused run seals its ledger with REFUSED" do
    bad = run(%{execution: {%{pay: 2}, %{pay: 1}}})
    assert {:ok, receipt} = Standing.receipt(bad, replay_commands: cmds())
    assert receipt.standing.value == "REFUSED(execution_correct)"

    refused_triples = Enum.map(bad.events, &{&1.id, &1.attributes.task, "REFUSED"})
    alive_triples = Enum.map(bad.events, &{&1.id, &1.attributes.task, "ALIVE"})
    {:ok, refused} = Chain.build_sealed(refused_triples, "seal", "REFUSED", "subject-1")
    {:ok, alive} = Chain.build_sealed(alive_triples, "seal", "ALIVE", "subject-1")

    assert receipt.replay.ledger_digest == Chain.head(refused)
    refute receipt.replay.ledger_digest == Chain.head(alive)
  end

  # STD-15: "ni:///sha-512;" prefix dropped from the OCEL digest.
  test "STD-15 ocel2 evidence digest is ni:///sha-512;-prefixed and equals the real export hash" do
    assert {:ok, receipt} = Standing.receipt(run(), replay_commands: cmds())
    {:ok, json} = ProcessEvidence.export(run().events, :ocel2_json)
    expected = "ni:///sha-512;" <> Base.url_encode64(:crypto.hash(:sha512, json), padding: false)

    assert receipt.replay.evidence.ocel2_sha512 == expected
    assert String.starts_with?(receipt.replay.evidence.ocel2_sha512, "ni:///sha-512;")
  end

  # STD-17: observed?/1 accepts an empty map. An empty observation must stop the ladder at
  # MANUFACTURED; the mutant climbs to VERIFIED.
  test "STD-17 an empty observation does not actuate" do
    assert {:ok, %{state: :MANUFACTURED, index: 7}} =
             Standing.ladder(run(%{observation: %{}}), replay_commands: cmds())

    assert {:ok, %{state: :VERIFIED}} = Standing.ladder(run(), replay_commands: cmds())
  end

  # STD-18: VALIDATED rung forced true. A run with a wrong-provider plan (execution and
  # consequence fine) must halt at OBSERVED; the mutant keeps climbing past VALIDATED.
  test "STD-18 a plan-incorrect run does not reach VALIDATED" do
    bad_plan = run(%{events: [event("admit", 1, "other") | tl(events())]})

    assert {:error, {:provider_not_selected, "admit", "other", :p1}} =
             Standing.plan_correct(bad_plan)

    assert {:ok, %{state: :OBSERVED, index: 1, trail: [%{to: :OBSERVED}]}} =
             Standing.ladder(bad_plan, replay_commands: cmds())
  end

  # OBL-01: id uses 16 hex chars of the digest, not 8.
  test "OBL-01 obligation id is obl- plus the first 16 hex chars of the digest" do
    o = Obligation.mint("run-1", :step, :send, %{a: 1})
    "ni:///sha-512;" <> b64 = o.digest
    hex = b64 |> Base.url_decode64!(padding: false) |> Base.encode16(case: :lower)

    assert o.id == "obl-" <> binary_part(hex, 0, 16)
    assert String.length(o.id) == 20
  end

  # OBL-03: verification replaced by `true`. A tampered payload must fail verification.
  test "OBL-03 a tampered obligation payload fails verify_digest" do
    o = Obligation.mint("run-1", :step, :send, %{amount: 1})
    assert Obligation.verify_digest(o)
    refute Obligation.verify_digest(%{o | payload: %{amount: 999}})
  end

  # ---- alternative-mutant pins ----

  # STD-07 alt (any? -> all?): two dependencies, only one missing. any? refuses; all? passes.
  test "STD-07alt one of two dependencies missing is refused as dependency_order" do
    model = %{
      tasks: [
        %{id: :a, depends_on: []},
        %{id: :b, depends_on: []},
        %{id: :c, depends_on: [:a, :b]}
      ]
    }

    r =
      run(%{
        model: model,
        selection: %{a: :p1, b: :p2, c: :p3},
        events: [event("a", 1, "p1"), event("c", 2, "p3")]
      })

    assert Standing.plan_correct(r) == {:error, {:dependency_order, "c"}}
  end

  # STD-10 alt (sort by id / by to_string(seq)): ids and string-seqs both order opposite to seq.
  test "STD-10alt ordering is numeric seq, not id or stringified seq" do
    model = %{
      tasks: [%{id: :zulu, depends_on: []}, %{id: :alpha, depends_on: [:zulu]}]
    }

    # numeric: zulu(2) < alpha(10). id order: alpha < zulu. string order: "10" < "2".
    evs = [event("alpha", 10, "p2"), event("zulu", 2, "p1")]
    r = run(%{model: model, selection: %{zulu: :p1, alpha: :p2}, events: evs})
    assert Standing.plan_correct(r) == :ok
  end

  # STD-11 alt (final always REFUSED): the ALIVE run seals ALIVE.
  test "STD-11alt an alive run seals ALIVE and differs from the REFUSED head" do
    good = run()
    assert {:ok, receipt} = Standing.receipt(good, replay_commands: cmds())
    assert receipt.standing.value == "ALIVE"

    alive_triples = Enum.map(good.events, &{&1.id, &1.attributes.task, "ALIVE"})
    refused_triples = Enum.map(good.events, &{&1.id, &1.attributes.task, "REFUSED"})
    {:ok, alive} = Chain.build_sealed(alive_triples, "seal", "ALIVE", "subject-1")
    {:ok, refused} = Chain.build_sealed(refused_triples, "seal", "REFUSED", "subject-1")

    assert receipt.replay.ledger_digest == Chain.head(alive)
    refute Chain.head(alive) == Chain.head(refused)
    refute receipt.replay.ledger_digest == Chain.head(refused)
  end

  # STD-17 alt (observed? fallback true): no :observation key at all.
  test "STD-17alt a run with no observation key stops at MANUFACTURED" do
    r = Map.delete(run(), :observation)
    refute Map.has_key?(r, :observation)

    assert {:ok, %{state: :MANUFACTURED, index: 7}} =
             Standing.ladder(r, replay_commands: cmds())
  end

  # STD-18 alt: exact ladder state/trail for both plan failure kinds.
  test "STD-18alt provider_not_selected halts exactly at OBSERVED with a single-rung trail" do
    bad = run(%{events: [event("admit", 1, "other") | tl(events())]})

    assert {:error, {:provider_not_selected, "admit", "other", :p1}} = Standing.plan_correct(bad)

    assert {:ok, %{state: :OBSERVED, index: 1, trail: trail}} =
             Standing.ladder(bad, replay_commands: cmds())

    assert [%{from: :UNKNOWN, to: :OBSERVED, order: 1, evidence: ev}] = trail
    assert ev == "process_evidence events=3"
  end

  test "STD-18alt dependency_order plan error halts exactly at OBSERVED" do
    bad = run(%{events: [event("pay", 1, "p2", "authorized")]})
    assert Standing.plan_correct(bad) == {:error, {:dependency_order, "pay"}}

    assert {:ok, %{state: :OBSERVED, index: 1, trail: trail}} =
             Standing.ladder(bad, replay_commands: cmds())

    assert [%{from: :UNKNOWN, to: :OBSERVED, order: 1, evidence: "process_evidence events=1"}] =
             trail
  end

  # OBL-01 alt: run_id and step_name each contribute to digest and id.
  test "OBL-01alt run_id and step_name each change the digest and id" do
    base = Obligation.mint("run-1", :step, :send, %{a: 1})
    other_run = Obligation.mint("run-2", :step, :send, %{a: 1})
    other_step = Obligation.mint("run-1", :other_step, :send, %{a: 1})

    refute base.digest == other_run.digest
    refute base.id == other_run.id
    refute base.digest == other_step.digest
    refute base.id == other_step.id
    refute other_run.digest == other_step.digest
  end

  # OBL-03 alt: tamper intent only (and run_id / step_name only).
  test "OBL-03alt tampering intent alone fails verify_digest" do
    o = Obligation.mint("run-1", :step, :send, %{amount: 1})
    assert Obligation.verify_digest(o)
    refute Obligation.verify_digest(%{o | intent: :refund})
    refute Obligation.verify_digest(%{o | run_id: "run-2"})
    refute Obligation.verify_digest(%{o | step_name: :other})
  end

  # OBL-04: fallback clause `false` => `true`. Malformed inputs must not verify.
  test "OBL-04 malformed obligations never verify" do
    o = Obligation.mint("run-1", :step, :send, %{amount: 1})

    for bad <- [%{o | digest: "bogus:abc"}, %{not: :an_obligation}, nil, "ni:///sha-512;abc", 42] do
      refute Obligation.verify_digest(bad), inspect(bad)
    end
  end
end
