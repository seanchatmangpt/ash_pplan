defmodule AshPPlan.Hooks.Enforcement do
  @moduledoc """
  The five deterministic Knowledge Hook enforcement modes.

  This module is pure: it returns the delta a mode would apply and never mutates state
  (construction is not actuation; the Ash action boundary remains the sole actuator).

  - `:block` fail-closed block, empty delta
  - `:annotate` soft-fail annotation, empty delta
  - `:repair` bounded `CONSTRUCT8` repair, at most 8 triples (`0xE20D`)
  - `:saga_rollback` reverse-order compensation; every step needs a compensator (`0xE302`)
  - `:quarantine` route the record to `:g_quarantine` under a valid `P28-SIL v3.0` lease
  """

  alias AshPPlan.Hooks.Quarantine

  @construct8_max 8
  @modes [:block, :annotate, :repair, :saga_rollback, :quarantine]

  @type triple :: {String.t(), String.t(), String.t()}

  @doc "Supported modes."
  @spec modes() :: [atom()]
  def modes, do: @modes

  @doc "Enforce `mode` with `opts` (`:violation`, `:triples`, `:steps`, `:lease`, `:record`)."
  @spec enforce(atom(), keyword()) :: {:ok, map()} | {:error, term()}
  def enforce(:block, _opts), do: {:ok, %{mode: :block, delta: [], mutated: false}}

  def enforce(:annotate, opts) do
    {:ok,
     %{
       mode: :annotate,
       delta: [],
       mutated: false,
       annotations: [Keyword.get(opts, :violation, :unspecified)]
     }}
  end

  def enforce(:repair, opts) do
    triples = Keyword.get(opts, :triples, [])

    cond do
      not is_list(triples) -> {:error, 0xE812}
      length(triples) > @construct8_max -> {:error, 0xE20D}
      not Enum.all?(triples, &triple?/1) -> {:error, 0xE812}
      true -> {:ok, %{mode: :repair, delta: triples, mutated: triples != []}}
    end
  end

  def enforce(:saga_rollback, opts) do
    steps = Keyword.get(opts, :steps, [])
    allowed = Keyword.get(opts, :allowed_compensators, [])

    with :ok <- check_compensators(steps, allowed),
         {:ok, order} <- unwind(Enum.reverse(steps)) do
      {:ok, %{mode: :saga_rollback, delta: [], mutated: false, compensated: order}}
    end
  end

  def enforce(:quarantine, opts) do
    record = Keyword.get(opts, :record)

    with {:ok, lease} <- Quarantine.validate_lease(Keyword.get(opts, :lease)),
         :ok <- check_quarantine_record(record) do
      {:ok,
       %{
         mode: :quarantine,
         delta: [],
         mutated: false,
         sink: :g_quarantine,
         lease_epoch: lease.epoch,
         quarantined: [record]
       }}
    end
  end

  def enforce(_, _), do: {:error, :unknown_mode}

  defp check_quarantine_record(record) when is_binary(record) and byte_size(record) > 0, do: :ok
  defp check_quarantine_record(_), do: {:error, 0xE409}

  defp triple?({s, p, o}) when is_binary(s) and is_binary(p) and is_binary(o),
    do: byte_size(s) > 0 and byte_size(p) > 0 and byte_size(o) > 0

  defp triple?(_), do: false

  # Closed allowlist: a compensator `{m, f, args}` runs only if `{m, f}` is explicitly
  # listed in `:allowed_compensators` (default `[]` refuses every step, fail-closed)
  # and the target MFA is exported (verified for every step before any unwind runs).
  defp check_compensators(steps, allowed)
       when is_list(steps) and steps != [] and is_list(allowed) do
    if Enum.all?(steps, &compensated?(&1, allowed)), do: :ok, else: {:error, 0xE302}
  end

  defp check_compensators(_, _), do: {:error, 0xE302}

  defp compensated?(%{id: _, compensator: {m, f, a}}, allowed)
       when is_atom(m) and is_atom(f) and is_list(a) do
    {m, f} in allowed and Code.ensure_loaded?(m) and function_exported?(m, f, length(a) + 1)
  end

  defp compensated?(_, _), do: false

  defp unwind(steps) do
    Enum.reduce_while(steps, {:ok, []}, fn %{id: id, compensator: {m, f, a}}, {:ok, acc} ->
      case Kernel.apply(m, f, a ++ [id]) do
        :ok -> {:cont, {:ok, [id | acc]}}
        _ -> {:halt, {:error, 0xE302}}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      err -> err
    end
  end
end
