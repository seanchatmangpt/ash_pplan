defmodule AshPPlan.PlawCliTest do
  use ExUnit.Case, async: true

  alias AshPPlan.PlawCli

  test "verify_sha512/1 admits valid 135-char sha512:<128-hex> and refuses legacy/malformed digests" do
    assert :ok = PlawCli.verify_sha512("sha512:" <> String.duplicate("a", 128))

    assert {:error, {:refusal, "0xE820", :all_zero_sha512_rejected}} =
             PlawCli.verify_sha512("sha512:" <> String.duplicate("0", 128))

    assert {:error, {:refusal, "0xE820", :truncated_or_uppercase_sha512_rejected}} =
             PlawCli.verify_sha512("sha512:" <> String.duplicate("a", 64))

    assert {:error, {:refusal, "0xE820", :truncated_or_uppercase_sha512_rejected}} =
             PlawCli.verify_sha512("sha512:" <> String.duplicate("A", 128))

    assert {:error, {:refusal, "0xE820", :legacy_32byte_digest_rejected}} =
             PlawCli.verify_sha512("sha256:" <> String.duplicate("b", 64))

    assert {:error, {:refusal, "0xE820", :invalid_digest_prefix}} =
             PlawCli.verify_sha512("md5:deadbeef")

    assert {:error, {:refusal, "0xE820", :invalid_digest_type}} = PlawCli.verify_sha512(12345)
  end

  test "exec/2 fails closed when binary is missing and exercises plaw CLI when installed" do
    assert {:error, {:plaw_binary_missing, "/tmp/no_such_plaw_binary"}} =
             PlawCli.version(bin: "/tmp/no_such_plaw_binary")

    if File.regular?("/Users/sac/.local/bin/plaw") do
      assert {:ok, %{"name" => "plaw", "abi_revision" => "planlaw-slice-v1", "opcodes" => 32}} =
               PlawCli.version()

      assert {:ok, %{"count" => 32, "opcodes" => opcodes}} = PlawCli.opcode_list()
      assert length(opcodes) == 32

      assert {:ok, %{"count" => 82, "refusals" => refusals}} = PlawCli.refusal_list()
      assert length(refusals) == 82

      assert {:error, {:plaw_refused, _, _}} = PlawCli.exec(["nonexistent-subcommand"])
    end
  end
end
