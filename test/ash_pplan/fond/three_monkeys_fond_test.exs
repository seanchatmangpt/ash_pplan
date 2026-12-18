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
