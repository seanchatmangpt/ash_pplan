defmodule AshPPlan.Test.ThreeMonkeysFOND do
  @moduledoc """
  Pure-data FOND domain fixtures for the Three Monkeys exception-recovery
  branches, `MultimodalIntake`, and `ExceptionResolution` (v26.11.16 Module 04).

  Each scenario defines:
    * `name` — atom identifier
    * `initial` — entry state
    * `goal` — absorbing goal state
    * `transitions` — FOND transition map built through `AshPPlan.FOND.new/2`
    * `expected_policy` — exact `:strong_cyclic` policy map
    * `deadlock_mutation` — `%{state: state, transitions: mutated_map}` where a
      recovery branch is removed (dead end -> `:deadlock` + `:unavailable_policy_action`)
    * `stall_mutation` — `%{state: state, action: :stall, transitions: mutated_map}`
      where a recovery branch stalls in a closed loop (`:liveness` + `:not_strong_cyclic`)
  """

  alias AshPPlan.FOND

  @spec scenarios() :: [map()]
  def scenarios do
    [
      multimodal_intake(),
      exception_resolution(),
      monkey_dispatcher(),
      monkey_technician(),
      monkey_facility_manager()
    ]
  end

  @spec multimodal_intake() :: map()
  def multimodal_intake do
    transitions = %{
      received: %{ingest: [:parsed, :ocr_retry, :quarantined]},
      ocr_retry: %{retry_transduce: [:parsed, :ocr_retry]},
      quarantined: %{release_quarantine: [:parsed, :quarantined]},
      parsed: %{validate_envelope: [:envelope_validated, :gate_retry]},
      gate_retry: %{recheck_gates: [:envelope_validated]},
      envelope_validated: %{}
    }

    expected_policy = %{
      received: :ingest,
      ocr_retry: :retry_transduce,
      quarantined: :release_quarantine,
      parsed: :validate_envelope,
      gate_retry: :recheck_gates
    }

    build_scenario(
      :multimodal_intake,
      :received,
      :envelope_validated,
      transitions,
      expected_policy,
      %{state: :quarantined, transitions: Map.put(transitions, :quarantined, %{})},
      %{
        state: :quarantined,
        action: :stall,
        transitions: Map.put(transitions, :quarantined, %{stall: [:quarantined]})
      }
    )
  end

  @spec exception_resolution() :: map()
  def exception_resolution do
    transitions = %{
      exception_raised: %{detect: [:exception_detected]},
      exception_detected: %{retry_provider: [:provider_recovered, :provider_failed]},
      provider_recovered: %{close_exception: [:closed]},
      provider_failed: %{fallback_bidding: [:bid_accepted, :bid_retry]},
      bid_retry: %{rebid: [:provider_failed]},
      bid_accepted: %{close_exception: [:closed]},
      closed: %{}
    }

    expected_policy = %{
      exception_raised: :detect,
      exception_detected: :retry_provider,
      provider_recovered: :close_exception,
      provider_failed: :fallback_bidding,
      bid_retry: :rebid,
      bid_accepted: :close_exception
    }

    build_scenario(
      :exception_resolution,
      :exception_raised,
      :closed,
      transitions,
      expected_policy,
      %{state: :provider_failed, transitions: Map.put(transitions, :provider_failed, %{})},
      %{
        state: :provider_failed,
        action: :stall,
        transitions: Map.put(transitions, :provider_failed, %{stall: [:provider_failed]})
      }
    )
  end

  @doc "Monkey #1 (Dispatcher): no_show, EscalationBan, and GroundStop re-dispatch recovery."
  @spec monkey_dispatcher() :: map()
  def monkey_dispatcher do
    transitions = %{
      dispatch_pending: %{fanout: [:dispatched, :no_show, :escalation_banned]},
      no_show: %{redispatch_fanout: [:dispatch_pending]},
      escalation_banned: %{exclude_and_reroute: [:dispatch_pending]},
      dispatched: %{check_ground_stop: [:on_track, :ground_stopped]},
      ground_stopped: %{clear_ground_stop: [:dispatch_pending]},
      on_track: %{confirm_arrival: [:arrived]},
      arrived: %{}
    }

    expected_policy = %{
      dispatch_pending: :fanout,
      no_show: :redispatch_fanout,
      escalation_banned: :exclude_and_reroute,
      dispatched: :check_ground_stop,
      ground_stopped: :clear_ground_stop,
      on_track: :confirm_arrival
    }

    build_scenario(
      :monkey_dispatcher,
      :dispatch_pending,
      :arrived,
      transitions,
      expected_policy,
      %{state: :escalation_banned, transitions: Map.put(transitions, :escalation_banned, %{})},
      %{
        state: :ground_stopped,
        action: :stall,
        transitions: Map.put(transitions, :ground_stopped, %{stall: [:ground_stopped]})
      }
    )
  end

  @doc "Monkey #2 (Technician): ArrivalSelfie reject, ProcurePass hold, and over_nte recovery."
  @spec monkey_technician() :: map()
  def monkey_technician do
    transitions = %{
      at_site: %{submit_selfie: [:selfie_verified, :selfie_rejected]},
      selfie_rejected: %{retake_selfie: [:at_site]},
      selfie_verified: %{check_procurepass: [:pass_cleared, :procurepass_hold]},
      procurepass_hold: %{refresh_pass: [:selfie_verified]},
      pass_cleared: %{submit_quote: [:within_nte, :over_nte]},
      over_nte: %{revise_scope_or_bid: [:pass_cleared]},
      within_nte: %{complete_work: [:verified]},
      verified: %{}
    }

    expected_policy = %{
      at_site: :submit_selfie,
      selfie_rejected: :retake_selfie,
      selfie_verified: :check_procurepass,
      procurepass_hold: :refresh_pass,
      pass_cleared: :submit_quote,
      over_nte: :revise_scope_or_bid,
      within_nte: :complete_work
    }

    build_scenario(
      :monkey_technician,
      :at_site,
      :verified,
      transitions,
      expected_policy,
      %{state: :procurepass_hold, transitions: Map.put(transitions, :procurepass_hold, %{})},
      %{
        state: :selfie_rejected,
        action: :stall,
        transitions: Map.put(transitions, :selfie_rejected, %{stall: [:selfie_rejected]})
      }
    )
  end

  @doc "Monkey #3 (Facility Manager): approval_delayed, pending_scope, and nda_quarantined recovery."
  @spec monkey_facility_manager() :: map()
  def monkey_facility_manager do
    transitions = %{
      approval_requested: %{
        review_request: [:approved, :approval_delayed, :pending_scope, :nda_quarantined]
      },
      approval_delayed: %{await_manager: [:approval_requested]},
      pending_scope: %{clarify_scope: [:approval_requested]},
      nda_quarantined: %{release_nda: [:approval_requested]},
      approved: %{authorize_settlement: [:settled]},
      settled: %{}
    }

    expected_policy = %{
      approval_requested: :review_request,
      approval_delayed: :await_manager,
      pending_scope: :clarify_scope,
      nda_quarantined: :release_nda,
      approved: :authorize_settlement
    }

    build_scenario(
      :monkey_facility_manager,
      :approval_requested,
      :settled,
      transitions,
      expected_policy,
      %{state: :nda_quarantined, transitions: Map.put(transitions, :nda_quarantined, %{})},
      %{
        state: :approval_delayed,
        action: :stall,
        transitions: Map.put(transitions, :approval_delayed, %{stall: [:approval_delayed]})
      }
    )
  end

  defp build_scenario(name, initial, goal, transitions, expected_policy, deadlock_mut, stall_mut) do
    {:ok, domain} = FOND.new(transitions, [goal])
    {:ok, deadlock_domain} = FOND.new(deadlock_mut.transitions, [goal])
    {:ok, stall_domain} = FOND.new(stall_mut.transitions, [goal])

    %{
      name: name,
      initial: initial,
      goal: goal,
      transitions: transitions,
      domain: domain,
      expected_policy: expected_policy,
      deadlock_mutation: %{
        state: deadlock_mut.state,
        domain: deadlock_domain
      },
      stall_mutation: %{
        state: stall_mut.state,
        action: stall_mut.action,
        domain: stall_domain
      }
    }
  end
