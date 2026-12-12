defmodule AshPPlan.SA2A.RefusalTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.SA2A.Refusal

  test "owner adapter refusals carry no authority" do
    assert %{code: :planner_refused, authority: :none} =
             Refusal.new(:planner_refused, :no_policy)
  end

  test "consumer-side consequence codes are not owner-side codes" do
    for code <- [:unknown_castle_edge_donor, :effect_claim_not_found] do
      assert_raise FunctionClauseError, fn -> Refusal.new(code) end
    end
  end
end
