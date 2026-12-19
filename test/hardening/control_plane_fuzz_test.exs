defmodule AshPPlan.ControlPlaneFuzzTest do
  @moduledoc """
  Hardening court for `AshPPlan.ControlPlane`: garbage inputs return typed
  values and composed views preserve closed contracted key sets.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.ControlPlane

  @garbage [
    nil,
    :foo,
    "garbage",
    "",
    [],
    [:a, :b],
    [%{resource: nil}],
    %{},
    %{resource: nil},
    %{actions: [:boom]},
    12,
    3.14,
    true,
    false,
    {:tuple, :input}
  ]

  @descriptor_keys MapSet.new([
                     :name,
                     :type,
                     :primary?,
                     :public?,
                     :transaction?,
                     :upsert?,
                     :require_atomic?,
                     :touches_resources,
                     :arguments
                   ])

  @link_keys MapSet.put(@descriptor_keys, :state_transition?)

  @closure_keys MapSet.new([
                  :hierarchical_process_semantics?,
                  :nondeterministic_policy_validation?,
                  :semantic_reactor_execution?,
                  :durable_continuation_contract?,
                  :persistent_resource_lifecycle?,
                  :lifecycle_policy_preflight?,
                  :lifecycle_atomic_transition?,
                  :lifecycle_possible_next_states?,
                  :timer_dispatch?
                ])

  @authority_keys MapSet.new([
                    :domain_state,
                    :lifecycle_legality,
                    :timer_dispatch,
                    :saga_execution,
                    :policy_validation,
                    :semantic_compilation,
                    :continuation_admission,
                    :control_plane_observation
                  ])

  describe "typed refusals" do
    test "describe/1 distinguishes non-atoms from nil/unknown atoms and is repeatable" do
      for input <- [self() | @garbage] do
        expected =
          if is_atom(input), do: :not_an_ash_resource, else: :invalid_resource

        assert {:error, %{reason: ^expected, resource: ^input}} = ControlPlane.describe(input)
      end

      assert ControlPlane.describe(%{resource: nil}) == ControlPlane.describe(%{resource: nil})
    end

    test "action_catalog/1 returns [] for garbage and non-DSL atoms" do
      for input <- [self(), :nope, NoSuch.ControlPlaneModule | @garbage] do
        assert ControlPlane.action_catalog(input) == []
      end
    end
  end

  describe "composed-view invariants" do
    test "real resource descriptors, links, and uniqueness conform to closed contracts" do
      assert {:ok, plane} = ControlPlane.describe(AshPPlan.ControlPlaneIntegrationResource)
      assert plane.resource == AshPPlan.ControlPlaneIntegrationResource

      for action <- plane.actions do
        assert MapSet.new(Map.keys(action)) == @descriptor_keys
      end

      for link <- plane.action_links do
        assert MapSet.new(Map.keys(link)) == @link_keys
      end

      names = Enum.map(plane.actions, & &1.name)
      assert Enum.uniq(names) == names

      assert {:error, %{reason: :invalid_resource}} = ControlPlane.describe(plane)
      assert ControlPlane.action_catalog(plane) == []
    end

    test "closure and authority keys are closed sets across available and minimal surfaces" do
      for resource <- [
            AshPPlan.ControlPlaneIntegrationResource,
            AshPPlan.DescriptorFixtures.PlainResource,
            AshPPlan.DescriptorFixtures.MinimalLifecycle
          ] do
        assert {:ok, plane} = ControlPlane.describe(resource)
        assert MapSet.new(Map.keys(plane.closure)) == @closure_keys
        assert MapSet.new(Map.keys(plane.authority)) == @authority_keys
      end
    end
  end
end
