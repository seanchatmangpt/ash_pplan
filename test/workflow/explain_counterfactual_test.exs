defmodule AshPPlan.Workflow.ExplainCounterfactualTest do
  @moduledoc """
  Court: `Explain.run/1` carries a counterfactual section for a durable run: the lawful
  alternative providers ("what if provider B had been used") and, when the run state requests a
  change under `:counterfactual`, the replayed consequence from the ledger.

  Real `Runtime`, real `Store.Ets`, real Reactor (cheap `Flaky` provider fails, `Local` is the
  alternative). Asserts: without a requested change `replayed` is nil and the alternatives are
  listed; with `provider: %{execute: Steps.Local}` the failed run is replayed to completion, the
  re-executed set is the `execute` cone, and the original ledger digest is unchanged; a refused
  change is reported as data; an in-process (non-durable) run reports no replay.

  Anti-vacuity: replaying with the failing provider unchanged keeps the outcome failed (an
  outcome-flip assertion that always passed would not distinguish the two).
  """
  use ExUnit.Case, async: false

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.Reactor.Durable.{Clock, Counterfactual}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Workflow.{Explain, Runtime}

  @frontier [%{id: :a, status: :open, deps: []}]

  setup do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, store} = Ets.start_link()

    {:ok, state} =
      Runtime.run(Steps.workflow(), %{frontier: @frontier},
        providers: [Steps.Flaky, Steps.Local],
        store: store,
        run_id: "ec-1"
      )

    {:ok, store: store, state: state}
  end

  test "section lists alternatives and no replay unless a change is requested", %{state: state} do
    assert state.observation.state == :failed
    {:ok, e} = Runtime.explain(state)
    assert e.counterfactual.what_if[:execute] == [Steps.Local]
    assert e.counterfactual.replayed == nil
  end

  test "what if provider B had been used: replayed from the ledger", %{store: store, state: state} do
    before = Counterfactual.ledger_digest(store, "ec-1")
    change = %{provider: %{execute: Steps.Local}}
    {:ok, e} = Runtime.explain(Map.put(state, :counterfactual, change))

    r = e.counterfactual.replayed
    assert r.change == change
    assert r.original_outcome == :failed
    assert r.counterfactual_outcome == :completed
    assert :execute in r.tasks_reexecuted
    assert r.original_untouched
    assert r.diff.outcome.changed?
    refute r.diff.empty?
    assert Counterfactual.ledger_digest(store, "ec-1") == before
    # the explained run itself still reports the failure it observed
    assert e.failure.observed == :failed
  end

  test "anti-vacuity: the failing provider again stays failed", %{state: state} do
    change = %{provider: %{execute: Steps.Flaky}}
    {:ok, e} = Runtime.explain(Map.put(state, :counterfactual, change))
    assert e.counterfactual.replayed.counterfactual_outcome == :failed
    assert e.counterfactual.replayed.diff.outcome.changed? == false
  end

  test "a refused change is data, and a non-durable run has no replay" do
    {:ok, store} = Ets.start_link()

    {:ok, s} =
      Runtime.run(Steps.workflow(), %{frontier: @frontier},
        providers: [Steps.Flaky, Steps.Local],
        store: store,
        run_id: "ec-2"
      )

    {:ok, e} = Runtime.explain(Map.put(s, :counterfactual, %{outputs: %{nope: 1}}))
    assert %{refused: %{reason: :invalid_change}} = e.counterfactual.replayed

    {:ok, plain} =
      Runtime.run(Steps.workflow(), %{frontier: @frontier}, providers: [Steps.Flaky, Steps.Local])

    assert {:error, %{reason: :not_a_durable_run}} =
             Explain.counterfactual(plain, %{outputs: %{}})
  end
end