end

defmodule AshPPlan.Test.WorkOrderLifecycleFOND do
  @moduledoc """
  Pure-data FOND fixture for the NatFac work-order lifecycle (ARD Tier 2 §3).

  Seven stages, intake -> dispatch -> arrival -> approval -> verification ->
  settlement -> closed, with three nondeterministic actions:

    * `fanout`  from `:intake`            -> `:dispatched` | `:no_show` (retry loop)
    * `quote`   from `:arrived`           -> `:quoted_within_nte` | `:over_nte`
                                             (`:over_nte` -> `:exception` -> bidding fallback)
    * `request_approval` from `:quoted_within_nte`
                                          -> `:approved` | `:approval_delayed` (await loop)

  Every other action is deterministic. `:closed` is the only goal.

  `mutations/0` returns named variants of the transition relation whose only
  difference from `transitions/0` is the bidding fallback edge, so a court can
  prove the edge is load-bearing rather than decorative.
  """

  alias AshPPlan.FOND

  @stages [:intake, :dispatch, :arrival, :approval, :verification, :settlement, :closed]

  @goal :closed
  @initial :intake

  @transitions %{
    # stage 1: intake -- vendor fan-out may be accepted or produce a no-show
    intake: %{fanout: [:dispatched, :no_show]},
    no_show: %{retry: [:intake]},
    # stage 2: dispatch
    dispatched: %{arrive: [:arrived]},
    # stage 3: arrival -- the quote may land within or over the NTE
    arrived: %{quote: [:quoted_within_nte, :over_nte]},
    over_nte: %{raise_exception: [:exception]},
    # bidding fallback: the exception path re-enters the approval stage
    exception: %{bidding: [:quoted_within_nte]},
    # stage 4: approval -- may be granted or delayed; delay awaits and retries
    quoted_within_nte: %{request_approval: [:approved, :approval_delayed]},
    approval_delayed: %{await: [:quoted_within_nte]},
    # stage 5: verification
    approved: %{verify: [:verified]},
    # stage 6: settlement
    verified: %{settle: [:settled]},
    # stage 7: closed
    settled: %{close: [:closed]},
    closed: %{}
  }

  @doc "The seven lifecycle stage names, in order."
  def stages, do: @stages

  @doc "Initial state of the lifecycle."
  def initial, do: @initial

  @doc "The single goal state."
  def goal, do: @goal

  @doc "The intact transition relation."
  def transitions, do: @transitions

  @doc "Builds the intact domain through `AshPPlan.FOND.new/2`."
  def domain do
    {:ok, domain} = FOND.new(@transitions, [@goal])
    domain
  end

  @doc """
  The one strong-cyclic policy this domain admits: every non-goal state has
  exactly one action, so synthesis has no choice and the pinned value is the
  only lawful answer.
  """
  def expected_policy do
    %{
      intake: :fanout,
      no_show: :retry,
      dispatched: :arrive,
      arrived: :quote,
      over_nte: :raise_exception,
      exception: :bidding,
      quoted_within_nte: :request_approval,
      approval_delayed: :await,
      approved: :verify,
      verified: :settle,
      settled: :close
    }
  end

  @doc """
  Named mutations of the bidding fallback edge, each built through
  `AshPPlan.FOND.new/2`:

    * `:bidding_removed` -- `:exception` has no actions (dead end).
    * `:bidding_stalls`  -- `:exception` keeps one action, `stall`, whose only
      outcome is `:exception` itself (closed loop with no goal path).
  """
  def mutations do
    %{
      bidding_removed: mutate(%{exception: %{}}),
      bidding_stalls: mutate(%{exception: %{stall: [:exception]}})
    }
  end

  defp mutate(overrides) do
    {:ok, domain} = FOND.new(Map.merge(@transitions, overrides), [@goal])
    domain
  end
end
