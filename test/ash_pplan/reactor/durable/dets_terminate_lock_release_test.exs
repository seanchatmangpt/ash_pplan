defmodule AshPPlan.Reactor.Durable.DetsTerminateLockReleaseTest do
  @moduledoc """
  A failing `:dets.sync` in terminate/2 must not crash the server's shutdown: before the change
  terminate/2 raised, so `GenServer.stop/2` exited. After it, stop returns and the same path
  reopens.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Dets

  test "terminate does not raise when sync fails, and the path reopens" do
    path =
      Path.join(System.tmp_dir!(), "dets_term_#{System.unique_integer([:positive])}.dets")

    on_exit(fn -> File.rm(path) end)

    Process.flag(:trap_exit, true)
    {:ok, pid} = Dets.start_link(path: path)

    # close the table inside the owning server so :dets.sync/1 raises ArgumentError in terminate/2
    :sys.replace_state(pid, fn %{tab: tab} = st ->
      :ok = :dets.close(tab)
      st
    end)

    GenServer.stop(pid, :normal)
    refute Process.alive?(pid)

    assert {:ok, pid2} = Dets.start_link(path: path)
    GenServer.stop(pid2, :normal)
  end
end
