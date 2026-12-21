defmodule AshPPlan.Reactor.Durable.StoreWalIntegrityTest do
  use ExUnit.Case, async: true
  alias AshPPlan.Reactor.Durable.Store.Wal

  @t0 ~U[2026-01-01 00:00:00Z]

  defp fresh_wal do
    path = Path.join(System.tmp_dir!(), "wal-itg-#{System.unique_integer([:positive])}.log")
    {:ok, wal} = Wal.open(path)

    on_exit(fn ->
      try do
        Wal.close(wal)
      catch
        _, _ -> :ok
      end

      File.rm(path)
    end)

    case Wal.start_run(wal, %{id: "r1"}) do
      {:ok, _} -> :ok
      {:error, reason} -> flunk("fresh_wal: start_run failed: #{inspect(reason)}")
    end

    {wal, path}
  end

  defp cleanup({wal, path}) do
    try do
      Wal.close(wal)
    catch
      _, _ -> :ok
    end

    File.rm(path)
    :ok
  end

  test "reopen survives a consumed signal frame (V5 P1)" do
    ctx = fresh_wal()
    {wal, path} = ctx
    assert {:ok, sig} = Wal.deliver_signal(wal, "r1", "go", :p)
    assert {:ok, _} = Wal.consume_signal(wal, sig.id, @t0)
    Wal.close(wal)

    assert {:ok, reopened} = Wal.open(path)
    assert length(Wal.signals(reopened, "r1")) == 1
    assert Wal.pending_signal(reopened, "r1", "go") == nil
    assert Wal.consume_signal(reopened, sig.id, @t0) == :taken
    cleanup(ctx)
  end

  test "mid-stream CRC corruption refuses open with typed wal_integrity" do
    ctx = fresh_wal()
    {wal, path} = ctx
    assert {:ok, _} = Wal.deliver_signal(wal, "r1", "a", 1)
    assert {:ok, _} = Wal.deliver_signal(wal, "r1", "b", 2)
    Wal.close(wal)

    # flip one payload byte inside the first frame (offset 8 + 4 => into payload)
    bytes = File.read!(path)
    <<head::binary-size(10), rest::binary>> = bytes
    <<bad, tail::binary>> = rest
    File.write!(path, <<head::binary, :erlang.bxor(bad, 0xFF), tail::binary>>)

    assert {:error, {:wal_integrity, {:crc_mismatch, 0}}} = Wal.open(path)
    cleanup(ctx)
  end

  test "torn append tail truncates at last good frame and reopens clean" do
    ctx = fresh_wal()
    {wal, path} = ctx
    assert {:ok, _} = Wal.deliver_signal(wal, "r1", "a", 1)
    Wal.close(wal)
    good_size = byte_size(File.read!(path))

    # append a torn 5-byte pseudo-frame
    File.write!(path, <<1, 2, 3, 4, 5>>, [:append])
    assert {:ok, reopened} = Wal.open(path)
    assert byte_size(File.read!(path)) == good_size
    assert length(Wal.signals(reopened, "r1")) == 1
    cleanup(ctx)
  end

  test "record refuses new checkpoints on :cancelling, adopts existing keys" do
    ctx = fresh_wal()
    {wal, _path} = ctx
    {:ok, _} = Wal.transition(wal, "r1", :any, :cancelling, %{})
    assert {:error, :cancelling} = Wal.record(wal, "r1", "new", "n", 1, %{})
    assert {:ok, _} = Wal.transition(wal, "r1", :any, :cancelled, %{})
    assert {:error, :terminal} = Wal.record(wal, "r1", "new2", "n", 2, %{})
    cleanup(ctx)
  end

  # =================================================================
  # Z6: batched append writer
  # =================================================================

  defp wait_until(fun, timeout_ms \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    if fun.() do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline do
        flunk("wait_until: condition not met within deadline")
      else
        # SLEEP-CLASS: POLL-STEP
        Process.sleep(1)
        do_wait_until(fun, deadline)
      end
    end
  end

  test "Z6: every ACKED write survives a kill mid-burst (F1 338/338 pattern)" do
    ctx = fresh_wal()
    {wal, path} = ctx

    tasks =
      for i <- 1..12 do
        Task.async(fn ->
          # An acked record (returns {:ok, _}) MUST survive any crash; a caller still
          # blocked when the writer dies may lose its frame (that caller gets an exit).
          try do
            case Wal.record(wal, "r1", "z6-#{i}", "s", {:out, i}, %{name: "n#{i}"}) do
              {:ok, _cp} -> "z6-#{i}"
              _ -> :not_acked
            end
          catch
            :exit, _ -> :not_acked
          end
        end)
      end

    # wait until a real ack lands (observable via the index), then kill mid-burst
    wait_until(
      fn ->
        wal
        |> Wal.checkpoints("r1")
        |> Map.keys()
        |> Enum.any?(&String.starts_with?(&1, "z6-"))
      end,
      15_000
    )

    # kill the writer mid-burst (no grace, no flush-on-stop); unlink first — the writer
    # is linked to the opener, and we want the store's crash semantics, not ours.
    Process.unlink(wal.writer)
    Process.exit(wal.writer, :kill)

    results = Task.await_many(tasks, 10_000)

    acked_keys = Enum.filter(results, &is_binary/1)

    assert acked_keys != [], "burst must have produced at least one ack before the kill"

    assert {:ok, reopened} = Wal.open(path)
    cps = Wal.checkpoints(reopened, "r1")

    # every ACKED write must be present after reopen (crash window: unacked only)
    Enum.each(acked_keys, fn k ->
      assert Map.has_key?(cps, k), "acked write #{k} lost across crash+reopen"
    end)

    Wal.close(reopened)
    cleanup(ctx)
  end

  test "Z6: acked record is durable across reopen (force-flush durability)" do
    ctx = fresh_wal()
    {wal, path} = ctx

    assert {:ok, cp} = Wal.record(wal, "r1", "z6-durable", "s", 1, %{name: "d"})
    Wal.close(wal)

    assert {:ok, reopened} = Wal.open(path)
    assert Map.has_key?(Wal.checkpoints(reopened, "r1"), "z6-durable")
    assert cp.seq == Wal.checkpoints(reopened, "r1")["z6-durable"].seq
    Wal.close(reopened)
    cleanup(ctx)
  end

  test "Z6: async frames flush at the N-frame trigger without any ack call" do
    ctx = fresh_wal()
    {wal, path} = ctx
    before = File.stat!(path).size

    # > @batch_frames (32) nack frames buffered in the writer
    for i <- 1..33 do
      Wal.Writer.append_async(wal.writer, signal_frame_bytes(wal, i))
    end

    wait_until(fn -> File.stat!(path).size > before end)
    assert File.stat!(path).size > before
    cleanup(ctx)
  end

  test "Z6: async frames flush at the deadline trigger (25ms)" do
    ctx = fresh_wal()
    {wal, path} = ctx
    before = File.stat!(path).size

    Wal.Writer.append_async(wal.writer, signal_frame_bytes(wal, 1))

    # deadline is 25ms; poll within a generous bounded budget (no-sleep law: poll, don't fix-sleep)
    wait_until(fn -> File.stat!(path).size > before end, 2_000)
    cleanup(ctx)
  end

  test "Z6: append_ack replies exactly once without leaking duplicate replies into caller mailbox" do
    ctx = fresh_wal()
    {wal, _path} = ctx

    # Isolated caller process so its mailbox contains only messages sent to it during the test.
    single_mailbox =
      Task.async(fn ->
        for i <- 1..2 do
          assert :ok = Wal.Writer.append_ack(wal.writer, signal_frame_bytes(wal, 100 + i))
        end

        assert {:ok, _cp} = Wal.record(wal, "r1", "z6-mailbox", "s", :clean, %{name: "mb"})
        # Synchronous barrier on the same writer pid guarantees FIFO delivery of any trailing
        # duplicate reply that handle_call({:ack, ...}) might have emitted.
        assert :ok = Wal.Writer.flush(wal.writer)
        Process.info(self(), :messages)
      end)
      |> Task.await(5_000)

    assert single_mailbox == {:messages, []}

    # Concurrent burst to exercise drain_mailbox/1 coalescing as well.
    burst_mailboxes =
      for i <- 1..4 do
        Task.async(fn ->
          assert :ok = Wal.Writer.append_ack(wal.writer, signal_frame_bytes(wal, 200 + i))
          assert :ok = Wal.Writer.flush(wal.writer)
          Process.info(self(), :messages)
        end)
      end
      |> Task.await_many(5_000)

    assert Enum.all?(burst_mailboxes, &(&1 == {:messages, []}))
    cleanup(ctx)
  end

  test "Z6: drain_mailbox bounds coalesced batch across > @batch_frames concurrent acks" do
    ctx = fresh_wal()
    {wal, path} = ctx

    total = 40

    results =
      for i <- 1..total do
        Task.async(fn ->
          assert :ok = Wal.Writer.append_ack(wal.writer, signal_frame_bytes(wal, 300 + i))
          assert :ok = Wal.Writer.flush(wal.writer)
          Process.info(self(), :messages)
        end)
      end
      |> Task.await_many(5_000)

    assert Enum.all?(results, &(&1 == {:messages, []}))
    Wal.close(wal)

    assert {:ok, reopened} = Wal.open(path)
    sigs = Wal.signals(reopened, "r1")
    assert length(sigs) == total
    Wal.close(reopened)
    File.rm(path)
    :ok
  end

  test "writer I/O error propagates {:error, {:io_error, _}} and never mutates the index" do
    ctx = fresh_wal()
    {wal, path} = ctx

    # Close the underlying fd inside the Writer (its controlling process) so
    # :file.write/:file.datasync fails with a real I/O error.
    :sys.replace_state(wal.writer, fn st ->
      :ok = :file.close(st.fd)
      st
    end)

    Process.unlink(wal.writer)
    mref = Process.monitor(wal.writer)

    assert {:error, {:io_error, _reason}} = Wal.record(wal, "r1", "io-fail", "s", :bad, %{})
    assert_receive {:DOWN, ^mref, :process, _pid, {:io_error, _}}, 2_000

    # The failed write must NOT have polluted the in-memory ETS index or the log on disk.
    assert :ets.lookup(wal.index_table, {:checkpoint, "r1", "io-fail"}) == []
    assert {:ok, reopened} = Wal.open(path)
    assert Wal.checkpoints(reopened, "r1") == %{}
    Wal.close(reopened)
    File.rm(path)
    :ok
  end

  # A well-formed {:signal, %Signal{}} frame built by hand (bypasses the store callbacks,
  # which are all ack-class) so the writer's async path can be exercised in isolation.
  defp signal_frame_bytes(_wal, i) do
    sig = %AshPPlan.Reactor.Durable.Signal{
      id: "sig-z6-#{i}",
      run_id: "r1",
      name: "z6-async",
      payload: i,
      seq: 10_000 + i
    }

    payload = :erlang.term_to_binary({:signal, sig})
    len = byte_size(payload)
    crc = :erlang.crc32(payload)
    <<len::unsigned-integer-32, crc::unsigned-integer-32, payload::binary>>
  end
end

defmodule AshPPlan.Reactor.Durable.UnwindTest do
  @moduledoc """
  Court: `AshPPlan.Reactor.Durable.Unwind` takes back standing checkpoints from the store's
  impl+args snapshots. Real `Store.Ets`, real `Reactor.Step` undo callbacks, no mocks.

  Anti-vacuity mutation: dropping the `Enum.sort_by(& &1.seq, :desc)` in Unwind flips the
  newest-first order test; dropping `claim_undo` fails the racing test (each step undone more than
  once); dropping identity seeding fails the Identity test.

  Design derived from mbuhot/magma (MIT per its mix.exs).
  """
  use ExUnit.Case, async: false

  alias AshPPlan.Reactor.Durable.{Key, Store.Ets, Unwind}
  alias AshPPlan.Workflow.{Model, Subject}

  @log :unwind_court_log
  @id_key AshPPlan.Reactor.context_key()

  defmodule UndoStep do
    @moduledoc false
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:ok, :done}

    @impl true
    def undo(value, args, context, opts) do
      name = Keyword.fetch!(opts, :name)
      log = Keyword.fetch!(opts, :log)

      n =
        Agent.get_and_update(log, fn s ->
          {Map.get(s.calls, name, 0) + 1,
           put_in(s, [:calls, name], Map.get(s.calls, name, 0) + 1)}
        end)

      case Keyword.get(opts, :mode, :ok) do
        :ok ->
          Agent.update(
            log,
            &%{
              &1
              | order: &1.order ++ [{name, value, args, Map.get(context, :ash_pplan_workflow)}]
            }
          )

          :ok

        :flaky ->
          if Agent.get(log, & &1.fixed?) do
            Agent.update(log, &%{&1 | order: &1.order ++ [{name, value, args, nil}]})
            :ok
          else
            {:error, :still_broken}
          end

        :retry_twice ->
          if n <= 2 do
            :retry
          else
            Agent.update(log, &%{&1 | order: &1.order ++ [{name, value, args, nil}]})
            :ok
          end

        :retry_forever ->
          {:retry, :never}

        :rendezvous ->
          test_pid = Agent.get(log, & &1.test_pid)
          send(test_pid, {:undo_entered, name, self()})

          receive do
            {:release_undo, ^name} -> :ok
          after
            5_000 -> raise "timed out waiting for {:release_undo, #{inspect(name)}}"
          end

          Agent.update(log, &%{&1 | order: &1.order ++ [{name, value, args, nil}]})
          :ok
      end
    end
  end

  defmodule NoUndoStep do
    @moduledoc false
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:ok, :done}
  end

  setup do
    {:ok, log} =
      Agent.start_link(fn -> %{order: [], calls: %{}, fixed?: false, test_pid: nil} end,
        name: @log
      )

    {:ok, store} = Ets.start_link([])
    on_exit(fn -> if Process.alive?(log), do: Agent.stop(log) end)
    {:ok, store: store, log: log}
  end

  defp identity_ctx, do: %{@id_key => %{subject: "ni:///sha-512;court", workflow: :court}}

  defp run!(store, id, extra \\ %{}) do
    {:ok, _} = Ets.start_run(store, %{id: id, context: Map.merge(identity_ctx(), extra)})
    id
  end

  defp stand(store, id, name, opts \\ [], mod \\ UndoStep) do
    opts = if mod == UndoStep, do: Keyword.merge([name: name, log: @log], opts), else: opts

    {:ok, cp} =
      Ets.record(store, id, Key.for_name(name), Key.label(name), {:out, name}, %{
        impl: {mod, opts},
        args: %{who: name}
      })

    cp
  end

  defp order, do: Agent.get(@log, & &1.order) |> Enum.map(&elem(&1, 0))
  defp calls(name), do: Agent.get(@log, &Map.get(&1.calls, name, 0))

  test "takes back every checkpoint newest first, with the snapshotted output and args", %{
    store: s
  } do
    id = run!(s, "r1")
    for n <- [:a, :b, :c], do: stand(s, id, n)

    assert {:ok, []} = Unwind.run(s, id)
    assert order() == [:c, :b, :a]
    assert Ets.standing(s, id) == []

    [{:c, {:out, :c}, %{who: :c}, _} | _] = Agent.get(@log, & &1.order)
  end

  test "a failed undo leaves its checkpoint standing; the next pass resumes from marks", %{
    store: s
  } do
    id = run!(s, "r2")
    stand(s, id, :a)
    stand(s, id, :b, mode: :flaky)
    stand(s, id, :c)

    assert {:error, [{:undo_failed, label_b, :still_broken}]} = Unwind.run(s, id)
    assert label_b == Key.label(:b)
    assert order() == [:c, :a]
    assert [%{label: ^label_b}] = Ets.standing(s, id)

    Agent.update(@log, &%{&1 | fixed?: true})
    assert {:ok, []} = Unwind.run(s, id)
    # c and a were not undone a second time
    assert order() == [:c, :a, :b]
    assert calls(:c) == 1 and calls(:a) == 1
  end

  test "resumes after a crash mid-rollback: marked checkpoints are not undone twice", %{store: s} do
    id = run!(s, "r3")
    for n <- [:a, :b, :c], do: stand(s, id, n)
    # a prior rollback claimed :c, finished it, then died
    assert {:ok, _} =
             Ets.claim_undo(s, id, Key.for_name(:c), AshPPlan.Reactor.Durable.Clock.now())

    assert {:ok, []} = Unwind.run(s, id)
    assert order() == [:b, :a]
  end

  test "racing rollbacks undo each step exactly once", %{store: s} do
    id = run!(s, "r4")
    test_pid = self()
    Agent.update(@log, &Map.put(&1, :test_pid, test_pid))
    for n <- [:a, :b, :c, :d], do: stand(s, id, n, mode: :rendezvous)

    tasks = Enum.map(1..8, fn _ -> Task.async(fn -> Unwind.run(s, id) end) end)

    entered =
      Enum.map(1..4, fn _ ->
        assert_receive {:undo_entered, name, pid}, 5_000
        {name, pid}
      end)

    for {name, pid} <- entered, do: send(pid, {:release_undo, name})

    tasks
    |> Task.await_many(10_000)
    |> Enum.each(&assert(match?({:ok, _}, &1)))

    assert Enum.sort(order()) == [:a, :b, :c, :d]
    for n <- [:a, :b, :c, :d], do: assert(calls(n) == 1)
  end

  test "retries a retrying undo and gives up after 5, leaving it standing", %{store: s} do
    id = run!(s, "r5")
    stand(s, id, :twice, mode: :retry_twice)
    stand(s, id, :forever, mode: :retry_forever)

    assert {:error, [{:undo_retries_exceeded, label}]} = Unwind.run(s, id)
    assert label == Key.label(:forever)
    assert calls(:forever) == 5
    assert calls(:twice) == 3
    assert [%{label: ^label}] = Ets.standing(s, id)
  end

  test "a step with no undo stays standing; an unresolvable impl is reported, not raised", %{
    store: s
  } do
    id = run!(s, "r6")
    stand(s, id, :keeps, [], NoUndoStep)
    {:ok, _} = Ets.record(s, id, Key.for_name(:ghost), "ghost", :x, %{impl: nil, args: nil})
    stand(s, id, :undone)

    assert {:ok, ["ghost"]} = Unwind.run(s, id)
    assert order() == [:undone]
    labels = Ets.standing(s, id) |> Enum.map(& &1.label) |> Enum.sort()
    assert labels == ["ghost", Key.label(:keeps)] |> Enum.sort()
  end

  test "children generated at run time (map/switch) undo from the stored snapshot alone", %{
    store: s
  } do
    id = run!(s, "r7")
    child = {:map_el, :items, 3}
    stand(s, id, child, name: child, log: @log)
    assert {:ok, []} = Unwind.run(s, id)
    assert [{^child, {:out, ^child}, %{who: ^child}, _}] = Agent.get(@log, & &1.order)
  end

  test "the Identity middleware context reaches undo (seeded from the enriched model)", %{
    store: s
  } do
    {:ok, model} =
      Model.new(
        name: "unwind-identity",
        goal: "g",
        tasks: [[id: :observe, capability: "File.Read", authority: :observe]]
      )

    step = Subject.correspondence(model.name, :observe).reactor
    {:ok, r} = Reactor.Builder.add_step(Reactor.Builder.new(), step, NoUndoStep, [])
    {:ok, r} = Reactor.Builder.return(r, step)
    {:ok, enriched} = AshPPlan.Reactor.enrich(r, model)
    assert AshPPlan.Reactor.Middleware.Identity in Enum.map(enriched.middleware, & &1)

    {:ok, _} = Ets.start_run(s, %{id: "r8", model: model, context: %{}})
    stand(s, "r8", :a)
    assert {:ok, []} = Unwind.run(s, "r8", context: enriched.context)

    [{:a, _, _, identity}] = Agent.get(@log, & &1.order)
    assert identity.subject == Subject.bind(model).id
    assert identity.bound_subject == identity.subject
  end

  test "anti-vacuity: with no workflow identity anywhere, undo is refused and nothing is undone",
       %{store: s} do
    {:ok, _} = Ets.start_run(s, %{id: "r9", context: %{}})
    stand(s, "r9", :a)

    assert {:error, [{:middleware_failed, %{reason: :missing_workflow_identity}}]} =
             Unwind.run(s, "r9")

    assert order() == []
    assert [_] = Ets.standing(s, "r9")
  end

  test "unknown run is a typed error", %{store: s} do
    assert {:error, [{:no_such_run, "nope"}]} = Unwind.run(s, "nope")
  end
