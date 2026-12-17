defmodule AshPPlan.HPF.Refusal do
  @moduledoc """
  Typed refusal registry for the HPF planning kernel (RFC-HPF-26.12.11).

  Owns codes `0xE830`, `0xE52D`..`0xE52E` and `0xE833`..`0xE836` (HPF band per D-i);
  `0xE812` (vacuity), `0xE813` (lease not released) and
  `0xE814` (pin drift) are reused by name only. String names are byte-identical to the
  Python mirror `bin/actuators/hpf_plan.py` in sjira.

  Pure functions, no processes.

  ## Examples

      iex> AshPPlan.HPF.Refusal.code(:cyclic_choice)
      0xE52E

      iex> AshPPlan.HPF.Refusal.format(:cyclic_choice, "a -> b -> a")
      "0xE52E_CYCLIC_CHOICE: a -> b -> a"

      iex> AshPPlan.HPF.Refusal.classify(:loop_choice_body)
      :non_separable_unsound
  """

  @table [
    {:htn_unsatisfiable, 0xE830, "0xE830_HTN_UNSATISFIABLE"},
    {:fond_not_strong_cyclic, 0xE52D, "0xE52D_FOND_NOT_STRONG_CYCLIC"},
    {:cyclic_choice, 0xE52E, "0xE52E_CYCLIC_CHOICE"},
    {:non_separable_unsound, 0xE833, "0xE833_NON_SEPARABLE_UNSOUND"},
    {:missing_saga_compensator, 0xE834, "0xE834_MISSING_SAGA_COMPENSATOR"},
    {:tau_state_leak, 0xE835, "0xE835_TAU_STATE_LEAK"},
    {:heuristic_plan_unverified, 0xE836, "0xE836_HEURISTIC_PLAN_UNVERIFIED"},
    # Reused by name only; owned by sjira.
    {:vacuous, 0xE812, "0xE812_VACUOUS_PLAN"},
    {:lease_not_released, 0xE813, "0xE813_LEASE_NOT_RELEASED"},
    {:pin_drift, 0xE814, "0xE814_PIN_DRIFT"}
  ]

  @type reason ::
          :htn_unsatisfiable
          | :fond_not_strong_cyclic
          | :cyclic_choice
          | :non_separable_unsound
          | :missing_saga_compensator
          | :tau_state_leak
          | :heuristic_plan_unverified
          | :vacuous
          | :lease_not_released
          | :pin_drift

  @type t :: %{code: non_neg_integer(), name: String.t(), reason: reason(), details: term()}

  @classes %{
    cyclic_choice_graph: :cyclic_choice,
    non_separable_block: :non_separable_unsound,
    loop_choice_body: :non_separable_unsound,
    dangling_choice_endpoint: :non_separable_unsound,
    unreachable_choice_child: :non_separable_unsound,
    not_strong_cyclic: :fond_not_strong_cyclic,
    cyclic_decomposition: :htn_unsatisfiable,
    cyclic_methods: :htn_unsatisfiable
  }

  @doc "Registry rows `{reason, integer_code, name}`."
  @spec table() :: [{reason(), non_neg_integer(), String.t()}]
  def table, do: @table

  @doc "Integer code for a reason atom."
  @spec code(reason()) :: non_neg_integer()
  for {reason, code, _name} <- @table do
    def code(unquote(reason)), do: unquote(code)
  end

  @doc "String name for a reason atom."
  @spec name(reason()) :: String.t()
  for {reason, _code, name} <- @table do
    def name(unquote(reason)), do: unquote(name)
  end

  @doc "Formats `\"<NAME>: detail\"`."
  @spec format(reason(), term()) :: String.t()
  def format(reason, detail) when is_binary(detail), do: name(reason) <> ": " <> detail
  def format(reason, detail), do: name(reason) <> ": " <> inspect(detail)

  @doc "Builds the typed error tuple."
  @spec error(reason(), term()) :: {:error, t()}
  def error(reason, details \\ nil) do
    {:error, %{code: code(reason), name: name(reason), reason: reason, details: details}}
  end

  @doc """
  Maps a structural finding atom to its refusal reason; unknown atoms return `:unclassified`.
  """
  @spec classify(atom()) :: reason() | :unclassified
  def classify(atom) when is_atom(atom), do: Map.get(@classes, atom, :unclassified)
end
