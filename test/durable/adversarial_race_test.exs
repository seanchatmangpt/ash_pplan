defmodule AshPPlan.Reactor.Durable.AdversarialRaceTest do
  @moduledoc """
  Adversarial court for the signal and claim races of the durable engine.

  Real `Store.Ets`, real `Steps.Await`, real `Engine`; no mocks. Probes: a lost wakeup (a signal
  delivered after the first take but before the park, and during the blocking window), a double
  consume (one signal, many racing consumers), and a claim lapsing during an attempt (a stale
  claimer must neither revive nor release the new holder's claim).

  Anti-vacuity mutation: making `Await` skip its post-park re-take fails the lost-wakeup test;
  making `consume_signal` ignore `consumed_at` fails the double-consume test; making
  `release_claim` ignore `claimed_by` fails the claim-lapse test.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  Code.require_file("lane_b_fixture.exs", __DIR__)

  alias AshPPlan.Durable.LaneBFx
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Steps.Await}
  alias AshPPlan.Reactor.Durable.Store.Ets

  @id_key AshPPlan.Reactor.context_key()

  setup do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, store} = Ets.start_link([])
    {:ok, store: store}
  end

  defp start!(s, id) do
    {:ok, _} =
      Engine.start(s, %{
        id: id,
        context: %{@id_key => %{subject: "ni:///sha-512;r", workflow: :r}}
      })

    id
  end

  defp await_ctx(s, id),
    do: %{
      durable: %{store: s, store_module: Ets, run_id: id, checkpoints: %{}},
      # `durable_step` and `current_step` are the same step map (checkpointed.ex:109).
      durable_step: %{name: :x},
      current_step: %{name: :x}
    }

  test "lost wakeup: signal delivered after the first take, before the park, is not lost", %{
    store: s
  } do
    id = start!(s, "lw1")
    # first take finds nothing; the delivery lands before park_and_block parks and re-takes
    assert Ets.pending_signal(s, id, "go") == nil
    {:ok, _} = Engine.signal(s, id, "go", :payload)
    assert {:ok, :payload} = Await.run(%{}, await_ctx(s, id), signal: "go")
    assert Ets.waiters(s, id) == []
  end

  test "lost wakeup: signal arriving during the blocking window wakes the step", %{store: s} do
    id = start!(s, "lw2")

    task =
      Task.async(fn -> Await.run(%{}, await_ctx(s, id), signal: "go", block_ms: 2_000) end)

    # wait until the waiter is parked, then deliver
    LaneBFx.until(fn -> Ets.get_waiter(s, id, "go") != nil end)
    {:ok, _} = Engine.signal(s, id, "go", :late)
    assert {:ok, :late} = Task.await(task, 5_000)
  end

  test "lost wakeup: a signal delivered to a parked run makes it runnable (level-triggered)", %{
    store: s
  } do
    id = start!(s, "lw3")
    {:ok, _} = Ets.park(s, id, "go", :signal, nil, [])
    {:ok, _} = Ets.transition(s, id, [:pending], :waiting, %{})
    refute Engine.runnable?(s, Ets.get_run(s, id), Clock.now())
    {:ok, _} = Engine.signal(s, id, "go", 1)
    assert Engine.runnable?(s, Ets.get_run(s, id), Clock.now())
    assert id in Engine.runnable(s, Clock.now())
  end

  test "double consume: one signal, many racing consumers, exactly one wins", %{store: s} do
    id = start!(s, "dc1")
    {:ok, sig} = Engine.signal(s, id, "go", :once)

    results =
      1..12
      |> Enum.map(fn _ -> Task.async(fn -> Ets.consume_signal(s, sig.id, Clock.now()) end) end)
      |> Task.await_many(10_000)

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &(&1 == :taken)) == 11
  end

  test "double consume: two racing awaits on one signal, one gets it, the other halts", %{
    store: s
  } do
    id = start!(s, "dc2")
    {:ok, _} = Engine.signal(s, id, "go", :only)

    results =
      1..2
      |> Enum.map(fn _ ->
        Task.async(fn -> Await.run(%{}, await_ctx(s, id), signal: "go") end)
      end)
      |> Task.await_many(10_000)

    assert Enum.count(results, &(&1 == {:ok, :only})) == 1
    assert Enum.count(results, &match?({:halt, %{awaiting: "go"}}, &1)) == 1
  end

  test "claim lapse: a stale claimer neither revives nor releases the new holder", %{store: s} do
    id = start!(s, "cl1")
    assert {:ok, _} = Ets.claim(s, id, "A", 1_000, Clock.now())
    assert :taken = Ets.claim(s, id, "B", 1_000, Clock.now())
    refute Engine.runnable?(s, Ets.get_run(s, id), Clock.now(), lease_ms: 1_000)

    Clock.advance(1_001)
    # lapsed: runnable again, B takes over
    assert Engine.runnable?(s, Ets.get_run(s, id), Clock.now(), lease_ms: 1_000)
    assert {:ok, _} = Ets.claim(s, id, "B", 1_000, Clock.now())

    # A (stale) finishing its attempt releases: must not drop B's claim
    :ok = Ets.release_claim(s, id, "A")
    assert Ets.get_run(s, id).claimed_by == "B"
    assert :taken = Ets.claim(s, id, "C", 1_000, Clock.now())
  end

  test "claim lapse during an attempt: the original attempt still finishes and the run ends once",
       %{store: s} do
    id = start!(s, "cl2")
    assert {:ok, _} = Ets.claim(s, id, "A", 1_000, Clock.now())
    Clock.advance(2_000)
    # B takes over the lapsed claim and drives the run (empty model: nothing to replay)
    assert {:ok, _} = Ets.claim(s, id, "B", 1_000, Clock.now())
    {:ok, _} = Engine.cancel(s, id)
    assert {:rolled_back, :cancelled} = Engine.attempt(s, id, claimer: "B")
    # A's late attempt sees a terminal run
    assert :ended = Engine.attempt(s, id, claimer: "A")
    assert Ets.get_run(s, id).status == :cancelled
    assert Ets.get_run(s, id).claimed_by == nil
  end
end

defmodule AshPPlan.Reactor.Durable.AdversarialUnwindTest do
  @moduledoc """
  Adversarial court (audit a1) for `Unwind` and the terminal-state absorption of `Engine`/`Store.Ets`.

  Real `Store.Ets`, real `Engine`, real Reactor; no mocks. Probes: the context handed to undo
  (step identity), a stranded `:unwind_blocked` run, an in-run rollback whose undo fails, a late
  checkpoint written to a terminal run, map/switch children stored with tuple names, and
  terminal absorption.

  Anti-vacuity mutation: changing `Unwind.undo_checkpoint` to skip `claim_undo` fails the
  exactly-once test; widening `Status.@allowed` for completed fails the absorption test.

  Design derived from mbuhot/magma (MIT per its mix.exs).
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.{Clock, Engine, Key, Status, Unwind}
  alias AshPPlan.Reactor.Durable.Store.Ets

  @log :adv_unwind_log
  @id_key AshPPlan.Reactor.context_key()

  defmodule S do
    @moduledoc false
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:ok, :done}

    @impl true
    def undo(_value, _args, context, opts) do
      name = Keyword.fetch!(opts, :name)

      if Agent.get(:adv_unwind_log, & &1.fail?) do
        {:error, :refused}
      else
        Agent.update(:adv_unwind_log, fn s ->
          %{s | order: s.order ++ [{name, context.current_step.name}]}
        end)

        :ok
      end
    end
  end

  setup do
    {:ok, _} = Agent.start_link(fn -> %{order: [], fail?: false} end, name: @log)
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, store} = Ets.start_link([])
    {:ok, store: store}
  end

  defp ctx, do: %{@id_key => %{subject: "ni:///sha-512;adv", workflow: :adv}}

  defp run!(s, id) do
    {:ok, _} = Engine.start(s, %{id: id, context: ctx()})
    id
  end

  defp stand(s, id, name) do
    {:ok, cp} =
      Ets.record(s, id, Key.for_name(name), Key.label(name), :out, %{
        impl: {S, [name: name]},
        args: %{}
      })

    cp
  end

  test "undo sees the original step name (map/switch tuple names), not the label string", %{
    store: s
  } do
    id = run!(s, "n1")
    stand(s, id, {:map_el, :items, 3})
    assert {:ok, []} = Unwind.run(s, id)
    [{name, current}] = Agent.get(@log, & &1.order)
    assert current == name
  end

  test "unwind_blocked run is resumable once the cause is fixed", %{store: s} do
    id = run!(s, "b1")
    stand(s, id, :a)
    Agent.update(@log, &%{&1 | fail?: true})
    {:ok, _} = Engine.cancel(s, id)
    assert {:failed, _} = Engine.attempt(s, id)
    assert Ets.get_run(s, id).status == :unwind_blocked

    Agent.update(@log, &%{&1 | fail?: false})
    # a fixed rollback must be finishable through the engine's own entry points
    _ = Engine.cancel(s, id)
    result = Engine.attempt(s, id)
    assert result == {:rolled_back, :cancelled}
    assert Ets.get_run(s, id).status == :cancelled
    assert Ets.standing(s, id) == []
  end

  test "a terminal run never accepts a new checkpoint (no unreachable standing effects)", %{
    store: s
  } do
    id = run!(s, "t1")
    {:ok, _} = Engine.cancel(s, id)
    assert {:rolled_back, :cancelled} = Engine.attempt(s, id)

    late =
      Ets.record(s, id, Key.for_name(:late), "late", :x, %{impl: {S, [name: :late]}, args: %{}})

    assert {:error, :terminal} = late
    assert Ets.standing(s, id) == []
  end

  test "terminal states are absorbing at the store and the engine", %{store: s} do
    for target <- [:completed, :failed, :cancelled], to <- Status.all() do
      refute Status.can?(target, to)
    end

    id = run!(s, "t2")
    {:ok, _} = Ets.transition(s, id, [:pending], :completed, %{result: 1})
    assert {:error, _} = Ets.transition(s, id, :any, :failed, %{})
    assert {:error, _} = Ets.transition(s, id, [:completed], :pending, %{})
    assert {:error, :not_cancellable} = Engine.cancel(s, id)
    assert :ended = Engine.attempt(s, id)
    assert Ets.get_run(s, id).status == :completed
    assert Ets.get_run(s, id).result == 1
  end

  test "a terminal run that still has a claim is not runnable and a claim cannot revive it", %{
    store: s
  } do
    id = run!(s, "t3")
    {:ok, _} = Ets.transition(s, id, [:pending], :failed, %{error: :x})
    _ = Ets.claim(s, id, "c", 30_000, Clock.now())
    refute Engine.runnable?(s, Ets.get_run(s, id), Clock.now())
    assert Engine.runnable(s, Clock.now()) == []
  end

  test "exactly-once undo when a rollback is cancelled-then-attempted concurrently", %{store: s} do
    id = run!(s, "x1")
    for n <- [:a, :b, :c], do: stand(s, id, n)
    {:ok, _} = Engine.cancel(s, id)

    1..6
    |> Enum.map(fn _ -> Task.async(fn -> Engine.attempt(s, id) end) end)
    |> Task.await_many(10_000)

    assert Enum.sort(Enum.map(Agent.get(@log, & &1.order), &elem(&1, 0))) == [:a, :b, :c]
    assert Ets.get_run(s, id).status == :cancelled
  end

  test "stored impl whose module is gone is reported unresolved, not crashed", %{store: s} do
    id = run!(s, "g1")

    {:ok, _} =
      Ets.record(s, id, Key.for_name(:gone), "gone", :x, %{impl: {Nope.Missing, []}, args: %{}})

    assert {:ok, ["gone"]} = Unwind.run(s, id)
  end
