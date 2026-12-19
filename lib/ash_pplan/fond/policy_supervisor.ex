defmodule AshPPlan.FOND.PolicySupervisor do
  @moduledoc """
  Pure FOND policy lifecycle supervisor.

  It selects policy structure, fences observations by epoch, and reconstructs a
  policy after each admitted nondeterministic outcome. It never executes an action.

  ## The epistemic horizon (K_max)

  The struct carries a `:horizon` (K_max, default `@default_horizon` = 9,
  overridable through `start/4`'s opts) and an `:attempts` counter: every
  admitted `observe/3` and `replace_domain/2` reconstruction is one attempt.
  When the counter has
  reached the horizon, `horizon_exceeded?/1` holds and the NEXT observe is
  a typed refusal `{:error, {:horizon_exceeded, horizon, witness}}` --
  data, never a crash; the witness is the lowercase-hex sha512 over the
  deterministic external term of `{epoch, state, attempts, horizon}`. The
  caller (xaas's L4 `ConvergenceReceipt` mint) maps that tuple onto a
  `BLOCKED(:epistemic_horizon_exceeded)` FAILED_CONVERGENCE receipt. The
  horizon bounds RECONSTRUCTION, never actuation: this module still has no
  execution surface. A FAILED synthesis inside `observe/3` or `replace_domain/2`
  also consumes an attempt: either the typed
  `{:error, {:synthesis_failed, reason, attempts}}` carries the incremented
  counter, or, on the last attempt, the same `{:horizon_exceeded, k, witness}`
  exhaustion is emitted.
  """

  alias AshPPlan.FOND
  alias AshPPlan.FOND.Synthesis

  @default_horizon 9

  @enforce_keys [:domain, :state, :mode, :policy, :epoch]
  defstruct [:domain, :state, :mode, :policy, :epoch, horizon: @default_horizon, attempts: 0]

  @type t :: %__MODULE__{
          domain: FOND.t(),
          state: FOND.state(),
          mode: FOND.mode(),
          policy: FOND.policy(),
          epoch: non_neg_integer(),
          horizon: non_neg_integer(),
          attempts: non_neg_integer()
        }

  @spec start(FOND.t(), FOND.state(), FOND.mode(), keyword()) ::
          {:ok, t()} | {:error, term()}
  def start(%FOND{} = domain, initial, mode \\ :strong_cyclic, opts \\ []) do
    horizon = Keyword.get(opts, :horizon, @default_horizon)

    with :ok <- check_horizon(horizon),
         {:ok, policy} <- Synthesis.synthesize(domain, initial, mode) do
      {:ok,
       %__MODULE__{
         domain: domain,
         state: initial,
         mode: mode,
         policy: policy,
         epoch: 0,
         horizon: horizon
       }}
    end
  end

  # A horizon that is not a non-negative integer would turn every later
  # `attempts >= horizon` comparison into an ArithmeticError crash instead of
  # the typed exhaustion. `0` is legal: the supervisor is born exhausted.
  defp check_horizon(horizon) when is_integer(horizon) and horizon >= 0, do: :ok
  defp check_horizon(horizon), do: {:error, {:invalid_horizon, horizon}}

  @doc """
  True iff the supervisor has consumed its horizon: `attempts >= horizon`.
  Pure; the next `observe/3` is the typed `{:horizon_exceeded, k, witness}`
  refusal.
  """
  @spec horizon_exceeded?(t()) :: boolean()
  def horizon_exceeded?(%__MODULE__{attempts: attempts, horizon: horizon}),
    do: attempts >= horizon

  def intent(%__MODULE__{} = supervisor) do
    cond do
      MapSet.member?(supervisor.domain.goals, supervisor.state) ->
        {:ok, %{kind: :goal, state: supervisor.state, epoch: supervisor.epoch}}

      true ->
        case Map.fetch(supervisor.policy, supervisor.state) do
          {:ok, action} ->
            {:ok,
             %{
               kind: :fond_action,
               state: supervisor.state,
               action: action,
               epoch: supervisor.epoch
             }}

          :error ->
            {:error, {:missing_policy_action, supervisor.state}}
        end
    end
  end

  def observe(%__MODULE__{epoch: epoch} = supervisor, expected_epoch, outcome) do
    cond do
      expected_epoch !== epoch ->
        {:error, {:stale_epoch, expected_epoch, epoch}}

      horizon_exceeded?(supervisor) ->
        {:error, {:horizon_exceeded, supervisor.horizon, horizon_witness(supervisor)}}

      not Map.has_key?(supervisor.policy, supervisor.state) ->
        {:error, {:missing_policy_action, supervisor.state}}

      outcome not in FOND.outcomes(
        supervisor.domain,
        supervisor.state,
        current_action(supervisor)
      ) ->
        {:error, {:unadmitted_outcome, supervisor.state, outcome}}

      true ->
        case Synthesis.synthesize(supervisor.domain, outcome, supervisor.mode) do
          {:ok, policy} ->
            {:ok,
             %{
               supervisor
               | state: outcome,
                 policy: policy,
                 epoch: epoch + 1,
                 attempts: supervisor.attempts + 1
             }}

          {:error, reason} ->
            synthesis_attempt_failed(supervisor, reason)
        end
    end
  end

  @doc """
  Reconstructs the supervisor against a new domain. A reconstruction is one
  attempt against the epistemic horizon: it consumes the budget exactly like
  `observe/3`, and refuses with the same typed
  `{:horizon_exceeded, k, witness}` once the budget is gone. Without this,
  a caller could loop `replace_domain/2` forever -- an unbounded
  strong-cyclic loop the horizon never saw.
  """
  @spec replace_domain(t(), term()) :: {:ok, t()} | {:error, term()}
  def replace_domain(%__MODULE__{} = supervisor, domain) do
    cond do
      horizon_exceeded?(supervisor) ->
        {:error, {:horizon_exceeded, supervisor.horizon, horizon_witness(supervisor)}}

      true ->
        case Synthesis.synthesize(domain, supervisor.state, supervisor.mode) do
          {:ok, policy} ->
            {:ok,
             %{
               supervisor
               | domain: domain,
                 policy: policy,
                 epoch: supervisor.epoch + 1,
                 attempts: supervisor.attempts + 1
             }}

          {:error, reason} ->
            synthesis_attempt_failed(supervisor, reason)
        end
    end
  end

  defp current_action(supervisor) do
    Map.get(supervisor.policy, supervisor.state)
  end

  # A failed synthesis still consumed a reconstruction attempt against the
  # epistemic horizon: the supervisor did the work (and learned the domain is
  # unsolvable from this state), so the budget must move. On the last attempt
  # the budget is gone entirely, so the caller gets the same typed
  # `{:horizon_exceeded, k, witness}` exhaustion as any other consumption —
  # never an unbounded retry loop around a failing synthesis.
  defp synthesis_attempt_failed(supervisor, reason) do
    attempts = supervisor.attempts + 1
    burned = %{supervisor | attempts: attempts}

    if attempts >= supervisor.horizon do
      {:error, {:horizon_exceeded, supervisor.horizon, horizon_witness(burned)}}
    else
      # The burn lives in the returned supervisor: a caller that re-submits
      # `burned` accumulates attempts across calls, so N consecutive failed
      # syntheses reach `{:horizon_exceeded, k, witness}` — the budget is
      # never lost to an immutable-struct discard.
      {:error, {:synthesis_failed, reason, burned}}
    end
  end

  # The no-drift fingerprint of the exhausted horizon: lowercase-hex sha512
  # over the deterministic external term of the full horizon binding.
  defp horizon_witness(%__MODULE__{} = supervisor) do
    binding =
      {:ash_pplan_horizon_exceeded, supervisor.epoch, supervisor.state, supervisor.attempts,
       supervisor.horizon}

    :sha512
    |> :crypto.hash(:erlang.term_to_binary(binding, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end

defmodule AshPPlan.FOND.PolicySupervisor.Offers do
  @moduledoc """
  Pure FOND policy supervision. Selects among admitted policy offers, tracks a
  provider epoch, observes nondeterministic outcomes, and requests reselection.
  It has no execution or actuation surface.
  """
  alias AshPPlan.FOND

  defstruct [:domain, :state, :provider, :policy, :mode, epoch: 0, providers: %{}, history: []]
  @type t :: %__MODULE__{}

  def new(%FOND{} = domain, initial, offers) when is_list(offers) do
    with :ok <- FOND.check(domain),
         true <- MapSet.member?(domain.states, initial) || {:error, {:unknown_state, initial}},
         {:ok, chosen} <- select(domain, initial, offers) do
      {:ok,
       install(%__MODULE__{domain: domain, state: initial, providers: index(offers)}, chosen)}
    end
  end

  def select(domain, initial, offers) do
    offers
    |> Enum.flat_map(fn
      offer when is_map(offer) ->
        mode = Map.get(offer, :mode, :strong_cyclic)
        policy = Map.get(offer, :policy)
        provider = Map.get(offer, :provider)
        cost = Map.get(offer, :cost, 0)
        authority = Map.get(offer, :authority, :none)

        if authority === :none and provider !== nil and is_map(policy) and
             mode in [:strong, :strong_cyclic] and
             match?({:ok, _}, FOND.validate_policy(domain, policy, initial, mode)) do
          [{rank(mode), cost, inspect(provider), offer}]
        else
          []
        end

      _other ->
        []
    end)
    |> Enum.sort()
    |> case do
      [{_, _, _, offer} | _] -> {:ok, offer}
      [] -> {:error, :no_admissible_policy}
    end
  end

  def next_action(%__MODULE__{policy: policy, state: state, epoch: epoch, provider: provider}) do
    case Map.fetch(policy, state) do
      {:ok, action} ->
        {:ok, %{action: action, epoch: epoch, provider: provider, authority: :none}}

      :error ->
        {:error, {:no_policy_action, state}}
    end
  end

  def observe(%__MODULE__{} = s, epoch, action, outcome) do
    cond do
      epoch !== s.epoch ->
        {:error, {:stale_epoch, epoch, s.epoch}}

      not MapSet.member?(s.domain.states, outcome) ->
        {:error, {:unknown_outcome, outcome}}

      action != Map.get(s.policy, s.state) ->
        {:error, {:stale_action, action, s.state}}

      outcome not in FOND.outcomes(s.domain, s.state, action) ->
        {:error, {:impossible_outcome, outcome}}

      true ->
        next = %{s | state: outcome, history: [{s.epoch, s.state, action, outcome} | s.history]}

        if MapSet.member?(s.domain.goals, outcome),
          do: {:ok, :goal, next},
          else: {:ok, :continue, next}
    end
  end

  def provider_down(%__MODULE__{} = s, provider) do
    providers = Map.delete(s.providers, provider)
    offers = Map.values(providers)

    with {:ok, chosen} <- select(s.domain, s.state, offers) do
      {:ok, install(%{s | providers: providers, epoch: s.epoch + 1}, chosen)}
    end
  end

  def add_provider(%__MODULE__{} = s, offer) do
    if is_map(offer) and Map.has_key?(offer, :provider) do
      providers = Map.put(s.providers, offer.provider, offer)
      {:ok, %{s | providers: providers}}
    else
      {:error, {:invalid_offer, offer}}
    end
  end

  def reselect(%__MODULE__{} = s) do
    with {:ok, chosen} <- select(s.domain, s.state, Map.values(s.providers)) do
      {:ok, install(%{s | epoch: s.epoch + 1}, chosen)}
    end
  end

  def event(%__MODULE__{} = s, activity, attrs \\ %{}) do
    %{
      activity: activity,
      provider: s.provider,
      state: s.state,
      epoch: s.epoch,
      authority: :none,
      attributes: attrs
    }
  end

  defp install(s, offer),
    do: %{
      s
      | provider: offer.provider,
        policy: offer.policy,
        mode: Map.get(offer, :mode, :strong_cyclic)
    }

  defp index(offers) do
    offers
    |> Enum.filter(&(is_map(&1) and Map.has_key?(&1, :provider)))
    |> Map.new(&{&1.provider, &1})
  end

  defp rank(:strong), do: 0
  defp rank(:strong_cyclic), do: 1
end
