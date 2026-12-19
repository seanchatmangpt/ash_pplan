defmodule AshPPlan.ReactorOutcomeTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.ReactorOutcome
  alias AshPPlan.ReactorOutcomeFixtures.{Fails, Halts, Succeeds}

  @moduletag :capture_log

  test "classifies Reactor public outcomes without changing them" do
    assert ReactorOutcome.state({:ok, :value}) == :succeeded
    assert ReactorOutcome.state({:ok, :value, :reactor}) == :succeeded
    assert ReactorOutcome.state({:halted, :reactor}) == :halted
    assert ReactorOutcome.state({:error, :boom}) == :failed
    assert ReactorOutcome.state(:unexpected) == :unknown

    assert ReactorOutcome.observe({:error, :boom}) == %{state: :failed, reason: :boom}
  end

  test "observes a real successful Reactor.run" do
    result = Reactor.run(Succeeds, %{value: 21})
    assert {:ok, 42} = result

    assert ReactorOutcome.state(result) == :succeeded
    assert ReactorOutcome.observe(result) == %{state: :succeeded, value: 42}
  end

  test "observes a real successful Reactor.run that returns the reactor" do
    result = Reactor.run(Succeeds, %{value: 2}, %{}, fully_reversible?: true)
    assert {:ok, 4, %Reactor{}} = result

    assert ReactorOutcome.state(result) == :succeeded
    assert %{state: :succeeded, value: 4, reactor: %Reactor{}} = ReactorOutcome.observe(result)
  end

  test "observes a genuinely halted Reactor.run" do
    result = Reactor.run(Halts, %{})
    assert {:halted, %Reactor{state: :halted} = reactor} = result

    assert ReactorOutcome.state(result) == :halted
    assert ReactorOutcome.observe(result) == %{state: :halted, reactor: reactor}
  end

  test "observes a real failed Reactor.run" do
    result = Reactor.run(Fails, %{})
    assert {:error, reason} = result

    assert ReactorOutcome.state(result) == :failed
    assert ReactorOutcome.observe(result) == %{state: :failed, reason: reason}
  end
end

defmodule AshPPlan.SchedulerTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Scheduler

  doctest AshPPlan.Scheduler

  setup do
    {:ok, server: start_supervised!({Scheduler, name: nil})}
  end

  test "delivers a scheduled message", %{server: server} do
    assert {:ok, id} = Scheduler.schedule({:send, self(), :fired}, 0, server: server)
    assert is_integer(id)
    assert_receive :fired, 2_000
    assert Scheduler.pending(server) == []
  end

  test "cancel prevents delivery and a second cancel is not_found", %{server: server} do
    assert {:ok, id} = Scheduler.schedule({:send, self(), :never}, 60_000, server: server)
    assert Scheduler.pending(server) == [id]
    assert :ok = Scheduler.cancel(server, id)
    assert Scheduler.pending(server) == []
    assert {:error, :not_found} = Scheduler.cancel(server, id)
    refute_received :never
  end

  test "mfa and fun jobs run in a task", %{server: server} do
    parent = self()
    assert {:ok, _} = Scheduler.schedule({Kernel, :send, [parent, :mfa]}, 0, server: server)
    assert {:ok, _} = Scheduler.schedule(fn -> send(parent, :fun) end, 0, server: server)
    assert_receive :mfa, 2_000
    assert_receive :fun, 2_000
  end

  test "invalid jobs and delays are typed refusals", %{server: server} do
    assert {:error, %{reason: :invalid_scheduler_job}} =
             Scheduler.schedule(:nope, 0, server: server)

    assert {:error, %{reason: :invalid_scheduler_delay}} =
             Scheduler.schedule({:send, self(), :x}, -1, server: server)
  end
end