defmodule AshPPlan.Workflow.FondTerminalCourtTest do
  @moduledoc """
  FOND terminal-outcome Court: terminal outcomes contribute no branch, unknown
  terminals are refused, all-terminal tasks omit actions and yield a refusal,
  and BFS reachability excludes unreachable power-set states.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Workflow.{Model, Task}
  alias AshPPlan.Workflow.Project.FOND, as: Proj

  defp model(tasks) do
    {:ok, m} = Model.new(name: :terminal_wf, tasks: tasks)
    m
  end

  defp gate(outcomes, terminal) do
    [
      id: :a,
      capability: "File.Write",
      outcomes: outcomes,
      terminal_outcomes: terminal,
      evidence: ["prov"]
    ]
  end

  defp fond_wf do
    {:ok, m} =
      Model.new(
        name: :fond_wf,
        tasks: [
          [
            id: :a,
            capability: "File.Write",
            outcomes: ["success", "failure"],
            evidence: ["prov"]
          ],
          [id: :b, capability: "File.Write", outcomes: ["success"], evidence: ["prov"]],
          [
            id: :c,
            capability: "File.Write",
            depends_on: [:a, :b],
            outcomes: ["success"],
            evidence: ["prov"]
          ]
        ]
      )

    m
  end

  test "branch projection obeys terminal_outcomes and terminates on retry cycles" do
    for {outcomes, terminal, expected} <- [
          {["success", "failure"], ["failure"], [[:a]]},
          {["success", "failure"], [], [[], [:a]]},
          {["success", "retry", "failure"], ["failure"], [[], [:a]]},
          {["success", "BLOCKED"], ["BLOCKED"], [[:a]]}
        ] do
      assert {:ok, %{domain: d}} = Proj.project(model([gate(outcomes, terminal)]))
      assert d.transitions[[]][{:run, :a}] == expected
      assert MapSet.size(d.states) == length(Map.keys(d.transitions))
    end
  end

  test "terminal outcomes outside declared outcomes (including empty) are refused" do
    for outcomes <- [["success"], []] do
      assert {:error, %{reason: :unknown_terminal_outcomes, tasks: [:a]}} =
               Model.new(
                 name: :bad_terminal,
                 tasks: [
                   [
                     id: :a,
                     capability: "File.Write",
                     outcomes: outcomes,
                     terminal_outcomes: ["BLOCKED"]
                   ]
                 ]
               )
    end

    # Projection re-validates hand-built models that bypass Model.new/1.
    bad = %Model{
      name: :empty_terminal,
      tasks: [
        Model.task(
          struct!(Task,
            id: :a,
            capability: "File.Write",
            outcomes: [],
            terminal_outcomes: ["BLOCKED"]
          )
        )
      ]
    }

    assert {:error, %{reason: :unknown_terminal_outcomes}} = Proj.project(bad)
  end

  test "all-terminal task omits its action and blocks goal; live sibling still projects" do
    assert {:ok, %{domain: d, policy: nil, refusal: refusal}} =
             Proj.project(model([gate(["BLOCKED"], ["BLOCKED"])]))

    assert d.transitions[[]] == %{}
    assert MapSet.member?(d.states, [])
    assert refusal != nil

    mixed =
      model([
        gate(["BLOCKED"], ["BLOCKED"]),
        [id: :b, capability: "File.Write", outcomes: ["success"], evidence: ["prov"]]
      ])

    assert {:ok, %{domain: dm, policy: nil, refusal: mixed_refusal}} = Proj.project(mixed)
    assert dm.transitions[[]] == %{{:run, :b} => [[:b]]}
    assert dm.transitions[[:b]] == %{}
    assert mixed_refusal != nil
  end

  test "BFS reachability excludes power-set garbage and admits strong-cyclic policy" do
    assert {:ok, %{domain: d, initial: i, policy: p, mode: :strong_cyclic, refusal: nil}} =
             Proj.project(fond_wf())

    assert d.states == MapSet.new([[], [:a], [:b], [:a, :b], [:a, :b, :c]])

    for unreachable <- [[:c], [:b, :c], [:a, :c]] do
      refute MapSet.member?(d.states, unreachable)
    end

    assert {:ok, %{semantics: :strong_cyclic}} = AshPPlan.validate_policy(d, p, i)
  end

  test "terminal chain admits a strong policy end to end" do
    tasks =
      for i <- 1..3 do
        [
          id: :"t#{i}",
          capability: "File.Write",
          depends_on: if(i == 1, do: [], else: [:"t#{i - 1}"]),
          outcomes: ["proceed", "BLOCKED"],
          terminal_outcomes: ["BLOCKED"],
          evidence: ["prov"]
        ]
      end

    assert {:ok, %{domain: d, initial: i, policy: p, refusal: nil}} =
             Proj.project(model(tasks), mode: :strong)

    assert {:ok, %{semantics: :strong}} = AshPPlan.validate_policy(d, p, i, :strong)
  end
end

defmodule AshPPlan.Workflow.HDDLCourtTest do
  @moduledoc """
  HDDL Court: render/parse round-trip preserves methods and preconditions;
  dropping a subtask, method subtask, or precondition is detected; variable
  names parse as binaries and never mint atoms (V2611-098).
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Workflow.{Model, Subject}
  alias AshPPlan.Workflow.Project.HDDL

  defp model do
    {:ok, m} =
      Model.new(
        name: :hd_wf,
        tasks: [
          [id: :observe, capability: "Work.Select"],
          [id: :plan, capability: "Work.Select", depends_on: [:observe]],
          [id: :build, capability: "Work.Select", depends_on: [:plan]]
        ],
        methods: [[id: :deliver, task: :ship, subtasks: [:observe, :plan, :build]]]
      )

    m
  end

  test "render parses, round-trips, and agrees with Subject.verify_projection" do
    m = model()
    text = HDDL.render(m)
    assert {:ok, parsed} = HDDL.parse(text)
    assert parsed.domain == "wf-hd_wf"
    assert parsed.top_subtasks == ["t_observe", "t_plan", "t_build"]
    assert [%{id: "m-deliver", subtasks: ["t_observe", "t_plan", "t_build"]}] = parsed.methods
    assert parsed.actions["t_build"].pre == ["t_plan"]
    assert :ok = HDDL.court(m, text)
    assert :ok = Subject.verify_projection(m, :hddl, text)
  end

  test "mutations: dropped subtask, method subtask, or precondition are detected" do
    m = model()
    base = HDDL.render(m)

    for {pattern, replacement, reason} <- [
          {~r/\n\s+\(s3 \(t_build\)\)\)\)/, "))", :decomposition_diverges},
          {"      (s2 (t_plan))\n      (s3 (t_build))))\n\n  (:action",
           "      (s3 (t_build))))\n\n  (:action", :method_diverges},
          {":precondition (and (d-t_plan))", ":precondition (and )", :precondition_diverges}
        ] do
      mutated = String.replace(base, pattern, replacement, global: false)
      refute mutated == base
      assert {:error, %{reason: ^reason}} = HDDL.court(m, mutated)
    end
  end

  test "variable names stay binaries (V2611-098) and garbage yields typed parse error" do
    name = "hddl_forged_var_#{System.unique_integer([:positive])}"
    text = "(define (problem p) (:domain d) (:init (pred ?#{name})))"
    assert {:ok, %{init: [{"pred", {:var, ^name}}]}} = HDDL.parse(text)
    assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
    assert {:error, %{reason: :hddl_parse_error}} = HDDL.parse("(define (domain")
  end
