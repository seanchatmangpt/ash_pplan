defmodule AshPPlan.Reactor.Durable.RingBufferSelectDeleteCourtTest do
  @moduledoc """
  Court for `RingBuffer.do_prune/1` over the real shared ETS table.

  Control: prune(mid) makes entries <= mid unreadable, keeps entries > mid, and leaves the
  `{:__seq_meta__, head, watermark}` row with watermark == mid.
  Falsifiers: prune(0) and prune(already-acked) are no-ops that keep every newer entry;
  a huge prune clamps to head and returns :ok.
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

  defp push_many(run_id, n) do
    for i <- 1..n do
      {:ok, seq} = RingBuffer.push(run_id, {:step, i}, i)
      seq
    end
  end

  defp readable?(seq), do: match?([{^seq, _, _, _, _, _}], RingBuffer.read_batch(seq, 1))

  defp run_id(tag), do: "prune-sd-#{tag}-#{System.unique_integer([:positive])}"

  test "control: prune(mid) drops <= mid, keeps > mid, watermark == mid" do
    seqs = push_many(run_id("ctl"), 50)
    mid = Enum.at(seqs, 24)
    {older, newer} = Enum.split_with(seqs, &(&1 <= mid))
    assert length(older) == 25 and length(newer) == 25

    assert Enum.all?(seqs, &readable?/1)
    assert :ok = RingBuffer.prune(mid)

    refute Enum.any?(older, &readable?/1)
    assert Enum.all?(newer, &readable?/1)
    assert [{@meta, head, watermark}] = meta()
    assert watermark == mid
    assert head == List.last(seqs)
  end

  test "falsifier: prune(0) and prune(already-acked) are no-ops on newer entries" do
    seqs = push_many(run_id("noop"), 50)
    mid = Enum.at(seqs, 24)
    newer = Enum.filter(seqs, &(&1 > mid))

    assert :ok = RingBuffer.prune(mid)
    assert [{@meta, head, ^mid}] = meta()

    assert :ok = RingBuffer.prune(0)
    assert [{@meta, ^head, ^mid}] = meta()
    assert Enum.all?(newer, &readable?/1)

    assert :ok = RingBuffer.prune(mid)
    assert :ok = RingBuffer.prune(mid - 10)
    assert [{@meta, ^head, ^mid}] = meta()
    assert Enum.all?(newer, &readable?/1)
  end

  test "falsifier: huge prune clamps to head, clears all pushed entries, returns :ok" do
    seqs = push_many(run_id("huge"), 50)
    head = List.last(seqs)

    assert :ok = RingBuffer.prune(1_000_000_000_000)

    assert [{@meta, ^head, ^head}] = meta()
    refute Enum.any?(seqs, &readable?/1)
  end
end
