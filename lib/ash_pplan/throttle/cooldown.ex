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
    {n, _} = Map.get(cd.state, transition, {0, 0})
    n = n + 1
    delay = max(delay_ms(cd, n), retry_after_ms)
    %{cd | state: Map.put(cd.state, transition, {n, now_ms + delay})}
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
  def status(%__MODULE__{state: s}, transition, now_ms) do
    case Map.get(s, transition) do
      {_, until} when now_ms < until -> {:cooling, until}
      _ -> :ready
    end
  end
end
