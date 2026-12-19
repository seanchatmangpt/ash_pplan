defmodule AshPPlan.Workflow.StandingFalsifierMutationTest do
  @moduledoc """
  Anti-vacuity mutation for the standing falsifier court (`test/standing_test.exs`).

  Production property: a run whose observed consequence does not hold is refused
  with `REFUSED(observed_consequence_correct)`. Compiles a mutated copy of
  `lib/ash_pplan/standing.ex` with the consequence layer dropped from the verdict
  and verifies the mutated module issues `ALIVE` for the same run.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Standing

  @source_path "lib/ash_pplan/standing.ex"
  @head String.duplicate("a", 40)
  @base String.duplicate("b", 40)
  @model %{
    tasks: [
      %{id: :admit, depends_on: []},
      %{id: :pay, depends_on: [:admit]},
      %{id: :ship, depends_on: [:pay]}
    ]
  }
  @selection %{admit: :p1, pay: :p2, ship: :p3}
  @gates [%{task: "pay", admit: ["authorized"], successors: ["ship"]}]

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

  defp run do
    %{
      run_id: "r1",
      repo: "ash_pplan",
      head: @head,
      base: @base,
      events: [
        event("admit", 1, "p1"),
        event("pay", 2, "p2", "authorized"),
        event("ship", 3, "p3")
      ],
      model: @model,
      selection: @selection,
      fond_gates: @gates,
      execution: {%{pay: 1}, %{pay: 1}},
      consequence: [order_fulfilled: true, one_shipment: false],
      observation: %{shipments: 0}
    }
  end

  defp cmds do
    [
      %{
        cmd: "mix test test/workflow/standing_falsifier_mutation_test.exs",
        cwd: File.cwd!(),
        exit: 0
      }
    ]
  end

  defp compile_mutated! do
    source = File.read!(Path.join(File.cwd!(), @source_path))

    mutated =
      source
      |> String.replace(
        "defmodule AshPPlan.Standing do",
        "defmodule AshPPlan.Mutation.Standing do"
      )
      |> String.replace(
        "result = verdict(v.plan_correct, v.execution_correct, v.observed_consequence_correct)",
        "result = verdict(v.plan_correct, v.execution_correct, :ok)"
      )

    assert mutated != source, "the mutation needle no longer matches the production source"
    Code.compile_string(mutated)
  end

  test "control: a failing consequence check is refused with the broken term" do
    assert Standing.observed_consequence_correct(run()) == {:error, [:one_shipment]}
    assert Standing.standing(run()) == {:lost, [:observed_consequence_correct]}
    assert {:ok, receipt} = Standing.receipt(run(), replay_commands: cmds())
    assert receipt.standing.value == "REFUSED(observed_consequence_correct)"
  end

  test "MUTATION (consequence layer dropped): the same run is issued an ALIVE receipt" do
    prev = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:ignore_module_conflict, true)
    on_exit(fn -> Code.put_compiler_option(:ignore_module_conflict, prev) end)

    compile_mutated!()
    mod = AshPPlan.Mutation.Standing

    assert mod.observed_consequence_correct(run()) == {:error, [:one_shipment]}
    assert mod.standing(run()) == {:lost, [:observed_consequence_correct]}
    assert {:ok, receipt} = mod.receipt(run(), replay_commands: cmds())
    assert receipt.standing.value == "ALIVE", "the mutated receipt must be ALIVE"
  end
end

defmodule AshPPlan.Workflow.SemanticRealityRuntimeCourtTest do
  @moduledoc """
  Court pinning the README Quickstart table row semantics to real behavior.

  Row under test: `p-plan:Plan` -> Reactor definition, `p-plan:Step` -> Ash.Reactor step
  binding, `p-plan:Variable` -> Reactor input/argument/result, `P-PLAN precedence -> Reactor
  result dependencies` (contract item 6), observed through `AshPPlan.Workflow.Runtime.run/
  signal-free resume` over `AshPPlan.Reactor.Durable.Store.Ets`.

  Flow follows the README quickstart exactly: a workflow with a human-release gate
  (`Human.Approve`) spliced between select and execute, started on the reference ETS store,
  parked (`:halted`), then signaled and resumed to `:succeeded`.

  Chicago style: real Reactor, real ETS ledger, real generated providers — no mocks, assert on
  final state.

  Anti-vacuity mutation: the same workflow run with a failing `Agent.Execute` provider
  (`Steps.Flaky`) must end in a typed `:failed` observation (`observation.failed_task`), not a
  raise — deleting the durable engine's failure capture would fail this court.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.Providers.DurableGate
  alias AshPPlan.Reactor.Durable.{Engine, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Workflow.Runtime

  @frontier [
    %{id: :a, status: :open, deps: []},
    %{id: :b, status: :open, deps: [:a]}
  ]

  setup do
    {:ok, store} = Ets.start_link()
    {:ok, store: store}
  end

  # The README quickstart workflow: UltraCode with a human-release gate between
  # select and execute.
  defp gated_workflow do
    base = Steps.workflow()

    tasks =
      Enum.map(base[:tasks], fn t ->
        if t[:id] == :execute, do: Keyword.put(t, :after, [:select, :gate]), else: t
      end)

    gate = [id: :gate, capability: "Human.Approve", after: [:select], authority: :observe]
    Keyword.put(base, :tasks, List.insert_at(tasks, 2, gate))
  end

  test "quickstart: parks halted on the gate, resumes to succeeded, tape in p-plan step order, receipt digest",
       %{store: store} do
    workflow = gated_workflow()
    providers = [Steps.Local, DurableGate]

    # 2. start a run on the reference store; it parks on the human-release await
    assert {:ok, run} =
             Runtime.run(workflow, %{frontier: @frontier},
               providers: providers,
               store: store,
               run_id: "src-quickstart-1"
             )

    # parked state is :halted on the await
    assert run.observation.state == :halted

    # 3. signal the release and resume; recorded steps are replayed, not re-executed
    assert [wait] = Testing.waiting_on(store, "src-quickstart-1")
    assert {:ok, done} = Runtime.resume(run, signal: {wait, %{released: true}})

    # resume with the signal completes with :succeeded
    assert done.observation.state == :succeeded
    assert {:ok, %{verified: true}} = done.outcome

    # 4. the checkpoint tape reflects p-plan:Step order: precedence = dependency order
    tape = Testing.tape(store, "src-quickstart-1")
    step_label = &inspect("urn:ash-pplan:workflow:ultracode#step-#{&1}")

    assert tape == Enum.map([:observe, :select, :gate, :execute, :integrate, :verify], step_label)

    # execution receipt exists with a non-nil outcome_digest
    assert %AshPPlan.ExecutionReceipt{outcome_digest: digest} = done.evidence.receipt
    assert is_binary(digest) and digest != ""
    assert String.length(digest) == 128

    # the ledger agrees with the observation: completed, no waiter left standing
    assert %{status: :completed} = Engine.fetch(store, "src-quickstart-1")
    assert Testing.waiting_on(store, "src-quickstart-1") == []
  end

  @tag :mutation
  test "mutation: failing task ends in typed :failed, not a raise", %{store: store} do
    workflow = gated_workflow()
    providers = [Steps.Flaky, Steps.Local, DurableGate]

    assert {:ok, run} =
             Runtime.run(workflow, %{frontier: @frontier},
               providers: providers,
               store: store,
               run_id: "src-mutation-1"
             )

    assert run.observation.state == :halted
    assert [wait] = Testing.waiting_on(store, "src-mutation-1")

    # this must return a typed result, never raise
    assert {:ok, failed} = Runtime.resume(run, signal: {wait, %{released: true}})
    assert failed.observation.state == :failed
    assert failed.observation.failed_task == :execute

    # typed error carried on the durable ledger, not a raised exception
    assert %{status: :failed} = Engine.fetch(store, "src-mutation-1")
    assert {:ok, explain} = Runtime.explain(failed)
    assert %{failure: %{sealed: Steps.Flaky}} = explain
  end
end
