defmodule AshPPlan.FOND.Corpus do
  @moduledoc """
  Seeded finite FOND corpus generator for replayable differential campaigns.

  It intentionally produces valid domains with policies that may be incomplete
  or unavailable so refusal paths are represented alongside admitted policies.
  """

  @spec seeded(pos_integer(), {integer(), integer(), integer()}) :: [map()]
  def seeded(count, seed \\ {11, 29, 47}) when is_integer(count) and count > 0 do
    rand = :rand.seed_s(:exsss, seed)

    {cases, _rand} =
      Enum.map_reduce(1..count, rand, fn index, state ->
        generate_case(index, state)
      end)

    cases
  end

  defp generate_case(index, rand) do
    {n, rand} = uniform(rand, 5)
    states = for i <- 0..n, do: "s#{index}_#{i}"
    {goal, rand} = pick(rand, states)
    goals = [goal]

    {transitions, rand} =
      Enum.map_reduce(states, rand, fn state, rand ->
        if state == goal do
          {{state, %{}}, rand}
        else
          {outcome_count, rand} = uniform(rand, min(3, length(states)))
          {outcomes, rand} = picks(rand, states, outcome_count)
          {{state, %{advance: Enum.uniq(outcomes)}}, rand}
        end
      end)

    transitions = Map.new(transitions)

    {policy, rand} =
      Enum.reduce(states, {%{}, rand}, fn state, {policy, rand} ->
        cond do
          state == goal ->
            {policy, rand}

          true ->
            {roll, rand} = uniform(rand, 10)

            cond do
              roll == 1 -> {policy, rand}
              roll == 2 -> {Map.put(policy, state, :invented), rand}
              true -> {Map.put(policy, state, :advance), rand}
            end
        end
      end)

    {initial, rand} = pick(rand, states)

    {%{
       id: "seeded-#{index}",
       transitions: transitions,
       goals: goals,
       policy: policy,
       initial: initial
     }, rand}
  end

  defp picks(rand, list, count) do
    Enum.map_reduce(1..count, rand, fn _, rand -> pick(rand, list) end)
  end

  defp pick(rand, list) do
    {i, rand} = uniform(rand, length(list))
    {Enum.at(list, i - 1), rand}
  end

  defp uniform(rand, n), do: :rand.uniform_s(n, rand)
end

defmodule AshPPlan.FOND.Subject do
  @moduledoc """
  Exact-subject identity for FOND policy courts.

  The subject is the tuple `domain × policy × initial × mode`. Identity is
  deterministic over normalized Erlang terms and carries no authority.

  Normalization uses `AshPPlan.FOND.strict_sort/1` everywhere, so subjects
  that differ only in how an equal-comparing term was spelled (`1` vs `1.0`,
  key insertion order) bind to the same id and `same?/2` holds: identity is
  over terms, not spellings.
  """

  alias AshPPlan.FOND

  @spec bind(FOND.t(), FOND.policy(), FOND.state(), FOND.mode()) ::
          map() | {:error, map()}
  def bind(%FOND{} = domain, policy, initial, mode)
      when is_map(policy) and mode in [:strong, :strong_cyclic, :weak] do
    normalized = %{
      states: domain.states |> MapSet.to_list() |> FOND.strict_sort(),
      goals: domain.goals |> MapSet.to_list() |> FOND.strict_sort(),
      transitions: normalize_transitions(domain.transitions),
      policy: policy |> Map.to_list() |> FOND.strict_sort(),
      initial: initial,
      mode: mode
    }

    bytes = :erlang.term_to_binary(normalized, [:deterministic])
    raw = :crypto.hash(:sha512, bytes)
    digest = Base.encode16(raw, case: :lower)
    ni = "ni:///sha-512;" <> Base.url_encode64(raw, padding: false)

    %{
      schema: "ash_pplan/fond-subject/v1",
      id: ni,
      digest: digest,
      mode: mode,
      initial: initial,
      state_count: MapSet.size(domain.states),
      goal_count: MapSet.size(domain.goals),
      policy_decisions: map_size(policy),
      normalized: normalized
    }
  end

  def bind(_domain, policy, initial, mode),
    do: {:error, %{reason: :invalid_policy_request, policy: policy, initial: initial, mode: mode}}

  @spec same?(map(), map()) :: boolean()
  def same?(%{id: id}, %{id: id}), do: true
  def same?(_, _), do: false

  defp normalize_transitions(transitions) do
    transitions
    |> FOND.strict_sort()
    |> Enum.map(fn {state, actions} ->
      {state,
       actions
       |> FOND.strict_sort()
       |> Enum.map(fn {action, outcomes} -> {action, FOND.strict_sort(outcomes)} end)}
    end)
  end
end

defmodule AshPPlan.FOND.Projection do
  @moduledoc """
  Provider-neutral projection of a FOND subject and its current validator
  disposition. Projection authority is always NONE.
  """

  alias AshPPlan.FOND
  alias AshPPlan.FOND.{Subject, Trace}

  @spec portable(FOND.t(), FOND.policy(), FOND.state(), FOND.mode()) :: map()
  def portable(%FOND{} = domain, policy, initial, mode) do
    case Subject.bind(domain, policy, initial, mode) do
      %{id: subject_id} ->
        validation = FOND.validate_policy(domain, policy, initial, mode)

        %{
          schema: "ash_pplan/fond-projection/v1",
          subject_id: subject_id,
          authority: :NONE,
          initial: initial,
          mode: mode,
          goals: domain.goals |> MapSet.to_list() |> Enum.sort(),
          states: domain.states |> MapSet.to_list() |> Enum.sort(),
          policy: policy |> Enum.sort(),
          edges: Trace.edges(domain, policy),
          validator: normalize(validation)
        }

      {:error, reason} ->
        %{
          schema: "ash_pplan/fond-projection/v1",
          subject_id: nil,
          authority: :NONE,
          initial: initial,
          mode: mode,
          validator: %{verdict: :refused, report: reason}
        }
    end
  end

  defp normalize({:ok, report}), do: %{verdict: :admitted, report: report}
  defp normalize({:error, report}), do: %{verdict: :refused, report: report}
end
