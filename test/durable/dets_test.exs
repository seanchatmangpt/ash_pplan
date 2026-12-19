defmodule AshPPlan.Reactor.Durable.DetsTest do
  @moduledoc """
  Court for `AshPPlan.Reactor.Durable.Store.Dets` path-lock daemon resilience and lock-table
  invariants (`dets-lock-resilience`).

  Chicago discipline: real DETS files, real BEAM processes, real `:kill` exits, zero mocks.
  `async: false` because this court intentionally kills the node-local `PathLock` owner,
  supervisor, and ETS table to prove recovery and zero orphan-daemon leaks.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AshPPlan.Reactor.Durable.Store.Dets

  @lock_table AshPPlan.Reactor.Durable.Store.Dets.PathLock
  @lock_sup AshPPlan.Reactor.Durable.Store.Dets.PathLock.Supervisor
  @lock_primary AshPPlan.Reactor.Durable.Store.Dets.PathLock.Primary
  @lock_heir AshPPlan.Reactor.Durable.Store.Dets.PathLock.Heir

  setup do
    Process.flag(:trap_exit, true)

    path =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_dets_lock_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
      )

    on_exit(fn -> File.rm(path) end)
    %{path: path}
  end

  test "lock table survives repeated hard kills of its ETS owner via supervised mutual-heir handoff",
       %{path: path} do
    {:ok, s1} = Dets.start_link(path: path)
    {:ok, _} = Dets.start_run(s1, %{id: "r1", model: :m, bindings: %{ok: true}})

    assert :ets.whereis(@lock_table) != :undefined
    assert is_pid(Process.whereis(@lock_sup))

    last_killed =
      Enum.reduce(1..5, nil, fn round, previous_owner ->
        # After the previous kill, owner and heir must both be live, distinct, and neither
        # may be the process killed last round (a stale heir would equal it).
        assert {:ok, owner, heir} = await_pair(previous_owner, 3_000),
               "round #{round}: no live distinct owner/heir pair"

        assert owner != heir
        assert heir != previous_owner

        ref = Process.monitor(owner)
        Process.exit(owner, :kill)
        assert_receive {:DOWN, ^ref, :process, ^owner, :killed}, 2_000

        # Table and active lock entry survive the owner's untrappable kill without dropping slots.
        assert :ets.whereis(@lock_table) != :undefined

        assert {:error, {:path_in_use, _}} = Dets.start_link(path: path),
               "round #{round}: second open was not refused after killing PathLock owner"

        owner
      end)

    # Supervisor restarts killed keepers and re-establishes mutual heir protection.
    assert {:ok, final_owner, final_heir} = await_pair(last_killed, 3_000),
           "final: no live distinct owner/heir pair after last kill"

    assert final_owner != final_heir
    assert Dets.get_run(s1, "r1").id == "r1"

    GenServer.stop(s1, :normal)

    {:ok, s2} = Dets.start_link(path: path)
    assert Dets.get_run(s2, "r1").bindings == %{ok: true}
    GenServer.stop(s2, :normal)
  end

  test "explicit PathLock ETS deletion and supervisor kill rehydrate active locks from live DETS tables",
       %{path: path} do
    {:ok, s1} = Dets.start_link(path: path)
    {:ok, _} = Dets.start_run(s1, %{id: "r-rehydrate", model: :m, bindings: %{}})

    # Case A: direct deletion of the named ETS table while supervisor stays up.
    :ets.delete(@lock_table)
    assert :ets.whereis(@lock_table) == :undefined

    assert {:error, {:path_in_use, _}} = Dets.start_link(path: path)
    assert :ets.whereis(@lock_table) != :undefined

    # Case B: hard kill of the PathLock supervisor tree itself while s1 remains open.
    capture_log(fn ->
      kill_lock_supervisor_tree()
    end)

    assert {:error, {:path_in_use, _}} = Dets.start_link(path: path)
    assert is_pid(Process.whereis(@lock_sup))
    assert {:ok, _owner, _heir} = await_pair(nil, 3_000)

    # Once s1 stops cleanly, its path lock releases and a fresh store opens cleanly.
    GenServer.stop(s1, :normal)
    {:ok, s2} = Dets.start_link(path: path)
    assert Dets.get_run(s2, "r-rehydrate").id == "r-rehydrate"
    GenServer.stop(s2, :normal)
  end

  test "ephemeral caller exit does not destroy PathLock or kill the lock daemon", %{path: path} do
    teardown_lock_daemon()
    me = self()

    caller =
      spawn(fn ->
        {:ok, s} = Dets.start_link(path: path)
        {:ok, _} = Dets.start_run(s, %{id: "ephemeral", model: :m, bindings: %{}})
        GenServer.stop(s, :normal)
        send(me, :caller_done)
        exit(:shutdown)
      end)

    ref = Process.monitor(caller)
    assert_receive :caller_done, 5_000
    assert_receive {:DOWN, ^ref, :process, ^caller, :shutdown}, 5_000

    assert :ets.whereis(@lock_table) != :undefined
    assert is_pid(Process.whereis(@lock_sup))
    assert is_pid(Process.whereis(@lock_primary))
    assert is_pid(Process.whereis(@lock_heir))

    {:ok, s2} = Dets.start_link(path: path)
    assert Dets.get_run(s2, "ephemeral").id == "ephemeral"
    GenServer.stop(s2, :normal)
  end

  @tag :slow
  test "concurrent cold-start open burst spawns exactly one supervised pair with zero orphan daemons",
       %{path: base_path} do
    teardown_lock_daemon()

    assert wait_until(
             fn ->
               Enum.all?([@lock_sup, @lock_primary, @lock_heir], &(Process.whereis(&1) == nil))
             end,
             2_000
           ),
           "lock daemon names still registered after teardown"

    before_pids = MapSet.new(Process.list())
    me = self()

    paths =
      for i <- 1..16 do
        p = "#{base_path}.cold_#{i}"
        on_exit(fn -> File.rm(p) end)
        p
      end

    racers =
      for p <- paths do
        spawn(fn ->
          {:ok, s} = Dets.start_link(path: p)
          GenServer.stop(s, :normal)
          send(me, {:cold_done, self()})
        end)
      end

    for r <- racers do
      ref = Process.monitor(r)
      assert_receive {:cold_done, ^r}, 10_000
      assert_receive {:DOWN, ^ref, :process, ^r, _}, 5_000
    end

    # settle: poll until the daemon trio is registered and no sleeping stragglers remain
    # (or the budget lapses, in which case the assertions below report the real state)
    wait_until(
      fn ->
        {exp, lk} = sleeping_leaks(before_pids)
        MapSet.size(exp) == 3 and lk == []
      end,
      2_000
    )

    {expected_lock_pids, leaked} = sleeping_leaks(before_pids)

    assert MapSet.size(expected_lock_pids) == 3

    assert leaked == [],
           "concurrent ensure_lock_daemon leaked sleeping daemon processes: #{inspect(leaked)}"
  end

  test "dead-owner ABA takeover admits one winner and failed open never deletes live owner's lock",
       %{path: path} do
    # Ensure daemon is up and seed a genuinely dead PID slot at the expanded charlist path.
    {:ok, seed} = Dets.start_link(path: path)
    GenServer.stop(seed, :normal)

    dead_pid = spawn(fn -> :ok end)
    ref = Process.monitor(dead_pid)
    assert_receive {:DOWN, ^ref, :process, ^dead_pid, _}, 1_000

    expanded = path |> Path.expand() |> to_charlist()
    true = :ets.insert(@lock_table, {expanded, dead_pid, System.monotonic_time()})

    me = self()

    racers =
      for _ <- 1..16 do
        spawn(fn ->
          Process.flag(:trap_exit, true)

          case Dets.start_link(path: path) do
            {:ok, pid} ->
              send(me, {:takeover_racer, {:ok, pid}})

              receive do
                :release -> :ok
              end

            err ->
              send(me, {:takeover_racer, err})
          end
        end)
      end

    results =
      for _ <- 1..16 do
        assert_receive {:takeover_racer, res}, 10_000
        res
      end

    winners = Enum.filter(results, &match?({:ok, pid} when is_pid(pid), &1))
    losers = results -- winners

    assert [{:ok, winner}] = winners
    assert length(losers) == 15
    assert Enum.all?(losers, &match?({:error, {:path_in_use, _}}, &1))

    # Slot in PathLock retains the 3-tuple `{charlist_path, winner_pid, tick}` shape.
    assert [{^expanded, ^winner, tick}] = :ets.lookup(@lock_table, expanded)
    assert is_integer(tick)

    GenServer.stop(winner, :normal)
    Enum.each(racers, &send(&1, :release))
  end

  describe "await_pair falsifiers (real ETS tables)" do
    test "accepts a live distinct owner/heir pair" do
      heir = spawn_link_parked()
      tab = :ets.new(:pair_ok, [:public, {:heir, heir, :handoff}])
      assert {:ok, owner, ^heir} = await_pair(nil, 100, tab)
      assert owner == self()
    end

    test "a heir that died after binding is refused with the exact reason" do
      heir = spawn(fn -> Process.sleep(:infinity) end)
      tab = :ets.new(:pair_dead, [:public, {:heir, heir, :handoff}])
      assert {:ok, _owner, ^heir} = await_pair(nil, 100, tab)
      ref = Process.monitor(heir)
      Process.exit(heir, :kill)
      assert_receive {:DOWN, ^ref, :process, ^heir, :killed}, 1_000
      assert {:error, {:heir_dead, ^heir}} = await_pair(nil, 20, tab)
    end

    test "refuses a table with no heir" do
      tab = :ets.new(:pair_none, [:public])
      assert {:error, :heir_none} = await_pair(nil, 20, tab)
    end

    test "refuses a live heir equal to the excluded previous owner" do
      heir = spawn_link_parked()
      tab = :ets.new(:pair_prev, [:public, {:heir, heir, :handoff}])
      assert {:error, {:heir_is_previous_owner, ^heir}} = await_pair(heir, 20, tab)
    end
  end

  defp spawn_link_parked do
    pid =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    on_exit(fn -> send(pid, :stop) end)
    pid
  end

  defp teardown_lock_daemon do
    if sup = Process.whereis(@lock_sup) do
      try do
        Supervisor.stop(sup, :shutdown, 2_000)
      catch
        :exit, _ -> :ok
      end
    end

    kill_lock_supervisor_tree()
  end

  defp kill_lock_supervisor_tree do
    if sup = Process.whereis(@lock_sup) do
      ref = Process.monitor(sup)
      Process.exit(sup, :kill)
      assert_receive {:DOWN, ^ref, :process, ^sup, _}, 2_000
    end

    for name <- [@lock_primary, @lock_heir] do
      if pid = Process.whereis(name) do
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)
        assert_receive {:DOWN, ^ref, :process, ^pid, _}, 2_000
      end
    end

    if :ets.whereis(@lock_table) != :undefined do
      try do
        :ets.delete(@lock_table)
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  # Deadline-bounded poll of `tab` until owner and heir are both live, distinct pids and
  # neither equals `excluded` (the previously killed owner, or nil). Returns
  # `{:ok, owner, heir}` or `{:error, reason}` carrying the last observed rejection.
  defp await_pair(excluded, timeout_ms, tab \\ @lock_table) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_pair(tab, excluded, deadline)
  end

  defp do_await_pair(tab, excluded, deadline) do
    case classify_pair(tab, excluded) do
      {:ok, _, _} = ok ->
        ok

      {:error, _reason} = err ->
        if System.monotonic_time(:millisecond) >= deadline do
          err
        else
          poll_step()
          do_await_pair(tab, excluded, deadline)
        end
    end
  end

  defp classify_pair(tab, excluded) do
    owner = :ets.info(tab, :owner)
    heir = :ets.info(tab, :heir)

    cond do
      not is_pid(owner) -> {:error, {:owner_missing, owner}}
      not Process.alive?(owner) -> {:error, {:owner_dead, owner}}
      owner == excluded -> {:error, {:owner_is_previous, owner}}
      heir == :none -> {:error, :heir_none}
      not is_pid(heir) -> {:error, {:heir_missing, heir}}
      not Process.alive?(heir) -> {:error, {:heir_dead, heir}}
      heir == excluded -> {:error, {:heir_is_previous_owner, heir}}
      heir == owner -> {:error, {:heir_is_owner, heir}}
      true -> {:ok, owner, heir}
    end
  end

  # Deadline-bounded poll on an observable; true when fun.() turns truthy within budget.
  defp wait_until(fun, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        poll_step()
        do_wait_until(fun, deadline)
    end
  end

  # The only sleep in this file: one scheduler-yield step inside the audited poll.
  defp poll_step do
    # SLEEP-CLASS: POLL-STEP
    Process.sleep(5)
  end

  defp sleeping_leaks(before_pids) do
    expected =
      [@lock_sup, @lock_primary, @lock_heir]
      |> Enum.map(&Process.whereis/1)
      |> Enum.filter(&is_pid/1)
      |> MapSet.new()

    leaked =
      MapSet.new(Process.list())
      |> MapSet.difference(before_pids)
      |> MapSet.difference(expected)
      |> Enum.filter(fn pid ->
        case Process.info(pid, :current_function) do
          {:current_function, {Process, :sleep, _}} -> true
          {:current_function, {:timer, :sleep, _}} -> true
          _ -> false
        end
      end)

    {expected, leaked}
  end
end

defmodule AshPPlan.Reactor.Durable.EngineLeaseTest do
  @moduledoc """
  Court (P2 claim lease persistence): the lease lives ON the record (`lease_ms`/`lease_until`
  persisted at claim), so a store restart cannot invent or drop a lease. `claimable?` and the
  engine's `held?` read the record; a claimed record with a nil lease fails CLOSED. The engine's
  pre/post-run `renew_claim/4` CAS heartbeat converts a stolen claim into a typed
  `{:error, {:claim_stolen, run_id}}`.

  Anti-vacuity: a store that does not persist the lease fails `claim_persists_lease`; an engine
  that skips the post-run CAS answers the old outcome instead of `{:error, {:claim_stolen, _}}`.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  Code.require_file("lane_b_fixture.exs", __DIR__)

  alias AshPPlan.Durable.LaneBFx
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Store.Ets}

  setup do
    LaneBFx.install_adapter!()
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    name = :"fx_#{System.unique_integer([:positive])}"
    {:ok, _} = AshPPlan.Test.Effects.start_link(name: name)
    {:ok, store} = Ets.start_link()
    {:ok, store: store, fx: name}
  end

  defp start(store, id, fx, opts) do
    {:ok, rec} = Engine.start(store, LaneBFx.attrs(id, fx, opts))
    rec
  end

  test "claim persists lease_ms and lease_until on the record", %{store: s} do
    t0 = Clock.now()
    {:ok, _} = Ets.start_run(s, %{id: "r1"})
    {:ok, r} = Ets.claim(s, "r1", :a, 1000, t0)
    assert r.lease_ms == 1000
    assert r.lease_until == Clock.add(t0, 1000)
    assert Ets.get_run(s, "r1").lease_until == Clock.add(t0, 1000)
  end

  test "release_claim clears the claim and the lease", %{store: s} do
    t0 = Clock.now()
    {:ok, _} = Ets.start_run(s, %{id: "r2"})
    {:ok, _} = Ets.claim(s, "r2", :a, 1000, t0)
    assert :ok = Ets.release_claim(s, "r2", :a)
    r = Ets.get_run(s, "r2")
    assert r.claimed_by == nil and r.claimed_at == nil
    assert r.lease_ms == nil and r.lease_until == nil
  end

  test "renew_claim is a holder-only CAS; foreign or missing claim is :taken", %{store: s} do
    t0 = Clock.now()
    {:ok, _} = Ets.start_run(s, %{id: "r3"})
    {:ok, _} = Ets.claim(s, "r3", :a, 1000, t0)

    assert {:ok, r} = Ets.renew_claim(s, "r3", :a, 120_000)
    assert r.lease_ms == 120_000
    assert DateTime.compare(r.lease_until, Clock.add(t0, 1000)) == :gt

    assert :taken = Ets.renew_claim(s, "r3", :b, 120_000)
    assert :taken = Ets.renew_claim(s, "missing", :a, 120_000)
    assert Ets.get_run(s, "r3").lease_ms == 120_000
  end

  test "held? is lease-based; a claimed record with a nil lease fails CLOSED", %{store: s} do
    t0 = Clock.now()
    {:ok, _} = Ets.start_run(s, %{id: "r4", claimed_at: t0, claimed_by: :ghost})

    base = Ets.get_run(s, "r4")
    assert Engine.runnable?(s, base, t0) == false

    # nil lease: held forever, even a day later (fail closed)
    assert Engine.runnable?(s, base, Clock.add(t0, 86_400_000)) == false

    # a persisted lease lapses: held inside, runnable after.
    # The nil-lease claim above is held FOREVER for other claimers (fail
    # closed), so the lease gets set by the SAME claimer's re-entry — the
    # one path claimable? admits through a held claim.
    {:ok, _} = Ets.claim(s, "r4", :ghost, 1000, t0)
    held = Ets.get_run(s, "r4")
    assert Engine.runnable?(s, held, Clock.add(t0, 500)) == false
    assert Engine.runnable?(s, held, Clock.add(t0, 1000)) == true
  end

  @tag :slow
  test "an attempt whose claim is stolen mid-run returns {:error, {:claim_stolen, id}}", %{
    store: s,
    fx: fx
  } do
    start(s, "r5", fx, extra: %{execute: [sleep: 200]})

    # the attempt runs in a task; while `execute` sleeps, the lapsed lease is stolen
    attempt = Task.async(fn -> Engine.attempt(s, "r5", claimer: "victim", lease_ms: 1000) end)

    wait_until(fn -> AshPPlan.Test.Effects.count(fx, :select) == 1 end)
    Clock.advance(60_000)
    {:ok, _} = Ets.claim(s, "r5", :hijacker, 60_000, Clock.now())

    assert {:error, {:claim_stolen, "r5"}} = Task.await(attempt)
    assert Ets.get_run(s, "r5").claimed_by == :hijacker
  end

  # Bounded poll on a real observable (no fixed-sleep coordination)
  defp wait_until(fun, deadline \\ System.monotonic_time(:millisecond) + 2_000) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) < deadline ->
        # SLEEP-CLASS: POLL-STEP (bounded poll on a real observable)
        Process.sleep(10)
        wait_until(fun, deadline)

      true ->
        flunk("condition never held within budget")
    end
  end
