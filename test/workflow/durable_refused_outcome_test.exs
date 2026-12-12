defmodule AshPPlan.Workflow.DurableRefusedOutcomeTest do
  @moduledoc """
  Court for `Runtime.durable_outcome({:refused, reason}, ...)`: a durable run whose
  `Engine.attempt/3` answers `{:refused, reason}` (the engine's typed admission refusal, here an
  inadmissible `policy:` driver gated before the claim) surfaces as the run state's outcome
  `{:error, {:refused, reason}}` and never raises `FunctionClauseError`.

  Falsifier: the same workflow without a policy completes and its outcome is `{:ok, _}`.

  Real Reactor, real ETS ledger, real Engine. No mocks.

  NOTE: the refusal path needs `Runtime.run/3` to hand `:policy` to `Engine.attempt/3`.
  `Runtime.engine_opts/1` currently takes only `:store_module, :lease_ms, :halt_timeout`; if the
  option is not forwarded the refusal test fails loudly (the run completes instead).
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.Reactor.Durable.{Clock, Engine}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Workflow.Runtime

  @frontier [%{id: :a, status: :open, deps: []}, %{id: :b, status: :open, deps: [:a]}]

  setup do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, store} = Ets.start_link()
    {:ok, store: store}
  end

  test "engine refusal becomes {:error, {:refused, reason}} and the run stays non-terminal",
       %{store: store} do
    bad_driver = :not_a_driver

    # the engine itself refuses before any claim or run lookup
    assert {:refused, {:inadmissible_policy, {:not_a_driver, ^bad_driver}}} =
             Engine.attempt(store, "ref-probe", policy: bad_driver)

    # the runtime facade maps it without raising
    result =
      try do
        Runtime.run(Steps.workflow(), %{frontier: @frontier},
          providers: [Steps.Local],
          store: store,
          run_id: "ref-1",
          policy: bad_driver
        )
      rescue
        e in FunctionClauseError -> flunk("durable_outcome raised: #{Exception.message(e)}")
      end

    assert {:ok, state} = result

    assert {:error, {:refused, {:inadmissible_policy, {:not_a_driver, ^bad_driver}}}} =
             state.outcome

    # refusal is not terminal: nothing executed, run still readable and not completed
    assert %{status: status} = Engine.fetch(store, "ref-1")
    refute status in [:completed, :failed]
  end

  test "falsifier: a completed durable run still returns {:ok, _}", %{store: store} do
    assert {:ok, state} =
             Runtime.run(Steps.workflow(), %{frontier: @frontier},
               providers: [Steps.Local],
               store: store,
               run_id: "ref-ok"
             )

    assert {:ok, _result} = state.outcome
    assert state.observation.state == :succeeded
    assert %{status: :completed} = Engine.fetch(store, "ref-ok")
  end
end
