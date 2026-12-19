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

defmodule AshPPlan.Reactor.Durable.StoreHardening do
  @moduledoc """
  Hardening laws shared by every `AshPPlan.Reactor.Durable.Store` implementation. Not part of the
  generated `AshPPlan.Test.StoreConformance` suite (that file is ggen-generated); these laws cover
  storm/race/crash surfaces the generated laws leave open. Hand-written per the Chicago discipline:
  every assertion lands on real store state.
  """

  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.Reactor.Durable.Store.Ets

  @t0 ~U[2026-01-01 00:00:00.000Z]

  @doc "Store implementations under test: {tag, start} pairs, `start` returning {:ok, store}."
  def stores do
    [
      ets: fn -> Ets.start_link() end,
      dets: fn -> Dets.start_link(path: tmp_path()) end
    ]
  end

  def tmp_path do
    Path.join(
      System.tmp_dir!(),
      "ash_pplan_hard_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
    )
  end

  def t0, do: @t0

  @doc """
  Storm: 24 concurrent tasks mix claim/transition/record/park/release/deliver/consume against one
  store. Invariants: exactly one claim winner, one standing checkpoint per key, unique signal ids,
  no caller ever sees a crash.
  """
  def law_mixed_op_storm(mod, s) do
    import ExUnit.Assertions

    {:ok, _} = mod.transition(s, "r1", [:pending], :polling, %{})

    results =
      1..24
      |> Task.async_stream(
        fn n ->
          claim =
            case mod.claim(s, "r1", {:c, n}, 60_000, @t0) do
              {:ok, _} -> :claim_win
              :taken -> :claim_taken
            end

          rec =
            case mod.record(s, "r1", "k#{rem(n, 6)}", "l", n, %{}) do
              {:ok, cp} -> {:ok, cp.output}
              other -> other
            end

          sig =
            case mod.deliver_signal(s, "r1", "go#{n}", n) do
              {:ok, sig} -> sig
              other -> flunk("deliver_signal returned #{inspect(other)}")
            end

          consume = mod.consume_signal(s, sig.id, @t0)

          park =
            case mod.park(s, "r1", "w#{rem(n, 4)}", :signal, nil, []) do
              {:ok, _} -> :parked
              other -> other
            end

          :ok = mod.release(s, "r1", "w#{rem(n, 4)}")
          {:ok, _} = mod.transition(s, "r1", :any, :polling, %{n: n})
          {claim, rec, consume, park}
        end,
        max_concurrency: 24,
        timeout: 30_000
      )
      |> Enum.map(fn
        {:ok, r} -> r
        {:exit, reason} -> flunk("storm task crashed: #{inspect(reason)}")
      end)

    assert Enum.count(results, &match?({:claim_win, _, _, _}, &1)) == 1
    assert Enum.all?(results, &match?({_, {:ok, _}, _, :parked}, &1))

    # one standing checkpoint per key, in seq order
    standing = mod.standing(s, "r1")
    assert length(standing) == 6
    assert standing == Enum.sort_by(standing, & &1.seq)

    sigs = mod.signals(s, "r1")
    assert length(sigs) == 24
    assert length(Enum.uniq(Enum.map(sigs, & &1.id))) == 24

    assert mod.get_run(s, "r1").status == :polling
  end

  @doc "Counter/seq race: concurrent deliver_signal/record calls draw from one seq counter without collisions."
  def law_seq_uniqueness_storm(mod, s) do
    import ExUnit.Assertions

    sigs =
      1..64
      |> Task.async_stream(fn n -> mod.deliver_signal(s, "r1", "s#{n}", n) end,
        max_concurrency: 64,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, {:ok, sig}} -> sig end)

    assert length(Enum.uniq(Enum.map(sigs, & &1.id))) == 64
    assert length(Enum.uniq(Enum.map(sigs, & &1.seq))) == 64

    cps =
      1..32
      |> Task.async_stream(fn n -> mod.record(s, "r1", "ck#{n}", "l", n, %{}) end,
        max_concurrency: 32,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, {:ok, cp}} -> cp end)

    assert length(cps) == 32
    assert length(Enum.uniq(Enum.map(cps, & &1.seq))) == 32

    # signals and checkpoints share one seq space: no collisions across kinds
    all = Enum.map(sigs, & &1.seq) ++ Enum.map(cps, & &1.seq)
    assert length(Enum.uniq(all)) == 96
  end
end

