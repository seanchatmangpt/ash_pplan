defmodule AshPPlan.FONDHardenH4Test do
  @moduledoc """
  Hardening and epistemic-horizon court for the FOND supervision surface
  (absorbing `horizon_test.exs`): `PolicySupervisor` reconstruction horizon,
  `PolicySwitch` mode-sweep horizon, `Recovery` routing, failed-synthesis budget
  burn, malformed options/counterexamples/differential checks, seeded `Corpus`
  invariants, run isolation, and fail-closed `SupervisionSession` provider churn.
  Real collaborators only; nothing is stubbed.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.FOND

  alias AshPPlan.FOND.{
    Corpus,
    Counterexample,
    Differential,
    PolicySupervisor,
    PolicySwitch,
    ProviderRegistry,
    Recovery,
    SupervisionSession,
    Synthesis
  }

  @sha512_hex ~r/\A[0-9a-f]{128}\z/

  defp looping_domain,
    do: FOND.new(%{pending: %{promote: [:done, :pending]}, done: %{}}, [:done])

  defp solvable_domain,
    do: FOND.new(%{pending: %{go: [:done]}, done: %{}}, [:done])

  # No synthesized policy can admit a losing outcome, so the struct data is the
  # only way to reach the failed-synthesis observe branch.
  defp losing_supervisor(horizon) do
    {:ok, domain} = FOND.new(%{pending: %{go: [:done, :limbo]}, limbo: %{}}, [:done])

    %PolicySupervisor{
      domain: domain,
      state: :pending,
      mode: :strong,
      policy: %{pending: :go},
      epoch: 0,
      horizon: horizon,
      attempts: 0
    }
  end

  describe "PolicySupervisor epistemic horizon" do
    test "defaults to horizon 9, attempts 0; observe exhausts deterministically with a sha512 witness" do
      {:ok, domain} = looping_domain()
      {:ok, s0} = PolicySupervisor.start(domain, :pending)
      assert s0.horizon == 9 and s0.attempts == 0
      refute PolicySupervisor.horizon_exceeded?(s0)

      {:ok, s} = PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: 2)
      assert {:ok, s1} = PolicySupervisor.observe(s, 0, :pending)
      assert s1.attempts == 1 and s1.epoch == 1
      refute PolicySupervisor.horizon_exceeded?(s1)

      assert {:ok, s2} = PolicySupervisor.observe(s1, 1, :pending)
      assert s2.attempts == 2
      assert PolicySupervisor.horizon_exceeded?(s2)

      assert {:error, {:horizon_exceeded, 2, witness}} = PolicySupervisor.observe(s2, 2, :pending)
      assert witness =~ @sha512_hex

      assert {:error, {:horizon_exceeded, 2, ^witness}} =
               PolicySupervisor.observe(s2, 2, :pending)

      # Different horizon state produces a different witness; exhaustion outranks bogus outcomes.
      {:ok, s3} = PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: 3)

      s3 =
        Enum.reduce(0..2, s3, fn epoch, acc ->
          {:ok, next} = PolicySupervisor.observe(acc, epoch, :pending)
          next
        end)

      assert {:error, {:horizon_exceeded, 3, other}} = PolicySupervisor.observe(s3, 3, :pending)
      refute witness == other

      assert {:error, {:horizon_exceeded, 2, _}} =
               PolicySupervisor.observe(s2, 2, :impossible_state)
    end

    test "goal domain honors horizon and needs no policy entry; stale epoch outranks horizon" do
      {:ok, d} = solvable_domain()
      {:ok, s} = PolicySupervisor.start(d, :pending, :strong_cyclic, horizon: 1)
      assert {:ok, s1} = PolicySupervisor.observe(s, 0, :done)
      assert s1.state == :done
      assert PolicySupervisor.horizon_exceeded?(s1)
      assert {:error, {:horizon_exceeded, 1, _}} = PolicySupervisor.observe(s1, 1, :done)

      {:ok, loop} = looping_domain()
      {:ok, s0} = PolicySupervisor.start(loop, :pending, :strong_cyclic, horizon: 0)
      assert {:error, {:stale_epoch, 5, 0}} = PolicySupervisor.observe(s0, 5, :pending)
    end

    test "failed observe synthesis burns budget and terminates at K_max" do
      sup = losing_supervisor(9)

      assert {:error, {:synthesis_failed, {:unsolvable, :strong, [:limbo]}, burned}} =
               PolicySupervisor.observe(sup, 0, :limbo)

      assert burned.attempts == 1
      refute PolicySupervisor.horizon_exceeded?(sup)

      {final, result} =
        Enum.reduce_while(1..50, {losing_supervisor(3), nil}, fn _i, {s, acc} ->
          case PolicySupervisor.observe(s, s.epoch, :limbo) do
            {:ok, next} -> {:cont, {next, acc}}
            {:error, {:synthesis_failed, _reason, burned}} -> {:cont, {burned, acc}}
            {:error, _} = err -> {:halt, {s, err}}
          end
        end)

      assert {:error, {:horizon_exceeded, 3, witness}} = result
      assert witness =~ @sha512_hex
      assert final.attempts == 2
      refute PolicySupervisor.horizon_exceeded?(final)
    end
  end

  describe "replace_domain -- reconstruction consumes the horizon" do
    test "unbounded replace_domain and interleaved observe/replace_domain terminate at K_max" do
      {:ok, domain} = looping_domain()
      {:ok, other} = solvable_domain()
      {:ok, s} = PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: 3)

      s =
        Enum.reduce(1..3, s, fn _i, sup ->
          assert {:ok, sup} = PolicySupervisor.replace_domain(sup, other)
          assert sup.attempts == sup.epoch
          sup
        end)

      assert PolicySupervisor.horizon_exceeded?(s)

      assert {:error, {:horizon_exceeded, 3, witness}} =
               PolicySupervisor.replace_domain(s, other)

      assert witness =~ @sha512_hex

      assert {:error, {:horizon_exceeded, 3, _}} =
               PolicySupervisor.replace_domain(s, :not_a_domain)

      {:ok, si} = PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: 4)
      {:ok, si} = PolicySupervisor.observe(si, 0, :pending)
      {:ok, si} = PolicySupervisor.replace_domain(si, domain)
      {:ok, si} = PolicySupervisor.observe(si, 2, :pending)
      {:ok, si} = PolicySupervisor.replace_domain(si, domain)
      assert si.attempts == 4 and PolicySupervisor.horizon_exceeded?(si)
      assert {:error, {:horizon_exceeded, 4, _}} = PolicySupervisor.observe(si, 4, :pending)
      assert {:error, {:horizon_exceeded, 4, _}} = PolicySupervisor.replace_domain(si, domain)
    end

    test "failed replace_domain consumes budget across horizons 2 and 1" do
      {:ok, domain} = looping_domain()
      {:ok, dead} = FOND.new(%{pending: %{fail: [:dead]}, dead: %{}}, [:done])
      {:ok, other} = solvable_domain()

      {:ok, s} = PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: 2)

      assert {:error, {:synthesis_failed, {:unsolvable, :strong_cyclic, _}, burned}} =
               PolicySupervisor.replace_domain(s, dead)

      assert burned.attempts == 1
      refute PolicySupervisor.horizon_exceeded?(burned)

      assert {:ok, s2} = PolicySupervisor.replace_domain(burned, other)
      assert s2.attempts == 2 and PolicySupervisor.horizon_exceeded?(s2)
      assert {:error, {:horizon_exceeded, 2, _}} = PolicySupervisor.replace_domain(s2, other)

      {:ok, s1} = PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: 1)
      assert {:error, {:horizon_exceeded, 1, _}} = PolicySupervisor.replace_domain(s1, dead)
    end
  end

  describe "PolicySwitch and Recovery" do
    test "mode-sweep horizon enforces determinism on failure and admits succeeding sweeps" do
      {:ok, dead} = FOND.new(%{pending: %{fail: [:dead]}, dead: %{}, done: %{}}, [:done])

      assert {:error, %{reason: :no_admitted_policy, attempted_modes: modes}} =
               PolicySwitch.select(dead, :pending)

      assert length(modes) == 2

      assert {:error, {:horizon_exceeded, 1, w1}} =
               PolicySwitch.select(dead, :pending, horizon: 1)

      assert w1 =~ @sha512_hex

      assert {:error, {:horizon_exceeded, 1, ^w1}} =
               PolicySwitch.select(dead, :pending, horizon: 1)

      assert {:error, {:horizon_exceeded, 2, w2}} =
               PolicySwitch.select(dead, :pending,
                 horizon: 2,
                 modes: [:strong, :strong_cyclic, :strong]
               )

      refute w1 == w2

      {:ok, strong} = solvable_domain()
      assert {:ok, %{mode: :strong}} = PolicySwitch.select(strong, :pending, horizon: 1)

      {:ok, loop} = looping_domain()
      assert {:ok, %{mode: :strong_cyclic}} = PolicySwitch.select(loop, :pending, horizon: 2)
    end

    test "Recovery.route preserves subject on horizon and supervisor refusals without disturbing existing routes" do
      route = Recovery.route({:error, {:horizon_exceeded, 9, "witnesshex"}})

      assert %{
               action: :epistemic_horizon,
               horizon: 9,
               witness: "witnesshex",
               preserve_subject: true
             } =
               route

      assert Recovery.route({:error, {:unsolvable, :strong, [:x]}}).action ==
               :respecify_or_expand_domain

      assert Recovery.route(%{reason: :not_strong}).action == :try_strong_cyclic
      refute Recovery.route(%{reason: :unknown_initial_state}).preserve_subject

      for err <- [
            {:error, {:missing_policy_action, :pending}},
            {:error, {:unadmitted_outcome, :pending, :boom}}
          ] do
        r = Recovery.route(err)
        assert r.action == :resynthesize and r.preserve_subject
      end
    end
  end

  describe "malformed options and court inputs stay typed" do
    test "invalid horizon/modes return typed refusals; empty modes return no_admitted_policy" do
      {:ok, domain} = solvable_domain()

      for bad <- [:foo, -1, 1.5, "3"] do
        assert {:error, {:invalid_horizon, ^bad}} =
                 PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: bad)
      end

      for bad <- [:foo, -1, 1.5, nil] do
        assert {:error, {:invalid_horizon, ^bad}} =
                 PolicySwitch.select(domain, :pending, horizon: bad)
      end

      for bad <- [:strong, {:strong, :strong_cyclic}, "modes"] do
        assert {:error, {:invalid_modes, ^bad}} =
                 PolicySwitch.select(domain, :pending, modes: bad)
      end

      assert {:error, %{reason: :no_admitted_policy, attempted_modes: []}} =
               PolicySwitch.select(domain, :pending, modes: [])
    end

    test "Counterexample and Differential stay typed under malformed inputs" do
      subject = %{id: "subject-x"}
      ce = Counterexample.from_validator(subject, %{losing_states: [:a]})

      assert %{
               class: :unclassifiable_validator_result,
               source: :validator,
               raw: %{losing_states: [:a]}
             } =
               ce

      {:ok, domain} = solvable_domain()
      {:ok, policy} = Synthesis.synthesize(domain, :pending, :strong)

      assert {:error,
              %{
                reason: :differential_mismatch,
                native_verdict: :admitted,
                independent_verdict: :unknown
              }} =
               Differential.check(domain, policy, :pending, :strong, fn _ ->
                 %{unexpected: :shape}
               end)

      assert {:ok,
              %{verdict: :refused, agreement: true, counterexamples: [native_ce, checker_ce]}} =
               Differential.compare(subject, {:error, %{reason: :deadlock}}, %{
                 verdict: :refused,
                 kind: :deadlock
               })

      assert native_ce.class == :deadlock and checker_ce.class == :deadlock

      assert {:error,
              %{
                reason: :differential_mismatch,
                native_verdict: :refused,
                independent_verdict: :refused
              }} =
               Differential.compare(subject, {:error, %{reason: :deadlock}}, {:error, :whatever})

      assert Counterexample.from_checker(subject, {:error, :whatever}).class ==
               :unclassifiable_checker_result
    end
  end

  describe "seeded corpus, isolation, and supervision session" do
    test "Corpus.seeded(60) produces valid deterministic domains and verifiable policies" do
      assert Corpus.seeded(10) == Corpus.seeded(10)
      assert Corpus.seeded(10, {1, 2, 3}) == Corpus.seeded(10, {1, 2, 3})
      refute Corpus.seeded(10) == Corpus.seeded(10, {1, 2, 3})

      for kase <- Corpus.seeded(60) do
        {:ok, domain} = FOND.new(kase.transitions, kase.goals)
        assert {:ok, ^domain} = FOND.new(kase.transitions, kase.goals)

        for initial <- MapSet.to_list(domain.states) do
          case Synthesis.synthesize(domain, initial, :strong_cyclic) do
            {:ok, policy} ->
              assert {:ok, %{semantics: :strong_cyclic}} =
                       FOND.validate_policy(domain, policy, initial, :strong_cyclic)

            {:error, {:unsolvable, :strong_cyclic, witness}} ->
              assert initial in witness and witness == Enum.sort(witness)
          end
        end
      end
    end

    test "attempts never leak across independent supervisors or fresh starts" do
      {:ok, domain} = looping_domain()
      {:ok, a} = PolicySupervisor.start(domain, :pending)
      {:ok, b} = PolicySupervisor.start(domain, :pending)
      assert a.attempts == 0 and b.attempts == 0

      assert {:ok, a1} = PolicySupervisor.observe(a, 0, :pending)
      assert a1.attempts == 1 and b.attempts == 0

      b_final =
        Enum.reduce(1..9, b, fn i, sup ->
          assert {:ok, sup} = PolicySupervisor.observe(sup, i - 1, :pending)
          sup
        end)

      assert b_final.attempts == 9 and PolicySupervisor.horizon_exceeded?(b_final)
      assert {:error, {:horizon_exceeded, 9, _}} = PolicySupervisor.observe(b_final, 9, :pending)

      {:ok, s} = PolicySupervisor.start(domain, :pending, :strong_cyclic, horizon: 1)
      {:ok, s1} = PolicySupervisor.observe(s, 0, :pending)
      assert PolicySupervisor.horizon_exceeded?(s1)

      {:ok, fresh} = PolicySupervisor.start(domain, :pending, :strong_cyclic)
      refute PolicySupervisor.horizon_exceeded?(fresh)
      assert {:ok, _} = PolicySupervisor.observe(fresh, 0, :pending)
    end

    test "SupervisionSession fails closed on stale generation and unhealthy sole provider" do
      {:ok, domain} = solvable_domain()
      {:ok, policy_sup} = PolicySupervisor.start(domain, :pending)
      registry = ProviderRegistry.new([%{id: :only, cost: 0}])
      assert {:ok, session} = SupervisionSession.start(policy_sup, registry, [])

      assert {:error, {:stale_generation, 99, _}} =
               SupervisionSession.observe_provider_health(session, 99, :only, false)

      assert {:error, {:no_provider, []}} =
               SupervisionSession.observe_provider_health(
                 session,
                 session.registry.generation,
                 :only,
                 false
               )

      {:ok, registry2} =
        ProviderRegistry.observe_health(
          session.registry,
          session.registry.generation,
          :only,
          false
        )

      assert {:error, {:provider_unhealthy, :only}} =
               SupervisionSession.intent(%{session | registry: registry2})
    end
  end
end

defmodule AshPPlan.FOND.ReplayTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.FOND.Replay

  defp domain do
    {:ok, d} = FOND.new(%{pending: %{go: [:pending, :done]}, done: %{}}, [:done])
    d
  end

  test "same exact subject and seed manufacture the same replay identity" do
    d = domain()
    opts = [seed: {7, 11, 13}]

    assert {:ok, first} = Replay.build(d, %{pending: :go}, :pending, :strong_cyclic, opts)
    assert {:ok, second} = Replay.build(d, %{pending: :go}, :pending, :strong_cyclic, opts)
    assert Replay.fingerprint(first) == Replay.fingerprint(second)
    assert first.subject.id == second.subject.id
  end

  test "hashable?/1 totality matrix and build/5 pre-flight refusals" do
    fun = fn :x -> :x end

    for term <- [
          fun,
          self(),
          make_ref(),
          [1, 2, fun],
          %{k: self()},
          {1, make_ref()},
          %{a: [1, %{b: {1, fn -> :boom end}}]}
        ] do
      refute Replay.hashable?(term), "expected unhashable: #{inspect(term)}"
    end

    big_map = Map.new(1..100_000, fn i -> {:"key_#{i}", i} end)

    for term <- [:ok, 42, "bin", [], big_map, {1, %{a: [:x]}}] do
      assert Replay.hashable?(term)
    end

    d = domain()

    assert {:error, {:unhashable_term, :initial}} =
             Replay.build(d, %{pending: :go}, %{pending: self()}, :strong_cyclic)

    assert {:error, {:unhashable_term, :seed}} =
             Replay.build(d, %{pending: :go}, :pending, :strong_cyclic, seed: fn -> :boom end)

    assert {:ok, _bundle} = Replay.build(d, %{pending: :go}, :pending, :strong_cyclic)
  end
end

defmodule AshPPlan.FOND.SemanticRealityCourtTest do
  @moduledoc """
  Court for `AshPPlan.FOND`: validates and synthesizes candidate strong and
  strong-cyclic policies purely (no actuation side effects), with dead-end,
  losing-cycle, and domain-hygiene refusals.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.FOND.Synthesis

  defp nondet_domain do
    {:ok, domain} =
      FOND.new(%{pending: %{attempt: [:pending, :succeeded]}, succeeded: %{}}, [:succeeded])

    domain
  end

  defp dead_end_domain do
    {:ok, domain} =
      FOND.new(%{walking: %{step: [:pit, :summit]}, pit: %{}, summit: %{}}, [:summit])

    domain
  end

  describe "validate_policy/4 and synthesize/3" do
    test "deterministic domain validates and synthesizes under :strong and default :strong_cyclic" do
      {:ok, one} = FOND.new(%{ready: %{fire: [:succeeded]}, succeeded: %{}}, [:succeeded])

      assert {:ok, report} = FOND.validate_policy(one, %{ready: :fire}, :ready, :strong)
      assert report.semantics == :strong
      assert report.initial == :ready
      assert report.reachable_states == [:ready, :succeeded]
      assert report.reachable_count == 2
      assert report.ignored_policy_states == []

      assert {:ok, %{semantics: :strong_cyclic}} =
               FOND.validate_policy(one, %{ready: :fire}, :ready)

      {:ok, two} = FOND.new(%{a: %{go: [:b]}, b: %{go: [:goal]}, goal: %{}}, [:goal])
      assert {:ok, %{a: :go, b: :go} = policy} = Synthesis.synthesize(two, :a, :strong)
      assert {:ok, %{semantics: :strong}} = FOND.validate_policy(two, policy, :a, :strong)
    end

    test "nondeterministic retry admits :strong_cyclic only and matches solvable_states/2" do
      domain = nondet_domain()
      policy = %{pending: :attempt}

      assert {:error, %{reason: :not_strong, losing_states: [:pending]}} =
               FOND.validate_policy(domain, policy, :pending, :strong)

      assert {:ok,
              %{
                semantics: :strong_cyclic,
                reachable_states: [:pending, :succeeded],
                reachable_count: 2
              }} =
               FOND.validate_policy(domain, policy, :pending, :strong_cyclic)

      assert {:error, {:unsolvable, :strong, witnesses}} =
               Synthesis.synthesize(domain, :pending, :strong)

      assert :pending in witnesses

      assert {:ok, ^policy} = Synthesis.synthesize(domain, :pending, :strong_cyclic)
      assert {:ok, [:succeeded]} = Synthesis.solvable_states(domain, :strong)
      assert {:ok, [:pending, :succeeded]} = Synthesis.solvable_states(domain, :strong_cyclic)
    end
  end

  describe "purity -- no actuation side effects" do
    test "calls are deterministic, leave domain and registry unchanged, and return pure atom maps" do
      domain = nondet_domain()
      snapshot = domain
      policy = %{pending: :attempt}
      before_reg = Enum.sort(Process.registered())

      val_results =
        for _ <- 1..10, do: FOND.validate_policy(domain, policy, :pending, :strong_cyclic)

      syn_results = for _ <- 1..10, do: Synthesis.synthesize(domain, :pending, :strong_cyclic)
      assert {:ok, [:succeeded]} = Synthesis.solvable_states(domain, :strong)

      assert Enum.uniq(val_results) == [hd(val_results)]
      assert {:ok, %{semantics: :strong_cyclic, reachable_count: 2}} = hd(val_results)

      assert Enum.uniq(syn_results) == [hd(syn_results)]
      assert {:ok, ^policy} = hd(syn_results)
      assert Enum.all?(policy, fn {s, a} -> is_atom(s) and is_atom(a) end)

      assert domain == snapshot
      assert :erlang.phash2(domain) == :erlang.phash2(snapshot)
      assert Enum.sort(Process.registered()) == before_reg
    end
  end

  describe "anti-vacuity and domain hygiene" do
    test "dead-end, missing action, unavailable action, and unsolvable synthesis refuse typed" do
      dead = dead_end_domain()

      for mode <- [:strong, :strong_cyclic] do
        assert {:error, %{reason: :missing_policy_action, state: :pit}} =
                 FOND.validate_policy(dead, %{walking: :step}, :walking, mode)

        assert {:error, {:unsolvable, ^mode, witnesses}} =
                 Synthesis.synthesize(dead, :walking, mode)

        assert :pit in witnesses and :walking in witnesses
      end

      assert {:error,
              %{reason: :unavailable_policy_action, state: :pit, action: :step, available: []}} =
               FOND.validate_policy(dead, %{walking: :step, pit: :step}, :walking, :strong)

      assert {:error, %{reason: :missing_policy_action, state: :pending}} =
               FOND.validate_policy(nondet_domain(), %{}, :pending, :strong_cyclic)
    end

    test "losing cycle is refused under both :strong and :strong_cyclic" do
      {:ok, domain} =
        FOND.new(%{a: %{loop: [:b], detour: [:goal]}, b: %{loop: [:a]}, goal: %{}}, [:goal])

      assert {:error, %{reason: :not_strong, losing_states: losing}} =
               FOND.validate_policy(domain, %{a: :loop, b: :loop}, :a, :strong)

      assert Enum.sort(losing) == [:a, :b]

      assert {:error, %{reason: :not_strong_cyclic, states_without_goal_path: stuck}} =
               FOND.validate_policy(domain, %{a: :loop, b: :loop}, :a, :strong_cyclic)

      assert Enum.sort(stuck) == [:a, :b]
    end

    test "empty outcome lists and undeclared states are refused" do
      assert {:error, %{reason: :empty_nondeterministic_outcome, state: :a, action: :go}} =
               FOND.new(%{a: %{go: []}}, [:a])

      unnorm = %FOND{
        states: MapSet.new([:a, :goal]),
        goals: MapSet.new([:goal]),
        transitions: %{a: %{go: []}, goal: %{}}
      }

      assert {:error,
              {:invalid_domain, %{reason: :invalid_domain, detail: :unnormalized_transitions}}} =
               Synthesis.synthesize(unnorm, :a, :strong_cyclic)

      assert {:error, %{reason: :invalid_domain}} =
               FOND.validate_policy(unnorm, %{a: :go}, :a, :strong_cyclic)

      assert FOND.check(nondet_domain()) == :ok

      rogue = %FOND{
        states: MapSet.new([:pending, :succeeded]),
        goals: MapSet.new([:succeeded]),
        transitions: %{pending: %{attempt: [:offworld, :pending]}, succeeded: %{}}
      }

      assert {:error, %{reason: :invalid_domain, detail: :undeclared_states, states: states}} =
               FOND.check(rogue)

      assert :offworld in states
    end
  end
end
