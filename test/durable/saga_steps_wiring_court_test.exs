defmodule AshPPlan.Reactor.Durable.SagaStepsWiringCourtTest do
  @moduledoc """
  Milestone M2 / Gate 3 (`KH-02`) Dual-Witness Saga Wiring Court.

  Verifies through real `Engine`, `Run`, `Checkpointed`, `Store.Ets`, and `Clock.use_test_clock/1`
  (zero mocks, zero sleeps):

  - `Steps.Dispatch` and `Steps.Poll` expose `:compensate` and `:undo`, while `Steps.Await`
    deliberately remains without `:compensate` so `Middleware` preserves `TimeoutError`
    `:unwinding` error recording.
  - Direct `undo/4` and `compensate/4` calls on `Steps.{Dispatch,Poll}` without `:current_step`
    and without explicit `:store_module` succeed without `KeyError` and emit typed
    `"ash_pplan.undo.dispatch"` / `"ash_pplan.undo.poll"` `:saga_undo` ledger signals.
  - End-to-end real `Engine` failures on `Steps.Dispatch` (both `ChildError` and parent
    dispatch `TimeoutError`) and `Steps.Poll` (`until` failure and downstream unwind) emit the
    corresponding `:saga_undo` signals, preserve `ChildError`, cancel live children, and release
    parked `:poll` waiters.
  - Paired Red Witnesses: missing/invalid durable context fails closed with
    `{:error, {:saga_undo_refused, ...}}` and never returns `:retry`.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.Realization

  alias AshPPlan.Reactor.Durable.{
    Checkpointed,
    ChildError,
    Clock,
    Engine,
    Key,
    Testing,
    TimeoutError
  }

  alias AshPPlan.Reactor.Durable.Steps.{Await, Dispatch, Poll}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}
  alias AshPPlan.Workflow.{Model, Project}

  defmodule SagaCourtAdapter do
    @moduledoc false
    @behaviour AshPPlan.Reactor.Adapter

    @impl true
    def id, do: :saga_court_fx
    @impl true
    def available?, do: true
    @impl true
    def ops, do: [:order_admit, :workflow_dispatch, :work_observe, :work_select, :work_integrate]

    @impl true
    def step(:order_admit, options),
      do: {:ok, {DurableFx.Effect, Keyword.put_new(options, :effect, :parent_prep)}}

    def step(:workflow_dispatch, options),
      do: {:ok, {Dispatch, options}}

    def step(:work_observe, options),
      do: {:ok, {DurableFx.Effect, Keyword.put_new(options, :effect, :observe)}}

    def step(:work_select, options),
      do: {:ok, {Poll, Keyword.get(options, :poll_opts, [])}}

    def step(:work_integrate, options),
      do: {:ok, {DurableFx.Effect, Keyword.put_new(options, :effect, :integrate)}}
  end

  def child_spec(_arguments, _context, child_effects),
    do: %{model: DurableFx.model(), bindings: DurableFx.bindings(child_effects)}

  def poll_probe(_arguments, _context, state_agent) do
    case Agent.get(state_agent, & &1) do
      :not_yet -> :not_yet
      {:ok, val} -> {:ok, val}
      :raise -> raise "poll_probe_boom"
    end
  end

  setup do
    Clock.use_test_clock(~U[2026-01-01 00:00:00Z])
    on_exit(&Clock.reset/0)
    DurableFx.install_adapter!()

    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), :saga_court_fx, SagaCourtAdapter)
    )

    on_exit(fn -> Application.put_env(:ash_pplan, :extra_adapters, previous) end)

    {:ok, store} = Ets.start_link([])

    for name <- [:saga_parent_fx, :saga_child_fx] do
      case Process.whereis(name) do
        pid when is_pid(pid) ->
          try do
            Agent.stop(pid)
          catch
            :exit, _ -> :ok
          end

        nil ->
          :ok
      end
    end

    pe = :saga_parent_fx
    ce = :saga_child_fx
    {:ok, _} = Effects.start_link(name: pe)
    {:ok, _} = Effects.start_link(name: ce)

    on_exit(fn ->
      for name <- [pe, ce] do
        case Process.whereis(name) do
          pid when is_pid(pid) ->
            try do
              Agent.stop(pid)
            catch
              :exit, _ -> :ok
            end

          nil ->
            :ok
        end
      end
    end)

    %{store: store, pe: pe, ce: ce}
  end

  defp dispatch_model do
    {:ok, m} =
      Model.new(
        name: "saga_dispatch_parent",
        goal: "saga_dispatch_goal",
        methods: [%{id: :spine, task: :saga_dispatch_goal, subtasks: [:prep, :child]}],
        tasks: [
          %{id: :prep, capability: "Order.Admit", depends_on: []},
          %{id: :child, capability: "Workflow.Dispatch", depends_on: [:prep]}
        ]
      )

    m
  end

  defp dispatch_attrs(id, pe, ce, dispatch_opts \\ []) do
    %{
      id: id,
      model: dispatch_model(),
      bindings: %{
        prep: %Realization{
          capability: "Order.Admit",
          provider: :saga_court_fx,
          binding: %{adapter: :saga_court_fx, op: :order_admit},
          options: [effects: pe]
        },
        child: %Realization{
          capability: "Workflow.Dispatch",
          provider: :saga_court_fx,
          binding: %{adapter: :saga_court_fx, op: :workflow_dispatch},
          options:
            Keyword.merge(
              [workflow: {__MODULE__, :child_spec, [ce]}, timeout: nil],
              dispatch_opts
            )
        }
      },
      inputs: %{input: %{}},
      context: %{},
      parent: nil
    }
  end

  defp poll_model do
    {:ok, m} =
      Model.new(
        name: :saga_poll_workflow,
        goal: :saga_poll_goal,
        tasks: [
          [id: :observe, capability: "Work.Observe", authority: :observe],
          [id: :wait_poll, capability: "Work.Select", after: [:observe], authority: :observe],
          [
            id: :integrate,
            capability: "Work.Integrate",
            after: [:wait_poll],
            authority: :construct
          ]
        ]
      )

    m
  end

  defp poll_attrs(id, pe, state_agent, every) do
    %{
      id: id,
      model: poll_model(),
      bindings: %{
        observe: %Realization{
          capability: "Work.Observe",
          provider: :saga_court_fx,
          binding: %{adapter: :saga_court_fx, op: :work_observe},
          options: [effects: pe]
        },
        wait_poll: %Realization{
          capability: "Work.Select",
          provider: :saga_court_fx,
          binding: %{adapter: :saga_court_fx, op: :work_select},
          options: [
            poll_opts: [until: {__MODULE__, :poll_probe, [state_agent]}, every: every]
          ]
        },
        integrate: %Realization{
          capability: "Work.Integrate",
          provider: :saga_court_fx,
          binding: %{adapter: :saga_court_fx, op: :work_integrate},
          options: [effects: pe]
        }
      },
      inputs: %{input: %{}},
      context: %{},
      parent: nil
    }
  end

  defp fresh_run(store) do
    {:ok, run} =
      Engine.start(store, %{
        id: "saga-wiring-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower),
        model: nil
      })

    run
  end

  defp error_chain_has_child_error?(%ChildError{run_id: id}, id), do: true

  defp error_chain_has_child_error?(%{errors: errs}, id) when is_list(errs),
    do: Enum.any?(errs, &error_chain_has_child_error?(&1, id))

  defp error_chain_has_child_error?(errs, id) when is_list(errs),
    do: Enum.any?(errs, &error_chain_has_child_error?(&1, id))

  defp error_chain_has_child_error?(%{error: e}, id) when is_map(e) or is_list(e),
    do: error_chain_has_child_error?(e, id)

  defp error_chain_has_child_error?(_, _), do: false

  test "step capability matrix: Dispatch and Poll support compensate/undo; Await stays non-compensable" do
    assert Reactor.Step.can?(%Reactor.Step{impl: Dispatch}, :compensate) == true
    assert Reactor.Step.can?(%Reactor.Step{impl: Dispatch}, :undo) == true
    assert Reactor.Step.can?(%Reactor.Step{impl: Poll}, :compensate) == true
    assert Reactor.Step.can?(%Reactor.Step{impl: Poll}, :undo) == true
    assert Reactor.Step.can?(%Reactor.Step{impl: Await}, :compensate) == false

    assert Reactor.Step.can?(
             %Reactor.Step{impl: {Checkpointed, durable_inner: Dispatch, durable_name: :d}},
             :compensate
           ) == true

    assert Reactor.Step.can?(
             %Reactor.Step{impl: {Checkpointed, durable_inner: Poll, durable_name: :p}},
             :compensate
           ) == true

    assert Reactor.Step.can?(
             %Reactor.Step{impl: {Checkpointed, durable_inner: Await, durable_name: :a}},
             :compensate
           ) == false
  end

  test "direct undo/4 and compensate/4 without :current_step or :store_module succeed and emit :saga_undo signals",
       %{store: store} do
    run = fresh_run(store)
    ctx_no_mod = %{durable: %{store: store, run_id: run.id}}
    ctx_nil_mod = %{durable: %{store: store, run_id: run.id, store_module: nil}}

    assert Dispatch.undo(:ok, %{}, ctx_no_mod, []) == :ok
    assert Poll.undo(:ok, %{}, ctx_no_mod, []) == :ok

    assert Dispatch.compensate({:error, :direct_dispatch}, %{d: 1}, ctx_no_mod, []) == :ok
    assert Poll.compensate({:error, :direct_poll}, %{p: 2}, ctx_nil_mod, []) == :ok

    signals = Ets.signals(store, run.id) |> Enum.sort_by(& &1.seq)
    assert [dispatch_sig, poll_sig] = signals

    assert dispatch_sig.name == "ash_pplan.undo.dispatch"
    assert dispatch_sig.payload.type == :saga_undo
    assert dispatch_sig.payload.reason == {:error, :direct_dispatch}
    assert dispatch_sig.payload.arguments == %{d: 1}

    assert poll_sig.name == "ash_pplan.undo.poll"
    assert poll_sig.payload.type == :saga_undo
    assert poll_sig.payload.reason == {:error, :direct_poll}
    assert poll_sig.payload.arguments == %{p: 2}
  end

  test "direct Steps.Poll.undo/4 and compensate/4 with :current_step release parked :poll waiter idempotently",
       %{store: store} do
    run = fresh_run(store)
    step = %Reactor.Step{name: :poll_step, impl: Poll}
    label = Key.label(:poll_step)
    {:ok, _} = Ets.park(store, run.id, label, :poll, Clock.add(Clock.now(), 500), [])
    assert [%{name: ^label, kind: :poll}] = Ets.waiters(store, run.id)

    ctx = %{durable: %{store: store, run_id: run.id}, current_step: step}
    assert Poll.compensate({:error, :poll_cancelled}, %{}, ctx, []) == :ok
    assert Ets.waiters(store, run.id) == []
    # Idempotent repeat undo does not fail when waiter is already gone.
    assert Poll.undo(nil, %{}, ctx, []) == :ok

    assert [sig] = Ets.signals(store, run.id)
    assert sig.name == "ash_pplan.undo.poll"
    assert sig.payload.type == :saga_undo
    assert sig.payload.reason == {:error, :poll_cancelled}
  end

  test "e2e Engine: Dispatch child failure preserves ChildError, settles :failed, and emits ash_pplan.undo.dispatch",
       %{store: s, pe: pe, ce: ce} do
    :ok = Effects.fail_after(ce, :authorize, 0)
    {:ok, _} = Engine.start(s, dispatch_attrs("saga-disp-child-fail", pe, ce))
    Testing.drain(s)

    child_step = Project.Reactor.step_iri(dispatch_model(), :child)
    cid = Key.child_id("saga-disp-child-fail", child_step)

    assert Testing.status(s, cid) == :failed
    assert Testing.status(s, "saga-disp-child-fail") == :failed

    parent_rec = Engine.fetch(s, "saga-disp-child-fail")
    assert error_chain_has_child_error?(parent_rec.error, cid)

    undo_signals =
      s
      |> Ets.signals("saga-disp-child-fail")
      |> Enum.filter(&(&1.name == "ash_pplan.undo.dispatch"))

    assert [undo_sig] = undo_signals
    assert undo_sig.payload.type == :saga_undo
    assert %ChildError{run_id: ^cid} = undo_sig.payload.reason
  end

  test "e2e Engine: Dispatch timeout cancels live child run, settles :failed, and emits ash_pplan.undo.dispatch",
       %{store: s, pe: pe, ce: ce} do
    {:ok, _} = Engine.start(s, dispatch_attrs("saga-disp-timeout", pe, ce, timeout: 1_000))
    Testing.drain(s)

    child_step = Project.Reactor.step_iri(dispatch_model(), :child)
    cid = Key.child_id("saga-disp-timeout", child_step)

    assert Testing.status(s, "saga-disp-timeout") == :waiting
    assert Testing.status(s, cid) == :waiting

    Testing.drain(s, advance: :next_deadline)

    assert Testing.status(s, "saga-disp-timeout") == :failed
    assert Testing.status(s, cid) == :cancelled

    undo_signals =
      s
      |> Ets.signals("saga-disp-timeout")
      |> Enum.filter(&(&1.name == "ash_pplan.undo.dispatch"))

    assert [undo_sig] = undo_signals
    assert undo_sig.payload.type == :saga_undo
    assert %TimeoutError{} = undo_sig.payload.reason
  end

  test "e2e Engine: Poll failure releases parked :poll waiter, settles :failed, and emits ash_pplan.undo.poll",
       %{store: s, pe: pe} do
    {:ok, probe} = Agent.start_link(fn -> :not_yet end)
    on_exit(fn -> if Process.alive?(probe), do: Agent.stop(probe) end)

    {:ok, _} = Engine.start(s, poll_attrs("saga-poll-fail", pe, probe, 250))
    assert {:parked, :polling} = Engine.attempt(s, "saga-poll-fail")
    assert [%{kind: :poll}] = Ets.waiters(s, "saga-poll-fail")

    Agent.update(probe, fn _ -> :raise end)
    Clock.advance(250)

    assert {:failed, _reason} = Engine.attempt(s, "saga-poll-fail")
    assert Testing.status(s, "saga-poll-fail") == :failed
    assert Ets.waiters(s, "saga-poll-fail") == []

    assert [undo_sig] = Ets.signals(s, "saga-poll-fail")
    assert undo_sig.name == "ash_pplan.undo.poll"
    assert undo_sig.payload.type == :saga_undo
    assert %RuntimeError{message: "poll_probe_boom"} = undo_sig.payload.reason
  end

  test "e2e Engine: Checkpointed.compensate/4 and downstream unwind both compose cleanly with Steps.Poll",
       %{store: s, pe: pe} do
    {:ok, probe} = Agent.start_link(fn -> :not_yet end)
    on_exit(fn -> if Process.alive?(probe), do: Agent.stop(probe) end)

    # 1. Direct Checkpointed.compensate/4 releases parked :poll waiter and emits undo signal.
    run = fresh_run(s)
    poll_step = %Reactor.Step{name: :cp_poll, impl: Poll}
    wrapped_opts = [durable_inner: Poll, durable_name: :cp_poll]
    {:ok, _} = Ets.park(s, run.id, Key.label(:cp_poll), :poll, Clock.add(Clock.now(), 250), [])

    ctx = %{
      durable: %{store: s, store_module: Ets, run_id: run.id},
      current_step: %{poll_step | impl: {Checkpointed, wrapped_opts}}
    }

    assert Checkpointed.compensate({:error, :cp_poll_fail}, %{}, ctx, wrapped_opts) == :ok
    assert Ets.waiters(s, run.id) == []
    assert [%{name: "ash_pplan.undo.poll", payload: %{type: :saga_undo}}] = Ets.signals(s, run.id)

    # 2. Downstream failure after Poll succeeds calls Poll.undo/4 via Checkpointed.undo/4.
    :ok = Effects.fail_after(pe, :integrate, 0)
    {:ok, _} = Engine.start(s, poll_attrs("saga-poll-unwind", pe, probe, 250))
    assert {:parked, :polling} = Engine.attempt(s, "saga-poll-unwind")

    Agent.update(probe, fn _ -> {:ok, :ready} end)
    Clock.advance(250)
    assert {:failed, _} = Engine.attempt(s, "saga-poll-unwind")
    assert Ets.waiters(s, "saga-poll-unwind") == []

    poll_key = Key.for_name(Project.Reactor.step_iri(poll_model(), :wait_poll))

    assert %{undone_at: %DateTime{}} =
             Map.fetch!(Ets.checkpoints(s, "saga-poll-unwind"), poll_key)
  end

  test "paired Red Witnesses: compensate/4 refuses missing/invalid durable context and never returns :retry" do
    for invalid_ctx <- [%{}, "bad", %{durable: %{}}, %{durable: %{store: nil, run_id: "r1"}}] do
      disp_res = Dispatch.compensate({:error, :rw}, %{}, invalid_ctx, [])
      assert disp_res != :retry
      assert match?({:error, {:saga_undo_refused, _}}, disp_res)

      poll_res = Poll.compensate({:error, :rw}, %{}, invalid_ctx, [])
      assert poll_res != :retry
      assert match?({:error, {:saga_undo_refused, _}}, poll_res)
    end
  end
end
