defmodule AshPPlan.Planlaw.Engine do
  @moduledoc """
  `@behaviour` and Ring-0/Ring-1 execution facade for `planlaw_wasm.wasm`.

  Routes binary `planlaw-slice-v1`, `PLAWAOD1`, and `planlaw_seal` operations
  through the active profile adapter:
  - `AshPPlan.Planlaw.Adapter.Wasmex` (OTP worker pool on native BEAM when `Wasmex` is loaded)
  - `AshPPlan.Planlaw.Adapter.Popcorn` (100% pure-Elixir structured `Popcorn.Proxy` adapter under `FMAM_POPCORN=1`)

  100% pure Elixir (`FMAM_POPCORN=1` safe), zero JSON, zero ambient wall clock.
  """

  alias AshPPlan.Planlaw.Codec

  @type refusal :: Codec.g_hex_refusal()

  @callback adapter_id() :: atom()
  @callback available?(opts :: keyword()) :: boolean()
  @callback abi_version(opts :: keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
  @callback call_slice(opcode :: 0..0xFFFF | atom(), payload :: binary(), opts :: keyword()) ::
              {:ok, binary()} | {:error, term()}
  @callback call_aod(frame :: binary(), opts :: keyword()) :: {:ok, map()} | {:error, term()}
  @callback seal(request_or_params :: binary() | map() | keyword(), opts :: keyword()) ::
              {:ok, map()} | {:error, term()}

  @doc "Default adapter module for the current build/runtime profile."
  @spec default_adapter() :: module()
  def default_adapter do
    wasmex_adapter = Module.concat([AshPPlan, Planlaw, Adapter, Wasmex])

    if Code.ensure_loaded?(wasmex_adapter) and Code.ensure_loaded?(Wasmex) do
      wasmex_adapter
    else
      AshPPlan.Planlaw.Adapter.Popcorn
    end
  end

  @doc "Resolve the adapter module from `opts[:adapter]` or `:ash_pplan, :planlaw_adapter`."
  @spec adapter(keyword()) :: module()
  def adapter(opts \\ []) when is_list(opts) do
    Keyword.get(opts, :adapter) ||
      Application.get_env(:ash_pplan, :planlaw_adapter) ||
      default_adapter()
  end

  @doc "Return `true` when the resolved adapter is loaded and ready to serve verified calls."
  @spec available?(keyword()) :: boolean()
  def available?(opts \\ []) when is_list(opts) do
    mod = adapter(opts)
    Code.ensure_loaded?(mod) and mod.available?(opts)
  end

  @doc "Query `planlaw_abi_version()` through the active adapter."
  @spec abi_version(keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
  def abi_version(opts \\ []) when is_list(opts) do
    with {:ok, mod} <- ensure_adapter(opts) do
      mod.abi_version(opts)
    end
  end

  @doc """
  Execute a `planlaw-slice-v1` opcode (`0x0301..=0x0320` or atom name) with a binary payload.
  """
  @spec call(0..0xFFFF | atom(), binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def call(opcode, payload, opts \\ []) when is_binary(payload) and is_list(opts) do
    call_slice(opcode, payload, opts)
  end

  @doc "Execute a `planlaw-slice-v1` opcode through the active adapter."
  @spec call_slice(0..0xFFFF | atom(), binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def call_slice(opcode, payload, opts \\ []) when is_binary(payload) and is_list(opts) do
    with {:ok, code} <- Codec.resolve_opcode(opcode),
         {:ok, mod} <- ensure_adapter(opts) do
      mod.call_slice(code, payload, opts)
    end
  end

  @doc "Execute a sealed `PLAWAOD1` frame through `planlaw_execute_aod`."
  @spec call_aod(binary(), keyword()) :: {:ok, map()} | {:error, term()}
  def call_aod(frame, opts \\ []) when is_binary(frame) and is_list(opts) do
    with {:ok, mod} <- ensure_adapter(opts) do
      mod.call_aod(frame, opts)
    end
  end

  @doc "Seal a receipt via `planlaw_seal`."
  @spec seal(binary() | map() | keyword(), keyword()) :: {:ok, map()} | {:error, term()}
  def seal(request_or_params, opts \\ []) when is_list(opts) do
    with {:ok, mod} <- ensure_adapter(opts) do
      mod.seal(request_or_params, opts)
    end
  end

  defp ensure_adapter(opts) do
    mod = adapter(opts)

    if Code.ensure_loaded?(mod) do
      {:ok, mod}
    else
      Codec.refuse(0xE605, %{reason: :adapter_not_loaded, adapter: mod})
    end
  end
end
