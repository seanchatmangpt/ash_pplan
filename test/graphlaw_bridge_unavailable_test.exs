defmodule AshPPlan.GraphLawBridgeAvailableBranchTest.EchoEngine do
  @moduledoc false
  # Hand-written real implementation of the AshGraphLaw interface (law/3,
  # capabilities/1). AshGraphLaw is not a dependency of ash_pplan, so the
  # available? branch is driven through this engine via :graphlaw_module.
  def law(data, steps, opts), do: {:ok, %{data: data, steps: steps, opts: opts}}
  def capabilities(opts), do: {:ok, %{engine: :echo, opts: opts}}
end

defmodule AshPPlan.GraphLawBridgeAvailableBranchTest.LawlessEngine do
  @moduledoc false
  def capabilities(_opts), do: {:ok, %{}}
end

defmodule AshPPlan.GraphLawBridgeAvailableBranchTest do
  use ExUnit.Case, async: true

  alias AshPPlan.GraphLawBridge
  alias AshPPlan.GraphLawBridgeAvailableBranchTest.{EchoEngine, LawlessEngine}
  alias AshPPlan.Workflow.Model

  @unsupported {:error, {:unsupported, :ash_graphlaw}}

  defp model do
    {:ok, m} =
      Model.new(%{
        name: :board_briefing_saga,
        version: "1.0.0",
        goal: "verified \"saga\"",
        tasks: [
          %{id: :observe, capability: "Repository.Observe", depends_on: []},
          %{id: :verify, capability: "Verification.Run", depends_on: [:observe]}
        ]
      })

    m
  end

  test "available? is true only for a loaded module exporting law/3" do
    assert GraphLawBridge.available?(graphlaw_module: EchoEngine)
    refute GraphLawBridge.available?(graphlaw_module: LawlessEngine)
    refute GraphLawBridge.available?(graphlaw_module: AshPPlan.NoSuchEngine)
  end

  test "capabilities dispatches and strips :graphlaw_module from opts" do
    assert {:ok, %{engine: :echo, opts: [timeout: 5]}} =
             GraphLawBridge.capabilities(graphlaw_module: EchoEngine, timeout: 5)

    assert @unsupported = GraphLawBridge.capabilities(graphlaw_module: AshPPlan.NoSuchEngine)
  end

  test "verify_invariants passes data, steps, and stripped opts through" do
    assert {:ok, %{data: "ttl", steps: [%{"op" => "x"}], opts: [timeout: 9]}} =
             GraphLawBridge.verify_invariants("ttl", [%{"op" => "x"}],
               graphlaw_module: EchoEngine,
               timeout: 9
             )

    assert @unsupported =
             GraphLawBridge.verify_invariants("ttl", [], graphlaw_module: LawlessEngine)
  end

  test "verify_workflow renders turtle and uses default workflow steps" do
    assert {:ok, %{data: ttl, steps: steps, opts: []}} =
             GraphLawBridge.verify_workflow(model(), GraphLawBridge.default_workflow_steps(),
               graphlaw_module: EchoEngine
             )

    assert steps == [%{"op" => "validate", "profile" => "ash_pplan_workflow"}]
    assert ttl =~ "pplan:wf_board_briefing_saga a pplan:Plan"
    assert ttl =~ ~s(ashp:goal "verified \\"saga\\"")
    assert ttl =~ ~s(ashp:version "1.0.0")
    assert ttl =~ "pplan:task_observe a pplan:Step"
    assert ttl =~ ~s(ashp:capability "verification.Run")
    assert ttl =~ "pplan:isPrecededBy pplan:task_observe"
  end

  test "verify_workflow surfaces model errors before dispatch" do
    assert {:error, _} =
             GraphLawBridge.verify_workflow(%{not: :a_workflow}, [],
               graphlaw_module: EchoEngine
             )
  end

  test "verify_standing renders explicit standing and default steps" do
    assert {:ok, %{data: ttl, steps: steps}} =
             GraphLawBridge.verify_standing(
               %{run_id: "r-1", standing: "ALIVE"},
               GraphLawBridge.default_standing_steps(),
               graphlaw_module: EchoEngine
             )

    assert steps == [%{"op" => "validate", "profile" => "ash_pplan_standing"}]
    assert ttl =~ "ashp:run_r_1 a ashp:StandingRun"
    assert ttl =~ ~s(ashp:standing "ALIVE")
  end

  test "verify_standing is unsupported when the engine lacks law/3" do
    assert @unsupported =
             GraphLawBridge.verify_standing(%{run_id: "r"}, [], graphlaw_module: LawlessEngine)
  end
end
