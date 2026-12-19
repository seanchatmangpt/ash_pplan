defmodule AshPPlan.Workflow.Dsl.Verifiers.Helpers do
  @moduledoc false
  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  def module(dsl_state), do: Transformer.get_persisted(dsl_state, :module)

  def error(dsl_state, path, message) do
    {:error, DslError.exception(module: module(dsl_state), path: path, message: message)}
  end
end

defmodule AshPPlan.Workflow.Dsl.Verifiers.UniqueIds do
  @moduledoc "Task ids and method ids must be unique; method references must resolve."
  use Spark.Dsl.Verifier

  alias AshPPlan.Workflow.Dsl.Info
  alias AshPPlan.Workflow.Dsl.Verifiers.Helpers

  @impl true
  def verify(dsl_state) do
    tasks = Enum.map(Info.tasks(dsl_state), & &1.id)
    methods = Enum.map(Info.methods(dsl_state), & &1.id)

    with :ok <- unique(dsl_state, :task, tasks),
         :ok <- unique(dsl_state, :method, methods) do
      method_refs(dsl_state, MapSet.new(tasks))
    end
  end

  defp unique(dsl_state, kind, ids) do
    case ids -- Enum.uniq(ids) do
      [] ->
        :ok

      dup ->
        Helpers.error(
          dsl_state,
          [:workflow, kind],
          "duplicate #{kind} ids: #{inspect(Enum.uniq(dup))}"
        )
    end
  end

  defp method_refs(dsl_state, task_ids) do
    unknown =
      dsl_state
      |> Info.methods()
      |> Enum.flat_map(fn m ->
        m.subtasks |> List.wrap() |> Enum.reject(&MapSet.member?(task_ids, &1))
      end)

    case unknown do
      [] ->
        :ok

      _ ->
        Helpers.error(
          dsl_state,
          [:workflow, :method],
          "methods reference undeclared tasks: #{inspect(Enum.uniq(unknown))}"
        )
    end
  end
end

defmodule AshPPlan.Workflow.Dsl.Verifiers.CapabilitiesParse do
  @moduledoc "Every task capability must parse via `AshPPlan.Capability.parse/1`; authority must not exceed :construct."
  use Spark.Dsl.Verifier

  alias AshPPlan.Capability
  alias AshPPlan.Workflow.Dsl.Info
  alias AshPPlan.Workflow.Dsl.Verifiers.Helpers

  @authorities [:none, :observe, :select, :construct]

  @impl true
  def verify(dsl_state) do
    dsl_state
    |> Info.tasks()
    |> Enum.find_value(:ok, fn task ->
      cond do
        match?({:error, _}, Capability.parse(task.capability)) ->
          Helpers.error(
            dsl_state,
            [:workflow, :task, task.id],
            "task #{inspect(task.id)} has unparseable capability #{inspect(task.capability)} (expected Family.Name)"
          )

        task.authority not in @authorities ->
          Helpers.error(
            dsl_state,
            [:workflow, :task, task.id],
            "task #{inspect(task.id)} authority #{inspect(task.authority)} exceeds ceiling :construct"
          )

        true ->
          nil
      end
    end)
  end
end

defmodule AshPPlan.Workflow.Dsl.Verifiers.AcyclicDependencies do
  @moduledoc "`after` references must resolve and the dependency graph must be acyclic."
  use Spark.Dsl.Verifier

  alias AshPPlan.Workflow.Dsl.Info
  alias AshPPlan.Workflow.Dsl.Verifiers.Helpers

  @impl true
  def verify(dsl_state) do
    graph = Map.new(Info.tasks(dsl_state), &{&1.id, List.wrap(&1.after)})

    case graph |> Map.values() |> List.flatten() |> Enum.reject(&Map.has_key?(graph, &1)) do
      [] ->
        check_cycles(dsl_state, graph)

      missing ->
        Helpers.error(
          dsl_state,
          [:workflow, :task],
          "unknown dependencies: #{inspect(Enum.uniq(missing))}"
        )
    end
  end

  defp check_cycles(dsl_state, graph) do
    case cyclic_nodes(graph) do
      [] ->
        :ok

      nodes ->
        Helpers.error(
          dsl_state,
          [:workflow, :task],
          "dependency cycle among tasks: #{inspect(nodes)}"
        )
    end
  end

  # Kahn elimination: whatever cannot be removed lies on or behind a cycle.
  defp cyclic_nodes(graph) do
    case Enum.filter(graph, fn {_id, deps} -> deps == [] end) do
      [] ->
        graph |> Map.keys() |> Enum.sort()

      ready ->
        done = MapSet.new(ready, &elem(&1, 0))

        rest =
          graph
          |> Map.drop(MapSet.to_list(done))
          |> Map.new(fn {id, deps} -> {id, Enum.reject(deps, &MapSet.member?(done, &1))} end)

        if rest == %{}, do: [], else: cyclic_nodes(rest)
    end
  end
end

defmodule AshPPlan.Workflow.Dsl.Verifiers.OutcomeClosure do
  @moduledoc """
  Outcome well-formedness per task: declared outcomes are unique atoms. (The DSL
  has no outcome-reference construct — no task field names another task's
  outcomes — so there is no cross-task outcome closure to check here. The only
  real closure property, `terminal_outcomes ⊆ outcomes`, is a runtime-struct
  invariant enforced by `AshPPlan.Workflow.Model.validate/1`, not a DSL-level
  one.)
  """
  use Spark.Dsl.Verifier

  alias AshPPlan.Workflow.Dsl.Info
  alias AshPPlan.Workflow.Dsl.Verifiers.Helpers

  @impl true
  def verify(dsl_state) do
    dsl_state
    |> Info.tasks()
    |> Enum.find_value(:ok, fn task ->
      outcomes = List.wrap(task.outcomes)

      cond do
        outcomes != Enum.uniq(outcomes) ->
          Helpers.error(
            dsl_state,
            [:workflow, :task, task.id],
            "task #{inspect(task.id)} declares duplicate outcomes"
          )

        Enum.any?(outcomes, &(not is_atom(&1) or is_nil(&1))) ->
          Helpers.error(
            dsl_state,
            [:workflow, :task, task.id],
            "task #{inspect(task.id)} has non-atom outcomes"
          )

        true ->
          nil
      end
    end)
  end
end
