defmodule AshPPlan.Chronon.FiboActus do
  @moduledoc """
  FIBO `BusinessDates` & ACTUS `Shift/Calculate` (`:sc`) vs `Calculate/Shift` (`:cs`)
  exact-integer financial calendar evaluator (`CHRONON-FIBO-RFC-0001`, `0xE893`).
  """

  alias AshPPlan.Chronon.Mask

  @pinned_centers %{
    "USNY" => MapSet.new([{2026, 1, 1}, {2026, 7, 3}, {2026, 12, 25}, {2027, 1, 1}]),
    "EUTA" => MapSet.new([{2026, 1, 1}, {2026, 5, 1}, {2026, 12, 25}, {2027, 1, 1}]),
    "GBLO" => MapSet.new([{2026, 1, 1}, {2026, 12, 25}, {2026, 12, 28}, {2027, 1, 1}])
  }

  @doc """
  Roll a civil date `{year, month, day}` onto the next valid business day in `center`
  under `:following` or `:modified_following`, returning `{:error, :\"0xE893\"}` on
  unpinned center or invalid convention.
  """
  @spec adjust_business_day({integer(), pos_integer(), pos_integer()}, String.t(), atom()) ::
          {:ok, {integer(), pos_integer(), pos_integer()}} | {:error, atom()}
  def adjust_business_day({y, m, d}, center, convention \\ :modified_following) do
    with {:ok, holidays} <- fetch_center(center),
         {:ok, base_days} <- Mask.civil_to_unix_days(y, m, d) do
      case convention do
        :following ->
          {:ok, roll_forward(base_days, holidays)}

        :modified_following ->
          {ry, rm, rd} = roll_forward(base_days, holidays)

          if rm != m do
            {:ok, roll_backward(base_days, holidays)}
          else
            {:ok, {ry, rm, rd}}
          end

        _ ->
          {:error, :"0xE893"}
      end
    end
  end

  @doc """
  Evaluate ACTUS accrual day count between `start_date` and `end_date` under explicit
  `:sc` (`Shift/Calculate` — adjust business day BEFORE computing accrual days) vs
  `:cs` (`Calculate/Shift` — compute accrual days from unadjusted dates, then shift payment date).
  Rejects missing/ambiguous convention with `{:error, :\"0xE893\"}`.
  """
  @spec actus_accrual_days(
          {integer(), pos_integer(), pos_integer()},
          {integer(), pos_integer(), pos_integer()},
          String.t(),
          atom()
        ) ::
          {:ok, %{accrual_days: integer(), payment_date: tuple(), mode: atom()}}
          | {:error, atom()}
  def actus_accrual_days(start_date, end_date, center, mode) when mode in [:sc, :cs] do
    with {:ok, adj_start} <- adjust_business_day(start_date, center, :following),
         {:ok, adj_end} <- adjust_business_day(end_date, center, :following),
         {:ok, d_start_raw} <- tuple_to_days(start_date),
         {:ok, d_end_raw} <- tuple_to_days(end_date),
         {:ok, d_start_adj} <- tuple_to_days(adj_start),
         {:ok, d_end_adj} <- tuple_to_days(adj_end) do
      accrual =
        case mode do
          :sc -> d_end_adj - d_start_adj
          :cs -> d_end_raw - d_start_raw
        end

      {:ok, %{accrual_days: accrual, payment_date: adj_end, mode: mode}}
    end
  end

  def actus_accrual_days(_s, _e, _center, _mode), do: {:error, :"0xE893"}

  defp fetch_center(center) do
    case Map.fetch(@pinned_centers, center) do
      {:ok, h} -> {:ok, h}
      :error -> {:error, :"0xE893"}
    end
  end

  defp tuple_to_days({y, m, d}), do: Mask.civil_to_unix_days(y, m, d)

  defp roll_forward(days, holidays) do
    {y, m, d, dow} = Mask.unix_days_to_civil(days)

    if dow in [0, 6] or MapSet.member?(holidays, {y, m, d}) do
      roll_forward(days + 1, holidays)
    else
      {y, m, d}
    end
  end

  defp roll_backward(days, holidays) do
    {y, m, d, dow} = Mask.unix_days_to_civil(days)

    if dow in [0, 6] or MapSet.member?(holidays, {y, m, d}) do
      roll_backward(days - 1, holidays)
    else
      {y, m, d}
    end
  end
end