defmodule AshPPlan.StandingLadderPropertyTest do
  @moduledoc """
  StreamData property court for `AshPPlan.Standing.Ladder.admit/1`,
  `AshPPlan.Standing.ladder/2`, `Standing.receipt/2`, and `Receipt.layer_term/1`.
  """

  use ExUnit.Case, async: true

  @moduletag :slow
  use ExUnitProperties

  alias AshPPlan.Standing
  alias AshPPlan.Standing.{Ladder, Receipt}

  @states Ladder.states()

  defp full_chain(k) do
    for i <- 1..k//1 do
      %{from: Enum.at(@states, i - 1), to: Enum.at(@states, i), evidence: "rung-#{i} evidence"}
    end
  end

  property "no skipped rung is accepted and admitted chains contain every single-rung step" do
    check all(
            k <- integer(0..9),
            noise <-
              list_of(constant(%{from: :OBSERVED, to: :OBSERVED, evidence: "loop"}),
                max_length: 3
              )
          ) do
      chain = full_chain(k)
      state = Enum.at(@states, k)

      assert {:ok, %{state: ^state, fact: :f, trail: trail}} =
               Ladder.admit(%{fact: :f, state: state, transitions: chain})

      if noise != [] do
        assert {:error, %{broken_term: "STL_extra_transitions", reason: :stl_extra_transitions}} =
                 Ladder.admit(%{fact: :f, state: state, transitions: chain ++ noise})
      end

      for i <- 1..k//1 do
        from_i = Ladder.index(Enum.at(@states, i - 1))
        to_i = Ladder.index(Enum.at(@states, i))

        assert Enum.any?(
                 trail,
                 &(Ladder.index(&1.from) == from_i and Ladder.index(&1.to) == to_i)
               )

        broken = List.delete_at(chain, i - 1)

        assert {:error, %{broken_term: "STL_missing_rung", missing_rung_index: j}} =
                 Ladder.admit(%{fact: :f, state: state, transitions: broken})

        assert j in 1..k
      end
    end
  end

  property "dangling facts are refused, never filled with a literal" do
    check all(
            k <- integer(0..9),
            fact <- one_of([constant(nil), constant(:__absent__)])
          ) do
      claim = %{state: Enum.at(@states, k), transitions: full_chain(k)}
      claim = if fact == :__absent__, do: claim, else: Map.put(claim, :fact, nil)

      assert {:error, %{broken_term: term}} = Ladder.admit(claim)
      assert term in ["STL_dangling_fact", "STL_malformed_claim"]
    end
  end

  property "admit/1 refuses arbitrary garbage claims typed" do
    garbage_gen =
      one_of(
        Enum.map(
          [
            nil,
            %{},
            %{fact: :f},
            %{fact: :f, state: :OBSERVED},
            %{fact: :f, state: :OBSERVED, transitions: nil},
            %{fact: :f, state: :OBSERVED, transitions: 42},
            %{fact: :f, state: "OBSERVED", transitions: []},
            %{fact: :f, state: 3.5, transitions: []},
            %{fact: :f, state: :OBSERVED, transitions: [nil, 5, "x"]},
            %{fact: :f, state: :OBSERVED, transitions: [%{from: :UNKNOWN}]},
            %{
              fact: :f,
              state: :OBSERVED,
              transitions: [%{from: :UNKNOWN, to: :OBSERVED, evidence: "   "}]
            },
            :atom_claim,
            [1, 2, 3]
          ],
          &constant/1
        )
      )

    check all(garbage <- garbage_gen) do
      assert {:error, %{broken_term: t}} = Ladder.admit(garbage)
      assert is_binary(t) and t != ""
    end
  end

  property "ladder/2, receipt/2, and layer_term/1 never crash on adversarial inputs" do
    run_gen =
      one_of(
        Enum.map(
          [
            %{},
            %{run_id: nil},
            %{events: nil},
            %{events: :junk},
            %{events: [nil, 5, "x"]},
            %{run_id: "r", events: [%{attributes: nil}]},
            %{run_id: "r", subject_id: "s", events: []},
            %{run_id: "r", subject_id: "s", events: [:x]},
            %{events: [], model: %{tasks: nil}, selection: :x},
            %{events: [], fond_gates: nil},
            %{events: [], fond_gates: [%{task: :t}]},
            %{events: "junk", model: :junk, selection: :junk, execution: :junk},
            %{
              run_id: 3,
              subject_id: 3,
              events: [:x, nil],
              model: :junk,
              selection: :junk,
              execution: :junk,
              consequence: :junk,
              fond_gates: :junk,
              observation: :junk
            },
            nil,
            :atom_run,
            42
          ],
          &constant/1
        )
      )

    check all(run <- run_gen) do
      case Standing.ladder(run) do
        {:ok, %{state: state, index: index, trail: trail}} ->
          assert index == Ladder.index(state)
          assert state == :UNKNOWN or trail != []

          trail
          |> Enum.map(& &1.to)
          |> Enum.reduce(0, fn to, prev ->
            assert Ladder.index(to) == prev + 1
            Ladder.index(to)
          end)

        {:error, %{broken_term: t}} ->
          assert is_binary(t) and t != ""
      end

      case Standing.receipt(run, replay_commands: :junk) do
        {:ok, _} -> :ok
        {:error, %{broken_term: t}} -> assert is_binary(t) and t != ""
      end

      layer = if is_atom(run) and not is_boolean(run), do: run, else: :bogus_layer
      assert {:error, %{broken_term: "R_unknown_layer"}} = Receipt.layer_term(layer)
    end
  end
