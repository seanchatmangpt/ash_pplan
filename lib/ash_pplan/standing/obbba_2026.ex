defmodule AshPPlan.Standing.Obbba2026 do
  @moduledoc """
  Exact-integer 2026 OBBBA 90/10 charitable-deduction calculator.

  All monetary arguments and return values are non-negative integers in cents.
  Uses integer division only (`div/2`) with zero floating-point arithmetic and zero I/O.

  Implements:
  - Corporate (`corp_deductible/2`): 1% floor, 10% cap.
  - Individual public charity (`indiv_pub_deductible/2`): 0.5% floor, 60% cap, 2pp haircut.
  - Individual private foundation (`indiv_pf_deductible/2`): 0.5% floor, 30% cap,
    where `excess_above_cap = max(0, gift_cents - cap)` (R-01 correction: `0.600Y`, not `0.595Y`).
  """

  @type cents :: non_neg_integer()
  @type corp_result :: %{
          floor: cents(),
          cap: cents(),
          deductible: cents(),
          excess_above_cap: cents()
        }
  @type indiv_pub_result :: %{
          floor: cents(),
          cap: cents(),
          deductible: cents(),
          carryforward: cents(),
          excess_above_cap: cents(),
          haircut_2pp_cents: cents()
        }
  @type indiv_pf_result :: %{
          floor: cents(),
          cap: cents(),
          deductible: cents(),
          carryforward: cents(),
          excess_above_cap: cents()
        }

  @doc """
  Calculates the 2026 OBBBA corporate charitable deduction.

  Applies a 1% taxable-income floor and a 10% taxable-income cap.
  Returns `{:error, :negative_amount}` if either input is negative.
  """
  @spec corp_deductible(integer(), integer()) :: {:ok, corp_result()} | {:error, :negative_amount}
  def corp_deductible(gift_cents, taxable_income_cents)
      when is_integer(gift_cents) and is_integer(taxable_income_cents) and
             (gift_cents < 0 or taxable_income_cents < 0),
      do: {:error, :negative_amount}

  def corp_deductible(gift_cents, taxable_income_cents)
      when is_integer(gift_cents) and is_integer(taxable_income_cents) do
    floor = div(taxable_income_cents, 100)
    cap = div(taxable_income_cents * 10, 100)
    after_floor = max(0, gift_cents - floor)
    deductible = min(after_floor, cap)
    excess_above_cap = max(0, gift_cents - cap)

    {:ok,
     %{
       floor: floor,
       cap: cap,
       deductible: deductible,
       excess_above_cap: excess_above_cap
     }}
  end

  @doc """
  Calculates the 2026 OBBBA individual public-charity charitable deduction.

  Applies a 0.5% AGI floor, a 60% AGI cap, and computes the 2 percentage-point
  tax-benefit haircut (`haircut_2pp_cents = div(deductible * 2, 100)`).
  Returns `{:error, :negative_amount}` if either input is negative.
  """
  @spec indiv_pub_deductible(integer(), integer()) ::
          {:ok, indiv_pub_result()} | {:error, :negative_amount}
  def indiv_pub_deductible(gift_cents, agi_cents)
      when is_integer(gift_cents) and is_integer(agi_cents) and
             (gift_cents < 0 or agi_cents < 0),
      do: {:error, :negative_amount}

  def indiv_pub_deductible(gift_cents, agi_cents)
      when is_integer(gift_cents) and is_integer(agi_cents) do
    floor = div(agi_cents * 5, 1000)
    cap = div(agi_cents * 60, 100)
    after_floor = max(0, gift_cents - floor)
    deductible = min(after_floor, cap)
    excess_above_cap = max(0, gift_cents - cap)
    carryforward = max(0, after_floor - cap)
    haircut_2pp_cents = div(deductible * 2, 100)

    {:ok,
     %{
       floor: floor,
       cap: cap,
       deductible: deductible,
       carryforward: carryforward,
       excess_above_cap: excess_above_cap,
       haircut_2pp_cents: haircut_2pp_cents
     }}
  end

  @doc """
  Calculates the 2026 OBBBA individual private-foundation charitable deduction.

  Applies a 0.5% AGI floor and a 30% AGI cap.
  Per R-01, `excess_above_cap` is `max(0, gift_cents - cap)` (`0.600Y`, not `0.595Y`).
  Returns `{:error, :negative_amount}` if either input is negative.
  """
  @spec indiv_pf_deductible(integer(), integer()) ::
          {:ok, indiv_pf_result()} | {:error, :negative_amount}
  def indiv_pf_deductible(gift_cents, agi_cents)
      when is_integer(gift_cents) and is_integer(agi_cents) and
             (gift_cents < 0 or agi_cents < 0),
      do: {:error, :negative_amount}

  def indiv_pf_deductible(gift_cents, agi_cents)
      when is_integer(gift_cents) and is_integer(agi_cents) do
    floor = div(agi_cents * 5, 1000)
    cap = div(agi_cents * 30, 100)
    after_floor = max(0, gift_cents - floor)
    deductible = min(after_floor, cap)
    excess_above_cap = max(0, gift_cents - cap)
    carryforward = max(0, after_floor - cap)

    {:ok,
     %{
       floor: floor,
       cap: cap,
       deductible: deductible,
       carryforward: carryforward,
       excess_above_cap: excess_above_cap
     }}
  end
end
