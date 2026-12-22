defmodule AshPPlan.Standing.Obbba2026Test do
  use ExUnit.Case, async: true

  alias AshPPlan.Standing.Obbba2026

  describe "corp_deductible/2" do
    test "returns zero deductible when gift is below the 1% taxable-income floor" do
      assert {:ok,
              %{
                floor: 1_000_00,
                cap: 10_000_00,
                deductible: 0,
                excess_above_cap: 0
              }} = Obbba2026.corp_deductible(500_00, 100_000_00)
    end

    test "applies 1% floor when gift is between floor and 10% cap" do
      assert {:ok,
              %{
                floor: 1_000_00,
                cap: 10_000_00,
                deductible: 4_000_00,
                excess_above_cap: 0
              }} = Obbba2026.corp_deductible(5_000_00, 100_000_00)
    end

    test "caps deductible at 10% and computes 88.9% gift excess for 90% gift" do
      # 90% gift ($90,000) on $100,000 taxable income:
      # floor = $1,000 (1%), cap = $10,000 (10%), excess_above_cap = $80,000 (8/9 = 88.9% of gift)
      assert {:ok, result} = Obbba2026.corp_deductible(90_000_00, 100_000_00)

      assert result == %{
               floor: 1_000_00,
               cap: 10_000_00,
               deductible: 10_000_00,
               excess_above_cap: 80_000_00
             }

      assert div(result.excess_above_cap * 1000, 90_000_00) == 888
    end

    test "computes 88.9% of taxable-income excess when gift is 98.9% of taxable income" do
      assert {:ok,
              %{
                floor: 1_000_00,
                cap: 10_000_00,
                deductible: 10_000_00,
                excess_above_cap: 88_900_00
              }} = Obbba2026.corp_deductible(98_900_00, 100_000_00)
    end

    test "handles zero gift and zero taxable income" do
      assert {:ok,
              %{
                floor: 0,
                cap: 0,
                deductible: 0,
                excess_above_cap: 0
              }} = Obbba2026.corp_deductible(0, 0)
    end
  end

  describe "indiv_pub_deductible/2" do
    test "returns zero deductible and zero haircut when gift is below the 0.5% AGI floor" do
      assert {:ok,
              %{
                floor: 500_00,
                cap: 60_000_00,
                deductible: 0,
                carryforward: 0,
                excess_above_cap: 0,
                haircut_2pp_cents: 0
              }} = Obbba2026.indiv_pub_deductible(400_00, 100_000_00)
    end

    test "applies 0.5% floor and 2pp haircut when gift is between floor and 60% cap" do
      assert {:ok,
              %{
                floor: 500_00,
                cap: 60_000_00,
                deductible: 20_000_00,
                carryforward: 0,
                excess_above_cap: 0,
                haircut_2pp_cents: 400_00
              }} = Obbba2026.indiv_pub_deductible(20_500_00, 100_000_00)
    end

    test "caps deductible at 60% AGI and computes carryforward, excess_above_cap, and 2pp haircut" do
      assert {:ok,
              %{
                floor: 500_00,
                cap: 60_000_00,
                deductible: 60_000_00,
                carryforward: 29_500_00,
                excess_above_cap: 30_000_00,
                haircut_2pp_cents: 1_200_00
              }} = Obbba2026.indiv_pub_deductible(90_000_00, 100_000_00)
    end
  end

  describe "indiv_pf_deductible/2" do
    test "returns zero deductible when gift equals the 0.5% AGI floor" do
      assert {:ok,
              %{
                floor: 500_00,
                cap: 30_000_00,
                deductible: 0,
                carryforward: 0,
                excess_above_cap: 0
              }} = Obbba2026.indiv_pf_deductible(500_00, 100_000_00)
    end

    test "applies 0.5% floor when gift is between floor and 30% cap" do
      assert {:ok,
              %{
                floor: 500_00,
                cap: 30_000_00,
                deductible: 10_000_00,
                carryforward: 0,
                excess_above_cap: 0
              }} = Obbba2026.indiv_pf_deductible(10_500_00, 100_000_00)
    end

    test "caps at 30% AGI and enforces R-01 excess_above_cap = gift - cap (0.600Y, not 0.595Y)" do
      assert {:ok, result} = Obbba2026.indiv_pf_deductible(90_000_00, 100_000_00)

      assert result == %{
               floor: 500_00,
               cap: 30_000_00,
               deductible: 30_000_00,
               carryforward: 59_500_00,
               excess_above_cap: 60_000_00
             }

      assert result.excess_above_cap == 90_000_00 - result.cap
      refute result.excess_above_cap == result.carryforward
    end
  end

  describe "Red Witness: negative amounts" do
    test "corp_deductible/2 rejects negative gift, negative taxable income, or both" do
      assert {:error, :negative_amount} = Obbba2026.corp_deductible(-1, 100_000_00)
      assert {:error, :negative_amount} = Obbba2026.corp_deductible(10_000_00, -1)
      assert {:error, :negative_amount} = Obbba2026.corp_deductible(-500, -1_000)
    end

    test "indiv_pub_deductible/2 rejects negative gift, negative AGI, or both" do
      assert {:error, :negative_amount} = Obbba2026.indiv_pub_deductible(-1, 100_000_00)
      assert {:error, :negative_amount} = Obbba2026.indiv_pub_deductible(10_000_00, -1)
      assert {:error, :negative_amount} = Obbba2026.indiv_pub_deductible(-500, -1_000)
    end

    test "indiv_pf_deductible/2 rejects negative gift, negative AGI, or both" do
      assert {:error, :negative_amount} = Obbba2026.indiv_pf_deductible(-1, 100_000_00)
      assert {:error, :negative_amount} = Obbba2026.indiv_pf_deductible(10_000_00, -1)
      assert {:error, :negative_amount} = Obbba2026.indiv_pf_deductible(-500, -1_000)
    end
  end
end
