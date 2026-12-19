# SPDX-License-Identifier: MIT
#
# Van der Aalst conformance court - Tokyo depeg lifecycle.
#
# Required lifecycle (Petri net):
#   RiskPreflight -> CollateralCheck -> SanctionsScreen -> Execution
#
# Anti-vacuity: the aligner must refuse the empty model and the permissive
# model outright, so a court that always passes is structurally impossible.

defmodule TokyoDepeg.ConformanceAlignmentTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPplan.TokyoDepeg.Alignment

  @lifecycle ["RiskPreflight", "CollateralCheck", "SanctionsScreen", "Execution"]

  setup do
    assert {:ok, model} = Alignment.lifecycle()
    %{model: model}
  end

  describe "honest trace" do
    test "aligns at cost 0 and is judged conformant", %{model: model} do
      assert {:ok, %Alignment.Result{cost: 0, moves: moves}} = Alignment.align(model, @lifecycle)

      assert moves == [
               {:sync, :t_preflight, "RiskPreflight"},
               {:sync, :t_collateral, "CollateralCheck"},
               {:sync, :t_sanctions, "SanctionsScreen"},
               {:sync, :t_execution, "Execution"}
             ]

      assert {:conformant, _} = Alignment.judge(model, @lifecycle)
    end
  end

  describe "mutants (cost > 0 and REFUSED)" do
    test "sanctions-skip omits SanctionsScreen -> lifecycle_sanctions_omitted", %{model: model} do
      trace = ["RiskPreflight", "CollateralCheck", "Execution"]

      assert {:ok, %Alignment.Result{cost: cost, moves: moves}} = Alignment.align(model, trace)
      assert cost > 0
      assert {:model_move, :t_sanctions} in moves or {:log_move, "Execution"} in moves
      assert {:refused, :lifecycle_sanctions_omitted} = Alignment.judge(model, trace)
    end

    test "reordered stages swap CollateralCheck and SanctionsScreen -> lifecycle_order_violation",
         %{model: model} do
      trace = ["RiskPreflight", "SanctionsScreen", "CollateralCheck", "Execution"]

      assert {:ok, %Alignment.Result{cost: cost}} = Alignment.align(model, trace)
      assert cost > 0
      assert {:refused, :lifecycle_order_violation} = Alignment.judge(model, trace)
    end
  end

  describe "extra execution mutant" do
    test "unmodelled second Execution -> cost > 0, lifecycle_unmodelled_activity",
         %{model: model} do
      trace = @lifecycle ++ ["Execution"]

      assert {:ok, %Alignment.Result{cost: cost, moves: moves}} = Alignment.align(model, trace)
      assert cost > 0
      assert {:log_move, "Execution"} in moves
      assert {:refused, :lifecycle_unmodelled_activity} = Alignment.judge(model, trace)
    end
  end

  describe "anti-vacuity" do
    test "aligner refuses the empty model" do
      assert {:refused, :empty_model} =
               Alignment.build(transitions: [], places: [], initial: :a, final: :b)

      assert {:refused, :empty_model} = Alignment.align(nil, @lifecycle)

      zero_transition_model = %Alignment.Model{
        places: MapSet.new([:p]),
        transitions: %{},
        initial: :p,
        final: :p
      }

      assert {:refused, :empty_model} = Alignment.align(zero_transition_model, @lifecycle)
    end

    test "aligner refuses the permissive model outright" do
      permissive = Alignment.permissive()

      assert {:ok, %Alignment.Result{cost: 0}} =
               Alignment.align(permissive, ["RiskPreflight", "CollateralCheck", "Execution"])

      assert {:refused, :permissive_model} = Alignment.judge(permissive, @lifecycle)
    end

    test "dangling transitions are refused at build time" do
      assert {:refused, :empty_model} =
               Alignment.build(
                 places: [:a, :b],
                 initial: :a,
                 final: :b,
                 transitions: [{:t, "X", {:a, :ghost}}]
               )
    end
  end
end

# Tokyo depeg HARDEN lane: crash-path, refusal-vocabulary closure, and
# mutant-witness anti-vacuity hardening for the tokyo_depeg courts.

