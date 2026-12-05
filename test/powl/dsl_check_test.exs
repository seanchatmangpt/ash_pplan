# SPDX-License-Identifier: Apache-2.0
defmodule AshPPlan.POWL.Dsl.CheckTest do
  use ExUnit.Case, async: true

  doctest AshPPlan.POWL.Dsl.Check

  alias AshPPlan.POWL
  alias AshPPlan.POWL.Dsl.Check
  alias AshPPlan.POWL.Verifier

  @diamond [{:start, :a}, {:start, :b}, {:a, :halt}, {:b, :halt}]
  @malformed {:error, %{reason: :malformed, nodes: []}}

  describe "positive controls" do
    test "partial_order DAG" do
      assert Check.separability(:partial_order, [{:a, :b}, {:b, :c}, {:a, :c}]) == :ok
    end

    test "choice_graph diamond" do
      assert Check.separability(:choice_graph, @diamond) == :ok
    end

    test "loop body/redo" do
      assert Check.separability(:loop, [{:do, :redo}]) == :ok
    end

    test "duplicate edges in a DAG are accepted (partial_order and choice_graph)" do
      assert Check.separability(:partial_order, [{:a, :b}, {:a, :b}]) == :ok
      assert Check.separability(:choice_graph, [{:start, :halt}, {:start, :halt}]) == :ok
    end

    test "multi-component partial_order DAG" do
      assert Check.separability(:partial_order, [{:a, :b}, {:c, :d}]) == :ok
    end

    test "saga with every side-effecting step reversible" do
      steps = [%{name: :pay, side_effecting?: true, inverse: :refund}]
      assert Check.saga(true, steps) == :ok
    end
  end

  describe "falsifiers: exact reason and exact nodes" do
    test "reflexive_edge" do
      assert Check.separability(:partial_order, [{:b, :c}, {:a, :a}]) ==
               {:error, %{reason: :reflexive_edge, nodes: [:a]}}
    end

    test "cyclic_partial_order" do
      assert Check.separability(:partial_order, [{:a, :b}, {:b, :c}, {:c, :a}]) ==
               {:error, %{reason: :cyclic_partial_order, nodes: [:a, :b, :c]}}
    end

    test "cycle component beside an acyclic component names only the cycle" do
      assert Check.separability(:partial_order, [{:a, :b}, {:c, :d}, {:d, :c}]) ==
               {:error, %{reason: :cyclic_partial_order, nodes: [:c, :d]}}
    end

    test "duplicate edges do not hide a cycle" do
      assert Check.separability(:partial_order, [{:a, :b}, {:a, :b}, {:b, :a}]) ==
               {:error, %{reason: :cyclic_partial_order, nodes: [:a, :b]}}
    end

    test "bad_start: source other than :start (near-miss: diamond compiles)" do
      assert Check.separability(:choice_graph, @diamond) == :ok

      assert Check.separability(:choice_graph, [{:s, :a}, {:a, :halt}]) ==
               {:error, %{reason: :bad_start, nodes: [:s]}}
    end

    test "bad_start: second source in a separate component" do
      assert Check.separability(:choice_graph, [{:start, :halt}, {:x, :y}]) ==
               {:error, %{reason: :bad_start, nodes: [:x]}}
    end

    test "bad_start: edge into :start" do
      assert Check.separability(:choice_graph, [{:start, :a}, {:a, :halt}]) == :ok

      assert Check.separability(:choice_graph, [{:start, :a}, {:a, :halt}, {:a, :start}]) ==
               {:error, %{reason: :bad_start, nodes: [:start]}}
    end

    test "bad_end: extra sink (near-miss: same graph without the extra sink compiles)" do
      assert Check.separability(:choice_graph, [{:start, :a}, {:a, :halt}]) == :ok

      assert Check.separability(:choice_graph, [{:start, :a}, {:a, :halt}, {:a, :z}]) ==
               {:error, %{reason: :bad_end, nodes: [:z]}}
    end

    test "bad_end: edge out of :halt" do
      assert Check.separability(:choice_graph, [{:start, :a}, {:a, :halt}]) == :ok

      assert Check.separability(:choice_graph, [{:start, :a}, {:a, :halt}, {:halt, :a}]) ==
               {:error, %{reason: :bad_end, nodes: [:halt]}}
    end

    test "cyclic_choice_graph names exactly the cycle members, not downstream :halt" do
      edges = [{:start, :a}, {:a, :b}, {:b, :a}, {:b, :halt}]

      assert Check.separability(:choice_graph, edges) ==
               {:error, %{reason: :cyclic_choice_graph, nodes: [:a, :b]}}
    end

    test "bad_loop: empty edges (near-miss: [{:do, :redo}] compiles)" do
      assert Check.separability(:loop, [{:do, :redo}]) == :ok

      assert Check.separability(:loop, []) ==
               {:error, %{reason: :bad_loop, nodes: [:do, :redo]}}
    end

    test "bad_loop: redo-only edge lacks the body edge" do
      assert Check.separability(:loop, [{:redo, :do}]) ==
               {:error, %{reason: :bad_loop, nodes: [:do, :redo]}}
    end

    test "bad_loop: foreign node and reflexive edge" do
      assert Check.separability(:loop, [{:do, :redo}, {:redo, :x}]) ==
               {:error, %{reason: :bad_loop, nodes: [:redo, :x]}}

      assert Check.separability(:loop, [{:do, :redo}, {:do, :do}]) ==
               {:error, %{reason: :bad_loop, nodes: [:do]}}
    end

    test "malformed non-list" do
      assert Check.separability(:partial_order, :nope) == @malformed
    end

    test "missing_undo lists side-effecting steps without inverse, sorted" do
      steps = [
        %{name: :z, side_effecting?: true, inverse: nil},
        %{name: :m, side_effecting?: false, inverse: nil},
        %{name: :b, side_effecting?: true, inverse: nil},
        %{name: :ok, side_effecting?: true, inverse: :undo_ok}
      ]

      assert Check.saga(true, steps) == {:error, %{reason: :missing_undo, nodes: [:b, :z]}}
    end

    test "saga duplicate names are reported once" do
      steps = [
        %{name: :pay, side_effecting?: true, inverse: nil},
        %{name: :pay, side_effecting?: true, inverse: nil}
      ]

      assert Check.saga(true, steps) == {:error, %{reason: :missing_undo, nodes: [:pay]}}
    end
  end

  describe "saga reversible? control vs falsifier" do
    @steps [%{name: :pay, side_effecting?: true, inverse: nil}]

    test "reversible?: false accepts (control)" do
      assert Check.saga(false, @steps) == :ok
    end

    test "reversible?: true refuses (falsifier)" do
      assert Check.saga(true, @steps) == {:error, %{reason: :missing_undo, nodes: [:pay]}}
    end
  end

  describe "mutant sweep" do
    test "every ring of length 2..7 is rejected as cyclic, 6 mutants" do
      mutants =
        for n <- 2..7 do
          names = Enum.map(1..n, &:"n#{&1}")
          edges = Enum.zip(names, tl(names) ++ [hd(names)])
          {names, edges}
        end

      assert length(mutants) == 6

      for {names, edges} <- mutants do
        assert Check.separability(:partial_order, edges) ==
                 {:error, %{reason: :cyclic_partial_order, nodes: Enum.sort(names)}}
      end
    end

    test "every reflexive mutant is rejected with its node, 4 mutants" do
      mutants = for x <- [:a, :b, :c, :d], do: {x, [{:a, :b}, {x, x}]}
      assert length(mutants) == 4

      for {x, edges} <- mutants do
        assert Check.separability(:partial_order, edges) ==
                 {:error, %{reason: :reflexive_edge, nodes: [x]}}
      end
    end
  end

  describe "malformed inputs never raise" do
    test "each malformed input yields exactly :malformed" do
      inputs = [
        {:partial_order, :atom},
        {:partial_order, %{}},
        {:partial_order, [{:a, :b, :c}]},
        {:partial_order, [{:a, :b} | :tail]},
        {:choice_graph, [:x]},
        {:choice_graph, [{:start, :halt} | {:start, :halt}]},
        {:loop, [[:a, :b]]},
        {:loop, [{:do, :redo} | :tail]},
        {:bogus_kind, [{:a, :b}]},
        {:bogus_kind, :nope}
      ]

      for {kind, edges} <- inputs do
        assert Check.separability(kind, edges) == @malformed
      end
    end

    test "saga malformed steps yield exactly :malformed" do
      assert Check.saga(true, :nope) == @malformed
      assert Check.saga(false, :nope) == @malformed
      assert Check.saga(:maybe, []) == @malformed
      assert Check.saga(true, [:not_a_map]) == @malformed
      assert Check.saga(true, [%{name: :a, side_effecting?: :yes, inverse: nil}]) == @malformed

      improper = [%{name: :a, side_effecting?: false, inverse: nil} | :tail]
      assert Check.saga(true, improper) == @malformed
      assert Check.saga(false, improper) == @malformed
    end
  end

  describe "differential vs Verifier on choice_graph" do
    test "acyclic diamond agrees" do
      model =
        POWL.choice_graph("d1", [POWL.activity("a"), POWL.activity("b")], [
          {:start, {:child, 0}},
          {:start, {:child, 1}},
          {{:child, 0}, :end},
          {{:child, 1}, :end}
        ])

      assert Verifier.verify(model) == :ok
      assert Check.separability(:choice_graph, @diamond) == :ok
    end

    test "cyclic graph agrees on refusal" do
      model =
        POWL.choice_graph("d2", [POWL.activity("a"), POWL.activity("b")], [
          {:start, {:child, 0}},
          {{:child, 0}, {:child, 1}},
          {{:child, 1}, {:child, 0}},
          {{:child, 1}, :end}
        ])

      assert {:error, %{reason: :cyclic_choice_graph}} = Verifier.verify(model)

      assert {:error, %{reason: :cyclic_choice_graph}} =
               Check.separability(:choice_graph, [
                 {:start, :a},
                 {:a, :b},
                 {:b, :a},
                 {:b, :halt}
               ])
    end
  end
end
