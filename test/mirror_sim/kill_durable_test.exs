defmodule AshPPlan.MirrorSim.KillDurableFx do
  @moduledoc "Self-contained parent fixture: `prep -> child` where child is a real Dispatch step."
  alias AshPPlan.Reactor.Durable.Steps
  alias AshPPlan.Realization
  alias AshPPlan.Test.DurableFx
  alias AshPPlan.Workflow.Model

  defmodule Adapter do
    @moduledoc false
    @behaviour AshPPlan.Reactor.Adapter

    @impl true
    def id, do: :kill_dispatch_fx
    @impl true
    def available?, do: true
    @impl true
    def ops, do: [:order_admit, :workflow_dispatch]

    @impl true
    def step(op, options) do
      table = %{
        order_admit: {DurableFx.Effect, [effect: :parent_prep]},
        workflow_dispatch: {Steps.Dispatch, []}
      }

      AshPPlan.Reactor.Adapter.resolve(__MODULE__, table, op, options)
    end
  end

  def child_spec(_arguments, _context, child_effects),
    do: %{model: DurableFx.model(), bindings: DurableFx.bindings(child_effects)}

  def install_adapter! do
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), :kill_dispatch_fx, Adapter)
    )

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        %{} = prev -> Application.put_env(:ash_pplan, :extra_adapters, prev)
        other -> Application.put_env(:ash_pplan, :extra_adapters, other)
      end
    end)

    :ok
  end

  def model do
    {:ok, m} =
      Model.new(
        name: "kill_dispatch_parent",
        goal: "kill_dispatch_parent_goal",
        methods: [%{id: :spine, task: :kill_dispatch_parent_goal, subtasks: [:prep, :child]}],
        tasks: [
          %{id: :prep, capability: "Order.Admit", depends_on: []},
          %{id: :child, capability: "Workflow.Dispatch", depends_on: [:prep]}
        ]
      )

    m
  end

  def model2 do
    {:ok, m} =
      Model.new(
        name: "kill_dispatch_parent2",
        goal: "kill_dispatch_parent2_goal",
        methods: [
          %{id: :spine, task: :kill_dispatch_parent2_goal, subtasks: [:prep, :child_a, :child_b]}
        ],
        tasks: [
          %{id: :prep, capability: "Order.Admit", depends_on: []},
          %{id: :child_a, capability: "Workflow.Dispatch", depends_on: [:prep]},
          %{id: :child_b, capability: "Workflow.Dispatch", depends_on: [:child_a]}
        ]
      )

    m
  end

  def attrs2(id, parent_effects, child_effects) do
    dispatch = fn ->
      %Realization{
        capability: "Workflow.Dispatch",
        provider: :kill_dispatch_fx,
        binding: %{adapter: :kill_dispatch_fx, op: :workflow_dispatch},
        options: [workflow: {__MODULE__, :child_spec, [child_effects]}, timeout: nil]
      }
    end

    %{
      id: id,
      model: model2(),
      bindings: %{
        prep: %Realization{
          capability: "Order.Admit",
          provider: :kill_dispatch_fx,
          binding: %{adapter: :kill_dispatch_fx, op: :order_admit},
          options: [effects: parent_effects]
        },
        child_a: dispatch.(),
        child_b: dispatch.()
      },
      inputs: %{input: %{}},
      context: %{},
      parent: nil
    }
  end

  def attrs(id, parent_effects, child_effects) do
    bindings = %{
      prep: %Realization{
        capability: "Order.Admit",
        provider: :kill_dispatch_fx,
        binding: %{adapter: :kill_dispatch_fx, op: :order_admit},
        options: [effects: parent_effects]
      },
      child: %Realization{
        capability: "Workflow.Dispatch",
        provider: :kill_dispatch_fx,
        binding: %{adapter: :kill_dispatch_fx, op: :workflow_dispatch},
        options: [workflow: {__MODULE__, :child_spec, [child_effects]}, timeout: nil]
      }
    }

    %{
      id: id,
      model: model(),
      bindings: bindings,
      inputs: %{input: %{}},
      context: %{},
      parent: nil
    }
  end
end

