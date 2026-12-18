defmodule AshPPlan.Reactor.Durable.Clock do
  @moduledoc """
  Injectable time. Production uses the system clock; tests install a controllable clock with
  `use_test_clock/1` so deadlines are crossed by `advance/1`, never by sleeping.
  """

  @key {__MODULE__, :now_fun}
  @quarantine_key {__MODULE__, :hermetic_quarantine}

  @doc "Enable or disable ambient wall-clock quarantine (`ARD-INV-14`, `0xE895`)."
  @spec set_hermetic_quarantine(boolean()) :: :ok
  def set_hermetic_quarantine(flag) when is_boolean(flag) do
    :persistent_term.put(@quarantine_key, flag)
    :ok
  end

  @doc "Return `{:ok, now}` from injected clock, or `{:error, :\"0xE895\"}` when ambient clock is quarantined."
  @spec now_checked() :: {:ok, DateTime.t()} | {:error, atom()}
  def now_checked do
    case :persistent_term.get(@key, nil) do
      nil ->
        if :persistent_term.get(@quarantine_key, false) do
          {:error, :"0xE895"}
        else
          {:ok, DateTime.utc_now()}
        end

      agent ->
        {:ok, Agent.get(agent, & &1)}
    end
  end

  @spec now() :: DateTime.t()
  def now do
    case now_checked() do
      {:ok, dt} ->
        dt

      {:error, :"0xE895"} ->
        raise "0xE895: ambient DateTime.utc_now/0 forbidden under hermetic clock quarantine"
    end
  end

  @doc "Install a test clock starting at `start` (default: now). Returns the agent pid."
  @spec use_test_clock(DateTime.t()) :: pid()
  def use_test_clock(start \\ DateTime.utc_now()) do
    {:ok, pid} = Agent.start_link(fn -> start end)
    :persistent_term.put(@key, pid)
    pid
  end

  @spec reset() :: :ok
  def reset do
    :persistent_term.erase(@key)
    :ok
  end

  @spec advance(non_neg_integer()) :: DateTime.t()
  def advance(ms) do
    case :persistent_term.get(@key, nil) do
      nil ->
        raise ArgumentError, "no test clock installed"

      agent ->
        Agent.get_and_update(agent, fn t ->
          n = DateTime.add(t, ms, :millisecond)
          {n, n}
        end)
    end
  end

  @spec add(DateTime.t(), non_neg_integer()) :: DateTime.t()
  def add(%DateTime{} = t, ms), do: DateTime.add(t, ms, :millisecond)

  @doc "Current system time in `unit` derived from `now/0` (obeys hermetic quarantine `0xE895`)."
  @spec system_time(System.time_unit()) :: integer()
  def system_time(unit \\ :native) do
    ns = DateTime.to_unix(now(), :nanosecond)
    System.convert_time_unit(ns, :nanosecond, unit)
  end

  @doc "Current OS time in `unit` derived from `now/0` (obeys hermetic quarantine `0xE895`)."
  @spec os_time(System.time_unit()) :: integer()
  def os_time(unit \\ :native), do: system_time(unit)
end