end

defmodule AshPPlan.Reactor.Durable.ErrorPathHardeningTest do
  @moduledoc """
  Court: error paths of the durable ledger engine (`Engine`, `Status`, `Unwind`, `Store.Ets`).

  Covered: a signal for a run that does not exist (including any non-binary run id) is a typed
  error, not a stored orphan; non-binary run ids are typed refusals across the engine surface;
  a checkpoint whose stored `impl` snapshot is corrupt is reported unresolved, not crashed;
  a second failed rollback on an already-`:unwind_blocked` run records its FRESH error over
  the stale one (the `unwind_blocked` self-transition).

  Anti-vacuity mutations: revert `Engine.signal/5`'s existence check — the orphan-signal
  tests fail (a row is stored for a missing run); drop `unwind_blocked -> unwind_blocked`
  from `Status`'s allowed map — the fresh-error test fails with the stale error instead.

  Real `Store.Ets`, real Reactor steps, real Agents, no mocks.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.Reactor.Durable.{Clock, Engine, Key, Unwind}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.Effects
  alias AshPPlan.Realization
  alias AshPPlan.Workflow.Model

  @fx :errpath_fx_effects
  @state :errpath_fx_state
  @id_key AshPPlan.Reactor.context_key()

  defmodule Fx do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      effects = Keyword.fetch!(opts, :effects)
      effect = Keyword.fetch!(opts, :effect)

      case Effects.run(effects, effect) do
        {:ok, n} ->
          if ms = opts[:sleep], do: Process.sleep(ms)
          {:ok, {effect, n}}

        {:error, _} = err ->
          err
      end
    end

    @impl true
    def undo(value, _args, context, opts) do
      state = Keyword.fetch!(opts, :state)
      effect = Keyword.fetch!(opts, :effect)

      if reason = Agent.get(state, & &1.undo_error) do
        {:error, reason}
      else
        Agent.update(state, fn s ->
          %{s | order: s.order ++ [effect], identity: Map.get(context, :ash_pplan_workflow)}
        end)

        _ = value
        AshPPlan.Test.Effects.record(Keyword.fetch!(opts, :effects), {:undo, effect})
        :ok
      end
    end
  end

  defmodule Adapter do
    @moduledoc false
    @behaviour AshPPlan.Reactor.Adapter
    alias AshPPlan.Reactor.Durable.Steps

    @impl true
    def id, do: :errpath_fx
    @impl true
    def available?, do: true
    @impl true
    def ops, do: [:file_write, :human_approve]

    @impl true
    def step(op, options) do
      table = %{
        file_write: {Fx, []},
        human_approve: {Steps.Await, [signal: "go", timeout: nil]}
      }

      AshPPlan.Reactor.Adapter.resolve(__MODULE__, table, op, options)
    end
  end

  setup do
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), :errpath_fx, Adapter)
    )

    on_exit(fn -> Application.put_env(:ash_pplan, :extra_adapters, previous) end)

    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    {:ok, _} = Effects.start_link(name: @fx)

    {:ok, _} =
      Agent.start_link(fn -> %{order: [], undo_error: nil, identity: nil} end, name: @state)

    {:ok, store} = Ets.start_link()
    {:ok, store: store}
  end

  defp attrs(id, tasks) do
    task_specs =
      tasks
      |> Enum.with_index()
      |> Enum.map(fn {{tid, cap, _op, _o}, i} ->
        base = [id: tid, capability: cap, authority: :construct]

        if i == 0 do
          base
        else
          base ++ [after: [elem(Enum.at(tasks, i - 1), 0)]]
        end
      end)

    {:ok, model} = Model.new(name: "errpath-#{id}", goal: "g", tasks: task_specs)

    bindings =
      Map.new(tasks, fn {tid, cap, op, extra} ->
        {tid,
         %Realization{
           capability: cap,
           provider: :errpath_fx,
           binding: %{adapter: :errpath_fx, op: op},
           options: [effects: @fx, state: @state, effect: tid] ++ extra
         }}
      end)

    %{id: id, model: model, bindings: bindings, inputs: %{input: %{}}, context: %{}, parent: nil}
  end

  defp spine(id, tail),
    do:
      attrs(
        id,
        [{:a, "File.Write", :file_write, []}, {:b, "File.Write", :file_write, []}] ++ tail
      )

  defp parked(id),
    do: spine(id, [{:wait, "Human.Approve", :human_approve, []}])

  defp undo_err(reason), do: Agent.update(@state, &%{&1 | undo_error: reason})

  # -- signals for runs that do not exist ------------------------------------------------------

  test "a signal for an unknown run is a typed error and stores no orphan row", %{store: s} do
    assert {:error, :no_such_run} = Engine.signal(s, "ghost", "go", :x)
    assert {:error, :no_such_run} = Engine.signal(s, 42, "go", :x)
    assert {:error, :no_such_run} = Engine.signal(s, nil, "go", :x)
    assert Ets.signals(s, "ghost") == []
    assert Ets.signals(s, 42) == []
  end

  test "a signal to an existing run is unchanged", %{store: s} do
    {:ok, _} = Engine.start(s, parked("sig1"))
    assert {:ok, %AshPPlan.Reactor.Durable.Signal{}} = Engine.signal(s, "sig1", "go", :x)
    assert [%{name: "go"}] = Ets.signals(s, "sig1")
  end

  # -- non-binary run ids ----------------------------------------------------------------------

  test "non-binary run ids are typed refusals across the engine surface", %{store: s} do
    {:ok, _} = Engine.start(s, parked("nb1"))
    assert Engine.attempt(s, 42) == :not_found
    assert {:error, :no_such_run} = Engine.cancel(s, nil)
    assert Engine.wake(s, 42) == :not_found
    assert {:error, [{:no_such_run, 42}]} = Unwind.run(s, 42)
  end

  # -- corrupt checkpoint payloads -------------------------------------------------------------

  test "a corrupt impl snapshot is reported unresolved, not crashed", %{store: s} do
    id = "corrupt-impl"
    ctx = %{@id_key => %{subject: "ni:///sha-512;court", workflow: :court}}
    {:ok, _} = Ets.start_run(s, %{id: id, context: ctx})

    assert {:ok, _} =
             Ets.record(s, id, Key.for_name(:corrupt), "corrupt", :out, %{
               impl: {:bogus_tuple, 1},
               args: %{}
             })

    assert {:ok, ["corrupt"]} = Unwind.run(s, id)
  end

  test "a corrupt non-map args payload fails that undo and leaves the checkpoint standing", %{
    store: s
  } do
    id = "corrupt-args"
    ctx = %{@id_key => %{subject: "ni:///sha-512;court", workflow: :court}}
    {:ok, _} = Ets.start_run(s, %{id: id, context: ctx})

    impl =
      {AshPPlan.Reactor.Durable.ErrorPathHardeningTest.Fx,
       [effects: @fx, state: @state, effect: :x]}

    {:ok, _} =
      Ets.record(s, id, Key.for_name(:badargs), Key.label(:badargs), :out, %{
        impl: impl,
        args: "not-a-map"
      })

    # the corrupt args reach the undo; the undo's own verdict decides, nothing crashes
    assert {:ok, []} = Unwind.run(s, id)
    assert Ets.standing(s, id) == []

    undo_err({:undo_refused, :badargs})

    {:ok, cp} =
      Ets.record(s, id, Key.for_name(:badargs2), Key.label(:badargs2), :out, %{
        impl: impl,
        args: "not-a-map"
      })

    assert cp != nil
    assert {:error, [{:undo_failed, _, {:undo_refused, :badargs}}]} = Unwind.run(s, id)
  end

  # -- second rollback failure on an already-blocked run ---------------------------------------

  test "a second failed rollback records its fresh error over the stale one", %{store: s} do
    {:ok, _} = Engine.start(s, parked("fresh-err"))
    assert {:parked, _} = Engine.attempt(s, "fresh-err")
    {:ok, _} = Engine.cancel(s, "fresh-err")

    undo_err({:undo_refused, :first})

    assert {:failed, [{:undo_failed, _, {:undo_refused, :first}} | _]} =
             Engine.attempt(s, "fresh-err")

    assert %{status: :unwind_blocked, error: first_error} = Engine.fetch(s, "fresh-err")
    assert Enum.any?(first_error, &match?({:undo_failed, _, {:undo_refused, :first}}, &1))

    undo_err({:undo_refused, :second})

    assert {:failed, [{:undo_failed, _, {:undo_refused, :second}} | _]} =
             Engine.attempt(s, "fresh-err")

    assert %{status: :unwind_blocked, error: second_error} = Engine.fetch(s, "fresh-err")
    assert Enum.any?(second_error, &match?({:undo_failed, _, {:undo_refused, :second}}, &1))
  end
end

defmodule AshPPlan.Reactor.Durable.ExtraClaimTest do
  @moduledoc """
  Court (magma-derived): claim and lease semantics at the Engine seam.

  Four concurrent attempts with distinct claimers run each step once; a lapsed lease is taken over
  and replays; the same claimer re-enters its own live claim; a nil claimer never re-enters (it
  is taken even by itself); a claim is released only after the outcome is written; parallel branches
  stay independent and replay returns identical values.

  Real Engine, `Store.Ets`, Reactor, test `Clock`. Anti-vacuity mutation (run manually): make
  `Ets.claim/5` treat a nil claimer as re-entrant -> the nil-claimer test fails; drop the claim call
  in `Engine.claim_and_run/4` -> the concurrent test counts > 1 per step.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.{Clock, Engine}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{Effects, ExtraFx}

  setup do
    ExtraFx.install_adapter!()
    Clock.use_test_clock(~U[2026-01-01 00:00:00Z])
    on_exit(&Clock.reset/0)
    fx = :"fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)
    {:ok, store} = Ets.start_link()
    {:ok, store: store, fx: fx}
  end

  defp start(store, id, fx, extra \\ %{}),
    do: {:ok, _} = Engine.start(store, ExtraFx.attrs(id, fx, extra))

  @once %{root: 1, left: 1, right: 1, join: 1}

  test "four concurrent attempts with distinct claimers run each step once", %{store: s, fx: fx} do
    start(s, "c1", fx)

    outcomes =
      1..4
      |> Enum.map(fn n -> Task.async(fn -> Engine.attempt(s, "c1", claimer: {:w, n}) end) end)
      |> Task.await_many(15_000)

    assert Enum.count(outcomes, &match?({:completed, _}, &1)) == 1
    assert Enum.all?(outcomes, &(match?({:completed, _}, &1) or &1 in [:taken, :ended]))
    assert Effects.all(fx) == @once
    assert Engine.fetch(s, "c1").claimed_by == nil
  end

  test "a lapsed lease is taken over and the new attempt replays rather than repeats",
       %{store: s, fx: fx} do
    start(s, "c2", fx)
    {:ok, _} = Ets.claim(s, "c2", :ghost, 1_000, Clock.now())
    assert Engine.attempt(s, "c2", claimer: :new) == :taken
    Clock.advance(1_001)
    assert {:completed, _} = Engine.attempt(s, "c2", claimer: :new)
    assert Effects.all(fx) == @once
  end

  test "the same claimer re-enters its own live claim", %{store: s, fx: fx} do
    start(s, "c3", fx)
    {:ok, _} = Ets.claim(s, "c3", :me, 30_000, Clock.now())
    assert {:completed, _} = Engine.attempt(s, "c3", claimer: :me)
    assert Effects.all(fx) == @once
  end

  test "a nil claimer never re-enters, even its own claim", %{store: s, fx: fx} do
    start(s, "c4", fx)
    {:ok, _} = Ets.claim(s, "c4", nil, 30_000, Clock.now())
    assert Engine.attempt(s, "c4", claimer: nil) == :taken
    assert Engine.attempt(s, "c4", claimer: :someone) == :taken
    assert Effects.all(fx) == %{}
    Clock.advance(30_000)
    assert {:completed, _} = Engine.attempt(s, "c4", claimer: :someone)
  end

  test "a failed attempt releases its claim so the next attempt can run", %{store: s, fx: fx} do
    start(s, "c5", fx)
    Effects.fail_after(fx, :join, 0)
    outcome = Engine.attempt(s, "c5", claimer: :a)
    assert match?({:failed, _}, outcome) or match?({:rolled_back, :failed}, outcome)
    assert Engine.fetch(s, "c5").claimed_by == nil
    assert Engine.attempt(s, "c5", claimer: :b) in [:ended, {:rolled_back, :failed}]
  end
end
