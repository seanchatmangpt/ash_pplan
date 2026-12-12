defmodule AshPPlan.GraphLawBridgeTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.GraphLawBridge
  alias AshPPlan.Workflow.Model

  defp sample_workflow_model do
    {:ok, model} =
      Model.new(%{
        name: :board_briefing_saga,
        version: "1.0.0",
        goal: "verified_saga",
        tasks: [
          %{id: :observe, capability: "Repository.Observe", depends_on: []},
          %{id: :verify, capability: "Verification.Run", depends_on: [:observe]}
        ]
      })

    model
  end

  describe "unloaded fail-closed behavior" do
    test "available?/0 returns false when AshGraphLaw is not loaded" do
      refute GraphLawBridge.available?()
      refute GraphLawBridge.available?(graphlaw_module: AshPPlan.NonExistentGraphLaw)
    end

    @tag :slow
    test "capabilities/1 fails closed with {:error, {:unsupported, :ash_graphlaw}}" do
      assert {:error, {:unsupported, :ash_graphlaw}} = GraphLawBridge.capabilities()

      assert {:error, {:unsupported, :ash_graphlaw}} =
               GraphLawBridge.capabilities(graphlaw_module: AshPPlan.NonExistentGraphLaw)
    end

    test "verify_workflow/3 fails closed when unloaded" do
      assert {:error, {:unsupported, :ash_graphlaw}} =
               GraphLawBridge.verify_workflow(sample_workflow_model())
    end

    test "verify_standing/3 fails closed when unloaded" do
      assert {:error, {:unsupported, :ash_graphlaw}} =
               GraphLawBridge.verify_standing(%{run_id: "r1", standing: "ALIVE"})
    end

    test "verify_invariants/3 fails closed when unloaded" do
      assert {:error, {:unsupported, :ash_graphlaw}} =
               GraphLawBridge.verify_invariants("@prefix ex: <http://example.org/> .", [])
    end
  end
end
