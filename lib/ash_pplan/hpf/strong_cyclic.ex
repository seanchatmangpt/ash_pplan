defmodule AshPPlan.HPF.StrongCyclic do
  @moduledoc """
  Strong-cyclic policy verification and synthesis over a finite FOND domain (pure).

  A domain is `%{initial: state, goals: [state], transitions: %{state => %{action => [outcome]}}}`.
  A policy is `%{state => action}`. Cycles are legal (retry loops); dead ends and states that
  cannot reach a goal under the policy are not. Refusals: `0xE52D` (not strong-cyclic) and
  `0xE812` (vacuous domain), via `AshPPlan.HPF.Refusal`.

  Digests are SHA-512 over the canonical (sorted, deterministic) term encoding of the policy.
  """

  alias AshPPlan.HPF.Refusal

  @type state :: term()
  @type action :: term()
  @type domain :: %{
          required(:initial) => state(),
          required(:goals) => [state()] | MapSet.t(),
          required(:transitions) => %{state() => %{action() => [state()]}}
        }
  @type policy :: %{state() => action()}

  @doc "Lowercase hex SHA-512 of the canonical policy term."
  @spec digest(policy()) :: String.t()
  def digest(policy) when is_map(policy) do
    policy
    |> Map.to_list()
    |> Enum.sort()
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha512, &1))
    |> Base.encode16(case: :lower)
  end

  @doc """
  Verifies `policy` against `domain`.

  Returns `{:ok, evidence}` with `%{provenance: :verified, digest: hex, semantics: :strong_cyclic,
  reachable: n}` or a typed refusal.
  """
  @spec verify(domain(), policy()) :: {:ok, map()} | {:error, Refusal.t()}
  def verify(domain, policy) when is_map(domain) and is_map(policy) do
    goals = goal_set(domain)

    if MapSet.size(goals) == 0 do
      Refusal.error(:vacuous, %{reason: :empty_goals})
    else
      case walk([domain.initial], MapSet.new(), [], domain, policy, goals) do
        {:error, detail} ->
          Refusal.error(:fond_not_strong_cyclic, detail)

        {:ok, seen, edges} ->
          good = reach_goal(seen, edges, goals)
          bad = seen |> MapSet.difference(good) |> Enum.sort()

          if bad == [] do
            {:ok,
             %{
               provenance: :verified,
               digest: digest(policy),
               semantics: :strong_cyclic,
               reachable: MapSet.size(seen)
             }}
          else
            Refusal.error(:fond_not_strong_cyclic, %{reason: :cannot_reach_goal, states: bad})
          end
      end
    end
  end

  @doc """
  Synthesizes a policy by greatest-fixpoint winning-set computation with BFS layering.

  The result is tagged `provenance: :heuristic`; it is only admissible after `verify/2`.
  """
  @spec synthesize(domain()) ::
          {:ok, %{policy: policy(), provenance: :heuristic, win: MapSet.t()}}
          | {:error, Refusal.t()}
  def synthesize(domain) when is_map(domain) do
    goals = goal_set(domain)

    if MapSet.size(goals) == 0 or map_size(domain.transitions) == 0 do
      Refusal.error(:vacuous, %{reason: :empty_goals_or_transitions})
    else
      all = all_states(domain, goals)
      {win, choices} = fixpoint(domain, goals, all)

      if MapSet.member?(win, domain.initial) do
        policy = Map.drop(choices, MapSet.to_list(goals))
        {:ok, %{policy: policy, provenance: :heuristic, win: win}}
      else
        Refusal.error(:fond_not_strong_cyclic, %{
          reason: :initial_not_winning,
          initial: domain.initial
        })
      end
    end
  end

  # -- verification internals ------------------------------------------------

  defp walk([], seen, edges, _d, _p, _g), do: {:ok, seen, edges}

  defp walk([s | rest], seen, edges, d, p, g) do
    cond do
      MapSet.member?(seen, s) ->
        walk(rest, seen, edges, d, p, g)

      MapSet.member?(g, s) ->
        walk(rest, MapSet.put(seen, s), edges, d, p, g)

      true ->
        case Map.fetch(p, s) do
          :error ->
            {:error, %{reason: :missing_action, state: s}}

          {:ok, a} ->
            case outcomes(d, s, a) do
              [] ->
                {:error, %{reason: :dead_end, state: s, action: a}}

              outs ->
                walk(
                  outs ++ rest,
                  MapSet.put(seen, s),
                  Enum.map(outs, &{s, &1}) ++ edges,
                  d,
                  p,
                  g
                )
            end
        end
    end
  end

  defp reach_goal(seen, edges, goals) do
    preds = Enum.group_by(edges, &elem(&1, 1), &elem(&1, 0))
    start = goals |> MapSet.intersection(seen) |> MapSet.to_list()
    back(start, preds, MapSet.new(start))
  end

  defp back([], _preds, good), do: good

  defp back([s | rest], preds, good) do
    new =
      preds
      |> Map.get(s, [])
      |> Enum.reject(&MapSet.member?(good, &1))
      |> Enum.uniq()

    back(new ++ rest, preds, Enum.reduce(new, good, &MapSet.put(&2, &1)))
  end

  # -- synthesis internals ---------------------------------------------------

  defp fixpoint(domain, goals, win) do
    {reached, choices} = lfp(domain, goals, win)

    if MapSet.equal?(reached, win) do
      {win, choices}
    else
      fixpoint(domain, goals, reached)
    end
  end

  # Least fixpoint of goal reachability restricted to actions whose outcomes stay inside `win`.
  defp lfp(domain, goals, win) do
    layers = goals |> MapSet.intersection(win) |> Map.new(&{&1, 0})
    {layers, choices} = layer(domain, win, layers, %{}, 1)
    {layers |> Map.keys() |> MapSet.new(), choices}
  end

  defp layer(domain, win, layers, choices, n) do
    additions =
      win
      |> MapSet.to_list()
      |> Enum.sort()
      |> Enum.reject(&Map.has_key?(layers, &1))
      |> Enum.flat_map(fn s ->
        case safe_action(domain, s, win, layers) do
          {:ok, a} -> [{s, a}]
          :none -> []
        end
      end)

    case additions do
      [] ->
        {layers, choices}

      _ ->
        layers = Enum.reduce(additions, layers, fn {s, _}, acc -> Map.put(acc, s, n) end)
        choices = Enum.reduce(additions, choices, fn {s, a}, acc -> Map.put(acc, s, a) end)
        layer(domain, win, layers, choices, n + 1)
    end
  end

  defp safe_action(domain, s, win, layers) do
    domain.transitions
    |> Map.get(s, %{})
    |> Enum.sort()
    |> Enum.find_value(:none, fn {a, outs} ->
      if outs != [] and Enum.all?(outs, &MapSet.member?(win, &1)) and
           Enum.any?(outs, &Map.has_key?(layers, &1)) do
        {:ok, a}
      end
    end)
  end

  # -- shared ----------------------------------------------------------------

  defp outcomes(domain, s, a) do
    domain.transitions |> Map.get(s, %{}) |> Map.get(a, [])
  end

  defp goal_set(domain), do: MapSet.new(Map.get(domain, :goals, []))

  defp all_states(domain, goals) do
    from_transitions =
      Enum.flat_map(domain.transitions, fn {s, acts} ->
        [s | Enum.flat_map(acts, fn {_a, outs} -> outs end)]
      end)

    MapSet.new([domain.initial | from_transitions]) |> MapSet.union(goals)
  end
end
