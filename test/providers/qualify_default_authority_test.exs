defmodule AshPPlan.Providers.QualifyDefaultAuthorityTest do
  @moduledoc """
  V2611-078: an absent authority defaults to `:construct` (as `Resolver` does), so a
  provider whose ceiling sits below `:construct` refuses instead of skipping the check.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Providers.Qualify

  test "nil authority is checked as :construct against a lower provider ceiling" do
    assert {:error, {:authority_exceeds_ceiling, :construct}} =
             Qualify.check(%{capability: "File.Delete"}, %{}, ["File.Delete"], [], [], [
               :none,
               :observe
             ])
  end

  test "nil authority passes the default (full) ceiling" do
    assert :ok = Qualify.check(%{capability: "File.Delete"}, %{}, ["File.Delete"], [], [])
  end

  test "explicit authority within the ceiling still passes" do
    assert :ok =
             Qualify.check(
               %{capability: "File.Delete", authority: :observe},
               %{},
               ["File.Delete"],
               [],
               [],
               [
                 :none,
                 :observe
               ]
             )
  end
end
