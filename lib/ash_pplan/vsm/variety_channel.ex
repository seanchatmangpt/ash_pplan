defmodule AshPPlan.VSM.VarietyChannel do
  @moduledoc "Variety attenuator/amplifier between layers, gated by a SHACL shape reference."
  use Ash.Resource, domain: AshPPlan.VSM, data_layer: Ash.DataLayer.Ets

  actions do
    default_accept :*
    defaults [:read, :create]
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
    attribute :aimd_window, :integer, public?: true
    attribute :structural_hash, :string, public?: true
  end

  def authority_ceiling, do: :construct
end
