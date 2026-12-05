defmodule AshPPlan.QualifiedFulfillmentCollabTest do
  @moduledoc """
  Court: the real collaborators behave as real processes. Anti-vacuity: the
  mode function drives the HTTP status (mutating it changes the assertion), the
  worker restart is observed via a changed pid and start counter.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.Test.{
    FulfillmentRobot,
    FulfillmentWorker,
    PaymentServer,
    QualifiedFulfillmentCollab
  }

  defp post(url), do: Req.post(url <> "/payments/authorize", body: "{}", retry: false)

  # Bounded deadline poll on a registered name changing from `old`; yields the scheduler
  # between observations. Returns {:ok, pid} or {:error, :timeout}.
  defp await_new_pid(name, old, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_new_pid(name, old, deadline)
  end

  defp do_await_new_pid(name, old, deadline) do
    case Process.whereis(name) do
      pid when is_pid(pid) and pid != old ->
        {:ok, pid}

      _ ->
        if System.monotonic_time(:millisecond) >= deadline do
          {:error, :timeout}
        else
          :erlang.yield()
          do_await_new_pid(name, old, deadline)
        end
    end
  end

  test "payment server returns mode-driven status and counts requests" do
    {:ok, ps} = PaymentServer.start(mode: fn n -> Enum.at([200, 402, 503], rem(n - 1, 3)) end)
    on_exit(ps.stop)
    assert {:ok, %{status: 200}} = post(ps.url)
    assert {:ok, %{status: 402}} = post(ps.url)
    assert {:ok, %{status: 503}} = post(ps.url)
    assert PaymentServer.request_count(ps) == 3
  end

  test "robot walks idle -> picking -> carrying -> packing_station with events" do
    {:ok, r} = FulfillmentRobot.start_link(step_ms: 5)
    FulfillmentRobot.subscribe(r)
    assert FulfillmentRobot.state(r) == :idle
    assert :ok = FulfillmentRobot.command(r, {:pick, "sku-1"})
    assert_receive {:robot_event, ^r, :picking}, 500
    assert_receive {:robot_event, ^r, :carrying}, 500
    assert_receive {:robot_event, ^r, :packing_station}, 500
    assert FulfillmentRobot.command_count(r) == 1
    FulfillmentRobot.fault(r)
    assert FulfillmentRobot.state(r) == :fault
  end

  test "helper starts collaborators; worker is restarted by its supervisor" do
    {:ok, c} = QualifiedFulfillmentCollab.start(worker_name: :collab_smoke_worker)
    on_exit(c.stop)
    assert FulfillmentWorker.ping(:collab_smoke_worker) == :pong
    assert FulfillmentWorker.starts(:collab_smoke_worker) == 1
    old = c.worker
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}, 1_000
    assert {:ok, new} = await_new_pid(:collab_smoke_worker, old, 2_000)
    assert is_pid(new) and new != old
    assert FulfillmentWorker.starts(:collab_smoke_worker) == 2
  end

  test "falsifier: the poll times out when the name never changes from the live pid" do
    {:ok, c} = QualifiedFulfillmentCollab.start(worker_name: :collab_poll_falsifier_worker)
    on_exit(c.stop)
    live = Process.whereis(:collab_poll_falsifier_worker)
    assert is_pid(live)
    assert {:error, :timeout} = await_new_pid(:collab_poll_falsifier_worker, live, 50)
  end
end
