defmodule AshPPlan.FOND.ThreeMonkeysFONDTest do
  @moduledoc """
  Chicago-style FOND, TLAReader, and TLC 1.7.4 differential courts for:
    * `MultimodalIntake` recovery branches
    * `ExceptionResolution` (`detect -> retry_provider -> fallback_bidding -> close_exception`)
    * Monkey #1 (Dispatcher), Monkey #2 (Technician), Monkey #3 (Facility Manager)
      exception recovery branches.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.FOND
  alias AshPPlan.Test.{ThreeMonkeysFOND, TLCCourt, TLAReader}

  @scenarios ThreeMonkeysFOND.scenarios()

  describe "strong-cyclic synthesis, validation, and TLAReader across all Three Monkeys scenarios" do
    for scenario <- @scenarios do
      @scenario scenario

      test "#{scenario.name}: :strong_cyclic admitted, :strong refused, TLAReader agrees" do
        s = @scenario
        assert FOND.check(s.domain) == :ok

        assert {:ok, policy} = AshPPlan.synthesize_policy(s.domain, s.initial, :strong_cyclic)
        assert policy == s.expected_policy

        assert {:ok, report} =
                 AshPPlan.validate_policy(s.domain, policy, s.initial, :strong_cyclic)

        assert report.reachable_count == MapSet.size(s.domain.states)
        assert s.goal in report.reachable_states

        # :strong must refuse because recovery branches form fairness cycles.
        assert {:error, {:unsolvable, :strong, losing}} =
                 AshPPlan.synthesize_policy(s.domain, s.initial, :strong)

        assert s.initial in losing

        assert {:error, %{reason: :not_strong}} =
                 AshPPlan.validate_policy(s.domain, policy, s.initial, :strong)

        # Render to TLA+ and cross-check via TLAReader.
        {:ok, cyclic} = FOND.to_tla(s.domain, policy, s.initial, :strong_cyclic)
        assert %{verdict: :admitted, kind: :no_error} = TLAReader.check!(cyclic)

        {:ok, strong} = FOND.to_tla(s.domain, policy, s.initial, :strong)
        assert %{verdict: :refused, kind: :liveness} = TLAReader.check!(strong)
      end

      test "#{scenario.name}: deadlock and stall mutations are refused by synthesis, validator, and TLAReader" do
        s = @scenario
        policy = s.expected_policy

        # 1. Deadlock mutation (recovery branch removed)
        dead_domain = s.deadlock_mutation.domain
        dead_state = s.deadlock_mutation.state

        assert {:error, {:unsolvable, :strong_cyclic, witness}} =
                 AshPPlan.synthesize_policy(dead_domain, s.initial, :strong_cyclic)

        assert dead_state in witness

        assert {:error, %{reason: :unavailable_policy_action, state: ^dead_state}} =
                 AshPPlan.validate_policy(dead_domain, policy, s.initial, :strong_cyclic)

        dead_policy = Map.delete(policy, dead_state)

        assert {:error, %{reason: :missing_policy_action, state: ^dead_state}} =
                 AshPPlan.validate_policy(dead_domain, dead_policy, s.initial, :strong_cyclic)

        {:ok, dead_tla} = FOND.to_tla(dead_domain, dead_policy, s.initial, :strong_cyclic)
        assert %{verdict: :refused, kind: :deadlock} = TLAReader.check!(dead_tla)

        # 2. Stall mutation (recovery branch replaced with self-loop)
        stall_domain = s.stall_mutation.domain
        stall_state = s.stall_mutation.state
        stall_policy = Map.put(policy, stall_state, s.stall_mutation.action)

        assert {:error, {:unsolvable, :strong_cyclic, stall_witness}} =
                 AshPPlan.synthesize_policy(stall_domain, s.initial, :strong_cyclic)

        assert stall_state in stall_witness

        assert {:error, %{reason: :not_strong_cyclic, states_without_goal_path: stuck}} =
                 AshPPlan.validate_policy(stall_domain, stall_policy, s.initial, :strong_cyclic)

        assert stall_state in stuck

        {:ok, stall_tla} = FOND.to_tla(stall_domain, stall_policy, s.initial, :strong_cyclic)
        assert %{verdict: :refused, kind: :liveness} = TLAReader.check!(stall_tla)
      end
    end
  end

  describe "TLC differential court (tla2tools 1.7.4, real java subprocess)" do
    case TLCCourt.availability() do
      :ok ->
        @describetag :tlc

      {:unavailable, reason} ->
        IO.puts(
          :stderr,
          "LOUD_SKIP: TLC court unavailable: #{reason} (excluded via :external_oracle)"
        )

        if System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
          IO.puts(:stderr, "LOUD_SKIP: refusing under ASH_PPLAN_LOUD_SKIP_STRICT=1 (exit 3)")
          System.halt(3)
        end

        @describetag :external_oracle
    end

    for scenario <- @scenarios do
      @scenario scenario

      @tag timeout: 180_000
      test "#{scenario.name}: TLC matches TLAReader & validate_policy on cyclic, strong, deadlock, and stall" do
        s = @scenario
        {:ok, policy} = AshPPlan.synthesize_policy(s.domain, s.initial, :strong_cyclic)

        {:ok, cyclic} = FOND.to_tla(s.domain, policy, s.initial, :strong_cyclic)
        assert %{verdict: :admitted, kind: :no_error} = TLCCourt.check!(cyclic)
        assert TLAReader.check!(cyclic).verdict == :admitted

        {:ok, strong} = FOND.to_tla(s.domain, policy, s.initial, :strong)
        assert %{verdict: :refused, kind: :liveness} = TLCCourt.check!(strong)
        assert TLAReader.check!(strong).verdict == :refused

        dead_policy = Map.delete(policy, s.deadlock_mutation.state)

        {:ok, dead_tla} =
          FOND.to_tla(s.deadlock_mutation.domain, dead_policy, s.initial, :strong_cyclic)

        assert %{verdict: :refused, kind: :deadlock} = TLCCourt.check!(dead_tla)
        assert TLAReader.check!(dead_tla).kind == :deadlock

        stall_policy = Map.put(policy, s.stall_mutation.state, s.stall_mutation.action)

        {:ok, stall_tla} =
          FOND.to_tla(s.stall_mutation.domain, stall_policy, s.initial, :strong_cyclic)

        assert %{verdict: :refused, kind: :liveness} = TLCCourt.check!(stall_tla)
        assert TLAReader.check!(stall_tla).kind == :liveness
      end
    end
  end
end

defmodule AshPPlan.FOND.WorkOrderLifecycleFONDTest do
  @moduledoc """
  Chicago-style court for the NatFac work-order lifecycle FOND domain (ARD Tier 2 §3).
  Includes an independent BFS reachability check, TLAReader, and optional TLC differential court.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.FOND
  alias AshPPlan.Test.{TLAReader, TLCCourt}
  alias AshPPlan.Test.WorkOrderLifecycleFOND, as: Lifecycle

  @initial :intake
  @goal :closed
  @stage_states %{
    intake: :intake,
    dispatch: :dispatched,
    arrival: :arrived,
    approval: :approved,
    verification: :verified,
    settlement: :settled,
    closed: :closed
  }

  test "domain carries the 7 lifecycle stages, 3 nondeterministic actions, and bidding fallback" do
    domain = Lifecycle.domain()
    assert Enum.sort(Lifecycle.stages()) == Enum.sort(Map.keys(@stage_states))

    for stage <- Lifecycle.stages() do
      assert MapSet.member?(domain.states, Map.fetch!(@stage_states, stage))
    end

    assert FOND.outcomes(domain, :intake, :fanout) == [:dispatched, :no_show]
    assert FOND.outcomes(domain, :arrived, :quote) == [:over_nte, :quoted_within_nte]

    assert FOND.outcomes(domain, :quoted_within_nte, :request_approval) == [
             :approval_delayed,
             :approved
           ]

    assert FOND.outcomes(domain, :exception, :bidding) == [:quoted_within_nte]
    assert domain.goals == MapSet.new([@goal])
    assert FOND.check(domain) == :ok
  end

  test "strong_cyclic synthesis + validator + independent BFS succeed; :strong refuses" do
    domain = Lifecycle.domain()
    assert {:ok, policy} = AshPPlan.synthesize_policy(domain, @initial, :strong_cyclic)
    assert policy == Lifecycle.expected_policy()

    assert {:ok, report} = AshPPlan.validate_policy(domain, policy, @initial, :strong_cyclic)
    assert report.semantics == :strong_cyclic
    assert report.initial == @initial
    assert report.ignored_policy_states == []
    assert report.reachable_states == domain.states |> MapSet.to_list() |> Enum.sort()
    assert report.reachable_count == MapSet.size(domain.states)

    for {_stage, state} <- @stage_states, do: assert(state in report.reachable_states)

    # Independent BFS check: every reachable state can reach :closed, with real back-edges.
    reachable = forward_reachable(domain, policy, @initial)
    assert MapSet.member?(reachable, @goal)

    for state <- reachable do
      assert MapSet.member?(forward_reachable(domain, policy, state), @goal),
             "state #{inspect(state)} has no path to #{@goal}"
    end

    assert :intake in FOND.outcomes(domain, :no_show, policy.no_show)
    assert :quoted_within_nte in FOND.outcomes(domain, :approval_delayed, policy.approval_delayed)
    assert :quoted_within_nte in FOND.outcomes(domain, :exception, policy.exception)

    expected_losing = [
      :approval_delayed,
      :arrived,
      :dispatched,
      :exception,
      :intake,
      :no_show,
      :over_nte,
      :quoted_within_nte
    ]

    assert {:error, {:unsolvable, :strong, ^expected_losing}} =
             AshPPlan.synthesize_policy(domain, @initial, :strong)

    assert {:error, %{reason: :not_strong, initial: @initial, losing_states: ^expected_losing}} =
             AshPPlan.validate_policy(domain, policy, @initial, :strong)
  end

  test "bidding fallback mutation is load-bearing under removal and stall" do
    intact = Lifecycle.transitions()
    policy = Lifecycle.expected_policy()

    for {_name, mutated} <- Lifecycle.mutations() do
      assert Map.delete(mutated.transitions, :exception) ==
               Map.delete(Lifecycle.domain().transitions, :exception)

      refute mutated.transitions.exception == intact.exception
    end

    removed = Lifecycle.mutations().bidding_removed
    assert FOND.actions(removed, :exception) == []
    upstream_witness = [:arrived, :dispatched, :exception, :intake, :no_show, :over_nte]

    assert {:error, {:unsolvable, :strong_cyclic, ^upstream_witness}} =
             AshPPlan.synthesize_policy(removed, @initial, :strong_cyclic)

    assert {:error,
            %{
              reason: :unavailable_policy_action,
              state: :exception,
              action: :bidding,
              available: []
            }} =
             AshPPlan.validate_policy(removed, policy, @initial, :strong_cyclic)

    assert {:error, %{reason: :missing_policy_action, state: :exception}} =
             AshPPlan.validate_policy(
               removed,
               Map.delete(policy, :exception),
               @initial,
               :strong_cyclic
             )

    stalled = Lifecycle.mutations().bidding_stalls
    stalled_policy = Map.put(policy, :exception, :stall)

    assert {:error,
            %{
              reason: :not_strong_cyclic,
              initial: @initial,
              states_without_goal_path: [:exception, :over_nte]
            }} =
             AshPPlan.validate_policy(stalled, stalled_policy, @initial, :strong_cyclic)

    assert {:error, {:unsolvable, :strong_cyclic, ^upstream_witness}} =
             AshPPlan.synthesize_policy(stalled, @initial, :strong_cyclic)
  end

  test "TLAReader admits :strong_cyclic and refuses :strong, stalled, and deadlocked graphs" do
    domain = Lifecycle.domain()
    {:ok, policy} = AshPPlan.synthesize_policy(domain, @initial, :strong_cyclic)

    for {dom, pol, sem, expected} <- tla_cases(domain, policy) do
      {:ok, tla} = FOND.to_tla(dom, pol, @initial, sem)
      assert expected == TLAReader.check!(tla) |> Map.take([:verdict, :kind])
    end
  end

  describe "TLC differential court (tla2tools 1.7.4, real java subprocess)" do
    case TLCCourt.availability() do
      :ok ->
        @describetag :tlc

      {:unavailable, reason} ->
        IO.puts(
          :stderr,
          "LOUD_SKIP: TLC court unavailable: #{reason} (excluded via :external_oracle)"
        )

        if System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
          IO.puts(:stderr, "LOUD_SKIP: refusing under ASH_PPLAN_LOUD_SKIP_STRICT=1 (exit 3)")
          System.halt(3)
        end

        @describetag :external_oracle
    end

    test "TLC agrees with TLAReader on cyclic, strong, stalled, and deadlocked graphs" do
      domain = Lifecycle.domain()
      {:ok, policy} = AshPPlan.synthesize_policy(domain, @initial, :strong_cyclic)

      for {dom, pol, sem, expected} <- tla_cases(domain, policy) do
        {:ok, tla} = FOND.to_tla(dom, pol, @initial, sem)
        assert expected == TLCCourt.check!(tla) |> Map.take([:verdict, :kind])
        assert expected.verdict == TLAReader.check!(tla).verdict
      end
    end
  end

  defp tla_cases(domain, policy) do
    [
      {domain, policy, :strong_cyclic, %{verdict: :admitted, kind: :no_error}},
      {domain, policy, :strong, %{verdict: :refused, kind: :liveness}},
      {Lifecycle.mutations().bidding_stalls, Map.put(policy, :exception, :stall), :strong_cyclic,
       %{verdict: :refused, kind: :liveness}},
      {Lifecycle.mutations().bidding_removed, Map.delete(policy, :exception), :strong_cyclic,
       %{verdict: :refused, kind: :deadlock}}
    ]
  end

  defp forward_reachable(domain, policy, initial),
    do: bfs(domain, policy, [initial], MapSet.new())

  defp bfs(_domain, _policy, [], seen), do: seen

  defp bfs(domain, policy, [state | rest], seen) do
    cond do
      MapSet.member?(seen, state) ->
        bfs(domain, policy, rest, seen)

      MapSet.member?(domain.goals, state) ->
        bfs(domain, policy, rest, MapSet.put(seen, state))

      true ->
        successors = FOND.outcomes(domain, state, Map.fetch!(policy, state))
        bfs(domain, policy, rest ++ successors, MapSet.put(seen, state))
    end
  end
end
