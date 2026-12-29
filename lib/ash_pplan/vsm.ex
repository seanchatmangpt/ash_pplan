defmodule AshPPlan.VSM do
  @moduledoc """
  Viable System Model control-plane domain (L0). ETS data layer only; lifecycle legality is
  owned by AshStateMachine; orchestration by Reactor (`AshPPlan.VSM.Reactors.HomeostaticCycle`).
  Authority ceiling for audit/interrupt resources is `:construct`.
  """
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshPPlan.VSM.ViableSystem
    resource AshPPlan.VSM.VarietyChannel
    resource AshPPlan.VSM.ResourceBargain
    resource AshPPlan.VSM.SporadicAudit
    resource AshPPlan.VSM.AlgedonicInterrupt
  end
end

defmodule AshPPlan.VSM.ViableSystem do
  @moduledoc "A recursive viable system (S1..S5 unit). Lifecycle: dark_nominal | attenuating | quarantined_dark | t0_lit."
  use Ash.Resource,
    domain: AshPPlan.VSM,
    data_layer: Ash.DataLayer.Ets,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  state_machine do
    state_attribute :state
    initial_states [:dark_nominal]
    default_initial_state :dark_nominal

    transitions do
      transition :attenuate, from: :dark_nominal, to: :attenuating
      transition :quarantine, from: :attenuating, to: :quarantined_dark
      transition :settle, from: :attenuating, to: :dark_nominal
      transition :recover, from: :quarantined_dark, to: :dark_nominal
      transition :light_t0, from: :dark_nominal, to: :t0_lit
      transition :darken, from: :t0_lit, to: :dark_nominal
    end
  end

  actions do
    default_accept [
      :uri,
      :recursion_level,
      :parent_system_id,
      :powl2_plan_ref,
      :receipt_hash
    ]

    defaults [:read, :create]

    update :attenuate do
      require_atomic? false
      change transition_state(:attenuating)
    end

    update :quarantine do
      require_atomic? false
      change transition_state(:quarantined_dark)
    end

    update :settle do
      require_atomic? false
      change transition_state(:dark_nominal)
    end

    update :recover do
      require_atomic? false
      change transition_state(:dark_nominal)
    end

    update :light_t0 do
      require_atomic? false
      change transition_state(:t0_lit)
    end

    update :darken do
      require_atomic? false
      change transition_state(:dark_nominal)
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
    attribute :uri, :string, allow_nil?: false, public?: true

    attribute :recursion_level, :integer,
      default: 0,
      allow_nil?: false,
      public?: true,
      constraints: [min: 0]

    attribute :parent_system_id, :uuid, public?: true
    attribute :powl2_plan_ref, :string, public?: true
    attribute :receipt_hash, :string, public?: true
  end

  @doc "Authority ceiling (SELECT < CONSTRUCT < DO)."
  def authority_ceiling, do: :do
end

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

    update :expire do
      require_atomic? false
      accept []

      validate attribute_in(:status, [:open, :granted]),
        message: "only an :open or :granted bargain can be expired"

      change set_attribute(:status, :expired)
    end

    update :refuse do
      require_atomic? false
      accept []

      validate attribute_equals(:status, :open),
        message: "only an :open bargain can be refused"

      change set_attribute(:status, :refused)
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

