defmodule AshPPlan.Reactor.Durable.Store.BoundedCallTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Reactor.Durable.Store.Wal.Writer

  @files [
    "lib/ash_pplan/reactor/durable/store/wal.ex",
    "lib/ash_pplan/reactor/durable/store/ets.ex"
  ]

  test "no GenServer.call line in wal.ex or ets.ex uses :infinity" do
    for f <- @files do
      offenders =
        f
        |> File.read!()
        |> String.split("\n")
        |> Enum.filter(&(&1 =~ "GenServer.call" and &1 =~ ":infinity"))

      assert offenders == [], "#{f}: #{inspect(offenders)}"
    end
  end

  test "real WAL writer ack, flush and stop still work under the bound" do
    path = Path.join(System.tmp_dir!(), "bounded_call_#{System.unique_integer([:positive])}.wal")
    on_exit(fn -> File.rm(path) end)

    {:ok, pid} = Writer.start_link(path)
    assert :ok = Writer.append_ack(pid, "frame-1\n")
    assert :ok = Writer.flush(pid)
    assert :ok = Writer.flush_and_stop(pid)
    assert File.read!(path) =~ "frame-1"
  end

  test "real ETS store serves calls under the bound" do
    {:ok, s} = AshPPlan.Reactor.Durable.Store.Ets.start_link()
    assert is_list(AshPPlan.Reactor.Durable.Store.Ets.list_runs(s))
  end
end
