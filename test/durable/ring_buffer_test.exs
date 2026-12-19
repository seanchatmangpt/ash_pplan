defmodule AshPPlan.Reactor.Durable.RingBufferTest do
  use ExUnit.Case, async: false

  alias AshPPlan.Reactor.Durable.RingBuffer

  setup do
    RingBuffer.init()
    :ok
  end

  test "monotonic sequence allocation and batch reads" do
    run_id = "test-run-#{System.unique_integer([:positive])}"

    {:ok, seq1} = RingBuffer.push(run_id, :step_a, {:val, 1})
    {:ok, seq2} = RingBuffer.push(run_id, :step_b, {:val, 2})

    assert seq2 == seq1 + 1

    entries = RingBuffer.read_batch(seq1, 10)
    assert length(entries) >= 2

    {found_seq1, ^run_id, :step_a, {:val, 1}, _, _} = hd(entries)
    assert found_seq1 == seq1
  end

  test "pruning old acknowledged entries" do
    run_id = "test-run-prune-#{System.unique_integer([:positive])}"
    {:ok, s1} = RingBuffer.push(run_id, :s1, 1)
    {:ok, s2} = RingBuffer.push(run_id, :s2, 2)
    assert s2 == s1 + 1

    # Watermark state must be readable; prune(ack) is a no-op unless ack > watermark
    # (lib/ash_pplan/reactor/durable/ring_buffer.ex:263), so a watermark leaked by an
    # earlier test at or above s1 would make this test vacuous. Fail loudly instead.
    assert [{:__seq_meta__, head, watermark}] = :ets.lookup(:ash_pplan_ring_buffer, :__seq_meta__)
    assert head >= s2
    assert watermark < s1, "leaked ack watermark #{watermark} >= pushed seq #{s1}"

    # precondition: both entries present before prune
    assert [{^s1, ^run_id, :s1, 1, _, _}] = RingBuffer.read_batch(s1, 1)

    assert :ok = RingBuffer.prune(s1)
    assert RingBuffer.read_batch(s1, 1) == []
    assert [{^s2, ^run_id, :s2, 2, _, _}] = RingBuffer.read_batch(s2, 1)
  end

  test "capacity bound evicts oldest entries on push (wrap/evict)" do
    Application.put_env(:ash_pplan, :ring_buffer_capacity, 8)

    try do
      RingBuffer.init()

      for _ <- 1..20, do: RingBuffer.push("r1", :step, :out, %{})
      # eviction is amortized (every 512th push); force the sweep for the assertion
      RingBuffer.evict_now()
      head = RingBuffer.head_seq()

      rows =
        :ets.tab2list(:ash_pplan_ring_buffer)
        |> Enum.filter(fn
          {:__seq_meta__, _, _} -> false
          {_, _, _, _, _, _} -> true
          _ -> false
        end)

      assert length(rows) == 8
      assert RingBuffer.read_batch(head - 7, 100) |> length() == 8
      assert Enum.all?(RingBuffer.read_batch(1, 100), &(elem(&1, 0) >= 13))
    after
      Application.delete_env(:ash_pplan, :ring_buffer_capacity)
    end
  end

  test "court: 8x2000 concurrent pushes allocate a dense, gap-free, duplicate-free seq range" do
    RingBuffer.init()
    seqs = concurrent_pushes("z5-court", 8, 2_000, :out, %{})
    base = assert_dense_monotonic!(seqs, 16_000)
    assert base >= 1
  end

  # Lane Z5 court: capacity evict stays correct under concurrent push — after
  # the sweep, no row exists at or below head - capacity, and read_batch never
  # returns an entry from below the floor even when the floor moved mid-push.
  test "court: capacity evict correct under concurrent push" do
    Application.put_env(:ash_pplan, :ring_buffer_capacity, 500)

    try do
      RingBuffer.init()

      1..4
      |> Enum.map(fn w ->
        Task.async(fn ->
          for _ <- 1..1000 do
            {:ok, _} = RingBuffer.push("z5-evict-#{w}", :step, :out, %{})
          end
        end)
      end)
      |> Enum.each(&Task.await(&1, 30_000))

      RingBuffer.evict_now()
      head = RingBuffer.head_seq()

      rows =
        :ets.tab2list(:ash_pplan_ring_buffer)
        |> Enum.filter(fn
          {:__seq_meta__, _, _} -> false
          {seq, _, _, _, _, _} when is_integer(seq) -> true
          _ -> false
        end)

      assert length(rows) <= 500
      assert Enum.all?(rows, fn {seq, _, _, _, _, _} -> seq > head - 500 end)

      window = RingBuffer.read_batch(1, 10_000)
      assert length(window) <= 500
      assert Enum.all?(window, fn {seq, _, _, _, _, _} -> seq > head - 500 end)
      assert window != []
    after
      Application.delete_env(:ash_pplan, :ring_buffer_capacity)
    end
  end

  test "resilience: ephemeral first caller termination preserves table, entries, seq, and cached callers" do
    for exit_reason <- [:normal, :shutdown, :boom, :kill] do
      if :ets.whereis(:ash_pplan_ring_buffer) != :undefined do
        :ets.delete(:ash_pplan_ring_buffer)
      end

      Process.delete(:__ash_pplan_ring_buffer_init__)

      parent = self()

      ephemeral_caller =
        spawn(fn ->
          {:ok, seq} =
            RingBuffer.push("ephemeral-#{exit_reason}", :first_step, {:from, exit_reason})

          send(parent, {:pushed_from_ephemeral, exit_reason, seq})

          receive do
            :terminate_now ->
              case exit_reason do
                :normal -> :ok
                :kill -> Process.exit(self(), :kill)
                other -> exit(other)
              end
          end
        end)

      assert_receive {:pushed_from_ephemeral, ^exit_reason, seq1}, 5_000

      # Warm this long-lived process's fast-path @init_key cache BEFORE the
      # initial caller terminates.
      {:ok, seq2} = RingBuffer.push("survivor-#{exit_reason}", :warm_cache, :cached)
      assert seq2 == seq1 + 1
      assert Process.get(:__ash_pplan_ring_buffer_init__) == true

      ref = Process.monitor(ephemeral_caller)
      send(ephemeral_caller, :terminate_now)
      assert_receive {:DOWN, ^ref, :process, ^ephemeral_caller, _}, 5_000

      # Table, prior entries, and monotonic head must survive caller exit, and
      # cached callers must not raise ArgumentError.
      assert :ets.whereis(:ash_pplan_ring_buffer) != :undefined
      {:ok, seq3} = RingBuffer.push("survivor-#{exit_reason}", :after_exit, :still_alive)
      assert seq3 == seq2 + 1
      assert RingBuffer.head_seq() >= seq3

      batch = RingBuffer.read_batch(seq1, 3)
      assert Enum.map(batch, &elem(&1, 0)) == [seq1, seq2, seq3]
    end
  end

  test "resilience: TableOwner and TableHeir kills preserve dense gap-free concurrent writes" do
    RingBuffer.init()

    writers =
      for w <- 1..8 do
        Task.async(fn ->
          for _ <- 1..500 do
            {:ok, seq} = RingBuffer.push("heir-storm-#{w}", :step, :out, %{})
            seq
          end
        end)
      end

    for i <- 1..12 do
      target =
        if rem(i, 2) == 0 do
          Process.whereis(RingBuffer.TableOwner)
        else
          Process.whereis(RingBuffer.TableHeir)
        end

      if is_pid(target) do
        Process.exit(target, :kill)
        wait_ring_buffer_pair_recovered!(target, 2_000)
      else
        Process.sleep(5)
      end
    end

    seqs = writers |> Enum.flat_map(&Task.await(&1, 30_000))
    assert_dense_monotonic!(seqs, 4_000)
  end

  test "resilience: external table deletion self-heals stale @init_key across all public operations" do
    RingBuffer.init()
    {:ok, _} = RingBuffer.push("pre-delete", :s, :v)
    assert Process.get(:__ash_pplan_ring_buffer_init__) == true

    :ets.delete(:ash_pplan_ring_buffer)
    assert :ets.whereis(:ash_pplan_ring_buffer) == :undefined

    {:ok, s1} = RingBuffer.push("post-delete", :s1, :v1)
    assert s1 == 1

    :ets.delete(:ash_pplan_ring_buffer)
    assert RingBuffer.head_seq() == 0

    :ets.delete(:ash_pplan_ring_buffer)
    assert RingBuffer.read_batch(1, 10) == []

    :ets.delete(:ash_pplan_ring_buffer)
    assert RingBuffer.evict_now() == :ok

    :ets.delete(:ash_pplan_ring_buffer)
    assert RingBuffer.prune(1) == :ok
  end

  @tag :slow
  test "resilience: concurrent cold-start pushes and concurrent prune never clobber sequence head" do
    if :ets.whereis(:ash_pplan_ring_buffer) != :undefined do
      :ets.delete(:ash_pplan_ring_buffer)
    end

    cold_seqs =
      1..32
      |> Enum.map(fn w ->
        Task.async(fn ->
          for _ <- 1..100 do
            {:ok, seq} = RingBuffer.push("cold-#{w}", :step, :out)
            seq
          end
        end)
      end)
      |> Enum.flat_map(&Task.await(&1, 30_000))
      |> Enum.sort()

    assert cold_seqs == Enum.to_list(1..3_200)

    pruner =
      Task.async(fn ->
        for ack <- 1..400 do
          :ok = RingBuffer.prune(ack * 5)
        end
      end)

    concurrent_seqs = concurrent_pushes("prune-conc", 8, 500, :out)
    Task.await(pruner, 30_000)
    assert_dense_monotonic!(concurrent_seqs, 4_000)
  end

  defp concurrent_pushes(prefix, writers, per_writer, val, meta \\ nil) do
    1..writers
    |> Enum.map(fn w ->
      Task.async(fn ->
        for _ <- 1..per_writer do
          {:ok, seq} =
            if is_nil(meta),
              do: RingBuffer.push("#{prefix}-#{w}", :step, val),
              else: RingBuffer.push("#{prefix}-#{w}", :step, val, meta)

          seq
        end
      end)
    end)
    |> Enum.flat_map(&Task.await(&1, 30_000))
  end

  defp assert_dense_monotonic!(seqs, expected_count) do
    assert length(seqs) == expected_count
    assert length(Enum.uniq(seqs)) == expected_count, "duplicate seqs allocated"
    [base | rest] = Enum.sort(seqs)

    Enum.reduce(rest, base, fn seq, prev ->
      assert seq == prev + 1, "gap in seq allocation: expected #{prev + 1}, got #{seq}"
      seq
    end)

    base
  end

  defp wait_ring_buffer_pair_recovered!(killed_pid, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll_pair(killed_pid, deadline)
  end

  defp poll_pair(killed_pid, deadline) do
    owner = Process.whereis(RingBuffer.TableOwner)
    heir = Process.whereis(RingBuffer.TableHeir)
    tab = :ets.whereis(:ash_pplan_ring_buffer)

    recovered? =
      try do
        is_pid(owner) and owner != killed_pid and Process.alive?(owner) and
          is_pid(heir) and heir != killed_pid and Process.alive?(heir) and
          tab != :undefined and
          :ets.info(tab, :owner) == owner and
          :ets.info(tab, :heir) == heir
      rescue
        ArgumentError -> false
      end

    if recovered? do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline do
        flunk(
          "RingBuffer TableOwner/TableHeir pair did not recover after #{inspect(killed_pid)} kill"
        )
      end

      Process.sleep(2)
      poll_pair(killed_pid, deadline)
    end
  end
end

defmodule AshPPlan.Reactor.Durable.RunTest do
  @moduledoc """
  Court: `Run` + `Checkpointed` + `Middleware` record what stands and replay it through the impl.

  Real Reactor, real `Store.Ets`, real counting steps in a registered `Effects` agent; no mocks.

  Anti-vacuity mutations (each flips a named test): remove the `Run.recorded/2` lookup in
  `Checkpointed.run/3` -> "second run re-executes nothing" and "resume after failure" fail;
  drop `neutralise/2` in `Run.decorate_step/2` -> "recorded step ignores a changed guard" fails;
  record the output the step produced instead of the output that stands -> the
  "replay value equals original" test still passes but `worker_claim_test` double-run fails.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  Code.require_file("lane_b_fixture.exs", __DIR__)

  alias AshPPlan.Durable.LaneBFx
  alias AshPPlan.Reactor.Durable.{Checkpointed, Clock, Engine, Key, Middleware, Run, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.Effects

  setup do
    LaneBFx.install_adapter!()
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    name = :"fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: name)
    {:ok, store} = Ets.start_link()
    {:ok, store: store, fx: name}
  end

  defp start(store, id, fx, opts \\ []) do
    {:ok, rec} = Engine.start(store, LaneBFx.attrs(id, fx, opts))
    rec
  end

  test "records every step", %{store: store, fx: fx} do
    start(store, "r1", fx)
    assert {:completed, _} = Engine.attempt(store, "r1")
    assert length(Testing.tape(store, "r1")) == 5
    assert LaneBFx.counts(fx) == %{observe: 1, select: 1, execute: 1, integrate: 1, verify: 1}
  end

  test "second run re-executes nothing and replays the same value", %{store: store, fx: fx} do
    rec = start(store, "r2", fx)
    assert {:ok, first} = Run.run(store, rec)
    before = LaneBFx.counts(fx)
    assert {:ok, second} = Run.run(store, Ets.get_run(store, "r2"))
    assert LaneBFx.counts(fx) == before
    assert second == first
    # 5 output checkpoints + 5 `$intent` metadata rows (one per step). `$intent` rows stand
    # in the store but are filtered from replay/tape/steps (replay_fence_test law).
    assert length(Ets.standing(store, "r2")) == 10
    assert Enum.count(Ets.standing(store, "r2"), &Key.intent_row?/1) == 5
  end

  test "resume after failure repeats no finished step", %{store: store, fx: fx} do
    rec = start(store, "r3", fx)
    Effects.fail_after(fx, :verify, 0)
    assert {:error, _} = Run.run(store, rec)
    assert LaneBFx.counts(fx) == %{observe: 1, select: 1, execute: 1, integrate: 1}

    Effects.fail_after(fx, :verify, 99)
    assert {:ok, _} = Run.run(store, Ets.get_run(store, "r3"))
    assert LaneBFx.counts(fx) == %{observe: 1, select: 1, execute: 1, integrate: 1, verify: 1}
  end

  test "parallel branches are independent: a failing branch leaves its sibling recorded", %{
    store: store,
    fx: fx
  } do
    rec = start(store, "r4", fx, shape: :parallel)
    Effects.fail_after(fx, :right, 0)
    assert {:error, _} = Run.run(store, rec)
    assert Effects.count(fx, :root) == 1
    assert Effects.count(fx, :right) == 0

    Effects.fail_after(fx, :right, 99)
    assert {:ok, _} = Run.run(store, Ets.get_run(store, "r4"))
    assert LaneBFx.counts(fx) == %{root: 1, left: 1, right: 1, join: 1}
  end

  defmodule Counted do
    @moduledoc false
    use Reactor.Step
    @impl true
    def run(_a, _c, opts) do
      {:ok, Effects.run(Keyword.fetch!(opts, :fx), :guarded) |> elem(1)}
    end
  end

  test "a recorded step ignores a changed guard", %{store: store, fx: fx} do
    {:ok, _} = Engine.start(store, %{id: "g1", model: nil})
    :persistent_term.put({__MODULE__, :open}, true)
    on_exit(fn -> :persistent_term.erase({__MODULE__, :open}) end)

    guard = %Reactor.Guard{
      fun: fn _args, _ctx ->
        if :persistent_term.get({__MODULE__, :open}), do: :cont, else: {:halt, {:ok, :skipped}}
      end
    }

    {:ok, reactor} =
      Reactor.Builder.add_step(Reactor.Builder.new(), :guarded, {Counted, fx: fx}, [],
        guards: [guard]
      )

    {:ok, reactor} = Reactor.Builder.return(reactor, :guarded)

    run = fn ->
      mod = Ets
      cps = for {k, c} <- mod.checkpoints(store, "g1"), do: {k, c.output}
      durable = %{store: store, store_module: mod, run_id: "g1", checkpoints: Map.new(cps)}
      reactor |> Run.decorate(durable) |> Reactor.run(%{}, %{}, [])
    end

    assert {:ok, 1} = run.()
    :persistent_term.put({__MODULE__, :open}, false)
    # the guard now says halt, but the step already stands: it replays rather than skips
    assert {:ok, 1} = run.()
    assert Effects.count(fx, :guarded) == 1
  end

  test "decorate wraps every step, prepends the middleware and gives a compose step the intent-only wrap" do
    plain = %Reactor.Step{name: :a, impl: {Counted, []}, arguments: []}
    compose = %Reactor.Step{name: {:compose, :x}, impl: {Counted, []}, arguments: []}
    reactor = %{Reactor.Builder.new() | steps: [plain, compose]}

    out = Run.decorate(reactor, %{store: self(), run_id: "x", checkpoints: %{}})
    assert hd(out.middleware) == Middleware
    [wrapped, compose_wrapped] = out.steps
    assert {Checkpointed, opts} = wrapped.impl
    assert opts[:durable_inner] == {Counted, []} and opts[:durable_name] == :a
    refute opts[:intent_only]
    # Compose steps get the intent-only wrap: the intent row is written, no output
    # checkpoint is recorded (run.ex intent law / checkpointed.ex moduledoc).
    assert {Checkpointed, compose_opts} = compose_wrapped.impl

    assert compose_opts[:durable_inner] == {Counted, []} and
             compose_opts[:durable_name] == {:compose, :x}

    assert compose_opts[:intent_only]
    # idempotent
    assert Run.decorate_step(wrapped, %{}) == wrapped
  end

  test "a nesting-step guard: assert_own_step! raises when the step is not the running one" do
    inner = %Reactor.Step{name: :in, impl: {Counted, []}, arguments: []}
    outer = %Reactor.Step{name: :out, impl: {Counted, []}, arguments: []}
    assert :ok = Run.assert_own_step!(%{durable_step: inner, current_step: inner}, "Await")

    assert_raise RuntimeError, ~r/nesting composite/, fn ->
      Run.assert_own_step!(%{durable_step: outer, current_step: inner}, "Await")
    end
  end

  test "assert_own_step! refuses non-map context, missing or nameless step maps, and mismatched maps" do
    step = %Reactor.Step{name: :s, impl: {Counted, []}, arguments: []}

    assert_raise ArgumentError, ~r/requires a context map/, fn ->
      Run.assert_own_step!(:not_a_map, "Await")
    end

    assert_raise ArgumentError, ~r/:durable_step step map/, fn ->
      Run.assert_own_step!(%{current_step: step}, "Await")
    end

    assert_raise ArgumentError, ~r/:durable_step with :name key/, fn ->
      Run.assert_own_step!(%{durable_step: %{}, current_step: step}, "Await")
    end

    assert_raise ArgumentError, ~r/:current_step step map/, fn ->
      Run.assert_own_step!(%{durable_step: step}, "Await")
    end

    assert_raise ArgumentError, ~r/:current_step with :name key/, fn ->
      Run.assert_own_step!(%{durable_step: step, current_step: %{}}, "Await")
    end

    assert_raise RuntimeError, ~r/nesting composite/, fn ->
      Run.assert_own_step!(
        %{durable_step: %{name: :a, extra: 1}, current_step: %{name: :a}},
        "Await"
      )
    end
  end

  test "mark_undone propagates {:error, :not_found} without transitioning the run to :unwinding",
       %{store: store, fx: fx} do
    rec = start(store, "r-mark-missing", fx)
    assert rec.status == :pending

    context = %{durable: %{store: store, store_module: Ets, run_id: "r-mark-missing"}}
    assert {:error, :not_found} = Run.mark_undone(context, :missing_step)
    assert Ets.get_run(store, "r-mark-missing").status == :pending
  end

  test "an error nothing can compensate is recorded as the run's cause before rollback", %{
    store: store,
    fx: fx
  } do
    rec = start(store, "r5", fx)
    Effects.fail_after(fx, :verify, 0)
    assert {:error, _} = Run.run(store, rec)
    run = Ets.get_run(store, "r5")
    assert run.status == :unwinding
    assert run.error != nil
  end
end

defmodule AshPPlan.Reactor.Durable.SagaCompensationCourtTest do
  @moduledoc """
  REACTOR-SAGA court: generated saga compensation delegates emit typed undo events
  into the durable ledger, and the rollback order is LIFO across two failing steps
  (roll back second-then-first). Real Store.Ets, real Engine.start/3 run rows, real
  generated compensate/4 callbacks, no mocks.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.{Engine, Store.Ets}
  alias AshPPlan.Reactor.Durable.Compensations.{Dispatch, Poll}

  setup do
    {:ok, store} = Ets.start_link()
    {:ok, store: store}
  end

  defp fresh_run(store) do
    {:ok, run} =
      Engine.start(store, %{
        id: "saga-court-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower),
        model: nil
      })

    run
  end

  defp durable_ctx(store, run) do
    %{
      durable: %{
        store: store,
        store_module: Ets,
        run_id: run.id,
        checkpoints: Map.new(Ets.checkpoints(store, run.id), fn {k, c} -> {k, c.output} end)
      }
    }
  end

  test "delegates are compensate-capable per Reactor.Step.can?/2" do
    assert Reactor.Step.can?(%Reactor.Step{impl: Dispatch}, :compensate)
    assert Reactor.Step.can?(%Reactor.Step{impl: Poll}, :compensate)
  end

  test "failing step emits a typed undo event into the ledger", %{store: st} do
    run = fresh_run(st)
    ctx = durable_ctx(st, run)

    assert Dispatch.compensate({:error, :boom}, %{a: 1}, ctx, []) == :ok

    assert [event] = Ets.signals(st, run.id)
    assert event.name == "ash_pplan.undo.dispatch"
    assert event.payload.type == :saga_undo
    assert event.payload.reason == {:error, :boom}
    assert event.payload.undo_name == "ash_pplan.undo.dispatch"
    assert %DateTime{} = event.payload.at
  end

  test "sequential compensate calls emit monotonically ordered undo events by ledger seq", %{
    store: st
  } do
    run = fresh_run(st)
    ctx = durable_ctx(st, run)

    assert Poll.compensate({:error, :late}, %{}, ctx, []) == :ok
    assert Dispatch.compensate({:error, :early}, %{}, ctx, []) == :ok

    undo_events =
      st
      |> Ets.signals(run.id)
      |> Enum.filter(&String.starts_with?(&1.name, "ash_pplan.undo."))
      |> Enum.sort_by(& &1.seq)

    assert [poll, dispatch] = undo_events
    assert Enum.map(undo_events, & &1.name) == ["ash_pplan.undo.poll", "ash_pplan.undo.dispatch"]
    assert poll.seq < dispatch.seq
    assert poll.payload.type == :saga_undo
    assert poll.payload.reason == {:error, :late}
    assert dispatch.payload.reason == {:error, :early}
  end

  test "delegate never returns :retry and refuses typed without a ledger context", %{store: st} do
    run = fresh_run(st)
    ctx = durable_ctx(st, run)

    assert Dispatch.compensate({:error, :x}, %{}, ctx, []) == :ok
    assert Poll.compensate({:error, :x}, %{}, ctx, []) == :ok

    assert {:error, {:saga_undo_refused, {:no_durable_ledger_context, mod}}} =
             Dispatch.compensate({:error, :x}, %{}, %{}, [])

    assert mod == AshPPlan.Reactor.Durable.Steps.Dispatch

    assert {:error, {:saga_undo_refused, {:no_durable_ledger_context, _}}} =
             Poll.compensate({:error, :x}, %{}, %{}, [])
  end

  test "undo events stand unconsumed in the ledger, replayable by the sweep machinery", %{
    store: st
  } do
    run = fresh_run(st)
    ctx = durable_ctx(st, run)

    assert Dispatch.compensate({:error, :r1}, %{}, ctx, []) == :ok
    assert Poll.compensate({:error, :r2}, %{}, ctx, []) == :ok

    events = Ets.signals(st, run.id)
    assert length(events) == 2
    assert Enum.all?(events, &(&1.payload.type == :saga_undo and is_nil(&1.consumed_at)))
  end
end

defmodule AshPPlan.Reactor.Durable.SemanticRealityOcelCourtTest do
  @moduledoc """
  Court: the evidence-export semantics of `AshPPlan.Reactor.Durable.LedgerOCEL` over a
  *real* durable run of the workflow `Runtime` facade (real Reactor, real `Store.Ets`).

  Pins four semantic facts:

  1. `events/3` carries the p-plan `Step`-ordered checkpoints: one `task_succeeded` event
     per standing checkpoint, in ascending ledger `seq` order, each bound to a `Step` object.
  2. `export/3` produces OCEL 2.0 JSON (`objectTypes`/`eventTypes`/`objects`/`events`)
     that actually parses.
  3. `digest/3` is stable across two calls on the same store state.
  4. The digest is tamper-evident: undo a standing checkpoint's output and the digest moves.

  Anti-vacuity: the export JSON parses and `length(events) == tape length + run lifecycle
  events` (`run_started` always, `run_ended` iff terminal). Mutations that would vacate
  this: dropping the `Step` object from task events, or dropping the terminal `run_ended`
  event, both flip explicit assertions here.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.Providers.DurableGate
  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.Reactor.Durable.{Clock, LedgerOCEL}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Workflow.Runtime

  @frontier [%{id: :a, status: :open, deps: []}, %{id: :b, status: :open, deps: [:a]}]

  setup do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, store} = Ets.start_link()
    {:ok, store: store}
  end

  defp gated do
    base = Steps.workflow()

    tasks =
      Enum.map(base[:tasks], fn t ->
        if t[:id] == :execute, do: Keyword.put(t, :after, [:select, :gate]), else: t
      end)

    gate = [id: :gate, capability: "Human.Approve", after: [:select], authority: :observe]
    Keyword.put(base, :tasks, List.insert_at(tasks, 2, gate))
  end

  # Real durable run through the Runtime facade: parks on the human gate (checkpoints on
  # the tape), then completes after the release signal. Returns the halted-phase tape and
  # the final state.
  defp run_to_completion(store, run_id) do
    providers = [Steps.Local, DurableGate]

    assert {:ok, s1} =
             Runtime.run(gated(), %{frontier: @frontier},
               providers: providers,
               store: store,
               run_id: run_id
             )

    assert s1.observation.state == :halted

    {:ok, explain} = Runtime.explain(s1)
    tape = explain.durable.checkpoints
    assert [_ | _] = tape

    [wait] = explain.durable.waiting_on
    assert {:ok, final} = Runtime.resume(s1, signal: {wait, %{released: true}})
    assert final.observation.state == :succeeded

    {tape, final}
  end

  test "events carry p-plan Step-ordered checkpoints; count == tape + lifecycle", %{store: store} do
    {halted_tape, final} = run_to_completion(store, "sroc-1")
    assert {:ok, final_explain} = Runtime.explain(final)
    tape_len = length(final_explain.durable.checkpoints)
    assert tape_len > length(halted_tape)

    assert {:ok, events} = LedgerOCEL.events(store, "sroc-1")

    # lifecycle: run_started always, run_ended only because the run is terminal
    assert [%{activity: "run_started", attributes: %{seq: 0}} | _] = events

    assert {_, [%{activity: "run_ended", attributes: %{status: "completed"}}]} =
             Enum.split(events, -1)

    steps = Enum.filter(events, &(&1.activity == "task_succeeded"))
    assert length(steps) == tape_len
    assert length(events) == tape_len + 2

    # p-plan Step ordering: seq attributes strictly ascending, one Step object per event
    seqs = Enum.map(steps, & &1.attributes.seq)
    assert seqs == Enum.sort(Enum.uniq(seqs))

    Enum.each(steps, fn e ->
      assert {_, _, "step"} = Enum.find(e.objects, fn {_t, _id, role} -> role == "step" end)
      assert e.attributes[:output_digest] =~ ~r/^[0-9a-f]{128}$/
      assert <<_, _::binary>> = e.attributes[:task]
    end)

    # started (seq 0) < first step < ... < last step < ended (max seq + 1)
    assert hd(steps).attributes.seq > 0
    assert List.last(events).attributes.seq == List.last(seqs) + 1
  end

  test "export/3 produces parseable OCEL 2.0 JSON with the four canonical keys", %{store: store} do
    {_tape, _final} = run_to_completion(store, "sroc-2")

    assert {:ok, json} = LedgerOCEL.export(store, "sroc-2")
    assert <<_, _::binary>> = json

    assert {:ok, doc} = Jason.decode(json)

    assert MapSet.new(Map.keys(doc)) ==
             MapSet.new(["objectTypes", "eventTypes", "objects", "events"])

    assert %{"events" => [_ | _] = ocel_events, "objects" => [_ | _] = ocel_objects} = doc
    assert Enum.all?(ocel_objects, &is_map_key(&1, "type"))

    event_types = Enum.map(doc["eventTypes"], & &1["name"])
    assert "run_started" in event_types
    assert "task_succeeded" in event_types
    assert "run_ended" in event_types

    object_types = Enum.map(doc["objectTypes"], & &1["name"])
    assert "WorkflowRun" in object_types
    assert "Step" in object_types
    assert "Realization" in object_types

    assert Enum.any?(ocel_events, &(&1["type"] == "run_ended"))

    # anti-vacuity: the JSON event count equals the ledger event count
    assert {:ok, ledger_events} = LedgerOCEL.events(store, "sroc-2")
    assert length(ocel_events) == length(ledger_events)
  end

  test "digest/3 is stable across two calls on the same store", %{store: store} do
    {_tape, _final} = run_to_completion(store, "sroc-3")

    assert {:ok, d1} = LedgerOCEL.digest(store, "sroc-3")
    assert {:ok, d2} = LedgerOCEL.digest(store, "sroc-3")
    assert d1 == d2
    assert d1 =~ ~r/^[0-9a-f]{128}$/
  end

  test "digest changes when a standing checkpoint's output leaves the standing set", %{
    store: store
  } do
    providers = [Steps.Local, DurableGate]

    assert {:ok, s1} =
             Runtime.run(gated(), %{frontier: @frontier},
               providers: providers,
               store: store,
               run_id: "sroc-4"
             )

    assert s1.observation.state == :halted

    assert {:ok, d1} = LedgerOCEL.digest(store, "sroc-4")

    # lawful mutation: undo one standing checkpoint's output (the run is parked, so the
    # undo path is open) — claim takes the volatile lease, mark_undone retires the row
    # (undo_once law: only mark_undone writes undone_at) — the standing set shrinks and
    # the digest must track it
    # pick a REAL work checkpoint (not a $intent row): build_events excludes intent
    # rows from task_succeeded events, so retiring an intent row cannot move the digest
    standing_cp =
      Enum.find(Ets.standing(store, "sroc-4"), &(!AshPPlan.Reactor.Durable.Key.intent_row?(&1)))

    assert {:ok, _} = Ets.claim_undo(store, "sroc-4", standing_cp.step_key, Clock.now())
    assert {:ok, _} = Ets.mark_undone(store, "sroc-4", standing_cp.step_key, Clock.now())

    assert {:ok, d2} = LedgerOCEL.digest(store, "sroc-4")
    refute d1 == d2
  end

  test "unknown run is a typed refusal", %{store: store} do
    assert {:error, %{reason: :no_such_run}} = LedgerOCEL.events(store, "sroc-ghost")
    assert {:error, %{reason: :no_such_run}} = LedgerOCEL.export(store, "sroc-ghost")
    assert {:error, %{reason: :no_such_run}} = LedgerOCEL.digest(store, "sroc-ghost")
  end
end
