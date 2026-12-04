defmodule AshPPlan.VSM.AlgedonicInterrupt.Mint.Owner do
  @moduledoc """
  Sole holder of the 32-byte HMAC key. The key lives in a `:private` ETS table owned by this
  process, so no other process on the node can read it. Callers send the canonical payload
  and receive only the MAC; the key is never returned.
  """

  use GenServer

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "HMAC-SHA256 of `payload` under the owner's secret."
  @spec mac(binary()) :: binary()
  def mac(payload) when is_binary(payload), do: GenServer.call(__MODULE__, {:mac, payload})

  @impl true
  def init(_opts) do
    table = :ets.new(:vsm_algedonic_mint_secret, [:private, :set])
    :ets.insert(table, {:secret, :crypto.strong_rand_bytes(32)})
    {:ok, table}
  end

  @impl true
  def handle_call({:mac, payload}, _from, table) do
    [{:secret, key}] = :ets.lookup(table, :secret)
    {:reply, :crypto.mac(:hmac, :sha256, key, payload), table}
  end
end
