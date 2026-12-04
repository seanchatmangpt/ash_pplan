defmodule AshPPlan.VSM.ResourceBargain do
  @moduledoc "S3 resource bargain: ODRL-policy-bounded compute/token ceiling for a viable system."
  use Ash.Resource, domain: AshPPlan.VSM, data_layer: Ash.DataLayer.Ets

  actions do
    default_accept :*
    defaults [:read, :create]
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :viable_system_id, :uuid, allow_nil?: false, public?: true
    attribute :odrl_policy_uri, :string, public?: true
    attribute :compute_ceiling, :integer, public?: true
    attribute :token_budget, :integer, public?: true
    attribute :expires_at_monotonic, :integer, public?: true

    attribute :status, :atom,
      default: :open,
      allow_nil?: false,
      public?: true,
      constraints: [one_of: [:open, :granted, :expired, :refused]]
  end

  def authority_ceiling, do: :construct
end
