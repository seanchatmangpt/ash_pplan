defmodule AshPPlan.FONDWeakTierCourtTest do
  @moduledoc """
  Chicago-style court for the `:weak` FOND tier.

  Every assertion runs the real validator, synthesizer, subject binder and
  differential court over real domains; nothing is stubbed. No model checker
  runs: the TLC differential ladder excludes `:weak`, so the only TLA+
  surface asserted here is its typed refusal.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.FOND
  alias AshPPlan.FOND.Differential
  alias AshPPlan.FOND.Subject
  alias AshPPlan.FOND.Synthesis

  # -- fixtures ---------------------------------------------------------------

  # One cooperative outcome and one trap: `:go` may finish, or may fall into
  # a closed loop the environment is always free to choose.
  defp weak_only_trap_domain do
    {:ok, domain} =
      FOND.new(
        %{
          start: %{go: [:done, :trap]},
          trap: %{spin: [:trap]},
          done: %{}
        },
        [:done]
      )

    domain
  end

  # A closed self-loop with no goal path: no policy is weak-valid from :s.
  defp spinning_domain do
    {:ok, domain} = FOND.new(%{s: %{spin: [:s]}, g: %{}}, [:g])
    domain
  end

  # Fair retry: :try may loop back to :pending or finish.
  defp retry_loop do
    {:ok, domain} =
      FOND.new(
        %{pending: %{try: [:pending, :done]}, done: %{}},
        [:done]
      )

    domain
  end

  # The recorded action's unsafe outcome lands on a state with no admitted
  # action: no total weak policy can exist, so synthesis must refuse typed.
  defp no_total_policy_domain do
    {:ok, domain} =
      FOND.new(
        %{
          start: %{go: [:done, :dead]},
          dead: %{},
          done: %{}
        },
        [:done]
      )

    domain
  end

  # -- the weak-only trap -----------------------------------------------------

  test "the weak-only trap: one cooperative outcome admits weak, universal semantics refuse" do
    domain = weak_only_trap_domain()
    policy = %{start: :go, trap: :spin}

    assert {:error, %{reason: :not_strong, losing_states: [:start, :trap]}} =
             FOND.validate_policy(domain, policy, :start, :strong)

    assert {:error, %{reason: :not_strong_cyclic, states_without_goal_path: [:trap]}} =
             FOND.validate_policy(domain, policy, :start, :strong_cyclic)

    assert {:ok, %{semantics: :weak, reachable_states: [:done, :start, :trap]}} =
             FOND.validate_policy(domain, policy, :start, :weak)
  end

  # -- synthesize == validate ---------------------------------------------------

  test "weak synthesis totalizes the policy over its own reachable set" do
    domain = weak_only_trap_domain()

    assert {:ok, policy} = Synthesis.synthesize(domain, :start, :weak)
    assert policy == %{start: :go, trap: :spin}
    assert {:ok, %{semantics: :weak}} = FOND.validate_policy(domain, policy, :start, :weak)
  end

  # -- typed verdict refusals ---------------------------------------------------

  test "a weak policy with no goal-reaching execution is refused with its dead states" do
    domain = spinning_domain()

    assert {:error, %{reason: :not_weak, initial: :s, states_without_goal_path: [:s]}} =
             FOND.validate_policy(domain, %{s: :spin}, :s, :weak)
  end

  test "weak synthesis refuses with the shared unsolvable witness form" do
    assert {:error, {:unsolvable, :weak, [:s]}} =
             Synthesis.synthesize(spinning_domain(), :s, :weak)

    assert {:ok, [:g]} = Synthesis.solvable_states(spinning_domain(), :weak)

    # A reachable non-goal state with no admitted action admits no total weak
    # policy; the refusal witnesses the blocking state, not the initial.
    assert {:error, {:unsolvable, :weak, [:dead]}} =
             Synthesis.synthesize(no_total_policy_domain(), :start, :weak)
  end

  # -- typed request refusals ---------------------------------------------------

  test "the subject binder admits :weak and refuses malformed requests typed" do
    domain = retry_loop()

    subject = Subject.bind(domain, %{pending: :try}, :pending, :weak)
    assert %{schema: "ash_pplan/fond-subject/v1", mode: :weak} = subject

    assert {:error, %{reason: :invalid_policy_request, mode: :weak}} =
             Subject.bind(domain, [pending: :try], :pending, :weak)
  end

  test "the differential and TLA surfaces refuse :weak typed and run no checker" do
    domain = retry_loop()
    checker = fn _rendered -> flunk("the checker must not run for a refused mode") end

    assert {:error, %{reason: :invalid_policy_request, mode: :weak}} =
             Differential.check(domain, %{pending: :try}, :pending, :weak, checker)

    assert {:error, %{reason: :invalid_policy_request, mode: :weak}} =
             FOND.to_tla(domain, %{pending: :try}, :pending, :weak)
  end

  # -- policy-entry refusals where the policy is followed -----------------------

  test "weak validation refuses missing and unavailable policy actions where followed" do
    {:ok, domain} =
      FOND.new(%{start: %{go: [:mid, :done]}, mid: %{go: [:done]}, done: %{}}, [:done])

    assert {:error, %{reason: :missing_policy_action, state: :mid}} =
             FOND.validate_policy(domain, %{start: :go}, :start, :weak)

    assert {:error, %{reason: :unavailable_policy_action, state: :start, action: :spin}} =
             FOND.validate_policy(domain, %{start: :spin}, :start, :weak)
  end
end
