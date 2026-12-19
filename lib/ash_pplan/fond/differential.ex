defmodule AshPPlan.FOND.Counterexample do
  @moduledoc """
  Normalizes FOND validator and independent-court refusals into portable,
  typed counterexamples. Counterexamples are evidence about a bounded subject;
  they are not execution receipts or authority.
  """

  @spec from_validator(map(), map()) :: map()
  def from_validator(subject, %{reason: reason} = error) do
    %{
      schema: "ash_pplan/fond-counterexample/v1",
      subject_id: subject.id,
      source: :validator,
      class: classify(reason),
      reason: reason,
      witness: witness(error),
      raw: error
    }
  end

  # A malformed validator refusal (no `:reason`) must become a typed
  # counterexample, not a FunctionClauseError crash in the court path.
  def from_validator(subject, error) do
    %{
      schema: "ash_pplan/fond-counterexample/v1",
      subject_id: subject.id,
      source: :validator,
      class: :unclassifiable_validator_result,
      reason: :unclassifiable_validator_result,
      witness: nil,
      raw: error
    }
  end

  @spec from_checker(map(), map()) :: map()
  def from_checker(subject, %{verdict: :refused, kind: kind} = result) do
    %{
      schema: "ash_pplan/fond-counterexample/v1",
      subject_id: subject.id,
      source: :independent_checker,
      class: classify(kind),
      reason: kind,
      witness: Map.get(result, :witness),
      raw: result
    }
  end

  def from_checker(subject, %{verdict: :refused, reason: reason} = result) do
    %{
      schema: "ash_pplan/fond-counterexample/v1",
      subject_id: subject.id,
      source: :independent_checker,
      class: classify(reason),
      reason: reason,
      witness: witness(result),
      raw: result
    }
  end

  def from_checker(subject, result) do
    %{
      schema: "ash_pplan/fond-counterexample/v1",
      subject_id: subject.id,
      source: :independent_checker,
      class: :unclassifiable_checker_result,
      reason: :unclassifiable_checker_result,
      witness: nil,
      raw: result
    }
  end

  @spec classify(term()) :: atom()
  def classify(reason)
      when reason in [:not_strong, :not_strong_cyclic, :liveness],
      do: :liveness

  def classify(reason)
      when reason in [:missing_policy_action, :unavailable_policy_action, :deadlock],
      do: :deadlock

  def classify(:unknown_initial_state), do: :identity
  def classify(:invalid_policy_request), do: :shape
  def classify(other) when is_atom(other), do: other
  def classify(_), do: :unknown

  defp witness(error) do
    Map.get(error, :losing_states) ||
      Map.get(error, :states_without_goal_path) ||
      Map.get(error, :states) ||
      Map.get(error, :state) ||
      Map.get(error, :witness)
  end
end

defmodule AshPPlan.FOND.Trace do
  @moduledoc """
  Bounded graph traces for a FOND policy.

  Traces are constructed from the explicit transition relation and are useful
  for counterexample explanation and replay fixtures. They do not execute a
  policy.
  """

  alias AshPPlan.FOND

  @spec edges(FOND.t(), FOND.policy()) :: [map()]
  def edges(%FOND{} = domain, policy) when is_map(policy) do
    policy
    |> Enum.sort()
    |> Enum.flat_map(fn {state, action} ->
      domain
      |> FOND.outcomes(state, action)
      |> Enum.with_index()
      |> Enum.map(fn {outcome, index} ->
        %{from: state, action: action, outcome_index: index, to: outcome}
      end)
    end)
  end

  @spec shortest_goal_path(FOND.t(), FOND.policy(), FOND.state()) ::
          {:ok, [FOND.state()]} | {:error, map()}
  def shortest_goal_path(%FOND{} = domain, policy, initial) when is_map(policy) do
    cond do
      not MapSet.member?(domain.states, initial) ->
        {:error, %{reason: :unknown_initial_state, state: initial}}

      MapSet.member?(domain.goals, initial) ->
        {:ok, [initial]}

      true ->
        bfs(domain, policy, [{initial, [initial]}], MapSet.new())
    end
  end

  defp bfs(domain, policy, queue, seen), do: bfs(domain, policy, queue, seen, nil)

  defp bfs(_domain, _policy, [], _seen, first_missing),
    do: first_missing || {:error, %{reason: :no_goal_path}}

  defp bfs(domain, policy, [{state, path} | rest], seen, first_missing) do
    if MapSet.member?(seen, state) do
      bfs(domain, policy, rest, seen, first_missing)
    else
      seen = MapSet.put(seen, state)

      with {:ok, action} <- Map.fetch(policy, state) do
        outcomes = FOND.outcomes(domain, state, action)

        if outcomes == [] do
          unavailable =
            first_missing ||
              {:error, %{reason: :unavailable_policy_action, state: state, action: action}}

          bfs(domain, policy, rest, seen, unavailable)
        else
          next =
            outcomes
            |> Enum.reject(&MapSet.member?(seen, &1))
            |> Enum.sort()
            |> Enum.map(&{&1, path ++ [&1]})

          case Enum.find(next, :__missing__, fn {candidate, _} ->
                 MapSet.member?(domain.goals, candidate)
               end) do
            {_goal, goal_path} -> {:ok, goal_path}
            :__missing__ -> bfs(domain, policy, rest ++ next, seen, first_missing)
          end
        end
      else
        :error ->
          missing = first_missing || {:error, %{reason: :missing_policy_action, state: state}}
          bfs(domain, policy, rest, seen, missing)
      end
    end
  end
