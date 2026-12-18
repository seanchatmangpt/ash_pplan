defmodule AshPPlan.Cron.ExclusionTest do
  @moduledoc """
  Chicago-style courts for Ulysses-Pact exclusion dominance
  (RFC-CRON-0001 §3.1 / §4.4 Example A, CRON-E007) and the RFC-HWC-0001 §3.2
  amendment gate (HWC-E007).

  Every refusal law is paired with a Red Witness: the exact typed failure is
  proven on an adversarial input through the same public function the
  positive case uses (anti-vacuity). The predicate exclusion source is a real
  collaborator — a real module function the caller would wire to its own
  verdict source — never a mock.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Cron.Exclusion

  # Real collaborator: a plain module function with no test-double machinery.
  # In production the caller wires its own verdict MFA (hardware lockout,
  # Purpose Trust verdicts); here the same public boundary is exercised with
  # a real predicate of the same shape.
  defmodule LockoutPredicate do
    @spec locked?(integer(), integer()) :: boolean()
    def locked?(tick, threshold) when is_integer(tick), do: tick >= threshold

    # A real (misbehaving) verdict source: returns a non-boolean, proving the
    # evaluator refuses instead of treating a truthy value as an exclusion.
    @spec ambiguous(integer()) :: :maybe
    def ambiguous(_tick), do: :maybe
  end

  describe "span subtraction (RFC-CRON 3.1: T_admissible = T_rrule \\\\ T_ulysses_excl)" do
    test "ticks inside the span are subtracted, ticks outside are admissible" do
      ticks = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10]

      assert {:ok, %{admissible: admissible, excluded: excluded}} =
               Exclusion.admissible(ticks, [{3, 5}])

      assert admissible == [0, 1, 2, 6, 7, 8, 9, 10]

      assert Enum.map(excluded, & &1.tick) == [3, 4, 5]
      assert Enum.all?(excluded, &(&1.span == {3, 5} and &1.reason == :span))
    end

    test "inclusive boundaries: start and end ticks themselves are excluded" do
      assert {:ok, %{admissible: [0, 4], excluded: excluded}} =
               Exclusion.admissible([0, 1, 2, 3, 4], [{1, 3}])

      assert Enum.map(excluded, & &1.tick) == [1, 2, 3]
    end

    test "no exclusions admits every tick" do
      assert {:ok, %{admissible: [7, 8], excluded: []}} =
               Exclusion.admissible([7, 8], [])
    end
  end

  describe "overlapping spans act as a union (T_ulysses_excl = union of all windows)" do
    test "a tick inside either span is excluded, matched span recorded" do
      ticks = [-1, 0, 4, 5, 7, 10, 11]

      assert {:ok, %{admissible: admissible, excluded: excluded}} =
               Exclusion.admissible(ticks, [{0, 5}, {3, 10}])

      assert admissible == [-1, 11]

      assert [
               %{tick: 0, span: {0, 5}, reason: :span},
               %{tick: 4, span: {0, 5}, reason: :span},
               %{tick: 5, span: {0, 5}, reason: :span},
               %{tick: 7, span: {3, 10}, reason: :span},
               %{tick: 10, span: {3, 10}, reason: :span}
             ] = excluded
    end

    test "union covers the seam between touching spans" do
      assert {:ok,
              %{admissible: [0, 5], excluded: [%{tick: 1}, %{tick: 2}, %{tick: 3}, %{tick: 4}]}} =
               Exclusion.admissible([0, 1, 2, 3, 4, 5], [{1, 2}, {3, 4}])
    end
  end

  describe "predicate-MFA exclusion (real collaborator, caller-supplied verdict)" do
    test "ticks the real predicate rejects are excluded with the predicate reason" do
      ticks = [50, 99, 100, 150]

      assert {:ok, %{admissible: admissible, excluded: excluded}} =
               Exclusion.admissible(ticks, predicate: {LockoutPredicate, :locked?, [100]})

      assert admissible == [50, 99]

      assert [
               %{tick: 100, span: nil, reason: :predicate},
               %{tick: 150, span: nil, reason: :predicate}
             ] =
               excluded
    end

    test "spans and predicates compose; the first matching exclusion in spec order wins" do
      ticks = [5, 6, 7, 8, 9, 10]

      assert {:ok, %{admissible: admissible, excluded: excluded}} =
               Exclusion.admissible(ticks, [
                 {:spans, [{5, 6}]},
                 {:predicate, {LockoutPredicate, :locked?, [7]}}
               ])

      assert admissible == []

      assert [%{tick: 5, span: {5, 6}, reason: :span}, %{tick: 6, span: {5, 6}, reason: :span}] =
               Enum.take(excluded, 2)

      assert Enum.map(excluded, & &1.tick) == [5, 6, 7, 8, 9, 10]
    end
  end

  describe "strict dominance red witness (CRON-E007: excluded tick never reaches admissible)" do
    test "a tick inside an active span appears only in :excluded, never :admissible" do
      tick = 4

      assert {:ok, %{admissible: admissible, excluded: excluded}} =
               Exclusion.admissible([1, 2, tick, 6, 7], [{3, 5}])

      refute tick in admissible

      assert %AshPPlan.Cron.Exclusion{tick: ^tick, span: {3, 5}} =
               Enum.find(excluded, &(&1.tick == tick))
    end

    test "a tick the predicate rejects is never admissible, even with no spans" do
      tick = 900

      assert {:ok, %{admissible: admissible, excluded: excluded}} =
               Exclusion.admissible([tick], predicate: {LockoutPredicate, :locked?, [100]})

      refute tick in admissible
      assert [%AshPPlan.Cron.Exclusion{tick: ^tick, reason: :predicate}] = excluded
    end
  end

  describe "span validation red witnesses (exact integers only; zero float/double)" do
    test "a float span bound is refused with a typed error, not silently admitted" do
      assert {:error,
              %{reason: :invalid_exclusion_span, span: {1.5, 3}, detail: :non_integer_bounds}} =
               Exclusion.admissible([2], [{1.5, 3}])
    end

    test "an inverted span is refused" do
      assert {:error, %{reason: :invalid_exclusion_span, span: {5, 3}, detail: :inverted}} =
               Exclusion.admissible([4], [{5, 3}])
    end

    test "a non-span exclusion spec is refused" do
      assert {:error, %{reason: :invalid_exclusion_spec, exclusion: "3-5"}} =
               Exclusion.admissible([2], ["3-5"])
    end

    test "an unknown predicate MFA is refused" do
      assert {:error, %{reason: :unknown_predicate}} =
               Exclusion.admissible([2],
                 predicate: {LockoutPredicate, :nonexistent_fun, [1]}
               )
    end

    test "a predicate returning a non-boolean refuses the whole evaluation" do
      assert {:error, %{reason: :invalid_predicate_result, tick: 2, result: :maybe}} =
               Exclusion.admissible([2], predicate: {LockoutPredicate, :ambiguous, []})
    end

    test "a float tick is refused" do
      assert {:error, %{reason: :invalid_tick, tick: 2.0}} =
               Exclusion.admissible([2.0], [])
    end

    test "non-list ticks input is refused" do
      assert {:error, %{reason: :invalid_admissible_request, ticks: :not_a_list}} =
               Exclusion.admissible(:not_a_list, [])
    end
  end

  describe "amendment gate: cool-down law (RFC-HWC 3.2, now >= requested_at + cool_down_sec)" do
    @pact %{requested_at: 1_000, cool_down_sec: 600}
    @expiry 1_600

    test "amendment is admitted exactly at cool-down expiry with a verified co-sig" do
      assert {:ok, %{amended_spans: [{10, 20}]}} =
               Exclusion.amend_exclusion(@pact, [{10, 20}],
                 now: @expiry,
                 trust_co_sig_verified: true
               )
    end

    test "RED: one second before expiry is refused with remaining_sec == 1" do
      assert {:error,
              %{
                reason: :ulysses_cool_down_active,
                now: 1_599,
                expires_at: 1_600,
                remaining_sec: 1
              }} =
               Exclusion.amend_exclusion(@pact, [{10, 20}],
                 now: @expiry - 1,
                 trust_co_sig_verified: true
               )
    end

    test "RED: missing injected :now is refused (determinism over wall-clock)" do
      assert {:error, %{reason: :invalid_amendment_request, field: :now, missing: true}} =
               Exclusion.amend_exclusion(@pact, [{10, 20}], trust_co_sig_verified: true)
    end

    test "RED: a float :now is refused" do
      assert {:error, %{reason: :invalid_amendment_request, field: :now}} =
               Exclusion.amend_exclusion(@pact, [{10, 20}],
                 now: 1599.5,
                 trust_co_sig_verified: true
               )
    end

    test "RED: missing pact cool_down_sec is refused" do
      assert {:error, %{reason: :invalid_amendment_request, field: :cool_down_sec}} =
               Exclusion.amend_exclusion(%{requested_at: 1_000}, [{10, 20}],
                 now: @expiry,
                 trust_co_sig_verified: true
               )
    end
  end

  describe "amendment gate: Purpose Trust co-signature result law" do
    @pact %{requested_at: 1_000, cool_down_sec: 600}

    test "RED: missing co-signature verification result is refused even after expiry" do
      assert {:error,
              %{reason: :ulysses_purpose_trust_cosig_missing, trust_co_sig_verified: :missing}} =
               Exclusion.amend_exclusion(@pact, [{10, 20}], now: 1_600)
    end

    test "RED: an explicitly false co-signature result is refused" do
      assert {:error,
              %{reason: :ulysses_purpose_trust_cosig_missing, trust_co_sig_verified: false}} =
               Exclusion.amend_exclusion(@pact, [{10, 20}],
                 now: 1_600,
                 trust_co_sig_verified: false
               )
    end

    test "RED: cool-down refusal takes precedence over an unverifiable co-sig claim" do
      assert {:error, %{reason: :ulysses_cool_down_active}} =
               Exclusion.amend_exclusion(@pact, [{10, 20}],
                 now: 1_100,
                 trust_co_sig_verified: false
               )
    end

    test "RED: a float span in the amendment is refused" do
      assert {:error,
              %{reason: :invalid_amendment_span, span: {10.5, 20}, detail: :non_integer_bounds}} =
               Exclusion.amend_exclusion(@pact, [{10.5, 20}],
                 now: 1_600,
                 trust_co_sig_verified: true
               )
    end

    test "RED: a non-map pact is refused" do
      assert {:error, %{reason: :invalid_amendment_request}} =
               Exclusion.amend_exclusion("not_a_pact", [{10, 20}],
                 now: 1_600,
                 trust_co_sig_verified: true
               )
    end
  end

  describe "non-firing attestation content (deterministic, caller seals)" do
    test "span-excluded tick attestation is a pure function of its inputs" do
      expected = %{
        tick: 4,
        span: {3, 5},
        reason: :ulysses_exclusion_dominance,
        plan_invocations: 0,
        rfc: "RFC-CRON-0001:3.1"
      }

      assert Exclusion.excluded_tick_attestation(4, {3, 5}) == expected
      # Determinism: repeated invocation is byte-for-byte equal.
      assert Exclusion.excluded_tick_attestation(4, {3, 5}) == expected
    end

    test "predicate-excluded tick attestation carries the matched span as nil" do
      assert %{tick: 100, span: nil, reason: :ulysses_exclusion_dominance, plan_invocations: 0} =
               Exclusion.excluded_tick_attestation(100, nil, :predicate)
    end

    test "RED: a non-integer tick is refused" do
      assert {:error, %{reason: :invalid_attestation_tick, tick: 4.0}} =
               Exclusion.excluded_tick_attestation(4.0, {3, 5})
    end
  end
end
