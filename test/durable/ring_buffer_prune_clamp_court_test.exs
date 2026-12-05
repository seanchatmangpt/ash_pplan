defmodule AshPPlan.Reactor.Durable.RingBufferPruneClampCourtTest do
  @moduledoc """
  Court for the `ack_seq = min(ack_seq, head)` clamp in `RingBuffer.do_prune/1`.

  Control: a normal prune removes the acknowledged entry and keeps the next.
  Falsifier: an absurdly large ack neither walks millions of keys nor poisons the
  watermark above the live head, so later pushes remain prunable.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.Reactor.Durable.RingBuffer

  @table :ash_pplan_ring_buffer
  @meta :__seq_meta__

  setup do
    RingBuffer.init()
    :ok
  end

  defp meta, do: :ets.lookup(@table, @meta)

  test "control: prune(s1) removes s1 and keeps s2" do
    run_id = "prune-clamp-ctl-#{System.unique_integer([:positive])}"
    {:ok, s1} = RingBuffer.push(run_id, :s1, 1)
    {:ok, s2} = RingBuffer.push(run_id, :s2, 2)

    assert [{@meta, head, watermark}] = meta()
    assert head >= s2
    assert watermark < s1, "leaked ack watermark #{watermark} >= pushed seq #{s1}"
    assert [{^s1, ^run_id, :s1, 1, _, _}] = RingBuffer.read_batch(s1, 1)

    assert :ok = RingBuffer.prune(s1)
    assert RingBuffer.read_batch(s1, 1) == []
    assert [{^s2, ^run_id, :s2, 2, _, _}] = RingBuffer.read_batch(s2, 1)
  end

  test "falsifier: huge ack is clamped to head, fast, and later pushes stay prunable" do
    run_id = "prune-clamp-huge-#{System.unique_integer([:positive])}"
    {:ok, s1} = RingBuffer.push(run_id, :s1, 1)

    assert [{@meta, head_before, watermark_before}] = meta()
    assert head_before >= s1
    assert watermark_before < s1, "leaked ack watermark #{watermark_before} >= pushed seq #{s1}"

    {micros, result} = :timer.tc(fn -> RingBuffer.prune(10_000_000) end)
    assert result == :ok
    assert micros < 1_000_000, "prune(10_000_000) took #{micros}us"

    # Watermark clamped to the live head, never beyond it.
    assert [{@meta, head_after, watermark_after}] = meta()
    assert watermark_after <= head_after
    assert RingBuffer.read_batch(s1, 1) == []

    # A freshly pushed seq is above the watermark, present, and still prunable.
    {:ok, fresh} = RingBuffer.push(run_id, :fresh, 3)
    assert fresh > watermark_after
    assert [{^fresh, ^run_id, :fresh, 3, _, _}] = RingBuffer.read_batch(fresh, 1)

    assert :ok = RingBuffer.prune(fresh)
    assert RingBuffer.read_batch(fresh, 1) == []
  end
end
