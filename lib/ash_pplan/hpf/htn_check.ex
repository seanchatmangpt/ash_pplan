defmodule AshPPlan.HPF.HTNCheck do
  @moduledoc """
  Finite HTN decomposition check (pure).

  Domain shape:

      %{
        initial: [fact],
        goal: [fact],
        primitives: %{task => %{pre: [fact], add: [fact], del: [fact]}},
        methods: %{task => [%{name: term, pre: [fact], subtasks: [task]}]}
      }

  `decompose/2` chooses, per compound task, the first method (in declaration order) that is
  applicable and whose subtasks decompose; the choice is committed once made. It refuses with
  `0xE830` when no method applies, when a `{task, state}` pair repeats along a decomposition
  path (cyclic decomposition), or when the goal is not satisfied by the final state.
  """

  alias AshPPlan.HPF.Refusal

  @type task :: term()

  @doc "Decomposes `root` against `htn`; returns the primitive plan and final state."
  @spec decompose(map(), task()) ::
          {:ok, %{plan: [task()], final_state: MapSet.t()}} | {:error, Refusal.t()}
  def decompose(htn, root) when is_map(htn) do
    state = MapSet.new(Map.get(htn, :initial, []))

    case seq([root], state, [], htn) do
      {:ok, plan, final} ->
        missing = htn |> Map.get(:goal, []) |> Enum.reject(&MapSet.member?(final, &1))

        if missing == [] do
          {:ok, %{plan: plan, final_state: final}}
        else
          Refusal.error(:htn_unsatisfiable, %{reason: :goal_unreachable, missing: missing})
        end

      {:error, detail} ->
        Refusal.error(:htn_unsatisfiable, detail)
    end
  end

  defp seq([], state, _stack, _htn), do: {:ok, [], state}

  defp seq([task | rest], state, stack, htn) do
    with {:ok, plan1, state1} <- one(task, state, stack, htn),
         {:ok, plan2, state2} <- seq(rest, state1, stack, htn) do
      {:ok, plan1 ++ plan2, state2}
    end
  end

  defp one(task, state, stack, htn) do
    prims = Map.get(htn, :primitives, %{})
    methods = Map.get(htn, :methods, %{})

    cond do
      Map.has_key?(prims, task) ->
        apply_primitive(task, Map.fetch!(prims, task), state)

      Map.has_key?(methods, task) ->
        key = {task, state}

        if key in stack do
          {:error, %{reason: :cyclic_decomposition, task: task}}
        else
          try_methods(task, Map.fetch!(methods, task), state, [key | stack], htn)
        end

      true ->
        {:error, %{reason: :no_applicable_method, task: task}}
    end
  end

  defp apply_primitive(task, op, state) do
    pre = Map.get(op, :pre, [])

    if Enum.all?(pre, &MapSet.member?(state, &1)) do
      next =
        state
        |> MapSet.difference(MapSet.new(Map.get(op, :del, [])))
        |> MapSet.union(MapSet.new(Map.get(op, :add, [])))

      {:ok, [task], next}
    else
      {:error, %{reason: :primitive_not_applicable, task: task}}
    end
  end

  defp try_methods(task, methods, state, stack, htn) do
    applicable =
      Enum.filter(methods, fn m ->
        Enum.all?(Map.get(m, :pre, []), &MapSet.member?(state, &1))
      end)

    if applicable == [] do
      {:error, %{reason: :no_applicable_method, task: task}}
    else
      first_success(applicable, task, state, stack, htn, nil)
    end
  end

  defp first_success([], _task, _state, _stack, _htn, last_error), do: {:error, last_error}

  defp first_success([m | rest], task, state, stack, htn, _last) do
    case seq(Map.get(m, :subtasks, []), state, stack, htn) do
      {:ok, _, _} = ok -> ok
      {:error, detail} -> first_success(rest, task, state, stack, htn, detail)
    end
  end
end