end

defmodule AshPPlan.FOND.Differential do
  @moduledoc """
  Differential court joining the native FOND validator with an independent
  checker over the rendered TLA+ model.

  The checker is supplied by the caller. This module owns comparison semantics,
  not the external checker runtime.

  Agreement is verdict-level AND reason-level: `admitted/admitted` agrees, and
  `refused/refused` agrees only when both sides name the SAME error reason
  (the validator's `:reason` / the checker's `:kind` or `:reason`). Two
  refusals with different reasons are a `:differential_mismatch` — a court
  that agrees on "refused" but not on WHY is not agreement.
  """

  alias AshPPlan.FOND
  alias AshPPlan.FOND.{Counterexample, Subject}

  @spec check(FOND.t(), FOND.policy(), FOND.state(), FOND.mode(), (map() -> map())) ::
          {:ok, map()} | {:error, map()}
  def check(%FOND{} = domain, policy, initial, mode, checker)
      when is_map(policy) and mode in [:strong, :strong_cyclic, :weak] and is_function(checker, 1) do
    subject = Subject.bind(domain, policy, initial, mode)
    validator = FOND.validate_policy(domain, policy, initial, mode)

    with {:ok, rendered} <- FOND.to_tla(domain, policy, initial, mode) do
      compare(subject, validator, checker.(rendered))
    end
  end

  def check(_domain, policy, initial, mode, _checker),
    do: {:error, %{reason: :invalid_policy_request, policy: policy, initial: initial, mode: mode}}

  @spec compare(map(), tuple(), map()) :: {:ok, map()} | {:error, map()}
  def compare(subject, validator, checker) do
    native = verdict(validator)
    independent = verdict(checker)

    if agree?(native, reason(validator), independent, reason(checker)) do
      evidence =
        case {native, validator, checker} do
          {:refused, {:error, error}, _} ->
            [
              Counterexample.from_validator(subject, error),
              Counterexample.from_checker(subject, checker)
            ]

          _ ->
            []
        end

      {:ok,
       %{
         schema: "ash_pplan/fond-differential/v1",
         subject_id: subject.id,
         verdict: native,
         agreement: true,
         native: validator,
         independent: checker,
         counterexamples: evidence
       }}
    else
      {:error,
       %{
         schema: "ash_pplan/fond-differential/v1",
         subject_id: subject.id,
         reason: :differential_mismatch,
         agreement: false,
         native_verdict: native,
         independent_verdict: independent,
         native: validator,
         independent: checker
       }}
    end
  end

  # Agreement is verdict-level AND reason-level. `admitted/admitted` agrees
  # outright; `refused/refused` agrees only when both sides name the same
  # error reason up to `Counterexample.classify/1` — the shared equivalence
  # the court already uses to normalize the validator's `:reason` vocabulary
  # (`:not_strong`, `:missing_policy_action`, ...) and the checker's `:kind`
  # vocabulary (`:liveness`, `:deadlock`) onto one class set. Two refusals
  # whose classes differ disagree on WHY and stay a typed mismatch; an
  # untyped refusal (`nil` reason) never agrees with a typed one.
  defp agree?(:refused, reason, :refused, reason)
       when not is_nil(reason) and reason !== :unknown,
       do: true

  defp agree?(:refused, native, :refused, independent)
       when not is_nil(native) and not is_nil(independent) do
    native_class = Counterexample.classify(native)
    native_class !== :unknown and native_class === Counterexample.classify(independent)
  end

  defp agree?(:admitted, _native_reason, :admitted, _independent_reason), do: true
  defp agree?(_, _, _, _), do: false

  defp verdict({:ok, _}), do: :admitted
  defp verdict({:error, _}), do: :refused
  defp verdict(%{verdict: value}) when value in [:admitted, :refused], do: value
  defp verdict(_), do: :unknown

  # The refusal reason each side names: the validator's `:reason`, or the
  # checker's `:kind` (fallback `:reason`). `nil` when the side did not refuse
  # with a typed reason.
  defp reason({:error, %{reason: reason}}), do: reason
  defp reason(%{verdict: :refused, kind: kind}), do: kind
  defp reason(%{verdict: :refused, reason: reason}), do: reason
  defp reason(_), do: nil
