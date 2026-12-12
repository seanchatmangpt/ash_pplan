defmodule AshPPlan.SchedulerTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Scheduler

  doctest AshPPlan.Scheduler

  setup do
    {:ok, server: start_supervised!({Scheduler, name: nil})}
  end

  test "delivers a scheduled message", %{server: server} do
    assert {:ok, id} = Scheduler.schedule({:send, self(), :fired}, 0, server: server)
    assert is_integer(id)
    assert_receive :fired, 2_000
    assert Scheduler.pending(server) == []
  end

  test "cancel prevents delivery and a second cancel is not_found", %{server: server} do
    assert {:ok, id} = Scheduler.schedule({:send, self(), :never}, 60_000, server: server)
    assert Scheduler.pending(server) == [id]
    assert :ok = Scheduler.cancel(server, id)
    assert Scheduler.pending(server) == []
    assert {:error, :not_found} = Scheduler.cancel(server, id)
    refute_received :never
  end

  test "mfa and fun jobs run in a task", %{server: server} do
    parent = self()
    assert {:ok, _} = Scheduler.schedule({Kernel, :send, [parent, :mfa]}, 0, server: server)
    assert {:ok, _} = Scheduler.schedule(fn -> send(parent, :fun) end, 0, server: server)
    assert_receive :mfa, 2_000
    assert_receive :fun, 2_000
  end

  test "invalid jobs and delays are typed refusals", %{server: server} do
    assert {:error, %{reason: :invalid_scheduler_job}} =
             Scheduler.schedule(:nope, 0, server: server)

    assert {:error, %{reason: :invalid_scheduler_delay}} =
             Scheduler.schedule({:send, self(), :x}, -1, server: server)
  end
end
