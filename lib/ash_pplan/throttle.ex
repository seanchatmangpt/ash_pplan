defmodule AshPPlan.Throttle.Cooldown do
  @moduledoc """
  Per-transition exponential cooldown. The n-th consecutive failure of a transition holds it for
  `min(base_ms * 2^(n-1), max_ms)`, never less than the provider `retry_after_ms`. Pure: time is an
  explicit `now_ms` argument.
  """

  @enforce_keys [:base_ms, :max_ms]
  defstruct [:base_ms, :max_ms, state: %{}]

  @type t :: %__MODULE__{
          base_ms: pos_integer(),
          max_ms: pos_integer(),
          state: %{optional(atom()) => {pos_integer(), non_neg_integer()}}
        }

  @spec new(pos_integer(), pos_integer()) :: {:ok, t()} | {:error, :invalid_bounds}
  def new(base_ms, max_ms)
      when is_integer(base_ms) and is_integer(max_ms) and base_ms > 0 and max_ms >= base_ms,
      do: {:ok, %__MODULE__{base_ms: base_ms, max_ms: max_ms}}

  def new(_, _), do: {:error, :invalid_bounds}

  @doc "Record a failure of `transition` at `now_ms`; returns the updated tracker."
  @spec record_failure(t(), atom(), non_neg_integer(), non_neg_integer()) :: t()
  def record_failure(%__MODULE__{} = cd, transition, now_ms, retry_after_ms \\ 0)
      when is_atom(transition) and is_integer(now_ms) and now_ms >= 0 and
             is_integer(retry_after_ms) and retry_after_ms >= 0 do
    {n, prev_until} = Map.get(cd.state, transition, {0, 0})
    n = n + 1
    delay = max(delay_ms(cd, n), retry_after_ms)
    %{cd | state: Map.put(cd.state, transition, {n, max(prev_until, now_ms + delay)})}
  end

  @doc "A success clears the transition's failure streak."
  @spec record_success(t(), atom()) :: t()
  def record_success(%__MODULE__{} = cd, transition),
    do: %{cd | state: Map.delete(cd.state, transition)}

  @spec delay_ms(t(), pos_integer()) :: pos_integer()
  def delay_ms(%__MODULE__{base_ms: b, max_ms: m}, n) when is_integer(n) and n >= 1 do
    # shift bounded so the integer never grows past max_ms in the loop
    if n > 62, do: m, else: min(b * Integer.pow(2, n - 1), m)
  end

  @doc "`:ready` or `{:cooling, until_ms}`."
  @spec status(t(), atom(), non_neg_integer()) :: :ready | {:cooling, non_neg_integer()}
  def status(%__MODULE__{state: s}, transition, now_ms)
      when is_atom(transition) and is_integer(now_ms) and now_ms >= 0 do
    case Map.get(s, transition) do
      {_, until} when now_ms < until -> {:cooling, until}
      _ -> :ready
    end
  end
end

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
      when is_integer(w) and w >= 1 and is_integer(key_until) and key_until >= 0 and
             is_atom(transition) and is_integer(in_flight) and in_flight >= 0 and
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

  def decide(%Verdict{w: w, cooldown_until_ms: key_until}, %Cooldown{}, transition, ctx)
      when is_map(ctx) do
    cond do
      not (is_integer(w) and w >= 1) -> {:error, {:invalid, :w}}
      not (is_integer(key_until) and key_until >= 0) -> {:error, {:invalid, :cooldown_until_ms}}
      not is_atom(transition) -> {:error, {:invalid, :transition}}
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

defmodule AshPPlan.Throttle.Transformer do
  @moduledoc """
  Compile-time `Spark.Dsl.Transformer` that runs `AshPPlan.Verifiers.VerifyThrottleLoop` before
  `Reactor.Dsl.Transformer` plans the Reactor. A transformer error raises during compilation, which
  a plain `verifiers:` entry does not (Spark verifiers run after the module is already defined).
  """

  use Spark.Dsl.Transformer

  alias AshPPlan.Verifiers.VerifyThrottleLoop

  @impl Spark.Dsl.Transformer
  def before?(Reactor.Dsl.Transformer), do: true
  def before?(_), do: false

  @impl Spark.Dsl.Transformer
  def transform(dsl_state) do
    case VerifyThrottleLoop.verify(dsl_state) do
      :ok -> {:ok, dsl_state}
      {:error, _} = error -> error
    end
  end
end

defmodule AshPPlan.Throttle.Extension do
  @moduledoc """
  `Spark.Dsl.Extension` exposing the POWL `powl` section with the throttle retry-cycle check
  (`AshPPlan.Throttle.Transformer`, which runs `AshPPlan.Verifiers.VerifyThrottleLoop` at compile
  time). Use alongside `Reactor`.
  """

  use Spark.Dsl.Extension,
    sections: AshPPlan.POWL.Dsl.sections(),
    transformers: [AshPPlan.Throttle.Transformer],
    verifiers: [AshPPlan.Verifiers.VerifyThrottleLoop]
end