defmodule AshPPlan.VSM.SporadicAudit do
  @moduledoc """
  S3* sporadic audit record. `anti_vacuity_passed` and `p99_p50_ratio` are nil unless a real
  measurement supplies them; `verifier_wafer_hash` is a digest of the S1 result, not a verifier output. Authority ceiling :construct (observes, never actuates).

  Creation and reads require an actor with `role: :s3_star`; `nil`/non-map actors and actors
  claiming a ceiling other than `:construct` are refused by
  `AshPPlan.VSM.SporadicAudit.CeilingValidation`.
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
          # Defer missing-actor rejection to resource policies (%Ash.Error.Forbidden{}).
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

defmodule AshPPlan.VSM.AlgedonicInterrupt do
  @moduledoc """
  Dark Cockpit T0 settlement signal to S5. Lifecycle: t0_settled -> acknowledged.
  `:admit` validates `vsm:T0SettlementShape` (see `ontology/ontology.ttl`: rail, amount >= 1.0,
  acceptance receipt hex, required crcb receipt hex).
  """
  use Ash.Resource,
    domain: AshPPlan.VSM,
    data_layer: Ash.DataLayer.Ets,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  alias AshPPlan.VSM.AlgedonicInterrupt.Mint

  defmodule ValidMac do
    @moduledoc false
    use Ash.Policy.SimpleCheck
    alias AshPPlan.VSM.AlgedonicInterrupt.Mint

    @impl true
    def describe(_), do: "create carries a t0_mac sealing its attribute values"

    @impl true
    def match?(_actor, %{subject: %Ash.Changeset{} = cs}, _opts) do
      attrs =
        Map.new(
          [:settlement_rail, :settled_amount_usd, :acceptance_receipt_hex, :crcb_receipt_hex],
          &{&1, Ash.Changeset.get_attribute(cs, &1)}
        )

      Mint.valid?(attrs, get_in(cs.context, [:shared, :t0_mac]))
    end

    def match?(_, _, _), do: false
  end

  policies do
    policy action_type(:read) do
      authorize_if actor_attribute_equals(:role, :s5)
    end

    policy action_type(:create) do
      authorize_if ValidMac
    end

    policy action(:acknowledge) do
      authorize_if actor_attribute_equals(:role, :s5)
    end
  end

  @rails ["azure_macc_private_offer", "wawf_dfas_eft", "commercial_subcontract_po"]
  @sha512_prefixed ~r/\Asha512:(?!0{128}\z)[a-f0-9]{128}\z/

  state_machine do
    state_attribute :state
    initial_states [:t0_settled]
    default_initial_state :t0_settled

    transitions do
      transition :acknowledge, from: :t0_settled, to: :acknowledged
    end
  end

  actions do
    defaults [:read]

    create :admit do
      accept [:settlement_rail, :settled_amount_usd, :acceptance_receipt_hex, :crcb_receipt_hex]

      validate attribute_in(:settlement_rail, @rails)
      validate compare(:settled_amount_usd, greater_than_or_equal_to: Decimal.new("1.0"))
      validate match(:acceptance_receipt_hex, @sha512_prefixed)
      validate match(:crcb_receipt_hex, @sha512_prefixed)
    end

    update :acknowledge do
      require_atomic? false
      change transition_state(:acknowledged)
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :settlement_rail, :string, allow_nil?: false, public?: true

    attribute :settled_amount_usd, :decimal,
      allow_nil?: false,
      public?: true,
      constraints: [min: Decimal.new("1.0")]

    attribute :acceptance_receipt_hex, :string, allow_nil?: false, public?: true
    attribute :crcb_receipt_hex, :string, allow_nil?: false, public?: true
  end

  @doc """
  Single admit entry point. Requires an `{:open, _}` gate verdict tuple; any other verdict is
  refused before sealing.

  Note: this function checks only the `{:open, _}` tuple shape (no external `TwoPortGate` module
  exists in this repository) and does not transition any `ViableSystem`.
  """
  @spec admit(map(), term()) :: {:ok, struct()} | {:error, term()}
  def admit(attrs, {:open, _} = gate_verdict) when is_map(attrs) do
    case Mint.seal_for_admit(Mint.admit_token(attrs, gate_verdict)) do
      {:ok, mac} ->
        result =
          Ash.create(__MODULE__, attrs, action: :admit, context: %{shared: %{t0_mac: mac}})

        result

      {:error, _} = err ->
        err
    end
  end

  def admit(_attrs, _verdict), do: {:error, :gate_not_open}

  def authority_ceiling, do: :construct
end
