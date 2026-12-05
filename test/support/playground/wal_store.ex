defmodule AshPPlan.Playground.WalStore do
  @moduledoc """
  Supervised holder for the Tactical COP Playground's durable `Store.Wal` instance.
  """

  use GenServer

  alias AshPPlan.Reactor.Durable.Store.Wal

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @spec get(GenServer.server()) :: Wal.t() | nil
  def get(server \\ __MODULE__)

  def get(server) when is_atom(server) do
    case Process.whereis(server) do
      nil -> nil
      pid -> get(pid)
    end
  end

  def get(server) when is_pid(server) do
    if Process.alive?(server) do
      GenServer.call(server, :get)
    else
      nil
    end
  end

  @spec reopen!(GenServer.server()) :: {:ok, Wal.t()} | {:error, term()}
  def reopen!(server \\ __MODULE__) do
    GenServer.call(server, :reopen!)
  end

  @impl GenServer
  def init(opts) do
    path =
      Keyword.get_lazy(opts, :path, fn ->
        Application.get_env(:ash_pplan, :playground_wal_path) ||
          Path.join(System.tmp_dir!(), "ash_pplan_playground.wal")
      end)

    case Wal.open(path) do
      {:ok, wal} -> {:ok, %{wal: wal, path: path}}
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl GenServer
  def handle_call(:get, _from, %{wal: wal} = state) do
    {:reply, wal, state}
  end

  def handle_call(:reopen!, _from, %{wal: wal, path: path} = state) do
    :ok = Wal.close(wal)

    case Wal.open(path) do
      {:ok, new_wal} -> {:reply, {:ok, new_wal}, %{state | wal: new_wal}}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl GenServer
  def terminate(_reason, %{wal: wal}) do
    Wal.close(wal)
    :ok
  end
end