defmodule AshPPlan.TokyoDepeg.HardeningTest do
  use ExUnit.Case, async: true

  alias AshPPlan.SA2A.Refusal
  alias AshPPlan.Test.Chicago
  alias AshPPlan.Test.TokyoDepeg.{BrokenFence, Canonical, Refusals}

  # ------------------------------------------------------------------
  # 1. Crash paths: garbage order payloads and non-JSON terms
  # ------------------------------------------------------------------

  describe "canonicalizer crash paths" do
    test "float boundary payloads canonicalize deterministically without crashing" do
      corpus = [
        1.7976931348623157e308,
        -1.7976931348623157e308,
        5.0e-324,
        -5.0e-324,
        0.0,
        -0.0,
        2.2250738585072014e-308
      ]

      for f <- corpus do
        s = Canonical.canonical_string(%{"x" => f})
        assert s == Canonical.canonical_string(%{"x" => f}), "unstable at #{f}: #{s}"
        refute s =~ "Infinity"
        refute s =~ "NaN"
      end

      # JCS: -0.0 and 0.0 erase to the same identity
      assert Canonical.identity(%{"x" => 0.0}) == Canonical.identity(%{"x" => -0.0})
    end

    test "atoms and tuples as payload values are refused with a typed error, not a crash" do
      assert_raise ArgumentError, ~r/not JSON-shaped/, fn ->
        Canonical.canonical_string(%{"side" => :sell})
      end

      assert_raise ArgumentError, ~r/not JSON-shaped/, fn ->
        Canonical.canonical_string(%{"leg" => {:buy, 100}})
      end
    end

    test "structs are refused as UNSUPPORTED(canonicalizer-scope)" do
      assert_raise ArgumentError, ~r/UNSUPPORTED\(canonicalizer-scope\)/, fn ->
        Canonical.canonical_string(%{"ts" => ~D[2026-10-03]})
      end
    end

    test "non-string/atom/integer map keys raise the typed ArgumentError, not FunctionClauseError" do
      assert_raise ArgumentError, ~r/binary, atom, or integer map keys/, fn ->
        Canonical.canonical_string(%{{1, 2} => "x"})
      end

      assert_raise ArgumentError, ~r/binary, atom, or integer map keys/, fn ->
        Canonical.canonical_string(%{self() => "x"})
      end
    end

    test "distinct map keys that canonicalize to the same JSON key are refused (identity collision)" do
      assert_raise ArgumentError, ~r/key collision/, fn ->
        Canonical.canonical_string(%{"a" => 1, a: 2})
      end

      assert_raise ArgumentError, ~r/key collision/, fn ->
        Canonical.canonical_string(%{1 => "x", "1" => "y"})
      end
    end

    test "invalid UTF-8 binary payloads are refused" do
      assert_raise ArgumentError, ~r/valid UTF-8/, fn ->
        Canonical.canonical_string(%{"raw" => <<0xFF, 0xFE>>})
      end
    end

    test "identity of empty payloads: all empty forms are deterministic and pairwise distinct" do
      # `nil` is a legal payload ("absent") and must never collide with present-empty forms.
      assert Canonical.identity(nil) == Canonical.identity(nil)

      empties = [nil, false, "", [], %{}]

      assert empties |> Enum.map(&Canonical.identity/1) |> Enum.uniq() |> length() ==
               length(empties),
             "empty payload forms must not collide on one identity"
    end
  end

  # ------------------------------------------------------------------
  # 2. Refusal vocabulary: one closed set, no drift
  # ------------------------------------------------------------------

  describe "refusal vocabulary closure" do
    test "SA2A production codes stay inside the closed set (drift guard against lib growth)" do
      for code <- Refusal.codes() do
        assert Refusals.in?(code),
               "SA2A.Refusal added #{inspect(code)} without registering it in " <>
                 "test/support/tokyo_depeg/refusals.ex"
      end
    end
  end

  # ------------------------------------------------------------------
  # 3. Mutant witnesses: two independent sabotage forms, both detected
  # ------------------------------------------------------------------

  describe "fencing mutant witnesses" do
    @n 200

    defp order_id(payload), do: "tdb-hard-" <> String.slice(Canonical.identity(payload), 0, 32)

    # The property the fencing court holds: exactly one executor across the barrage.
    defp property do
      fn subject ->
        case subject.run_barrage.(@n, order_id(%{"ts" => "hardening"})) do
          :pass -> :pass
          {:fail, _} -> {:fail, :fencing}
        end
      end
    end

    test "the real check-then-act mutant is DETECTED (first sabotage form)" do
      Chicago.assert_detected!(
        "claim-CAS exactly-once (hardening)",
        correct_cas_subject(),
        [
          {"naive check-then-act dedup (no CAS)",
           %{
             run_barrage: fn n, id ->
               BrokenFence.run_barrage(n, id, :"bfa_dedup_#{System.unique_integer([:positive])}")
             end
           }}
        ],
        property()
      )
    end

    test "the write-before-check mutant is DETECTED (second sabotage form, deterministic over-execution)" do
      Chicago.assert_detected!(
        "claim-CAS exactly-once (hardening)",
        correct_cas_subject(),
        [
          {"write-before-check dedup (act before claim)",
           %{
             run_barrage: fn n, id ->
               BrokenFence.run_barrage(
                 n,
                 id,
                 :"bfb_dedup_#{System.unique_integer([:positive])}",
                 :write_before_check
               )
             end
           }}
        ],
        property()
      )
    end

    test "the write-before-check mutant deterministically over-executes (not a timing artifact)" do
      # The first sabotage form can, on a quiet machine, accidentally pass.
      # The second form cannot: every task claims before checking, so
      # `executed == n` on every run.
      {:fail, executed} =
        BrokenFence.run_barrage(
          @n,
          order_id(%{"ts" => "wbc"}),
          :"wbc1_#{System.unique_integer([:positive])}",
          :write_before_check
        )

      assert executed > 1

      assert {:fail, ^executed} =
               BrokenFence.run_barrage(
                 @n,
                 order_id(%{"ts" => "wbc"}),
                 :"wbc2_#{System.unique_integer([:positive])}",
                 :write_before_check
               ),
             "over-execution must be deterministic across runs and tables"
    end
  end

  # The production-shaped subject, Chicago-real: a TRUE atomic claim using
  # `:ets.insert_new/2` (compare-and-swap). This is the same atomicity class the
  # durable Engine's `Store.Ets.claim/5` lease provides.
  defp correct_cas_subject do
    %{
      run_barrage: fn n, id ->
        table = :"hard_cas_dedup_#{System.unique_integer([:positive])}"
        :ets.new(table, [:named_table, :public, :set])

        results =
          1..n
          |> Enum.map(fn _i ->
            Task.async(fn ->
              if :ets.insert_new(table, {id, self()}) do
                {:ok, :executor}
              else
                {:ok, :replay}
              end
            end)
          end)
          |> Task.await_many(30_000)

        execs = Enum.count(results, &match?({:ok, :executor}, &1))
        if execs == 1, do: :pass, else: {:fail, execs}
      end
    }
  end
end
