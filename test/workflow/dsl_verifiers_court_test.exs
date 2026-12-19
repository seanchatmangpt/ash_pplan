defmodule AshPPlan.Workflow.DslVerifiersCourtTest do
  @moduledoc """
  Targeted courts for the four DSL verifiers and `GenerateModel` transformer via
  the real Spark compile path (`Code.compile_string` of `use AshPPlan.Workflow`).
  Each verifier pairs mutation cases (hard compile error with the verifier's own
  message, never a stderr warning) with a clean control case.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Workflow
  alias AshPPlan.Workflow.Model

  defp attempt(body) do
    name = "C#{System.unique_integer([:positive])}"
    mod = Module.concat(__MODULE__, name)

    ExUnit.CaptureIO.with_io(:stderr, fn ->
      try do
        Code.compile_string("""
        defmodule #{inspect(mod)} do
          use AshPPlan.Workflow
          #{body}
        end
        """)

        {:ok, mod}
      rescue
        e -> {:raised, Exception.message(e)}
      end
    end)
  end

  defp compile_ok!(body) do
    {result, io} = attempt(body)

    assert {:ok, mod} = result,
           "expected clean compile, got: #{inspect(result)} io=#{inspect(io)}"

    refute io =~ "cannot compile module", "unexpected stderr: #{inspect(io)}"
    mod
  end

  defp refused(body, expected_message) do
    {result, io} = attempt(body)
    assert {:raised, msg} = result, "expected compile to fail for: #{body}"
    assert msg =~ expected_message, "message #{inspect(msg)} lacks #{inspect(expected_message)}"
    refute io =~ expected_message
    msg
  end

  describe "OutcomeClosure" do
    test "duplicate outcomes refused; distinct outcomes preserved in model" do
      refused(
        ~s(workflow do\n task :a, capability: "Work.Select", outcomes: [:ok, :ok]\n end),
        "declares duplicate outcomes"
      )

      mod =
        compile_ok!(
          ~s(workflow do\n task :a, capability: "Work.Select", outcomes: [:admitted, :failed]\n end)
        )

      assert {:ok, %Model{} = model} = Workflow.model(mod)
      assert [%{id: :a, outcomes: [:admitted, :failed]}] = model.tasks
      assert model.outcome_topology.a == [:admitted, :failed]
    end
  end

  describe "AcyclicDependencies" do
    test "unknown deps, self-loop, 2/3-node cycles, and Kahn residual are refused" do
      cases = [
        {~s(workflow do\n task :a, capability: "Work.Select", after: [:ghost]\n end),
         "unknown dependencies"},
        {~s(workflow do\n task :a, capability: "Work.Select", after: [:a]\n end),
         "dependency cycle among tasks"},
        {"""
         workflow do
           task :a, capability: "Work.Select", after: [:b]
           task :b, capability: "Work.Select", after: [:a]
         end
         """, "dependency cycle among tasks: [:a, :b]"},
        {"""
         workflow do
           task :c, capability: "Work.Select", after: [:a]
           task :b, capability: "Work.Select", after: [:c]
           task :a, capability: "Work.Select", after: [:b]
         end
         """, "dependency cycle among tasks"},
        {"""
         workflow do
           task :a, capability: "Work.Select", after: [:b]
           task :b, capability: "Work.Select", after: [:a]
           task :c, capability: "Work.Select", after: [:b]
         end
         """, "dependency cycle among tasks: [:a, :b, :c]"}
      ]

      for {body, expected} <- cases, do: refused(body, expected)
    end

    test "control: diamond DAG compiles" do
      mod =
        compile_ok!("""
        workflow do
          task :root, capability: "Work.Select"
          task :left, capability: "Work.Select", after: [:root]
          task :right, capability: "Work.Select", after: [:root]
          task :sink, capability: "Work.Select", after: [:left, :right]
        end
        """)

      assert {:ok, %Model{}} = Workflow.model(mod)
    end
  end

  describe "CapabilitiesParse" do
    test "bad capabilities and :do authority are refused; :observe control compiles" do
      cases = [
        {~s(workflow do\n task :a, capability: "nonsense"\n end), "unparseable capability"},
        {~s(workflow do\n task :a, capability: "Bogus.Name"\n end), "unparseable capability"},
        {~s(workflow do\n task :a, capability: "Work.Select", authority: :do\n end),
         "exceeds ceiling :construct"},
        {~s(workflow do\n task :culprit, capability: "nonsense"\n end),
         "task :culprit has unparseable capability"}
      ]

      for {body, expected} <- cases, do: refused(body, expected)

      mod =
        compile_ok!(
          ~s(workflow do\n task :a, capability: "Repository.Observe", authority: :observe\n end)
        )

      assert {:ok, %Model{tasks: [%{authority: :observe}]}} = Workflow.model(mod)
    end
  end

  describe "UniqueIds" do
    test "duplicate task/method ids and undeclared subtasks are refused; compound control compiles" do
      cases = [
        {~s(workflow do\n task :a, capability: "Work.Select"\n task :a, capability: "Work.Select"\n end),
         "duplicate task ids"},
        {"""
         workflow do
           task :a, capability: "Work.Select"
           method :m, task: :compound, subtasks: [:a]
           method :m, task: :compound, subtasks: [:a]
         end
         """, "duplicate method ids"},
        {"""
         workflow do
           task :a, capability: "Work.Select"
           method :m, task: :compound, subtasks: [:a, :ghost]
         end
         """, "methods reference undeclared tasks"}
      ]

      for {body, expected} <- cases, do: refused(body, expected)

      mod =
        compile_ok!("""
        workflow do
          task :a, capability: "Work.Select"
          task :b, capability: "Work.Select", after: [:a]
          method :m1, task: :compound, subtasks: [:a, :b]
        end
        """)

      assert {:ok, %Model{methods: [%{id: :m1, task: :compound, subtasks: [:a, :b]}]}} =
               Workflow.model(mod)
    end
  end

  describe "Transformers.GenerateModel" do
    test "normalizes sorted tasks/methods, outcome_topology, depends_on, and capability casing" do
      mod =
        compile_ok!("""
        workflow do
          goal "invariants"
          task :z_task, capability: "Work.Select"
          task :a_task, capability: "Repository.Observe", after: [:z_task], outcomes: [:ok]
          method :m2, task: :compound, subtasks: [:a_task]
          method :m1, task: :compound, subtasks: [:z_task]
        end
        """)

      assert function_exported?(mod, :__ash_pplan_workflow__, 0)
      assert {:ok, %Model{} = model} = Workflow.model(mod)
      assert model.goal == "invariants"
      assert Enum.map(model.tasks, & &1.id) == [:a_task, :z_task]
      assert Enum.map(model.methods, & &1.id) == [:m1, :m2]
      assert MapSet.new(Map.keys(model.outcome_topology)) == MapSet.new([:a_task, :z_task])
      assert model.outcome_topology.a_task == [:ok]
      assert model.outcome_topology.z_task == []
      assert [%{depends_on: [:z_task]}] = Enum.filter(model.tasks, &(&1.id == :a_task))

      atom_cap = compile_ok!(~s(workflow do\n task :a, capability: :"Work.Select"\n end))
      assert {:ok, %{tasks: [%{capability: "work.Select"}]}} = Workflow.model(atom_cap)
    end

    test "model identity is deterministic across independent compiles" do
      body = ~s(workflow do\n name :same\n task :a, capability: "Work.Select"\n end)

      assert compile_ok!(body).__ash_pplan_workflow__() ==
               compile_ok!(body).__ash_pplan_workflow__()
    end
  end
end

defmodule AshPPlan.Workflow.DurableRefusedOutcomeTest do
  @moduledoc """
  Court for `Runtime.durable_outcome({:refused, reason}, ...)`: a durable run whose
  `Engine.attempt/3` answers `{:refused, reason}` (the engine's typed admission refusal, here an
  inadmissible `policy:` driver gated before the claim) surfaces as the run state's outcome
  `{:error, {:refused, reason}}` and never raises `FunctionClauseError`.

  Falsifier: the same workflow without a policy completes and its outcome is `{:ok, _}`.

  Real Reactor, real ETS ledger, real Engine. No mocks.

  NOTE: the refusal path needs `Runtime.run/3` to hand `:policy` to `Engine.attempt/3`.
  `Runtime.engine_opts/1` currently takes only `:store_module, :lease_ms, :halt_timeout`; if the
  option is not forwarded the refusal test fails loudly (the run completes instead).
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.Reactor.Durable.{Clock, Engine}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Workflow.Runtime

  @frontier [%{id: :a, status: :open, deps: []}, %{id: :b, status: :open, deps: [:a]}]

  setup do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, store} = Ets.start_link()
    {:ok, store: store}
  end

  test "engine refusal becomes {:error, {:refused, reason}} and the run stays non-terminal",
       %{store: store} do
    bad_driver = :not_a_driver

    # the engine itself refuses before any claim or run lookup
    assert {:refused, {:inadmissible_policy, {:not_a_driver, ^bad_driver}}} =
             Engine.attempt(store, "ref-probe", policy: bad_driver)

    # the runtime facade maps it without raising
    result =
      try do
        Runtime.run(Steps.workflow(), %{frontier: @frontier},
          providers: [Steps.Local],
          store: store,
          run_id: "ref-1",
          policy: bad_driver
        )
      rescue
        e in FunctionClauseError -> flunk("durable_outcome raised: #{Exception.message(e)}")
      end

    assert {:ok, state} = result

    assert {:error, {:refused, {:inadmissible_policy, {:not_a_driver, ^bad_driver}}}} =
             state.outcome

    # refusal is not terminal: nothing executed, run still readable and not completed
    assert %{status: status} = Engine.fetch(store, "ref-1")
    refute status in [:completed, :failed]
  end

  test "falsifier: a completed durable run still returns {:ok, _}", %{store: store} do
    assert {:ok, state} =
             Runtime.run(Steps.workflow(), %{frontier: @frontier},
               providers: [Steps.Local],
               store: store,
               run_id: "ref-ok"
             )

    assert {:ok, _result} = state.outcome
    assert state.observation.state == :succeeded
    assert %{status: :completed} = Engine.fetch(store, "ref-ok")
  end
