defmodule AshPPlan.Workflow.QualifiedFulfillmentProcessCourtTest do
  @moduledoc """
  Process court for the GENERATED `qualified_fulfillment` model on the native
  durable ledger with real collaborators (Ash ETS, Bandit payment server,
  FulfillmentRobot, tmp-dir files, Store.Ets, Engine, Reactor).
  """
  use ExUnit.Case, async: false

  require Ash.Query

  alias AshPPlan.Examples.QualifiedFulfillment.{Domain, Ledger, Order, Shipment}
  alias AshPPlan.Examples.QualifiedFulfillment.Standing, as: Observe
  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.AshEx4pm
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Standing
  alias AshPPlan.Test.{Effects, FulfillmentRobot, PaymentServer, QualifiedFulfillmentCollab}
  alias AshPPlan.Workflow.Subject

  setup do
    Domain.reset!()
    Ledger.install_adapter!()
    Clock.use_test_clock()
    start_supervised!(AshPPlan.Scheduler)

    dir =
      Path.join(
        System.tmp_dir!(),
        "qf-proc-#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}"
      )

    effects = :"qf_proc_effects_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: effects)
    {:ok, store} = Ets.start_link()

    on_exit(fn ->
      Clock.reset()
      File.rm_rf(dir)
      Domain.reset!()
    end)

    order = Ash.create!(Order, %{sku: "ITEM-A", quantity: 2, amount: 500}, action: :place)
    {:ok, dir: dir, effects: effects, store: store, order: order}
  end

  defp collab(opts \\ []) do
    {:ok, c} = QualifiedFulfillmentCollab.start(Keyword.merge([step_ms: 5], opts))
    on_exit(c.stop)
    c
  end

  defp start(t, c, id, overrides \\ %{}, extra \\ %{}) do
    context = Ledger.context(c, t.dir, t.effects, extra)
    {:ok, _} = Engine.start(t.store, Ledger.attrs(id, t.order.id, context, overrides))
    :ok
  end

  defp standing_run(t, c, id) do
    Observe.run(%{
      run_id: id,
      model: Ledger.model(),
      selection: Ledger.selection(),
      events: Ledger.events(t.store, id),
      effects: t.effects,
      collab: c,
      dir: t.dir,
      order_id: t.order.id
    })
  end

  defp shipments(id), do: Shipment |> Ash.Query.filter(order_id == ^id) |> Ash.read!()

  defp replay_commands do
    [
      %{
        cmd: "mix test test/workflow/qualified_fulfillment_process_court_test.exs",
        cwd: File.cwd!(),
        exit: 0
      }
    ]
  end

  test "plan selects robotic provider, generated model has 11 tasks, Runtime.resolve binds :qf_ledger" do
    sel = Ledger.selection()
    assert sel[:pick_inventory] == :actuator
    assert sel[:await_human_release] == :durable_gate
    assert Ledger.model().name == "qualified_fulfillment"
    assert length(Ledger.model().tasks) == 11
    assert Ledger.workflow().hddl() =~ "pick_inventory_physical"

    assert {:ok, %{bindings: bindings, resolutions: resolutions}} =
             AshPPlan.Workflow.Runtime.resolve(Ledger.workflow(),
               providers: AshPPlan.Test.Examples.ProviderIndex.modules()
             )

    assert %{provider: AshPPlan.Providers.Order} = Map.fetch!(resolutions, :admit_order)
    assert %{adapter: :qf_ledger, op: :order_admit} = Map.fetch!(bindings, :admit_order).binding
  end

  test "positive control: kill blocked attempt, resume from checkpoints, receipt ALIVE",
       %{store: store, effects: effects} = t do
    c = collab()
    id = "proc-ok"
    :ok = start(t, c, id, %{await_human_release: [block_ms: 30_000]})

    parent = self()
    park_ref = make_ref()

    :ok =
      :sys.install(
        store,
        {park_ref,
         fn
           :waiting,
           {:in, {:"$gen_call", from, {:park, ^id, _name, _kind, _deadline, _opts}}},
           _ ->
             {:parking, from}

           {:parking, from}, {:out, {:ok, _waiter}, from, _state}, _ ->
             send(parent, {:waiter_parked, park_ref})
             :done

           state, _event, _proc_state ->
             state
         end, :waiting}
      )

    victim = spawn(fn -> send(parent, {:attempt, Engine.attempt(store, id)}) end)
    await_waiter(store, id, park_ref, victim)

    assert Effects.all(effects) == %{admit: 1, authorize: 1, pick_robot: 1}
    assert Effects.count(effects, :commit) == 0
    assert FulfillmentRobot.command_count(c.robot) == 1

    Ledger.kill_attempt(victim)
    refute Process.alive?(victim)
    Clock.advance(3_600_000)

    {:ok, _} = Testing.signal(store, id, Ledger.signal_name(), :approved)
    assert [{^id, {:completed, _}}] = Testing.drain(store)

    assert Testing.status(store, id) == :completed
    assert Effects.all(effects) == %{admit: 1, authorize: 1, pick_robot: 1, commit: 1}
    assert PaymentServer.request_count(c.payment) == 1

    run = standing_run(t, c, id)
    assert length(run.events) == 11

    assert run.events |> Enum.map(& &1.attributes.task) |> Enum.sort() ==
             Ledger.model().tasks |> Enum.map(&to_string(&1.id)) |> Enum.sort()

    assert Standing.plan_correct(run) == :ok
    assert Standing.execution_correct(run) == :ok
    assert Standing.observed_consequence_correct(run) == :ok
    assert Standing.standing(run) == :alive

    {:ok, receipt} = Standing.receipt(run, replay_commands: replay_commands())
    assert receipt.standing.value == "ALIVE"
    assert receipt.identity.run_id == id
    assert receipt.authority.ceiling == "CONSTRUCT"
    assert receipt.replay.ledger_digest =~ ~r/^[0-9a-f]{128}$/
    assert receipt.consequence.observed.shipments == 1

    subject = Subject.bind(Ledger.model())
    assert {:ok, json} = ProcessEvidence.export(run.events, :ocel2_json)
    assert json =~ subject.id
    env = AshEx4pm.envelope(run.events, subject: subject)
    assert env["schema"] == "ash_ex4pm/1" and length(env["events"]) == 11

    if AshEx4pm.available?() do
      assert {:ok, _} = AshEx4pm.validate(run.events, subject: subject)
    else
      assert {:error, %{reason: :unsupported}} = AshEx4pm.validate(run.events)
    end

    # Anti-vacuity: extra commit flips the same run to lost standing.
    Effects.record(effects, :commit)
    assert Standing.standing(standing_run(t, c, id)) == {:lost, [:execution_correct]}
  end

  test "refused release commits nothing", %{store: store, effects: effects} = t do
    c = collab()
    :ok = start(t, c, "proc-refused")
    refute match?({:completed, _}, Ledger.drive(store, "proc-refused", :refused))
    assert Effects.count(effects, :commit) == 0
    assert shipments(t.order.id) == []
    assert Ash.get!(Order, t.order.id).status != :fulfilled
  end

  test "falsifier 1: self-reported commit persisting nothing loses observed consequence", t do
    c = collab()
    :ok = start(t, c, "f1", %{commit_shipment: [persist: false]})
    assert {:completed, _} = Ledger.drive(t.store, "f1")
    assert shipments(t.order.id) == []

    run = standing_run(t, c, "f1")
    assert Standing.plan_correct(run) == :ok
    assert Standing.execution_correct(run) == :ok
    assert {:error, failed} = Standing.observed_consequence_correct(run)
    assert :order_fulfilled in failed and :one_shipment in failed
    assert Standing.standing(run) == {:lost, [:observed_consequence_correct]}

    {:ok, receipt} = Standing.receipt(run, replay_commands: replay_commands())
    assert receipt.standing.value == "REFUSED(observed_consequence_correct)"
    assert receipt.standing.broken_term == "R_missing_consequence"
  end

  test "falsifier 2: double physical pick loses execution_correct", t do
    c = collab()
    :ok = start(t, c, "f2", %{pick_inventory: [double: true]})
    assert {:completed, _} = Ledger.drive(t.store, "f2")
    assert FulfillmentRobot.command_count(c.robot) == 2

    run = standing_run(t, c, "f2")
    assert {:error, _} = Standing.execution_correct(run)
    assert Standing.standing(run) == {:lost, [:execution_correct]}
  end

  test "falsifier 3: wrong picked item loses picked_item_is_ordered_item", t do
    c = collab()
    :ok = start(t, c, "f3", %{pick_inventory: [item: "ITEM-B"]})
    assert {:completed, _} = Ledger.drive(t.store, "f3")

    run = standing_run(t, c, "f3")
    assert {:error, [:picked_item_is_ordered_item]} = Standing.observed_consequence_correct(run)
    assert Standing.standing(run) == {:lost, [:observed_consequence_correct]}
  end

  test "falsifier 4: manual provider when robotic selected loses plan_correct (mu_on_O)", t do
    c = collab()
    :ok = start(t, c, "f4", %{pick_inventory: [provider: :fulfillment_manual]})
    assert {:completed, _} = Ledger.drive(t.store, "f4")
    assert Effects.count(t.effects, :pick_manual) == 1
    assert Effects.count(t.effects, :pick_robot) == 0

    run = standing_run(t, c, "f4")

    assert {:error, {:provider_not_selected, "pick_inventory", "fulfillment_manual", :actuator}} =
             Standing.plan_correct(run)

    assert Standing.standing(run) == {:lost, [:plan_correct]}
    {:ok, receipt} = Standing.receipt(run, replay_commands: replay_commands())
    assert receipt.standing.broken_term == "mu_on_O"
  end

  test "falsifier 5 & control: declined payment committed is FOND-inadmissible; honest decline halts",
       t do
    c = collab(mode: fn _ -> 402 end)
    :ok = start(t, c, "f5", %{authorize_payment: [lenient: true]})
    assert {:completed, _} = Ledger.drive(t.store, "f5")

    run = standing_run(t, c, "f5")

    assert {:error, {:inadmissible_path, :authorize_payment, "declined"}} =
             Standing.plan_correct(run)

    assert Standing.standing(run) == {:lost, [:plan_correct]}

    Domain.reset!()
    order2 = Ash.create!(Order, %{sku: "ITEM-A", quantity: 2, amount: 500}, action: :place)
    effects2 = :"qf_proc_effects_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: effects2)
    t2 = %{t | order: order2, effects: effects2}

    c2 =
      collab(
        mode: fn _ -> 402 end,
        worker_name: :"qf_proc_worker_#{System.unique_integer([:positive])}"
      )

    :ok = start(t2, c2, "f5c")
    refute match?({:completed, _}, Ledger.drive(t2.store, "f5c"))
    assert Effects.count(t2.effects, :commit) == 0
    assert Effects.count(t2.effects, :pick_robot) == 0
    assert FulfillmentRobot.command_count(c2.robot) == 0
    assert Ash.get!(Order, order2.id).status == :new
  end

  test "falsifier 6 & control: lost authorize checkpoint double-charges; full ledger stays 1x",
       t do
    c = collab()
    :ok = start(t, c, "f6")
    assert [{"f6", {:parked, _}}] = Testing.drain(t.store)
    assert Effects.count(t.effects, :authorize) == 1

    {:ok, fresh} = rebuild(t.store, "f6", &(Ledger.task_of(&1.label) == "authorize_payment"))
    assert {:completed, _} = Ledger.drive(fresh, "f6")
    assert PaymentServer.request_count(c.payment) == 2

    run = standing_run(%{t | store: fresh}, c, "f6")
    assert {:error, _} = Standing.execution_correct(run)
    assert {:lost, broken} = Standing.standing(run)
    assert :execution_correct in broken and :plan_correct in broken
    refute :observed_consequence_correct in broken

    Domain.reset!()
    order2 = Ash.create!(Order, %{sku: "ITEM-A", quantity: 2, amount: 500}, action: :place)
    effects2 = :"qf_proc_effects_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: effects2)
    {:ok, s2} = Ets.start_link()
    c2 = collab(worker_name: :"qf_proc_worker_#{System.unique_integer([:positive])}")
    t2 = %{t | store: s2, order: order2, effects: effects2}
    :ok = start(t2, c2, "f6c")
    assert [{"f6c", {:parked, _}}] = Testing.drain(s2)
    {:ok, fresh2} = rebuild(s2, "f6c", fn _ -> false end)
    assert {:completed, _} = Ledger.drive(fresh2, "f6c")
    assert PaymentServer.request_count(c2.payment) == 1
    assert Standing.standing(standing_run(%{t2 | store: fresh2}, c2, "f6c")) == :alive
  end

  defp await_waiter(store, id, park_ref, victim) do
    mref = Process.monitor(victim)

    try do
      if Testing.waiting_on(store, id) != [] do
        :ok
      else
        receive do
          {:waiter_parked, ^park_ref} ->
            :ok

          {:DOWN, ^mref, :process, ^victim, reason} ->
            flunk("exited before park: #{inspect(reason)}")
        after
          5_000 -> flunk("attempt never parked a waiter")
        end
      end
    after
      Process.demonitor(mref, [:flush])
      :sys.remove(store, park_ref)
      receive do: ({:waiter_parked, ^park_ref} -> :ok), after: (0 -> :ok)
    end
  end

  defp rebuild(old, id, drop?) do
    persisted = Ets.get_run(old, id)
    ledger = Ets.standing(old, id)
    waiters = Ets.waiters(old, id)
    GenServer.stop(old)

    {:ok, fresh} = Ets.start_link()

    {:ok, _} =
      Ets.start_run(fresh, %{
        id: persisted.id,
        model: persisted.model,
        bindings: persisted.bindings,
        inputs: persisted.inputs,
        context: persisted.context,
        parent: nil
      })

    {:ok, _} = Ets.transition(fresh, id, :any, persisted.status, %{})

    for cp <- ledger, not drop?.(cp) do
      {:ok, _} =
        Ets.record(fresh, id, cp.step_key, cp.label, cp.output, %{impl: cp.impl, args: cp.args})
    end

    for w <- waiters, do: {:ok, _} = Ets.park(fresh, id, w.name, w.kind, w.deadline, [])
    {:ok, fresh}
  end
end
