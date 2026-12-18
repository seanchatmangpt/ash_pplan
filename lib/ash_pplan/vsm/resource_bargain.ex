defmodule AshPPlan.VSM.ResourceBargain.PositiveExpiry do
  @moduledoc false
  use Ash.Resource.Validation

  @impl true
  def validate(changeset, _opts, _ctx) do
    case Ash.Changeset.get_attribute(changeset, :expires_at_monotonic) do
      n when is_integer(n) ->
        :ok

      _ ->
        {:error,
         field: :expires_at_monotonic,
         message: "must be an integer (monotonic time, may be negative)"}
    end
  end
end

defmodule AshPPlan.VSM.ResourceBargain do
  @moduledoc "S3 resource bargain record: compute/token ceiling for a viable system. The ODRL policy URI is a reference only (not evaluated here); the cycle refuses S1 unless the bargain is :granted and unexpired. Mutations require an actor with role :s3."
  use Ash.Resource,
    domain: AshPPlan.VSM,
    data_layer: Ash.DataLayer.Ets,
    authorizers: [Ash.Policy.Authorizer]

  actions do
    defaults [:read, :destroy]

    create :create do
      primary? true

      accept [
        :viable_system_id,
        :odrl_policy_uri,
        :compute_ceiling,
        :token_budget,
        :expires_at_monotonic
      ]

      change set_attribute(:status, :open)
      validate AshPPlan.VSM.ResourceBargain.PositiveExpiry
    end

    update :grant do
      require_atomic? false
      accept []
      validate AshPPlan.VSM.ResourceBargain.PositiveExpiry
      validate attribute_equals(:status, :open), message: "only an :open bargain can be granted"
      change set_attribute(:status, :granted)
    end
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
