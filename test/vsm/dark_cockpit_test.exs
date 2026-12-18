defmodule AshPPlan.VSM.DarkCockpitTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.VSM.{AlgedonicInterrupt, ViableSystem}

  @hex String.duplicate("ab", 32)

  defp system! do
    Ash.create!(
      ViableSystem,
      %{uri: "urn:test:dark:" <> Integer.to_string(System.unique_integer([:positive]))},
      actor: s3()
    )
  end

  defp admit(overrides) do
    params =
      Map.merge(
        %{
          settlement_rail: "wawf_dfas_eft",
          settled_amount_usd: Decimal.new("1.0"),
          acceptance_receipt_hex: @hex,
          crcb_receipt_hex: @hex
        },
        overrides
      )

    AlgedonicInterrupt.admit(params, {:open, :test})
  end

  defp create(params, mac) do
    AlgedonicInterrupt
    |> Ash.Changeset.for_create(:admit, params, context: %{shared: %{t0_mac: mac}})
    |> Ash.create()
  end

  defp s5, do: %{role: :s5}
  defp s3, do: %{role: :s3}

  test "ViableSystem initial state is :dark_nominal" do
    assert system!().state == :dark_nominal
  end

  test "quarantined_dark is reachable and recoverable; illegal repeat refused" do
    sys = system!()
    {:ok, a} = Ash.update(sys, %{}, action: :attenuate, actor: s3())
    assert a.state == :attenuating
    {:ok, q} = Ash.update(a, %{}, action: :quarantine, actor: s3())
    assert q.state == :quarantined_dark
    {:ok, d} = Ash.update(q, %{}, action: :recover, actor: s3())
    assert d.state == :dark_nominal
    assert {:error, _} = Ash.update(d, %{}, action: :recover, actor: s3())
  end

  test "t0_lit reachable from dark_nominal" do
    {:ok, lit} = Ash.update(system!(), %{}, action: :light_t0, actor: s3())
    assert lit.state == :t0_lit
  end

  test "AlgedonicInterrupt admits valid rail, amount >= 1.0, 64-hex receipt" do
    assert {:ok, i} = admit(%{})
    assert i.state == :t0_settled
    assert {:error, %Ash.Error.Forbidden{}} = Ash.update(i, %{}, action: :acknowledge)
    {:ok, i} = Ash.update(i, %{}, action: :acknowledge, actor: s5())
    assert i.state == :acknowledged
    assert {:error, %Ash.Error.Forbidden{}} = Ash.read(AlgedonicInterrupt)
    assert {:ok, [_ | _]} = Ash.read(AlgedonicInterrupt, actor: s5())
  end

  test "AlgedonicInterrupt refuses amount 0, bad rail, bad hex" do
    assert {:error, _} = admit(%{settled_amount_usd: Decimal.new("0")})
    assert {:error, _} = admit(%{settlement_rail: "bogus_rail"})
    assert {:error, _} = admit(%{acceptance_receipt_hex: "xyz"})
    assert {:error, _} = admit(%{acceptance_receipt_hex: String.upcase(@hex)})
  end

  test "AlgedonicInterrupt refuses omitted or malformed crcb_receipt_hex" do
    params = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("1.0"),
      acceptance_receipt_hex: @hex
    }

    assert {:error, _} = AlgedonicInterrupt.admit(params, {:open, :test})

    assert {:error, _} = admit(%{crcb_receipt_hex: "xyz"})
    assert {:error, _} = admit(%{crcb_receipt_hex: nil})
  end

  test "direct :admit without the turnstile token is forbidden" do
    params = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: String.duplicate("ab", 32),
      crcb_receipt_hex: String.duplicate("cd", 32)
    }

    assert {:error, %Ash.Error.Forbidden{}} =
             AlgedonicInterrupt |> Ash.Changeset.for_create(:admit, params) |> Ash.create()
  end

  test "forged mac is forbidden" do
    params = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: String.duplicate("ab", 32),
      crcb_receipt_hex: String.duplicate("cd", 32)
    }

    assert {:error, %Ash.Error.Forbidden{}} = create(params, :crypto.strong_rand_bytes(32))
    assert {:error, %Ash.Error.Forbidden{}} = create(params, "short")
  end

  test "mac sealed over a different payload is forbidden" do
    sealed = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: String.duplicate("ab", 32),
      crcb_receipt_hex: String.duplicate("cd", 32)
    }

    assert {:ok, _} = AlgedonicInterrupt.admit(sealed, {:open, :test})

    # A MAC is bound to the payload: a MAC of another payload size/value is refused.
    assert {:error, %Ash.Error.Forbidden{}} =
             create(
               %{sealed | settled_amount_usd: Decimal.new("6.0")},
               :crypto.hash(:sha512, "other")
             )
  end

  test "admit refuses non-open gate verdicts before sealing" do
    params = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: @hex,
      crcb_receipt_hex: @hex
    }

    assert {:error, :gate_not_open} = AlgedonicInterrupt.admit(params, {:dark, :x})
    assert {:error, :gate_not_open} = AlgedonicInterrupt.admit(params, :nope)
  end
end
