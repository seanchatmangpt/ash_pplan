defmodule AshPPlan.MirrorSim.MutantsWorkflowTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.MirrorSim.MutantsWorkflow, as: M

  test "apply_mutant refuses a missing or ambiguous anchor" do
    spec = %{id: "X", anchor: "zz", replacement: "y"}
    assert_raise ArgumentError, fn -> M.apply_mutant("abc", spec) end
    assert_raise ArgumentError, fn -> M.apply_mutant("zz zz", spec) end
    assert M.apply_mutant("a zz b", spec) == "a y b"
  end
end
