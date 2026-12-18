defmodule AshPPlan.Workflow.ObservationMiddlewareTest do
  @moduledoc """
  Court: `AshPPlan.Reactor.Middleware.Observation` on a real two-step Reactor run emits
  telemetry, log lines and ProcessEvidence events that all resolve to the model's subject, plus
  a PROV receipt on completion. Anti-vacuity: an un-enriched reactor yields no step
  observations, a failing step emits `:error`, and the observed subject changes with the model.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AshPPlan.ProcessEvidence
  alias AshPPlan.Reactor.Middleware.Observation
  alias AshPPlan.Reactor.Middleware.Observation.Collector
  alias AshPPlan.Workflow.{Model, Subject}

  defmodule Ok do
    @moduledoc false
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:ok, :done}
  end

  defmodule Boom do
    @moduledoc false
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:error, :boom}
  end

  defp model(name) do
    {:ok, m} =
      Model.new(
        name: name,
        goal: "close",
        tasks: [
          [id: :observe, capability: "File.Read", authority: :observe],
          [id: :build, capability: "File.Write", after: [:observe], authority: :construct]
        ]
      )

    m
  end

  defp reactor(second, workflow \\ "obs-bare") do
    obs = String.to_atom(Subject.correspondence(workflow, :observe).reactor)
    bld = String.to_atom(Subject.correspondence(workflow, :build).reactor)
    {:ok, r} = Reactor.Builder.add_step(Reactor.Builder.new(), obs, Ok, [])
    {:ok, r} = Reactor.Builder.add_step(r, bld, second, observed: {:result, obs})
    {:ok, r} = Reactor.Builder.return(r, bld)
    r
  end

  defp run(name, second) do
    m = model(name)
    {:ok, r} = AshPPlan.Reactor.enrich(reactor(second, name), m)
    {:ok, r} = AshPPlan.Reactor.add_middleware(r, [Observation])
    {:ok, c} = Collector.start()
    log = capture_log(fn -> send(self(), {:res, Reactor.run(r, %{}, %{}, async?: false)}) end)
    res = receive do: ({:res, x} -> x)
    evs = Collector.events(c)
    Collector.stop(c)
    {m, res, evs, log}
  end

  test "every step observation resolves to the model subject; run emits PROV" do
    {m, res, evs, log} = run("obs-ok", Ok)
    subject = Subject.bind(m).id
    assert {:ok, :done} = res

    steps = for {[:ash_pplan, :observation, :step, p], _, meta} <- evs, do: {p, meta}
    assert Enum.map(steps, &elem(&1, 0)) |> Enum.sort() == [:start, :start, :stop, :stop]

    for {_p, meta} <- steps do
      assert meta.subject_id == subject
      assert meta.evidence.subject_id == subject
    end

    assert Enum.map(steps, fn {_, m} -> m.task end) |> Enum.uniq() |> Enum.sort() == [
             "build",
             "observe"
           ]

    [{_, _, run_meta}] = for {[:ash_pplan, :observation, :run, :stop], _, _} = e <- evs, do: e
    assert run_meta.subject_id == subject
    assert run_meta.receipt.status == :succeeded
    assert run_meta.prov =~ "prov#Activity"

    events =
      for {_, _, %{evidence: e}} <-
            Enum.filter(evs, fn {_, _, m} -> Map.has_key?(m, :evidence) end),
          do: e

    assert {:ok, json} = ProcessEvidence.export(events, :ocel2_json)
    assert json =~ subject
    assert log =~ "ash_pplan.step phase=start task=observe subject=#{subject}"
  end

  test "failing step emits :error and run :error" do
    {_m, res, evs, log} = run("obs-fail", Boom)
    assert {:error, _} = res

    assert Enum.any?(
             evs,
             &match?({[:ash_pplan, :observation, :step, :error], _, %{task: "build"}}, &1)
           )

    assert Enum.any?(evs, &match?({[:ash_pplan, :observation, :run, :error], _, _}, &1))
    assert log =~ "phase=error"
  end

  test "anti-vacuity: different model gives different subject; un-enriched emits no step events" do
    {m1, _, e1, _} = run("obs-a", Ok)
    {m2, _, e2, _} = run("obs-b", Ok)
    refute Subject.bind(m1).id == Subject.bind(m2).id
    [{_, _, a}] = Enum.filter(e1, &match?({[_, _, :run, :stop], _, _}, &1))
    [{_, _, b}] = Enum.filter(e2, &match?({[_, _, :run, :stop], _, _}, &1))
    refute a.subject_id == b.subject_id

    {:ok, bare} = Reactor.Builder.add_middleware(reactor(Ok), Observation)
    {:ok, c} = Collector.start()
    capture_log(fn -> Reactor.run(bare, %{}, %{}, async?: false) end)
    assert Collector.events(c) == []
    Collector.stop(c)
  end

  describe "ledger checkpoints as ProcessEvidence events" do
    alias AshPPlan.Reactor.Durable.{Clock, Engine, Run}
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

    # Drive the decorated durable reactor directly so the Observation middleware is installed.
    defp observed_attempt(store, id) do
      {:ok, rec} = Engine.start(store, %{DurableFx.attrs(id) | context: %{run_id: id}})
      {:ok, reactor} = Run.reactor_for(rec)
      {:ok, reactor} = AshPPlan.Reactor.add_middleware(reactor, [Observation])

      durable = %{
        store: store,
        store_module: Ets,
        run_id: id,
        checkpoints: Map.new(Ets.checkpoints(store, id), fn {k, cp} -> {k, cp.output} end)
      }

      reactor = Run.decorate(reactor, durable)
      {:ok, c} = Collector.start()

      capture_log(fn ->
        send(self(), {:res, Reactor.run(reactor, rec.inputs, rec.context, async?: false)})
      end)

      res = receive do: ({:res, x} -> x)
      evs = Collector.events(c)
      Collector.stop(c)
      {rec, res, evs}
    end

    test "a halted durable run maps each standing checkpoint to an evidence event", %{
      store: store
    } do
      {rec, res, evs} = observed_attempt(store, "obs-led-1")
      assert {:halted, _} = res
      subject = Subject.bind(rec.model).id

      [{_, _, meta}] = for {[:ash_pplan, :observation, :run, :halt], _, _} = e <- evs, do: e
      assert [first, second] = meta.ledger_evidence
      assert first.activity == "task_succeeded"
      assert first.subject_id == subject
      assert {"WorkflowRun", "run:obs-led-1", "run"} in first.objects
      seqs = Enum.map(meta.ledger_evidence, & &1.attributes.seq)
      assert seqs == Enum.sort(seqs) and length(Enum.uniq(seqs)) == 2
      assert second.id != first.id

      assert {:ok, json} = ProcessEvidence.export(meta.ledger_evidence, :ocel2_json)
      assert json =~ subject
    end

    test "a taken-back checkpoint is reported as task_undone", %{store: store} do
      {_rec, {:halted, _}, _} = observed_attempt(store, "obs-led-2")
      # $intent rows are intent metadata, not completed work — excluded from the standing set
      [first, second] =
        store
        |> Ets.standing("obs-led-2")
        |> Enum.reject(&AshPPlan.Reactor.Durable.Key.intent_row?/1)
        |> Enum.sort_by(& &1.seq)

      assert {:ok, _} = Ets.claim_undo(store, "obs-led-2", first.step_key, Clock.now())

      # two-phase undo law: only mark_undone commits the take-back onto the tape
      assert {:ok, _} = Ets.mark_undone(store, "obs-led-2", first.step_key, Clock.now())

      context = %{durable: %{store: store, store_module: Ets, run_id: "obs-led-2"}}
      assert [undone, standing] = Observation.ledger_events(context, "ni:///sha-512;x")
      assert undone.activity == "task_undone"
      assert undone.attributes.step == first.label
      assert standing.activity == "task_succeeded"
      assert standing.attributes.step == second.label
    end

    test "anti-vacuity: a non-durable context yields no ledger events" do
      assert Observation.ledger_events(%{}, "ni:///sha-512;x") == []
      {_m, :ok = _ok, evs, _log} = {nil, :ok, elem(run("obs-nodur", Ok), 2), nil}
      [{_, _, meta}] = Enum.filter(evs, &match?({[_, _, :run, :stop], _, _}, &1))
      assert meta.ledger_evidence == []
    end
  end
end
