defmodule AshPPlan.FOND.Recovery do
  @moduledoc """
  Typed recovery routing for bounded FOND policy failures.

  The output is a next construction edge, never an actuation instruction.
  """

  @spec route(map() | tuple()) :: map()
  def route({:error, %{reason: reason} = error}), do: route(Map.put(error, :reason, reason))

  def route({:error, {:unsolvable, mode, witness}}),
    do: %{action: :respecify_or_expand_domain, mode: mode, witness: witness}

  # The epistemic horizon (K_max) exhausted: reconstruction, not the domain,
  # ran out of room. The subject survives (the domain is not at fault); the
  # route is the consumption seam xaas's L4 `ConvergenceReceipt` mint reads
  # when mapping `{:horizon_exceeded, k, witness}` onto
  # `BLOCKED(:epistemic_horizon_exceeded)`.
  def route({:error, {:horizon_exceeded, horizon, witness}}),
    do: %{
      action: :epistemic_horizon,
      horizon: horizon,
      witness: witness,
      preserve_subject: true
    }

  # Typed supervisor refusals that name the state (and outcome) directly.
  # Both are resynthesis problems on a subject that survives: the policy is
  # missing or the environment produced an outcome the policy never admitted,
  # not an identity or shape fault.
  def route({:error, {:missing_policy_action, state}}),
    do: %{
      action: :resynthesize,
      preserve_subject: true,
      evidence: %{reason: :missing_policy_action, state: state}
    }

  def route({:error, {:unadmitted_outcome, state, outcome}}),
    do: %{
      action: :resynthesize,
      preserve_subject: true,
      evidence: %{reason: :unadmitted_outcome, state: state, outcome: outcome}
    }

  def route(%{reason: :not_strong} = error),
    do: %{action: :try_strong_cyclic, preserve_subject: true, evidence: error}

  def route(%{reason: :not_strong_cyclic} = error),
    do: %{action: :resynthesize, preserve_subject: true, evidence: error}

  def route(%{reason: reason} = error)
      when reason in [:missing_policy_action, :unavailable_policy_action],
      do: %{action: :resynthesize, preserve_subject: true, evidence: error}

  def route(%{reason: :unknown_initial_state} = error),
    do: %{action: :refuse_identity, preserve_subject: false, evidence: error}

  def route(%{reason: :invalid_policy_request} = error),
    do: %{action: :refuse_shape, preserve_subject: false, evidence: error}

  def route(other), do: %{action: :refuse_unknown, preserve_subject: false, evidence: other}
end