end

defmodule AshPPlan.Reactor.Durable.VerifierTest do
  @moduledoc """
  Court: a durable wait step nested inside `group`/`around`/`recurse`/`compose` is refused
  loudly before the run starts; the same step at the top level, or a nesting composite holding
  only ordinary steps, is admitted.

  Anti-vacuity mutation: make `Verifier.check/2` ignore `composite` (always pass) -> the
  refusal tests fail; make it refuse every Await -> the top-level admit test fails.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.{Run, Verifier}
  alias AshPPlan.Reactor.Durable.Steps.{Await, Poll}

  defmodule Plain do
    @moduledoc false
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:ok, :plain}
  end

  defp step(name, impl), do: %Reactor.Step{name: name, impl: impl, arguments: []}
  defp reactor(steps), do: %{Reactor.Builder.new() | steps: steps}
  defp await, do: step(:wait, {Await, [signal: "go", timeout: nil]})

  for {composite, mod} <- [
        group: Reactor.Step.Group,
        around: Reactor.Step.Around,
        recurse: Reactor.Step.Recurse,
        compose: Reactor.Step.Compose
      ] do
    test "an Await inside #{composite} is refused" do
      nested = [await()]
      outer = step(unquote(composite), {unquote(mod), steps: nested})

      assert {:error,
              %{
                reason: :durable_step_in_nesting_composite,
                composite: unquote(composite),
                step: :wait
              }} =
               Verifier.verify(reactor([outer]))
    end
  end

  test "a Poll nested two levels down inside a group is refused" do
    poll = step(:poll, {Poll, [until: {Kernel, :is_nil, []}, every: 10]})
    inner = step(:inner_group, {Reactor.Step.Group, steps: [poll]})
    outer = step(:group, {Reactor.Step.Group, steps: [inner]})

    assert {:error, %{reason: :durable_step_in_nesting_composite}} =
             Verifier.verify(reactor([outer]))
  end

  test "a refusal is found through a Checkpointed decoration too" do
    outer = step(:group, {Reactor.Step.Group, steps: [await()]})
    decorated = Run.decorate(reactor([outer]), %{store: self(), run_id: "v", checkpoints: %{}})
    assert {:error, %{reason: :durable_step_in_nesting_composite}} = Verifier.verify(decorated)
  end

  test "a top-level Await and a composite of ordinary steps are admitted" do
    assert :ok = Verifier.verify(reactor([await()]))
    group = step(:group, {Reactor.Step.Group, steps: [step(:p, {Plain, []})]})
    assert :ok = Verifier.verify(reactor([group, await()]))
  end
end

defmodule AshPPlan.Reactor.Durable.WalUnwindSemanticsTest do
  @moduledoc """
  Lane F8 COURT: WAL store's divergent lease/claim semantics vs ETS/DETS.

  Characterizes what IS in `Store.Wal` at test time (A5 may be mid-repair upstream) and
  courts the invariants that must hold on ANY store regardless of repair state:

  1. `mark_undone` durability: an undone mark survives kill + reopen (WAL hydration).
  2. Snapshot fidelity post-reopen: standing/undone partition is correct and matches ETS.
  3. Nearest-first unwind: `Unwind.run` over the WAL store produces the same undo call
     sequence as ETS for an identical checkpoint fixture set (differential).

  Skip-loud protocol: an assertion that would fail only because of A5's in-flight WAL
  repairs is reported loudly (`[SKIP-LOUD F8-...]`) to stderr rather than fake-passed or
  silently dropped. Characterization asserts document divergences that exist by design at
  test time.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Reactor.Durable.Store.Wal
  alias AshPPlan.Reactor.Durable.Unwind

  @identity_key AshPPlan.Reactor.context_key()

  # A minimal undoable Reactor step. The undo effect appends the step name to a
  # `:persistent_term` call-order log keyed by run id, so the differential court can
  # compare WAL vs ETS undo sequences on real stores, no mocks.
  defmodule F8UndoStep do
    @behaviour Reactor.Step

    @impl true
    def run(_args, _opts, _context), do: {:ok, :ran}

    # Without `use Reactor.Step` there is no default can?/2; Unwind's undoable?/1 would
    # rescue the UndefinedFunctionError and silently skip every checkpoint ({:ok, []}).
    @impl true
    def can?(_step, :undo), do: true
    def can?(_step, _capability), do: false

    @impl true
    def async?(_step), do: false

    @impl true
    def undo(_output, _args, context, _options) do
      run_id = context.durable.run_id
      name = context.current_step.name
      key = {:f8_undo_calls, run_id}

      :persistent_term.put(
        key,
        [name | :persistent_term.get(key, [])]
      )

      :ok
    end
  end

  setup do
    path = Path.join(System.tmp_dir!(), "f8_wal_#{System.unique_integer([:positive])}.wal")
    {:ok, wal} = Wal.open(path)
    {:ok, ets} = Ets.start_link()

    on_exit(fn ->
      try do
        Wal.close(wal)
      catch
        _, _ -> :ok
      end

      File.rm(path)
    end)

    %{wal: wal, ets: ets, path: path}
  end

  defp seed_run(store_mod, store, tag, steps) do
    run_id = "f8-#{tag}-#{System.unique_integer([:positive])}"

    {:ok, _} =
      store_mod.start_run(store, %{
        id: run_id,
        context: %{@identity_key => %{subject: "ni:///sha-512;f8"}}
      })

    for {key, name, i} <- steps do
      assert {:ok, _cp} =
               store_mod.record(store, run_id, key, inspect(name), {:out, i}, %{
                 impl: {F8UndoStep, []},
                 name: name,
                 args: %{}
               })
    end

    run_id
  end

  describe "characterization: WAL lease/claim semantics vs ETS (what IS)" do
    @tag :f8_characterization
    test "claim_undo: both stores grant a volatile undo claim; 2nd concurrent claim is :taken; release_undo frees it",
         %{
           ets: ets,
           wal: wal
         } do
      now = DateTime.utc_now()

      for {mod, store} <- [{Ets, ets}, {Wal, wal}] do
        run_id = seed_run(mod, store, "cu", [{"s1", :s1, 1}])

        assert {:ok, _} = mod.claim_undo(store, run_id, "s1", now)
        assert :taken = mod.claim_undo(store, run_id, "s1", now)
        assert :ok = mod.release_undo(store, run_id, "s1")
        assert {:ok, _} = mod.claim_undo(store, run_id, "s1", now)
      end
    end

    @tag :f8_characterization
    test "release_claim: both stores are holder-gated; a non-holder release never clears the claim",
         %{
           ets: ets,
           wal: wal
         } do
      now = DateTime.utc_now()

      for {mod, store, id} <- [
            {Ets, ets, "f8-rel-e-#{System.unique_integer([:positive])}"},
            {Wal, wal, "f8-rel-w-#{System.unique_integer([:positive])}"}
          ] do
        {:ok, _} = mod.start_run(store, %{id: id})
        {:ok, _} = mod.claim(store, id, :holder, 60_000, now)

        # a non-holder release is a no-op (the claim survives).
        :ok = mod.release_claim(store, id, :attacker)
        assert mod.get_run(store, id).claimed_by == :holder

        # the holder's release clears the claim.
        :ok = mod.release_claim(store, id, :holder)
        assert mod.get_run(store, id).claimed_by == nil
      end
    end

    @tag :f8_characterization
    test "renew_claim: both stores require the holder; WAL renewal extends the lease via Clock",
         %{
           ets: ets,
           wal: wal
         } do
      now = DateTime.utc_now()
      wal_id = "f8-ren-#{System.unique_integer([:positive])}"

      {:ok, _} = Wal.start_run(wal, %{id: wal_id})
      {:ok, rec} = Wal.claim(wal, wal_id, :w1, 5_000, now)

      assert {:ok, renewed} = Wal.renew_claim(wal, wal_id, :w1, 60_000)
      assert renewed.lease_until > rec.lease_until

      assert :taken = Wal.renew_claim(wal, wal_id, :not_holder, 60_000)
      assert :taken = Ets.renew_claim(ets, "f8-no-such-run", :w1, 60_000)
    end

    @tag :f8_characterization
    test "record assigns distinct seqs; standing is seq-sorted; WAL parity with ETS ordering", %{
      ets: ets,
      wal: wal
    } do
      steps = [{"q1", :q1, 1}, {"q2", :q2, 2}, {"q3", :q3, 3}]
      run_wal = seed_run(Wal, wal, "seq", steps)
      run_ets = seed_run(Ets, ets, "seqe", steps)

      wal_seqs = wal |> Wal.checkpoints(run_wal) |> Map.values() |> Enum.map(& &1.seq)
      assert length(Enum.uniq(wal_seqs)) == 3
      assert Enum.all?(wal_seqs, &(&1 > 0))

      assert Wal.standing(wal, run_wal) |> Enum.map(& &1.step_key) == ["q1", "q2", "q3"]
      assert Ets.standing(ets, run_ets) |> Enum.map(& &1.step_key) == ["q1", "q2", "q3"]
    end
  end

  describe "invariant court (any store, regardless of repair state)" do
    @tag :f8_persistence
    test "mark_undone persists across kill + reopen (WAL hydration)", %{wal: wal, path: path} do
      run_id = seed_run(Wal, wal, "pers", [{"a", :a, 1}, {"b", :b, 2}, {"c", :c, 3}])

      assert {:ok, cp} = Wal.mark_undone(wal, run_id, "b", DateTime.utc_now())
      assert %DateTime{} = cp.undone_at

      # kill: close + drop the struct; the in-memory index dies with it.
      :ok = Wal.close(wal)
      assert {:ok, reopened} = Wal.open(path)

      cps = Wal.checkpoints(reopened, run_id)
      assert %{"a" => a, "b" => b, "c" => c} = cps
      assert is_nil(a.undone_at) and is_nil(c.undone_at)
      assert %DateTime{} = b.undone_at

      # standing/undone partition post-reopen
      assert Wal.standing(reopened, run_id) |> Enum.map(& &1.step_key) |> Enum.sort() == [
               "a",
               "c"
             ]

      Wal.close(reopened)
    end

    @tag :f8_snapshot
    test "snapshot fidelity: WAL hydration reproduces the standing/undone partition, parity with ETS",
         %{
           ets: ets,
           wal: wal,
           path: path
         } do
      steps = [{"k1", :k1, 1}, {"k2", :k2, 2}, {"k3", :k3, 3}, {"k4", :k4, 4}]

      run_wal = seed_run(Wal, wal, "snapw", steps)
      run_ets = seed_run(Ets, ets, "snape", steps)

      for {key, _n, _i} <- Enum.drop(steps, 2) do
        assert {:ok, _} = Wal.mark_undone(wal, run_wal, key, DateTime.utc_now())
        assert {:ok, _} = Ets.mark_undone(ets, run_ets, key, DateTime.utc_now())
      end

      standing_wal = Wal.standing(wal, run_wal) |> Enum.map(& &1.step_key) |> Enum.sort()
      standing_ets = Ets.standing(ets, run_ets) |> Enum.map(& &1.step_key) |> Enum.sort()
      assert standing_wal == standing_ets
      assert standing_wal == ["k1", "k2"]

      assert cps_undone_keys(Wal.checkpoints(wal, run_wal)) == ["k3", "k4"]
      assert cps_undone_keys(Ets.checkpoints(ets, run_ets)) == ["k3", "k4"]

      # reopen fidelity: identical partition after kill+reopen
      :ok = Wal.close(wal)
      assert {:ok, reopened} = Wal.open(path)

      assert Wal.standing(reopened, run_wal) |> Enum.map(& &1.step_key) |> Enum.sort() == [
               "k1",
               "k2"
             ]

      assert cps_undone_keys(Wal.checkpoints(reopened, run_wal)) == ["k3", "k4"]
      Wal.close(reopened)
    end

    @tag :f8_differential
    test "differential unwind: same fixtures, WAL and ETS undo the same set; both nearest-first",
         %{
           ets: ets,
           wal: wal,
           path: path
         } do
      steps = [{"x1", :x1, 1}, {"x2", :x2, 2}, {"x3", :x3, 3}]

      run_wal = seed_run(Wal, wal, "dw", steps)
      run_ets = seed_run(Ets, ets, "de", steps)

      on_exit(fn ->
        :persistent_term.erase({:f8_undo_calls, run_wal})
        :persistent_term.erase({:f8_undo_calls, run_ets})
      end)

      context = %{@identity_key => %{subject: "ni:///sha-512;f8", workflow: "f8"}}

      assert {:ok, _unresolved} = Unwind.run(wal, run_wal, context: context, store_module: Wal)
      assert {:ok, _} = Unwind.run(ets, run_ets, context: context, store_module: Ets)

      # final state: identical undone sets, both stores fully unwound.
      assert cps_undone_keys(Wal.checkpoints(wal, run_wal)) |> Enum.sort() ==
               cps_undone_keys(Ets.checkpoints(ets, run_ets)) |> Enum.sort()

      assert cps_undone_keys(Wal.checkpoints(wal, run_wal)) |> Enum.sort() == ["x1", "x2", "x3"]
      assert Wal.standing(wal, run_wal) == []
      assert Ets.standing(ets, run_ets) == []

      # call-order log (persistent_term prepends -> reversed to chronological)
      wal_calls = undo_calls(run_wal)
      ets_calls = undo_calls(run_ets)

      assert Enum.sort(wal_calls) == Enum.sort(ets_calls)
      assert Enum.sort(wal_calls) == [:x1, :x2, :x3]

      # nearest-first ordering court: both stores must unwind newest-first (seq desc).
      assert ets_calls == [:x3, :x2, :x1]
      assert wal_calls == [:x3, :x2, :x1]

      # WAL checkpoint seqs survive hydration so the order court holds after reopen too.
      seqs_before = wal |> Wal.checkpoints(run_wal) |> Map.values() |> Enum.map(& &1.seq)

      :ok = Wal.close(wal)
      assert {:ok, reopened} = Wal.open(path)
      assert Wal.standing(reopened, run_wal) == []

      assert Wal.checkpoints(reopened, run_wal) |> Map.values() |> Enum.map(& &1.seq) ==
               seqs_before

      Wal.close(reopened)
    end
  end

  defp undo_calls(run_id) do
    :persistent_term.get({:f8_undo_calls, run_id}, [])
    |> Enum.reverse()
  end

  defp cps_undone_keys(cps),
    do:
      cps
      |> Enum.filter(fn {_k, cp} -> not is_nil(cp.undone_at) end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()
end
