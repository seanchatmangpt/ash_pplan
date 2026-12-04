defmodule AshPPlan.VSM.Supervisor do
  @moduledoc """
  Supervises VSM runtime processes (currently the algedonic mint key owner).

  Hosts may mount `{AshPPlan.VSM.Supervisor, []}` in their own tree. The library has no
  application module, so `ensure_started/0` lazily starts it (unlinked from the caller) when
  nothing has mounted it; an already-running instance is reused.
  """

  use Supervisor

  alias AshPPlan.VSM.AlgedonicInterrupt.Mint.Owner

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts), do: Supervisor.init([Owner], strategy: :one_for_one)

  @doc "Ensures the supervisor (and so the key owner) is running."
  @spec ensure_started() :: :ok
  def ensure_started do
    case Process.whereis(Owner) do
      pid when is_pid(pid) ->
        :ok

      nil ->
        case start_link() do
          {:ok, pid} ->
            Process.unlink(pid)
            :ok

          {:error, {:already_started, _}} ->
            :ok
        end
    end
  end
end