defmodule AshPPlan.FOND.PolicySwitch do
  @moduledoc """
  Deterministic policy-mode selection over the existing synthesis and validation
  primitives.

  Switching changes candidate semantics only. It never resumes or actuates a
  runtime.

  ## The epistemic horizon (K_max)

  The mode sweep accepts `opts[:horizon]` (K_max, default 9): each failed
  mode attempt is one attempt, and a sweep that has consumed the horizon
  stops as a typed refusal `{:error, {:horizon_exceeded, k, witness}}` --
  the same exhaustion shape `FOND.PolicySupervisor.observe/3` returns and
  the shape xaas's L4 `ConvergenceReceipt` mint maps onto
  `BLOCKED(:epistemic_horizon_exceeded)`. The witness is the lowercase-hex
  sha512 over the deterministic external term of the attempted
  `{mode, reason}` pairs. With the default horizon a full two-mode sweep
  can never exhaust (2 < 9), so today's `:no_admitted_policy` behavior is
  unchanged unless the caller lowers the horizon.
  """

  alias AshPPlan.FOND
  alias AshPPlan.FOND.{Subject, Synthesis}

  @default_modes [:strong, :strong_cyclic]
  @default_horizon 9

  @spec select(FOND.t(), FOND.state(), keyword()) ::
          {:ok, map()}
          | {:error, map()}
          | {:error, {:horizon_exceeded, non_neg_integer(), String.t()}}
  def select(domain, initial, opts \\ [])

  def select(%FOND{} = domain, initial, opts) do
    modes = Keyword.get(opts, :modes, @default_modes)
    horizon = Keyword.get(opts, :horizon, @default_horizon)

    cond do
      not is_list(modes) -> {:error, {:invalid_modes, modes}}
      not (is_integer(horizon) and horizon >= 0) -> {:error, {:invalid_horizon, horizon}}
      true -> sweep(domain, initial, modes, horizon)
    end
  end

  def select(domain, initial, _opts),
    do: {:error, %{reason: :invalid_domain, domain: domain, initial: initial}}

  defp sweep(_domain, _initial, _modes, 0) do
    {:error, {:horizon_exceeded, 0, horizon_witness([])}}
  end

  defp sweep(domain, initial, modes, horizon) do
    modes
    |> Enum.reduce_while({:error, []}, fn mode, {:error, attempts} ->
      case synthesize_and_validate(domain, initial, mode) do
        {:ok, result} ->
          {:halt, {:ok, Map.put(result, :attempts, Enum.reverse(attempts))}}

        {:error, reason} ->
          attempts = [{mode, reason} | attempts]

          # a sweep that has consumed the horizon refuses with the typed
          # error at exactly horizon (the attempt counts, not the next one)
          if length(attempts) >= horizon do
            {:halt, {:error, {:horizon_exceeded, horizon, horizon_witness(attempts)}}}
          else
            {:cont, {:error, attempts}}
          end
      end
    end)
    |> case do
      {:ok, result} ->
        {:ok, result}

      {:error, {:horizon_exceeded, _k, _witness} = exhausted} ->
        {:error, exhausted}

      {:error, attempts} ->
        {:error,
         %{
           reason: :no_admitted_policy,
           initial: initial,
           attempted_modes: Enum.reverse(attempts)
         }}
    end
  end

  # The no-drift fingerprint of the exhausted sweep: the attempted
  # {mode, reason} pairs in order, over the deterministic external term.
  defp horizon_witness(attempts) do
    :sha512
    |> :crypto.hash(
      :erlang.term_to_binary({:policy_switch_horizon_exceeded, attempts}, [:deterministic])
    )
    |> Base.encode16(case: :lower)
  end

  defp synthesize_and_validate(domain, initial, mode) when mode in [:strong, :strong_cyclic] do
    with {:ok, policy} <- Synthesis.synthesize(domain, initial, mode),
         {:ok, validation} <- FOND.validate_policy(domain, policy, initial, mode) do
      {:ok,
       %{
         mode: mode,
         policy: policy,
         validation: validation,
         subject: Subject.bind(domain, policy, initial, mode)
       }}
    end
  end

  defp synthesize_and_validate(_domain, _initial, mode),
    do: {:error, {:invalid_mode, mode}}
end

defmodule AshPPlan.FOND.ProviderRegistry do
  @moduledoc """
  Pure provider catalog for FOND runtime selection.

  The registry owns no process and performs no actuation. It turns provider
  capabilities and health observations into deterministic routing decisions.
  Every mutation increments a generation so callers can fence stale observations.
  """

  defstruct providers: %{}, generation: 0

  @type provider_id :: term()
  @type provider :: %{
          required(:id) => provider_id(),
          optional(:capabilities) => MapSet.t(term()),
          optional(:cost) => number(),
          optional(:healthy?) => boolean(),
          optional(atom()) => term()
        }
  @type t :: %__MODULE__{
          providers: %{optional(provider_id()) => provider()},
          generation: non_neg_integer()
        }

  def new(providers \\ []) do
    Enum.reduce(providers, %__MODULE__{}, fn provider, registry ->
      case put(registry, provider) do
        {:ok, next} -> next
        {:error, reason} -> raise ArgumentError, "invalid provider: #{inspect(reason)}"
      end
    end)
  end

  def put(%__MODULE__{} = registry, %{id: id} = provider) do
    healthy? = Map.get(provider, :healthy?, true)
    cost = Map.get(provider, :cost, 0)

    if is_boolean(healthy?) and is_number(cost) do
      normalized =
        provider
        |> Map.put_new(:capabilities, MapSet.new())
        |> Map.update!(:capabilities, &MapSet.new/1)
        |> Map.put(:cost, cost)
        |> Map.put(:healthy?, healthy?)

      {:ok,
       %{
         registry
         | providers: Map.put(registry.providers, id, normalized),
           generation: registry.generation + 1
       }}
    else
      {:error, {:invalid_provider, provider}}
    end
  end

  def put(%__MODULE__{}, provider), do: {:error, {:invalid_provider, provider}}

  def remove(%__MODULE__{} = registry, id) do
    if Map.has_key?(registry.providers, id) do
      {:ok,
       %{
         registry
         | providers: Map.delete(registry.providers, id),
           generation: registry.generation + 1
       }}
    else
      {:error, {:unknown_provider, id}}
    end
  end

  def observe_health(
        %__MODULE__{generation: generation} = registry,
        expected_generation,
        id,
        healthy?
      )
      when is_boolean(healthy?) do
    cond do
      expected_generation !== generation ->
        {:error, {:stale_generation, expected_generation, generation}}

      not Map.has_key?(registry.providers, id) ->
        {:error, {:unknown_provider, id}}

      true ->
        providers = Map.update!(registry.providers, id, &Map.put(&1, :healthy?, healthy?))
        {:ok, %{registry | providers: providers, generation: generation + 1}}
    end
  end

  def select(%__MODULE__{} = registry, required_capabilities \\ []) do
    required = MapSet.new(required_capabilities)

    registry.providers
    |> Map.values()
    |> Enum.filter(&(Map.get(&1, :healthy?, true) === true))
    |> Enum.filter(fn provider ->
      required
      |> MapSet.subset?(Map.get(provider, :capabilities, MapSet.new()) |> MapSet.new())
    end)
    |> Enum.sort_by(fn provider -> {Map.get(provider, :cost, 0), inspect(provider.id)} end)
    |> case do
      [provider | _] -> {:ok, provider, registry.generation}
      [] -> {:error, {:no_provider, required |> MapSet.to_list() |> Enum.sort()}}
    end
  end