end

defmodule AshPPlan.StateMachineTest do
  @moduledoc """
  Court for `AshPPlan.StateMachine` and `AshPPlan.StateMachine.Charts`:
  public `AshStateMachine.Info` parity, wildcard expansion, FOND projection,
  Ash-side refusal (`NoMatchingTransition` / `ValidNextState`), capability
  descriptor honesty, and anti-vacuity Mermaid chart edge validation.
  """
  use ExUnit.Case, async: true
  @moduletag :slow
  @moduletag :capture_log

  alias AshPPlan.{FOND, StateMachine}

  alias AshPPlan.DescriptorFixtures.{
    ConfiguredLifecycle,
    MinimalLifecycle,
    PlainResource,
    PolicyBypassGroupLifecycle,
    PolicyGuardedLifecycle
  }

  @integration AshPPlan.StateMachineIntegrationResource

  test "projects concrete transitions, wildcards, mixed sets, and deprecated exclusions into FOND" do
    {:ok, domain} =
      StateMachine.from_transitions(
        [:active, :renewal_pending, :payment_failed],
        [
          %{action: :begin_renewal, from: [:active], to: [:renewal_pending]},
          %{action: :renew, from: [:renewal_pending], to: [:active, :payment_failed]},
          %{action: :retry_payment, from: [:payment_failed], to: [:renewal_pending]}
        ],
        [:active]
      )

    assert FOND.actions(domain, :renewal_pending) == [:renew]
    assert FOND.outcomes(domain, :renewal_pending, :renew) == [:active, :payment_failed]

    {:ok, wild} =
      StateMachine.from_transitions(
        [:active, :cancelled],
        [
          %{action: :cancel, from: :*, to: [:cancelled]},
          %{action: :reset, from: [:cancelled], to: :*}
        ],
        [:cancelled]
      )

    assert FOND.outcomes(wild, :active, :cancel) == [:cancelled]
    assert FOND.outcomes(wild, :cancelled, :reset) == [:active, :cancelled]

    {:ok, act_wild} =
      StateMachine.from_transitions(
        [:active, :cancelled],
        [%{action: :*, from: [:active], to: [:cancelled]}],
        [:cancelled],
        wildcard_actions: [:cancel, :expire]
      )

    assert FOND.actions(act_wild, :active) == [:cancel, :expire]
    assert FOND.outcomes(act_wild, :active, :cancel) == [:cancelled]
    assert FOND.outcomes(act_wild, :active, :expire) == [:cancelled]

    {:ok, dep} =
      StateMachine.from_transitions(
        [:active, :cancelled, :retired],
        [
          %{action: :cancel, from: :*, to: [:cancelled]},
          %{action: :restore_legacy, from: [:retired], to: [:active]}
        ],
        [:cancelled],
        wildcard_states: [:active, :cancelled]
      )

    assert FOND.actions(dep, :retired) == [:restore_legacy]
    assert FOND.outcomes(dep, :retired, :cancel) == []
    assert FOND.outcomes(dep, :active, :cancel) == [:cancelled]

    {:ok, mixed} =
      StateMachine.from_transitions(
        [:active, :cancelled, :retired],
        [
          %{action: :cancel, from: [:*, :retired], to: [:cancelled, :*]},
          %{action: :restore, from: [:cancelled], to: [:*]}
        ],
        [:cancelled],
        wildcard_states: [:active, :cancelled]
      )

    assert FOND.actions(mixed, :retired) == [:cancel]
    assert FOND.outcomes(mixed, :retired, :cancel) == [:active, :cancelled]
    assert FOND.outcomes(mixed, :active, :cancel) == [:active, :cancelled]
    assert FOND.outcomes(mixed, :cancelled, :cancel) == [:active, :cancelled]

    {:ok, self_wild} =
      StateMachine.from_transitions(
        [:active, :cancelled],
        [%{action: :cancel, from: :*, to: [:*]}],
        [:cancelled]
      )

    assert FOND.outcomes(self_wild, :active, :cancel) == [:active, :cancelled]

    assert {:ok, ret_goal} =
             StateMachine.from_transitions(
               [:active, :retired],
               [%{action: :retire, from: [:active], to: [:retired]}],
               [:retired],
               wildcard_states: [:active]
             )

    assert ret_goal.goals == MapSet.new([:retired])
  end

  test "from_transitions and from_resource refuse invalid wildcards, undeclared states, and bad goals" do
    assert {:error, %{reason: :wildcard_action_requires_actions}} =
             StateMachine.from_transitions(
               [:active, :cancelled],
               [%{action: :*, from: :*, to: [:cancelled]}],
               [:cancelled]
             )

    assert {:error, %{reason: :unknown_wildcard_state, states: [:missing]}} =
             StateMachine.from_transitions(
               [:active],
               [%{action: :advance, from: [:active], to: [:active]}],
               [],
               wildcard_states: [:active, :missing]
             )

    assert {:error, %{reason: :unknown_state_in_transition, states: [:missing]}} =
             StateMachine.from_transitions([:active], [
               %{action: :advance, from: [:active], to: [:missing]}
             ])

    assert {:error, %{reason: :unknown_goal_states, states: [:ghost, :missing]}} =
             StateMachine.from_transitions(
               [:active, :cancelled],
               [%{action: :cancel, from: [:active], to: [:cancelled]}],
               [:missing, :cancelled, :ghost]
             )

    assert {:error, %{reason: :invalid_goal_states, goals: :cancelled}} =
             StateMachine.from_transitions(
               [:active, :cancelled],
               [%{action: :cancel, from: [:active], to: [:cancelled]}],
               :cancelled
             )

    assert {:error, %{reason: :unknown_goal_states, states: [:nonexistent]}} =
             StateMachine.from_resource(@integration, [:cancelled, :nonexistent])

    assert {:ok, _} = StateMachine.from_resource(@integration, [:legacy])
  end

  test "describe_resource matches fresh AshStateMachine.Info read and names real upstream authority" do
    assert {:ok, lifecycle} = StateMachine.describe_resource(@integration)

    public_all = @integration |> AshStateMachine.Info.state_machine_all_states() |> Enum.sort()

    public_dep =
      @integration |> AshStateMachine.Info.state_machine_deprecated_states!() |> Enum.sort()

    public_tr =
      @integration
      |> AshStateMachine.Info.state_machine_transitions()
      |> Enum.map(
        &%{
          action: &1.action,
          from: Enum.sort(List.wrap(&1.from)),
          to: Enum.sort(List.wrap(&1.to))
        }
      )
      |> Enum.sort_by(&{&1.action, &1.from, &1.to})

    assert lifecycle.owner == AshStateMachine

    assert lifecycle.state_attribute ==
             AshStateMachine.Info.state_machine_state_attribute!(@integration)

    assert lifecycle.states == Enum.sort(public_all ++ public_dep)
    assert lifecycle.wildcard_states == public_all
    assert lifecycle.deprecated_states == public_dep

    assert lifecycle.initial_states ==
             AshStateMachine.Info.state_machine_initial_states!(@integration)

    assert lifecycle.default_initial_state == :pending
    assert :legacy in lifecycle.states and :legacy not in lifecycle.wildcard_states

    assert Enum.map(lifecycle.transitions, &%{action: &1.action, from: &1.from, to: &1.to})
           |> Enum.sort_by(&{to_string(&1.action), &1.from, &1.to}) ==
             Enum.sort_by(public_tr, &{to_string(&1.action), &1.from, &1.to})

    assert lifecycle.wildcard_actions ==
             @integration
             |> Ash.Resource.Info.actions()
             |> Enum.filter(&(&1.type == :update))
             |> Enum.map(& &1.name)
             |> Enum.sort()

    assert lifecycle.authority.inspect == AshStateMachine.Info
    assert lifecycle.authority.mutate == AshStateMachine
    assert lifecycle.authority.policy_check == AshStateMachine.Checks.ValidNextState
    assert lifecycle.authority.transition_change == AshStateMachine.BuiltinChanges.TransitionState
    assert lifecycle.authority.diagrams == AshStateMachine.Charts

    assert lifecycle.capabilities.atomic_transition?
    assert lifecycle.capabilities.wildcard_transitions?
    assert lifecycle.capabilities.deprecated_states_configured?
    assert lifecycle.capabilities.diagrams?
    assert lifecycle.capabilities.supported.policy_preflight?
    refute lifecycle.capabilities.policy_preflight?
    refute lifecycle.capabilities.configured.policy_preflight?

    assert {:ok, domain} = StateMachine.from_resource(@integration, [:cancelled])
    assert FOND.actions(domain, :pending) == [:advance, :cancel]
    assert FOND.outcomes(domain, :pending, :cancel) == [:cancelled]
    assert FOND.actions(domain, :legacy) == []

    pending = struct(@integration, state: :pending)

    assert StateMachine.possible_next_states(pending) ==
             {:ok, AshStateMachine.possible_next_states(pending)}

    assert {:ok, next_adv} = StateMachine.possible_next_states(pending, :advance)
    assert :complete in next_adv and :cancelled in next_adv
    assert Enum.find(lifecycle.transitions, &(&1.action == :*)).to == [:cancelled]
  end

  test "capability descriptor separates supported vs configured and matches real Ash enforcement" do
    assert {:ok, min} = StateMachine.capabilities(MinimalLifecycle)

    assert min.atomic_transition? and min.possible_next_states? and min.create_initial_state? and
             min.diagrams?

    refute min.wildcard_transitions? or min.policy_preflight? or min.next_state_change? or
             min.upsert_transition? or min.deprecated_states_configured?

    assert Map.drop(min, [:supported, :configured]) == min.configured
    assert Enum.all?(Map.values(min.supported))

    {:ok, version} = Application.spec(:ash_state_machine, :vsn) |> to_string() |> Version.parse()
    assert min.state_always_selected? == (Version.compare(version, "0.2.14") != :lt)

    Ash.create!(MinimalLifecycle, %{state: :draft})

    assert [%Ash.NotLoaded{} | _] =
             MinimalLifecycle |> Ash.Query.select([:id]) |> Ash.read!() |> Enum.map(& &1.state)

    assert {:ok, cfg} = StateMachine.capabilities(ConfiguredLifecycle)

    assert cfg.wildcard_transitions? and cfg.next_state_change? and cfg.upsert_transition? and
             cfg.deprecated_states_configured? and cfg.atomic_transition?

    refute cfg.policy_preflight?

    assert {:ok, cfg_lc} = StateMachine.describe_resource(ConfiguredLifecycle)
    assert cfg_lc.deprecated_states == [:legacy] and :legacy in cfg_lc.wildcard_states

    assert cfg_lc.wildcard_states ==
             Enum.sort(AshStateMachine.Info.state_machine_all_states(ConfiguredLifecycle))

    assert cfg_lc.wildcard_actions == [:advance, :archive, :restore]

    assert {:ok, cfg_dom} = StateMachine.from_resource(ConfiguredLifecycle, [:archived])
    assert FOND.outcomes(cfg_dom, :complete, :archive) == [:archived]
    assert FOND.outcomes(cfg_dom, :complete, :restore) == [:archived]
    assert FOND.outcomes(cfg_dom, :complete, :upsert_pending) == [:pending]
    assert FOND.actions(cfg_dom, :complete) == [:advance, :archive, :restore, :upsert_pending]
    assert FOND.actions(cfg_dom, :pending) == [:advance, :upsert_pending]

    assert {:ok, guarded} = StateMachine.capabilities(PolicyGuardedLifecycle)
    assert guarded.policy_preflight? and guarded.configured.policy_preflight?
    assert {:ok, cp} = AshPPlan.control_plane(PolicyGuardedLifecycle)
    assert cp.closure.lifecycle_policy_preflight?

    assert {:ok, bypass} = StateMachine.capabilities(PolicyBypassGroupLifecycle)
    assert bypass.policy_preflight? and bypass.configured.policy_preflight?

    # Fixture setup uses authorize?: false; assertions below test Ash.can? / Ash.update directly.
    draft = Ash.create!(PolicyGuardedLifecycle, %{state: :draft}, authorize?: false)
    assert Ash.can?({draft, :publish}, nil)
    published = draft |> Ash.Changeset.for_update(:publish, %{}) |> Ash.update!(authorize?: false)
    refute Ash.can?({published, :publish}, nil)

    assert {:error, err} = published |> Ash.Changeset.for_update(:publish, %{}) |> Ash.update()

    assert [%AshStateMachine.Errors.NoMatchingTransition{action: :publish, old_state: :published}] =
             Enum.filter(err.errors, &match?(%AshStateMachine.Errors.NoMatchingTransition{}, &1))

    assert {:ok, []} = StateMachine.possible_next_states(published)
    assert {:ok, pg_dom} = StateMachine.from_resource(PolicyGuardedLifecycle, [:published])
    assert FOND.outcomes(pg_dom, :draft, :publish) == [:published]
    assert FOND.actions(pg_dom, :published) == []
  end

  test "possible_next_states observes records, handles :all and wildcards, and refuses invalid inputs" do
    assert AshStateMachine.Info.state_machine_default_initial_state(MinimalLifecycle) ==
             {:ok, :draft}

    draft = Ash.create!(MinimalLifecycle, %{})
    assert draft.state == :draft
    assert {:ok, [:published]} = StateMachine.possible_next_states(draft)
    assert {:ok, [:published]} = AshPPlan.state_machine_next_states(draft)
    assert {:ok, [:published]} = AshPPlan.state_machine_next_states(draft, :publish)
    assert {:ok, []} = StateMachine.possible_next_states(draft, :all)
    assert AshStateMachine.possible_next_states(draft, :all) == []

    published = draft |> Ash.Changeset.for_update(:publish, %{}) |> Ash.update!()
    assert published.state == :published
    assert {:ok, []} = StateMachine.possible_next_states(published)

    assert {:ok, [:archived]} =
             StateMachine.possible_next_states(
               struct(ConfiguredLifecycle, state: :complete),
               :restore
             )

    # In ash_state_machine 0.2.13, Map.fetch!(record, :state) returns %Ash.NotLoaded{}
    # without raising, which matches no `from: [:draft]` transition and yields [].
    assert {:ok, []} = StateMachine.possible_next_states(Map.put(draft, :state, %Ash.NotLoaded{}))

    assert {:error, %{reason: :unknown_state_machine_action, action: :missing}} =
             StateMachine.possible_next_states(draft, :missing)

    assert {:error, %{reason: :invalid_state_machine_action, action: "publish"}} =
             StateMachine.possible_next_states(draft, "publish")

    assert {:error, %{reason: :not_an_ash_resource, resource: URI}} =
             StateMachine.possible_next_states(%URI{})

    assert {:error, %{reason: :ash_state_machine_not_configured}} =
             StateMachine.possible_next_states(%PlainResource{})

    assert {:error, %{reason: :invalid_state_machine_record}} =
             StateMachine.possible_next_states(%{state: :draft})

    assert {:error, %{reason: :not_an_ash_resource, resource: NoSuch.Module}} =
             StateMachine.describe_resource(NoSuch.Module)

    assert {:error, %{reason: :not_an_ash_resource, resource: URI}} =
             StateMachine.from_resource(URI)

    assert {:error, %{reason: :ash_state_machine_not_configured}} =
             StateMachine.capabilities(PlainResource)
  end

  test "Mermaid charts project only edges declared in the resolved lifecycle (anti-vacuity)" do
    assert {:ok, lifecycle} = StateMachine.describe_resource(@integration)
    assert {:ok, state_diagram} = AshPPlan.StateMachine.Charts.render(@integration, :state)
    assert {:ok, flowchart} = AshPPlan.StateMachine.Charts.render(@integration, :flow)

    assert String.starts_with?(state_diagram, "stateDiagram-v2")
    assert String.starts_with?(flowchart, "flowchart TD")
    assert state_diagram =~ "pending" and state_diagram =~ "complete"
    assert flowchart =~ "pending" and flowchart =~ "complete"

    edge_regex = ~r/(\w+)\s*-->\s*(?:\|[^|]*\|\s*)?(\w+)/

    for diagram <- [state_diagram, flowchart],
        [_full, from, to] <- Regex.scan(edge_regex, diagram) do
      from_a = String.to_atom(from)
      to_a = String.to_atom(to)
      assert from_a in lifecycle.states and to_a in lifecycle.states

      assert Enum.any?(
               lifecycle.transitions,
               &(from_a in List.wrap(&1.from) and to_a in List.wrap(&1.to))
             )
    end
  end
end
