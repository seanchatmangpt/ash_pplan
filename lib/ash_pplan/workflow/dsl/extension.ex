defmodule AshPPlan.Workflow.Dsl.Task do
  @moduledoc "DSL entity struct for `task`. `after` maps to `AshPPlan.Workflow.Task.depends_on`."
  defstruct [
    :id,
    :__identifier__,
    :capability,
    :__spark_metadata__,
    after: [],
    outcomes: [],
    properties: [],
    evidence: [],
    authority: :construct,
    compensation: nil
  ]
end

defmodule AshPPlan.Workflow.Dsl.Method do
  @moduledoc "DSL entity struct for `method` (an HDDL decomposition of a compound task)."
  defstruct [:id, :__identifier__, :task, :precondition, :__spark_metadata__, subtasks: []]
end

defmodule AshPPlan.Workflow.Dsl.Info do
  @moduledoc """
  Introspection and lenient model construction for `AshPPlan.Workflow` DSL modules.

  Construction here never validates; verifiers (and `AshPPlan.Workflow.Model.new/1`)
  own validation, so an invalid DSL still produces a model that the verifiers can
  reject with a precise error.
  """

  alias AshPPlan.Workflow.Dsl.Method, as: MethodEntity
  alias AshPPlan.Workflow.Dsl.Task, as: TaskEntity
  alias AshPPlan.Workflow.Model

  @doc "Raw task entities declared in a DSL module or dsl_state."
  def tasks(dsl), do: entities(dsl, TaskEntity)
  @doc "Raw method entities declared in a DSL module or dsl_state."
  def methods(dsl), do: entities(dsl, MethodEntity)

  @doc "Goal option."
  def goal(dsl), do: Spark.Dsl.Extension.get_opt(dsl, [:workflow], :goal, nil)

  @doc "Workflow name (string); defaults to the underscored last module segment."
  def name(dsl, module \\ nil) do
    case Spark.Dsl.Extension.get_opt(dsl, [:workflow], :name, nil) do
      nil -> default_name(module || Spark.Dsl.Extension.get_persisted(dsl, :module))
      name -> to_string(name)
    end
  end

  @doc "Version option."
  def version(dsl), do: Spark.Dsl.Extension.get_opt(dsl, [:workflow], :version, 1)

  @doc "Build a `Model` struct without validating it."
  @spec build(term(), module() | nil) :: Model.t()
  def build(dsl, module \\ nil) do
    tasks = dsl |> tasks() |> Enum.map(&to_task/1) |> Enum.sort_by(& &1.id)

    %Model{
      name: name(dsl, module),
      version: version(dsl),
      goal: goal(dsl),
      tasks: tasks,
      methods: dsl |> methods() |> Enum.map(&to_method/1) |> Enum.sort_by(& &1.id),
      outcome_topology: Map.new(tasks, &{&1.id, &1.outcomes})
    }
  end

  defp entities(dsl, struct) do
    dsl
    |> Spark.Dsl.Extension.get_entities([:workflow])
    |> Enum.filter(&match?(%{__struct__: ^struct}, &1))
  end

  defp to_task(%TaskEntity{} = t) do
    Model.task(%{
      id: t.id,
      capability: capability_string(t.capability),
      depends_on: List.wrap(t.after),
      outcomes: List.wrap(t.outcomes),
      properties: List.wrap(t.properties),
      evidence: List.wrap(t.evidence),
      authority: t.authority,
      compensation: t.compensation
    })
  end

  defp to_method(%MethodEntity{} = m) do
    Model.method(%{
      id: m.id,
      task: m.task,
      subtasks: List.wrap(m.subtasks),
      precondition: m.precondition
    })
  end

  defp capability_string(nil), do: nil
  defp capability_string(cap) when is_atom(cap), do: Atom.to_string(cap)
  defp capability_string(cap), do: cap

  defp default_name(nil), do: "workflow"

  defp default_name(module) do
    module |> Module.split() |> List.last() |> Macro.underscore()
  end
end

