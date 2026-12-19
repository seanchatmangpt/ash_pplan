defmodule AshPPlan.Telemetry.EmitBroadcasterTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Wal
  alias AshPPlan.Telemetry.Broadcaster
  alias AshPPlan.Telemetry.Emit
  alias AshPPlan.Telemetry.Emit.Broadcaster, as: EmitBroadcaster
  alias AshPPlan.Telemetry.Emit.Event, as: EmitEvent

  setup do
    prev_impl = Application.get_env(:ash_pplan, :emit_impl)

    on_exit(fn ->
      case prev_impl do
        nil -> Application.delete_env(:ash_pplan, :emit_impl)
        impl -> Application.put_env(:ash_pplan, :emit_impl, impl)
      end
    end)

    :ok
  end

  describe "Emit.Broadcaster behaviour & resilience" do
    test "satisfies Emit behaviour and no-ops cleanly when Broadcaster is not running" do
      assert {:emit, 2} in Emit.behaviour_info(:callbacks)
      assert Code.ensure_loaded?(EmitBroadcaster)
      assert function_exported?(EmitBroadcaster, :emit, 2)

      unregistered = :"missing_broadcaster_#{System.unique_integer([:positive])}"
      event = EmitEvent.wal_frame_committed("run-noop", :start_run, status: :pending)

      assert :ok = EmitBroadcaster.emit(event, topic: "run-noop", server: unregistered)
      refute_receive {:ash_pplan_telemetry, _}, 50
    end

    test "forwards all Event and Emit.Event structs through Broadcaster without FunctionClauseError" do
      server = start_supervised!({Broadcaster, name: nil})
      Broadcaster.subscribe(server, "all-types")
      Broadcaster.subscribe(server, "wal:telemetry")

      events = [
        EmitEvent.checkpoint_committed("r1", Wal, step_count: 1),
        EmitEvent.run_status_changed("r1", :pending, :waiting),
        EmitEvent.hazard_tripped("r1", :sla_drift, detail: "z=2.9"),
        EmitEvent.lease_expired("lease-1", owner: "w1"),
        EmitEvent.receipt_observed("r1", "rcpt-1", standing: :admitted),
        EmitEvent.lease_granted("lease-2", owner: "w2"),
        EmitEvent.lease_released("lease-2", owner: "w2"),
        EmitEvent.invariant_refused("r1", :margin_floor, detail: "below 22%"),
        EmitEvent.wal_integrity("/tmp/test.wal", {:crc_mismatch, 0}, run_id: "r1"),
        EmitEvent.wal_frame_committed("r1", :record, step_key: "s1", seq: 3)
      ]

      for ev <- events do
        assert :ok = EmitBroadcaster.emit(ev, topic: "all-types", server: server)
      end

      received_topic =
        for _ <- events do
          assert_receive {:ash_pplan_telemetry, %{topic: "all-types"} = env}, 1_000
          env
        end

      received_mirror =
        for _ <- events do
          assert_receive {:ash_pplan_telemetry, %{topic: "wal:telemetry"} = env}, 1_000
          env
        end

      assert Enum.map(received_topic, & &1.type) == [
               :checkpoint_committed,
               :run_status_changed,
               :hazard_tripped,
               :lease_expired,
               :receipt_observed,
               :lease_granted,
               :lease_released,
               :invariant_refused,
               :wal_integrity,
               :wal_frame_committed
             ]

      assert Enum.map(received_mirror, & &1.type) == Enum.map(received_topic, & &1.type)
      assert Enum.map(received_topic, & &1.seq) == Enum.to_list(1..length(events))
      assert Enum.map(received_mirror, & &1.seq) == Enum.to_list(1..length(events))
    end

    @tag :slow
    test "does not duplicate when topic is already wal:telemetry" do
      server = start_supervised!({Broadcaster, name: nil})
      Broadcaster.subscribe(server, "wal:telemetry")

      ev = EmitEvent.wal_integrity("/tmp/dup.wal", :undecodable_frame)
      assert :ok = EmitBroadcaster.emit(ev, topic: "wal:telemetry", server: server)

      assert_receive {:ash_pplan_telemetry, %{topic: "wal:telemetry", type: :wal_integrity}},
                     1_000

      refute_receive {:ash_pplan_telemetry, _}, 100
    end

    test "works as configured Emit impl through Emit.emit/2" do
      start_supervised!(Broadcaster)
      Application.put_env(:ash_pplan, :emit_impl, EmitBroadcaster)
      Broadcaster.subscribe("run-via-env")
      Broadcaster.subscribe("wal:telemetry")

      ev = EmitEvent.wal_frame_committed("run-via-env", :transition, status: :completed, seq: 7)
      assert :ok = Emit.emit(ev, topic: "run-via-env")

      assert_receive {:ash_pplan_telemetry,
                      %{
                        topic: "run-via-env",
                        type: :wal_frame_committed,
                        run_id: "run-via-env",
                        data: %EmitEvent.WalFrameCommitted{op: :transition, status: :completed}
                      }},
                     1_000

      assert_receive {:ash_pplan_telemetry,
                      %{topic: "wal:telemetry", type: :wal_frame_committed}},
                     1_000
    end

    test "logs warning and returns :ok on non-:noproc exits" do
      event = EmitEvent.wal_frame_committed("run-exit", :start_run, status: :pending)

      log =
        capture_log(fn ->
          assert :ok = EmitBroadcaster.emit(event, topic: "run-exit", server: self())
        end)

      assert log =~ "AshPPlan.Telemetry.Emit.Broadcaster exited"
      assert log =~ ~s(topic="run-exit")
      assert log =~ ":calling_self"
    end

    test "handles unsupported event structs and non-struct events" do
      server = start_supervised!({Broadcaster, name: nil})
      Broadcaster.subscribe(server, "unsupported")
      Broadcaster.subscribe(server, "wal:telemetry")

      unsupported = %URI{path: "/unsupported"}

      assert {:error, {:unsupported_event, ^unsupported}} =
               Broadcaster.broadcast(server, "unsupported", unsupported)

      assert :ok = EmitBroadcaster.emit(unsupported, topic: "unsupported", server: server)
      refute_receive {:ash_pplan_telemetry, _}, 50

      assert_raise FunctionClauseError, fn ->
        Broadcaster.broadcast(server, "unsupported", :not_a_struct)
      end

      assert_raise FunctionClauseError, fn ->
        EmitBroadcaster.emit(:not_a_struct, topic: "unsupported", server: server)
      end

      Application.put_env(:ash_pplan, :emit_impl, EmitBroadcaster)

      log =
        capture_log(fn ->
          assert :ok = Emit.emit(:not_a_struct, topic: "unsupported", server: server)
        end)

      assert log =~ "AshPPlan.Telemetry.Emit failed"
      assert log =~ "FunctionClauseError"
      refute_receive {:ash_pplan_telemetry, _}, 50

      valid = EmitEvent.wal_frame_committed("unsupported", :record, seq: 1)
      assert :ok = EmitBroadcaster.emit(valid, topic: "unsupported", server: server)

      assert_receive {:ash_pplan_telemetry, %{topic: "unsupported", seq: 1}}, 1_000
      assert_receive {:ash_pplan_telemetry, %{topic: "wal:telemetry", seq: 1}}, 1_000
    end
  end

  describe "Store.Wal live telemetry emissions" do
    @tag :slow
    test "emits wal_frame_committed on WAL writes and wal_integrity on CRC mismatch" do
      start_supervised!(Broadcaster)
      Application.put_env(:ash_pplan, :emit_impl, EmitBroadcaster)

      path =
        Path.join(
          System.tmp_dir!(),
          "wal-emit-test-#{System.unique_integer([:positive])}.wal"
        )

      on_exit(fn -> File.rm(path) end)

      Broadcaster.subscribe("wal:telemetry")

      {:ok, wal} = Wal.open(path)
      run_id = "wal-telemetry-run-#{System.unique_integer([:positive])}"
      now = DateTime.utc_now()

      assert {:ok, _run} = Wal.start_run(wal, %{id: run_id})
      assert {:ok, _claimed} = Wal.claim(wal, run_id, "worker-1", 5_000, now)
      assert {:ok, _cp} = Wal.record(wal, run_id, "step-1", "Step 1", %{v: 1}, %{})
      # Re-recording an existing checkpoint adopts it without emitting a duplicate frame event
      assert {:ok, _cp_adopted} = Wal.record(wal, run_id, "step-1", "Step 1", %{v: 1}, %{})
      assert {:ok, _waiter} = Wal.park(wal, run_id, "gate-a", :signal, nil, [])
      assert {:ok, sig} = Wal.deliver_signal(wal, run_id, "gate-a", %{ok: true})
      assert {:ok, _consumed} = Wal.consume_signal(wal, sig.id, now)
      assert :ok = Wal.release_claim(wal, run_id, "worker-1")
      assert {:ok, _transitioned} = Wal.transition(wal, run_id, [:pending], :completed, %{})

      # Second signal + take_signal path on another run
      run_id2 = "wal-telemetry-take-#{System.unique_integer([:positive])}"
      assert {:ok, _} = Wal.start_run(wal, %{id: run_id2})
      assert {:ok, _} = Wal.deliver_signal(wal, run_id2, "gate-b", %{taken: true})
      assert {:ok, _} = Wal.take_signal(wal, run_id2, "gate-b", "step-take", "Taken", %{}, now)

      :ok = Wal.close(wal)

      ops =
        drain_telemetry()
        |> Enum.filter(&(&1.type == :wal_frame_committed))
        |> Enum.map(&{&1.run_id, &1.data.op})

      assert {run_id, :start_run} in ops
      assert {run_id, :claim} in ops
      assert {run_id, :record} in ops
      assert {run_id, :park} in ops
      assert {run_id, :deliver_signal} in ops
      assert {run_id, :consume_signal} in ops
      assert {run_id, :release_claim} in ops
      assert {run_id, :transition} in ops
      assert {run_id2, :take_signal} in ops

      # Only 1 :record emission for run_id despite 2 Wal.record calls (adopt did not duplicate)
      assert Enum.count(ops, &(&1 == {run_id, :record})) == 1

      # Now corrupt a mid-stream byte on disk and verify Wal.open/1 emits wal_integrity
      bytes = File.read!(path)
      <<head::binary-size(10), bad, tail::binary>> = bytes
      File.write!(path, <<head::binary, :erlang.bxor(bad, 0xFF), tail::binary>>)

      assert {:error, {:wal_integrity, {:crc_mismatch, 0}}} = Wal.open(path)

      assert_receive {:ash_pplan_telemetry,
                      %{
                        topic: "wal:telemetry",
                        type: :wal_integrity,
                        data: %EmitEvent.WalIntegrity{
                          store: ^path,
                          error: {:crc_mismatch, 0}
                        }
                      }},
                     1_000
    end
  end

  defp drain_telemetry(acc \\ []) do
    receive do
      {:ash_pplan_telemetry, ev} -> drain_telemetry([ev | acc])
    after
      100 -> Enum.reverse(acc)
    end
  end
end
