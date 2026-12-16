defmodule AshPPlan.Throttle.Gate do
  @moduledoc """
  Pure admission for a POWL 2.0 structured `:loop` redo under backpressure.

  A redo (retry) of `transition` proceeds only when the dynamic WIP cap `w` (from the Rust control
  law via `AshPPlan.Throttle.Verdict`) has headroom, the transition's exponential cooldown has
  expired, and the redo count is inside the loop's bound. Anything else is a typed hold.
  Arguments outside their integer domains yield `{:error, {:invalid, field}}`.
  """

  alias AshPPlan.Throttle.{Cooldown, Verdict}

  @type decision ::
          :proceed
          | {:hold, :wip_cap, %{in_flight: non_neg_integer(), w: pos_integer()}}
          | {:hold, :cooldown, non_neg_integer()}
          | {:refuse, :redo_bound_exhausted}
          | {:error, {:invalid, atom()}}

  @spec decide(Verdict.t(), Cooldown.t(), atom(), map()) :: decision()
  def decide(%Verdict{w: w, cooldown_until_ms: key_until}, %Cooldown{} = cd, transition, %{
        in_flight: in_flight,
        redo_count: redo_count,
        max_redo: max_redo,
        now_ms: now_ms
      })
      when is_integer(w) and w >= 1 and is_integer(in_flight) and in_flight >= 0 and
             is_integer(redo_count) and redo_count >= 0 and is_integer(max_redo) and
             max_redo >= 1 and is_integer(now_ms) and now_ms >= 0 do
    cond do
      redo_count >= max_redo ->
        {:refuse, :redo_bound_exhausted}

      now_ms < key_until ->
        {:hold, :cooldown, key_until}

      true ->
        case Cooldown.status(cd, transition, now_ms) do
          {:cooling, until} ->
            {:hold, :cooldown, until}

          _ready ->
            if in_flight >= w,
              do: {:hold, :wip_cap, %{in_flight: in_flight, w: w}},
              else: :proceed
        end
    end
  end

  def decide(%Verdict{w: w}, %Cooldown{}, _transition, ctx) when is_map(ctx) do
    cond do
      not (is_integer(w) and w >= 1) -> {:error, {:invalid, :w}}
      true -> {:error, {:invalid, first_invalid(ctx)}}
    end
  end

  defp first_invalid(ctx) do
    checks = [
      in_flight: &(is_integer(&1) and &1 >= 0),
      redo_count: &(is_integer(&1) and &1 >= 0),
      max_redo: &(is_integer(&1) and &1 >= 1),
      now_ms: &(is_integer(&1) and &1 >= 0)
    ]

    Enum.find_value(checks, :context, fn {k, ok?} ->
      if not (Map.has_key?(ctx, k) and ok?.(Map.get(ctx, k))), do: k
    end)
  end

  @doc """
  KYP/ISS proximal burst-passivity check (`ARD-INV-14`, `0xE895`) in exact integer basis points:
  requires spectral radius `rho_bps < 10_000` (`rho < 1.0`) and ISS gain `gamma_hat_bps < 9_500`
  (`gamma_hat < 0.95`).
  """
  @spec verify_kyp_iss_passivity(map()) :: :ok | {:error, atom()}
  def verify_kyp_iss_passivity(%{rho_bps: rho_bps, gamma_hat_bps: gamma_bps})
      when is_integer(rho_bps) and rho_bps >= 0 and is_integer(gamma_bps) and gamma_bps >= 0 do
    if rho_bps < 10_000 and gamma_bps < 9_500, do: :ok, else: {:error, :"0xE895"}
  end

  def verify_kyp_iss_passivity(_other), do: {:error, :"0xE895"}
end
