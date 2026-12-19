defmodule AshPPlan.ProcessEvidenceAshEx4pmTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.ProcessEvidence.{AshEx4pm, Event}

  defp events do
    [
      %Event{
        id: "e1",
        activity: "task_attempted",
        timestamp: ~U[2026-09-30 00:00:00Z],
        objects: [{"WorkflowRun", "run:1", "run"}],
        attributes: %{task: "t"},
        subject_id: nil
      }
    ]
  end

  defp ctx do
    [
      subject: %{
        id: "ni:///sha-512;abc",
        workflow: "wf",
        digest: "abc",
        correspondence: %{t: AshPPlan.Workflow.Subject.correspondence("wf", :t)}
      },
      task: :t,
      realization: %AshPPlan.Realization{
        capability: "File.Write",
        provider: :file,
        binding: %{adapter: :reactor_file, op: :file_write}
      },
      authority: :construct,
      evidence: %{receipt: "r1"}
    ]
  end

  test "envelope carries subject, task, realization, authority (pure)" do
    env = AshEx4pm.envelope(events(), ctx())
    assert env["schema"] == "ash_ex4pm/1"
    assert %{"type" => "WorkflowSubject"} = env["objects"]["ni:///sha-512;abc"]
    assert env["objects"]["task:ni:///sha-512;abc:t"]["type"] == "WorkflowTask"

    assert env["objects"]["realization:File.Write:file:file_write"]["attributes"]["adapter"] ==
             "reactor_file"

    [ev] = env["events"]
    assert ev["attributes"]["authority"] == "construct"
    assert ev["attributes"]["subject_id"] == "ni:///sha-512;abc"
    assert length(ev["relationships"]) == 4
  end

  test "real Ex4pm.OCEL.validate_envelope admits it, or typed UNSUPPORTED when deps absent" do
    case AshEx4pm.validate(events(), ctx()) do
      {:ok, _} -> assert AshEx4pm.ex4pm_available?()
      {:error, e} -> assert e == %{reason: :unsupported, detail: :ex4pm_not_available}
    end
  end

  test "real Ingest.ingest_envelope ingests it" do
    if AshEx4pm.ex4pm_available?() do
      {:ok, store} = start_supervised({Ex4pm.Evidence.Store, [name: :ash_ex4pm_t_store]})
      {:ok, miner} = start_supervised({Ex4pm.Engine.OnlineMiner, [name: :ash_ex4pm_t_miner]})

      assert {:ok, r} =
               AshEx4pm.ingest(events(), [{:ingest_opts, [store: store, miner: miner]} | ctx()])

      assert r.status == :ingested
    else
      assert {:error, %{reason: :unsupported}} = AshEx4pm.ingest(events(), ctx())
    end
  end

  test "validate and ingest refuse non-list, [nil], and nil timestamp (or typed UNSUPPORTED)" do
    bad_ts = %Event{
      id: "e-nil-ts",
      activity: "task_attempted",
      timestamp: nil,
      objects: [{"WorkflowRun", "run:1", "run"}],
      attributes: %{task: "t"},
      subject_id: nil
    }

    cases = [
      {:not_a_list, %{reason: :malformed_events, detail: :not_a_list}},
      {[nil], %{reason: :malformed_event, event: nil}},
      {[bad_ts], %{reason: :invalid_timestamp, event: "e-nil-ts"}}
    ]

    for {input, expected} <- cases do
      if AshEx4pm.ex4pm_available?() do
        assert {:error, ^expected} = AshEx4pm.validate(input, ctx())
        assert {:error, ^expected} = AshEx4pm.ingest(input, ctx())
      else
        assert {:error, %{reason: :unsupported, detail: :ex4pm_not_available}} =
                 AshEx4pm.validate(input, ctx())

        assert {:error, %{reason: :unsupported, detail: :ex4pm_not_available}} =
                 AshEx4pm.ingest(input, ctx())
      end
    end
  end

  # Runtime Ash.Resource compilation (Spark DSL) is the cost; unavoidable for a real declared resource.
  @tag :slow
  test "activities/1 reads AshEx4pm.Info from a real declared resource, or typed UNSUPPORTED" do
    if AshEx4pm.available?() do
      # Module is defined at runtime (post protocol consolidation), so the
      # compiler would emit an Inspect-consolidation warning on stderr; the
      # dedicated option keeps it out of other async tests' stderr assertions.
      previous = Code.get_compiler_option(:ignore_already_consolidated)

      Code.put_compiler_option(:ignore_already_consolidated, true)

      try do
        Code.eval_string("""
        defmodule AshPPlan.Test.Ex4pmThing do
          use Ash.Resource, domain: nil, data_layer: Ash.DataLayer.Ets, extensions: [AshEx4pm]
          ex4pm do
            activity :thing_created, on: :create
          end
          attributes do
            uuid_primary_key :id
          end
          actions do
            defaults [:read]
            create :create
          end
        end
        """)
      after
        Code.put_compiler_option(:ignore_already_consolidated, previous)
      end

      assert {:ok, [%{name: :thing_created, on: :create}]} =
               AshEx4pm.activities(AshPPlan.Test.Ex4pmThing)

      assert {:error, %{reason: :not_an_ex4pm_resource}} =
               AshEx4pm.activities(AshPPlan.Realization)
    else
      assert {:error, %{reason: :unsupported}} = AshEx4pm.activities(AshPPlan.Realization)
    end
  end
