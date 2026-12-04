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
    attribute :recursion_level, :integer, default: 0, allow_nil?: false, public?: true
    attribute :parent_system_id, :uuid, public?: true
    attribute :powl2_plan_ref, :string, public?: true
    attribute :receipt_hash, :string, public?: true
  end

  @doc "Authority ceiling (SELECT < CONSTRUCT < DO)."
  def authority_ceiling, do: :do
end
