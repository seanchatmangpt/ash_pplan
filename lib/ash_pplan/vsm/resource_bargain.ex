defmodule AshPPlan.VSM.ResourceBargain do
  @moduledoc "S3 resource bargain record: compute/token ceiling for a viable system. The ODRL policy URI is a reference only (not evaluated here); the cycle refuses S1 unless the bargain is :granted and unexpired. Mutations require an actor with role :s3."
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
    attribute :viable_system_id, :uuid, allow_nil?: false, public?: true
    attribute :odrl_policy_uri, :string, public?: true
    attribute :compute_ceiling, :integer, public?: true, constraints: [min: 1]
    attribute :token_budget, :integer, public?: true, constraints: [min: 1]
    attribute :expires_at_monotonic, :integer, public?: true

    attribute :status, :atom,
      default: :open,
      allow_nil?: false,
      public?: true,
      constraints: [one_of: [:open, :granted, :expired, :refused]]
  end

  def authority_ceiling, do: :construct
end