end

defmodule AshPPlan.Workflow.ObservationMiddlewareTest do
  @moduledoc """
  Court: `AshPPlan.Reactor.Middleware.Observation` emits subject-bound telemetry,
  logs, ProcessEvidence events, and PROV receipts on a real Reactor run, plus
  maps standing/undone ledger checkpoints into evidence events.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AshPPlan.ProcessEvidence
  alias AshPPlan.Reactor.Middleware.Observation
  alias AshPPlan.Reactor.Middleware.Observation.Collector
  alias AshPPlan.Workflow.{Model, Subject}

  defmodule Ok do
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:ok, :done}
  end

  defmodule Boom do
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:error, :boom}
  end

  defp reactor(second, workflow \\ "obs-bare") do
    obs = String.to_atom(Subject.correspondence(workflow, :observe).reactor)
    bld = String.to_atom(Subject.correspondence(workflow, :build).reactor)
    {:ok, r} = Reactor.Builder.add_step(Reactor.Builder.new(), obs, Ok, [])
    {:ok, r} = Reactor.Builder.add_step(r, bld, second, observed: {:result, obs})
    {:ok, r} = Reactor.Builder.return(r, bld)
    r
  end

  defp run(name, second) do
    {:ok, m} =
      Model.new(
        name: name,
        goal: "close",
        tasks: [
          [id: :observe, capability: "File.Read", authority: :observe],
          [id: :build, capability: "File.Write", after: [:observe], authority: :construct]
        ]
      )

    {:ok, r} = AshPPlan.Reactor.enrich(reactor(second, name), m)
    {:ok, r} = AshPPlan.Reactor.add_middleware(r, [Observation])
    {:ok, c} = Collector.start()
    log = capture_log(fn -> send(self(), {:res, Reactor.run(r, %{}, %{}, async?: false)}) end)
    res = receive do: ({:res, x} -> x)
    evs = Collector.events(c)
    Collector.stop(c)
    {m, res, evs, log}
  end

  test "every step observation resolves to the model subject; run emits PROV" do
    {m, {:ok, :done}, evs, log} = run("obs-ok", Ok)
    subject = Subject.bind(m).id

    steps = for {[:ash_pplan, :observation, :step, p], _, meta} <- evs, do: {p, meta}
    assert steps |> Enum.map(&elem(&1, 0)) |> Enum.sort() == [:start, :start, :stop, :stop]

    assert Enum.all?(steps, fn {_, meta} ->
             meta.subject_id == subject and meta.evidence.subject_id == subject
           end)

    assert steps |> Enum.map(fn {_, meta} -> meta.task end) |> Enum.uniq() |> Enum.sort() == [
             "build",
             "observe"
           ]

    assert [{_, _, run_meta}] =
             for({[:ash_pplan, :observation, :run, :stop], _, _} = e <- evs, do: e)

    assert run_meta.subject_id == subject
    assert run_meta.receipt.status == :succeeded
    assert run_meta.prov =~ "prov#Activity"
    assert run_meta.ledger_evidence == []

    evidence = for {_, _, %{evidence: e}} <- evs, do: e
    assert {:ok, json} = ProcessEvidence.export(evidence, :ocel2_json)
    assert json =~ subject
    assert log =~ "ash_pplan.step phase=start task=observe subject=#{subject}"
  end

  test "failing step emits :error; different model changes subject; un-enriched emits nothing" do
    {_m, {:error, _}, fail_evs, fail_log} = run("obs-fail", Boom)

    assert Enum.any?(
             fail_evs,
             &match?({[:ash_pplan, :observation, :step, :error], _, %{task: "build"}}, &1)
           )

    assert Enum.any?(fail_evs, &match?({[:ash_pplan, :observation, :run, :error], _, _}, &1))
    assert fail_log =~ "phase=error"

    {m1, _, e1, _} = run("obs-a", Ok)
    {m2, _, e2, _} = run("obs-b", Ok)
    refute Subject.bind(m1).id == Subject.bind(m2).id
    [{_, _, a}] = Enum.filter(e1, &match?({[_, _, :run, :stop], _, _}, &1))
    [{_, _, b}] = Enum.filter(e2, &match?({[_, _, :run, :stop], _, _}, &1))
    refute a.subject_id == b.subject_id

    {:ok, bare} = Reactor.Builder.add_middleware(reactor(Ok), Observation)
    {:ok, c} = Collector.start()
    capture_log(fn -> Reactor.run(bare, %{}, %{}, async?: false) end)
    assert Collector.events(c) == []
    Collector.stop(c)
  end

  describe "ledger checkpoints as ProcessEvidence events" do
    alias AshPPlan.Reactor.Durable.{Clock, Engine, Key, Run}
    alias AshPPlan.Reactor.Durable.Store.Ets
    alias AshPPlan.Test.{DurableFx, Effects}

    setup do
      DurableFx.install_adapter!()
      Clock.use_test_clock()
      on_exit(&Clock.reset/0)
      {:ok, _} = Effects.start_link()
      {:ok, store} = Ets.start_link()
      {:ok, store: store}
    end

    defp observed_attempt(store, id) do
      {:ok, rec} = Engine.start(store, %{DurableFx.attrs(id) | context: %{run_id: id}})
      {:ok, r} = Run.reactor_for(rec)
      {:ok, r} = AshPPlan.Reactor.add_middleware(r, [Observation])

      durable = %{
        store: store,
        store_module: Ets,
        run_id: id,
        checkpoints: Map.new(Ets.checkpoints(store, id), fn {k, cp} -> {k, cp.output} end)
      }

      {:ok, c} = Collector.start()

      capture_log(fn ->
        send(
          self(),
          {:res, Reactor.run(Run.decorate(r, durable), rec.inputs, rec.context, async?: false)}
        )
      end)

      res = receive do: ({:res, x} -> x)
      evs = Collector.events(c)
      Collector.stop(c)
      {rec, res, evs}
    end

    test "halted run maps standing checkpoints; mark_undone reports task_undone", %{store: store} do
      {rec, {:halted, _}, evs} = observed_attempt(store, "obs-led-1")
      subject = Subject.bind(rec.model).id

      [{_, _, meta}] = for {[:ash_pplan, :observation, :run, :halt], _, _} = e <- evs, do: e
      assert [first, second] = meta.ledger_evidence
      assert first.activity == "task_succeeded"
      assert first.subject_id == subject
      assert {"WorkflowRun", "run:obs-led-1", "run"} in first.objects
      seqs = Enum.map(meta.ledger_evidence, & &1.attributes.seq)
      assert seqs == Enum.sort(seqs) and length(Enum.uniq(seqs)) == 2 and second.id != first.id
      assert {:ok, json} = ProcessEvidence.export(meta.ledger_evidence, :ocel2_json)
      assert json =~ subject

      [cp1, cp2] =
        store
        |> Ets.standing("obs-led-1")
        |> Enum.reject(&Key.intent_row?/1)
        |> Enum.sort_by(& &1.seq)

      assert {:ok, _} = Ets.claim_undo(store, "obs-led-1", cp1.step_key, Clock.now())
      assert {:ok, _} = Ets.mark_undone(store, "obs-led-1", cp1.step_key, Clock.now())

      context = %{durable: %{store: store, store_module: Ets, run_id: "obs-led-1"}}
      assert [undone, standing] = Observation.ledger_events(context, "ni:///sha-512;x")
      assert undone.activity == "task_undone" and undone.attributes.step == cp1.label
      assert standing.activity == "task_succeeded" and standing.attributes.step == cp2.label
      assert Observation.ledger_events(%{}, "ni:///sha-512;x") == []
    end
  end
end
