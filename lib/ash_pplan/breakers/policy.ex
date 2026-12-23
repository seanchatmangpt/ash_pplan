defmodule AshPPlan.Breakers.Policy do
  @moduledoc """
  Pure, fail-closed routing policy for the 8 operational circuit breakers and
  the late-payment Algedonic interrupt.

  Breakers are partitioned into two disjoint operational classes:

  1. **Auto-healable Saga compensators** (zero human wake-up):
     * `:clock_divergence_resync` -> `{:auto_heal, :resync_logical_clock}`
     * `:single_provider_reroute` -> `{:auto_heal, :reroute_to_alternate_provider}`
     * `:stale_lease_unwind` -> `{:auto_heal, :unwind_stale_lease}`
     * `:spec_mismatch_reject` -> `{:auto_heal, :reject_spec_mismatch}`

  2. **Terminal bonded-fiduciary A2A `input-required` gates** (routed via
     `:v27_membrane` with `:"0xE84A"` crowd-worker refusal, never the founder
     routine queue):
     * `:acord25_renewal_proof`
     * `:gross_margin_floor_waiver`
     * `:settlement_ceiling_breach`
     * `:legal_jurisdiction_override`

     Returns `{:fiduciary_gate, :"0xE84A", :input_required, actor_uri}` only
     when the actor context explicitly proves an enrolled, bonded fiduciary
     with a non-empty binary URI and is not classified as a crowd worker or
     routed to the founder routine queue. Otherwise fails closed with
     `{:error, :"0xE84A"}`.

  The late-payment Algedonic interrupt emits the pure saga event
  `{:algedonic_event, :late_payment, :saga_escalate}`.

  Performs zero I/O, zero timer delays, and zero dynamic atom creation.
  """

  @crowd_worker_refusal :"0xE84A"
  @membrane :v27_membrane

  @auto_heal_compensators %{
    clock_divergence_resync: :resync_logical_clock,
    single_provider_reroute: :reroute_to_alternate_provider,
    stale_lease_unwind: :unwind_stale_lease,
    spec_mismatch_reject: :reject_spec_mismatch
  }

  @auto_heal_breakers [
    :clock_divergence_resync,
    :single_provider_reroute,
    :stale_lease_unwind,
    :spec_mismatch_reject
  ]

  @fiduciary_breakers [
    :acord25_renewal_proof,
    :gross_margin_floor_waiver,
    :settlement_ceiling_breach,
    :legal_jurisdiction_override
  ]

  @all_breakers @auto_heal_breakers ++ @fiduciary_breakers

  @type auto_heal_breaker ::
          :clock_divergence_resync
          | :single_provider_reroute
          | :stale_lease_unwind
          | :spec_mismatch_reject

  @type compensator_action ::
          :resync_logical_clock
          | :reroute_to_alternate_provider
          | :unwind_stale_lease
          | :reject_spec_mismatch

  @type fiduciary_breaker ::
          :acord25_renewal_proof
          | :gross_margin_floor_waiver
          | :settlement_ceiling_breach
          | :legal_jurisdiction_override

  @type breaker :: auto_heal_breaker() | fiduciary_breaker()

  @type actor_context :: %{
          required(:actor_uri) => String.t(),
          required(:enrolled) => boolean(),
          required(:bonded_fiduciary) => boolean(),
          optional(:role) => atom() | String.t(),
          optional(:queue) => atom() | String.t(),
          optional(:membrane) => atom()
        }

  @type classification :: :auto_heal | :fiduciary_gate | :algedonic_interrupt | :unknown

  @type route_result ::
          {:auto_heal, compensator_action()}
          | {:fiduciary_gate, :"0xE84A", :input_required, String.t()}
          | {:algedonic_event, :late_payment, :saga_escalate}
          | {:error, :"0xE84A" | :unknown_breaker}

  @doc """
  Returns the crowd-worker refusal code (`:"0xE84A"`).
  """
  @spec crowd_worker_refusal_code() :: :"0xE84A"
  def crowd_worker_refusal_code, do: @crowd_worker_refusal

  @doc """
  Returns the membrane identifier used to route fiduciary gates (`:v27_membrane`).
  """
  @spec membrane_route() :: :v27_membrane
  def membrane_route, do: @membrane

  @doc """
  Returns the 4 auto-healable Saga compensator breaker atoms.
  """
  @spec auto_heal_breakers() :: [auto_heal_breaker()]
  def auto_heal_breakers, do: @auto_heal_breakers

  @doc """
  Returns the 4 terminal bonded-fiduciary A2A `input-required` breaker atoms.
  """
  @spec fiduciary_gate_breakers() :: [fiduciary_breaker()]
  def fiduciary_gate_breakers, do: @fiduciary_breakers

  @doc """
  Returns all 8 operational circuit breaker atoms.
  """
  @spec all_breakers() :: [breaker()]
  def all_breakers, do: @all_breakers

  @doc """
  Returns the pure saga event emitted for a late-payment Algedonic interrupt.
  """
  @spec late_payment_event() :: {:algedonic_event, :late_payment, :saga_escalate}
  def late_payment_event, do: {:algedonic_event, :late_payment, :saga_escalate}

  @doc """
  Returns whether a breaker may be routed into the founder routine queue.
  Terminal fiduciary gates and auto-heal breakers never wake the founder
  routine queue.
  """
  @spec founder_routine_queue_allowed?(term()) :: boolean()
  def founder_routine_queue_allowed?(_breaker), do: false

  @doc """
  Classifies a breaker or Algedonic interrupt atom.
  """
  @spec classify(term()) :: classification()
  def classify(breaker) when is_map_key(@auto_heal_compensators, breaker), do: :auto_heal
  def classify(breaker) when breaker in @fiduciary_breakers, do: :fiduciary_gate
  def classify(:late_payment), do: :algedonic_interrupt
  def classify(_unknown), do: :unknown

  @doc """
  Routes a circuit breaker or Algedonic interrupt under the given actor context.

  * Auto-healable breakers always return `{:auto_heal, compensator_action}`
    without waking a human operator.
  * Bonded-fiduciary breakers route via `:v27_membrane` and return
    `{:fiduciary_gate, :"0xE84A", :input_required, actor_uri}` only when the
    actor is enrolled, bonded as a fiduciary, carries a non-empty binary
    `actor_uri`, is not a crowd worker, and does not target the founder routine
    queue. Any missing, malformed, unenrolled, unbonded, or crowd-worker actor
    is refused fail-closed with `{:error, :"0xE84A"}`.
  * `:late_payment` returns the pure saga event
    `{:algedonic_event, :late_payment, :saga_escalate}`.
  * Any unrecognized breaker fails closed with `{:error, :unknown_breaker}`.
  """
  @spec route(term(), map() | term()) :: route_result()
  def route(breaker, actor_context \\ %{})

  def route(breaker, _actor_context) when is_map_key(@auto_heal_compensators, breaker) do
    {:auto_heal, Map.fetch!(@auto_heal_compensators, breaker)}
  end

  def route(breaker, actor_context) when breaker in @fiduciary_breakers do
    case admit_fiduciary_actor(actor_context) do
      {:ok, actor_uri} ->
        {:fiduciary_gate, @crowd_worker_refusal, :input_required, actor_uri}

      {:error, @crowd_worker_refusal} = err ->
        err
    end
  end

  def route(:late_payment, _actor_context) do
    late_payment_event()
  end

  def route(_unknown, _actor_context) do
    {:error, :unknown_breaker}
  end

  defp admit_fiduciary_actor(%{
         actor_uri: actor_uri,
         enrolled: true,
         bonded_fiduciary: true
       } = ctx)
       when is_binary(actor_uri) do
    trimmed = String.trim(actor_uri)
    role = Map.get(ctx, :role)
    queue = Map.get(ctx, :queue)
    membrane = Map.get(ctx, :membrane, @membrane)

    cond do
      trimmed == "" ->
        {:error, @crowd_worker_refusal}

      role in [:crowd_worker, "crowd_worker"] ->
        {:error, @crowd_worker_refusal}

      queue in [:founder_routine, "founder_routine"] ->
        {:error, @crowd_worker_refusal}

      membrane != @membrane ->
        {:error, @crowd_worker_refusal}

      true ->
        {:ok, trimmed}
    end
  end

  defp admit_fiduciary_actor(_invalid_or_unbonded), do: {:error, @crowd_worker_refusal}
end