defmodule AshPPlan.Workflow.Dsl do
  @moduledoc """
  Spark extension behind `use AshPPlan.Workflow`.

      defmodule MyFlow do
        use AshPPlan.Workflow

        workflow do
          goal "ship"

          task :observe, capability: "Repository.Observe", outcomes: [:ok]
          task :build, capability: "Work.Select", after: [:observe]
        end
      end

  `after` is passed as a keyword option (it is a reserved word and cannot be a
  do-block call). It maps to `AshPPlan.Workflow.Task.depends_on`.

  The DSL describes semantics only. It grants no authority: `authority` is a
  ceiling that must not exceed `:construct`.
  """

  alias AshPPlan.Workflow.Dsl.{Method, Task}

  @task %Spark.Dsl.Entity{
    name: :task,
    describe: "A capability requirement with ordering, outcomes and properties.",
    target: Task,
    args: [:id],
    identifier: :id,
    schema: [
      id: [type: :atom, required: true, doc: "Unique task id."],
      capability: [type: {:or, [:string, :atom]}, required: true, doc: "`Family.Name`."],
      after: [type: {:list, :atom}, default: [], doc: "Task ids this task depends on."],
      outcomes: [type: {:list, :atom}, default: [], doc: "Declared nondeterministic outcomes."],
      properties: [type: {:list, :atom}, default: [], doc: "Execution properties."],
      evidence: [type: {:list, :atom}, default: [], doc: "Required evidence kinds."],
      authority: [type: :atom, default: :construct, doc: "Authority ceiling (max :construct)."],
      compensation: [
        type: :any,
        default: nil,
        doc: "Optional compensation term (e.g. `{Mod, :fun, []}` MFA)."
      ]
    ]
  }

  @method %Spark.Dsl.Entity{
    name: :method,
    describe: "An HDDL decomposition of a compound task into ordered subtasks.",
    target: Method,
    args: [:id],
    identifier: :id,
    schema: [
      id: [type: :atom, required: true],
      task: [type: :atom, required: true, doc: "The compound task refined."],
      subtasks: [type: {:list, :atom}, default: [], doc: "Ordered declared task ids."],
      precondition: [type: :any, doc: "Optional applicability condition."]
    ]
  }

  @workflow %Spark.Dsl.Section{
    name: :workflow,
    describe: "Workflow goal, tasks and methods.",
    schema: [
      name: [type: {:or, [:atom, :string]}, doc: "Workflow name (default: module name)."],
      goal: [type: {:or, [:string, :atom]}, doc: "Workflow goal."],
      version: [type: :pos_integer, default: 1]
    ],
    entities: [@task, @method]
  }

  use Spark.Dsl.Extension,
    sections: [@workflow],
    transformers: [AshPPlan.Workflow.Dsl.Transformers.GenerateModel]

  # Verifier enforcement lives entirely in GenerateModel.transform/1 (it runs
  # the four verifiers and raises from the transformer phase, before Spark's
  # after_verify pass, whose errors Spark downgrades to warnings). Listing
  # them here as well would only duplicate-scan already-accepted DSL state.
end

defmodule AshPPlan.Workflow.Dsl.Transformers.GenerateModel do
  @moduledoc "Generates `__ash_pplan_workflow__/0` returning the normalized `Model`."
  use Spark.Dsl.Transformer

  alias AshPPlan.Workflow.Dsl.Info
  alias Spark.Dsl.Transformer

  @verifiers [
    AshPPlan.Workflow.Dsl.Verifiers.UniqueIds,
    AshPPlan.Workflow.Dsl.Verifiers.CapabilitiesParse,
    AshPPlan.Workflow.Dsl.Verifiers.AcyclicDependencies,
    AshPPlan.Workflow.Dsl.Verifiers.OutcomeClosure
  ]

  @impl true
  def transform(dsl_state) do
    # This transformer is the SINGLE enforcement point for the four workflow
    # verifiers: Spark downgrades after_verify errors to warnings, so running
    # them here makes a violated property fail compilation. The extensions
    # (AshPPlan.Workflow.Dsl, AshPPlan.Dsl.PPlan) must not also list them in
    # `verifiers:` — that would only duplicate-scan already-accepted state.
    case Enum.find_value(@verifiers, &failure(&1, dsl_state)) do
      nil -> generate(dsl_state)
      error -> {:error, error}
    end
  end

  defp failure(verifier, dsl_state) do
    case verifier.verify(dsl_state) do
      {:error, error} -> error
      _ -> nil
    end
  end

  defp generate(dsl_state) do
    module = Transformer.get_persisted(dsl_state, :module)
    escaped = dsl_state |> Info.build(module) |> Macro.escape()

    {:ok,
     Transformer.eval(
       dsl_state,
       [escaped: escaped],
       quote do
         @doc "The normalized workflow model declared by this module's DSL."
         def __ash_pplan_workflow__ do
           unquote(escaped)
         end
       end
     )}
  end
end
