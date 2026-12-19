defmodule AshPPlan.POWL.VerifierTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.POWL

  test "sound models verify" do
    a = POWL.activity("a")
    b = POWL.activity("b")
    c = POWL.activity("c")
    d = POWL.activity("d")
    inner = POWL.choice("inner", [POWL.activity("b1"), POWL.activity("b2")])

    models = [
      POWL.sequence("s1", [POWL.choice("c1", [a, b]), POWL.choice("c2", [c, d])]),
      POWL.choice("c1", [POWL.sequence("s1", [a, b]), POWL.sequence("s2", [c, d])]),
      POWL.loop("l1", POWL.activity("body"), POWL.activity("redo")),
      POWL.partial_order("po", [a, inner, d], [{"a", "inner"}, {"inner", "d"}]),
      POWL.partial_order("po", [a, b], [])
    ]

    for model <- models, do: assert(POWL.Verifier.verify(model) == :ok)
  end

  test "unsound models are refused with exact cause and block details" do
    a = POWL.activity("a")
    b = POWL.activity("b")
    choice_c = POWL.choice("c", [POWL.activity("c1"), POWL.activity("c2")])
    d = POWL.activity("d")
    e = POWL.activity("e")

    assert {:error,
            %{
              reason: :non_separable_block,
              block: %{cause: :pt_handle_choice_interior, side: :in, node: "c"}
            }} =
             POWL.Verifier.verify(
               POWL.partial_order("po", [a, b, choice_c], [{"a", "c"}, {"b", "c"}])
             )

    assert {:error,
            %{
              reason: :non_separable_block,
              block: %{cause: :pt_handle_choice_interior, side: :out}
            }} =
             POWL.Verifier.verify(
               POWL.partial_order("po", [choice_c, d, e], [{"c", "d"}, {"c", "e"}])
             )

    assert {:error, %{reason: :non_separable_block, block: %{cause: :order_cycle}}} =
             POWL.Verifier.verify(POWL.partial_order("po", [a, b], [{"a", "b"}, {"b", "a"}]))

    assert {:error, %{reason: :non_separable_block, block: %{cause: :unknown_order_edge}}} =
             POWL.Verifier.verify(POWL.partial_order("po", [a], [{"a", "ghost"}]))

    assert {:error, %{reason: :unsupported_powl_shape}} = POWL.Verifier.verify("not a model")
  end

  test "normalization accepts wrapped and raw catalog plans" do
    plan = AshPPlan.plans() |> List.first()

    assert {:ok, %POWL.Node{operator: :partial_order}} =
             POWL.normalize(%{formalism: :powl, plan: plan})

    assert {:ok, %POWL.Node{}} = POWL.normalize(plan)
  end

  test "all catalog plans are sound" do
    for plan <- AshPPlan.plans() do
      assert POWL.Verifier.verify(plan) == :ok,
             "catalog plan #{plan.iri} failed POWL verification"
    end
  end
end
