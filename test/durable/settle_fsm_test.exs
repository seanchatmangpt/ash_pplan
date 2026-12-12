defmodule AshPPlan.Reactor.Durable.SettleFsmTest do
  @moduledoc """
  Court (P14 settle FSM, premises as-landed): the CURRENT FSM table has NO
  `unwinding -> completed` exit (ontology rows are `st:tr_unwinding_to_failed` and
  `st:tr_unwinding_to_unwind_blocked` only), so a completion landing on a mid-run
  `:unwinding` record is LOUDLY refused — logged and returned as
  `{:failed, {:illegal_transition, detail}}` — while a `{:halted, _}` outcome landing
  on a rolling-back record routes to the rollback instead of parking it
  (Engine.settle/4 unwinding/cancelling clauses).

  Anti-vacuity: adding `st:tr_unwinding_to_completed` to ontology.ttl and regenerating
  `Status` flips the `Status.can?/2` assertion and the mid-run completion test.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  Code.require_file("lane_b_fixture.exs", __DIR__)

  alias AshPPlan.Durable.LaneBFx
  alias AshPPlan.Realization
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Status, Store.Ets, Testing}

  defmodule HoldStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, _context, options) do
      gate = Keyword.fetch!(options, :gate)
      test_pid = Agent.get(gate, & &1)
      effect = Keyword.fetch!(options, :effect)
      send(test_pid, {:step_entered, effect, self()})

      receive do
        {:release_step, ^effect} -> :ok
      after
        5_000 -> raise "timed out waiting for {:release_step, #{inspect(effect)}}"
      end

      case AshPPlan.Test.Effects.run(Keyword.fetch!(options, :effects), effect) do
        {:ok, n} -> {:ok, {effect, n}}
        {:error, _} = err -> err
      end
    end
  end

  defmodule HoldAdapter do
    @moduledoc false
    @behaviour AshPPlan.Reactor.Adapter

    @impl true
    def id, do: :settle_fsm_hold
    @impl true
    def available?, do: true
    @impl true
    def ops, do: [:verification_check]

    @impl true
    def step(op, options) do
      AshPPlan.Reactor.Adapter.resolve(
        __MODULE__,
        %{verification_check: {HoldStep, []}},
        op,
        options
      )
    end
  end

  setup do
    LaneBFx.install_adapter!()
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), :settle_fsm_hold, HoldAdapter)
    )

    on_exit(fn -> Application.put_env(:ash_pplan, :extra_adapters, previous) end)

    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    name = :"fx_#{System.unique_integer([:positive])}"
    gate = :"gate_#{System.unique_integer([:positive])}"
    {:ok, _} = AshPPlan.Test.Effects.start_link(name: name)
    {:ok, _} = Agent.start_link(fn -> nil end, name: gate)
    {:ok, store} = Ets.start_link()
    {:ok, store: store, fx: name, gate: gate}
  end

  defp start(store, id, fx, opts \\ []) do
    {:ok, _rec} = Engine.start(store, LaneBFx.attrs(id, fx, opts))
    :ok
  end

  test "unwinding exits are failed and unwind_blocked only (no completed exit)" do
    assert Status.can?(:unwinding, :failed) == true
    assert Status.can?(:unwinding, :unwind_blocked) == true
    assert Status.can?(:unwinding, :completed) == false
    assert Status.can?(:unwinding, :cancelled) == false
  end

  test "a completion landing on a mid-run :unwinding record is refused (illegal transition)", %{
    store: s,
    fx: fx,
    gate: gate
  } do
    # `verify` holds at a mailbox rendezvous: while it is in-flight, a concurrent rollback
    # transition lands on the record (:unwinding has no :completed exit in the FSM); the
    # finishing attempt must refuse.
    test_pid = self()
    Agent.update(gate, fn _ -> test_pid end)
    attrs = LaneBFx.attrs("h1", fx)

    attrs =
      put_in(attrs, [:bindings, :verify], %Realization{
        capability: "Verification.Check",
        provider: :settle_fsm_hold,
        binding: %{adapter: :settle_fsm_hold, op: :verification_check},
        options: [effects: fx, effect: :verify, gate: gate]
      })

    {:ok, _rec} = Engine.start(s, attrs)
    attempt = Task.async(fn -> Engine.attempt(s, "h1") end)
    assert_receive {:step_entered, :verify, step_pid}, 5_000

    {:ok, _} = Ets.transition(s, "h1", :any, :unwinding, %{error: :mid_run})
    send(step_pid, {:release_step, :verify})

    assert {:failed, {:illegal_transition, %{from: :unwinding, to: :completed}}} =
             Task.await(attempt)

    assert Testing.status(s, "h1") == :unwinding
  end

  test "a failure landing on :unwinding settles to :failed (unwinding -> failed)", %{
    store: s,
    fx: fx
  } do
    start(s, "h2", fx, kinds: %{verify: :undo})
    AshPPlan.Test.Effects.fail_after(fx, :verify, 0)

    assert {:failed, _} = Engine.attempt(s, "h2") |> normalise()
    assert Testing.status(s, "h2") == :failed
  end

  test "a run found :unwinding with nothing standing rolls back to :failed", %{store: s, fx: fx} do
    start(s, "h3", fx)
    {:ok, _} = Ets.transition(s, "h3", :any, :unwinding, %{error: :forced})

    assert normalise(Engine.attempt(s, "h3")) == {:failed, :rolled_back}
    assert Testing.status(s, "h3") == :failed
  end

  defp normalise({:rolled_back, :failed}), do: {:failed, :rolled_back}
  defp normalise(other), do: other
end
