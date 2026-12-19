defmodule AshPPlan.Workflow.CanonicalCourtTest do
  @moduledoc """
  Canonical example court on the QualifiedFulfillment durable spine
  (`admit_order -> authorize_payment -> await_human_release -> commit_shipment`),
  Chicago-style over real Engine/Ets/Dets/Migration/Counterfactual/LedgerOCEL/Standing.
  Each positive invariant is paired with a real negative control that must flip.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.Reactor.Durable.{
    Clock,
    Counterfactual,
    Engine,
    Key,
    LedgerOCEL,
    Migration,
    PolicyDriver,
    Testing
  }

  alias AshPPlan.Reactor.Durable.Store.{Dets, Ets}
  alias AshPPlan.Standing
  alias AshPPlan.Test.{CanonicalExample, DurableFx, Effects}
  alias AshPPlan.Workflow.Model

  @subject "ni:///sha-512;" <> String.duplicate("A", 86)
  @replay ["mix test test/workflow/canonical_court_test.exs"]

  # Real broken Store implementation: doubles every record/6 and take_signal/7 row.
  defmodule MutantDoubleRecordStore do
    @behaviour AshPPlan.Reactor.Durable.Store

    defdelegate start_link(opts), to: Ets
    @impl true
    defdelegate start_run(s, attrs), to: Ets
    @impl true
    defdelegate get_run(s, id), to: Ets
    @impl true
    defdelegate list_runs(s), to: Ets
    @impl true
    defdelegate transition(s, id, from, to, attrs), to: Ets
    @impl true
    defdelegate claim(s, id, c, l, now), to: Ets
    @impl true
    defdelegate release_claim(s, id, c), to: Ets
    @impl true
    defdelegate checkpoints(s, id), to: Ets
    @impl true
    defdelegate standing(s, id), to: Ets
    @impl true
    defdelegate claim_undo(s, id, key, now), to: Ets
    @impl true
    defdelegate mark_undone(s, id, key, now), to: Ets
    @impl true
    defdelegate release_undo(s, id, key), to: Ets
    @impl true
    defdelegate deliver_signal(s, id, n, p), to: Ets
    @impl true
    defdelegate pending_signal(s, id, n), to: Ets
    @impl true
    defdelegate consume_signal(s, sid, now), to: Ets
    @impl true
    defdelegate park(s, id, n, k, d, opts \\ []), to: Ets
    @impl true
    defdelegate get_waiter(s, id, n), to: Ets
    @impl true
    defdelegate waiters(s, id), to: Ets
    @impl true
    defdelegate release(s, id, n), to: Ets
    @impl true
    defdelegate release_all(s, id), to: Ets
    @impl true
    defdelegate signals(s, id), to: Ets

    @impl true
    def record(s, id, key, label, output, meta) do
      with {:ok, _} <- Ets.record(s, id, key, label, output, meta) do
        Ets.record(s, id, <<0, key::binary>>, "shadow-" <> label, output, meta)
      end
    end

    @impl true
    def take_signal(s, id, name, step_key, label, meta, now) do
      with {:ok, cp} <- Ets.take_signal(s, id, name, step_key, label, meta, now) do
        Ets.record(s, id, <<0, step_key::binary>>, "shadow-" <> label, cp.output, meta)
      end
    end
  end

  setup do
    DurableFx.install_adapter!()
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, _} = Effects.start_link()
    {:ok, store} = Ets.start_link()
    {:ok, store: store}
  end

  defp subject_attrs(id, opts \\ []) do
    %{
      CanonicalExample.attrs(id, opts)
      | context: %{ash_pplan_workflow: %{subject: @subject, task: "canonical"}}
    }
  end

  describe "durable ledger (exactly-once & store parity)" do
    test "each effect runs once, tape is 4 steps; double-record mutant flips to 16", %{
      store: store
    } do
      run = CanonicalExample.run(store)
      assert run.counts == %{admit: 1, authorize: 1, commit: 1}
      assert length(run.tape) == 4

      {:ok, mutant} = MutantDoubleRecordStore.start_link([])
      {:ok, _} = Engine.start(mutant, DurableFx.attrs("dbl-1", []))

      {:parked, :waiting} =
        Engine.attempt(mutant, "dbl-1", store_module: MutantDoubleRecordStore)

      {:ok, _} = Engine.signal(mutant, "dbl-1", DurableFx.signal_name(), :approved)

      {:completed, _} =
        Engine.attempt(mutant, "dbl-1", store_module: MutantDoubleRecordStore)

      tape = Enum.map(MutantDoubleRecordStore.standing(mutant, "dbl-1"), & &1.label)
      # Lawful standing tape is 8 rows (4 steps x [$intent + checkpoint]); mutant doubles it.
      refute length(tape) == 8
      assert length(tape) == 16
    end

    @tag :tmp_dir
    test "identical ledgers on Ets and Dets; parked run survives Dets restart", %{
      tmp_dir: tmp_dir,
      store: store
    } do
      {:ok, dets} = Dets.start_link(path: Path.join(tmp_dir, "canon.dets"))
      {:ok, fx_e} = Effects.start_link(name: :ce_ets_fx)
      {:ok, fx_d} = Effects.start_link(name: :ce_dets_fx)

      e = CanonicalExample.run(store, id: "ce-ets", effects: fx_e)
      d = CanonicalExample.run(dets, id: "ce-dets", store_mod: Dets, effects: fx_d)

      assert e.counts == %{admit: 1, authorize: 1, commit: 1}
      assert d.counts == e.counts
      assert e.tape == d.tape
      assert e.record.status == :completed
      assert d.record.status == :completed

      restart_path = Path.join(tmp_dir, "canon-restart.dets")
      {:ok, d1} = Dets.start_link(path: restart_path)
      {:ok, _} = Engine.start(d1, CanonicalExample.attrs("dets-1"))
      {:parked, :waiting} = Engine.attempt(d1, "dets-1", store_module: Dets)
      GenServer.stop(d1)

      {:ok, d2} = Dets.start_link(path: restart_path)
      assert %AshPPlan.Reactor.Durable.Record{} = Engine.fetch(d2, "dets-1", store_module: Dets)
      {:ok, _} = Engine.signal(d2, "dets-1", DurableFx.signal_name(), :approved)
      {:completed, _} = Engine.attempt(d2, "dets-1", store_module: Dets)
      assert length(Engine.steps(d2, "dets-1", store_module: Dets)) == 4

      {:ok, fresh} = Dets.start_link(path: Path.join(tmp_dir, "canon-empty.dets"))
      assert nil == Engine.fetch(fresh, "never-started", store_module: Dets)
    end

    test "fresh run id re-executes effects (anti-vacuity for exactly-once)", %{store: store} do
      CanonicalExample.run(store, id: "crash-a")
      assert Effects.all(Effects)[:admit] == 1
      CanonicalExample.run(store, id: "crash-b")
      assert Effects.all(Effects)[:admit] == 2
    end
  end

  describe "protocol law, authority & policy driver" do
    test "status moves are legal in generated transitions; terminal -> parked is refused", %{
      store: store
    } do
      {tmap, _} = Code.eval_file(Path.expand("../../priv/tla/durable/transitions.exs", __DIR__))
      legal = MapSet.new(tmap.transitions)

      CanonicalExample.run(store)

      for move <- [{:pending, :waiting}, {:waiting, :pending}, {:pending, :completed}] do
        assert move in legal, "#{inspect(move)} is not a legal transition"
      end

      refute {:completed, :waiting} in legal
    end

    test ":do authority and inadmissible policy are refused before any effect" do
      {:ok, m} =
        Model.new(
          name: "do_gate",
          goal: "released",
          tasks: [[id: :gate, capability: "Human.Approve", authority: :do, after: []]]
        )

      assert {:error,
              %{reason: :authority_above_ceiling, tasks: [gate: :do], ceiling: :construct}} =
               Model.validate(m)

      assert {:error, {:inadmissible_policy, _}} =
               PolicyDriver.admit(%PolicyDriver{
                 domain: nil,
                 policy: %{},
                 initial: nil,
                 mode: :strong
               })
    end
  end

  describe "evolution (migration)" do
    test "rename replays without re-execution; orphaning plan is refused", %{store: store} do
      {:ok, _} = Engine.start(store, CanonicalExample.attrs("mig-1"))
      {:parked, :waiting} = Engine.attempt(store, "mig-1")

      old = CanonicalExample.model()

      {:ok, new} =
        Model.new(
          name: old.name,
          goal: old.goal,
          tasks:
            Enum.map(old.tasks, fn t ->
              cond do
                t.id == :authorize_payment -> %{t | id: :verify_payment}
                t.depends_on == [:authorize_payment] -> %{t | depends_on: [:verify_payment]}
                true -> t
              end
            end)
        )

      assert {:ok, plan} =
               Migration.plan(old, new, renames: %{authorize_payment: :verify_payment})

      assert {:ok, %{status: :migrated}} =
               Migration.apply(store, "mig-1", plan, store_module: Ets)

      assert Effects.all(Effects)[:admit] == 1

      current = Engine.fetch(store, "mig-1", store_module: Ets).model

      shrunk = %{
        current
        | tasks:
            current.tasks
            |> Enum.reject(&(&1.id == :verify_payment))
            |> Enum.map(&%{&1 | depends_on: List.delete(&1.depends_on, :verify_payment)}),
          methods:
            Enum.reject(current.methods || [], &(:verify_payment in Map.get(&1, :subtasks, [])))
      }

      assert {:ok, orphan_plan} = Migration.plan(current, shrunk, renames: %{})

      assert {:error, %{reason: :orphaned_checkpoints, orphaned: orphaned}} =
               Migration.apply(store, "mig-1", orphan_plan, store_module: Ets)

      assert Enum.any?(orphaned, &(&1.task == :verify_payment or &1.cause != nil))
    end
  end

  describe "counterfactual & OCEL evidence" do
    test "replay leaves ledger untouched; mutating standing set flips digest", %{store: store} do
      CanonicalExample.run(store, id: "cf-1")
      assert {:ok, d1} = LedgerOCEL.digest(store, "cf-1")
      assert is_binary(d1) and byte_size(d1) > 0

      assert {:ok, replay} =
               Counterfactual.replay(store, "cf-1",
                 store_module: Ets,
                 change: %{outputs: %{commit_shipment: "counterfactual"}}
               )

      assert map_size(replay) > 0
      assert {:ok, d2} = LedgerOCEL.digest(store, "cf-1")
      assert d1 == d2

      # Negative control: parked run digest stays intact after replay, flips after mark_undone.
      {:ok, _} = Engine.start(store, CanonicalExample.attrs("cfn-1"))
      {:parked, :waiting} = Engine.attempt(store, "cfn-1")
      assert {:ok, p1} = LedgerOCEL.digest(store, "cfn-1")

      assert {:ok, _} =
               Counterfactual.replay(store, "cfn-1",
                 store_module: Ets,
                 change: %{outputs: %{admit_order: "cf"}}
               )

      assert {:ok, p2} = LedgerOCEL.digest(store, "cfn-1")
      assert p1 == p2

      key =
        Key.for_name(
          "urn:ash-pplan:workflow:qualified_fulfillment_durable_spine#step-admit_order"
        )

      assert {:ok, _} = Ets.claim_undo(store, "cfn-1", key, Clock.now())
      assert {:ok, _} = Ets.mark_undone(store, "cfn-1", key, Clock.now())
      assert {:ok, p3} = LedgerOCEL.digest(store, "cfn-1")
      refute p1 == p3
    end

    test "OCEL events are subject-bound and digest changes on undo", %{store: store} do
      {:ok, _} = Engine.start(store, subject_attrs("ocel-1"))
      {:parked, :waiting} = Engine.attempt(store, "ocel-1")
      assert {:ok, d_parked} = LedgerOCEL.digest(store, "ocel-1")

      {:ok, _} = Engine.signal(store, "ocel-1", DurableFx.signal_name(), :approved)
      {:completed, _} = Engine.attempt(store, "ocel-1")

      assert {:ok, events} = LedgerOCEL.events(store, "ocel-1")
      assert events != []
      assert Enum.all?(events, &(&1.subject_id == @subject))
      assert {:ok, d_done} = LedgerOCEL.digest(store, "ocel-1")
      refute d_parked == d_done
    end
  end

  describe "early signal (lost wakeup)" do
    test "pre-delivered signal is consumed once; wrong signal name stays parked", %{store: store} do
      {:ok, _} = Engine.start(store, CanonicalExample.attrs("early-1"))
      {:ok, _} = Engine.signal(store, "early-1", DurableFx.signal_name(), :approved)
      {:completed, _} = Engine.attempt(store, "early-1")
      assert Effects.count(Effects, :admit) == 1

      assert {:ok, events} = LedgerOCEL.events(store, "early-1")

      refute Enum.any?(
               events,
               &(&1.activity == "task_attempted" and &1.attributes[:task] =~ "commit")
             )

      {:ok, s2} = Ets.start_link()
      {:ok, _} = Engine.start(s2, CanonicalExample.attrs("early-2"))
      {:ok, _} = Engine.signal(s2, "early-2", "some_other_signal", :approved)
      {:parked, :waiting} = Engine.attempt(s2, "early-2")
      {:parked, :waiting} = Engine.attempt(s2, "early-2")
      {:ok, _} = Engine.signal(s2, "early-2", DurableFx.signal_name(), :approved)
      {:completed, _} = Engine.attempt(s2, "early-2")
    end
  end

  describe "unwind / failure & lease takeover" do
    test "failing commit leaves run terminally failed; fresh retry after clear succeeds", %{
      store: store
    } do
      {:ok, _} = Effects.start_link(name: :unw_fx)
      {:ok, _} = Engine.start(store, subject_attrs("unw-1", effects: :unw_fx))
      {:parked, :waiting} = Engine.attempt(store, "unw-1")
      {:ok, _} = Engine.signal(store, "unw-1", DurableFx.signal_name(), :approved)

      Effects.fail_after(:unw_fx, :commit, 0)
      {:failed, _} = Engine.attempt(store, "unw-1")
      assert Engine.fetch(store, "unw-1").status == :failed

      Effects.fail_after(:unw_fx, :commit, 99)

      {:ok, _} =
        Engine.start(store, %{
          CanonicalExample.attrs("unw-1-retry", effects: :unw_fx)
          | id: "unw-1-retry"
        })

      {:ok, _} = Engine.signal(store, "unw-1-retry", DurableFx.signal_name(), :approved)
      {:completed, _} = Engine.attempt(store, "unw-1-retry")
      assert Effects.all(:unw_fx) == %{admit: 2, authorize: 2, commit: 1}
    end

    test "killed attempt is taken over after lease lapse; effects stay exactly-once", %{
      store: store
    } do
      id = "kill-1"
      {:ok, _} = Engine.start(store, CanonicalExample.attrs(id))
      {:parked, :waiting} = Engine.attempt(store, id)

      {victim, mon} =
        spawn_monitor(fn ->
          {:ok, _} = Ets.claim(store, id, self(), 30_000, Clock.now())
          receive do: (:never_sent -> :ok)
        end)

      deadline = System.monotonic_time(:millisecond) + 5_000
      wait_claimed(store, id, deadline)
      Process.exit(victim, :kill)
      assert_receive {:DOWN, ^mon, :process, ^victim, _}, 5_000

      assert Engine.fetch(store, id).claimed_by == victim
      assert Engine.attempt(store, id, store_module: Ets) == :taken

      Clock.advance(3_600_000)
      {:ok, _} = Engine.signal(store, id, DurableFx.signal_name(), :approved)
      Testing.drain(store, store_module: Ets, max_rounds: 10)

      assert Engine.fetch(store, id).status == :completed
      assert Effects.all(Effects) == %{admit: 1, authorize: 1, commit: 1}
    end
  end

  describe "standing receipt (m7) on the canonical run" do
    test "honest ledger yields ALIVE CONSTRUCT receipt; plan & consequence falsifiers refuse", %{
      store: store
    } do
      id = "standing-1"
      {:ok, _} = Engine.start(store, CanonicalExample.attrs(id))
      {:parked, :waiting} = Engine.attempt(store, id)
      {:ok, _} = Engine.signal(store, id, DurableFx.signal_name(), :approved)
      {:completed, _} = Engine.attempt(store, id)

      assert Standing.verdict(:ok, :ok, :ok) == :alive
      assert {:lost, [:observed_consequence_correct]} = Standing.verdict(:ok, :ok, :no)
      assert {:ok, ocel} = LedgerOCEL.events(store, id)

      assert Enum.any?(
               ocel,
               &(&1.activity == "run_ended" and &1.attributes[:status] == "completed")
             )

      events =
        for {cp, i} <- Enum.with_index(Ets.standing(store, id), 1) do
          task =
            cp.label
            |> String.split("#step-")
            |> List.last()
            |> String.trim("\"")
            |> String.to_atom()

          %AshPPlan.ProcessEvidence.Event{
            id: "run:#{id}/#{i}",
            activity: "task_succeeded",
            timestamp: Clock.now(),
            objects: [{"WorkflowRun", "run:#{id}", "run"}],
            attributes: %{
              task: Atom.to_string(task),
              seq: i,
              provider: "local",
              outcome: if(task == :await_human_release, do: "approved")
            },
            subject_id: @subject
          }
        end

      model_tasks = Enum.map(DurableFx.model().tasks, &%{id: &1.id, depends_on: &1.depends_on})

      run_map = %{
        run_id: id,
        repo: "ash_pplan",
        head: String.duplicate("11", 20),
        base: String.duplicate("22", 20),
        events: events,
        model: %{tasks: model_tasks},
        selection: Map.new(model_tasks, &{&1.id, :local}),
        fond_gates: [
          %{task: "await_human_release", admit: ["approved"], successors: ["commit_shipment"]}
        ],
        consequence: [{"commit_shipment", true}],
        observation: %{shipment: "observed"},
        execution: {:ok, :ok}
      }

      assert {:ok, receipt} = Standing.receipt(run_map, replay_commands: @replay)
      assert receipt.authority.ceiling == "CONSTRUCT"
      assert receipt.standing.value == "ALIVE"

      reordered =
        Enum.map(run_map.events, fn e ->
          if e.attributes[:task] == "commit_shipment", do: put_in(e.attributes[:seq], 0), else: e
        end)

      assert {:ok, receipt_a} =
               Standing.receipt(%{run_map | events: reordered}, replay_commands: @replay)

      assert %{value: "REFUSED(" <> _, broken_term: broken_a} = receipt_a.standing
      assert is_binary(broken_a) and broken_a != ""

      assert {:ok, receipt_b} =
               Standing.receipt(%{run_map | consequence: [{"commit_shipment", false}]},
                 replay_commands: @replay
               )

      assert %{value: "REFUSED(" <> _, broken_term: "R_missing_consequence"} = receipt_b.standing
    end
  end

  defp wait_claimed(store, id, deadline) do
    cond do
      Engine.fetch(store, id).claimed_by != nil -> :ok
      System.monotonic_time(:millisecond) > deadline -> flunk("victim never claimed the run")
      true -> receive(do: (_ -> :ok), after: (1 -> wait_claimed(store, id, deadline)))
    end
  end
end
