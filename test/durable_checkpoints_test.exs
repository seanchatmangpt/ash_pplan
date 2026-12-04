defmodule AshPPlan.Reactor.Durable.CheckpointsTest do
  use ExUnit.Case, async: true
  alias AshPPlan.Reactor.Durable.{Checkpoints, Store.Ets}

  setup do
    {:ok, s} = Ets.start_link([])
    :ok = Checkpoints.ensure_run(Ets, s, "run-1")
    {:ok, s: s}
  end

  test "miss then put then get; second put adopts the standing value", %{s: s} do
    assert :miss = Checkpoints.get_checkpoint(Ets, s, "run-1", "k")
    assert {:ok, %{a: 1}} = Checkpoints.put_checkpoint(Ets, s, "run-1", "k", %{a: 1})
    assert {:ok, %{a: 1}} = Checkpoints.get_checkpoint(Ets, s, "run-1", "k")
    assert {:ok, %{a: 1}} = Checkpoints.put_checkpoint(Ets, s, "run-1", "k", %{a: 2})
  end

  test "ensure_run is idempotent and keys are isolated per run", %{s: s} do
    assert :ok = Checkpoints.ensure_run(Ets, s, "run-1")
    :ok = Checkpoints.ensure_run(Ets, s, "run-2")
    {:ok, _} = Checkpoints.put_checkpoint(Ets, s, "run-1", "k", 1)
    assert :miss = Checkpoints.get_checkpoint(Ets, s, "run-2", "k")
  end
end