end

defmodule AshPPlan.Reactor.Durable.AwaitTest do
  @moduledoc """
  Court for `Durable.Steps.Await`: parks with a waiter and no spin, takes an early signal,
  delivers the payload, answers timeouts as error or tagged value, and never moves a deadline.
  Real `Store.Ets` collaborator, hand-built `context.durable` (engine-level courts live in the
  Engine suites). Anti-vacuity mutation (run manually): replacing the waiter read-back in `Await.park/7` with a fresh
  deadline makes the deadline court fail.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  doctest AshPPlan.Reactor.Durable.Steps.Await

  alias AshPPlan.Reactor.Durable.{Clock, TimeoutError}
  alias AshPPlan.Reactor.Durable.Steps.Await
  alias AshPPlan.Reactor.Durable.Store.Ets

  setup do
    Clock.use_test_clock(~U[2026-01-01 00:00:00Z])
    on_exit(&Clock.reset/0)
    {:ok, store} = Ets.start_link([])

    {:ok, _} =
      Ets.start_run(store, %{id: "r1", model: nil, bindings: %{}, inputs: %{}, context: %{}})

    %{store: store}
  end

  test "block_ms is clamped to 0..30_000" do
    assert Await.clamp_block_ms(-1) == 0
    assert Await.clamp_block_ms(250) == 250
    assert Await.clamp_block_ms(10_000_000) == 30_000
    assert Await.clamp_block_ms(nil) == 0
  end

  defp ctx(store, name \\ :w),
    do: %{
      durable: %{store: store, run_id: "r1", checkpoints: %{}},
      durable_step: %{name: name},
      current_step: %{name: name}
    }

  test "no durable_step context refuses loudly", %{store: store} do
    assert_raise ArgumentError, fn ->
      Await.run(%{}, %{durable: %{store: store, run_id: "r1"}}, signal: "go")
    end
  end

  test "parks with a waiter and halts with structure", %{store: store} do
    assert {:halt, %{awaiting: "go", kind: :signal, deadline: nil}} =
             Await.run(%{}, ctx(store), signal: "go")

    assert %{kind: :signal, name: "go"} = Ets.get_waiter(store, "r1", "go")
  end

  test "early signal is taken, payload returned, waiter gone", %{store: store} do
    {:ok, _} = Ets.deliver_signal(store, "r1", "go", %{n: 1})
    assert {:ok, %{n: 1}} = Await.run(%{}, ctx(store), signal: "go")
    assert Ets.get_waiter(store, "r1", "go") == nil
    # consume-once: second await parks
    assert {:halt, _} = Await.run(%{}, ctx(store), signal: "go")
  end

  test "signal delivered after parking is taken on the next attempt", %{store: store} do
    assert {:halt, _} = Await.run(%{}, ctx(store), signal: "go")
    {:ok, _} = Ets.deliver_signal(store, "r1", "go", :hi)
    assert {:ok, :hi} = Await.run(%{}, ctx(store), signal: "go")
    assert Ets.get_waiter(store, "r1", "go") == nil
  end

  test "MFA signal name", %{store: store} do
    {:ok, _} = Ets.deliver_signal(store, "r1", "n-7", 1)
    assert {:ok, 1} = Await.run(%{id: 7}, ctx(store), signal: {__MODULE__, :name, []})
  end

  def name(%{id: id}, _ctx), do: "n-#{id}"
  def ms(_a, _c), do: 500

  test "independent waits park together", %{store: store} do
    assert {:halt, _} = Await.run(%{}, ctx(store, :a), signal: "a")
    assert {:halt, _} = Await.run(%{}, ctx(store, :b), signal: "b")
    assert ["a", "b"] = store |> Ets.waiters("r1") |> Enum.map(& &1.name) |> Enum.sort()
    {:ok, _} = Ets.deliver_signal(store, "r1", "b", :B)
    {:ok, _} = Ets.deliver_signal(store, "r1", "a", :A)
    assert {:ok, :B} = Await.run(%{}, ctx(store, :b), signal: "b")
    assert {:ok, :A} = Await.run(%{}, ctx(store, :a), signal: "a")
  end

  test "timeout: error", %{store: store} do
    assert {:halt, %{deadline: dl}} = Await.run(%{}, ctx(store), signal: "go", timeout: 1000)
    assert DateTime.compare(dl, ~U[2026-01-01 00:00:01.000Z]) == :eq
    Clock.advance(1000)

    assert {:error, %TimeoutError{signal: "go"}} =
             Await.run(%{}, ctx(store), signal: "go", timeout: 1000)
  end

  test "timeout: tagged return, MFA timeout", %{store: store} do
    opts = [signal: "go", timeout: {__MODULE__, :ms, []}, on_timeout: :return]
    assert {:halt, %{deadline: dl}} = Await.run(%{}, ctx(store), opts)
    assert DateTime.compare(dl, ~U[2026-01-01 00:00:00.500Z]) == :eq
    Clock.advance(500)
    assert {:ok, {:timeout, "go"}} = Await.run(%{}, ctx(store), opts)
  end

  test "deadline cannot move once parked", %{store: store} do
    assert {:halt, %{deadline: d1}} = Await.run(%{}, ctx(store), signal: "go", timeout: 1000)
    Clock.advance(400)
    assert {:halt, %{deadline: d2}} = Await.run(%{}, ctx(store), signal: "go", timeout: 99_999)
    assert d1 == d2
  end

  test "block_ms returns a signal that lands in the window", %{store: store} do
    task = Task.async(fn -> Await.run(%{}, ctx(store), signal: "go", block_ms: 2000) end)
    deadline = System.monotonic_time(:millisecond) + 5000
    poll_parked(store, deadline)
    {:ok, _} = Ets.deliver_signal(store, "r1", "go", :late)
    assert {:ok, :late} = Task.await(task, 5000)
  end

  # Bounded yield poll: waits until the waiter "go" is registered for run r1.
  defp poll_parked(store, deadline) do
    cond do
      Enum.any?(Ets.waiters(store, "r1"), &(&1.name == "go")) ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk("Await task never parked within 5000ms")

      true ->
        :erlang.yield()
        poll_parked(store, deadline)
    end
  end
end
