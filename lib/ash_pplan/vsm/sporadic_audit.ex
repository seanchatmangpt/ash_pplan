defmodule AshPPlan.VSM.SporadicAudit do
  @moduledoc """
  S3* sporadic audit record. `anti_vacuity_passed` and `p99_p50_ratio` are nil unless a real
  measurement supplies them; `verifier_wafer_hash` is a digest of the S1 result, not a verifier output. Authority ceiling :construct (observes, never actuates).

  Creation and reads require an actor with `role: :s3_star`; an actor claiming a
  ceiling other than `:construct` is refused by `AshPPlan.VSM.SporadicAudit.CeilingValidation`.
  """
  use Ash.Resource,
    domain: AshPPlan.VSM,
    data_layer: Ash.DataLayer.Ets,
    authorizers: [Ash.Policy.Authorizer]

  actions do
    defaults [:read]

    create :create do
      primary? true

      accept [
        :target_system_id,
        :verifier_wafer_hash,
        :anti_vacuity_passed,
        :p99_p50_ratio,
        :receipt_hash
      ]

      validate __MODULE__.CeilingValidation
    end
  end

  policies do
    policy action_type([:create, :read]) do
      authorize_if actor_attribute_equals(:role, :s3_star)
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :target_system_id, :uuid, allow_nil?: false, public?: true
    attribute :verifier_wafer_hash, :string, public?: true
    attribute :anti_vacuity_passed, :boolean, public?: true
    attribute :p99_p50_ratio, :float, public?: true
    attribute :receipt_hash, :string, public?: true
  end

  def authority_ceiling, do: :construct

  defmodule CeilingValidation do
    @moduledoc "Enforces the :construct authority ceiling on the creating actor."
    use Ash.Resource.Validation

    @impl true
    def validate(_changeset, _opts, context) do
      case context.actor do
        nil ->
          :ok

        %{} = a when not is_map_key(a, :ceiling) ->
          :ok

        %{ceiling: :construct} ->
          :ok

        _ ->
          {:error, field: :base, message: "authority ceiling for SporadicAudit is :construct"}
      end
    end
  end
end