end

defmodule AshPPlan.Workflow.ProcessEvidenceCourtTest do
  @moduledoc """
  Process-evidence court over a real run of the UltraCode workflow (real local
  provider, real Runtime). Events come from `AshPPlan.ProcessEvidence.events_from_receipt/3`
  and are routed through the ex4pm adapter, so every falsifier is checked on the
  ex4pm/OCEL2 form. No mocks.

  Falsifiers: duplicated consequential event, wrong object binding, and a
  self-report with no post-state event (no standing).
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.Ex4pm, as: Adapter
  alias AshPPlan.Workflow.{Runtime, Subject}

  @workflow AshPPlan.Examples.Workflows.FileRelease

  defp receipt(state, started_at, mono) do
    ExecutionReceipt.observe(
      "urn:workflow:" <> state.subject.id,
      state.run_id,
      state.outcome,
      started_at,
      mono
    )
  end

  defp ex_events(evs) do
    assert {:ok, mapped} = Adapter.to_events(evs)
    mapped
  end

  defp acts(mapped), do: Enum.map(mapped, &{&1.attributes.task, &1.activity})

  defp expected(state, activities),
    do: for(t <- state.model.tasks, a <- activities, do: {to_string(t.id), a})

  defp diff(expected, observed) do
    e = Enum.frequencies(expected)
    o = Enum.frequencies(observed)

    Enum.reduce(Enum.uniq(Map.keys(e) ++ Map.keys(o)), {[], []}, fn k, {miss, extra} ->
      d = Map.get(o, k, 0) - Map.get(e, k, 0)

      cond do
        d < 0 -> {[k | miss], extra}
        d > 0 -> {miss, [k | extra]}
        true -> {miss, extra}
      end
    end)
  end

  @done ["task_attempted", "task_succeeded"]

  defp conformant?(state, mapped), do: diff(expected(state, @done), acts(mapped)) == {[], []}

  # Binding on the ex4pm form: subject attribute and the WorkflowRun/Capability relationships.
  defp bound?(state, mapped) do
    run = "run:" <> ExecutionReceipt.run_identifier(state.run_id)
    caps = Map.new(state.model.tasks, &{to_string(&1.id), "cap:" <> to_string(&1.capability)})

    Enum.all?(mapped, fn e ->
      ids = Enum.map(e.relationships, & &1.object_id)

      e.attributes.subject_id == state.subject.id and run in ids and
        Map.get(caps, e.attributes.task) in ids
    end)
  end

  defp standing?(mapped, task),
    do: Enum.any?(mapped, &(&1.attributes.task == task and &1.activity == "task_succeeded"))

  setup_all do
    started = DateTime.utc_now()
    mono = System.monotonic_time(:microsecond)

    {:ok, state} =
      Runtime.run(Steps.workflow(), %{frontier: [%{id: :a, status: :open, deps: []}]},
        providers: [Steps.Local]
      )

    r = receipt(state, started, mono)

    evs =
      ProcessEvidence.events_from_receipt(r, state.subject, tasks: state.model.tasks)

    {:ok, state: state, receipt: r, raw: evs, evs: ex_events(evs)}
  end

  test "real run yields subject-bound process evidence on the ex4pm form", ctx do
    %{state: s, receipt: r, raw: raw, evs: evs} = ctx
    assert s.observation.state == :succeeded
    assert r.status == :succeeded
    assert s.subject.id == Subject.bind(s.model).id
    assert Subject.bind(@workflow.model()).id =~ "ni:///sha-512;"
    assert length(evs) == 2 * length(s.model.tasks)
    assert Enum.all?(evs, &match?(%{__struct__: Elixir.Ex4pm.Event}, &1))
    assert conformant?(s, evs)
    assert bound?(s, evs)
    assert Enum.all?(s.model.tasks, &standing?(evs, to_string(&1.id)))

    assert {:ok, json} = Adapter.export(raw, :ocel2_json)
    assert is_binary(json) and json =~ "task_succeeded"
  end

  test "ex4pm event log carries every event and object", %{raw: raw} do
    assert {:ok, log} = Adapter.to_event_log(raw)
    assert length(log.events) == length(raw)
    assert map_size(log.objects) > 0
  end

  test "falsifier: duplicated consequential event is detected", %{state: s, evs: evs} do
    dup = evs ++ [Enum.find(evs, &(&1.activity == "task_succeeded"))]
    refute conformant?(s, dup)
    {[], extra} = diff(expected(s, @done), acts(dup))
    assert [{_, "task_succeeded"}] = extra
  end

  test "falsifier: wrong object binding is detected", %{state: s, raw: raw} do
    [first | rest] = raw
    wrong_run = %{first | objects: [{"WorkflowRun", "run:other", "run"} | tl(first.objects)]}
    refute bound?(s, ex_events([wrong_run | rest]))

    wrong_subject = %{first | subject_id: "ni:///sha-512;other"}
    assert {:ok, [m | _]} = Adapter.to_events([wrong_subject | rest])
    refute bound?(s, [m])
  end

  test "falsifier: self-report without post-state event has no standing", %{state: s, evs: evs} do
    task = to_string(hd(s.model.tasks).id)

    claimed =
      Enum.reject(evs, &(&1.attributes.task == task and &1.activity == "task_succeeded"))

    refute standing?(claimed, task)
    refute conformant?(s, claimed)
    {missing, []} = diff(expected(s, @done), acts(claimed))
    assert {task, "task_succeeded"} in missing
  end

  test "falsifier: a failed receipt yields no succeeded events", %{state: s, receipt: r} do
    failed = %{r | status: :failed}
    raw = ProcessEvidence.events_from_receipt(failed, s.subject, tasks: s.model.tasks)
    mapped = ex_events(raw)
    refute Enum.any?(mapped, &(&1.activity == "task_succeeded"))
    refute conformant?(s, mapped)
  end
end

defmodule AshPPlan.QualifiedFulfillmentDomainTest do
  @moduledoc """
  Court for the qualified-fulfillment Ash domain: real ETS-backed resources and
  real Reactor runs of AdmitOrder / VerifyPackage / CommitShipment, including
  rollback on missing fulfillment and compensation on failed verification.
  """
  use ExUnit.Case, async: false
  require Ash.Query

  alias AshPPlan.Examples.QualifiedFulfillment.{Domain, Fulfillment, Order, Shipment}
  alias AshPPlan.Examples.QualifiedFulfillment.Steps.{AdmitOrder, CommitShipment, VerifyPackage}

  defmodule Flow do
    use Reactor
    input(:order_id)

    step :admit, AdmitOrder do
      argument :order_id, input(:order_id)
    end

    step :verify, VerifyPackage do
      argument :order_id, result(:admit, [:order_id])
    end

    step :commit, CommitShipment do
      argument :order_id, result(:verify, [:order_id])
    end

    return :commit
  end

  defmodule Pack do
    use Reactor.Step
    require Ash.Query

    @impl true
    def run(%{order_id: id}, _c, _o) do
      for f <- Fulfillment |> Ash.Query.filter(order_id == ^id) |> Ash.read!(),
          do: Ash.update!(f, %{}, action: :pack)

      {:ok, %{order_id: id}}
    end
  end

  defmodule PackedFlow do
    use Reactor
    input(:order_id)

    step :admit, AdmitOrder do
      argument :order_id, input(:order_id)
    end

    step :pack, Pack do
      argument :order_id, result(:admit, [:order_id])
    end

    step :verify, VerifyPackage do
      argument :order_id, result(:pack, [:order_id])
    end

    step :commit, CommitShipment do
      argument :order_id, result(:verify, [:order_id])
    end

    return :commit
  end

  setup do
    Domain.reset!()
    on_exit(&Domain.reset!/0)
    {:ok, order: Ash.create!(Order, %{sku: "SKU-1", quantity: 2, amount: 500}, action: :place)}
  end

  defp fulfillments(id), do: Fulfillment |> Ash.Query.filter(order_id == ^id) |> Ash.read!()
  defp pack(id), do: Enum.each(fulfillments(id), &Ash.update!(&1, %{}, action: :pack))
  defp status(id), do: Ash.get!(Order, id).status
  defp shipments(id), do: Shipment |> Ash.Query.filter(order_id == ^id) |> Ash.read!()

  defp admit_and_verify(id) do
    {:ok, _} = AdmitOrder.run(%{order_id: id}, %{}, [])
    pack(id)
    {:ok, _} = VerifyPackage.run(%{order_id: id}, %{}, [])
  end

  test "admit opens ledger once; verify rejects unpacked and accepts packed", %{order: o} do
    assert {:ok, %{order_status: :admitted}} = AdmitOrder.run(%{order_id: o.id}, %{}, [])
    assert status(o.id) == :admitted
    assert [%{packed: false, receipts: []}] = fulfillments(o.id)
    assert {:error, _} = AdmitOrder.run(%{order_id: o.id}, %{}, [])

    assert {:error, :package_not_packed} = VerifyPackage.run(%{order_id: o.id}, %{}, [])
    pack(o.id)
    assert {:ok, %{order_status: :verified}} = VerifyPackage.run(%{order_id: o.id}, %{}, [])
  end

  test "commit is atomic, rejects duplicate commit, and undo/4 reverses it", %{order: o} do
    admit_and_verify(o.id)
    assert {:ok, %{shipment_id: sid} = res} = CommitShipment.run(%{order_id: o.id}, %{}, [])
    assert status(o.id) == :fulfilled
    assert [%{id: ^sid}] = shipments(o.id)
    assert [%{receipts: [%{kind: "shipment_committed"}]}] = fulfillments(o.id)

    assert {:error, _} = CommitShipment.run(%{order_id: o.id}, %{}, [])
    assert status(o.id) == :fulfilled and length(shipments(o.id)) == 1

    assert :ok = CommitShipment.undo(res, %{order_id: o.id}, %{}, [])
    assert status(o.id) == :verified
    assert shipments(o.id) == []
    assert [%{receipts: []}] = fulfillments(o.id)
  end

  test "missing fulfillment rolls back commit without fulfilling order", %{order: o} do
    admit_and_verify(o.id)
    Enum.each(fulfillments(o.id), &Ash.destroy!/1)
    assert {:error, :fulfillment_missing} = CommitShipment.run(%{order_id: o.id}, %{}, [])
    assert status(o.id) == :verified
    assert shipments(o.id) == []
  end

  test "real Reactor run compensates admit on failure and commits when packed", %{order: o} do
    assert {:error, _} = Reactor.run(Flow, %{order_id: o.id}, %{}, async?: false)
    assert status(o.id) == :new
    assert fulfillments(o.id) == []

    assert {:ok, %{order_status: :fulfilled}} =
             Reactor.run(PackedFlow, %{order_id: o.id}, %{}, async?: false)

    assert status(o.id) == :fulfilled
  end
end

defmodule AshPPlan.Workflow.QualifiedFulfillmentDurableTest do
  @moduledoc """
  Durable park/kill/resume court for the qualified-fulfillment human release, on the native
  ledger engine.

  Real Reactor, real ETS store, real OTP processes. The runner process is killed after the park
  and a fresh runner resumes from the store. Effect counters live in an Agent outside the
  runner; every consequential effect must have executed exactly once. Anti-vacuity: a restart
  that begins a new run (no ledger) double-counts effects, a refused release commits nothing, and
  a terminal run is never re-run.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.Examples.QualifiedFulfillment.{Durable, Followup}
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  setup do
    DurableFx.install_adapter!()
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, _} = Effects.start_link()
    {:ok, store} = Ets.start_link()
    {:ok, store: store}
  end

  test "park, kill, restart, resume approved: no consequential effect repeats", %{store: store} do
    assert {:halted, id} = Durable.run(store, "run-1", "order-7")
    assert Effects.all() == %{admit: 1, authorize: 1}
    assert Testing.status(store, id) in [:waiting, :polling]
    assert length(Testing.tape(store, id)) == 2

    assert {:ok, _} = Durable.resume(store, id, :approved)

    assert Effects.all() == %{admit: 1, authorize: 1, commit: 1}
    assert Testing.status(store, id) == :completed
    assert length(Testing.tape(store, id)) == 4
  end

  test "refused release commits nothing and the run unwinds", %{store: store} do
    {:halted, id} = Durable.run(store, "run-2", "order-8")

    assert {:error, {:release_not_approved, :refused}} = Durable.resume(store, id, :refused)
    assert Effects.count(:commit) == 0
    assert Effects.count(:admit) == 1
    assert Testing.status(store, id) == :cancelled
  end

  test "a terminal run is never re-run", %{store: store} do
    {:halted, id} = Durable.run(store, "run-3", "order-9")
    {:ok, _} = Durable.resume(store, id, :approved)

    assert Engine.attempt(store, id) == :ended
    assert Effects.all() == %{admit: 1, authorize: 1, commit: 1}
  end

  test "anti-vacuity: a restart that starts a new run repeats effects", %{store: store} do
    {:halted, _} = Durable.run(store, "run-4", "order-9")
    {:halted, _} = Durable.run(store, "run-4b", "order-9")
    assert Effects.count(:admit) == 2
  end

  test "followup job carries the run reference and runs the check", %{store: store} do
    {:halted, id} = Durable.run(store, "run-5", "order-11")
    {:ok, _} = Durable.resume(store, id, :approved)

    scheduler = start_supervised!({AshPPlan.Scheduler, name: nil})

    assert {:ok, %{record: record, job: job}} = Followup.schedule(id, server: scheduler)
    assert record.run_ref == id
    assert is_integer(job)
    assert_receive {:check_delivery_status, %{run_ref: ^id}}, 2_000

    assert {:ok, checked} =
             record
             |> Ash.Changeset.for_update(:check_delivery_status, %{}, domain: Followup.Domain)
             |> Ash.update()

    assert checked.checked
    assert checked.run_ref == id
  end
end
