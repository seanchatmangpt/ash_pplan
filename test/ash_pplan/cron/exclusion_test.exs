defmodule AshPPlan.Cron.ExclusionTest do
  @moduledoc """
  Chicago-style courts for Ulysses-Pact exclusion dominance
  (RFC-CRON-0001 §3.1 / §4.4, CRON-E007) and the RFC-HWC-0001 §3.2 amendment gate (HWC-E007).
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Cron.Exclusion

  defmodule LockoutPredicate do
    @spec locked?(integer(), integer()) :: boolean()
    def locked?(tick, threshold) when is_integer(tick), do: tick >= threshold

    @spec ambiguous(integer()) :: :maybe
    def ambiguous(_tick), do: :maybe
  end

  describe "admissible/2 dominance (RFC-CRON 3.1, CRON-E007)" do
    test "subtracts inclusive spans, admits outside ticks, and handles empty exclusions" do
      assert {:ok, %{admissible: [0, 1, 2, 6, 7, 8, 9, 10], excluded: excluded}} =
               Exclusion.admissible(Enum.to_list(0..10), [{3, 5}])

      assert [
               %Exclusion{tick: 3, span: {3, 5}, reason: :span},
               %Exclusion{tick: 4, span: {3, 5}, reason: :span},
               %Exclusion{tick: 5, span: {3, 5}, reason: :span}
             ] = excluded

      assert {:ok, %{admissible: [0, 4], excluded: boundary}} =
               Exclusion.admissible([0, 1, 2, 3, 4], [{1, 3}])

      assert Enum.map(boundary, & &1.tick) == [1, 2, 3]
      assert {:ok, %{admissible: [7, 8], excluded: []}} = Exclusion.admissible([7, 8], [])
    end

    test "overlapping and touching spans act as a union" do
      assert {:ok, %{admissible: [-1, 11], excluded: excluded}} =
               Exclusion.admissible([-1, 0, 4, 5, 7, 10, 11], [{0, 5}, {3, 10}])

      assert [
               %{tick: 0, span: {0, 5}, reason: :span},
               %{tick: 4, span: {0, 5}, reason: :span},
               %{tick: 5, span: {0, 5}, reason: :span},
               %{tick: 7, span: {3, 10}, reason: :span},
               %{tick: 10, span: {3, 10}, reason: :span}
             ] = excluded

      assert {:ok,
              %{admissible: [0, 5], excluded: [%{tick: 1}, %{tick: 2}, %{tick: 3}, %{tick: 4}]}} =
               Exclusion.admissible([0, 1, 2, 3, 4, 5], [{1, 2}, {3, 4}])
    end

    test "predicate MFA excludes rejected ticks and composes in spec order with spans" do
      assert {:ok, %{admissible: [50, 99], excluded: excluded}} =
               Exclusion.admissible([50, 99, 100, 150],
                 predicate: {LockoutPredicate, :locked?, [100]}
               )

      assert [
               %Exclusion{tick: 100, span: nil, reason: :predicate},
               %Exclusion{tick: 150, span: nil, reason: :predicate}
             ] = excluded

      assert {:ok, %{admissible: [], excluded: composed}} =
               Exclusion.admissible([5, 6, 7, 8, 9, 10], [
                 {:spans, [{5, 6}]},
                 {:predicate, {LockoutPredicate, :locked?, [7]}}
               ])

      assert [
               %{tick: 5, span: {5, 6}, reason: :span},
               %{tick: 6, span: {5, 6}, reason: :span}
             ] = Enum.take(composed, 2)

      assert Enum.map(composed, & &1.tick) == [5, 6, 7, 8, 9, 10]
    end

    test "red witnesses: invalid spans, specs, ticks, and predicate MFAs refuse typed" do
      cases = [
        {[2], [{1.5, 3}],
         %{reason: :invalid_exclusion_span, span: {1.5, 3}, detail: :non_integer_bounds}},
        {[4], [{5, 3}], %{reason: :invalid_exclusion_span, span: {5, 3}, detail: :inverted}},
        {[2], ["3-5"], %{reason: :invalid_exclusion_spec, exclusion: "3-5"}},
        {[2], [predicate: {LockoutPredicate, :nonexistent_fun, [1]}],
         %{reason: :unknown_predicate}},
        {[2], [predicate: {LockoutPredicate, :ambiguous, []}],
         %{reason: :invalid_predicate_result, tick: 2, result: :maybe}},
        {[2.0], [], %{reason: :invalid_tick, tick: 2.0}},
        {:not_a_list, [], %{reason: :invalid_admissible_request, ticks: :not_a_list}}
      ]

      for {ticks, exclusions, expected} <- cases do
        assert {:error, err} = Exclusion.admissible(ticks, exclusions)
        assert Map.take(err, Map.keys(expected)) == expected
      end
    end
  end

  describe "amend_exclusion/3 gate (RFC-HWC 3.2, HWC-E007)" do
    @pact %{requested_at: 1_000, cool_down_sec: 600}
    @expiry 1_600

    test "admits at cool-down expiry with verified co-sig and refuses every violation" do
      assert {:ok, %{amended_spans: [{10, 20}]}} =
               Exclusion.amend_exclusion(@pact, [{10, 20}],
                 now: @expiry,
                 trust_co_sig_verified: true
               )

      cases = [
        {@pact, [{10, 20}], [now: @expiry - 1, trust_co_sig_verified: true],
         %{
           reason: :ulysses_cool_down_active,
           now: 1_599,
           expires_at: 1_600,
           remaining_sec: 1
         }},
        {@pact, [{10, 20}], [trust_co_sig_verified: true],
         %{reason: :invalid_amendment_request, field: :now, missing: true}},
        {@pact, [{10, 20}], [now: 1599.5, trust_co_sig_verified: true],
         %{reason: :invalid_amendment_request, field: :now}},
        {%{requested_at: 1_000}, [{10, 20}], [now: @expiry, trust_co_sig_verified: true],
         %{reason: :invalid_amendment_request, field: :cool_down_sec}},
        {@pact, [{10, 20}], [now: @expiry],
         %{reason: :ulysses_purpose_trust_cosig_missing, trust_co_sig_verified: :missing}},
        {@pact, [{10, 20}], [now: @expiry, trust_co_sig_verified: false],
         %{reason: :ulysses_purpose_trust_cosig_missing, trust_co_sig_verified: false}},
        {@pact, [{10, 20}], [now: 1_100, trust_co_sig_verified: false],
         %{reason: :ulysses_cool_down_active}},
        {@pact, [{10.5, 20}], [now: @expiry, trust_co_sig_verified: true],
         %{reason: :invalid_amendment_span, span: {10.5, 20}, detail: :non_integer_bounds}},
        {"not_a_pact", [{10, 20}], [now: @expiry, trust_co_sig_verified: true],
         %{reason: :invalid_amendment_request}}
      ]

      for {pact, spans, opts, expected} <- cases do
        assert {:error, err} = Exclusion.amend_exclusion(pact, spans, opts)
        assert Map.take(err, Map.keys(expected)) == expected
      end
    end
  end

  describe "excluded_tick_attestation" do
    test "is deterministic for span and predicate exclusions and refuses float ticks" do
      expected = %{
        tick: 4,
        span: {3, 5},
        reason: :ulysses_exclusion_dominance,
        plan_invocations: 0,
        rfc: "RFC-CRON-0001:3.1"
      }

      assert Exclusion.excluded_tick_attestation(4, {3, 5}) == expected
      assert Exclusion.excluded_tick_attestation(4, {3, 5}) == expected

      assert %{tick: 100, span: nil, reason: :ulysses_exclusion_dominance, plan_invocations: 0} =
               Exclusion.excluded_tick_attestation(100, nil, :predicate)

      assert {:error, %{reason: :invalid_attestation_tick, tick: 4.0}} =
               Exclusion.excluded_tick_attestation(4.0, {3, 5})
    end
  end
end

defmodule AshPPlan.Cron.FondPolicyTest do
  @moduledoc """
  Court for `AshPPlan.Cron.FondPolicy` (RFC-CRON-0001 §3.2/§6.1 CRON-E011 gate)
  using real `StateMachine`, `FOND`, `FOND.Synthesis`, and `Cron.Lease`.
  """
  use ExUnit.Case, async: true

  doctest AshPPlan.Cron.FondPolicy

  alias AshPPlan.Cron.{FondPolicy, Lease}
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
  @fixed_k_max %{skip_missed_emit_receipt: 0, coalesce_latest_once: 1, escalate_halt_breaker: 0}
  @k_for_policy Map.put(@fixed_k_max, :bounded_replay_n, 4)
  @recovery_exits %{
    skip_missed_emit_receipt: [:missed_skipped_attested],
    coalesce_latest_once: [:lease_acquired, :missed_coalesced_attested],
    bounded_replay_n: [:lease_acquired],
    escalate_halt_breaker: [:halted_breaker_open]
  }
  @recovery_actions %{
    skip_missed_emit_receipt: :recover_by_skip_missed,
    coalesce_latest_once: :recover_by_coalesce,
    bounded_replay_n: :recover_by_bounded_replay,
    escalate_halt_breaker: :recover_by_escalate
  }
  @plan_attested %{
    skip_missed_emit_receipt: [:missed_skipped_attested],
    coalesce_latest_once: [:missed_coalesced_attested],
    bounded_replay_n: [],
    escalate_halt_breaker: [:halted_breaker_open]
  }

  describe "declared lifecycle chart and per-policy FOND domains" do
    test "projects through StateMachine.from_transitions/3 with immutable terminals and closed endpoints" do
      lc = FondPolicy.lifecycle()
      assert {:ok, domain} = StateMachine.from_transitions(lc.states, lc.transitions, lc.terminal)
      assert Enum.sort(MapSet.to_list(domain.states)) == lc.states
      assert length(lc.states) == 9
      assert lc.initial == :tick_projected
      assert Enum.sort(MapSet.to_list(domain.goals)) == @terminals

      endpoints =
        lc.transitions |> Enum.flat_map(&(&1.from ++ &1.to)) |> Enum.uniq() |> Enum.sort()

      assert endpoints == Enum.sort(lc.states)

      for terminal <- @terminals do
        assert Enum.count(lc.states, &(&1 == terminal)) == 1
        assert Enum.filter(lc.transitions, &(terminal in &1.from)) == []
      end
    end

    test "every policy matches its RFC recovery action/exits, validates in both fixpoints, and is solvable" do
      lc = FondPolicy.lifecycle()

      for policy <- @policies do
        assert lc.recovery_actions[policy] == @recovery_actions[policy]

        exits =
          lc.transitions
          |> Enum.filter(&(&1.action == @recovery_actions[policy]))
          |> Enum.flat_map(& &1.to)
          |> Enum.uniq()
          |> Enum.sort()

        assert exits == @recovery_exits[policy]
        assert {:ok, ^exits} = FondPolicy.recovery_exits(policy)

        assert {:ok, domain} = FondPolicy.policy_domain(policy)
        assert FOND.check(domain) == :ok
        assert Enum.sort(MapSet.to_list(domain.goals)) == @terminals

        assert FOND.actions(domain, :clock_and_exclusion_gate) ==
                 Enum.sort([:run_gate, @recovery_actions[policy]])

        for terminal <- @terminals, do: assert(FOND.actions(domain, terminal) == [])

        for mode <- [:strong, :strong_cyclic] do
          assert {:ok, solvable} = Synthesis.solvable_states(domain, mode)
          assert @terminals -- solvable == []
          assert MapSet.subset?(domain.states, MapSet.new(solvable))
        end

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

      for {policy, fixed} <- @fixed_k_max do
        assert {:ok, %{declared_k_max: ^fixed}} =
                 FondPolicy.validate_schedule_policies(%{recovery_policy: policy, k_max: fixed})
      end

      assert {:ok, %{declared_k_max: :declared_by_schedule, k_max: 7}} =
               FondPolicy.validate_schedule_policies(%{
                 recovery_policy: :bounded_replay_n,
                 k_max: 7
               })
    end

    test "unknown policy refuses recovery_exits/1 and policy_domain/1 with CRON-E011" do
      known = Enum.sort(@policies)

      assert {:error, %{reason: :invalid_recovery_policy, wire_code: "CRON-E011"}} =
               FondPolicy.recovery_exits(:catchup_everything)

      assert {:error,
              %{
                reason: :invalid_recovery_policy,
                wire_code: "CRON-E011",
                policy: :catchup_everything,
                known: ^known
              }} = FondPolicy.policy_domain(:catchup_everything)
    end
  end

  describe "validate_domain/2 and CRON-E011 red witnesses" do
    test "validate_domain/2 admits valid domain and refuses invalid or unsolvable domains" do
      assert {:ok, domain} = FondPolicy.policy_domain(:escalate_halt_breaker)

      assert {:ok,
              %{
                recovery_policy: :escalate_halt_breaker,
                recovery_exits: [:halted_breaker_open],
                terminal_immutable: true
              }} = FondPolicy.validate_domain(domain, :escalate_halt_breaker)

      assert {:error,
              %{
                reason: :unsound_recovery_policy_domain,
                detail: {:invalid_domain, %{reason: :invalid_domain, detail: :not_a_fond_domain}}
              }} = FondPolicy.validate_domain(:not_a_domain, :skip_missed_emit_receipt)

      empty = %FOND{states: MapSet.new([:a]), goals: MapSet.new(), transitions: %{}}

      assert {:error,
              %{
                reason: :unsound_recovery_policy_domain,
                mode: :strong,
                detail: %{cause: :terminal_state_unsolvable, states: @terminals}
              }} = FondPolicy.validate_domain(empty, :skip_missed_emit_receipt)
    end

    test "dead lease path refuses coalesce and skip policies through both seams" do
      dead = dead_lease_chart()

      for {policy, k} <- [{:coalesce_latest_once, 1}, {:skip_missed_emit_receipt, 0}] do
        assert {:error,
                %{
                  reason: :unsound_recovery_policy_domain,
                  wire_code: "CRON-E011",
                  policy: ^policy,
                  mode: :strong,
                  detail: %{cause: :reachable_state_unsolvable, states: [:lease_acquired]}
                } = refusal} =
                 FondPolicy.validate_schedule_policies(%{recovery_policy: policy, k_max: k}, dead)

        if policy == :coalesce_latest_once do
          assert {:ok, dead_domain} =
                   StateMachine.from_transitions(dead.states, dead.transitions, dead.terminal)

          assert {:error, direct} = FondPolicy.validate_domain(dead_domain, policy)
          assert direct.detail == refusal.detail
        end
      end
    end

    test "mutated terminal, undeclared state, and invalid lifecycle override refuse CRON-E011" do
      lc = FondPolicy.lifecycle()
      skip = %{recovery_policy: :skip_missed_emit_receipt, k_max: 0}

      mutated = %{
        lc
        | transitions:
            lc.transitions ++
              [%{action: :corrupt_replay, from: [:fired_completed], to: [:lease_acquired]}]
      }

      assert {:error,
              %{
                reason: :unsound_recovery_policy_domain,
                wire_code: "CRON-E011",
                detail: %{cause: :terminal_state_mutated, states: [:fired_completed]}
              }} = FondPolicy.validate_schedule_policies(skip, mutated)

      ghosted = %{
        lc
        | transitions:
            lc.transitions ++
              [%{action: :ghost_exit, from: [:clock_and_exclusion_gate], to: [:ghost_state]}]
      }

      assert {:error,
              %{
                reason: :unknown_state_in_transition,
                wire_code: "CRON-E011",
                states: [:ghost_state]
              }} = FondPolicy.validate_schedule_policies(skip, ghosted)

      assert {:error, %{reason: :invalid_lifecycle, wire_code: "CRON-E011"}} =
               FondPolicy.validate_schedule_policies(skip, %{garbage: true})
    end

    test "non-map schedule, unknown/omitted policy, and inconsistent k_max refuse CRON-E011" do
      known = Enum.sort(@policies)

      assert {:error, %{reason: :invalid_schedule, wire_code: "CRON-E011", schedule: "schedule"}} =
               FondPolicy.validate_schedule_policies("schedule")

      assert {:error,
              %{
                reason: :invalid_recovery_policy,
                wire_code: "CRON-E011",
                policy: :catchup_everything,
                known: ^known
              }} =
               FondPolicy.validate_schedule_policies(%{
                 recovery_policy: :catchup_everything,
                 k_max: 1
               })

      assert {:error, %{reason: :invalid_recovery_policy, policy: nil}} =
               FondPolicy.validate_schedule_policies(%{k_max: 0})

      k_cases = [
        {%{recovery_policy: :skip_missed_emit_receipt, k_max: 1},
         %{declared_k_max: 0, got_k_max: 1}},
        {%{recovery_policy: :coalesce_latest_once, k_max: 3}, %{declared_k_max: 1}},
        {%{recovery_policy: :bounded_replay_n, k_max: 0}, %{got_k_max: 0}},
        {%{recovery_policy: :bounded_replay_n, k_max: 2.0}, %{got_k_max: 2.0}}
      ]

      for {sched, expected} <- k_cases do
        assert {:error, %{reason: :invalid_k_max, wire_code: "CRON-E011"} = refusal} =
                 FondPolicy.validate_schedule_policies(sched)

        assert Map.take(refusal, Map.keys(expected)) == expected
      end
    end
  end

  describe "conservation with Lease runtime" do
    @missed [@t0, @t0 + 3600, @t0 + 7200, @t0 + 10_800]

    test "classify_missed outcomes map 1:1 onto chart recovery exits with zero orphans" do
      runtime_union =
        for policy <- @policies, reduce: [] do
          acc ->
            assert {:ok, plan} = Lease.classify_missed(policy, @missed, @k_for_policy[policy])
            attested = plan.attested |> Enum.map(& &1.state) |> Enum.uniq() |> Enum.sort()
            assert attested == @plan_attested[policy]
            assert attested -- @terminals == []

            side =
              if plan.catchup == [], do: attested, else: Enum.sort([:lease_acquired | attested])

            assert side == @recovery_exits[policy]
            assert {:ok, ^side} = FondPolicy.recovery_exits(policy)
            acc ++ side
        end
        |> Enum.uniq()
        |> Enum.sort()

      chart_union =
        @policies
        |> Enum.flat_map(&elem(FondPolicy.recovery_exits(&1), 1))
        |> Enum.uniq()
        |> Enum.sort()

      assert runtime_union == chart_union

      assert runtime_union == [
               :halted_breaker_open,
               :lease_acquired,
               :missed_coalesced_attested,
               :missed_skipped_attested
             ]
    end

    test "real arbiter seals fired_completed and lease_expired_compensated chart terminals" do
      lease = start_supervised!({Lease, name: nil})
      terminals = FondPolicy.lifecycle().terminal

      assert {:ok, _} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)

      assert {:ok, %{state: :fired_completed} = sealed} =
               Lease.complete(lease, "sched", @t0, now: @t0 + 3)

      assert sealed.state in terminals

      assert {:error, %{reason: :prev_digest_mismatch_refused, expected_digest: digest}} =
               Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 2, now: @t0 + 60, ttl: 10)

      assert {:ok, _} =
               Lease.acquire(lease, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 60,
                 ttl: 10,
                 prev_digest: digest
               )

      assert {:error, %{reason: :prev_digest_mismatch_refused, expected_digest: digest2}} =
               Lease.acquire(lease, "sched", @t0 + 120, tick_seq: 3, now: @t0 + 71)

      assert {:ok, snap} = Lease.snapshot(lease, "sched")
      assert snap.ticks[@t0 + 60].state == :lease_expired_compensated
      assert snap.ticks[@t0 + 60].state in terminals
      assert snap.last_digest == digest2
    end
  end

  defp dead_lease_chart do
    lc = FondPolicy.lifecycle()
    %{lc | transitions: Enum.filter(lc.transitions, &(&1.action != :run_plan))}
  end
end

defmodule AshPPlan.Cron.LeaseCompensationProbe do
  @moduledoc "Real MFA compensation collaborator sending expiry receipts to parent."
  def compensate(parent, receipt), do: send(parent, {:compensated, receipt})
end

defmodule AshPPlan.Cron.LeaseTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Cron.{Lease, LeaseCompensationProbe}

  @t0 1_797_861_600
  @ticks [@t0, @t0 + 3600, @t0 + 7200, @t0 + 10_800]

  setup do
    {:ok, lease: start_supervised!({Lease, name: nil})}
  end

  defp assert_cycle!(arbiter, sched, t0, seq \\ 1, prev_digest \\ nil) do
    opts =
      [tick_seq: seq, now: t0, ttl: 10]
      |> then(&if(prev_digest, do: Keyword.put(&1, :prev_digest, prev_digest), else: &1))

    assert {:ok, granted} = Lease.acquire(arbiter, sched, t0, opts)
    assert granted.state == :lease_active
    assert granted.tick_seq == seq
    assert granted.granted_at == t0
    assert granted.expires_at == t0 + 10

    assert {:ok, sealed} = Lease.complete(arbiter, sched, t0, now: t0 + 1)
    assert sealed.state == :fired_completed
    assert is_binary(sealed.digest)
    sealed
  end

  describe "acquire/complete lifecycle and CRON-E003/E008/E013" do
    test "grants TTL lease, seals FIRED_COMPLETED, and chains prev_digest", %{lease: lease} do
      assert {:ok, granted} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)
      assert %{state: :lease_active, tick_seq: 1, granted_at: @t0, expires_at: expires} = granted
      assert expires == @t0 + 10

      assert {:ok, sealed} = Lease.complete(lease, "sched", @t0, now: @t0 + 3)
      assert sealed.state == :fired_completed
      assert sealed.receipt.tick_seq == 1
      assert is_binary(sealed.digest)

      assert {:ok, snap} = Lease.snapshot(lease, "sched")
      assert snap.seq == 1
      assert snap.last_digest == sealed.digest
      assert snap.active == nil
      assert snap.ticks[@t0].state == :fired_completed
      assert snap.ticks[@t0].receipt == sealed.receipt

      assert {:ok, %{tick_seq: 2}} =
               Lease.acquire(lease, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 60,
                 ttl: 10,
                 prev_digest: sealed.digest
               )
    end

    test "CRON-E003 refuses replay, double complete, tick-seq gaps, seq 0, and bad/missing prev_digest",
         %{lease: lease} do
      sealed = assert_cycle!(lease, "sched", @t0)

      assert {:error,
              %{
                reason: :lease_replay_refused,
                wire_code: "CRON-E003",
                sealed_state: :fired_completed
              }} = Lease.acquire(lease, "sched", @t0, tick_seq: 2, now: @t0 + 2)

      assert {:error, %{reason: :no_active_lease}} =
               Lease.complete(lease, "sched", @t0, now: @t0 + 2)

      assert {:error,
              %{
                reason: :tick_seq_gap_refused,
                wire_code: "CRON-E003",
                expected_seq: 2,
                got_seq: 3
              }} = Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 3, now: @t0 + 60)

      assert {:error, %{reason: :invalid_tick_seq}} =
               Lease.acquire(lease, "other", @t0, tick_seq: 0, now: @t0)

      expected_digest = sealed.digest

      assert {:error,
              %{
                reason: :prev_digest_mismatch_refused,
                wire_code: "CRON-E003",
                expected_digest: ^expected_digest,
                got_digest: "deadbeef"
              }} =
               Lease.acquire(lease, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 60,
                 prev_digest: "deadbeef"
               )

      assert {:error, %{reason: :prev_digest_mismatch_refused}} =
               Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 2, now: @t0 + 60)
    end

    test "CRON-E008 refuses overlapping acquire and duplicate trigger while preserving active lease",
         %{lease: lease} do
      {:ok, first} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 100)

      assert {:error,
              %{
                reason: :lease_overlap_refused,
                wire_code: "CRON-E008",
                active_tick: @t0,
                active_expires_at: expires
              }} = Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 2, now: @t0 + 1)

      assert expires == @t0 + 100

      assert {:error, %{reason: :lease_overlap_refused, detail: :duplicate_trigger_on_live_lease}} =
               Lease.acquire(lease, "sched", @t0, tick_seq: 2, now: @t0 + 1)

      assert {:error, %{reason: :lease_overlap_refused}} =
               Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0 + 1)

      assert {:ok, %{active: %{scheduled_utc_sec: @t0, tick_seq: 1, expires_at: exp}}} =
               Lease.snapshot(lease, "sched")

      assert exp == first.expires_at
    end

    test "CRON-E013 refuses float and out-of-domain acquire inputs", %{lease: lease} do
      cases = [
        {[tick_seq: 1.5, now: @t0], %{reason: :invalid_tick_seq, tick_seq: 1.5}},
        {[tick_seq: 1, now: 1.5], %{reason: :invalid_now, now: 1.5}},
        {[tick_seq: 1, now: @t0, ttl: 5.5],
         %{reason: :invalid_lease_ttl, wire_code: "CRON-E013", ttl: 5.5}},
        {[tick_seq: 1, now: @t0, ttl: 0], %{reason: :invalid_lease_ttl, ttl: 0}},
        {[tick_seq: 1, now: @t0, on_expire: :not_an_mfa], %{reason: :invalid_on_expire}}
      ]

      for {opts, expected} <- cases do
        assert {:error, err} = Lease.acquire(lease, "s", @t0, opts)
        assert Map.take(err, Map.keys(expected)) == expected
      end
    end
  end

  describe "TTL expiry (injected clock)" do
    test "compensates once, seals LEASE_EXPIRED_COMPENSATED, blocks replay and late complete",
         %{lease: lease} do
      {:ok, _} =
        Lease.acquire(lease, "sched", @t0,
          tick_seq: 1,
          now: @t0,
          ttl: 10,
          on_expire: {LeaseCompensationProbe, :compensate, [self()]}
        )

      expected_expires = @t0 + 10

      assert {:error, %{reason: :lease_already_expired, expires_at: ^expected_expires}} =
               Lease.complete(lease, "sched", @t0, now: @t0 + 11)

      assert {:error, %{reason: :no_active_lease}} =
               Lease.complete(lease, "sched", @t0 + 60, now: @t0 + 11)

      assert {:error, %{reason: :prev_digest_mismatch_refused, expected_digest: digest}} =
               Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 2, now: @t0 + 11, ttl: 10)

      assert_receive {:compensated, receipt}, 2_000
      assert receipt.state == :lease_expired_compensated
      assert receipt.scheduled_utc_sec == @t0
      assert receipt.tick_seq == 1
      assert receipt.compensated_at == @t0 + 11
      assert receipt.digest == digest

      assert {:ok, %{tick_seq: 2}} =
               Lease.acquire(lease, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 11,
                 ttl: 10,
                 prev_digest: digest
               )

      assert {:ok, snap} = Lease.snapshot(lease, "sched")
      assert snap.ticks[@t0].state == :lease_expired_compensated
      assert snap.last_digest == digest
      assert snap.active.tick_seq == 2

      # Replay of the compensated tick is terminally fenced.
      assert {:error, %{reason: :lease_replay_refused, sealed_state: :lease_expired_compensated}} =
               Lease.acquire(lease, "sched", @t0, tick_seq: 3, now: @t0 + 12, prev_digest: digest)

      # Subsequent expiry sweep does not re-compensate tick 1.
      assert {:error, %{reason: :prev_digest_mismatch_refused, expected_digest: digest2}} =
               Lease.acquire(lease, "sched", @t0 + 120,
                 tick_seq: 3,
                 now: @t0 + 80,
                 prev_digest: digest
               )

      assert {:ok, _} =
               Lease.acquire(lease, "sched", @t0 + 120,
                 tick_seq: 3,
                 now: @t0 + 80,
                 prev_digest: digest2
               )

      refute_receive {:compensated, _}, 100
    end
  end

  describe "classify_missed/3" do
    test "classifies all four recovery modes" do
      assert {:ok, skip} = Lease.classify_missed(:skip_missed_emit_receipt, @ticks, 0)
      assert skip.mode == :skip_missed_emit_receipt
      assert skip.catchup == []
      assert Enum.map(skip.attested, & &1.scheduled_utc_sec) == @ticks
      assert Enum.all?(skip.attested, &(&1.state == :missed_skipped_attested))
      refute skip.halted

      assert {:ok, coal} = Lease.classify_missed(:coalesce_latest_once, @ticks, 1)
      assert coal.catchup == [List.last(@ticks)]
      assert Enum.map(coal.attested, & &1.state) == List.duplicate(:missed_coalesced_attested, 3)
      refute coal.halted

      assert {:ok, bounded} = Lease.classify_missed(:bounded_replay_n, @ticks, 4)
      assert %{catchup: @ticks, attested: [], sequential: true} = bounded

      assert {:ok, %{catchup: head_two, attested: []}} =
               Lease.classify_missed(:bounded_replay_n, Enum.take(@ticks, 2), 4)

      assert head_two == Enum.take(@ticks, 2)

      assert {:ok, esc} = Lease.classify_missed(:escalate_halt_breaker, @ticks, 0)
      assert %{catchup: [], halted: true, breaker: :open_tripped} = esc
      assert Enum.all?(esc.attested, &(&1.state == :halted_breaker_open))
    end

    test "red witnesses: unknown policy, bad/empty ticks, inconsistent k_max, and CRON-E012" do
      three = Enum.take(@ticks, 3)

      cases = [
        {:catchup_everything, three, 1,
         %{reason: :invalid_recovery_policy, policy: :catchup_everything}},
        {:skip_missed_emit_receipt, Enum.reverse(three), 0, %{reason: :invalid_missed_ticks}},
        {:skip_missed_emit_receipt, [@t0, @t0 + 1.5], 0, %{reason: :invalid_missed_ticks}},
        {:coalesce_latest_once, [], 1, %{reason: :no_missed_ticks}},
        {:skip_missed_emit_receipt, three, 1,
         %{reason: :invalid_k_max, declared_k_max: 0, got_k_max: 1}},
        {:coalesce_latest_once, three, 3,
         %{reason: :invalid_k_max, declared_k_max: 1, got_k_max: 3}},
        {:bounded_replay_n, three, 0,
         %{reason: :invalid_k_max, policy: :bounded_replay_n, got_k_max: 0}},
        {:bounded_replay_n, three, 2.0, %{reason: :invalid_k_max, got_k_max: 2.0}},
        {:bounded_replay_n, three, 2,
         %{
           reason: :thundering_herd_catchup_breach,
           wire_code: "CRON-E012",
           requested_catchup: 3,
           declared_k_max: 2
         }}
      ]

      for {policy, ticks, k, expected} <- cases do
        assert {:error, err} = Lease.classify_missed(policy, ticks, k)
        assert Map.take(err, Map.keys(expected)) == expected
      end
    end
  end

  describe "arbiter coexistence and name collision" do
    test "two concurrent anonymous arbiters and a named+anonymous pair isolate their tables" do
      cycles =
        1..2
        |> Enum.map(fn _ ->
          Task.async(fn ->
            {:ok, arbiter} = Lease.start_link(name: nil)
            sealed = assert_cycle!(arbiter, "sched", @t0)
            {:ok, snap} = Lease.snapshot(arbiter, "sched")
            GenServer.stop(arbiter)
            {sealed, snap}
          end)
        end)
        |> Enum.map(&Task.await/1)

      for {sealed, snap} <- cycles do
        assert snap.seq == 1
        assert snap.last_digest == sealed.digest
        assert snap.active == nil
        assert snap.ticks[@t0].state == :fired_completed
      end

      named = :"lease_named_#{System.unique_integer([:positive])}"

      named_pid =
        start_supervised!(%{
          id: {:lease_named, named},
          start: {Lease, :start_link, [[name: named]]}
        })

      {:ok, anon_pid} = Lease.start_link(name: nil)
      on_exit(fn -> if Process.alive?(anon_pid), do: GenServer.stop(anon_pid) end)

      sealed_named = assert_cycle!(named, "sched", @t0)
      sealed_anon = assert_cycle!(anon_pid, "sched", @t0)

      assert {:ok, %{seq: 1, last_digest: d1}} = Lease.snapshot(named_pid, "sched")
      assert {:ok, %{seq: 1, last_digest: d2}} = Lease.snapshot(anon_pid, "sched")
      assert d1 == sealed_named.digest
      assert d2 == sealed_anon.digest
    end

    test "same explicit name returns {:error, {:already_started, survivor}} leaving survivor intact" do
      named = :"lease_wal2_#{System.unique_integer([:positive])}"

      first =
        start_supervised!(%{
          id: {:lease_wal2_first, named},
          start: {Lease, :start_link, [[name: named]]}
        })

      sealed1 = assert_cycle!(first, "sched", @t0)
      assert {:error, {:already_started, ^first}} = Lease.start_link(name: named)
      assert Process.alive?(first)

      sealed2 = assert_cycle!(named, "sched", @t0 + 60, 2, sealed1.digest)
      assert {:ok, snap} = Lease.snapshot(first, "sched")
      assert snap.seq == 2
      assert snap.last_digest == sealed2.digest
      assert snap.active == nil
      assert map_size(snap.ticks) == 2
      assert snap.ticks[@t0].receipt == sealed1.receipt
      assert snap.ticks[@t0 + 60].receipt == sealed2.receipt
    end

    test "differently named arbiters interleave on the same schedule id without cross-talk" do
      name_a = :"lease_wal2_a_#{System.unique_integer([:positive])}"
      name_b = :"lease_wal2_b_#{System.unique_integer([:positive])}"

      a = start_supervised!(%{id: {:a, name_a}, start: {Lease, :start_link, [[name: name_a]]}})
      b = start_supervised!(%{id: {:b, name_b}, start: {Lease, :start_link, [[name: name_b]]}})

      assert {:ok, %{state: :lease_active}} =
               Lease.acquire(a, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)

      assert {:ok, %{state: :lease_active}} =
               Lease.acquire(b, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)

      {:ok, sa1} = Lease.complete(a, "sched", @t0, now: @t0 + 1)
      {:ok, sb1} = Lease.complete(b, "sched", @t0, now: @t0 + 1)

      sb2 = assert_cycle!(b, "sched", @t0 + 60, 2, sb1.digest)
      sa2 = assert_cycle!(a, "sched", @t0 + 60, 2, sa1.digest)

      assert {:ok, snap_a} = Lease.snapshot(a, "sched")
      assert {:ok, snap_b} = Lease.snapshot(b, "sched")

      for {snap, s1, s2} <- [{snap_a, sa1, sa2}, {snap_b, sb1, sb2}] do
        assert snap.seq == 2
        assert map_size(snap.ticks) == 2
        assert snap.last_digest == s2.digest
        assert snap.ticks[@t0].receipt == s1.receipt
        assert snap.ticks[@t0 + 60].receipt == s2.receipt
      end
    end
  end
end
