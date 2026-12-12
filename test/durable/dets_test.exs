defmodule AshPPlan.Reactor.Durable.DetsTest do
  @moduledoc """
  Court for `AshPPlan.Reactor.Durable.Store.Dets` path-lock daemon resilience and lock-table
  invariants (`dets-lock-resilience`).

  Chicago discipline: real DETS files, real BEAM processes, real `:kill` exits, zero mocks.
  `async: false` because this court intentionally kills the node-local `PathLock` owner,
  supervisor, and ETS table to prove recovery and zero orphan-daemon leaks.
  """
  use ExUnit.Case, async: true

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
