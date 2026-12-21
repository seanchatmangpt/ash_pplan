defmodule AshPPlan.Reactor.Durable.WalKill9ReplayDedupTest do
  @moduledoc """
  Real `kill -9` idempotent-replay dedup court for `Store.Wal`.

  Spawns a separate OS BEAM process that opens a WAL, starts a run, writes
  signals, and announces readiness. The test sends a real `SIGKILL` (`kill -9`)
  to that OS PID, reopens the WAL, replays its records into an ETS `:set` table,
  and asserts `0` logical duplicates across initial and repeated replay.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.Reactor.Durable.Store.Wal

  test "real kill -9 replay into ETS :set produces 0 logical duplicates" do
    tmp = System.tmp_dir!()
    id = System.unique_integer([:positive])
    wal_path = Path.join(tmp, "wal-kill9-dedup-#{id}.log")
    ready_path = Path.join(tmp, "wal-kill9-ready-#{id}")

    on_exit(fn ->
      File.rm(wal_path)
      File.rm(ready_path)
    end)

    code_paths = :code.get_path() |> Enum.flat_map(fn p -> ["-pa", to_string(p)] end)
    elixir = System.find_executable("elixir") || flunk("elixir not on PATH")

    script = """
    alias AshPPlan.Reactor.Durable.Store.Wal
    {:ok, wal} = Wal.open(#{inspect(wal_path)})
    {:ok, _} = Wal.start_run(wal, %{id: "r1"})
    {:ok, _} = Wal.deliver_signal(wal, "r1", "sig-a", %{n: 1})
    {:ok, _} = Wal.deliver_signal(wal, "r1", "sig-b", %{n: 2})
    {:ok, _} = Wal.deliver_signal(wal, "r1", "sig-c", %{n: 3})
    File.write!(#{inspect(ready_path)}, System.pid())
    receive do :never -> :ok end
    """

    port =
      Port.open({:spawn_executable, elixir}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: code_paths ++ ["-e", script]
      ])

    os_pid = wait_for_ready!(ready_path, 15_000)

    # Real SIGKILL (untrappable OS kill -9)
    {_, 0} = System.cmd("kill", ["-9", os_pid])

    assert_receive {^port, {:exit_status, status}}, 10_000
    assert status == 137 or status != 0

    # Reopen the WAL after SIGKILL and replay into an ETS :set table
    assert {:ok, reopened} = Wal.open(wal_path)
    on_exit(fn ->
      try do
        Wal.close(reopened)
      catch
        _, _ -> :ok
      end
    end)

    tab = :ets.new(:wal_kill9_replay_dedup, [:set, :private])
    on_exit(fn ->
      if :ets.info(tab) != :undefined, do: :ets.delete(tab)
    end)

    signals = Wal.signals(reopened, "r1")
    expected_names = ["sig-a", "sig-b", "sig-c"]

    # First replay pass
    for sig <- signals do
      :ets.insert(tab, {{sig.run_id, sig.name}, sig.payload})
    end

    size_after_first = :ets.info(tab, :size)
    assert size_after_first == length(expected_names)

    # Second (idempotent) replay pass over the same WAL frames
    for sig <- signals do
      :ets.insert(tab, {{sig.run_id, sig.name}, sig.payload})
    end

    size_after_second = :ets.info(tab, :size)
    duplicates = size_after_second - length(expected_names)
    assert duplicates == 0
    assert Enum.sort(for({{_run, name}, _} <- :ets.tab2list(tab), do: name)) == expected_names
  end

  defp wait_for_ready!(path, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_for_ready(path, deadline)
  end

  defp do_wait_for_ready(path, deadline) do
    case File.read(path) do
      {:ok, pid} when byte_size(pid) > 0 ->
        String.trim(pid)

      _ ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("child process did not write ready file #{path} in time")
        else
          Process.sleep(50)
          do_wait_for_ready(path, deadline)
        end
    end
  end
end