defmodule AshPPlan.MirrorSim.KillDurableTest do
  @moduledoc """
  Mirror-sim kill tests for surviving mutants PD-01, DS-05, DS-06, DS-08, over the real
  `Engine`, `Store.Ets`, `Clock` and `PolicyDriver` (no doubles, no sleeping).

  Flipping assertions:
    * PD-01 (`observed in admitted` -> `true`): `observe/4` of an inadmissible successor is
      `{:error, {:outcome_outside_policy_domain, _}}`.
    * DS-05 (`classify` always `:live`): a parent re-attempted over an already-terminal child
      completes from the child row and holds no waiter.
    * DS-06 (`child_id` from fixed atom): the child run exists under
      `Key.child_id(parent, step_name)` and nowhere else.
    * DS-08 (`advance` leaves time unchanged): `Clock.advance/1` moves `Clock.now/0` by exactly
      the requested milliseconds.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.MirrorSim.KillDurableFx, as: Fx
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Key, PolicyDriver, Testing}
  alias AshPPlan.Reactor.Durable.Steps.Dispatch
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  @start ~U[2026-01-01 00:00:00Z]

  setup do
    Clock.use_test_clock(@start)
    on_exit(&Clock.reset/0)
    DurableFx.install_adapter!()
    Fx.install_adapter!()
    {:ok, store} = Ets.start_link([])
    n = System.unique_integer([:positive])
    {:ok, pe} = Effects.start_link(name: :"kill_durable_parent_#{n}")
    {:ok, ce} = Effects.start_link(name: :"kill_durable_child_#{n}")
    %{store: store, pe: pe, ce: ce}
  end

  defp child_step, do: AshPPlan.Workflow.Project.Reactor.step_iri(Fx.model(), :child)

  test "PD-01: observe refuses a successor the domain does not admit" do
    {:ok, d} =
      FOND.new(
        %{
          start: %{charge_backup: [:paid, :declined]},
          paid: %{},
          declined: %{}
        },
        [:paid, :declined]
      )

    {:ok, driver} = PolicyDriver.new(d, :start)

    assert {:ok, :paid} = PolicyDriver.observe(driver, :start, :charge_backup, :paid)

    assert {:error, {:outcome_outside_policy_domain, %{observed: :refunded, admitted: admitted}}} =
             PolicyDriver.observe(driver, :start, :charge_backup, :refunded)

    assert Enum.sort(admitted) == [:declined, :paid]
  end

  test "DS-05: a terminal child answers the parent from its row, leaving no waiter",
       %{store: s, pe: pe, ce: ce} do
    {:ok, _} = Engine.start(s, Fx.attrs("kd5", pe, ce))
    Testing.drain(s)
    cid = Key.child_id("kd5", child_step())

    {:ok, _} = Testing.signal(s, cid, DurableFx.signal_name(), :released)
    Engine.attempt(s, cid)
    assert Testing.status(s, cid) == :completed

    # Lose the child's completion report before the parent reads it.
    signal = Dispatch.signal_name(child_step())
    pending = Ets.pending_signal(s, "kd5", signal)
    assert pending
    {:ok, _} = Ets.consume_signal(s, pending.id, Clock.now())

    Engine.attempt(s, "kd5")

    assert Testing.status(s, "kd5") == :completed
    assert Engine.fetch(s, "kd5").result == Engine.fetch(s, cid).result
    assert Ets.get_waiter(s, "kd5", signal) == nil
  end

  test "DS-06: the child run lives under the id derived from parent and step name",
       %{store: s, pe: pe, ce: ce} do
    {:ok, _} = Engine.start(s, Fx.attrs("kd6", pe, ce))
    Testing.drain(s)

    cid = Key.child_id("kd6", child_step())
    refute cid == Key.child_id("kd6", :fixed)

    assert %{parent_id: "kd6"} = Engine.fetch(s, cid)
    assert Engine.fetch(s, Key.child_id("kd6", :fixed)) == nil
    assert s |> Ets.list_runs() |> Enum.map(& &1.id) |> Enum.sort() == Enum.sort(["kd6", cid])
  end

  test "PD-01 alt: an action with an EMPTY outcome list still refuses a non-member observation" do
    # FOND.new/2 refuses empty outcome lists, so the domain is hand-built (the struct is public).
    domain = %FOND{
      states: MapSet.new([:start, :done]),
      goals: MapSet.new([:done]),
      transitions: %{start: %{stall: []}}
    }

    driver = %PolicyDriver{domain: domain, policy: %{}, initial: :start, mode: :strong_cyclic}
    assert FOND.outcomes(domain, :start, :stall) == []

    assert {:error,
            {:outcome_outside_policy_domain,
             %{state: :start, action: :stall, observed: :done, admitted: []}}} =
             PolicyDriver.observe(driver, :start, :stall, :done)

    # Unknown state and unknown action are the same empty-admitted case.
    assert {:error, {:outcome_outside_policy_domain, %{admitted: []}}} =
             PolicyDriver.observe(driver, :nowhere, :stall, :done)

    assert {:error, {:outcome_outside_policy_domain, %{admitted: []}}} =
             PolicyDriver.observe(driver, :start, :nope, :done)
  end

  for {label, how} <- [failed: :fail, cancelled: :cancel] do
    test "DS-05 alt: a #{label} child answers the parent from its terminal row, not a park",
         %{store: s, pe: pe, ce: ce} do
      how = unquote(how)
      expected_child = unquote(label)

      if how == :fail, do: Effects.fail_after(ce, :commit, 0)

      {:ok, _} = Engine.start(s, Fx.attrs("kd5#{how}", pe, ce))
      Testing.drain(s)
      parent = "kd5#{how}"
      cid = Key.child_id(parent, child_step())
      assert Testing.status(s, parent) == :waiting

      case how do
        :fail ->
          {:ok, _} = Testing.signal(s, cid, DurableFx.signal_name(), :released)
          Engine.attempt(s, cid)

        :cancel ->
          {:ok, _} = Engine.cancel(s, cid)
          Engine.attempt(s, cid)
      end

      assert Testing.status(s, cid) == expected_child

      # Lose the child's completion report (if one was sent) before the parent reads it.
      signal = Dispatch.signal_name(child_step())

      case Ets.pending_signal(s, parent, signal) do
        nil -> :ok
        pending -> {:ok, _} = Ets.consume_signal(s, pending.id, Clock.now())
      end

      Engine.attempt(s, parent)

      parent_status = Testing.status(s, parent)
      assert AshPPlan.Reactor.Durable.Status.terminal?(parent_status)
      refute parent_status == :completed
      assert Ets.get_waiter(s, parent, signal) == nil
    end
  end

  test "DS-06 alt: two Dispatch steps get distinct ids each derived from their own step name",
       %{store: s, pe: pe, ce: ce} do
    {:ok, _} = Engine.start(s, Fx.attrs2("kd6b", pe, ce))
    Testing.drain(s)

    step_a = AshPPlan.Workflow.Project.Reactor.step_iri(Fx.model2(), :child_a)
    step_b = AshPPlan.Workflow.Project.Reactor.step_iri(Fx.model2(), :child_b)
    refute step_a == step_b

    id_a = Key.child_id("kd6b", step_a)
    id_b = Key.child_id("kd6b", step_b)
    refute id_a == id_b

    {:ok, _} = Testing.signal(s, id_a, DurableFx.signal_name(), :released)
    Engine.attempt(s, id_a)
    Engine.attempt(s, "kd6b")
    Testing.drain(s)

    assert %{parent_id: "kd6b"} = Engine.fetch(s, id_a)
    assert %{parent_id: "kd6b"} = Engine.fetch(s, id_b)
    assert Engine.fetch(s, id_a).parent_signal == Dispatch.signal_name(step_a)
    assert Engine.fetch(s, id_b).parent_signal == Dispatch.signal_name(step_b)

    assert s |> Ets.list_runs() |> Enum.map(& &1.id) |> Enum.sort() ==
             Enum.sort(["kd6b", id_a, id_b])
  end

  test "DS-08 alt: advance without an installed clock raises; zero advance is the identity" do
    assert DateTime.compare(Clock.advance(0), @start) == :eq
    assert DateTime.compare(Clock.now(), @start) == :eq

    Clock.reset()

    assert_raise ArgumentError, ~r/no test clock installed/, fn -> Clock.advance(10) end
    assert_raise ArgumentError, ~r/no test clock installed/, fn -> Clock.advance(0) end
  end

  test "DS-08: Clock.advance moves the test clock by exactly the requested milliseconds" do
    assert Clock.now() == @start
    returned = Clock.advance(1_500)
    expected = DateTime.add(@start, 1_500, :millisecond)

    assert returned == expected
    assert Clock.now() == expected
    assert Clock.advance(500) == DateTime.add(expected, 500, :millisecond)
    assert Clock.now() == DateTime.add(@start, 2_000, :millisecond)
  end
end