end

defmodule AshPPlan.Workflow.DynamicInheritanceCourtTest do
  @moduledoc """
  Dynamic Inheritance Court: steps created at run time inherit the parent's
  semantic identity (subject, workflow, capability, properties) and can never
  exceed the parent's authority ceiling. Anti-vacuity: an escalating child and
  an identity-less parent are refused; the inherited identity differs from a
  fresh one in task and IRI.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Workflow.{Model, Subject}

  defmodule Spawn do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, context, _options) do
      parent = Map.fetch!(context, :ash_pplan_workflow)

      {:ok, child} =
        AshPPlan.Reactor.inherit(parent, Reactor.Builder.new_step!(:child, __MODULE__.Leaf, []))

      {:ok, child.context.ash_pplan_workflow}
    end
  end

  defmodule Spawn.Leaf do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_a, context, _o), do: {:ok, context.ash_pplan_workflow}
  end

  defp enriched do
    {:ok, model} =
      Model.new(
        name: "dyn",
        tasks: [[id: :fan, capability: "File.Read", properties: ["durable"], authority: :plan]]
      )

    fan = Subject.correspondence("dyn", :fan).reactor
    {:ok, r} = Reactor.Builder.add_step(Reactor.Builder.new(), fan, Spawn, [])
    {:ok, r} = Reactor.Builder.return(r, fan)
    {:ok, r} = AshPPlan.Reactor.enrich(r, model)
    {model, r}
  end

  test "a dynamic step inherits subject, capability, properties and ceiling" do
    {model, r} = enriched()
    subject = Subject.bind(model)

    assert {:ok, child} = Reactor.run(r, %{}, %{run_id: "dyn-1"})
    assert child.subject == subject.id
    assert child.workflow == "dyn"
    assert child.task == "fan/child"
    assert child.parent == "fan"
    # canonical capability law (Capability.normalize/1): family downcased
    assert child.capability == "file.Read"
    assert child.properties == ["durable"]
    assert child.authority == :plan
    assert child.iri == subject.correspondence[:fan].semantic <> "/child"
  end

  test "inherit works on a list and from a Reactor.Step parent" do
    {_model, r} = enriched()
    [parent] = r.steps
    kids = for n <- [:a, :b], do: Reactor.Builder.new_step!(n, Spawn.Leaf, [])

    assert {:ok, [a, b]} = AshPPlan.Reactor.inherit(parent, kids)
    assert AshPPlan.Reactor.identity_of(a).task == "fan/a"
    assert AshPPlan.Reactor.identity_of(b).task == "fan/b"
  end

  test "a child asking for more authority than its parent is refused" do
    {_model, r} = enriched()
    [parent] = r.steps

    greedy =
      Reactor.Builder.new_step!(:greedy, Spawn.Leaf, [],
        context: %{ash_pplan_workflow: %{authority: :construct}}
      )

    assert {:error, %{reason: :authority_escalation, ceiling: :plan, requested: :construct}} =
             AshPPlan.Reactor.inherit(parent, greedy)

    wild =
      Reactor.Builder.new_step!(:wild, Spawn.Leaf, [],
        context: %{ash_pplan_workflow: %{authority: :do}}
      )

    assert {:error, %{reason: :unknown_authority, authority: :do}} =
             AshPPlan.Reactor.inherit(parent, wild)
  end

  test "a child may narrow authority" do
    {_model, r} = enriched()
    [parent] = r.steps

    narrow =
      Reactor.Builder.new_step!(:narrow, Spawn.Leaf, [],
        context: %{ash_pplan_workflow: %{authority: :observe}}
      )

    assert {:ok, s} = AshPPlan.Reactor.inherit(parent, narrow)
    assert AshPPlan.Reactor.identity_of(s).authority == :observe
  end

  test "a parent without identity yields no inheritance (anti-vacuity)" do
    bare = Reactor.Builder.new_step!(:bare, Spawn.Leaf, [])

    assert {:error, %{reason: :parent_without_identity}} =
             AshPPlan.Reactor.inherit(bare, Reactor.Builder.new_step!(:kid, Spawn.Leaf, []))
  end
end

defmodule AshPPlan.Workflow.EvidenceHardeningCourtTest do
  @moduledoc """
  ZD2 court hardening: nil/garbage literal slots reaching `Evidence.prov/2`
  return typed `{:error, %{reason: :invalid_literal, ...}}` tuples instead of
  crashing `ExecutionReceipt.escape_literal/1`, while `to_rdf/1` still raises
  (anti-vacuity).
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.Workflow.{Evidence, Runtime}

  defp subject_id, do: "ni:///sha-512;" <> String.duplicate("a", 86)

  defp base_receipt(outcome \\ {:ok, %{ok: true}}) do
    ExecutionReceipt.observe(
      Evidence.plan_iri(subject_id()),
      "hardening-run",
      outcome,
      DateTime.utc_now(),
      System.monotonic_time(:microsecond)
    )
  end

  defp corrupt(field, value), do: struct!(base_receipt(), [{field, value}])

  test "nil and garbage literal slots return typed errors; unhardened to_rdf raises" do
    for field <- [:plan_iri, :status, :outcome_digest, :started_at, :finished_at] do
      assert {:error, %{reason: :invalid_literal, field: ^field, value: nil}} =
               Evidence.prov(corrupt(field, nil), subject_id())
    end

    assert {:error, %{reason: :invalid_literal, field: :outcome_digest, value: %Date{}}} =
             Evidence.prov(corrupt(:outcome_digest, ~D[2026-10-04]), subject_id())

    assert {:error, %{reason: :invalid_literal, field: :status, value: "succeeded"}} =
             Evidence.prov(corrupt(:status, "succeeded"), subject_id())

    assert_raise ArgumentError, fn ->
      ExecutionReceipt.to_rdf(corrupt(:outcome_digest, nil))
    end
  end

  test "well-formed receipt renders workflowSubject triple and bind/verify succeeds" do
    assert {:ok, prov} = Evidence.prov(base_receipt(), subject_id())
    assert prov =~ ~s(<https://w3id.org/ash-pplan#ExecutionReceipt>)
    assert prov =~ ~s(<https://w3id.org/ash-pplan#workflowSubject>)
    assert prov =~ ~s("#{subject_id()}")
    assert prov =~ Evidence.plan_iri(subject_id())

    subject = %{id: subject_id(), workflow: %{name: :hardening}}
    assert {:ok, ev} = Evidence.bind(subject, run_id: "r1")
    assert :ok = Evidence.verify(ev, subject.id)
  end

  test "unbindable model is typed; nil-valued outcome field is digested cleanly" do
    {:ok, r} = Runtime.resolve(Steps.workflow(), providers: [Steps.Local])
    {:ok, p} = Runtime.plan(Steps.workflow())

    bad_state = %{
      model: %{id: "nope"},
      subject: p.subject,
      registry: r.registry,
      bindings: r.bindings,
      resolutions: r.resolutions,
      attempt: 1,
      run_id: "rt-1"
    }

    assert {:error, %{reason: :unbound_subject, run_id: "rt-1"}} =
             Runtime.observe(bad_state, {:error, :boom})

    frontier = [%{id: :a, status: :open, deps: []}, %{id: :b, status: :open, deps: [:a]}]

    assert {:ok, s} =
             Runtime.run(Steps.workflow(), %{frontier: frontier, nil_field: nil},
               providers: [Steps.Local]
             )

    assert s.observation.state == :succeeded
    assert :ok = Evidence.verify(s.evidence, s.subject.id)

    prov = s.evidence.prov
    rid = ExecutionReceipt.run_identifier(s.evidence.receipt.run_id)
    digest = s.evidence.receipt.outcome_digest

    for expected <- [
          ~s(<https://w3id.org/ash-pplan#runIdentifier> "#{rid}"),
          ~s(<https://w3id.org/ash-pplan#executionStatus> "succeeded"),
          ~s(<https://w3id.org/ash-pplan#resultDigest> "#{digest}"),
          ~s(<https://w3id.org/ash-pplan#workflowSubject> "#{s.subject.id}"),
          Evidence.plan_iri(s.subject.id)
        ] do
      assert prov =~ expected
    end
  end
end
