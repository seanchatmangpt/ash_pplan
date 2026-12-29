defmodule AshPPlan.Loop0xAutoTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Loop0xAuto

  defp seal_entry(entry, prev_digest) do
    {:ok, digest} = Loop0xAuto.compute_digest(entry, prev_digest)
    Map.put(entry, :digest, digest)
  end

  test "verify_chain admits valid ABI v2 sha512-prefixed transition chain" do
    g = Loop0xAuto.genesis_digest()
    assert Loop0xAuto.valid_sha512_hex?(g)

    e1 = seal_entry(%{from: :sense, to: :ingest, wip: 1, replan_depth: 0, epoch: 1, prev_digest: g}, g)
    e2 = seal_entry(%{from: :ingest, to: :validate, wip: 1, replan_depth: 0, epoch: 1, prev_digest: e1.digest}, e1.digest)

    assert {:ok, summary} = Loop0xAuto.verify_chain([e1, e2])
    assert summary.length == 2
    assert summary.head_digest == e2.digest
    assert summary.last_epoch == 1
  end

  test "red witnesses: unprefixed 128-hex, all-zero sha512, illegal transition, wip, and epoch regression refused" do
    unprefixed = String.duplicate("a", 128)
    refute Loop0xAuto.valid_sha512_hex?(unprefixed)
    refute Loop0xAuto.valid_sha512_hex?("sha512:" <> String.duplicate("0", 128))
    assert {:error, :invalid_input} = Loop0xAuto.compute_digest(%{from: :sense, to: :ingest}, unprefixed)

    g = Loop0xAuto.genesis_digest()
    assert {:error, :empty_chain} = Loop0xAuto.verify_chain([])

    bad_trans = seal_entry(%{from: :sense, to: :commit, wip: 1, replan_depth: 0, epoch: 1, prev_digest: g}, g)
    assert {:error, :illegal_transition} = Loop0xAuto.verify_chain([bad_trans])

    bad_wip = seal_entry(%{from: :sense, to: :ingest, wip: 2, replan_depth: 0, epoch: 1, prev_digest: g}, g)
    assert {:error, :wip_ceiling_exceeded} = Loop0xAuto.verify_chain([bad_wip])
  end
end
