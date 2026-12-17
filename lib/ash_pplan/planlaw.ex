defmodule AshPPlan.Planlaw do
  @moduledoc """
  Zero-dependency Ring-0 bridge for `planlaw_wasm.wasm` (`wasm32-unknown-unknown`).

  Performs pure-Elixir deterministic Ring-0 WASM binary admission (bounded file
  read, pinned SHA-256 verification, zero-import section enforcement, and
  required slice-v1 / AoD export verification) before delegating execution to
  `Ex4pm.Engine.Planlaw` when loaded.

  `Ex4pm` is a `:dev`/`:test`-only collaborator in `ash_pplan`: every call into
  `Ex4pm.Engine.Planlaw` is guarded by `Code.ensure_loaded?/1` and invoked via
  `apply/3` so `ash_pplan` compiles cleanly in `:prod` and `FMAM_POPCORN=1`
  without introducing new dependencies.
  """

  import Bitwise

  @default_sha256 "2636b22553875871d8862edd9e1ef302115476a4f5511e3d20fc344d38543056"
  @max_wasm_bytes 16 * 1024 * 1024

  @required_exports [
    "memory",
    "planlaw_abi_version",
    "planlaw_alloc",
    "planlaw_free",
    "planlaw_set_seed",
    "planlaw_set_tick",
    "planlaw_exec",
    "planlaw_seal",
    "planlaw_alloc_aod",
    "planlaw_free_aod",
    "planlaw_execute_aod"
  ]

  @type artifact_meta :: %{
          path: String.t(),
          sha256: String.t(),
          byte_size: non_neg_integer(),
          import_count: 0,
          exports: [String.t()]
        }

  @type refusal :: %{
          required(:code) => atom(),
          required(:reason) => atom(),
          optional(atom()) => term()
        }

  @doc "Pinned lowercase hex SHA-256 digest of zero-import `planlaw_wasm.wasm`."
  @spec default_sha256() :: String.t()
  def default_sha256, do: @default_sha256

  @doc "Required exports for `planlaw_wasm.wasm` binary slice-v1 / AoD admission."
  @spec required_exports() :: [String.t()]
  def required_exports, do: @required_exports

  @doc "Default artifact path resolving `Ex4pm.Engine.Planlaw` when loaded."
  @spec default_artifact_path() :: String.t()
  def default_artifact_path do
    if Code.ensure_loaded?(Ex4pm.Engine.Planlaw) do
      apply(Ex4pm.Engine.Planlaw, :default_artifact_path, [])
    else
      Path.expand("../../../ex4pm/priv/planlaw/planlaw_wasm.wasm", __DIR__)
    end
  end

  @doc "True when `Ex4pm.Engine.Planlaw` is loadable and `verify_artifact/1` succeeds."
  @spec available?(keyword()) :: boolean()
  def available?(opts \\ []) when is_list(opts) do
    engine_loaded?(opts) and match?({:ok, _}, verify_artifact(opts))
  end

  @doc """
  Pure-Elixir deterministic Ring-0 WASM binary admission check.

  Verifies:
    1. Bounded file readability (`<= 16 MiB`).
    2. Exact SHA-256 pin (`0xE882` on mismatch).
    3. Valid WebAssembly v1 binary header (`\\0asm\\x01\\0\\0\\0`).
    4. Zero host imports (`section_id == 2` absent or count `0`, `0xE501` otherwise).
    5. All 11 required slice-v1 / AoD exports present (`0xE501` if any missing).
  """
  @spec verify_artifact(keyword()) :: {:ok, artifact_meta()} | {:error, refusal()}
  def verify_artifact(opts \\ []) when is_list(opts) do
    path = Keyword.get(opts, :planlaw_artifact, default_artifact_path())
    expected = Keyword.get(opts, :planlaw_expected_sha256, @default_sha256)

    with {:ok, bytes} <- read_bounded(path),
         {:ok, sha256} <- verify_digest(bytes, expected),
         {:ok, exports} <- inspect_wasm_binary(bytes) do
      {:ok,
       %{
         path: path,
         sha256: sha256,
         byte_size: byte_size(bytes),
         import_count: 0,
         exports: exports
       }}
    end
  end

  @doc "Admits `planlaw_wasm.wasm` and queries `planlaw_abi_version()` via `Ex4pm.Engine.Planlaw`."
  @spec abi_version(keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
  def abi_version(opts \\ []) when is_list(opts) do
    with {:ok, _meta} <- verify_artifact(opts),
         :ok <- ensure_engine(opts) do
      apply(Ex4pm.Engine.Planlaw, :abi_version, [opts])
    end
  end

  @doc "Admits `planlaw_wasm.wasm` and runs a raw binary slice-v1 payload via `planlaw_exec`."
  @spec exec_slice(binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def exec_slice(payload, opts \\ []) when is_binary(payload) and is_list(opts) do
    with {:ok, _meta} <- verify_artifact(opts),
         :ok <- ensure_engine(opts) do
      apply(Ex4pm.Engine.Planlaw, :exec_slice, [payload, opts])
    end
  end

  @doc "Admits `planlaw_wasm.wasm` and executes an operation through `Ex4pm.Engine.Planlaw`."
  @spec execute(atom(), term(), keyword()) :: {:ok, struct()} | {:error, term()}
  def execute(operation, subject, opts \\ []) when is_atom(operation) and is_list(opts) do
    with {:ok, _meta} <- verify_artifact(opts),
         :ok <- ensure_engine(opts) do
      apply(Ex4pm.Engine.Planlaw, :execute, [operation, subject, opts])
    end
  end

  # -- Private helpers --------------------------------------------------------

  defp engine_loaded?(opts) do
    Keyword.get_lazy(opts, :available?, fn -> Code.ensure_loaded?(Ex4pm.Engine.Planlaw) end)
  end

  defp ensure_engine(opts) do
    if engine_loaded?(opts) do
      :ok
    else
      {:error,
       %{
         code: :"0xE605",
         reason: :unsupported,
         detail: :ex4pm_planlaw_not_available
       }}
    end
  end

  defp read_bounded(path) when is_binary(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} when size > 0 and size <= @max_wasm_bytes ->
        case File.read(path) do
          {:ok, bytes} when byte_size(bytes) == size ->
            {:ok, bytes}

          {:ok, _} ->
            {:error, %{code: :"0xE501", reason: :artifact_unreadable, path: path}}

          {:error, reason} ->
            {:error, %{code: :"0xE501", reason: :artifact_unreadable, path: path, detail: reason}}
        end

      {:ok, %File.Stat{size: size}} ->
        {:error, %{code: :"0xE501", reason: :artifact_unreadable, path: path, byte_size: size}}

      {:error, reason} ->
        {:error, %{code: :"0xE501", reason: :artifact_unreadable, path: path, detail: reason}}
    end
  end

  defp read_bounded(other) do
    {:error, %{code: :"0xE501", reason: :artifact_unreadable, path: other}}
  end

  defp verify_digest(bytes, expected) when is_binary(expected) do
    actual = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
    normalized_expected = String.downcase(expected)

    if actual == normalized_expected do
      {:ok, actual}
    else
      {:error,
       %{
         code: :"0xE882",
         reason: :digest_mismatch,
         expected: normalized_expected,
         actual: actual
       }}
    end
  end

  defp verify_digest(_bytes, expected) do
    {:error, %{code: :"0xE882", reason: :digest_mismatch, expected: expected}}
  end

  defp inspect_wasm_binary(<<0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00, rest::binary>>) do
    with {:ok, exports} <- walk_sections(rest, []) do
      missing = @required_exports -- exports

      if missing == [] do
        {:ok, exports}
      else
        {:error, %{code: :"0xE501", reason: :missing_required_exports, missing: missing}}
      end
    end
  end

  defp inspect_wasm_binary(_bytes) do
    {:error, %{code: :"0xE501", reason: :invalid_wasm_header}}
  end

  defp walk_sections(<<>>, exports), do: {:ok, exports}

  defp walk_sections(<<section_id::8, rest::binary>>, exports) do
    with {:ok, section_len, after_len} <- decode_u32_leb128(rest),
         true <- byte_size(after_len) >= section_len do
      <<payload::binary-size(^section_len), tail::binary>> = after_len

      case section_id do
        2 ->
          with :ok <- verify_zero_imports(payload) do
            walk_sections(tail, exports)
          end

        7 ->
          with {:ok, section_exports} <- parse_export_section(payload) do
            walk_sections(tail, exports ++ section_exports)
          end

        _ ->
          walk_sections(tail, exports)
      end
    else
      false -> {:error, %{code: :"0xE501", reason: :invalid_wasm_section}}
      {:error, _} = err -> err
    end
  end

  defp verify_zero_imports(payload) do
    case decode_u32_leb128(payload) do
      {:ok, 0, _rest} ->
        :ok

      {:ok, count, _rest} when count > 0 ->
        {:error, %{code: :"0xE501", reason: :forbidden_wasm_imports, import_count: count}}

      {:error, _} = err ->
        err
    end
  end

  defp parse_export_section(payload) do
    with {:ok, count, rest} <- decode_u32_leb128(payload) do
      parse_exports(rest, count, [])
    end
  end

  defp parse_exports(_bin, 0, acc), do: {:ok, Enum.reverse(acc)}

  defp parse_exports(bin, remaining, acc) when remaining > 0 do
    with {:ok, name_len, after_name_len} <- decode_u32_leb128(bin),
         true <- byte_size(after_name_len) >= name_len + 1,
         <<name::binary-size(^name_len), _kind::8, after_kind::binary>> <- after_name_len,
         true <- String.valid?(name),
         {:ok, _index, tail} <- decode_u32_leb128(after_kind) do
      parse_exports(tail, remaining - 1, [name | acc])
    else
      _ -> {:error, %{code: :"0xE501", reason: :invalid_wasm_section}}
    end
  end

  defp decode_u32_leb128(bin), do: decode_u32_leb128(bin, 0, 0)

  defp decode_u32_leb128(<<byte::8, rest::binary>>, shift, acc) when shift <= 28 do
    value = acc ||| (byte &&& 0x7F) <<< shift

    if (byte &&& 0x80) == 0 do
      {:ok, value, rest}
    else
      decode_u32_leb128(rest, shift + 7, value)
    end
  end

  defp decode_u32_leb128(_bin, _shift, _acc) do
    {:error, %{code: :"0xE501", reason: :invalid_wasm_section}}
  end
end
