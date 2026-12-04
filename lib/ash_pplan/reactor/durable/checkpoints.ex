defmodule AshPPlan.Reactor.Durable.Checkpoints do
  @moduledoc """
  Keyed get/put over a `Durable.Store` run: one run id owns many opaque checkpoints.
  `put_checkpoint/5` is insert-or-adopt (the standing value wins), so concurrent writers
  of the same key converge on one output.
  """
  alias AshPPlan.Reactor.Durable.Store

  @type store :: Store.store()

  @spec ensure_run(module(), store, String.t()) :: :ok
  def ensure_run(impl, store, run_id) do
    case impl.start_run(store, %{id: run_id}) do
      {:ok, _} -> :ok
      {:error, :exists} -> :ok
    end
  end

  @spec get_checkpoint(module(), store, String.t(), String.t()) :: {:ok, term()} | :miss
  def get_checkpoint(impl, store, run_id, key) do
    case Map.fetch(impl.checkpoints(store, run_id), key) do
      {:ok, %{output: out}} -> {:ok, out}
      :error -> :miss
    end
  end

  @spec put_checkpoint(module(), store, String.t(), String.t(), term()) ::
          {:ok, term()} | {:error, :terminal | :cancelling}
  def put_checkpoint(impl, store, run_id, key, value) do
    with {:ok, %{output: out}} <- impl.record(store, run_id, key, key, value, %{}), do: {:ok, out}
  end
end
