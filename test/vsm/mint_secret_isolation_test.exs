defmodule AshPPlan.VSM.MintSecretIsolationTest do
  use ExUnit.Case, async: false

  alias AshPPlan.VSM.AlgedonicInterrupt
  alias AshPPlan.VSM.AlgedonicInterrupt.Mint

  @hex String.duplicate("ab", 32)

  @params %{
    settlement_rail: "wawf_dfas_eft",
    settled_amount_usd: Decimal.new("5.0"),
    acceptance_receipt_hex: @hex,
    crcb_receipt_hex: String.duplicate("cd", 32)
  }

  test "old persistent_term key is absent after minting" do
    assert {:ok, _} = AlgedonicInterrupt.admit(@params, {:open, :test})
    old_key = {Mint, :secret}
    assert :persistent_term.get(old_key, :absent) == :absent
    assert_raise ArgumentError, fn -> :persistent_term.get(old_key) end
  end

  test "secret ETS table is private: a non-owner cannot read it" do
    assert {:ok, _} = AlgedonicInterrupt.admit(@params, {:open, :test})

    table =
      Enum.find(:ets.all(), fn t ->
        is_reference(t) and :ets.info(t, :name) == :vsm_algedonic_mint_secret
      end)

    assert table
    assert :ets.info(table, :protection) == :private
    assert_raise ArgumentError, fn -> :ets.lookup(table, :secret) end
  end

  test "admit roundtrip works and tampered or forged tokens are refused" do
    assert {:ok, _} = AlgedonicInterrupt.admit(@params, {:open, :test})

    tampered = %{@params | settled_amount_usd: Decimal.new("6.0")}

    for mac <- [:crypto.strong_rand_bytes(32), "short", :crypto.hash(:sha256, "other")] do
      assert {:error, %Ash.Error.Forbidden{}} =
               AlgedonicInterrupt
               |> Ash.Changeset.for_create(:admit, tampered, context: %{shared: %{t0_mac: mac}})
               |> Ash.create()
    end

    refute Mint.valid?(@params, :crypto.strong_rand_bytes(32))
    refute Mint.valid?(@params, :not_binary)
  end

  test "seal_for_admit refuses a foreign caller" do
    assert {:error, :unauthorized_caller} = Mint.seal_for_admit(@params)
  end
end