end

defmodule AshPPlan.FOND.SupervisionSession do
  @moduledoc """
  Composes FOND policy supervision with provider substitution.

  A session binds a powerless policy intent to a provider selected from the
  registry. Policy epoch and provider generation are independent fencing tokens.
  Provider loss can be observed without granting this module execution authority.
  """

  alias AshPPlan.FOND.{PolicySupervisor, ProviderRegistry}

  @enforce_keys [:policy, :registry, :requirements]
  defstruct [:policy, :registry, :requirements, :provider_id, :provider_generation]

  def start(policy, %ProviderRegistry{} = registry, requirements \\ [])
      when is_struct(policy, PolicySupervisor) do
    session = %__MODULE__{policy: policy, registry: registry, requirements: requirements}
    rebind(session)
  end

  def intent(%__MODULE__{} = session) do
    with {:ok, policy_intent} <- PolicySupervisor.intent(session.policy),
         {:ok, provider} <- fetch_bound_provider(session) do
      {:ok,
       %{
         policy: policy_intent,
         provider: provider,
         provider_generation: session.provider_generation
       }}
    end
  end

  def observe_outcome(%__MODULE__{} = session, policy_epoch, outcome) do
    with {:ok, policy} <- PolicySupervisor.observe(session.policy, policy_epoch, outcome) do
      {:ok, %{session | policy: policy}}
    end
  end

  @doc """
  Observes provider health through the registry, fenced by the session's own
  provider generation. `expected_generation` must equal the generation the
  session bound its provider at; a stale expectation is refused typed with
  `{:error, {:stale_generation, expected, actual}}` before the registry is
  touched, so an observation minted against an older binding can never move
  the current one.
  """
  def observe_provider_health(
        %__MODULE__{provider_generation: generation} = session,
        generation,
        provider_id,
        healthy?
      ) do
    with {:ok, registry} <-
           ProviderRegistry.observe_health(
             session.registry,
             generation,
             provider_id,
             healthy?
           ) do
      next = %{session | registry: registry}

      if provider_id == session.provider_id and not healthy? do
        rebind(next)
      else
        {:ok, %{next | provider_generation: registry.generation}}
      end
    end
  end

  # Stale generation is refused before the registry is touched: the session's
  # own fencing token (the generation its provider was bound at) is
  # independent of the registry's generation counter, and an observation
  # minted against an older binding must not move the current one.
  def observe_provider_health(
        %__MODULE__{provider_generation: actual},
        expected_generation,
        _provider_id,
        _healthy?
      ) do
    {:error, {:stale_generation, expected_generation, actual}}
  end

  def replace_registry(%__MODULE__{} = session, %ProviderRegistry{} = registry) do
    rebind(%{session | registry: registry})
  end

  def rebind(%__MODULE__{} = session) do
    with {:ok, provider, generation} <-
           ProviderRegistry.select(session.registry, session.requirements) do
      {:ok, %{session | provider_id: provider.id, provider_generation: generation}}
    end
  end

  defp fetch_bound_provider(%__MODULE__{provider_id: nil}), do: {:error, :provider_unbound}

  defp fetch_bound_provider(%__MODULE__{} = session) do
    case Map.fetch(session.registry.providers, session.provider_id) do
      {:ok, %{healthy?: healthy?}} when healthy? !== true ->
        {:error, {:provider_unhealthy, session.provider_id}}

      {:ok, provider} ->
        {:ok, provider}

      :error ->
        {:error, {:provider_missing, session.provider_id}}
    end
  end
end
