defmodule AshPPlan.MirrorSim.KillRegistryPowlTest do
  @moduledoc """
  Mutation-killing courts for PR-01..04, PW-01/03/04/05, FO-06, RC-07
  (see test/support/mirror_sim/mutants_runtime.ex).
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.POWL
  alias AshPPlan.Providers.Registry
  alias AshPPlan.RuntimeContract.AuthorityGate

  describe "providers registry" do
    test "PR-01: seal records the module and reason in the sealed map" do
      reg = Registry.new([ProvA, ProvB]) |> Registry.seal(ProvA, :boom)
      assert reg.sealed == %{ProvA => :boom}
    end

    test "PR-02: seal removes the module from active providers" do
      reg = Registry.new([ProvA, ProvB]) |> Registry.seal(ProvA, :boom)
      assert Registry.providers(reg) == [ProvB]
      assert reg.generation == 1
    end

    test "PR-03: registering an already-present module keeps providers unique" do
      reg = Registry.new([ProvA]) |> Registry.register(ProvA)
      assert Registry.providers(reg) == [ProvA]
    end

    test "PR-04: sealing a non-member is a no-op (no sealed entry, no generation bump)" do
      base = Registry.new([ProvA])
      reg = Registry.seal(base, ProvZ, :boom)
      assert reg == base
      assert reg.sealed == %{}
      assert reg.generation == 0
    end

    test "PR-01 alt: sealing two modules keeps both reasons (accumulate, not replace)" do
      reg =
        Registry.new([ProvA, ProvB, ProvC])
        |> Registry.seal(ProvA, :r1)
        |> Registry.seal(ProvB, :r2)

      assert reg.sealed == %{ProvA => :r1, ProvB => :r2}
      assert Registry.providers(reg) == [ProvC]
      assert reg.generation == 2
    end

    test "PR-02 alt: sealing the second/last provider removes that one, first remains" do
      base = Registry.new([ProvA, ProvB, ProvC])
      assert Registry.providers(Registry.seal(base, ProvB, :x)) == [ProvA, ProvC]
      assert Registry.providers(Registry.seal(base, ProvC, :x)) == [ProvA, ProvB]
    end

    test "PR-03 alt: re-registering a sealed module clears sealed and bumps generation" do
      sealed = Registry.new([ProvA, ProvB]) |> Registry.seal(ProvA, :boom)
      assert sealed.generation == 1

      reg = Registry.register(sealed, ProvA)
      assert reg.sealed == %{}
      assert reg.generation == 2
      assert Registry.providers(reg) == [ProvB, ProvA]

      # registering a still-present module also bumps generation
      assert Registry.register(reg, ProvA).generation == 3
    end

    test "PR-04 alt: re-sealing a sealed module and sealing a never-seen one are no-ops" do
      sealed = Registry.new([ProvA, ProvB]) |> Registry.seal(ProvA, :first)

      again = Registry.seal(sealed, ProvA, :second)
      assert again == sealed
      assert again.sealed == %{ProvA => :first}
      assert again.generation == 1

      unseen = Registry.seal(sealed, ProvZ, :nope)
      assert unseen == sealed
      refute Map.has_key?(unseen.sealed, ProvZ)
    end
  end

  describe "POWL" do
    test "PW-01: bare integer 0 and non-zero indices normalize, operator is :choice_graph" do
      node = POWL.choice_graph("cg", [POWL.activity("a")], [{:start, 0}, {0, :end}])
      assert node.edges == [{:start, {:child, 0}}, {{:child, 0}, :end}]

      multi =
        POWL.choice_graph(
          "cg",
          [POWL.activity("a"), POWL.activity("b"), POWL.activity("c")],
          [{:start, 0}, {2, :end}, {1, 2}]
        )

      assert multi.operator == :choice_graph

      assert multi.edges == [
               {:start, {:child, 0}},
               {{:child, 2}, :end},
               {{:child, 1}, {:child, 2}}
             ]
    end

    test "PW-03: dangling-source edges are refused fail-closed; valid edges keep step order" do
      plan = %{
        steps: [
          %{iri: "a", label: "a", predecessors: []},
          %{iri: "b", label: "b", predecessors: ["ghost", "a"]},
          %{iri: "c", label: "c", predecessors: ["ghost2", "b", "a"]}
        ]
      }

      assert {:error, %{reason: :unknown_predecessor, edge: {"ghost", "b"}}} =
               POWL.normalize(plan)

      valid = %{
        steps: [
          %{iri: "a", label: "a", predecessors: []},
          %{iri: "b", label: "b", predecessors: ["a"]},
          %{iri: "c", label: "c", predecessors: ["b", "a"]}
        ]
      }

      assert {:ok, node} = POWL.normalize(valid)
      assert node.order_edges == [{"a", "b"}, {"b", "c"}, {"a", "c"}]
      assert node.operator == :partial_order
    end

    test "PW-04: empty-steps id is po_empty and non-word runs collapse to one underscore" do
      assert {:ok, empty} = POWL.normalize(%{steps: []})
      assert empty.id == "po_empty"

      assert {:ok, node} =
               POWL.normalize(%{steps: [%{iri: "my step!!x-y", label: "l", predecessors: []}]})

      assert node.id == "po_my_step_x_y"

      assert {:ok, labelled} =
               POWL.normalize(%{steps: [%{label: "do  it, now", predecessors: []}]})

      assert labelled.id == "po_do_it_now"
    end

    test "PW-05: loop operator is :loop and children are ordered [body, redo]" do
      node = POWL.loop("l", POWL.activity("body"), POWL.activity("redo"))
      assert node.operator == :loop
      assert Enum.map(node.children, & &1.id) == ["body", "redo"]
    end
  end

  describe "FOND" do
    test "FO-06: missing policy entry at initial or reachable non-goal state is refused" do
      {:ok, d1} = FOND.new(%{a: %{go: [:g]}}, [:g])

      assert {:error, %{reason: :missing_policy_action, state: :a}} =
               FOND.validate_policy(d1, %{}, :a, :strong)

      {:ok, d2} = FOND.new(%{a: %{go: [:b]}, b: %{go: [:g]}}, [:g])

      assert {:error, %{reason: :missing_policy_action, state: :b}} =
               FOND.validate_policy(d2, %{a: :go}, :a, :strong)

      assert {:ok, _} = FOND.validate_policy(d2, %{a: :go, b: :go}, :a, :strong)
    end
  end

  describe "runtime contract authority gate" do
    test "RC-07: missing action or non-map input refuses as :missing_action" do
      for input <- [%{}, nil, "CONSTRUCT", [action: "CONSTRUCT"], 42, :construct] do
        assert AuthorityGate.authorize(input) == {:error, {:refused, :authority, :missing_action}}
      end

      # Real behavior: an action key without a policy hits the second clause, which
      # echoes the action (not :missing_action). Only the third clause is mutated.
      assert AuthorityGate.authorize(%{action: "CONSTRUCT"}) ==
               {:error, {:refused, :authority, "CONSTRUCT"}}

      for bad_policy <- [false, true, nil, "", "   ", %{}] do
        assert AuthorityGate.authorize(%{action: "CONSTRUCT", policy: bad_policy}) ==
                 {:error, {:refused, :authority, "CONSTRUCT"}}
      end
    end
  end
end
