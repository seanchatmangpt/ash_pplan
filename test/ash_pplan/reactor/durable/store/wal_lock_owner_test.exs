defmodule AshPPlan.Reactor.Durable.Store.WalLockOwnerTest do
  @moduledoc """
  Holder-aware row-lock court for `Store.Wal`.

  Real store, real processes, real ETS index. The lock row shape pinned from `wal.ex` is
  `{{:lock, scope}, ref, stamp_ms, holder_pid}`.

    * dead holder  -> row is removed at once; the caller proceeds (no 30s age wait)
    * live holder  -> row is never robbed, even with an ancient stamp; the contender gets
      `{:error, :wal_contention}` and the holder's row is untouched (falsifier of the
      dead-holder law: same planted row, only liveness differs)
    * release      -> a normal operation leaves no lock row behind
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Wal

  setup do
    path =
      Path.join(System.tmp_dir!(), "wal-lock-owner-#{System.unique_integer([:positive])}.wal")

    {:ok, wal} = Wal.open(path)

    on_exit(fn ->
      File.rm(path)
      File.rm(path <> ".truncate.tmp")
    end)

    %{wal: wal}
  end

  test "a lock row held by a dead process is removed and the operation proceeds", %{wal: wal} do
    {pid, mref} = spawn_monitor(fn -> :ok end)
    assert_receive {:DOWN, ^mref, :process, ^pid, _}

    key = {:lock, {:run, "dead-holder"}}
    now = System.monotonic_time(:millisecond)
    assert :ets.insert_new(wal.index_table, {key, make_ref(), now, pid})

    assert {:ok, %{id: "dead-holder"}} = Wal.start_run(wal, %{id: "dead-holder", inputs: %{}})
    assert :ets.lookup(wal.index_table, key) == []
    :ok = Wal.close(wal)
  end

  # Contention wait is bounded by :wal_lock_wait_ms (50ms here); the stamp is aged by
  # writing an ancient stamp, never by waiting.
  test "a lock row held by a LIVE process is never stolen, however old its stamp", %{wal: wal} do
    previous = Application.fetch_env(:ash_pplan, :wal_lock_wait_ms)
    Application.put_env(:ash_pplan, :wal_lock_wait_ms, 50)

    on_exit(fn ->
      case previous do
        {:ok, v} -> Application.put_env(:ash_pplan, :wal_lock_wait_ms, v)
        :error -> Application.delete_env(:ash_pplan, :wal_lock_wait_ms)
      end
    end)

    parent = self()

    holder =
      spawn_link(fn ->
        send(parent, :holding)

        receive do
          :release -> :ok
        end
      end)

    assert_receive :holding

    key = {:lock, {:run, "live-holder"}}
    ancient = System.monotonic_time(:millisecond) - 3_600_000
    ref = make_ref()
    assert :ets.insert_new(wal.index_table, {key, ref, ancient, holder})

    assert {:error, :wal_contention} = Wal.start_run(wal, %{id: "live-holder", inputs: %{}})
    assert [{^key, ^ref, ^ancient, ^holder}] = :ets.lookup(wal.index_table, key)
    assert Wal.get_run(wal, "live-holder") == nil

    # once the holder is gone the same call succeeds (liveness is the only variable)
    mref = Process.monitor(holder)
    send(holder, :release)
    assert_receive {:DOWN, ^mref, :process, ^holder, _}

    assert {:ok, %{id: "live-holder"}} = Wal.start_run(wal, %{id: "live-holder", inputs: %{}})
    :ok = Wal.close(wal)
  end

  test "normal operations release their lock row", %{wal: wal} do
    {:ok, _} = Wal.start_run(wal, %{id: "rel", inputs: %{}})
    {:ok, _} = Wal.record(wal, "rel", "s1", "Step", "out", %{})

    locks = :ets.select(wal.index_table, [{{{:lock, :_}, :_, :_, :_}, [], [true]}])
    assert locks == []
    :ok = Wal.close(wal)
  end

  test "concurrent take_signal and consume_signal allow only one winner per signal", %{wal: wal} do
    now = DateTime.utc_now()
    {:ok, _} = Wal.start_run(wal, %{id: "race-sig", inputs: %{}})

    for round <- 1..10 do
      {:ok, sig} = Wal.deliver_signal(wal, "race-sig", "gate-#{round}", round)

      t1 =
        Task.async(fn ->
          Wal.take_signal(wal, "race-sig", "gate-#{round}", "s-#{round}", "S", %{}, now)
        end)

      t2 = Task.async(fn -> Wal.consume_signal(wal, sig.id, now) end)

      r1 = Task.await(t1, 5_000)
      r2 = Task.await(t2, 5_000)

      winners = Enum.count([r1, r2], &match?({:ok, _}, &1))
      assert winners == 1, "expected exactly 1 winner, got #{inspect({r1, r2})}"
    end

    :ok = Wal.close(wal)
  end
end
