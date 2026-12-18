defmodule AshPPlan.HPF.LeaseLedger do
  @moduledoc """
  Pure lease ledger. Every acquired lease must be released on both the success and the
  Saga-compensation path; `assert_released/1` returns the `0xE813` refusal otherwise.
  """

  alias AshPPlan.HPF.Refusal

  defstruct leases: []

  @type lease :: %{
          lease_id: term(),
          ticket_urn: String.t() | nil,
          holder: String.t() | nil,
          acquired_iso: String.t() | nil,
          ttl_s: non_neg_integer() | nil,
          released: boolean()
        }
  @type t :: %__MODULE__{leases: [lease()]}

  @doc "Empty ledger."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "Acquires a lease from `attrs` (requires `:lease_id`); the lease starts unreleased."
  @spec acquire(t(), map()) :: {:ok, t()} | {:error, :duplicate_lease}
  def acquire(%__MODULE__{leases: leases} = ledger, attrs) when is_map(attrs) do
    id = Map.fetch!(attrs, :lease_id)

    if Enum.any?(leases, &(&1.lease_id == id)) do
      {:error, :duplicate_lease}
    else
      lease = %{
        lease_id: id,
        ticket_urn: Map.get(attrs, :ticket_urn),
        holder: Map.get(attrs, :holder),
        acquired_iso: Map.get(attrs, :acquired_iso),
        ttl_s: Map.get(attrs, :ttl_s),
        released: false
      }

      {:ok, %{ledger | leases: leases ++ [lease]}}
    end
  end

  @doc "Builds a ledger by acquiring every attrs map in order."
  @spec from_leases([map()]) :: {:ok, t()} | {:error, :duplicate_lease}
  def from_leases(list) do
    Enum.reduce_while(list, {:ok, new()}, fn attrs, {:ok, acc} ->
      case acquire(acc, attrs) do
        {:ok, next} -> {:cont, {:ok, next}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  @doc "Releases one lease by id."
  @spec release(t(), term()) :: {:ok, t()} | {:error, :unknown_lease}
  def release(%__MODULE__{leases: leases} = ledger, id) do
    if Enum.any?(leases, &(&1.lease_id == id)) do
      {:ok,
       %{
         ledger
         | leases:
             Enum.map(leases, fn l -> if l.lease_id == id, do: %{l | released: true}, else: l end)
       }}
    else
      {:error, :unknown_lease}
    end
  end

  @doc "Releases every lease."
  @spec release_all(t()) :: t()
  def release_all(%__MODULE__{leases: leases} = ledger) do
    %{ledger | leases: Enum.map(leases, &%{&1 | released: true})}
  end

  @doc "Count of unreleased leases."
  @spec active_leases(t()) :: non_neg_integer()
  def active_leases(%__MODULE__{leases: leases}), do: Enum.count(leases, &(not &1.released))

  @doc "All leases in acquisition order."
  @spec leases(t()) :: [lease()]
  def leases(%__MODULE__{leases: leases}), do: leases

  @doc "`:ok` when no lease is active, else a `0xE813` refusal."
  @spec assert_released(t()) :: :ok | {:error, Refusal.t()}
  def assert_released(%__MODULE__{} = ledger) do
    case active_leases(ledger) do
      0 -> :ok
      n -> Refusal.error(:lease_not_released, %{active_leases: n})
    end
  end
end
