defmodule AshPPlan.MirrorSim.KillReceiptTest do
  @moduledoc """
  Kills mutants RCP-05-reference-not-canonical and RCP-15-digest-version-bump
  against `AshPPlan.ExecutionReceipt.outcome_digest/1`.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.ExecutionReceipt

  describe "RCP-05 references are canonicalised in the digest input" do
    test "two distinct references in a result share one digest" do
      r1 = make_ref()
      r2 = make_ref()
      refute r1 == r2

      assert ExecutionReceipt.outcome_digest({:ok, r1}) ==
               ExecutionReceipt.outcome_digest({:ok, r2})
    end

    test "references nested in an error reason and in a map do not vary the digest" do
      a = {:error, %{ref: make_ref(), list: [make_ref()], tag: :declined}}
      b = {:error, %{ref: make_ref(), list: [make_ref()], tag: :declined}}
      assert ExecutionReceipt.outcome_digest(a) == ExecutionReceipt.outcome_digest(b)
    end

    test "canonicalisation does not erase real differences" do
      refute ExecutionReceipt.outcome_digest({:ok, make_ref()}) ==
               ExecutionReceipt.outcome_digest({:ok, :other})
    end
  end

  describe "RCP-15 digest version tag is pinned" do
    test "outcome_digest equals the hash of the version-2 tagged canonical term" do
      expected =
        {{:ash_pplan_receipt_digest, 2}, {:ok, :pinned_result}}
        |> :erlang.term_to_binary([:deterministic])
        |> AshPPlan.Digest.hash()
        |> AshPPlan.Digest.hex()

      assert ExecutionReceipt.outcome_digest({:ok, :pinned_result}) == expected
    end

    test "a different version tag addresses differently" do
      other =
        {{:ash_pplan_receipt_digest, 3}, {:ok, :pinned_result}}
        |> :erlang.term_to_binary([:deterministic])
        |> AshPPlan.Digest.hash()
        |> AshPPlan.Digest.hex()

      refute ExecutionReceipt.outcome_digest({:ok, :pinned_result}) == other
    end
  end
end
