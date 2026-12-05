defmodule AshPPlan.Throttle.Verdict do
  @moduledoc """
  Typed input mirroring the verdict of the Rust control law
  (`crates/fmam-core/src/control/mod.rs`, `KeyAimd::step` -> `KeyReason`).
  The window `w` and cooldown come from that kernel; this module only validates and carries them.
  No defaults: a missing field refuses.
  """

  @reasons [
    :severe,
    :soft,
    :hold_saturated,
    :hold_cooldown,
    :hold_rho_max,
    :hold_no_cpk,
    :hold_cpk,
    :hold_at_max,
    :increase
  ]

  @enforce_keys [:w, :cooldown_until_ms, :reason]
  defstruct [:w, :cooldown_until_ms, :reason]

  @type t :: %__MODULE__{
          w: pos_integer(),
          cooldown_until_ms: non_neg_integer(),
          reason: atom()
        }

  @doc "Validate a verdict map/keyword; typed refusal on any missing or out-of-domain field."
  @spec new(map() | keyword()) :: {:ok, t()} | {:error, {atom(), atom()}}
  def new(attrs) do
    attrs = Map.new(attrs)

    with {:ok, w} <- fetch(attrs, :w, &(is_integer(&1) and &1 >= 1)),
         {:ok, c} <- fetch(attrs, :cooldown_until_ms, &(is_integer(&1) and &1 >= 0)),
         {:ok, r} <- fetch(attrs, :reason, &(&1 in @reasons)) do
      {:ok, %__MODULE__{w: w, cooldown_until_ms: c, reason: r}}
    end
  end

  defp fetch(attrs, key, valid?) do
    case Map.fetch(attrs, key) do
      :error -> {:error, {:missing, key}}
      {:ok, v} -> if valid?.(v), do: {:ok, v}, else: {:error, {:out_of_range, key}}
    end
  end
end
