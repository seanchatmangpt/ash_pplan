defmodule AshPPlan.Planlaw.Supervisor do
  @moduledoc """
  OTP `Supervisor` for the `AshPPlan.Planlaw` Ring-0 worker pool.

  Under native BEAM with `Wasmex` loaded:
  - Precompiles ONE shared `Wasmex.Module` against a single `Wasmex.Engine`
    at supervisor boot (after FIPS 180-4 SHA-512 `ni:///sha-512;` admission).
  - Supervises `pool_size` (default `4`) isolated `AshPPlan.Planlaw.Adapter.Wasmex.Worker`
    GenServers that instantiate the shared module without hot-path recompilation
    (`hot_path_worker_recycle: false` by default).
  - Supervises the `AshPPlan.Planlaw.Adapter.Wasmex.Pool` coordinator.

  Under `FMAM_POPCORN=1` (where `adapter/wasmex.ex` is excluded via `mix.exs`)
  or `:prod` builds without `Wasmex`, initializes cleanly with zero NIF children
  so `AshPPlan.Planlaw.Adapter.Popcorn` handles structured `Popcorn.Proxy` calls.
  """

  use Supervisor

  @default_pool_size 4

  @doc "Default OTP worker pool size (`4`)."
  @spec default_pool_size() :: pos_integer()
  def default_pool_size, do: @default_pool_size

  @doc "Default registered pool server name (`AshPPlan.Planlaw.Adapter.Wasmex.Pool`)."
  @spec default_pool_name() :: atom()
  def default_pool_name, do: Module.concat([AshPPlan, Planlaw, Adapter, Wasmex, Pool])

  @doc "Start the Planlaw OTP pool supervisor."
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []) when is_list(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @impl Supervisor
  def init(opts) do
    pool_size = Keyword.get(opts, :pool_size, @default_pool_size)

    if not (is_integer(pool_size) and pool_size >= 1) do
      {:stop, {:invalid_pool_size, pool_size}}
    else
      do_init(opts, pool_size)
    end
  end

  defp do_init(opts, pool_size) do
    wasmex_adapter = Module.concat([AshPPlan, Planlaw, Adapter, Wasmex])

    if Code.ensure_loaded?(wasmex_adapter) and Code.ensure_loaded?(Wasmex) do
      pool_name = Keyword.get(opts, :pool_name, default_pool_name())
      precompile? = Keyword.get(opts, :precompile_shared_wasm_module, true)

      hot_recycle? =
        Keyword.get(
          opts,
          :hot_path_worker_recycle,
          wasmex_adapter.default_hot_path_worker_recycle()
        )

      worker_mod = Module.concat([wasmex_adapter, Worker])
      pool_mod = Module.concat([wasmex_adapter, Pool])

      worker_base_opts =
        opts
        |> Keyword.drop([:name, :pool_name, :pool_size])
        |> Keyword.put(:hot_path_worker_recycle, hot_recycle?)

      {worker_base_opts, precompiled_ok?} =
        if precompile? do
          case wasmex_adapter.precompile_shared_module(opts) do
            {:ok, %{engine: engine, module: module, wasm_ni_sha512: ni}} ->
              {worker_base_opts
               |> Keyword.put(:shared_engine, engine)
               |> Keyword.put(:shared_module, module)
               |> Keyword.put(:precompiled_ni_sha512, ni), true}

            {:error, refusal} ->
              {Keyword.put(worker_base_opts, :boot_error, refusal), false}
          end
        else
          {worker_base_opts, false}
        end

      workers =
        for idx <- 1..pool_size do
          w_opts = Keyword.put(worker_base_opts, :worker_index, idx)
          Supervisor.child_spec({worker_mod, w_opts}, id: {:planlaw_worker, idx})
        end

      pool_spec =
        Supervisor.child_spec(
          {pool_mod,
           [
             sup: self(),
             name: pool_name,
             pool_size: pool_size,
             hot_path_worker_recycle: hot_recycle?,
             precompile_shared_wasm_module: precompiled_ok?
           ]},
          id: :planlaw_pool
        )

      Supervisor.init(workers ++ [pool_spec], strategy: :one_for_one)
    else
      Supervisor.init([], strategy: :one_for_one)
    end
  end
end
