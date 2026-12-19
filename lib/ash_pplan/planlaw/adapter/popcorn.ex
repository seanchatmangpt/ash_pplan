defmodule AshPPlan.Planlaw.Adapter.Popcorn do
  @moduledoc """
  100% pure-Elixir `FMAM_POPCORN=1` Ring-0/Ring-1 adapter using structured
  `Popcorn.Proxy` message transport.

  Explicitly refuses dynamic JS eval/run escapes with `0xE864`.
  Zero NIFs, zero `Wasmex`, zero JSON on the internal seam, zero ambient clock.
  """

  @behaviour AshPPlan.Planlaw.Engine

  alias AshPPlan.Planlaw.Codec
  alias AshPPlan.Planlaw.Manifest

  @default_timeout 5_000
  @default_fuel 1_000_000
  @forbidden_js_token "Popcorn.JS" <> ".run"

  @impl AshPPlan.Planlaw.Engine
  @spec adapter_id() :: atom()
  def adapter_id, do: :popcorn_proxy

  @impl AshPPlan.Planlaw.Engine
  @spec available?(keyword()) :: boolean()
  def available?(opts \\ []) when is_list(opts) do
    with :ok <- check_proxy_policy(opts),
         {:ok, _proxy} <- resolve_proxy(opts),
         :ok <- maybe_verify_manifest(opts) do
      true
    else
      {:error, %{code: :"0xE864", reason: :popcorn_js_run_forbidden}} -> false
      {:error, %{code: :"0xE605", reason: :popcorn_proxy_unavailable}} -> false
      {:error, %{code: :"0xE501"}} -> false
      {:error, %{code: :"0xE811"}} -> false
      {:error, %{code: :"0xE812"}} -> false
      {:error, %{code: :"0xE824"}} -> false
      {:error, %{code: :"0xE880"}} -> false
      {:error, %{code: :"0xE882"}} -> false
    end
  end

  @impl AshPPlan.Planlaw.Engine
  @spec abi_version(keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
  def abi_version(opts \\ []) when is_list(opts) do
    with :ok <- check_proxy_policy(opts),
         {:ok, proxy} <- resolve_proxy(opts),
         :ok <- maybe_verify_manifest(opts),
         {:ok, ver} when is_integer(ver) and ver >= 1 <-
           dispatch_proxy(proxy, {:planlaw_proxy, :abi_version, <<>>, proxy_meta(opts)}, opts) do
      {:ok, ver}
    else
      {:ok, other} -> Codec.refuse(0xE502, %{detail: :unexpected_abi_version, value: other})
      {:error, _} = err -> err
    end
  end

  @impl AshPPlan.Planlaw.Engine
  @spec call_slice(0..0xFFFF | atom(), binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def call_slice(opcode, payload, opts \\ []) when is_binary(payload) and is_list(opts) do
    with :ok <- check_proxy_policy(opts),
         {:ok, code} <- Codec.resolve_opcode(opcode),
         {:ok, proxy} <- resolve_proxy(opts),
         :ok <- maybe_verify_manifest(opts),
         request = Codec.encode_request(code, payload),
         {:ok, response} when is_binary(response) <-
           dispatch_proxy(proxy, {:planlaw_proxy, :slice, request, proxy_meta(opts)}, opts) do
      Codec.decode_response(response)
    else
      {:ok, other} -> Codec.refuse(0xE502, %{detail: :non_binary_proxy_response, value: other})
      {:error, _} = err -> err
    end
  end

  @impl AshPPlan.Planlaw.Engine
  @spec call_aod(binary(), keyword()) :: {:ok, map()} | {:error, term()}
  def call_aod(frame, opts \\ []) when is_binary(frame) and is_list(opts) do
    with :ok <- check_proxy_policy(opts),
         :ok <- Codec.verify_aod_sealed(frame),
         {:ok, proxy} <- resolve_proxy(opts),
         :ok <- maybe_verify_manifest(opts),
         {:ok, response} when is_binary(response) <-
           dispatch_proxy(proxy, {:planlaw_proxy, :aod, frame, proxy_meta(opts)}, opts) do
      Codec.decode_aod_response(response)
    else
      {:ok, other} -> Codec.refuse(0xE502, %{detail: :non_binary_proxy_response, value: other})
      {:error, _} = err -> err
    end
  end

  @impl AshPPlan.Planlaw.Engine
  @spec seal(binary() | map() | keyword(), keyword()) :: {:ok, map()} | {:error, term()}
  def seal(request_or_params, opts \\ []) when is_list(opts) do
    with :ok <- check_proxy_policy(opts),
         {:ok, request} <- encode_seal_arg(request_or_params),
         {:ok, proxy} <- resolve_proxy(opts),
         :ok <- maybe_verify_manifest(opts),
         {:ok, response} when is_binary(response) <-
           dispatch_proxy(proxy, {:planlaw_proxy, :seal, request, proxy_meta(opts)}, opts) do
      Codec.decode_seal_response(response)
    else
      {:ok, other} -> Codec.refuse(0xE502, %{detail: :non_binary_proxy_response, value: other})
      {:error, _} = err -> err
    end
  end

  @doc """
  Enforce the static Popcorn 1.0.x structured-proxy policy (`0xE864` on any
  dynamic JS eval/run escape).
  """
  @spec check_proxy_policy(keyword()) :: :ok | {:error, Codec.g_hex_refusal()}
  def check_proxy_policy(opts) when is_list(opts) do
    js_eval? = Keyword.get(opts, :js_eval, false) not in [false, nil]
    js_run? = Keyword.get(opts, :use_js_run, false) not in [false, nil]
    transport = Keyword.get(opts, :transport)
    source = Keyword.get(opts, :proxy_source, "")

    cond do
      js_eval? or js_run? ->
        Codec.refuse(0xE864, %{reason: :popcorn_js_run_forbidden})

      transport in [:js_run, :js_eval, :popcorn_js_run] ->
        Codec.refuse(0xE864, %{reason: :popcorn_js_run_forbidden, transport: transport})

      not is_binary(source) ->
        Codec.refuse(0xE864, %{reason: :popcorn_js_run_forbidden, detail: :invalid_proxy_source})

      String.contains?(source, @forbidden_js_token) ->
        Codec.refuse(0xE864, %{reason: :popcorn_js_run_forbidden})

      true ->
        :ok
    end
  end

  # -- Private helpers --------------------------------------------------------

  defp encode_seal_arg(bin) when is_binary(bin), do: {:ok, bin}

  defp encode_seal_arg(params) when is_map(params) or is_list(params),
    do: Codec.encode_seal_request(params)

  defp encode_seal_arg(_), do: Codec.refuse(0xE502, %{detail: :invalid_seal_request})

  defp resolve_proxy(opts) do
    case Keyword.get(opts, :popcorn_proxy, Application.get_env(:ash_pplan, :popcorn_proxy)) do
      nil ->
        Codec.refuse(0xE605, %{reason: :popcorn_proxy_unavailable})

      proxy ->
        {:ok, proxy}
    end
  end

  defp maybe_verify_manifest(opts) do
    if Keyword.get(opts, :verify_manifest, false) do
      case Manifest.verify(opts) do
        {:ok, _} -> :ok
        {:error, _} = err -> err
      end
    else
      :ok
    end
  end

  defp proxy_meta(opts) do
    %{
      protocol: Codec.protocol_id(),
      fuel: Keyword.get(opts, :fuel, @default_fuel),
      timeout: Keyword.get(opts, :timeout, @default_timeout)
    }
  end

  defp dispatch_proxy(fun, msg, _opts) when is_function(fun, 1) do
    normalize_proxy_reply(fun.(msg))
  end

  defp dispatch_proxy({mod, fun}, msg, _opts) when is_atom(mod) and is_atom(fun) do
    normalize_proxy_reply(apply(mod, fun, [msg]))
  end

  defp dispatch_proxy(server, msg, opts) when is_pid(server) or is_atom(server) do
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    try do
      normalize_proxy_reply(GenServer.call(server, msg, timeout))
    catch
      :exit, reason -> Codec.refuse(0xE605, %{reason: :popcorn_proxy_exit, detail: reason})
    end
  end

  defp dispatch_proxy(other, _msg, _opts) do
    Codec.refuse(0xE502, %{reason: :invalid_popcorn_proxy, proxy: other})
  end

  defp normalize_proxy_reply({:ok, _} = ok), do: ok
  defp normalize_proxy_reply({:error, _} = err), do: err
  defp normalize_proxy_reply(bin) when is_binary(bin), do: {:ok, bin}
  defp normalize_proxy_reply(other), do: {:ok, other}
end
