defmodule AshPPlan do
  @moduledoc """
  P-PLAN/PROV-O semantic projection into the existing Ash process stack.

  `AshPPlan` intentionally owns no scheduler, queue, retry engine, transaction
  engine, state-machine executor, or workflow executor. Those capabilities
  remain with Reactor, its Ash integration, AshStateMachine, AshOban/Oban, and Ash.

  It owns the semantic control-plane layer those runtimes do not provide as one
  composition: hierarchical process semantics, FOND policy validation, durable
  ledger admission, and adapters that expose Ash lifecycle and activation
  capabilities without stealing their authority.
  """

  alias AshPPlan.{
    Compiler,
    ControlPlane,
    ExecutionReceipt,
    FOND,
    HTN,
    ReactorOutcome,
    StateMachine
  }

  alias AshPPlan.Oban, as: ObanProjection
  alias AshPPlan.StateMachine.Charts, as: StateMachineCharts
  alias AshPPlan.Catalog.{InputAdmission, Plan, Projection}

  # Derived from mix.exs at compile time so the runtime surface and the
  # package metadata can never disagree about which release is running.
  @version (case Process.whereis(Mix.ProjectStack) do
              nil -> "26.9.25"
              _ -> Mix.Project.config()[:version] || "26.9.25"
            end)

  @doc "Returns the ash_pplan release version."
  def version, do: @version

  @doc "Returns every ontology-to-runtime projection manufactured from `ontology.ttl`."
  def projections, do: Projection.all()

  @doc "Looks up a projection by its public/source ontology IRI."
  def projection(source_iri) when is_binary(source_iri), do: Projection.fetch(source_iri)

  @doc "Returns projections for a semantic role such as `:plan`, `:step`, or `:temporal`."
  def projections_for(role) when is_atom(role),
    do: Projection.by_role(Atom.to_string(role))

  def projections_for(role) when is_binary(role), do: Projection.by_role(role)

  @doc "Returns every P-PLAN plan manufactured from the canonical ontology."
  def plans, do: Plan.all()

  @doc "Looks up a manufactured P-PLAN plan by IRI."
  def plan(plan_iri) when is_binary(plan_iri), do: Plan.fetch(plan_iri)

  @doc "Builds a pure-data FOND domain for downstream policy validation."
  def fond_domain(transitions, goals \\ []), do: FOND.new(transitions, goals)

  @doc "Validates a strong or strong-cyclic FOND policy from an initial state."
  def validate_policy(domain, policy, initial, mode \\ :strong_cyclic),
    do: FOND.validate_policy(domain, policy, initial, mode)

  @doc """
  Synthesizes a strong or strong-cyclic FOND policy from an initial state.

  Returns `{:ok, policy}` (which `validate_policy/4` admits) or a typed
  refusal such as `{:error, {:unsolvable, mode, witness_states}}`.
  """
  def synthesize_policy(domain, initial, mode \\ :strong_cyclic),
    do: FOND.Synthesis.synthesize(domain, initial, mode)

  @doc "Returns deterministic exact-subject identity for a FOND policy court."
  def fond_subject(domain, policy, initial, mode \\ :strong_cyclic),
    do: FOND.Subject.bind(domain, policy, initial, mode)

  @doc "Selects the strongest requested solvable FOND policy mode without execution."
  def select_policy(domain, initial, opts \\ []),
    do: FOND.PolicySwitch.select(domain, initial, opts)

  @doc "Builds a content-addressed replay bundle for a FOND/TLA policy subject."
  def fond_replay(domain, policy, initial, mode \\ :strong_cyclic, opts \\ []),
    do: FOND.Replay.build(domain, policy, initial, mode, opts)

  @doc "Projects a FOND subject into a provider-neutral, authority-free envelope."
  def fond_projection(domain, policy, initial, mode \\ :strong_cyclic),
    do: FOND.Projection.portable(domain, policy, initial, mode)

  @doc "Runs a differential comparison using a caller-supplied rendered-model checker."
  def differential_policy(domain, policy, initial, mode, checker),
    do: FOND.Differential.check(domain, policy, initial, mode, checker)

  @doc "Projects an AshStateMachine resource into a FOND domain."
  def state_machine_domain(resource, goals \\ []), do: StateMachine.from_resource(resource, goals)

  @doc "Returns the complete planner-visible AshStateMachine lifecycle descriptor."
  def state_machine(resource), do: StateMachine.describe_resource(resource)

  @doc "Returns resource-specific AshStateMachine capability facts."
  def state_machine_capabilities(resource), do: StateMachine.capabilities(resource)

  @doc """
  Delegates possible-next-state observation to AshStateMachine.

  With one argument every action is considered; with two, only the named
  action (which may itself be called `:all`).
  """
  def state_machine_next_states(record), do: StateMachine.possible_next_states(record)

  def state_machine_next_states(record, action),
    do: StateMachine.possible_next_states(record, action)

  @doc "Delegates lifecycle diagram generation to AshStateMachine."
  def state_machine_diagram(resource, type \\ :state),
    do: StateMachineCharts.render(resource, type)

  @doc "Returns the resolved AshOban descriptor for a resource."
  def oban(resource), do: ObanProjection.describe_resource(resource)

  @doc "Returns resource-specific AshOban capability facts."
  def oban_capabilities(resource), do: ObanProjection.capabilities(resource)

  @doc "Returns all AshOban trigger and scheduled-action descriptors for a resource."
  def oban_activations(resource), do: ObanProjection.activations(resource)

  @doc "Returns one AshOban activation descriptor by name."
  def oban_activation(resource, name), do: ObanProjection.fetch_activation(resource, name)

  @doc "Constructs, but does not insert, an AshOban trigger job changeset."
  def construct_oban_trigger(record, trigger, opts \\ []),
    do: ObanProjection.construct_trigger(record, trigger, opts)

  @doc "Classifies an AshOban/Oban result as a bounded planner observation."
  def oban_observation(result), do: ObanProjection.observation(result)

  @doc "Composes Ash actions, lifecycle transitions and background/temporal activations."
  def control_plane(resource), do: ControlPlane.describe(resource)

  @doc "Classifies Reactor's public result as a stable planner observation."
  def reactor_outcome_state(outcome), do: ReactorOutcome.state(outcome)

  @doc "Compiles an admitted plan into a Reactor using caller-supplied step implementations."
  def compile_plan(plan_iri, handlers), do: Compiler.compile(plan_iri, handlers)

  @doc """
  Compiles and executes an admitted P-PLAN plan through Reactor.

  On an observed execution this returns `{reactor_outcome, receipt}`.

  A refused compilation returns the refusal itself — `{:error,
  AshPPlan.Compiler.Error.t()}` — with no receipt, because nothing was executed
  and there is therefore nothing to observe. Match on
  `AshPPlan.Compiler.Error` to tell a refusal apart from an observed failure.

  Invalid argument shapes (a non-binary plan IRI, non-map handlers or context,
  or options that are not a keyword list) are refused with
  `{:error, %AshPPlan.Compiler.Error{reason: :invalid_execute_arguments}}`
  rather than raising.

  `:run_id` may be passed in `options`; otherwise an existing context `:run_id`
  is preserved, or a new run identity is generated. The selected identity is
  given to Reactor as its own run option, placed in the step context, and
  recorded on the receipt, so all three agree.

  The `:ash_pplan` context key is reserved: Reactor merges the run context over
  each step's context, so a caller-supplied `:ash_pplan` would replace the
  semantic step metadata the compiler bound. It is refused rather than silently
  overwritten.
  """
  def execute(plan_iri, handlers, input, context \\ %{}, options \\ [])

  def execute(plan_iri, handlers, input, context, options)
      when is_binary(plan_iri) and is_map(handlers) and is_map(context) and is_list(options) do
    if Keyword.keyword?(options) do
      do_execute(plan_iri, handlers, input, context, options)
    else
      invalid_execute_arguments(plan_iri, handlers, context, options)
    end
  end

  def execute(plan_iri, handlers, _input, context, options),
    do: invalid_execute_arguments(plan_iri, handlers, context, options)

  defp invalid_execute_arguments(plan_iri, handlers, context, options) do
    {:error,
     %Compiler.Error{
       reason: :invalid_execute_arguments,
       details: %{
         plan_iri?: is_binary(plan_iri),
         handlers?: is_map(handlers),
         context?: is_map(context),
         options?: is_list(options) and Keyword.keyword?(options)
       }
     }}
  end

  defp do_execute(plan_iri, handlers, input, context, options) do
    {option_run_id, reactor_options} = Keyword.pop(options, :run_id)
    run_id = option_run_id || Map.get(context, :run_id) || new_run_id()
    {identity, reactor_options} = Keyword.pop(reactor_options, :receipt_identity, [])
    {receipt_binding, reactor_options} = Keyword.pop(reactor_options, :receipt_binding)
    {input_spec, reactor_options} = Keyword.pop(reactor_options, :input_spec)

    with :ok <- assert_context_free_of_reserved_keys(context),
         :ok <- admit_input(plan_iri, input, input_spec),
         {:ok, reactor} <- Compiler.compile(plan_iri, handlers) do
      started_at = DateTime.utc_now()
      started_mono = System.monotonic_time(:microsecond)
      context = Map.put(context, :run_id, run_id)

      outcome =
        Reactor.run(
          reactor,
          %{input: input},
          context,
          Keyword.put(reactor_options, :run_id, run_id)
        )

      # p-plan:correspondsToStep source: handler keys are the step IRIs the
      # compiler bound the realizations to (Compiler.add_step/5 fetches the
      # handler by `step.iri`). No handlers -> no claim (honest absence), the
      # same reading as Workflow.Runtime.evidence_opts/3.
      receipt_opts =
        case Map.keys(handlers) do
          [] -> identity
          step_iris -> Keyword.put(identity, :corresponds_to_steps, step_iris)
        end

      # P6 receipt binding: a caller-supplied `:receipt_binding` opt binds the
      # receipt to canonical {plan, inputs, tape, outcome} — two plans with the
      # same result then get different release receipt digests.
      receipt_opts =
        if receipt_binding,
          do: [receipt_binding: receipt_binding] ++ receipt_opts,
          else: receipt_opts

      receipt =
        ExecutionReceipt.observe(
          plan_iri,
          run_id,
          outcome,
          started_at,
          started_mono,
          receipt_opts
        )

      {outcome, receipt}
    end
  end

  @reserved_context_keys [:ash_pplan]

  defp assert_context_free_of_reserved_keys(context) do
    case Enum.filter(@reserved_context_keys, &Map.has_key?(context, &1)) do
      [] ->
        :ok

      reserved ->
        {:error,
         %Compiler.Error{reason: :reserved_context_keys, details: %{keys: Enum.sort(reserved)}}}
    end
  end

  defp admit_input(_plan_iri, _input, nil), do: :ok

  defp admit_input(plan_iri, input, input_spec)
       when is_map(input_spec) and not is_struct(input_spec) and is_map(input) and
              not is_struct(input) do
    case InputAdmission.admit(plan_iri, input, input_spec) do
      :ok ->
        :ok

      {:error, {:input_refused, violations}} ->
        {:error,
         %Compiler.Error{
           reason: :input_refused,
           details: %{plan_iri: plan_iri, violations: violations}
         }}
    end
  end

  defp admit_input(plan_iri, input, input_spec)
       when is_map(input_spec) and not is_struct(input_spec) do
    {:error,
     %Compiler.Error{
       reason: :input_refused,
       details: %{
         plan_iri: plan_iri,
         violations: [%{var: "__input__", law: :type, got: input}]
       }
     }}
  end

  defp admit_input(plan_iri, _input, input_spec) do
    {:error,
     %Compiler.Error{
       reason: :invalid_input_spec,
       details: %{plan_iri: plan_iri, input_spec: input_spec}
     }}
  end

  @doc """
  Returns a step's P-PLAN predecessor results, keyed by predecessor step IRI.

  Call this from inside a Reactor step with the arguments and context Reactor
  handed it. `p-plan:isPrecededBy` becomes a real Reactor result dependency, so
  a step can observe what preceded it without ash_pplan holding any execution
  state of its own.

      def run(arguments, context, _options) do
        %{"https://w3id.org/ash-pplan#AuthorizePayment" => authorization} =
          AshPPlan.predecessor_results(arguments, context)

        {:ok, authorization}
      end
  """
  def predecessor_results(arguments, %{ash_pplan: %{predecessor_arguments: bindings}})
      when is_map(arguments) and is_map(bindings) do
    Map.new(bindings, fn {predecessor, argument_name} ->
      {predecessor, Map.get(arguments, argument_name)}
    end)
  end

  def predecessor_results(arguments, _context) when is_map(arguments), do: %{}

  @doc "Executes a Reactor without introducing an ash_pplan execution runtime."
  def run(reactor, inputs, context \\ %{}, options \\ []) do
    Reactor.run(reactor, inputs, context, options)
  end

  alias AshPPlan.Workflow.Runtime, as: WorkflowRuntime

  @doc "Workflow lifecycle: validate and project a workflow to its P-PLAN plan."
  def workflow_plan(workflow, opts \\ []), do: WorkflowRuntime.plan(workflow, opts)

  @doc "Workflow lifecycle: resolve a lawful provider for every task."
  def workflow_resolve(workflow, opts \\ []), do: WorkflowRuntime.resolve(workflow, opts)

  @doc "Workflow lifecycle: plan, resolve and run through Reactor."
  def workflow_run(workflow, inputs \\ %{}, opts \\ []),
    do: WorkflowRuntime.run(workflow, inputs, opts)

  @doc "Workflow lifecycle: resume a halted or failed run state."
  def workflow_resume(run_state, opts \\ []), do: WorkflowRuntime.resume(run_state, opts)

  @doc "Workflow lifecycle: observe a Reactor outcome and seal a failed provider."
  def workflow_observe(run_state, outcome, opts \\ []),
    do: WorkflowRuntime.observe(run_state, outcome, opts)

  @doc "Workflow lifecycle: structural view."
  def workflow_inspect(workflow), do: WorkflowRuntime.inspect(workflow)

  @doc "Workflow lifecycle: answer the PRD section 37 questions."
  def workflow_explain(workflow_or_run, opts \\ []),
    do: WorkflowRuntime.explain(workflow_or_run, opts)

  @doc "Workflow lifecycle: validate structure and authority."
  def workflow_validate(workflow), do: WorkflowRuntime.validate(workflow)

  @doc "Workflow lifecycle: project to :pplan, :hddl, :fond or :reactor."
  def workflow_project(workflow, kind, opts \\ []),
    do: WorkflowRuntime.project(workflow, kind, opts)

  @doc """
  Builds a Hierarchical Task Network (`%AshPPlan.HTN{}`) domain from primitive
  `actions` and compound decomposition `methods`.
  """
  def htn_domain(actions, methods \\ [], metadata \\ %{}),
    do: HTN.new(actions, methods, metadata)

  @doc """
  Plans over an `%AshPPlan.HTN{}` domain (or runs STRIPS state-space search when
  given `initial_state`, `goal_state`, `actions`).
  """
  def htn_plan(domain_or_initial, tasks_or_goal, initial_or_actions \\ [], opts \\ []),
    do: HTN.plan(domain_or_initial, tasks_or_goal, initial_or_actions, opts)

  @doc "Decomposes a compound/primitive task network against an `%AshPPlan.HTN{}` domain."
  def htn_decompose(domain, tasks, initial_state, opts \\ []),
    do: HTN.decompose(domain, tasks, initial_state, opts)

  @doc """
  Projects an `%AshPPlan.Workflow.Model{}` into an `%AshPPlan.HTN{}` domain and
  root task network. Returns `{:error, %{reason: :cyclic_methods, tasks: [...]}}`
  when the workflow's methods form a cycle (no root compound task exists).
  """
  def htn_from_workflow(workflow, opts \\ []),
    do: HTN.from_workflow(workflow, opts)

  @doc """
  Solves an HDDL domain + problem pair (via Ex4pm.Engine.Ferroplan when loaded
  or native HTN decomposition). The problem file is parsed and grounded against
  the domain; a content-less or unparseable problem is a typed
  `{:error, %{reason: :invalid_problem_file}}` refusal unless
  `opts[:allow_stub_problem]` admits it (the solved result then carries
  `problem_file_used: false`).
  """
  def hddl_solve(domain_hddl, problem_hddl, limits \\ nil, opts \\ []),
    do: HTN.hddl_solve(domain_hddl, problem_hddl, limits, opts)

  @doc "Runs a hierarchical plan via Ex4pm.Engine.Ferroplan, Ex4pmEngine.Wasm.HtnPlan, or native AshPPlan.HTN."
  def hierarchical_plan(problem, limits \\ nil, opts \\ []),
    do: HTN.hierarchical_plan(problem, limits, opts)

  defp new_run_id do
    suffix = 16 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)
    "ash-pplan-" <> suffix
  end
end
