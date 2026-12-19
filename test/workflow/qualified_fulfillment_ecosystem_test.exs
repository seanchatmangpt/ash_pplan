defmodule AshPPlan.Workflow.QualifiedFulfillmentEcosystemTest do
  @moduledoc """
  Ecosystem court for the GENERATED `qualified_fulfillment` model (all 11 tasks)
  on the native durable ledger with real collaborators (Ash ETS resources, Bandit
  payment server, tmp-dir files, supervised worker, FulfillmentRobot, Scheduler,
  Store.Ets, Engine, Reactor). Additional falsifiers live in
  `QualifiedFulfillmentProcessCourtTest`.
  """
  use ExUnit.Case, async: false

  require Ash.Query

  alias AshPPlan.Examples.QualifiedFulfillment.{Domain, Ledger, Order, Shipment, Standing}
  alias AshPPlan.ProcessEvidence
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Status, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Standing, as: LibStanding
  alias AshPPlan.Test.{Effects, FulfillmentRobot, PaymentServer, QualifiedFulfillmentCollab}
  alias AshPPlan.Workflow.{Model, Subject}

  setup do
    Domain.reset!()
    Ledger.install_adapter!()
    Clock.use_test_clock()
    start_supervised!(AshPPlan.Scheduler)

    dir =
      Path.join(
        System.tmp_dir!(),
        "qf-eco-#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}"
      )

    effects = :"qf_eco_effects_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: effects)
    {:ok, store} = Ets.start_link()

    on_exit(fn ->
      Clock.reset()
      File.rm_rf(dir)
      Domain.reset!()
    end)

    order = Ash.create!(Order, %{sku: "SKU-1", quantity: 2, amount: 500}, action: :place)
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

  defp run_killed(t, c, id) do
    :ok = start(t, c, id, %{await_human_release: [block_ms: 30_000]})
    parent = self()
    victim = spawn(fn -> send(parent, {:attempt, Engine.attempt(t.store, id)}) end)
    await_parked_or_done(t.store, id)

    Ledger.kill_attempt(victim)
    Clock.advance(3_600_000)

    if Status.terminal?(Testing.status(t.store, id)) do
      :ended
    else
      {:ok, _} = Testing.signal(t.store, id, Ledger.signal_name(), :approved)
      t.store |> Testing.drain() |> Enum.filter(&match?({^id, _}, &1)) |> List.last() |> elem(1)
    end
  end

  defp await_parked_or_done(store, id, tries \\ 400) do
    cond do
      Status.terminal?(Testing.status(store, id)) or Testing.waiting_on(store, id) != [] -> :ok
      tries == 0 -> flunk("attempt neither parked nor ended")
      true -> Process.sleep(10) && await_parked_or_done(store, id, tries - 1)
    end
  end

  defp verdict(t, c, id) do
    %{
      model: Ledger.model(),
      selection: Ledger.selection(),
      events: Ledger.events(t.store, id),
      effects: t.effects,
      collab: c,
      dir: t.dir,
      order_id: t.order.id,
      run_id: id
    }
    |> Standing.run()
    |> LibStanding.standing()
  end

  defp status(id), do: Ash.get!(Order, id).status
  defp shipments(id), do: Shipment |> Ash.Query.filter(order_id == ^id) |> Ash.read!()
  defp manifest?(t), do: File.exists?(Path.join(t.dir, "manifest-#{t.order.id}.txt"))
  defp tasks_run(t, id), do: t.store |> Ledger.events(id) |> Enum.map(& &1.attributes.task)

  test "full run resumes killed attempt once each, with ALIVE standing and complete coverage",
       %{order: o, effects: effects} = t do
    c = collab()
    assert {:completed, result} = run_killed(t, c, "eco-1")

    assert result.established
    assert Testing.status(t.store, "eco-1") == :completed
    assert status(o.id) == :fulfilled
    assert [_] = shipments(o.id)
    assert manifest?(t)
    assert FulfillmentRobot.state(c.robot) == :packing_station
    assert FulfillmentRobot.command_count(c.robot) == 1
    assert AshPPlan.Test.FulfillmentWorker.starts(c.worker_name) == 1
    assert PaymentServer.request_count(c.payment) == 1
    assert Effects.all(effects) == %{admit: 1, authorize: 1, pick_robot: 1, commit: 1}
    assert verdict(t, c, "eco-1") == :alive

    # Coverage: generated model, all 11 tasks under subject, 10 families, provider bindings.
    model = Ledger.model()
    assert model == AshPPlan.Examples.Workflows.QualifiedFulfillment.model()
    assert :ok = Model.validate(model)

    subject = Subject.bind(model).id
    events = Ledger.events(t.store, "eco-1")
    model_tasks = model.tasks |> Enum.map(&to_string(&1.id)) |> Enum.sort()
    assert events |> Enum.map(& &1.attributes.task) |> Enum.sort() == model_tasks
    assert length(model_tasks) == 11 and "await_human_release" in model_tasks
    assert Enum.all?(events, &(&1.subject_id == subject))

    families = Enum.map(model.tasks, &(&1.capability |> String.split(".") |> hd()))

    for fam <- ~w(order payment artifact process actuator state human shipment schedule evidence) do
      assert fam in families, "family #{fam} not covered"
    end

    sel = Ledger.selection()
    provider_ids = Enum.map(AshPPlan.Test.Examples.ProviderIndex.modules(), & &1.id())
    bindings = Ledger.bindings()
    assert map_size(bindings) == length(model.tasks)

    for task <- model.tasks do
      assert sel[task.id] in provider_ids
      real = Map.fetch!(bindings, task.id)
      assert real.capability == task.capability and real.provider == sel[task.id]
    end

    # Anti-vacuity: dropping a task changes subject and selection.
    reduced = Map.update!(model, :tasks, &Enum.reject(&1, fn x -> x.id == :schedule_followup end))
    refute Subject.bind(reduced).id == subject
    refute Map.has_key?(Ledger.selection(reduced), :schedule_followup)
  end

  test "falsifier 1: payment declined (402) compensates admit and loses standing", t do
    c = collab(mode: fn _ -> 402 end)
    :ok = start(t, c, "e1")
    outcome = Ledger.drive(t.store, "e1")
    refute match?({:completed, _}, outcome)
    assert status(t.order.id) == :new
    assert PaymentServer.request_count(c.payment) == 1
    refute manifest?(t)
    assert FulfillmentRobot.command_count(c.robot) == 0
    assert {:lost, _} = verdict(t, c, "e1")
  end

  test "falsifier 2: payment server down stops before pick and loses standing", t do
    c = collab()
    c.payment.stop.()
    :ok = start(t, c, "e2")
    refute match?({:completed, _}, Ledger.drive(t.store, "e2"))
    assert status(t.order.id) == :new
    assert FulfillmentRobot.command_count(c.robot) == 0
    refute "pick_inventory" in tasks_run(t, "e2")
    assert {:lost, _} = verdict(t, c, "e2")
  end

  test "falsifier 3: worker absent compensates manifest, skips pick, loses standing", t do
    c = collab()
    :ok = Supervisor.terminate_child(c.supervisor, c.worker_name)
    :ok = start(t, c, "e3")
    refute match?({:completed, _}, Ledger.drive(t.store, "e3"))
    assert FulfillmentRobot.command_count(c.robot) == 0
    assert status(t.order.id) == :new
    refute manifest?(t)
    assert {:lost, _} = verdict(t, c, "e3")
  end

  test "falsifier 4: robot fault compensates manifest, creates no shipment, loses standing", t do
    c = collab()
    FulfillmentRobot.fault(c.robot)
    :ok = start(t, c, "e4")
    refute match?({:completed, _}, Ledger.drive(t.store, "e4"))
    assert shipments(t.order.id) == []
    assert status(t.order.id) == :new
    refute manifest?(t)
    assert {:lost, _} = verdict(t, c, "e4")
  end

  test "falsifier 5: unpacked package fails verification before commit and loses standing", t do
    c = collab()
    :ok = start(t, c, "e5", %{}, %{skip_pack: true})
    refute match?({:completed, _}, Ledger.drive(t.store, "e5"))
    assert shipments(t.order.id) == []
    assert status(t.order.id) == :new
    refute "commit_shipment" in tasks_run(t, "e5")
    assert {:lost, _} = verdict(t, c, "e5")
  end

  test "falsifier 6: mutated model subject separates evidence; empty export omits subject", t do
    c = collab()
    assert {:completed, _} = run_killed(t, c, "eco-base")
    base = Ledger.model()
    mutated = Map.update!(base, :name, &(&1 <> "_mutated"))

    base_subject = Subject.bind(base).id
    mutated_subject = Subject.bind(mutated).id
    refute base_subject == mutated_subject

    base_events = Ledger.events(t.store, "eco-base", base)
    mutated_events = Ledger.events(t.store, "eco-base", mutated)
    assert Enum.all?(base_events, &(&1.subject_id == base_subject))
    assert Enum.all?(mutated_events, &(&1.subject_id == mutated_subject))
    refute Enum.any?(mutated_events, &(&1.subject_id == base_subject))

    assert {:ok, json} = ProcessEvidence.export([], :ocel2_json)
    refute json =~ base_subject
  end
end
