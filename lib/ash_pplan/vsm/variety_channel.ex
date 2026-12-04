defmodule AshPPlan.VSM.VarietyChannel do
  @moduledoc "Variety attenuator/amplifier between layers, gated by a SHACL shape reference."
  use Ash.Resource,
    domain: AshPPlan.VSM,
    data_layer: Ash.DataLayer.Ets,
    authorizers: [Ash.Policy.Authorizer]

  actions do
    default_accept :*
    defaults [:read, :create, :destroy]
  end

  policies do
    policy action_type([:create, :update, :destroy]) do
      authorize_if actor_attribute_equals(:role, :s3)
    end

    policy action_type(:read) do
      authorize_if actor_attribute_equals(:role, :s3)
      authorize_if actor_attribute_equals(:role, :s3_star)
      authorize_if actor_attribute_equals(:role, :s5)
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :direction, :atom,
      allow_nil?: false,
      public?: true,
      constraints: [one_of: [:attenuate, :amplify]]

    attribute :source_layer, :string, public?: true
    attribute :target_layer, :string, public?: true
    attribute :shacl_gate_ref, :string, public?: true
    attribute :aimd_window, :integer, public?: true, constraints: [min: 1]
    attribute :structural_hash, :string, public?: true
  end

  def authority_ceiling, do: :construct
end
