defmodule AshPPlan.HPF.StrongCyclicTest do
  @moduledoc """
  Courts for the pure HPF kernel pieces: `StrongCyclic` (E52D/E812), `HTNCheck` (E830),
  `LeaseLedger` (E813), `PlanIR` (SHA-512 digests). Fixtures are the real
  `AshPPlan.HPF.PQCDomains` data; every refusal case has a differing-by-one control.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.HPF.{HTNCheck, LeaseLedger, PlanIR, PQCDomains, StrongCyclic}

  describe "StrongCyclic.verify/2" do
    test "control: retry cycle with an escape outcome is strong-cyclic" do
      assert {:ok, ev} =
               StrongCyclic.verify(
                 PQCDomains.hybrid_rollout(),
                 PQCDomains.hybrid_rollout_policy()
               )

      assert ev.provenance == :verified
      assert ev.semantics == :strong_cyclic
      assert ev.reachable == 3
      assert ev.digest == StrongCyclic.digest(PQCDomains.hybrid_rollout_policy())
    end

    @tag rw: 831
    test "retry cycle with the escape outcome removed is refused 0xE52D" do
      assert {:error, %{code: 0xE52D, details: %{reason: :cannot_reach_goal, states: states}}} =
               StrongCyclic.verify(
                 PQCDomains.retry_without_escape(),
                 PQCDomains.hybrid_rollout_policy()
               )

      assert :hybrid_staged in states
    end

    @tag rw: 831
    test "non-goal dead end is refused 0xE52D" do
      assert {:error, %{code: 0xE52D, name: "0xE52D_FOND_NOT_STRONG_CYCLIC"}} =
               StrongCyclic.verify(PQCDomains.dead_end_rollback(), %{classical: :rotate_key})
    end

    @tag rw: 831
    test "policy missing an action for a reachable non-goal state is refused 0xE52D" do
      assert {:error, %{code: 0xE52D, details: %{reason: :missing_action, state: :hybrid_staged}}} =
               StrongCyclic.verify(PQCDomains.hybrid_rollout(), %{classical: :provision_hybrid})
    end

    @tag rw: 831
    test "policy naming an action with no outcomes is a dead end, refused 0xE52D" do
      assert {:error, %{code: 0xE52D, details: %{reason: :dead_end}}} =
               StrongCyclic.verify(PQCDomains.hybrid_rollout(), %{classical: :nonexistent})
    end

    @tag rw: 812
    test "empty goals is refused 0xE812, never a vacuous pass" do
      domain = %{initial: :a, goals: [], transitions: %{a: %{go: [:a]}}}

      assert {:error, %{code: 0xE812, name: "0xE812_VACUOUS_PLAN"}} =
               StrongCyclic.verify(domain, %{a: :go})
    end
  end

  describe "StrongCyclic.synthesize/1" do
    test "synthesized policy is tagged heuristic and passes verify/2" do
      domain = PQCDomains.hybrid_rollout()
      assert {:ok, %{policy: policy, provenance: :heuristic}} = StrongCyclic.synthesize(domain)
      assert {:ok, %{provenance: :verified}} = StrongCyclic.verify(domain, policy)
    end

    @tag rw: 831
    test "initial state outside the winning set is refused 0xE52D" do
      assert {:error, %{code: 0xE52D, details: %{reason: :initial_not_winning}}} =
               StrongCyclic.synthesize(PQCDomains.retry_without_escape())

      assert {:error, %{code: 0xE52D}} = StrongCyclic.synthesize(PQCDomains.dead_end_rollback())
    end

    @tag rw: 812
    test "empty goals or empty transitions is refused 0xE812" do
      assert {:error, %{code: 0xE812}} =
               StrongCyclic.synthesize(%{initial: :a, goals: [], transitions: %{a: %{go: [:a]}}})

      assert {:error, %{code: 0xE812}} =
               StrongCyclic.synthesize(%{initial: :a, goals: [:b], transitions: %{}})
    end
  end

  describe "StrongCyclic.digest/1" do
    test "is lowercase hex SHA-512 (128 chars) and deterministic" do
      policy = PQCDomains.hybrid_rollout_policy()
      digest = StrongCyclic.digest(policy)

      assert digest =~ ~r/\A[0-9a-f]{128}\z/
      assert digest == StrongCyclic.digest(Map.new(Enum.reverse(Map.to_list(policy))))
    end

    test "different policies have different digests" do
      refute StrongCyclic.digest(%{a: :x}) == StrongCyclic.digest(%{a: :y})
    end
  end

  describe "HTNCheck.decompose/2" do
    test "control: rollout decomposes into the primitive plan reaching the goal" do
      assert {:ok, %{plan: [:provision_hybrid, :rotate_key], final_state: final}} =
               HTNCheck.decompose(PQCDomains.rollout_htn(), :rollout)

      assert MapSet.member?(final, :migrated)
    end

    @tag rw: 830
    test "root with no method and not primitive is refused 0xE830" do
      assert {:error, %{code: 0xE830, details: %{reason: :no_applicable_method, task: :rollout}}} =
               HTNCheck.decompose(PQCDomains.methodless_htn(), :rollout)
    end

    @tag rw: 830
    test "cyclic method table is refused 0xE830" do
      assert {:error, %{code: 0xE830, name: "0xE830_HTN_UNSATISFIABLE"}} =
               HTNCheck.decompose(PQCDomains.cyclic_htn(), :rollout)
    end

    @tag rw: 830
    test "goal facts missing from the final state are refused 0xE830" do
      htn = %{PQCDomains.rollout_htn() | goal: [:never_reached]}

      assert {:error,
              %{code: 0xE830, details: %{reason: :goal_unreachable, missing: [:never_reached]}}} =
               HTNCheck.decompose(htn, :rollout)
    end

    @tag rw: 830
    test "method whose precondition does not hold is not applicable" do
      htn = %{PQCDomains.rollout_htn() | initial: []}

      assert {:error, %{code: 0xE830, details: %{reason: :no_applicable_method}}} =
               HTNCheck.decompose(htn, :rollout)
    end
  end

  describe "LeaseLedger" do
    @lease %{
      lease_id: "l1",
      ticket_urn: "urn:t:1",
      holder: "h",
      acquired_iso: "2026-12-11T12:00:00-08:00",
      ttl_s: 60
    }

    test "acquired leases are active until released" do
      assert {:ok, ledger} = LeaseLedger.acquire(LeaseLedger.new(), @lease)
      assert LeaseLedger.active_leases(ledger) == 1

      assert {:error, %{code: 0xE813, details: %{active_leases: 1}}} =
               LeaseLedger.assert_released(ledger)

      assert {:ok, released} = LeaseLedger.release(ledger, "l1")
      assert LeaseLedger.active_leases(released) == 0
      assert :ok = LeaseLedger.assert_released(released)
    end

    test "release_all clears every lease" do
      {:ok, ledger} = LeaseLedger.from_leases([@lease, %{@lease | lease_id: "l2"}])
      assert LeaseLedger.active_leases(ledger) == 2
      assert ledger |> LeaseLedger.release_all() |> LeaseLedger.active_leases() == 0
    end

    test "duplicate lease id and unknown release are typed errors" do
      {:ok, ledger} = LeaseLedger.acquire(LeaseLedger.new(), @lease)
      assert {:error, :duplicate_lease} = LeaseLedger.acquire(ledger, @lease)
      assert {:error, :unknown_lease} = LeaseLedger.release(ledger, "nope")
      assert {:error, :duplicate_lease} = LeaseLedger.from_leases([@lease, @lease])
    end

    test "an empty ledger has zero active leases and asserts released" do
      assert LeaseLedger.active_leases(LeaseLedger.new()) == 0
      assert :ok = LeaseLedger.assert_released(LeaseLedger.new())
    end
  end

  describe "PlanIR" do
    test "schema and profile URNs are pinned" do
      assert PlanIR.schema() == "hpf-plan/26.12.11"
      assert {:ok, "urn:oid:1.3.6.1.4.1.0.20.1"} = PlanIR.profile_urn(:cnsa2_nss)
      assert {:ok, "urn:oid:1.3.6.1.4.1.0.20.2"} = PlanIR.profile_urn(:eu_nato_hybrid)
      assert :error = PlanIR.profile_urn(:other)
    end

    test "build/1 derives plan_id from a SHA-512 plan digest over the blanked IR" do
      ir =
        PlanIR.build(%{
          steps: [
            %{id: "a", kind: :task, effect: :none, label: "a", compensator: nil, bound: nil}
          ]
        })

      digest = ir.policy.plan_digest
      assert digest =~ ~r/\A[0-9a-f]{128}\z/
      assert PlanIR.plan_digest(ir) == digest
      assert ir.plan_id == "hpf-" <> binary_part(digest, 0, 16)
      assert ir.schema == "hpf-plan/26.12.11"
      assert ir.profile == "urn:oid:1.3.6.1.4.1.0.20.1"
    end

    test "a changed step changes the digest and plan_id" do
      step = %{id: "a", kind: :task, effect: :none, label: "a", compensator: nil, bound: nil}
      one = PlanIR.build(%{steps: [step]})
      two = PlanIR.build(%{steps: [%{step | id: "b", label: "b"}]})

      refute one.policy.plan_digest == two.policy.plan_digest
      refute one.plan_id == two.plan_id
    end

    test "to_json/1 and from_json/1 round-trip the schema and plan_id" do
      step = %{id: "a", kind: :task, effect: :none, label: "a", compensator: nil, bound: nil}
      ir = PlanIR.build(%{steps: [step]})

      assert {:ok, decoded} = ir |> PlanIR.to_json() |> PlanIR.from_json()
      assert decoded["schema"] == "hpf-plan/26.12.11"
      assert decoded["plan_id"] == ir.plan_id
      assert decoded["policy"]["plan_digest"] == ir.policy.plan_digest
    end

    test "policy_digest/1 is the StrongCyclic digest" do
      policy = PQCDomains.hybrid_rollout_policy()
      assert PlanIR.policy_digest(policy) == StrongCyclic.digest(policy)
    end
  end
end
