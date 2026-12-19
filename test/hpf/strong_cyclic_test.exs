defmodule AshPPlan.HPF.StrongCyclicTest do
  @moduledoc """
  Courts for the pure HPF kernel: `StrongCyclic` (E52D/E812), `HTNCheck` (E830),
  `LeaseLedger` (E813), and `PlanIR` (SHA-512 digests), pairing real `PQCDomains`
  controls with differing-by-one refusals.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.HPF.{HTNCheck, LeaseLedger, PlanIR, PQCDomains, StrongCyclic}

  @sha512_hex ~r/\A[0-9a-f]{128}\z/
  @step %{id: "a", kind: :task, effect: :none, label: "a", compensator: nil, bound: nil}
  @lease %{
    lease_id: "l1",
    ticket_urn: "urn:t:1",
    holder: "h",
    acquired_iso: "2026-12-11T12:00:00-08:00",
    ttl_s: 60
  }

  describe "StrongCyclic" do
    @tag rw: 831
    test "verify/2 admits retry with escape and refuses cycle, dead end, missing, and unknown action" do
      assert {:ok, %{provenance: :verified, semantics: :strong_cyclic, reachable: 3, digest: d}} =
               StrongCyclic.verify(
                 PQCDomains.hybrid_rollout(),
                 PQCDomains.hybrid_rollout_policy()
               )

      assert d == StrongCyclic.digest(PQCDomains.hybrid_rollout_policy())

      assert {:error, %{code: 0xE52D, details: %{reason: :cannot_reach_goal, states: states}}} =
               StrongCyclic.verify(
                 PQCDomains.retry_without_escape(),
                 PQCDomains.hybrid_rollout_policy()
               )

      assert :hybrid_staged in states

      assert {:error, %{code: 0xE52D, name: "0xE52D_FOND_NOT_STRONG_CYCLIC"}} =
               StrongCyclic.verify(PQCDomains.dead_end_rollback(), %{classical: :rotate_key})

      assert {:error, %{code: 0xE52D, details: %{reason: :missing_action, state: :hybrid_staged}}} =
               StrongCyclic.verify(PQCDomains.hybrid_rollout(), %{classical: :provision_hybrid})

      assert {:error, %{code: 0xE52D, details: %{reason: :dead_end}}} =
               StrongCyclic.verify(PQCDomains.hybrid_rollout(), %{classical: :nonexistent})
    end

    @tag rw: 812
    test "verify/2 and synthesize/1 refuse empty goals/transitions with 0xE812; synthesize verifies" do
      assert {:error, %{code: 0xE812, name: "0xE812_VACUOUS_PLAN"}} =
               StrongCyclic.verify(%{initial: :a, goals: [], transitions: %{a: %{go: [:a]}}}, %{
                 a: :go
               })

      assert {:error, %{code: 0xE812}} =
               StrongCyclic.synthesize(%{initial: :a, goals: [], transitions: %{a: %{go: [:a]}}})

      assert {:error, %{code: 0xE812}} =
               StrongCyclic.synthesize(%{initial: :a, goals: [:b], transitions: %{}})

      domain = PQCDomains.hybrid_rollout()
      assert {:ok, %{policy: policy, provenance: :heuristic}} = StrongCyclic.synthesize(domain)
      assert {:ok, %{provenance: :verified}} = StrongCyclic.verify(domain, policy)

      assert {:error, %{code: 0xE52D, details: %{reason: :initial_not_winning}}} =
               StrongCyclic.synthesize(PQCDomains.retry_without_escape())

      assert {:error, %{code: 0xE52D}} = StrongCyclic.synthesize(PQCDomains.dead_end_rollback())
    end

    test "digest/1 is order-independent lowercase hex SHA-512 and sensitive to changes" do
      policy = PQCDomains.hybrid_rollout_policy()
      digest = StrongCyclic.digest(policy)
      assert digest =~ @sha512_hex
      assert digest == StrongCyclic.digest(Map.new(Enum.reverse(Map.to_list(policy))))
      refute StrongCyclic.digest(%{a: :x}) == StrongCyclic.digest(%{a: :y})
    end
  end

  describe "HTNCheck" do
    @tag rw: 830
    test "decompose/2 admits valid rollout and refuses methodless, cyclic, unreachable, and unmet preconditions" do
      assert {:ok, %{plan: [:provision_hybrid, :rotate_key], final_state: final}} =
               HTNCheck.decompose(PQCDomains.rollout_htn(), :rollout)

      assert MapSet.member?(final, :migrated)

      assert {:error, %{code: 0xE830, details: %{reason: :no_applicable_method, task: :rollout}}} =
               HTNCheck.decompose(PQCDomains.methodless_htn(), :rollout)

      assert {:error, %{code: 0xE830, name: "0xE830_HTN_UNSATISFIABLE"}} =
               HTNCheck.decompose(PQCDomains.cyclic_htn(), :rollout)

      assert {:error,
              %{code: 0xE830, details: %{reason: :goal_unreachable, missing: [:never_reached]}}} =
               HTNCheck.decompose(%{PQCDomains.rollout_htn() | goal: [:never_reached]}, :rollout)

      assert {:error, %{code: 0xE830, details: %{reason: :no_applicable_method}}} =
               HTNCheck.decompose(%{PQCDomains.rollout_htn() | initial: []}, :rollout)
    end
  end

  describe "LeaseLedger" do
    test "tracks acquire/release/release_all, rejects duplicates/unknowns, and accepts empty ledger" do
      assert LeaseLedger.active_leases(LeaseLedger.new()) == 0
      assert :ok = LeaseLedger.assert_released(LeaseLedger.new())

      assert {:ok, ledger} = LeaseLedger.acquire(LeaseLedger.new(), @lease)
      assert LeaseLedger.active_leases(ledger) == 1

      assert {:error, %{code: 0xE813, details: %{active_leases: 1}}} =
               LeaseLedger.assert_released(ledger)

      assert {:error, :duplicate_lease} = LeaseLedger.acquire(ledger, @lease)
      assert {:error, :unknown_lease} = LeaseLedger.release(ledger, "nope")
      assert {:error, :duplicate_lease} = LeaseLedger.from_leases([@lease, @lease])

      assert {:ok, released} = LeaseLedger.release(ledger, "l1")
      assert LeaseLedger.active_leases(released) == 0
      assert :ok = LeaseLedger.assert_released(released)

      {:ok, two} = LeaseLedger.from_leases([@lease, %{@lease | lease_id: "l2"}])
      assert LeaseLedger.active_leases(two) == 2
      assert two |> LeaseLedger.release_all() |> LeaseLedger.active_leases() == 0
    end
  end

  describe "PlanIR" do
    test "pins schema/profile URNs, derives SHA-512 plan_id, round-trips JSON, and shares policy digest" do
      assert PlanIR.schema() == "hpf-plan/26.12.11"
      assert {:ok, "urn:oid:1.3.6.1.4.1.0.20.1"} = PlanIR.profile_urn(:cnsa2_nss)
      assert {:ok, "urn:oid:1.3.6.1.4.1.0.20.2"} = PlanIR.profile_urn(:eu_nato_hybrid)
      assert :error = PlanIR.profile_urn(:other)

      ir = PlanIR.build(%{steps: [@step]})
      digest = ir.policy.plan_digest
      assert digest =~ @sha512_hex
      assert PlanIR.plan_digest(ir) == digest
      assert ir.plan_id == "hpf-" <> binary_part(digest, 0, 16)
      assert ir.schema == "hpf-plan/26.12.11"
      assert ir.profile == "urn:oid:1.3.6.1.4.1.0.20.1"

      two = PlanIR.build(%{steps: [%{@step | id: "b", label: "b"}]})
      refute digest == two.policy.plan_digest
      refute ir.plan_id == two.plan_id

      assert {:ok, decoded} = ir |> PlanIR.to_json() |> PlanIR.from_json()
      assert decoded["schema"] == "hpf-plan/26.12.11"
      assert decoded["plan_id"] == ir.plan_id
      assert decoded["policy"]["plan_digest"] == digest

      policy = PQCDomains.hybrid_rollout_policy()
      assert PlanIR.policy_digest(policy) == StrongCyclic.digest(policy)
    end
  end
end
