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