end

defmodule AshPPlan.FOND.Replay do
  @moduledoc """
  Deterministic replay bundle for a FOND/TLA differential episode.

  A replay bundle freezes the exact subject identity, rendered model, native
  verdict and optional seed. It is evidence input for a future court, not proof
  that the court was executed.
  """

  alias AshPPlan.FOND
  alias AshPPlan.FOND.Subject
  alias AshPPlan.FOND.TLA.Manifest

  @schema "ash_pplan/fond-replay/v1"

  @doc """
  Total predicate: true when `term` survives `:erlang.term_to_binary([:deterministic])`
  hashing (`fingerprint/1`) without raising or destroying determinism.

  Functions, pids, references, ports and any term containing one at any depth are
  unhashable. Atoms, numbers, binaries, maps, lists and tuples are checked
  structurally, so the predicate never raises and always answers.
  """
  @spec hashable?(term()) :: boolean()
  def hashable?(term) when is_function(term) or is_pid(term) or is_reference(term), do: false
  def hashable?(term) when is_port(term), do: false
  def hashable?([]), do: true

  def hashable?(term) when is_map(term) do
    term |> Map.to_list() |> do_hashable_list()
  end

  def hashable?(term) when is_list(term), do: do_hashable_list(term)

  def hashable?(term) when is_tuple(term) do
    term |> Tuple.to_list() |> do_hashable_list()
  end

  def hashable?(_other), do: true

  defp do_hashable_list([head | tail]), do: hashable?(head) and do_hashable_list(tail)
  defp do_hashable_list([]), do: true
  defp do_hashable_list(improper_tail), do: hashable?(improper_tail)

  @spec build(FOND.t(), FOND.policy(), FOND.state(), FOND.mode(), keyword()) ::
          {:ok, map()} | {:error, map()}
  def build(%FOND{} = domain, policy, initial, mode, opts \\ []) do
    with :ok <- hashable_preflight(initial, Keyword.get(opts, :seed)) do
      subject = Subject.bind(domain, policy, initial, mode)

      with {:ok, rendered} <- FOND.to_tla(domain, policy, initial, mode, opts) do
        native = FOND.validate_policy(domain, policy, initial, mode)

        {:ok,
         %{
           schema: @schema,
           subject: Map.drop(subject, [:normalized]),
           normalized_subject: subject.normalized,
           seed: Keyword.get(opts, :seed),
           native_verdict: verdict(native),
           native_result: native,
           tla: Manifest.from_rendered(rendered)
         }}
      end
    end
  end

  # Hostile-input pre-flight: a replay bundle is hashed with
  # `:erlang.term_to_binary([:deterministic])`, which raises on functions, pids
  # and refs — refuse them typed, tagged with the offending field, before any
  # subject binding or rendering happens.
  defp hashable_preflight(initial, seed) do
    cond do
      not hashable?(initial) -> {:error, {:unhashable_term, :initial}}
      not is_nil(seed) and not hashable?(seed) -> {:error, {:unhashable_term, :seed}}
      true -> :ok
    end
  end

  @spec fingerprint(map()) :: String.t()
  def fingerprint(bundle) when is_map(bundle) do
    digest =
      bundle
      |> Map.delete(:replay_fingerprint)
      |> :erlang.term_to_binary([:deterministic])
      |> then(&:crypto.hash(:sha512, &1))
      |> Base.url_encode64(padding: false)

    "ni:///sha-512;" <> digest
  end

  @spec bind_fingerprint(map()) :: map()
  def bind_fingerprint(bundle), do: Map.put(bundle, :replay_fingerprint, fingerprint(bundle))

  defp verdict({:ok, _}), do: :admitted
  defp verdict({:error, _}), do: :refused
end
