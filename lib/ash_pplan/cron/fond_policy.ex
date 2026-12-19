defmodule AshPPlan.Cron.FondPolicy do
  @moduledoc """
  Declare-time soundness gate for CRON recovery policies (RFC-CRON-0001
  §3.2 Bounded FOND Recovery Law and §6.1 Canonical Tick Lifecycle Automaton;
  wire code CRON-E011 `REFUSE_FOND_MISSED_TICK_POLICY_MISSING_OR_UNSOUND`
  enforced at schedule registration, moving the soundness check from
  classify-time to declare-time).

  Three existing capabilities compose here; nothing parallel is introduced:

  1. `AshPPlan.StateMachine.from_transitions/3` — the exact projection shape
     `from_resource/2` feeds after extracting a resource lifecycle — projects
     the declared tick lifecycle chart into an `AshPPlan.FOND` domain.
  2. `AshPPlan.FOND.Synthesis` synthesizes the `:strong` and `:strong_cyclic`
     policies over that domain, and `AshPPlan.FOND.validate_policy/4`
     re-checks both fixpoints from `:tick_projected`.
  3. `AshPPlan.Cron.Lease` stays the runtime authority: `classify_missed/3`
     is untouched. This module only refuses, before a schedule ever fires, a
     declared recovery policy whose projected domain cannot be solved by
     either fixpoint, and a `k_max` inconsistent with Lease's declared
     constants (exposed read-only through `AshPPlan.Cron.Lease.declared_k_max/1`
     and `AshPPlan.Cron.Lease.recovery_policies/0`).

  ## The declared tick lifecycle chart

  States are the exact terminal atoms `AshPPlan.Cron.Lease` seals, so no
  orphan atom exists between the runtime and the chart (RFC-CRON §6.2
  terminal immutability — terminals carry no outgoing transitions):

      :tick_projected -> :clock_and_exclusion_gate -> :lease_acquired
        -> :fired_completed | :lease_expired_compensated

  and the gate's exits:

      :excluded_attested | :halted_breaker_open

  plus the missed-tick recovery branch exits, one per declared policy:

      SKIP_MISSED_EMIT_RECEIPT  -> :missed_skipped_attested
      COALESCE_LATEST_ONCE      -> :missed_coalesced_attested | :lease_acquired
      BOUNDED_REPLAY_N          -> :lease_acquired
      ESCALATE_HALT_BREAKER     -> :halted_breaker_open

  The chart is the union form; the per-policy FOND domain derived from it
  keeps only the policy's own recovery exit, which is exactly the lawful
  outcome set of that policy's missed-tick branch (the runtime's herd fence
  CRON-E012 refuses any `:bounded_replay_n` batch above K_max fail-closed,
  so "attest the older ticks" is reached only through that refusal — never
  as a branch exit; a lawful batch with 1 <= K_max always advances).
  """

  alias AshPPlan.Cron.Lease
  alias AshPPlan.FOND
  alias AshPPlan.FOND.Synthesis
  alias AshPPlan.StateMachine

  @typedoc "Tick lifecycle state atoms (RFC-CRON §6.1)."
  @type state :: atom()

  @initial_state :tick_projected
  @gate_state :clock_and_exclusion_gate
  @lease_state :lease_acquired

  # RFC-CRON §6.2: once a tick enters a terminal state it can never
  # transition again; these are the exact atoms `Cron.Lease` seals.
  @terminal_states [
    :fired_completed,
    :lease_expired_compensated,
    :excluded_attested,
    :missed_skipped_attested,
    :missed_coalesced_attested,
    :halted_breaker_open
  ]

  @non_terminal_states [@initial_state, @gate_state, @lease_state]
  @lifecycle_states Enum.sort(@non_terminal_states ++ @terminal_states)

  # Gate exits shared by every policy: the spine, the gate's own
  # admit/exclude/halt nondeterminism, and the lease lifecycle (completion
  # proof before TTL, or TTL expiry with rollback — RFC-CRON §6.1).
  @common_transitions [
    %{action: :project_tick, from: [@initial_state], to: [@gate_state]},
    %{
      action: :run_gate,
      from: [@gate_state],
      to: [@lease_state, :excluded_attested, :halted_breaker_open]
    },
    %{
      action: :run_plan,
      from: [@lease_state],
      to: [:fired_completed, :lease_expired_compensated]
    }
  ]

  @common_actions Enum.map(@common_transitions, & &1.action)

  # The missed-tick recovery branch (RFC-CRON §6.1 MISSED_TICK_RECOVERY_BRANCH):
  # the LAWFUL outcome set of the branch under each declared policy, matching
  # `Cron.Lease.classify_missed/3` exactly (the conservation leg pins this 1:1).
  # COALESCE attests t_1..t_{M-1} and advances t_M to the lease. BOUNDED_REPLAY
  # advances every tick of a lawful batch to the lease: the herd fence
  # (CRON-E012) refuses any batch above K_max fail-closed, so "attest the
  # older ticks" is reached only through the refusal, never as an exit.
  @recovery_transitions %{
    skip_missed_emit_receipt: %{
      action: :recover_by_skip_missed,
      from: [@gate_state],
      to: [:missed_skipped_attested]
    },
    coalesce_latest_once: %{
      action: :recover_by_coalesce,
      from: [@gate_state],
      to: [:missed_coalesced_attested, @lease_state]
    },
    bounded_replay_n: %{
      action: :recover_by_bounded_replay,
      from: [@gate_state],
      to: [@lease_state]
    },
    escalate_halt_breaker: %{
      action: :recover_by_escalate,
      from: [@gate_state],
      to: [:halted_breaker_open]
    }
  }

  @lifecycle %{
    states: @lifecycle_states,
    initial: @initial_state,
    terminal: @terminal_states,
    transitions: @common_transitions ++ Map.values(@recovery_transitions),
    recovery_actions: Map.new(@recovery_transitions, fn {policy, t} -> {policy, t.action} end)
  }

  @doc """
  The declared tick lifecycle chart: pure data in the exact
  `AshPPlan.StateMachine.from_transitions/3` projection shape.

  `:terminal` doubles as the FOND goal set (RFC-CRON §6.2 terminal
  immutability: a terminal tick never transitions again, so it is absorbing).

  ## Examples

      iex> lifecycle = AshPPlan.Cron.FondPolicy.lifecycle()
      iex> lifecycle.initial
      :tick_projected
      iex> Enum.count(lifecycle.terminal)
      6
      iex> MapSet.subset?(MapSet.new(lifecycle.terminal), MapSet.new(lifecycle.states))
      true
  """
  @spec lifecycle() :: map()
  def lifecycle, do: @lifecycle

  @doc """
  Projects the FOND domain for `recovery_policy` from the declared chart
  through the real `AshPPlan.StateMachine.from_transitions/3` projection:
  the chart's shared transitions plus exactly the policy's own
  missed-tick recovery exit, with the terminal states as goals.

  ## Examples

      iex> {:ok, domain} = AshPPlan.Cron.FondPolicy.policy_domain(:skip_missed_emit_receipt)
      iex> AshPPlan.FOND.check(domain)
      :ok
      iex> MapSet.member?(domain.goals, :missed_skipped_attested)
      true
  """
  @spec policy_domain(Lease.recovery_policy()) :: {:ok, FOND.t()} | {:error, map()}
  def policy_domain(policy) do
    with :ok <- known_policy?(policy) do
      project_domain(@lifecycle, policy)
    end
  end

  @doc """
  The chart exit states the missed-tick recovery branch targets under
  `recovery_policy`: exactly the nondeterministic outcome set the domain
  projection keeps for that policy.

  ## Examples

      iex> {:ok, exits} = AshPPlan.Cron.FondPolicy.recovery_exits(:coalesce_latest_once)
      iex> exits
      [:lease_acquired, :missed_coalesced_attested]
  """
  @spec recovery_exits(Lease.recovery_policy()) :: {:ok, [state()]} | {:error, map()}
  def recovery_exits(policy) do
    case Map.fetch(@recovery_transitions, policy) do
      {:ok, transition} ->
        {:ok, transition |> Map.fetch!(:to) |> Enum.uniq() |> Enum.sort()}

      :error ->
        {:error, unknown_policy_refusal(policy)}
    end
  end

  @doc """
  Validates an already-projected FOND `domain` against `recovery_policy`
  (typed CRON-E011 refusal when the domain is unsound):

  * every terminal state carries no outgoing transition (immutability);
  * every terminal state is in `AshPPlan.FOND.Synthesis.solvable_states/2`
    for **both** the `:strong` and `:strong_cyclic` fixpoints;
  * every state reachable from `:tick_projected` under any admitted action
    still reaches a goal under some admitted action choice (reachable-fragment
    totality: a reachable dead-end is unsound under every policy);
  * a policy synthesized from `:tick_projected` validates under
    `AshPPlan.FOND.validate_policy/4` in **both** modes.

  Returns a proof map carrying both fixpoint reports on success.

  ## Examples

      iex> {:ok, domain} = AshPPlan.Cron.FondPolicy.policy_domain(:escalate_halt_breaker)
      iex> {:ok, proof} = AshPPlan.Cron.FondPolicy.validate_domain(domain, :escalate_halt_breaker)
      iex> {proof.recovery_policy, proof.terminal_immutable}
      {:escalate_halt_breaker, true}
  """
  @spec validate_domain(term(), Lease.recovery_policy()) :: {:ok, map()} | {:error, map()}
  def validate_domain(%FOND{transitions: transitions} = domain, policy)
      when is_map(transitions) do
    with :ok <- known_policy?(policy),
         :ok <- terminals_immutable(domain, policy),
         {:ok, solvable_strong} <- solvable(domain, :strong, policy),
         {:ok, solvable_cyclic} <- solvable(domain, :strong_cyclic, policy),
         {:ok, strong_proof} <- mode_proof(domain, :strong, policy),
         {:ok, cyclic_proof} <- mode_proof(domain, :strong_cyclic, policy) do
      {:ok,
       %{
         recovery_policy: policy,
         initial: @initial_state,
         states: domain.states |> MapSet.to_list() |> Enum.sort(),
         goals: Enum.sort(@terminal_states),
         recovery_exits: recovery_exit_states(policy),
         terminal_immutable: true,
         strong: strong_proof,
         strong_cyclic: cyclic_proof,
         solvable_terminals: %{
           strong: Enum.filter(@terminal_states, &(&1 in solvable_strong)),
           strong_cyclic: Enum.filter(@terminal_states, &(&1 in solvable_cyclic))
         }
       }}
    end
  end

  # Typed-refusal law: a non-struct "domain" is a typed rejection, never a
  # FunctionClauseError or BadMapError.
  def validate_domain(_domain, policy) do
    {:error,
     unsound_refusal(
       policy,
       nil,
       {:invalid_domain, %{reason: :invalid_domain, detail: :not_a_fond_domain}}
     )}
  end

  @doc """
  Registration-time bridge for `Cron.Lease`-style schedule callers: takes the
  schedule's declared `:recovery_policy` and `:k_max` and refuses (typed
  CRON-E011) before the schedule ever fires when

  * the recovery policy is omitted or outside the declared enum;
  * `k_max` is inconsistent with the policy's declared constant (fixed
    constants for the three fixed modes; a positive exact integer for
    `:bounded_replay_n`), mirroring `AshPPlan.Cron.Lease`'s classify-time law;
  * the policy's projected tick-lifecycle domain is unsound
    (`AshPPlan.Cron.FondPolicy.validate_domain/2`).

  The optional second argument substitutes a caller-projected lifecycle
  chart (same `lifecycle/0` shape); the canonical chart is used when absent.

  ## Examples

      iex> {:ok, proof} =
      ...>   AshPPlan.Cron.FondPolicy.validate_schedule_policies(%{
      ...>     recovery_policy: :skip_missed_emit_receipt,
      ...>     k_max: 0
      ...>   })
      iex> {proof.recovery_policy, proof.k_max, proof.terminal_immutable}
      {:skip_missed_emit_receipt, 0, true}
      iex> proof.strong.reachable_count > 0 and proof.strong_cyclic.reachable_count > 0
      true

      iex> match?(
      ...>   {:error, %{reason: :invalid_k_max}},
      ...>   AshPPlan.Cron.FondPolicy.validate_schedule_policies(%{
      ...>     recovery_policy: :skip_missed_emit_receipt,
      ...>     k_max: 1
      ...>   })
      ...> )
      true
  """
  @spec validate_schedule_policies(map(), map() | nil) :: {:ok, map()} | {:error, map()}
  def validate_schedule_policies(schedule, lifecycle_override \\ nil)

  def validate_schedule_policies(schedule, lifecycle_override) when is_map(schedule) do
    policy = Map.get(schedule, :recovery_policy)
    k_max = Map.get(schedule, :k_max)

    with {:ok, lifecycle} <- resolve_lifecycle(lifecycle_override),
         :ok <- known_policy?(policy),
         :ok <- declared_k_max_law(policy, k_max),
         {:ok, domain} <- project_lifecycle(lifecycle, policy),
         {:ok, proof} <- validate_domain(domain, policy) do
      {:ok,
       Map.merge(proof, %{
         k_max: k_max,
         declared_k_max: declared_k_max_field(policy)
       })}
    end
  end

  # Typed-refusal law: a non-map schedule is a typed rejection.
  def validate_schedule_policies(schedule, _lifecycle_override),
    do: {:error, %{reason: :invalid_schedule, wire_code: "CRON-E011", schedule: schedule}}

  # -- derivation -------------------------------------------------------------

  defp project_domain(%{states: states, transitions: transitions} = lifecycle, policy) do
    goals = Map.get(lifecycle, :terminal, [])
    %{action: recovery_action} = Map.fetch!(@recovery_transitions, policy)

    # RFC-CRON fail-closed registration gate: the FULL raw chart passes through
    # the real projector before the per-policy action filter, so an undeclared
    # (ghost) state refuses with the projector's own typed
    # `:unknown_state_in_transition` instead of being silently dropped by the
    # action filter (which keeps only the common spine plus this policy's
    # recovery action).
    with {:ok, _sound} <- StateMachine.from_transitions(states, transitions, goals),
         :ok <- chart_terminals_immutable(goals, transitions, policy) do
      keep = [recovery_action | @common_actions]

      # from_transitions/4's normalize_transition consumes the RAW transition
      # maps themselves (its own from/to handling); only the action filter is
      # ours. Keep the explicit 3-arg call - the piped form would land the
      # filtered list in the states position.
      filtered = Enum.filter(transitions, &(&1.action in keep))

      StateMachine.from_transitions(states, filtered, goals)
    end
  end

  # RFC-CRON §6.2 terminal immutability at the chart level: a transition
  # departing a declared terminal refuses before projection, because the
  # per-policy action filter would silently drop it and make the post-projection
  # check vacuous. Runs only after the projector accepted the chart, so every
  # transition is a validated `%{action:, from:, to:}` map here.
  defp chart_terminals_immutable(goals, transitions, policy) do
    mutated =
      goals
      |> Enum.filter(&state_has_departing_transition?(&1, transitions))
      |> Enum.sort()

    if mutated == [] do
      :ok
    else
      {:error, unsound_refusal(policy, nil, %{cause: :terminal_state_mutated, states: mutated})}
    end
  end

  defp state_has_departing_transition?(state, transitions) do
    Enum.any?(transitions, &(state in &1.from))
  end

  defp project_lifecycle(lifecycle, policy) do
    case project_domain(lifecycle, policy) do
      {:ok, domain} ->
        {:ok, domain}

      {:error, refusal} ->
        # A malformed lifecycle chart is the CRON-E011 registration refusal;
        # keep the projection's typed reason and stamp the wire code.
        {:error, Map.put_new(refusal, :wire_code, "CRON-E011")}
    end
  end

  defp resolve_lifecycle(nil), do: {:ok, @lifecycle}

  defp resolve_lifecycle(%{states: states, transitions: transitions} = lifecycle)
       when is_list(states) and is_list(transitions),
       do: {:ok, lifecycle}

  defp resolve_lifecycle(_other) do
    {:error,
     %{
       reason: :invalid_lifecycle,
       wire_code: "CRON-E011",
       detail: %{cause: :lifecycle_must_declare_states_and_transitions}
     }}
  end

  # -- declare-time law ---------------------------------------------------------

  defp declared_k_max_law(policy, k_max) do
    case Lease.declared_k_max(policy) do
      {:ok, declared} ->
        if is_integer(k_max) and k_max === declared do
          :ok
        else
          {:error,
           %{
             reason: :invalid_k_max,
             wire_code: "CRON-E011",
             policy: policy,
             declared_k_max: declared,
             got_k_max: k_max
           }}
        end

      # :bounded_replay_n declares its own positive integer cap (RFC-CRON
      # §3.2: 1 <= K_max <= K_profile_cap), mirroring Lease's classify-time law.
      :error ->
        if is_integer(k_max) and k_max >= 1 do
          :ok
        else
          {:error,
           %{
             reason: :invalid_k_max,
             wire_code: "CRON-E011",
             policy: policy,
             got_k_max: k_max
           }}
        end
    end
  end

  defp declared_k_max_field(policy) do
    case Lease.declared_k_max(policy) do
      {:ok, declared} -> declared
      :error -> :declared_by_schedule
    end
  end

  defp known_policy?(policy) do
    if policy in Lease.recovery_policies() do
      :ok
    else
      {:error, unknown_policy_refusal(policy)}
    end
  end

  defp unknown_policy_refusal(policy) do
    %{
      reason: :invalid_recovery_policy,
      wire_code: "CRON-E011",
      policy: policy,
      known: Enum.sort(Lease.recovery_policies())
    }
  end

  defp recovery_exit_states(policy) do
    @recovery_transitions
    |> Map.fetch!(policy)
    |> Map.fetch!(:to)
    |> Enum.uniq()
    |> Enum.sort()
  end

  # -- domain validation --------------------------------------------------------

  defp terminals_immutable(%FOND{transitions: transitions}, policy) do
    mutated =
      @terminal_states
      |> Enum.filter(&(Map.get(transitions, &1, %{}) != %{}))
      |> Enum.sort()

    if mutated == [] do
      :ok
    else
      {:error, unsound_refusal(policy, nil, %{cause: :terminal_state_mutated, states: mutated})}
    end
  end

  defp solvable(domain, mode, policy) do
    case Synthesis.solvable_states(domain, mode) do
      {:ok, solvable} ->
        with :ok <- terminals_solvable(solvable, mode, policy),
             :ok <- reachable_solvable(domain, mode, policy) do
          {:ok, solvable}
        end

      {:error, detail} ->
        {:error, unsound_refusal(policy, mode, detail)}
    end
  end

  defp terminals_solvable(solvable, mode, policy) do
    missing = Enum.reject(@terminal_states, &(&1 in solvable))

    if missing == [] do
      :ok
    else
      {:error,
       unsound_refusal(
         policy,
         mode,
         %{cause: :terminal_state_unsolvable, states: Enum.sort(missing)}
       )}
    end
  end

  # Domain totality over the reachable fragment: every state reachable from
  # :tick_projected under ANY admitted action must itself still reach a goal
  # under some admitted action choice. The witness names the ROOT-CAUSE
  # dead-ends — reachable states with no goal path at all — not the upstream
  # states a single fixpoint mode happens to prune (those still have goal paths
  # through other actions). A reachable dead-end (a recovery branch that
  # advances into a state with no outgoing goal path) is unsound under every
  # policy, not just under the ones the synthesis happens to pick.
  defp reachable_solvable(domain, mode, policy) do
    closure = goal_reaching_closure(domain)

    dead =
      domain
      |> reachable_states(@initial_state)
      |> MapSet.difference(closure)
      |> MapSet.to_list()
      |> Enum.sort()

    if dead == [] do
      :ok
    else
      {:error,
       unsound_refusal(
         policy,
         mode,
         %{cause: :reachable_state_unsolvable, states: dead}
       )}
    end
  end

  # States with at least one path to a goal over ANY admitted action choice:
  # the backward closure of the goal set over the full (unfiltered-by-policy)
  # transition relation. Terminal states are absorbing, so goals seed the walk.
  defp goal_reaching_closure(%FOND{transitions: transitions, goals: goals}) do
    reverse = reverse_index(transitions)

    goals
    |> MapSet.to_list()
    |> bfs(reverse, MapSet.new())
  end

  # outcome => [from]: the predecessor index of the whole relation.
  defp reverse_index(transitions) do
    Enum.reduce(transitions, %{}, fn {state, actions}, acc ->
      Enum.reduce(actions, acc, fn {_action, outcomes}, acc ->
        Enum.reduce(outcomes, acc, fn outcome, acc ->
          Map.update(acc, outcome, [state], &[state | &1])
        end)
      end)
    end)
  end

  # Breadth-first walk from :tick_projected over every admitted action;
  # terminal states are absorbing (they declare no outgoing transitions).
  # The seen-set starts EMPTY: bfs marks a state seen only when it pops it,
  # so a pre-seeded initial would be swallowed by the membership guard
  # without ever expanding its successors (the walk would return the
  # singleton {initial}, making the reachable-fragment totality leg
  # vacuous for every chart).
  defp reachable_states(%FOND{transitions: transitions}, initial) do
    bfs([initial], transitions, MapSet.new())
  end

  defp bfs([], _transitions, seen), do: seen

  defp bfs([state | rest], transitions, seen) do
    if MapSet.member?(seen, state) do
      bfs(rest, transitions, seen)
    else
      bfs(successors(transitions, state) ++ rest, transitions, MapSet.put(seen, state))
    end
  end

  # bfs walks two lawfully-shaped maps: the forward relation
  # (state => %{action => [to...]}) and the reverse predecessor index
  # (state => [from...]). Both are maps of state => lists-of-states after
  # one level; resolve successors shape-agnostically.
  defp successors(transitions, state) do
    case Map.get(transitions, state, %{}) do
      actions when is_map(actions) and actions != [] ->
        actions |> Map.values() |> List.flatten()

      [] ->
        []

      list when is_list(list) ->
        list

      other ->
        List.wrap(other)
    end
  end

  defp mode_proof(domain, mode, policy) do
    with {:ok, synthesized} <- synthesize(domain, mode, policy),
         {:ok, report} <- FOND.validate_policy(domain, synthesized, @initial_state, mode) do
      {:ok,
       %{
         semantics: mode,
         policy: synthesized,
         reachable_states: Map.fetch!(report, :reachable_states),
         reachable_count: Map.fetch!(report, :reachable_count),
         ignored_policy_states: Map.fetch!(report, :ignored_policy_states)
       }}
    end
  end

  defp synthesize(domain, mode, policy) do
    case Synthesis.synthesize(domain, @initial_state, mode) do
      {:ok, synthesized} ->
        {:ok, synthesized}

      {:error, detail} ->
        {:error, unsound_refusal(policy, mode, detail)}
    end
  end

  defp unsound_refusal(policy, mode, detail) do
    refusal = %{
      reason: :unsound_recovery_policy_domain,
      wire_code: "CRON-E011",
      policy: policy,
      detail: detail
    }

    if mode, do: Map.put(refusal, :mode, mode), else: refusal
  end
end
