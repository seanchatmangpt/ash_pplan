defmodule AshPPlan.Planlaw.Adapter.Wasmex do
  @moduledoc """
  Supervised OTP worker-pool adapter executing `priv/wasm/planlaw_wasm.wasm`
  (`wasm32-unknown-unknown`) via `Wasmex` (`0.18.x`).

  Excluded from `FMAM_POPCORN=1` wafer builds via `mix.exs` (`popcorn_excluded?/1`).
  Uses `Code.ensure_loaded?/1` + `apply/3` for `Wasmex` so `:prod` builds without
  `:dev`/`:test` dependencies still compile cleanly with zero warnings.

  Security & memory invariants (`v26.12.18`):
  - Pre-loads and precompiles ONE shared `Wasmex.Module` at supervisor boot from
    FIPS 180-4 SHA-512 `ni:///sha-512;`-verified WASM bytes (`<= 524_288` B, zero
    Section-2 host imports, all 11 required exports; `0xE811` on tamper).
  - Isolates each `Wasmex` instance in its own `GenServer` worker (`Worker`),
    supervised by `AshPPlan.Planlaw.Supervisor` (default pool size `4`).
  - Disables synchronous hot-path worker recycling (`hot_path_worker_recycle = false`
    by default), eliminating Pass-2 `p99.9` spikes while still recovering on WASM faults.
  - Always frees both input and output slice/AoD linear-memory slots (`0` growth)
    and exposes `memory_pages/1` for `100,000`-call `delta_pages == 0` soak checks.
  - Injects explicit deterministic seed (`planlaw_set_seed`) and tick (`planlaw_set_tick`).
  """

  @behaviour AshPPlan.Planlaw.Engine

  import Bitwise

  alias AshPPlan.Planlaw
  alias AshPPlan.Planlaw.Codec
  alias AshPPlan.Planlaw.Manifest

  @default_pool_size 4
  @default_max_calls 256
  @default_hot_path_worker_recycle false
  @default_fuel 1_000_000
  @default_timeout 5_000
  @wasm_page_bytes 65_536
  @max_u32 0xFFFF_FFFF
  @max_u64 0xFFFF_FFFF_FFFF_FFFF

  @doc "Default worker pool size (`4`)."
  @spec default_pool_size() :: pos_integer()
  def default_pool_size, do: @default_pool_size

  @doc "Default call ceiling per worker when `hot_path_worker_recycle: true` (`256`)."
  @spec default_max_calls() :: pos_integer()
  def default_max_calls, do: @default_max_calls

  @doc "Default hot-path synchronous worker recycle policy (`false`)."
  @spec default_hot_path_worker_recycle() :: boolean()
  def default_hot_path_worker_recycle, do: @default_hot_path_worker_recycle

  @impl AshPPlan.Planlaw.Engine
  @spec adapter_id() :: atom()
  def adapter_id, do: :wasmex_pool

  @impl AshPPlan.Planlaw.Engine
  @spec available?(keyword()) :: boolean()
  def available?(opts \\ []) when is_list(opts) do
    wasmex_loaded?() and
      match?(
        {:ok, _},
        Planlaw.verify_ni_artifact(Keyword.put_new(opts, :tamper_code, :"0xE811"))
      ) and
      if(Keyword.get(opts, :verify_manifest, false),
        do: match?({:ok, _}, Manifest.verify(opts)),
        else: true
      )
  end

  @impl AshPPlan.Planlaw.Engine
  @spec abi_version(keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
  def abi_version(opts \\ []) when is_list(opts) do
    dispatch(:abi_version, <<>>, opts)
  end

  @impl AshPPlan.Planlaw.Engine
  @spec call_slice(0..0xFFFF | atom(), binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def call_slice(opcode, payload, opts \\ []) when is_binary(payload) and is_list(opts) do
    with {:ok, code} <- Codec.resolve_opcode(opcode) do
      request = Codec.encode_request(code, payload)

      with {:ok, response} <- dispatch(:slice, request, opts) do
        Codec.decode_response(response)
      end
    end
  end

  @impl AshPPlan.Planlaw.Engine
  @spec call_aod(binary(), keyword()) :: {:ok, map()} | {:error, term()}
  def call_aod(frame, opts \\ []) when is_binary(frame) and is_list(opts) do
    with :ok <- Codec.verify_aod_sealed(frame),
         {:ok, response} <- dispatch(:aod, frame, opts) do
      Codec.decode_aod_response(response)
    end
  end

  @impl AshPPlan.Planlaw.Engine
  @spec seal(binary() | map() | keyword(), keyword()) :: {:ok, map()} | {:error, term()}
  def seal(request_or_params, opts \\ []) when is_list(opts) do
    with {:ok, request} <- encode_seal_arg(request_or_params),
         {:ok, response} <- dispatch(:seal, request, opts) do
      Codec.decode_seal_response(response)
    end
  end

  @doc "Return live pool and per-worker statistics for `pool`."
  @spec pool_stats(GenServer.server()) :: {:ok, map()} | {:error, term()}
  def pool_stats(pool \\ AshPPlan.Planlaw.Adapter.Wasmex.Pool) do
    case resolve_pool_pid(pool) do
      nil ->
        Codec.refuse(0xE605, %{reason: :pool_not_started, pool: pool})

      pid ->
        GenServer.call(pid, :stats, @default_timeout)
    end
  end

  @doc """
  Return linear memory page count (`65_536` bytes/page) for a supervised pool,
  worker pid, or raw `Wasmex` instance pid.
  """
  @spec memory_pages(GenServer.server()) :: {:ok, non_neg_integer()} | {:error, term()}
  def memory_pages(server \\ AshPPlan.Planlaw.Adapter.Wasmex.Pool) do
    case resolve_pool_pid(server) do
      nil ->
        Codec.refuse(0xE605, %{reason: :pool_not_started, pool: server})

      pid ->
        try do
          GenServer.call(pid, :memory_pages, @default_timeout)
        catch
          :exit, _ ->
            read_wasmex_memory_pages(pid)
        end
    end
  end

  @doc """
  Verify `priv/wasm/planlaw_wasm.wasm` (SHA-512 `ni:///sha-512;`, zero imports,
  all 11 exports) and compile ONE shared `Wasmex.Module` on a shared `Wasmex.Engine`.
  """
  @spec precompile_shared_module(keyword()) ::
          {:ok, %{engine: term(), module: term(), wasm_ni_sha512: String.t()}}
          | {:error, term()}
  def precompile_shared_module(opts \\ []) when is_list(opts) do
    with :ok <- ensure_wasmex(),
         verify_opts = [
           wasm_path: Keyword.get(opts, :wasm_path, Planlaw.pinned_wasm_path()),
           expected_ni_sha512:
             Keyword.get(opts, :expected_ni_sha512, Planlaw.default_ni_sha512()),
           tamper_code: :"0xE811"
         ],
         {:ok, meta} <- Planlaw.verify_ni_artifact(verify_opts) do
      engine = apply(Wasmex.Engine, :default, [])

      with {:ok, boot_store} <- apply(Wasmex.Store, :new, [nil, engine]),
           {:ok, module} <- apply(Wasmex.Module, :compile, [boot_store, meta.bytes]) do
        {:ok, %{engine: engine, module: module, wasm_ni_sha512: meta.ni_sha512}}
      else
        {:error, reason} ->
          Codec.refuse(0xE605, %{reason: :wasmex_precompile_failed, detail: reason})
      end
    end
  end

  @doc false
  def wasmex_loaded?, do: Code.ensure_loaded?(Wasmex)

  # -- Dispatch & Ephemeral Fallback -----------------------------------------

  defp dispatch(op, payload, opts) do
    with :ok <- ensure_wasmex(),
         :ok <- maybe_verify_before_call(opts) do
      pool = Keyword.get(opts, :pool, AshPPlan.Planlaw.Adapter.Wasmex.Pool)
      timeout = Keyword.get(opts, :timeout, @default_timeout)
      fuel = Keyword.get(opts, :fuel, @default_fuel)
      use_pool? = can_use_pool?(pool, opts)

      cond do
        use_pool? ->
          execute_via_pool(pool, {op, payload, fuel, timeout}, timeout)

        Keyword.get(opts, :require_pool, false) ->
          Codec.refuse(0xE605, %{reason: :pool_not_started, pool: pool})

        true ->
          execute_ephemeral(op, payload, fuel, timeout, opts)
      end
    end
  end

  defp can_use_pool?(pool, opts) do
    not Keyword.has_key?(opts, :wasm_path) and
      not Keyword.has_key?(opts, :expected_ni_sha512) and
      not is_nil(resolve_pool_pid(pool))
  end

  defp resolve_pool_pid(pid) when is_pid(pid), do: if(Process.alive?(pid), do: pid, else: nil)
  defp resolve_pool_pid(name) when is_atom(name), do: Process.whereis(name)
  defp resolve_pool_pid(_), do: nil

  defp maybe_verify_before_call(opts) do
    must_verify_manifest? = Keyword.get(opts, :verify_manifest, false)

    must_verify_wasm? =
      Keyword.get(opts, :verify_on_call, false) or
        Keyword.has_key?(opts, :wasm_path) or
        Keyword.has_key?(opts, :expected_ni_sha512)

    with :ok <-
           (if must_verify_manifest? do
              case Manifest.verify(opts) do
                {:ok, _} -> :ok
                {:error, _} = err -> err
              end
            else
              :ok
            end),
         :ok <-
           (if must_verify_wasm? do
              case Planlaw.verify_ni_artifact(Keyword.put_new(opts, :tamper_code, :"0xE811")) do
                {:ok, _} -> :ok
                {:error, _} = err -> err
              end
            else
              :ok
            end) do
      :ok
    end
  end

  defp execute_via_pool(pool, msg, timeout) do
    pool_mod = AshPPlan.Planlaw.Adapter.Wasmex.Pool

    case pool_mod.fast_pick_worker(pool) do
      {:ok, worker_pid} ->
        try do
          GenServer.call(worker_pid, msg, timeout)
        catch
          :exit, reason ->
            Codec.refuse(0xE605, %{reason: :worker_exit, detail: reason})
        end

      :fallback ->
        case pool_mod.checkout(pool, timeout) do
          {:ok, worker_pid} ->
            try do
              GenServer.call(worker_pid, msg, timeout)
            catch
              :exit, reason ->
                Codec.refuse(0xE605, %{reason: :worker_exit, detail: reason})
            after
              pool_mod.checkin(pool, worker_pid)
            end

          {:error, _} = err ->
            err
        end
    end
  end

  defp execute_ephemeral(op, payload, fuel, timeout, opts) do
    verify_opts = Keyword.put_new(opts, :tamper_code, :"0xE811")
    seed = Keyword.get(opts, :seed, <<0::256>>)
    tick = Keyword.get(opts, :tick, 0)

    with {:ok, meta} <- Planlaw.verify_ni_artifact(verify_opts),
         {:ok, wasmex_pid} <- start_wasmex_instance(meta.bytes, seed, tick, timeout) do
      try do
        run_wasmex_op(wasmex_pid, op, payload, fuel, timeout)
      after
        stop_wasmex_instance(wasmex_pid)
      end
    end
  end

  defp ensure_wasmex do
    if wasmex_loaded?() do
      :ok
    else
      Codec.refuse(0xE605, %{reason: :wasmex_not_loaded})
    end
  end

  defp encode_seal_arg(bin) when is_binary(bin), do: {:ok, bin}

  defp encode_seal_arg(params) when is_map(params) or is_list(params),
    do: Codec.encode_seal_request(params)

  defp encode_seal_arg(_), do: Codec.refuse(0xE502, %{detail: :invalid_seal_request})

  # -- Low-level Wasmex ABI helpers (shared by Worker and ephemeral mode) -----

  @doc false
  def start_wasmex_instance(wasm_bytes, seed, tick, timeout \\ @default_timeout)
      when is_binary(wasm_bytes) do
    case apply(Wasmex, :start_link, [%{bytes: wasm_bytes, imports: %{}}]) do
      {:ok, pid} ->
        with :ok <- set_seed(pid, seed, timeout),
             :ok <- set_tick(pid, tick, timeout) do
          {:ok, pid}
        else
          {:error, _} = err ->
            stop_wasmex_instance(pid)
            err
        end

      {:error, reason} ->
        Codec.refuse(0xE605, %{reason: :wasmex_start_failed, detail: reason})
    end
  end

  @doc false
  def start_wasmex_from_module(engine, module, seed, tick, timeout \\ @default_timeout) do
    with {:ok, store} <- apply(Wasmex.Store, :new, [nil, engine]),
         {:ok, pid} <- apply(Wasmex, :start_link, [%{store: store, module: module, imports: %{}}]) do
      with {:ok, memory} <- apply(Wasmex, :memory, [pid]),
           {:ok, instance} <- apply(Wasmex, :instance, [pid]),
           target = %{pid: pid, store: store, memory: memory, instance: instance},
           :ok <- set_seed(target, seed, timeout),
           :ok <- set_tick(target, tick, timeout) do
        {:ok, target}
      else
        {:error, _} = err ->
          stop_wasmex_instance(pid)
          err
      end
    else
      {:error, reason} ->
        Codec.refuse(0xE605, %{reason: :wasmex_start_failed, detail: reason})
    end
  end

  @doc false
  def fetch_handles(pid) when is_pid(pid) do
    with {:ok, store} <- apply(Wasmex, :store, [pid]),
         {:ok, memory} <- apply(Wasmex, :memory, [pid]),
         {:ok, instance} <- apply(Wasmex, :instance, [pid]) do
      {:ok, %{pid: pid, store: store, memory: memory, instance: instance}}
    end
  end

  @doc false
  def read_wasmex_memory_pages(%{store: store, memory: memory}) do
    {:ok, read_pages_from_handles(store, memory)}
  rescue
    e -> {:error, {:wasm_fault, e}}
  end

  def read_wasmex_memory_pages(pid) when is_pid(pid) do
    with {:ok, %{store: store, memory: memory}} <- fetch_handles(pid) do
      {:ok, read_pages_from_handles(store, memory)}
    else
      {:error, reason} -> {:error, {:wasm_fault, reason}}
    end
  end

  def read_wasmex_memory_pages(_), do: {:error, {:wasm_fault, :invalid_wasmex_target}}

  defp read_pages_from_handles(store, memory) do
    _ = Code.ensure_loaded?(Wasmex.Memory)

    cond do
      function_exported?(Wasmex.Memory, :length, 2) ->
        apply(Wasmex.Memory, :length, [store, memory])

      function_exported?(Wasmex.Memory, :length, 1) ->
        apply(Wasmex.Memory, :length, [memory])

      true ->
        bytes = apply(Wasmex.Memory, :size, [store, memory])
        div(bytes, @wasm_page_bytes)
    end
  end

  @doc false
  def stop_wasmex_instance(%{pid: pid}), do: stop_wasmex_instance(pid)

  def stop_wasmex_instance(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      mref = Process.monitor(pid)

      try do
        GenServer.stop(pid, :normal, 1_000)
      catch
        :exit, _ ->
          if Process.alive?(pid), do: Process.exit(pid, :kill)
      end

      receive do
        {:DOWN, ^mref, :process, ^pid, _reason} -> :ok
      after
        500 -> Process.demonitor(mref, [:flush])
      end
    end

    :ok
  end

  def stop_wasmex_instance(_), do: :ok

  @doc false
  def run_wasmex_op(target, :abi_version, _payload, _fuel, timeout) do
    case call_wasm(target, "planlaw_abi_version", [], timeout) do
      {:ok, [ver]} when is_integer(ver) -> {:ok, band(ver, @max_u32)}
      {:ok, other} -> {:error, {:wasm_fault, {:unexpected_abi_version, other}}}
      {:error, reason} -> {:error, {:wasm_fault, reason}}
    end
  end

  def run_wasmex_op(target, :slice, request, fuel, timeout) do
    exec_export(target, request, fuel, "planlaw_alloc", "planlaw_exec", "planlaw_free", timeout)
  end

  def run_wasmex_op(target, :aod, frame, fuel, timeout) do
    exec_export(
      target,
      frame,
      fuel,
      "planlaw_alloc_aod",
      "planlaw_execute_aod",
      "planlaw_free_aod",
      timeout
    )
  end

  def run_wasmex_op(target, :seal, request, fuel, timeout) do
    exec_export(target, request, fuel, "planlaw_alloc", "planlaw_seal", "planlaw_free", timeout)
  end

  defp target_pid(%{pid: pid}), do: pid
  defp target_pid(pid) when is_pid(pid), do: pid

  defp set_seed(target, nil, timeout) do
    case call_wasm(target, "planlaw_set_seed", [0], timeout) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, {:wasm_fault, reason}}
    end
  end

  defp set_seed(target, <<_::binary-size(32)>> = seed, timeout) do
    with {:ok, ptr} <- alloc_export(target, "planlaw_alloc", 32, timeout) do
      try do
        with :ok <- write_mem(target, ptr, seed),
             {:ok, _} <- call_wasm(target, "planlaw_set_seed", [to_wasm_i32(ptr)], timeout) do
          :ok
        else
          {:error, {:wasm_fault, _}} = err -> err
          {:error, reason} -> {:error, {:wasm_fault, reason}}
        end
      after
        free_export(target, "planlaw_free", ptr, 32)
      end
    end
  end

  defp set_seed(_target, _seed, _timeout),
    do: Codec.refuse(0xE502, %{detail: :seed_must_be_32_bytes})

  defp set_tick(_target, nil, _timeout), do: :ok

  defp set_tick(target, tick, timeout) when is_integer(tick) and tick >= 0 and tick <= @max_u64 do
    case call_wasm(target, "planlaw_set_tick", [to_wasm_i64(tick)], timeout) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, {:wasm_fault, reason}}
    end
  end

  defp exec_export(target, <<>>, fuel, _alloc_name, exec_name, free_name, timeout) do
    call_and_read(target, 0, 0, fuel, exec_name, free_name, timeout)
  end

  defp exec_export(target, request, fuel, alloc_name, exec_name, free_name, timeout) do
    len = byte_size(request)

    if len > @max_u32 do
      Codec.refuse(0xE507, %{byte_size: len})
    else
      with {:ok, ptr} <- alloc_export(target, alloc_name, len, timeout) do
        try do
          case write_mem(target, ptr, request) do
            :ok ->
              call_and_read(target, ptr, len, fuel, exec_name, free_name, timeout)

            {:error, _} = err ->
              err
          end
        after
          free_export(target, free_name, ptr, len)
        end
      end
    end
  end

  defp call_and_read(target, ptr, len, fuel, exec_name, free_name, timeout) do
    args = [to_wasm_i32(ptr), to_wasm_i32(len), to_wasm_i64(min(fuel, @max_u64))]

    case call_wasm(target, exec_name, args, timeout) do
      {:ok, [packed]} when is_integer(packed) ->
        out_ptr = band(bsr(packed, 32), @max_u32)
        out_len = band(packed, @max_u32)

        if out_ptr == 0 do
          {:error, {:wasm_fault, :null_response_pointer}}
        else
          try do
            read_mem(target, out_ptr, out_len)
          after
            free_export(target, free_name, out_ptr, out_len)
          end
        end

      {:ok, other} ->
        {:error, {:wasm_fault, {:unexpected_exec_return, other}}}

      {:error, reason} ->
        {:error, {:wasm_fault, reason}}
    end
  end

  defp alloc_export(target, export_name, len, timeout) do
    case call_wasm(target, export_name, [to_wasm_i32(len)], timeout) do
      {:ok, [ptr]} when is_integer(ptr) ->
        case band(ptr, @max_u32) do
          0 -> Codec.refuse(0xE507, %{reason: :wasm_arena_ceiling, requested: len})
          uptr -> {:ok, uptr}
        end

      {:ok, other} ->
        {:error, {:wasm_fault, {:unexpected_alloc_return, other}}}

      {:error, reason} ->
        {:error, {:wasm_fault, reason}}
    end
  end

  @doc "Verify soak linear-memory page delta is zero; returns `{:error, 0xE90D}` on growth."
  @spec verify_soak_page_delta(non_neg_integer(), non_neg_integer()) ::
          :ok | {:error, Codec.g_hex_refusal()}
  def verify_soak_page_delta(before_pages, after_pages)
      when is_integer(before_pages) and before_pages >= 0 and is_integer(after_pages) and
             after_pages >= 0 do
    if after_pages == before_pages do
      :ok
    else
      Codec.refuse(0xE90D, %{
        reason: :wasm_soak_page_growth,
        before_pages: before_pages,
        after_pages: after_pages,
        delta_pages: after_pages - before_pages
      })
    end
  end

  defp free_export(target, export_name, ptr, len) do
    pid = target_pid(target)

    if ptr > 0 and Process.alive?(pid) do
      case call_wasm(target, export_name, [to_wasm_i32(ptr), to_wasm_i32(len)], @default_timeout) do
        {:ok, _} -> :ok
        :ok -> :ok
        {:error, reason} -> {:error, {:free_failed, export_name, reason}}
        other -> {:error, {:free_failed, export_name, other}}
      end
    else
      :ok
    end
  catch
    :exit, reason -> {:error, {:free_failed, export_name, {:exit, reason}}}
  end

  defp call_wasm(%{store: store, instance: instance}, name, args, timeout)
       when not is_nil(store) and not is_nil(instance) do
    ref = make_ref()
    native_timeout = if timeout == :infinity, do: nil, else: timeout

    case apply(Wasmex.Instance, :call_exported_function, [
           store,
           instance,
           name,
           args,
           {self(), ref},
           native_timeout
         ]) do
      :ok ->
        wait_timeout = if timeout == :infinity, do: :infinity, else: timeout + 500

        receive do
          {^ref, result} -> result
        after
          wait_timeout -> {:error, :wasm_call_timeout}
        end

      {:error, _} = err ->
        err
    end
  end

  defp call_wasm(target, name, args, timeout) do
    apply(Wasmex, :call_function, [target_pid(target), name, args, timeout])
  end

  defp write_mem(%{store: store, memory: mem}, ptr, bin) do
    case apply(Wasmex.Memory, :write_binary, [store, mem, ptr, bin]) do
      :ok -> :ok
      {:error, reason} -> {:error, {:wasm_fault, reason}}
    end
  end

  defp write_mem(pid, ptr, bin) when is_pid(pid) do
    with {:ok, store} <- apply(Wasmex, :store, [pid]),
         {:ok, mem} <- apply(Wasmex, :memory, [pid]),
         :ok <- apply(Wasmex.Memory, :write_binary, [store, mem, ptr, bin]) do
      :ok
    else
      {:error, reason} -> {:error, {:wasm_fault, reason}}
    end
  end

  defp read_mem(%{store: store, memory: mem}, ptr, len) do
    case apply(Wasmex.Memory, :read_binary, [store, mem, ptr, len]) do
      {:ok, bin} when is_binary(bin) -> {:ok, bin}
      bin when is_binary(bin) -> {:ok, bin}
      {:error, reason} -> {:error, {:wasm_fault, reason}}
    end
  end

  defp read_mem(pid, ptr, len) when is_pid(pid) do
    with {:ok, store} <- apply(Wasmex, :store, [pid]),
         {:ok, mem} <- apply(Wasmex, :memory, [pid]) do
      case apply(Wasmex.Memory, :read_binary, [store, mem, ptr, len]) do
        {:ok, bin} when is_binary(bin) -> {:ok, bin}
        bin when is_binary(bin) -> {:ok, bin}
        {:error, reason} -> {:error, {:wasm_fault, reason}}
      end
    else
      {:error, reason} -> {:error, {:wasm_fault, reason}}
    end
  end

  defp to_wasm_i32(u) when is_integer(u) and u >= 0 and u <= @max_u32 do
    <<s::32-signed>> = <<u::32-unsigned>>
    s
  end

  defp to_wasm_i64(u) when is_integer(u) and u >= 0 and u <= @max_u64 do
    <<s::64-signed>> = <<u::64-unsigned>>
    s
  end

  defmodule Worker do
    @moduledoc """
    Isolated `GenServer` owning a single SHA-512-verified `Wasmex` instance.

    Instantiates the supervisor-precompiled shared `Wasmex.Module` when supplied
    (zero per-worker WASM compile) and disables synchronous hot-path worker
    recycling (`hot_path_worker_recycle: false` by default) to keep `p99.9` flat.
    Recovers deterministically after any `:wasm_fault` or when
    `hot_path_worker_recycle: true` hits `max_calls`.
    """

    use GenServer

    alias AshPPlan.Planlaw
    alias AshPPlan.Planlaw.Adapter.Wasmex, as: Adapter

    @doc "Start an isolated Planlaw `Wasmex` worker."
    @spec start_link(keyword()) :: GenServer.on_start()
    def start_link(opts \\ []) when is_list(opts) do
      GenServer.start_link(__MODULE__, opts)
    end

    @impl GenServer
    def init(opts) do
      Process.flag(:trap_exit, true)
      Process.flag(:priority, :high)

      case Keyword.get(opts, :boot_error) do
        nil ->
          wasm_path = Keyword.get(opts, :wasm_path, Planlaw.pinned_wasm_path())
          expected_ni = Keyword.get(opts, :expected_ni_sha512, Planlaw.default_ni_sha512())
          max_calls = Keyword.get(opts, :max_calls, Adapter.default_max_calls())

          hot_recycle? =
            Keyword.get(
              opts,
              :hot_path_worker_recycle,
              Adapter.default_hot_path_worker_recycle()
            )

          seed = Keyword.get(opts, :seed, <<0::256>>)
          tick = Keyword.get(opts, :tick, 0)
          worker_index = Keyword.get(opts, :worker_index, 1)

          state = %{
            worker_index: worker_index,
            wasm_path: wasm_path,
            expected_ni_sha512: expected_ni,
            max_calls: max_calls,
            hot_path_worker_recycle: hot_recycle?,
            shared_engine: Keyword.get(opts, :shared_engine),
            shared_module: Keyword.get(opts, :shared_module),
            precompiled_ni_sha512: Keyword.get(opts, :precompiled_ni_sha512),
            seed: seed,
            tick: tick,
            wasmex_pid: nil,
            wasmex_store: nil,
            wasmex_memory: nil,
            wasmex_instance: nil,
            wasm_ni_sha512: nil,
            call_count: 0,
            total_calls: 0,
            recycle_count: 0
          }

          case boot_wasmex(state) do
            {:ok, booted} -> {:ok, booted}
            {:error, refusal} -> {:stop, refusal}
          end

        refusal ->
          {:stop, refusal}
      end
    end

    @impl GenServer
    def handle_call(:memory_pages, _from, state) do
      reply =
        case state do
          %{wasmex_pid: pid, wasmex_store: store, wasmex_memory: mem}
          when is_pid(pid) and not is_nil(store) and not is_nil(mem) ->
            if Process.alive?(pid) do
              Adapter.read_wasmex_memory_pages(%{store: store, memory: mem})
            else
              {:error, {:wasm_fault, :worker_instance_dead}}
            end

          %{wasmex_pid: pid} when is_pid(pid) ->
            Adapter.read_wasmex_memory_pages(pid)

          _ ->
            {:error, {:wasm_fault, :worker_instance_not_booted}}
        end

      {:reply, reply, state}
    end

    def handle_call(:worker_stats, _from, state) do
      mem_pages =
        case state do
          %{wasmex_pid: pid, wasmex_store: store, wasmex_memory: mem}
          when is_pid(pid) and not is_nil(store) and not is_nil(mem) ->
            case Adapter.read_wasmex_memory_pages(%{store: store, memory: mem}) do
              {:ok, p} -> p
              _ -> nil
            end

          _ ->
            nil
        end

      stats = %{
        pid: self(),
        worker_index: state.worker_index,
        wasmex_pid: state.wasmex_pid,
        wasm_ni_sha512: state.wasm_ni_sha512,
        shared_module?: not is_nil(state.shared_module),
        hot_path_worker_recycle: state.hot_path_worker_recycle,
        memory_pages: mem_pages,
        call_count: state.call_count,
        total_calls: state.total_calls,
        recycle_count: state.recycle_count,
        max_calls: state.max_calls
      }

      {:reply, {:ok, stats}, state}
    end

    def handle_call({op, payload, fuel, timeout}, _from, state)
        when op in [:abi_version, :slice, :aod, :seal] do
      with {:ok, ready_state} <- ensure_live_wasmex(state) do
        target = %{
          pid: ready_state.wasmex_pid,
          store: ready_state.wasmex_store,
          memory: ready_state.wasmex_memory,
          instance: ready_state.wasmex_instance
        }

        case Adapter.run_wasmex_op(target, op, payload, fuel, timeout) do
          {:error, {:wasm_fault, _}} = fault ->
            case try_recycle(ready_state) do
              {:ok, recycled} ->
                {:reply, fault, recycled}

              {:error, _} ->
                {:reply, fault,
                 %{
                   ready_state
                   | wasmex_pid: nil,
                     wasmex_store: nil,
                     wasmex_memory: nil,
                     wasmex_instance: nil
                 }}
            end

          result ->
            next_calls = ready_state.call_count + 1

            updated = %{
              ready_state
              | call_count: next_calls,
                total_calls: ready_state.total_calls + 1
            }

            if updated.hot_path_worker_recycle and next_calls >= updated.max_calls do
              case try_recycle(updated) do
                {:ok, recycled} ->
                  {:reply, result, recycled}

                {:error, refusal} ->
                  {:reply, {:error, refusal},
                   %{
                     updated
                     | wasmex_pid: nil,
                       wasmex_store: nil,
                       wasmex_memory: nil,
                       wasmex_instance: nil
                   }}
              end
            else
              {:reply, result, updated}
            end
        end
      else
        {:error, refusal} ->
          {:reply, {:error, refusal}, state}
      end
    end

    @impl GenServer
    def handle_info({:EXIT, dead_pid, _reason}, %{wasmex_pid: dead_pid} = state) do
      {:noreply,
       %{state | wasmex_pid: nil, wasmex_store: nil, wasmex_memory: nil, wasmex_instance: nil}}
    end

    def handle_info(_msg, state), do: {:noreply, state}

    @impl GenServer
    def terminate(_reason, state) do
      Adapter.stop_wasmex_instance(state.wasmex_pid)
      :ok
    end

    defp ensure_live_wasmex(%{wasmex_pid: pid} = state) when is_pid(pid) do
      if Process.alive?(pid), do: {:ok, state}, else: boot_wasmex(state)
    end

    defp ensure_live_wasmex(state), do: boot_wasmex(state)

    defp try_recycle(state) do
      Adapter.stop_wasmex_instance(state.wasmex_pid)

      case boot_wasmex(%{
             state
             | wasmex_pid: nil,
               wasmex_store: nil,
               wasmex_memory: nil,
               wasmex_instance: nil
           }) do
        {:ok, booted} ->
          {:ok, %{booted | call_count: 0, recycle_count: state.recycle_count + 1}}

        {:error, _} = err ->
          err
      end
    end

    defp boot_wasmex(%{shared_engine: engine, shared_module: module} = state)
         when not is_nil(engine) and not is_nil(module) do
      case Adapter.start_wasmex_from_module(engine, module, state.seed, state.tick) do
        {:ok, %{pid: pid, store: store, memory: mem, instance: inst}} ->
          {:ok,
           %{
             state
             | wasmex_pid: pid,
               wasmex_store: store,
               wasmex_memory: mem,
               wasmex_instance: inst,
               wasm_ni_sha512: state.precompiled_ni_sha512 || state.expected_ni_sha512,
               call_count: 0
           }}

        {:error, _} = err ->
          err
      end
    end

    defp boot_wasmex(state) do
      verify_opts = [
        wasm_path: state.wasm_path,
        expected_ni_sha512: state.expected_ni_sha512,
        tamper_code: :"0xE811"
      ]

      with {:ok, meta} <- Planlaw.verify_ni_artifact(verify_opts),
           {:ok, pid} <- Adapter.start_wasmex_instance(meta.bytes, state.seed, state.tick) do
        case Adapter.fetch_handles(pid) do
          {:ok, handles} ->
            {:ok,
             %{
               state
               | wasmex_pid: handles.pid,
                 wasmex_store: handles.store,
                 wasmex_memory: handles.memory,
                 wasmex_instance: handles.instance,
                 wasm_ni_sha512: meta.ni_sha512,
                 call_count: 0
             }}

          {:error, _} = err ->
            Adapter.stop_wasmex_instance(pid)
            err
        end
      end
    end
  end

  defmodule Pool do
    @moduledoc """
    Bounded checkout/checkin coordinator `GenServer` for `AshPPlan.Planlaw.Supervisor`.

    Provides backpressured parallel checkout across the supervised `Worker` pool
    and automatic worker reclamation on caller `:DOWN`.
    """

    use GenServer

    alias AshPPlan.Planlaw.Codec

    @doc "Start the Planlaw worker pool coordinator."
    @spec start_link(keyword()) :: GenServer.on_start()
    def start_link(opts \\ []) when is_list(opts) do
      name = Keyword.get(opts, :name, __MODULE__)
      GenServer.start_link(__MODULE__, Keyword.put(opts, :name, name), name: name)
    end

    @doc """
    Lock-free round-robin worker selection via `:persistent_term` + `:atomics`
    when `hot_path_worker_recycle` is `false`. Falls back to `checkout/2` when
    recycling is enabled or the fast table is not yet published.
    """
    @spec fast_pick_worker(GenServer.server()) :: {:ok, pid()} | :fallback
    def fast_pick_worker(pool) do
      case :persistent_term.get({__MODULE__, :fast_pool, pool}, nil) do
        {workers_tuple, counter, false} when tuple_size(workers_tuple) > 0 ->
          idx = :atomics.add_get(counter, 1, 1)
          worker_pid = elem(workers_tuple, rem(idx, tuple_size(workers_tuple)))
          if Process.alive?(worker_pid), do: {:ok, worker_pid}, else: :fallback

        _ ->
          :fallback
      end
    end

    @doc "Check out an idle `Worker` pid from `pool`."
    @spec checkout(GenServer.server(), timeout()) :: {:ok, pid()} | {:error, term()}
    def checkout(pool \\ __MODULE__, timeout \\ 5_000)
        when (is_integer(timeout) and timeout > 0) or timeout == :infinity do
      case GenServer.call(pool, :checkout, timeout) do
        {:ok, pid} = ok when is_pid(pid) -> ok
        {:error, _} = err -> err
      end
    catch
      :exit, reason -> Codec.refuse(0xE605, %{reason: :pool_checkout_exit, detail: reason})
    end

    @doc "Return a `Worker` pid to `pool`."
    @spec checkin(GenServer.server(), pid()) :: :ok
    def checkin(pool \\ __MODULE__, worker_pid) when is_pid(worker_pid) do
      GenServer.cast(pool, {:checkin, worker_pid, self()})
    end

    @impl GenServer
    def init(opts) do
      state = %{
        sup: Keyword.fetch!(opts, :sup),
        name: Keyword.get(opts, :name, __MODULE__),
        pool_size: Keyword.get(opts, :pool_size, 4),
        hot_path_worker_recycle: Keyword.get(opts, :hot_path_worker_recycle, false),
        precompile_shared_wasm_module: Keyword.get(opts, :precompile_shared_wasm_module, false),
        counter: :atomics.new(1, signed: false),
        idle: :queue.new(),
        waiters: :queue.new(),
        checked_out: %{},
        worker_mons: %{},
        known_workers: MapSet.new()
      }

      {:ok, state, {:continue, :bind_workers}}
    end

    @impl GenServer
    def terminate(_reason, state) do
      :persistent_term.erase({__MODULE__, :fast_pool, state.name})
      :persistent_term.erase({__MODULE__, :fast_pool, self()})
      :ok
    end

    @impl GenServer
    def handle_continue(:bind_workers, state) do
      {:noreply, refresh_workers(state)}
    end

    @impl GenServer
    def handle_call(:checkout, {caller_pid, _ref} = from, state) do
      state = refresh_workers(state)

      case pop_alive_worker(state) do
        {:ok, worker_pid, rest_state} ->
          mon = Process.monitor(caller_pid)
          checked_out = Map.put(rest_state.checked_out, worker_pid, {caller_pid, mon})
          {:reply, {:ok, worker_pid}, %{rest_state | checked_out: checked_out}}

        :empty ->
          {:noreply, %{state | waiters: :queue.in(from, state.waiters)}}
      end
    end

    def handle_call(:memory_pages, _from, state) do
      state = refresh_workers(state)

      worker_pids =
        state.known_workers
        |> MapSet.to_list()
        |> Enum.filter(&Process.alive?/1)

      result =
        if length(worker_pids) != state.pool_size do
          {:error, {:pool_degraded, active: length(worker_pids), expected: state.pool_size}}
        else
          Enum.reduce_while(worker_pids, {:ok, 0}, fn pid, {:ok, acc} ->
            try do
              case GenServer.call(pid, :memory_pages, 5_000) do
                {:ok, pages} when is_integer(pages) -> {:cont, {:ok, acc + pages}}
                {:error, _} = err -> {:halt, err}
                other -> {:halt, {:error, {:unexpected_memory_pages, other}}}
              end
            catch
              :exit, reason -> {:halt, {:error, {:worker_unavailable, pid, reason}}}
            end
          end)
        end

      {:reply, result, state}
    end

    def handle_call(:stats, _from, state) do
      state = refresh_workers(state)

      worker_pids =
        state.known_workers
        |> MapSet.to_list()
        |> Enum.filter(&Process.alive?/1)

      worker_stats =
        Enum.map(worker_pids, fn pid ->
          try do
            case GenServer.call(pid, :worker_stats, 5_000) do
              {:ok, s} -> s
              _ -> %{pid: pid, status: :unavailable}
            end
          catch
            :exit, _reason -> %{pid: pid, status: :unavailable}
          end
        end)

      {healthy_stats, unavailable_stats} =
        Enum.split_with(worker_stats, &(Map.get(&1, :status) != :unavailable))

      total_calls = Enum.reduce(healthy_stats, 0, &(&2 + Map.get(&1, :total_calls, 0)))
      total_recycles = Enum.reduce(healthy_stats, 0, &(&2 + Map.get(&1, :recycle_count, 0)))
      worker_pages = Enum.map(healthy_stats, &Map.get(&1, :memory_pages))

      total_pages =
        if Enum.all?(worker_pages, &is_integer/1) do
          Enum.sum(worker_pages)
        else
          nil
        end

      {:reply,
       {:ok,
        %{
          pool_size: state.pool_size,
          active_workers: length(healthy_stats),
          unavailable_workers: length(unavailable_stats),
          idle_count: :queue.len(state.idle),
          checked_out_count: map_size(state.checked_out),
          hot_path_worker_recycle: state.hot_path_worker_recycle,
          precompile_shared_wasm_module: state.precompile_shared_wasm_module,
          memory_pages: total_pages,
          worker_memory_pages: worker_pages,
          total_calls: total_calls,
          total_recycles: total_recycles,
          workers: worker_stats
        }}, state}
    end

    @impl GenServer
    def handle_cast({:checkin, worker_pid, caller_pid}, state) do
      case Map.get(state.checked_out, worker_pid) do
        {^caller_pid, mon} ->
          Process.demonitor(mon, [:flush])
          next_state = %{state | checked_out: Map.delete(state.checked_out, worker_pid)}
          {:noreply, dispatch_or_idle(worker_pid, next_state)}

        _ ->
          {:noreply, state}
      end
    end

    @impl GenServer
    def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
      cond do
        Map.has_key?(state.worker_mons, pid) ->
          next_state = %{
            state
            | worker_mons: Map.delete(state.worker_mons, pid),
              known_workers: MapSet.delete(state.known_workers, pid),
              checked_out: drop_checked_out_worker(state.checked_out, pid)
          }

          {:noreply, refresh_workers(next_state)}

        true ->
          case find_checked_out_by_mon(state.checked_out, ref) do
            {:ok, worker_pid} ->
              next_state = %{state | checked_out: Map.delete(state.checked_out, worker_pid)}
              {:noreply, dispatch_or_idle(worker_pid, next_state)}

            :none ->
              {:noreply, state}
          end
      end
    end

    defp pop_alive_worker(state) do
      case :queue.out(state.idle) do
        {{:value, pid}, rest} ->
          if Process.alive?(pid) do
            {:ok, pid, %{state | idle: rest}}
          else
            pop_alive_worker(%{state | idle: rest})
          end

        {:empty, _} ->
          :empty
      end
    end

    defp dispatch_or_idle(worker_pid, state) do
      if Process.alive?(worker_pid) do
        case :queue.out(state.waiters) do
          {{:value, {next_caller, _} = next_from}, rest_waiters} ->
            mon = Process.monitor(next_caller)
            GenServer.reply(next_from, {:ok, worker_pid})

            %{
              state
              | waiters: rest_waiters,
                checked_out: Map.put(state.checked_out, worker_pid, {next_caller, mon})
            }

          {:empty, _} ->
            %{state | idle: :queue.in(worker_pid, state.idle)}
        end
      else
        refresh_workers(state)
      end
    end

    defp refresh_workers(state) do
      children = Supervisor.which_children(state.sup)

      worker_pids =
        for {{:planlaw_worker, _idx}, pid, :worker, _mods} <- children,
            is_pid(pid),
            Process.alive?(pid) do
          pid
        end

      next_state =
        Enum.reduce(worker_pids, state, fn pid, acc ->
          if MapSet.member?(acc.known_workers, pid) do
            acc
          else
            mon = Process.monitor(pid)

            next = %{
              acc
              | known_workers: MapSet.put(acc.known_workers, pid),
                worker_mons: Map.put(acc.worker_mons, pid, mon)
            }

            dispatch_or_idle(pid, next)
          end
        end)

      publish_fast_pool(next_state, worker_pids)
      next_state
    end

    defp publish_fast_pool(state, worker_pids) do
      entry = {List.to_tuple(worker_pids), state.counter, state.hot_path_worker_recycle}

      if :persistent_term.get({__MODULE__, :fast_pool, state.name}, nil) != entry do
        :persistent_term.put({__MODULE__, :fast_pool, state.name}, entry)
      end

      if state.name != self() and
           :persistent_term.get({__MODULE__, :fast_pool, self()}, nil) != entry do
        :persistent_term.put({__MODULE__, :fast_pool, self()}, entry)
      end
    end

    defp drop_checked_out_worker(checked_out, worker_pid) do
      case Map.pop(checked_out, worker_pid) do
        {{_caller, mon}, rest} ->
          Process.demonitor(mon, [:flush])
          rest

        {nil, rest} ->
          rest
      end
    end

    defp find_checked_out_by_mon(checked_out, ref) do
      case Enum.find(checked_out, :__missing__, fn {_wpid, {_cpid, mon}} -> mon == ref end) do
        {wpid, _} -> {:ok, wpid}
        :__missing__ -> :none
      end
    end
  end
end
