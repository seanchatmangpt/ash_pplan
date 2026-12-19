defmodule AshPPlan.Planlaw do
  @moduledoc """
  Zero-dependency Ring-0 bridge and admission gate for `planlaw_wasm.wasm`
  (`wasm32-unknown-unknown`).

  Provides:
  - FIPS 180-4 SHA-512 `ni:///sha-512;` admission (`pinned_wasm_path/0`,
    `default_ni_sha512/0`, `verify_ni_artifact/1`, `verify_artifact/1`) against
    `priv/wasm/planlaw_wasm.wasm`, enforcing `<= 524_288` bytes, zero Section-2
    host imports, and all 11 required slice-v1 / AoD exports.
  - Pure-Elixir `AshPPlan.Planlaw.Engine` delegation (`abi_version/1`,
    `exec_slice/2`, `exec_slice/3`, `execute/3`, `available?/1`) compatible
    with both native BEAM (`Wasmex`) and `FMAM_POPCORN=1` wafer builds.
  """

  import Bitwise

  @default_ni_sha512 "ni:///sha-512;t8OY5UZWyTsaX_awH7cI2mOID4BBM7bOfuS1hhe7Z7G4AYSp3EWfDY8d4805B1CGjJ-QHsYf_NrHOWpPqLNQBA"
  @default_wasm_bytes 179_864
  @max_ni_wasm_bytes 524_288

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
          ni_sha512: String.t(),
          byte_size: non_neg_integer(),
          import_count: 0,
          exports: [String.t()]
        }

  @type ni_artifact_meta :: %{
          path: String.t(),
          ni_sha512: String.t(),
          byte_size: non_neg_integer(),
          import_count: 0,
          exports: [String.t()],
          bytes: binary()
        }

  @type refusal :: %{
          required(:code) => atom(),
          required(:reason) => atom(),
          optional(atom()) => term()
        }

  @doc "Pinned 86-char unpadded Base64url `ni:///sha-512;` digest of `priv/wasm/planlaw_wasm.wasm`."
  @spec default_ni_sha512() :: String.t()
  def default_ni_sha512, do: @default_ni_sha512

  @doc "Pinned byte size of `priv/wasm/planlaw_wasm.wasm` (`179_864` bytes, `<= 524_288`)."
  @spec default_wasm_bytes() :: pos_integer()
  def default_wasm_bytes, do: @default_wasm_bytes

  @doc "Maximum admitted `wasm32-unknown-unknown` wafer size in bytes (`524_288`)."
  @spec max_wasm_bytes() :: pos_integer()
  def max_wasm_bytes, do: @max_ni_wasm_bytes

  @doc "Required exports for `planlaw_wasm.wasm` binary slice-v1 / AoD admission."
  @spec required_exports() :: [String.t()]
  def required_exports, do: @required_exports

  @doc "Canonical repo/package path to pinned `priv/wasm/planlaw_wasm.wasm`."
  @spec pinned_wasm_path() :: String.t()
  def pinned_wasm_path do
    repo_path = Path.expand("../../priv/wasm/planlaw_wasm.wasm", __DIR__)

    if File.regular?(repo_path) do
      repo_path
    else
      case :code.priv_dir(:ash_pplan) do
        {:error, _} -> repo_path
        priv_dir -> Path.join([List.to_string(priv_dir), "wasm", "planlaw_wasm.wasm"])
      end
    end
  end

  @doc "Default artifact path resolving `priv/wasm/planlaw_wasm.wasm`."
  @spec default_artifact_path() :: String.t()
  def default_artifact_path, do: pinned_wasm_path()

  @doc "Validate an 86-character unpadded Base64url `ni:///sha-512;` URI (`0xE882`)."
  @spec valid_ni_sha512?(term()) :: boolean()
  def valid_ni_sha512?("ni:///sha-512;" <> b64) when byte_size(b64) == 86 do
    Regex.match?(~r/\A[A-Za-z0-9_-]{86}\z/, b64)
  end

  def valid_ni_sha512?(_), do: false

  @doc "Compute the 86-character unpadded Base64url `ni:///sha-512;` URI of `bytes`."
  @spec compute_ni_sha512(binary()) :: String.t()
  def compute_ni_sha512(bytes) when is_binary(bytes) do
    AshPPlan.Planlaw.Codec.ni_sha512(bytes)
  end

  @doc """
  Pure-Elixir FIPS 180-4 SHA-512 Ring-0 admission for `priv/wasm/planlaw_wasm.wasm`.

  Verifies:
    1. Bounded file readability (`<= 524_288` bytes by default).
    2. Valid 86-char unpadded Base64url `ni:///sha-512;` expected pin (`0xE882`).
    3. Exact SHA-512 `ni:///sha-512;` match (`0xE882` or configured `:tamper_code`, e.g. `0xE811`).
    4. Valid WebAssembly v1 header (`\\0asm\\x01\\0\\0\\0`), zero host imports, and all 11 exports (`0xE501`).
  """
  @spec verify_ni_artifact(keyword()) :: {:ok, ni_artifact_meta()} | {:error, refusal()}
  def verify_ni_artifact(opts \\ []) when is_list(opts) do
    path = Keyword.get(opts, :wasm_path, pinned_wasm_path())
    expected = Keyword.get(opts, :expected_ni_sha512, @default_ni_sha512)
    max_bytes = Keyword.get(opts, :max_bytes, @max_ni_wasm_bytes)
    mismatch_code = Keyword.get(opts, :tamper_code, :"0xE882")

    with :ok <- validate_expected_ni(expected),
         {:ok, bytes} <- read_bounded(path, max_bytes),
         {:ok, ni_sha512} <- verify_ni_digest(bytes, expected, mismatch_code),
         {:ok, exports} <- inspect_wasm_binary(bytes) do
      {:ok,
       %{
         path: path,
         ni_sha512: ni_sha512,
         byte_size: byte_size(bytes),
         import_count: 0,
         exports: exports,
         bytes: bytes
       }}
    end
  end

  @doc "True when `AshPPlan.Planlaw.Engine` is available and `verify_artifact/1` succeeds."
  @spec available?(keyword()) :: boolean()
  def available?(opts \\ []) when is_list(opts) do
    engine_loaded?(opts) and match?({:ok, _}, verify_artifact(opts))
  end

  @doc """
  Ring-0 WASM binary admission check via FIPS 180-4 SHA-512 `ni:///sha-512;`.

  Delegates to `verify_ni_artifact/1` against `priv/wasm/planlaw_wasm.wasm`
  and omits raw `:bytes` from the returned metadata map.
  """
  @spec verify_artifact(keyword()) :: {:ok, artifact_meta()} | {:error, refusal()}
  def verify_artifact(opts \\ []) when is_list(opts) do
    normalized_opts =
      if Keyword.has_key?(opts, :wasm_path) or not Keyword.has_key?(opts, :planlaw_artifact) do
        opts
      else
        Keyword.put(opts, :wasm_path, Keyword.fetch!(opts, :planlaw_artifact))
      end

    case verify_ni_artifact(normalized_opts) do
      {:ok, meta} -> {:ok, Map.delete(meta, :bytes)}
      {:error, _} = err -> err
    end
  end

  @doc "Admits `planlaw_wasm.wasm` and queries `planlaw_abi_version()` via `AshPPlan.Planlaw.Engine`."
  @spec abi_version(keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
  def abi_version(opts \\ []) when is_list(opts) do
    with {:ok, _meta} <- verify_artifact(opts),
         :ok <- ensure_engine(opts) do
      apply(AshPPlan.Planlaw.Engine, :abi_version, [opts])
    end
  end

  @doc """
  Admits `planlaw_wasm.wasm` and executes a `planlaw-slice-v1` frame or
  `:opcode`-tagged payload via `AshPPlan.Planlaw.Engine`.
  """
  @spec exec_slice(binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def exec_slice(payload, opts \\ []) when is_binary(payload) and is_list(opts) do
    with {:ok, _meta} <- verify_artifact(opts),
         :ok <- ensure_engine(opts) do
      case Keyword.fetch(opts, :opcode) do
        {:ok, opcode} ->
          apply(AshPPlan.Planlaw.Engine, :call_slice, [opcode, payload, opts])

        :error ->
          with {:ok, opcode, inner_payload} <-
                 apply(AshPPlan.Planlaw.Codec, :decode_request, [payload]) do
            apply(AshPPlan.Planlaw.Engine, :call_slice, [opcode, inner_payload, opts])
          end
      end
    end
  end

  @doc "Admits `planlaw_wasm.wasm` and executes an explicit opcode + payload via `AshPPlan.Planlaw.Engine`."
  @spec exec_slice(0..0xFFFF | atom(), binary(), keyword()) :: {:ok, binary()} | {:error, term()}
  def exec_slice(opcode, payload, opts)
      when (is_integer(opcode) or is_atom(opcode)) and is_binary(payload) and is_list(opts) do
    with {:ok, _meta} <- verify_artifact(opts),
         :ok <- ensure_engine(opts) do
      apply(AshPPlan.Planlaw.Engine, :call_slice, [opcode, payload, opts])
    end
  end

  @doc "Admits `planlaw_wasm.wasm` and executes an operation through `AshPPlan.Planlaw.Engine`."
  @spec execute(atom(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  def execute(operation, subject, opts \\ []) when is_atom(operation) and is_list(opts) do
    with {:ok, meta} <- verify_artifact(opts),
         :ok <- ensure_engine(opts) do
      case operation do
        :planlaw_abi_version ->
          with {:ok, abi_ver} <- apply(AshPPlan.Planlaw.Engine, :abi_version, [opts]) do
            {:ok,
             %{
               engine: :planlaw,
               standing: :alive,
               value: %{abi_version: abi_ver},
               evidence: %{
                 executed: true,
                 wasm_ni_sha512: meta.ni_sha512,
                 import_count: meta.import_count
               }
             }}
          end

        op when is_binary(subject) ->
          apply(AshPPlan.Planlaw.Engine, :call_slice, [op, subject, opts])

        _ ->
          {:error, %{code: :"0xE503", reason: :unsupported_operation, operation: operation}}
      end
    end
  end

  # -- Private helpers --------------------------------------------------------

  defp validate_expected_ni(expected) do
    if valid_ni_sha512?(expected) do
      :ok
    else
      {:error, %{code: :"0xE882", reason: :invalid_ni_sha512, expected: expected}}
    end
  end

  defp verify_ni_digest(bytes, expected, mismatch_code) do
    actual = compute_ni_sha512(bytes)

    if actual == expected do
      {:ok, actual}
    else
      {:error,
       %{
         code: mismatch_code,
         reason: :digest_mismatch,
         expected: expected,
         actual: actual
       }}
    end
  end

  defp engine_loaded?(opts) do
    Keyword.get_lazy(opts, :available?, fn ->
      Code.ensure_loaded?(AshPPlan.Planlaw.Engine) and
        apply(AshPPlan.Planlaw.Engine, :available?, [opts])
    end)
  end

  defp ensure_engine(opts) do
    if engine_loaded?(opts) do
      :ok
    else
      {:error,
       %{
         code: :"0xE605",
         reason: :unsupported,
         detail: :planlaw_engine_not_available
       }}
    end
  end

  defp read_bounded(path, max_bytes) when is_binary(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} when size > 0 and size <= max_bytes ->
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

  defp read_bounded(other, _max_bytes) do
    {:error, %{code: :"0xE501", reason: :artifact_unreadable, path: other}}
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
         <<name::binary-size(^name_len), _kind::8, after_kind::binary>> = after_name_len,
         true <- String.valid?(name),
         {:ok, _index, tail} <- decode_u32_leb128(after_kind) do
      parse_exports(tail, remaining - 1, [name | acc])
    else
      false -> {:error, %{code: :"0xE501", reason: :invalid_wasm_section}}
      {:error, _} = err -> err
    end
  end

  defp decode_u32_leb128(bin), do: decode_u32_leb128(bin, 0, 0)

  defp decode_u32_leb128(<<byte::8, rest::binary>>, 28, acc) when (byte &&& 0xF0) == 0 do
    {:ok, acc ||| byte <<< 28, rest}
  end

  defp decode_u32_leb128(<<byte::8, rest::binary>>, shift, acc) when shift < 28 do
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