defmodule AshPPlan.Reactor.Durable.StoreHardeningBothTest do
  @moduledoc """
  Parametrized court: every hardening law runs against BOTH `Store.Ets` and `Store.Dets` —
  the same assertions, same seed data, so a semantic divergence between the two implementations
  fails one side only.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Reactor.Durable.StoreHardening, as: H

  for tag <- Keyword.keys(H.stores()) do
    describe "#{tag}" do
      @tag :slow
      test "mixed_op_storm" do
        s = boot(unquote(tag))

        try do
          H.law_mixed_op_storm(impl(unquote(tag)), s)
        after
          stop(s)
        end
      end

      test "seq_uniqueness_storm" do
        s = boot(unquote(tag))

        try do
          H.law_seq_uniqueness_storm(impl(unquote(tag)), s)
        after
          stop(s)
        end
      end
    end
  end

  defp start(:ets), do: Ets.start_link()
  defp start(:dets), do: Dets.start_link(path: H.tmp_path())

  defp impl(:ets), do: Ets
  defp impl(:dets), do: Dets

  defp boot(tag) do
    {:ok, s} = start(tag)
    {:ok, _} = impl(tag).start_run(s, %{id: "r1", model: :m, bindings: %{}})
    s
  end

  defp stop(s) do
    if is_pid(s) and Process.alive?(s), do: GenServer.stop(s, :normal)
  end
end

defmodule AshPPlan.Reactor.Durable.StoreDetsCrashHardeningTest do
  @moduledoc """
  DETS-only crash and open-concurrency hardening: kill the store process outright (no terminate,
  no final sync) and reopen the same path; a second concurrent open of the same path is refused
  with `{:error, {:path_in_use, path}}` instead of DETS's silent double-open.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.Reactor.Durable.StoreHardening, as: H

  setup do
    # a failed start_link exits its child non-normally; trap so the assert on the error
    # tuple decides the outcome instead of a poisoned link
    Process.flag(:trap_exit, true)
    :ok
  end

  # measured 0.72s: sync-per-write DETS cost plus kill+reopen repair; not reducible without
  # weakening the acknowledged-write durability property
  @tag :slow
  test "reopen after unclean kill preserves every acknowledged write and the sequence" do
    path = H.tmp_path()
    on_exit(fn -> File.rm(path) end)
    {:ok, s} = Dets.start_link(path: path)
    t0 = H.t0()

    {:ok, _} = Dets.start_run(s, %{id: "r1", model: :m, bindings: %{a: 1}})
    {:ok, cp} = Dets.record(s, "r1", "k1", "one", 1, %{})
    {:ok, w} = Dets.park(s, "r1", "w", :signal, t0, [])
    {:ok, sig1} = Dets.deliver_signal(s, "r1", "go", 1)
    {:ok, _} = Dets.claim(s, "r1", :a, 60_000, t0)
    max_seq = sig1.seq

    # unclean death: terminate/2 never runs, no final sync
    Process.unlink(s)
    ref = Process.monitor(s)
    Process.exit(s, :kill)
    assert_receive {:DOWN, ^ref, :process, ^s, :killed}

    {:ok, s2} = Dets.start_link(path: path)

    assert %AshPPlan.Reactor.Durable.Record{bindings: %{a: 1}, claimed_by: :a} =
             Dets.get_run(s2, "r1")

    assert %AshPPlan.Reactor.Durable.Checkpoint{output: 1} = Dets.checkpoints(s2, "r1")["k1"]
    assert Dets.get_waiter(s2, "r1", "w").deadline == t0
    assert Dets.pending_signal(s2, "r1", "go").id == sig1.id

    # the persisted seq survived: new writes never reuse a pre-kill id
    {:ok, sig2} = Dets.deliver_signal(s2, "r1", "go", 2)
    assert sig2.seq > max_seq and sig2.id > max_seq

    # undo machinery works on the reopened row (undo_once law: claim_undo takes the
    # leased claim; only mark_undone retires the row); the waiter is intact
    assert {:ok, _} = Dets.claim_undo(s2, "r1", "k1", t0)
    assert Enum.map(Dets.standing(s2, "r1"), & &1.step_key) == ["k1"]
    assert {:ok, _} = Dets.mark_undone(s2, "r1", "k1", t0)
    assert Dets.standing(s2, "r1") == []
    assert :ok = Dets.release_undo(s2, "r1", "k1")
    # undo_once law (store_conformance law_undo_once): release_undo clears only the
    # volatile claim; a marked checkpoint never returns to standing (undo is once forever).
    assert Dets.standing(s2, "r1") == []
    assert :taken = Dets.claim_undo(s2, "r1", "k1", t0)
    assert Dets.get_waiter(s2, "r1", "w") != nil
    _ = {cp, w}
  end

  # measured 0.33s: three DETS opens with sync-on-write and a clean-stop reopen
  @tag :slow
  test "second concurrent open of the same path is refused, not silently double-opened" do
    path = H.tmp_path()
    on_exit(fn -> File.rm(path) end)
    {:ok, s} = Dets.start_link(path: path)

    assert {:error, {:path_in_use, _}} = Dets.start_link(path: path)
    # the same path via a differently-expressed form is the same lock slot
    assert {:error, {:path_in_use, _}} = Dets.start_link(path: String.to_charlist(path))
    # the first store keeps working
    {:ok, _} = Dets.start_run(s, %{id: "r1", model: :m, bindings: %{}})

    GenServer.stop(s, :normal)

    # after a clean stop the path is free again
    {:ok, s2} = Dets.start_link(path: path)
    {:ok, _} = Dets.start_run(s2, %{id: "r2", model: :m, bindings: %{}})
    GenServer.stop(s2, :normal)
  end

  test "a killed owner's lock is taken over by a reopen of the same path" do
    path = H.tmp_path()
    on_exit(fn -> File.rm(path) end)
    {:ok, s} = Dets.start_link(path: path)
    {:ok, _} = Dets.start_run(s, %{id: "r1", model: :m, bindings: %{}})

    Process.unlink(s)
    ref = Process.monitor(s)
    Process.exit(s, :kill)
    assert_receive {:DOWN, ^ref, :process, ^s, :killed}

    {:ok, s2} = Dets.start_link(path: path)
    assert Dets.get_run(s2, "r1").id == "r1"
    GenServer.stop(s2, :normal)
  end
end
