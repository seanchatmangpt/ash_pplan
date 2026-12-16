defmodule AshPPlan.Cron.FondPolicyTest do
  @moduledoc """
  Court for `AshPPlan.Cron.FondPolicy` (RFC-CRON-0001 §3.2/§6.1 declare-time
  CRON-E011 gate). Chicago-style: the real `AshPPlan.StateMachine.from_transitions/3`
  projection, the real `AshPPlan.FOND` / `AshPPlan.FOND.Synthesis` fixpoints, and
  the real `AshPPlan.Cron.Lease` runtime are the collaborators — no doubles
  anywhere. Red witnesses drive crafted-bad charts through the same public
  entry points the positives use (anti-vacuity). Exit sets, attestation states,
  refusal witnesses and K_max constants are pinned here BY HAND from
  RFC-CRON-0001 §3.2/§6.1, never derived from the module under test.
  """

  use ExUnit.Case, async: true

  doctest AshPPlan.Cron.FondPolicy

  alias AshPPlan.Cron.FondPolicy
  alias AshPPlan.Cron.Lease
  alias AshPPlan.FOND
  alias AshPPlan.FOND.Synthesis
  alias AshPPlan.StateMachine

  @t0 1_797_861_600

  @terminals [
    :excluded_attested,
    :fired_completed,
    :halted_breaker_open,
    :lease_expired_compensated,
    :missed_coalesced_attested,
    :missed_skipped_attested
  ]

  @policies [
    :skip_missed_emit_receipt,
    :coalesce_latest_once,
    :bounded_replay_n,
    :escalate_halt_breaker
  ]

  # RFC-CRON-0001 §3.2 declared K_max constants, pinned by hand.
  @fixed_k_max %{skip_missed_emit_receipt: 0, coalesce_latest_once: 1, escalate_halt_breaker: 0}

  @k_for_policy %{
    skip_missed_emit_receipt: 0,
    coalesce_latest_once: 1,
    bounded_replay_n: 4,
    escalate_halt_breaker: 0
  }

  # Hand-pinned recovery-branch exit sets (RFC-CRON-0001 §6.1 + the repo's
  # fail-closed CRON-E012 herd fence: a lawful bounded batch always advances).
  @recovery_exits %{
    skip_missed_emit_receipt: [:missed_skipped_attested],
    coalesce_latest_once: [:lease_acquired, :missed_coalesced_attested],
    bounded_replay_n: [:lease_acquired],
    escalate_halt_breaker: [:halted_breaker_open]
  }

  # Hand-pinned recovery action names per policy (RFC-CRON-0001 §6.1).
  @recovery_actions %{
    skip_missed_emit_receipt: :recover_by_skip_missed,
    coalesce_latest_once: :recover_by_coalesce,
    bounded_replay_n: :recover_by_bounded_replay,
    escalate_halt_breaker: :recover_by_escalate
  }

  # Hand-pinned classify_missed attestation states per policy (for the pinned
  # four-tick batch below: n = 4 = K_max for bounded, so no older ticks exist).
  @plan_attested %{
    skip_missed_emit_receipt: [:missed_skipped_attested],
    coalesce_latest_once: [:missed_coalesced_attested],
    bounded_replay_n: [],
    escalate_halt_breaker: [:halted_breaker_open]
  }

  describe "the declared tick lifecycle chart" do
    test "projects through the real StateMachine.from_transitions/3, terminals as goals" do
      lifecycle = FondPolicy.lifecycle()

      assert {:ok, domain} =
               StateMachine.from_transitions(
                 lifecycle.states,
                 lifecycle.transitions,
                 lifecycle.terminal
               )

      states = domain.states |> MapSet.to_list() |> Enum.sort()
      assert states == lifecycle.states
      assert Enum.count(lifecycle.states) == 9
      assert lifecycle.initial == :tick_projected

      goals = domain.goals |> MapSet.to_list() |> Enum.sort()
      assert goals == @terminals
    end

    test "terminal states carry no outgoing transition (RFC-CRON §6.2 immutability)" do
      lifecycle = FondPolicy.lifecycle()

      for terminal <- @terminals do
        assert Enum.count(lifecycle.states, &(&1 == terminal)) == 1

        departing = Enum.filter(lifecycle.transitions, fn t -> terminal in t.from end)
        assert departing == []
      end
    end

    test "every transition endpoint is a declared state" do
      lifecycle = FondPolicy.lifecycle()

      endpoints =
        lifecycle.transitions
        |> Enum.flat_map(&(&1.from ++ &1.to))
        |> Enum.uniq()
        |> Enum.sort()

      assert endpoints == Enum.sort(lifecycle.states)
    end

    test "each declared policy has exactly its RFC §6.1 recovery exit from the gate" do
      lifecycle = FondPolicy.lifecycle()

      for policy <- @policies do
        assert lifecycle.recovery_actions[policy] == @recovery_actions[policy]

        exits =
          lifecycle.transitions
          |> Enum.filter(&(&1.action == @recovery_actions[policy]))
          |> Enum.flat_map(& &1.to)
          |> Enum.uniq()
          |> Enum.sort()

        assert exits == @recovery_exits[policy]

        assert {:ok, declared} = FondPolicy.recovery_exits(policy)
        assert declared == @recovery_exits[policy]
      end

      assert {:error, refusal} = FondPolicy.recovery_exits(:catchup_everything)
      assert refusal.reason == :invalid_recovery_policy
      assert refusal.wire_code == "CRON-E011"
    end
  end

  describe "per-policy FOND domains derived from the chart" do
    test "each domain is well-formed with exactly one recovery action at the gate" do
      for policy <- @policies do
        assert {:ok, domain} = FondPolicy.policy_domain(policy)
        assert FOND.check(domain) == :ok

        goals = domain.goals |> MapSet.to_list() |> Enum.sort()
        assert goals == @terminals

        assert FOND.actions(domain, :clock_and_exclusion_gate) ==
                 Enum.sort([:run_gate, @recovery_actions[policy]])

        # terminals are absorbing: no action keys on any terminal state
        for terminal <- @terminals do
          assert FOND.actions(domain, terminal) == []
        end
      end
    end

    test "red: an unknown policy refuses the domain derivation" do
      assert {:error, refusal} = FondPolicy.policy_domain(:catchup_everything)
      assert refusal.reason == :invalid_recovery_policy
      assert refusal.wire_code == "CRON-E011"
      assert refusal.policy == :catchup_everything
      assert refusal.known == Enum.sort(@policies)
    end
  end

  describe "each of the four policies validates positive (declare-time CRON-E011 gate)" do
    test "registration proof carries both fixpoints and the terminal evidence" do
      for policy <- @policies do
        schedule = %{recovery_policy: policy, k_max: @k_for_policy[policy]}
        assert {:ok, proof} = FondPolicy.validate_schedule_policies(schedule)

        assert proof.recovery_policy == policy
        assert proof.k_max == @k_for_policy[policy]
        assert proof.initial == :tick_projected
        assert proof.terminal_immutable == true
        assert proof.goals == @terminals
        assert proof.recovery_exits == @recovery_exits[policy]
        assert proof.states == Enum.sort(proof.states)

        assert proof.strong.semantics == :strong
        assert proof.strong_cyclic.semantics == :strong_cyclic
        assert proof.strong.reachable_count > 0
        assert proof.strong_cyclic.reachable_count > 0
        assert proof.strong.policy != %{}
        assert proof.strong.ignored_policy_states == []
        assert proof.strong_cyclic.ignored_policy_states == []

        assert Enum.sort(proof.solvable_terminals.strong) == @terminals
        assert Enum.sort(proof.solvable_terminals.strong_cyclic) == @terminals
      end
    end

    test "declared_k_max mirrors Lease's fixed constants and :declared_by_schedule for bounded" do
      for {policy, fixed} <- @fixed_k_max do
        schedule = %{recovery_policy: policy, k_max: fixed}

        assert {:ok, proof} = FondPolicy.validate_schedule_policies(schedule)
        assert proof.declared_k_max == fixed
      end

      bounded = %{recovery_policy: :bounded_replay_n, k_max: 7}

      assert {:ok, proof} = FondPolicy.validate_schedule_policies(bounded)
      assert proof.declared_k_max == :declared_by_schedule
      assert proof.k_max == 7
    end
  end

  describe "chart terminals are reachable in the FOND solvable_states (real synthesis)" do
    test "the whole declared state set is solvable in both modes, for every policy" do
      for policy <- @policies do
        assert {:ok, domain} = FondPolicy.policy_domain(policy)

        for mode <- [:strong, :strong_cyclic] do
          assert {:ok, solvable} = Synthesis.solvable_states(domain, mode)

          assert @terminals -- solvable == []

          for state <- domain.states |> MapSet.to_list() |> Enum.sort() do
            assert state in solvable
          end
        end
      end
    end
  end

  describe "validate_domain/2 direct seam" do
    test "the escalate domain validates and the proof names its policy" do
      assert {:ok, domain} = FondPolicy.policy_domain(:escalate_halt_breaker)

      assert {:ok, proof} = FondPolicy.validate_domain(domain, :escalate_halt_breaker)
      assert proof.recovery_policy == :escalate_halt_breaker
      assert proof.recovery_exits == [:halted_breaker_open]
      assert proof.terminal_immutable == true
    end

    test "red: a non-struct domain is a typed refusal" do
      assert {:error, refusal} =
               FondPolicy.validate_domain(:not_a_domain, :skip_missed_emit_receipt)

      assert refusal.reason == :unsound_recovery_policy_domain

      assert refusal.detail ==
               {:invalid_domain, %{reason: :invalid_domain, detail: :not_a_fond_domain}}
    end

    test "red: a hand-built domain whose terminals cannot be solved refuses" do
      domain = %FOND{states: MapSet.new([:a]), goals: MapSet.new(), transitions: %{}}

      assert {:error, refusal} = FondPolicy.validate_domain(domain, :skip_missed_emit_receipt)
      assert refusal.reason == :unsound_recovery_policy_domain
      assert refusal.mode == :strong
      assert refusal.detail == %{cause: :terminal_state_unsolvable, states: @terminals}
    end
  end

  describe "red witnesses: unsound domains refuse CRON-E011 at registration" do
    test "red: a recovery branch advancing into a dead-end lease state refuses (coalesce)" do
      assert {:error, refusal} =
               FondPolicy.validate_schedule_policies(
                 %{recovery_policy: :coalesce_latest_once, k_max: 1},
                 dead_lease_chart()
               )

      assert refusal.reason == :unsound_recovery_policy_domain
      assert refusal.wire_code == "CRON-E011"
      assert refusal.policy == :coalesce_latest_once
      assert refusal.mode == :strong
      assert refusal.detail == %{cause: :reachable_state_unsolvable, states: [:lease_acquired]}

      # the same crafted-bad chart refuses through the direct domain seam,
      # projected by the real StateMachine.from_transitions/3
      chart = dead_lease_chart()

      assert {:ok, dead_domain} =
               StateMachine.from_transitions(chart.states, chart.transitions, chart.terminal)

      assert {:error, direct} = FondPolicy.validate_domain(dead_domain, :coalesce_latest_once)
      assert direct.detail == refusal.detail
    end

    test "red: a dead lease path refuses the skip policy too (reachable-fragment totality)" do
      assert {:error, refusal} =
               FondPolicy.validate_schedule_policies(
                 %{recovery_policy: :skip_missed_emit_receipt, k_max: 0},
                 dead_lease_chart()
               )

      assert refusal.reason == :unsound_recovery_policy_domain
      assert refusal.wire_code == "CRON-E011"
      assert refusal.policy == :skip_missed_emit_receipt
      assert refusal.mode == :strong
      assert refusal.detail == %{cause: :reachable_state_unsolvable, states: [:lease_acquired]}
    end

    test "red: a transition departing a terminal state refuses (terminal immutability)" do
      lifecycle = FondPolicy.lifecycle()

      corrupt = %{
        action: :corrupt_replay,
        from: [:fired_completed],
        to: [:lease_acquired]
      }

      mutated = %{lifecycle | transitions: lifecycle.transitions ++ [corrupt]}

      assert {:error, refusal} =
               FondPolicy.validate_schedule_policies(
                 %{recovery_policy: :skip_missed_emit_receipt, k_max: 0},
                 mutated
               )

      assert refusal.reason == :unsound_recovery_policy_domain
      assert refusal.wire_code == "CRON-E011"
      assert refusal.detail == %{cause: :terminal_state_mutated, states: [:fired_completed]}
    end

    test "red: an undeclared state in the chart refuses through the projection" do
      lifecycle = FondPolicy.lifecycle()

      ghost = %{
        action: :ghost_exit,
        from: [:clock_and_exclusion_gate],
        to: [:ghost_state]
      }

      ghosted = %{lifecycle | transitions: lifecycle.transitions ++ [ghost]}

      assert {:error, refusal} =
               FondPolicy.validate_schedule_policies(
                 %{recovery_policy: :skip_missed_emit_receipt, k_max: 0},
                 ghosted
               )

      assert refusal.reason == :unknown_state_in_transition
      assert refusal.wire_code == "CRON-E011"
      assert refusal.states == [:ghost_state]
    end

    test "red: an invalid lifecycle override is a typed refusal" do
      bad = %{garbage: true}

      assert {:error, refusal} =
               FondPolicy.validate_schedule_policies(
                 %{recovery_policy: :skip_missed_emit_receipt, k_max: 0},
                 bad
               )

      assert refusal.reason == :invalid_lifecycle
      assert refusal.wire_code == "CRON-E011"
    end

    test "red: a non-map schedule is a typed refusal" do
      assert {:error, refusal} = FondPolicy.validate_schedule_policies("schedule")
      assert refusal.reason == :invalid_schedule
      assert refusal.wire_code == "CRON-E011"
      assert refusal.schedule == "schedule"
    end

    test "red: an unknown or omitted recovery policy refuses with the known enum" do
      unknown = %{recovery_policy: :catchup_everything, k_max: 1}

      assert {:error, refusal} = FondPolicy.validate_schedule_policies(unknown)
      assert refusal.reason == :invalid_recovery_policy
      assert refusal.wire_code == "CRON-E011"
      assert refusal.policy == :catchup_everything
      assert refusal.known == Enum.sort(@policies)

      assert {:error, missing} = FondPolicy.validate_schedule_policies(%{k_max: 0})
      assert missing.reason == :invalid_recovery_policy
      assert missing.policy == nil
    end

    test "red: a k_max inconsistent with the declared constant refuses at registration" do
      assert {:error, refusal} =
               FondPolicy.validate_schedule_policies(%{
                 recovery_policy: :skip_missed_emit_receipt,
                 k_max: 1
               })

      assert refusal.reason == :invalid_k_max
      assert refusal.wire_code == "CRON-E011"
      assert refusal.declared_k_max == 0
      assert refusal.got_k_max == 1

      assert {:error, coalesce_refusal} =
               FondPolicy.validate_schedule_policies(%{
                 recovery_policy: :coalesce_latest_once,
                 k_max: 3
               })

      assert coalesce_refusal.reason == :invalid_k_max
      assert coalesce_refusal.declared_k_max == 1

      assert {:error, bounded_zero} =
               FondPolicy.validate_schedule_policies(%{
                 recovery_policy: :bounded_replay_n,
                 k_max: 0
               })

      assert bounded_zero.reason == :invalid_k_max
      assert bounded_zero.got_k_max == 0

      assert {:error, float_cap} =
               FondPolicy.validate_schedule_policies(%{
                 recovery_policy: :bounded_replay_n,
                 k_max: 2.0
               })

      assert float_cap.reason == :invalid_k_max
      assert float_cap.got_k_max == 2.0
    end
  end

  describe "conservation: classify_missed outcomes map onto the chart 1:1" do
    @missed [@t0, @t0 + 3600, @t0 + 7200, @t0 + 10_800]

    test "every policy's classify_missed plan states equal its chart recovery exits" do
      for policy <- @policies do
        assert {:ok, plan} = Lease.classify_missed(policy, @missed, @k_for_policy[policy])

        attested = plan.attested |> Enum.map(& &1.state) |> Enum.uniq() |> Enum.sort()
        assert attested == @plan_attested[policy]

        # attestation atoms are always chart terminal states (no orphans)
        assert attested -- @terminals == []

        classify_side =
          if plan.catchup == [] do
            attested
          else
            Enum.sort([:lease_acquired | attested])
          end

        assert classify_side == @recovery_exits[policy]

        assert {:ok, declared} = FondPolicy.recovery_exits(policy)
        assert declared == classify_side
      end
    end

    test "no orphan state between Lease.classify_missed and the chart (union over policies)" do
      runtime_union =
        @policies
        |> Enum.flat_map(fn policy ->
          {:ok, plan} = Lease.classify_missed(policy, @missed, @k_for_policy[policy])
          states = plan.attested |> Enum.map(& &1.state) |> Enum.uniq()

          if plan.catchup == [], do: states, else: [:lease_acquired | states]
        end)
        |> Enum.uniq()
        |> Enum.sort()

      chart_union =
        @policies
        |> Enum.flat_map(fn policy -> elem(FondPolicy.recovery_exits(policy), 1) end)
        |> Enum.uniq()
        |> Enum.sort()

      expected_union = [
        :halted_breaker_open,
        :lease_acquired,
        :missed_coalesced_attested,
        :missed_skipped_attested
      ]

      assert runtime_union == chart_union
      assert runtime_union == expected_union
    end
  end

  describe "lease lifecycle terminals seal exactly the chart terminals (real arbiter)" do
    setup do
      {:ok, lease: start_supervised!({Lease, name: nil})}
    end

    test "fired and expired-compensated seals are chart terminal states", %{lease: lease} do
      terminals = FondPolicy.lifecycle().terminal

      assert {:ok, _granted} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)

      assert {:ok, sealed} = Lease.complete(lease, "sched", @t0, now: @t0 + 3)
      assert sealed.state == :fired_completed
      assert sealed.state in terminals

      # complete/4 advanced the digest chain, so the next acquire must present
      # the sealed digest: the first verdict is the typed mismatch that
      # discloses it, and the retry is admitted (CRON-E003
      # disclosure-refusal protocol, as in lease_test's TTL-expiry court).
      assert {:error, %{reason: :prev_digest_mismatch_refused, expected_digest: digest}} =
               Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 2, now: @t0 + 60, ttl: 10)

      assert {:ok, _next} =
               Lease.acquire(lease, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 60,
                 ttl: 10,
                 prev_digest: digest
               )

      # TTL expiry is detected on the next acquire through the injected clock:
      # the sweep seals LEASE_EXPIRED_COMPENSATED and advances the digest
      # chain, so the detecting acquire discloses the fresh digest first.
      assert {:error, %{reason: :prev_digest_mismatch_refused, expected_digest: digest}} =
               Lease.acquire(lease, "sched", @t0 + 120, tick_seq: 3, now: @t0 + 71)

      assert {:ok, snap} = Lease.snapshot(lease, "sched")
      assert snap.ticks[@t0 + 60].state == :lease_expired_compensated
      assert snap.ticks[@t0 + 60].state in terminals
      assert snap.last_digest == digest
    end
  end

  # A crafted-bad chart: the lease lifecycle's completion transition is
  # removed, so the recovery branch's :lease_acquired advance dead-ends.
  defp dead_lease_chart do
    lifecycle = FondPolicy.lifecycle()

    %{lifecycle | transitions: Enum.filter(lifecycle.transitions, &(&1.action != :run_plan))}
  end
end
