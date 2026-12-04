defmodule AshPPlan.VSM.AlgedonicInterrupt do
  @moduledoc """
  Dark Cockpit T0 settlement signal to S5. Lifecycle: t0_settled -> acknowledged.
  `:admit` validates vsm:T0SettlementShape (rail, amount >= 1.0, acceptance receipt hex,
  required crcb receipt hex).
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

  defmodule InternalRead do
    @moduledoc false
    use Ash.Policy.SimpleCheck

    @impl true
    def describe(_), do: "read carries t0_turnstile_internal shared context"

    @impl true
    def match?(_actor, %{subject: %{context: ctx}}, _opts),
      do: get_in(ctx, [:shared, :t0_turnstile_internal]) == true

    def match?(_, _, _), do: false
  end

  policies do
    policy action_type(:read) do
      authorize_if actor_attribute_equals(:role, :s5)
      authorize_if InternalRead
    end

    policy action_type(:create) do
      authorize_if ValidMac
    end

    policy action(:acknowledge) do
      authorize_if actor_attribute_equals(:role, :s5)
    end
  end

  @rails ["azure_macc_private_offer", "wawf_dfas_eft", "commercial_subcontract_po"]
  @hex64 ~r/\A[a-f0-9]{64}\z/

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
      validate match(:acceptance_receipt_hex, @hex64)
      validate match(:crcb_receipt_hex, @hex64)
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
  Single admit entry point. Requires the turnstile gate verdict (`{:open, _}` from
  `Tai.Settlement.TwoPortGate.evaluate/5`); any other verdict is refused before sealing.
  """
  @spec admit(map(), term()) :: {:ok, struct()} | {:error, term()}
  def admit(attrs, {:open, _} = _gate_verdict) when is_map(attrs) do
    case Mint.seal_for_admit(attrs) do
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
