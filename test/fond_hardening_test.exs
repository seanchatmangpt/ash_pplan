defmodule AshPPlan.FONDHardeningTest do
  @moduledoc """
  Fail-closed admission, `:weak` tier court, determinism, and scaling falsifiers
  for `AshPPlan.FOND`, `AshPPlan.FOND.Synthesis`, `Subject`, and `Differential`.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.FOND
  alias AshPPlan.FOND.{Differential, Subject, Synthesis}

  @modes [:strong, :strong_cyclic]

  defp domain!(transitions, goals \\ []) do
    {:ok, domain} = FOND.new(transitions, goals)
    domain
  end

  describe "domain admission" do
    test "validates goals, actions, outcomes, normalization, and hand-built structs" do
      for goals <- [:succeeded, "succeeded", nil, %{succeeded: true}] do
        assert {:error, %{reason: :invalid_goals, goals: ^goals}} =
                 FOND.new(%{pending: %{attempt: [:succeeded]}}, goals)
      end

      assert {:ok, %FOND{goals: goals}} =
               FOND.new(%{pending: %{attempt: [:succeeded]}}, MapSet.new([:succeeded]))

      assert goals == MapSet.new([:succeeded])

      assert {:error, %{reason: :invalid_actions, state: :pending}} =
               FOND.new(%{pending: [:attempt]})

      assert {:error, %{reason: :invalid_nondeterministic_outcomes, action: :attempt}} =
               FOND.new(%{pending: %{attempt: :succeeded}})

      assert domain!(%{s: %{a: [1, 1.0]}}) == domain!(%{s: %{a: [1.0, 1]}})
      assert {:error, %{reason: :invalid_domain, detail: :not_a_fond_domain}} = FOND.check(%{})

      empty_out = %FOND{
        states: MapSet.new([:a, :g]),
        goals: MapSet.new([:g]),
        transitions: %{a: %{noop: []}}
      }

      assert {:error, %{reason: :invalid_domain, detail: :unnormalized_transitions}} =
               FOND.check(empty_out)

      for mode <- @modes do
        assert {:error, {:invalid_domain, %{reason: :invalid_domain}}} =
                 Synthesis.synthesize(empty_out, :a, mode)

        assert {:error, {:invalid_domain, _}} = Synthesis.solvable_states(empty_out, mode)

        assert {:error, %{reason: :invalid_domain}} =
                 FOND.validate_policy(empty_out, %{a: :noop}, :a, mode)
      end

      undeclared = %FOND{
        states: MapSet.new([:a]),
        goals: MapSet.new([:g]),
        transitions: %{a: %{go: [:g]}}
      }

      assert {:error, %{reason: :invalid_domain, detail: :undeclared_states, states: [:g]}} =
               FOND.check(undeclared)
    end
  end

  describe "policy admission and verdict payloads" do
    setup do
      %{
        domain:
          domain!(%{pending: %{attempt: [:pending, :succeeded]}, side: %{wander: [:pending]}}, [
            :succeeded
          ])
      }
    end

    test "refuses unknown/string states, unavailable reachable actions, and malformed requests",
         %{domain: domain} do
      assert {:error, %{reason: :unknown_policy_states, states: [:nowhere]}} =
               FOND.validate_policy(domain, %{pending: :attempt, nowhere: :fly}, :pending)

      assert {:error, %{reason: :unknown_policy_states, states: ["pending"]}} =
               FOND.validate_policy(domain, %{"pending" => :attempt}, :pending)

      assert {:error,
              %{
                reason: :unavailable_policy_action,
                state: :pending,
                action: :teleport,
                available: [:attempt]
              }} =
               FOND.validate_policy(domain, %{pending: :teleport}, :pending)

      assert {:ok, %{ignored_policy_states: [:side]}} =
               FOND.validate_policy(domain, %{pending: :attempt, side: :teleport}, :pending)

      assert {:ok, %{ignored_policy_states: [:side]}} =
               FOND.validate_policy(domain, %{pending: :attempt, side: :wander}, :pending)

      assert {:ok, %{ignored_policy_states: [], semantics: :strong_cyclic}} =
               FOND.validate_policy(domain, %{pending: :attempt}, :pending)

      assert {:error, %{reason: :invalid_policy_request}} =
               FOND.validate_policy(domain, %{pending: :attempt}, :pending, :unknown_mode)

      assert {:error, %{reason: :invalid_policy_request}} =
               FOND.validate_policy(domain, [pending: :attempt], :pending)
    end

    test "separates strong and strong-cyclic and names exact losing/goal-less states" do
      loop = domain!(%{s: %{a: [:s, :g]}}, [:g])

      assert {:error, %{reason: :not_strong, losing_states: [:s]}} =
               FOND.validate_policy(loop, %{s: :a}, :s, :strong)

      assert {:ok, %{reachable_states: [:g, :s]}} =
               FOND.validate_policy(loop, %{s: :a}, :s, :strong_cyclic)

      trap = domain!(%{a: %{go: [:b, :trap]}, b: %{go: [:g]}, trap: %{spin: [:trap]}}, [:g])
      policy = %{a: :go, b: :go, trap: :spin}

      assert {:error, %{reason: :not_strong, losing_states: [:a, :trap]}} =
               FOND.validate_policy(trap, policy, :a, :strong)

      assert {:error, %{reason: :not_strong_cyclic, states_without_goal_path: [:trap]}} =
               FOND.validate_policy(trap, policy, :a, :strong_cyclic)
    end
  end

  describe "weak tier court" do
    test "weak-only trap admits :weak and totalizes; universal semantics refuse" do
      trap = domain!(%{start: %{go: [:done, :trap]}, trap: %{spin: [:trap]}, done: %{}}, [:done])
      policy = %{start: :go, trap: :spin}

      assert {:error, %{reason: :not_strong, losing_states: [:start, :trap]}} =
               FOND.validate_policy(trap, policy, :start, :strong)

      assert {:error, %{reason: :not_strong_cyclic, states_without_goal_path: [:trap]}} =
               FOND.validate_policy(trap, policy, :start, :strong_cyclic)

      assert {:ok, %{semantics: :weak, reachable_states: [:done, :start, :trap]}} =
               FOND.validate_policy(trap, policy, :start, :weak)

      assert {:ok, ^policy} = Synthesis.synthesize(trap, :start, :weak)
      assert {:ok, %{semantics: :weak}} = FOND.validate_policy(trap, policy, :start, :weak)
    end

    test "weak tier refuses spinning loops, missing/dead actions, and malformed requests" do
      spin = domain!(%{s: %{spin: [:s]}, g: %{}}, [:g])

      assert {:error, %{reason: :not_weak, initial: :s, states_without_goal_path: [:s]}} =
               FOND.validate_policy(spin, %{s: :spin}, :s, :weak)

      assert {:error, {:unsolvable, :weak, [:s]}} = Synthesis.synthesize(spin, :s, :weak)
      assert {:ok, [:g]} = Synthesis.solvable_states(spin, :weak)

      dead = domain!(%{start: %{go: [:done, :dead]}, dead: %{}, done: %{}}, [:done])
      assert {:error, {:unsolvable, :weak, [:dead]}} = Synthesis.synthesize(dead, :start, :weak)

      mid = domain!(%{start: %{go: [:mid, :done]}, mid: %{go: [:done]}, done: %{}}, [:done])

      assert {:error, %{reason: :missing_policy_action, state: :mid}} =
               FOND.validate_policy(mid, %{start: :go}, :start, :weak)

      assert {:error, %{reason: :unavailable_policy_action, state: :start, action: :spin}} =
               FOND.validate_policy(mid, %{start: :spin}, :start, :weak)

      ambiguous_trap =
        domain!(
          %{start: %{go: [:done, :trap]}, trap: %{alt: [:trap], spin: [:trap]}, done: %{}},
          [:done]
        )

      assert {:error, {:ambiguous_weak_totalization, :trap, [:alt, :spin]}} =
               Synthesis.synthesize(ambiguous_trap, :start, :weak)
    end

    test "Subject.bind admits :weak; Differential and to_tla refuse :weak without running checker" do
      retry = domain!(%{pending: %{try: [:pending, :done]}, done: %{}}, [:done])

      assert %{schema: "ash_pplan/fond-subject/v1", mode: :weak} =
               Subject.bind(retry, %{pending: :try}, :pending, :weak)

      assert {:error, %{reason: :invalid_policy_request, mode: :weak}} =
               Subject.bind(retry, [pending: :try], :pending, :weak)

      checker = fn _rendered -> flunk("the checker must not run for a refused mode") end

      assert {:error, %{reason: :invalid_policy_request, mode: :weak}} =
               Differential.check(retry, %{pending: :try}, :pending, :weak, checker)

      assert {:error, %{reason: :invalid_policy_request, mode: :weak}} =
               FOND.to_tla(retry, %{pending: :try}, :pending, :weak)
    end
  end

  describe "synthesis matches naive layered fixpoint" do
    test "random domains: identical winning regions, policies, and disjoint unsolvable witnesses" do
      :rand.seed(:exsss, {26, 9, 28})

      for _ <- 1..300, mode <- @modes do
        domain = random_domain(Enum.random(1..9), [:a, :b, :c])
        {:ok, solvable} = Synthesis.solvable_states(domain, mode)
        {ref_winning, ref_policy} = reference_region(domain, mode)

        assert solvable == ref_winning |> MapSet.to_list() |> Enum.sort()

        for initial <- Enum.sort(MapSet.to_list(domain.states)) do
          if initial in solvable do
            unless MapSet.member?(domain.goals, initial) do
              assert {:ok, policy} = Synthesis.synthesize(domain, initial, mode)
              assert Enum.all?(policy, fn {state, action} -> ref_policy[state] == action end)
              assert {:ok, _} = FOND.validate_policy(domain, policy, initial, mode)
            end
          else
            assert {:error, {:unsolvable, ^mode, witness}} =
                     Synthesis.synthesize(domain, initial, mode)

            assert initial in witness and witness == Enum.sort(witness)
            assert MapSet.disjoint?(MapSet.new(witness), MapSet.new(solvable))
          end
        end
      end
    end
  end

  describe "scaling" do
    @tag :slow
    @tag timeout: 60_000
    test "validation and synthesis stay near-linear on a 20k-state chain" do
      size = 20_000
      transitions = Map.new(0..(size - 1), fn s -> {s, %{step: [s, s + 1]}} end)
      domain = domain!(transitions, [size])
      policy = Map.new(0..(size - 1), &{&1, :step})

      {micros, results} =
        :timer.tc(fn ->
          [
            FOND.validate_policy(domain, policy, 0, :strong_cyclic),
            FOND.validate_policy(domain, policy, 0, :strong),
            Synthesis.synthesize(domain, 0, :strong_cyclic),
            Synthesis.synthesize(domain, 0, :strong)
          ]
        end)

      assert [
               {:ok, %{reachable_count: reachable}},
               {:error, %{reason: :not_strong}},
               {:ok, ^policy},
               {:error, {:unsolvable, :strong, _}}
             ] = results

      assert reachable == size + 1
      assert micros < 5_000_000, "20k-state FOND round took #{div(micros, 1000)}ms"
    end
  end

  defp random_domain(count, action_names) do
    states = Enum.to_list(0..(count - 1))
    goals = Enum.filter(states, fn _ -> :rand.uniform(4) == 1 end)

    transitions =
      Map.new(states, fn state ->
        actions =
          action_names
          |> Enum.take(Enum.random(0..length(action_names)))
          |> Map.new(fn action ->
            {action, for(_ <- 1..Enum.random(1..3), do: Enum.random(states))}
          end)

        {state, actions}
      end)

    domain!(transitions, goals)
  end

  defp reference_region(domain, :strong), do: reference_attractor(domain, domain.goals, %{})
  defp reference_region(domain, :strong_cyclic), do: reference_cyclic(domain, domain.states)

  defp reference_attractor(domain, winning, policy) do
    layer =
      for state <- non_goal_outside(domain, winning),
          action = first(domain, state, &all_in?(domain, state, &1, winning)),
          action != nil,
          do: {state, action}

    if layer == [] do
      {winning, policy}
    else
      reference_attractor(
        domain,
        Enum.reduce(layer, winning, fn {state, _}, acc -> MapSet.put(acc, state) end),
        Enum.into(layer, policy)
      )
    end
  end

  defp reference_cyclic(domain, candidate) do
    {reached, policy} =
      reference_paths(domain, candidate, MapSet.intersection(domain.goals, candidate), %{})

    if MapSet.equal?(reached, candidate),
      do: {candidate, policy},
      else: reference_cyclic(domain, reached)
  end

  defp reference_paths(domain, candidate, reached, policy) do
    layer =
      for state <- non_goal_outside(domain, reached),
          MapSet.member?(candidate, state),
          action =
            first(domain, state, fn action ->
              all_in?(domain, state, action, candidate) and
                Enum.any?(FOND.outcomes(domain, state, action), &MapSet.member?(reached, &1))
            end),
          action != nil,
          do: {state, action}

    if layer == [] do
      {reached, policy}
    else
      reference_paths(
        domain,
        candidate,
        Enum.reduce(layer, reached, fn {state, _}, acc -> MapSet.put(acc, state) end),
        Enum.into(layer, policy)
      )
    end
  end

  defp non_goal_outside(domain, excluded),
    do:
      domain.states
      |> MapSet.difference(excluded)
      |> MapSet.difference(domain.goals)
      |> Enum.sort()

  defp first(domain, state, admitted?), do: domain |> FOND.actions(state) |> Enum.find(admitted?)

  defp all_in?(domain, state, action, set),
    do: Enum.all?(FOND.outcomes(domain, state, action), &MapSet.member?(set, &1))
end
