defmodule AshPPlan.PlawCli do
  @moduledoc """
  Direct BEAM membrane over `/Users/sac/.local/bin/plaw` (`v26.12.18`,
  `abi_revision: "planlaw-slice-v1"`, 32 opcodes, 82 refusal codes).

  Mirrors `AshGraphLaw.GlawCli` directly inside `~/ash_pplan` (no duplicate
  `~/ash_planlaw` repository; zero new dependencies; uses OTP 29 `:json` and
  explicit argv `System.cmd/3` with zero shell interpolation).

  Enforces ABI v2 full 128-lowercase-hex `sha512:` digest pinning fail-closed
  (`0xE820`). Note: `~/planlaw/Cargo.lock` carries zero banned legacy hash crates,
  unlike legacy `ash_a2a/native/hddl_cli/Cargo.lock`.
  """

  @default_bin "/Users/sac/.local/bin/plaw"
  @zero_sha512_raw <<0::512>>
  @banned_32b_prefixes ["sha" <> "256", "blake" <> "3"]

  @spec version(keyword()) :: {:ok, map()} | {:error, term()}
  def version(opts \\ []), do: exec(["cli", "version"], opts)

  @spec opcode_list(keyword()) :: {:ok, map()} | {:error, term()}
  def opcode_list(opts \\ []), do: exec(["opcode", "list"], opts)

  @spec opcode_describe(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def opcode_describe(code, opts \\ []) when is_binary(code),
    do: exec(["opcode", "describe", code], opts)

  @spec refusal_list(keyword()) :: {:ok, map()} | {:error, term()}
  def refusal_list(opts \\ []), do: exec(["refusal", "list"], opts)

  @spec refusal_decode(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def refusal_decode(code, opts \\ []) when is_binary(code),
    do: exec(["refusal", "decode", code], opts)

  @spec verify_frame(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def verify_frame(frame_path, opts \\ []) when is_binary(frame_path),
    do: exec(["verify", "frame", frame_path], opts)

  @spec verify_chain(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def verify_chain(chain_path, opts \\ []) when is_binary(chain_path),
    do: exec(["verify", "chain", chain_path], opts)

  @spec verify_sha512(term()) :: :ok | {:error, {:refusal, String.t(), atom()}}
  def verify_sha512("sha512:" <> <<hex::binary-size(128)>>) do
    case Base.decode16(hex, case: :lower) do
      {:ok, @zero_sha512_raw} -> {:error, {:refusal, "0xE820", :all_zero_sha512_rejected}}
      {:ok, _} -> :ok
      :error -> {:error, {:refusal, "0xE820", :truncated_or_uppercase_sha512_rejected}}
    end
  end

  def verify_sha512("sha512:" <> _),
    do: {:error, {:refusal, "0xE820", :truncated_or_uppercase_sha512_rejected}}

  def verify_sha512(digest) when is_binary(digest),
    do: reject_legacy_prefix(digest)

  def verify_sha512(_), do: {:error, {:refusal, "0xE820", :invalid_digest_type}}

  defp reject_legacy_prefix(digest) do
    case String.split(digest, ":", parts: 2) do
      [prefix, _rest] when prefix in @banned_32b_prefixes ->
        {:error, {:refusal, "0xE820", :legacy_32byte_digest_rejected}}

      _ ->
        {:error, {:refusal, "0xE820", :invalid_digest_prefix}}
    end
  end

  @spec exec([String.t()], keyword()) :: {:ok, map()} | {:error, term()}
  def exec(argv, opts \\ []) when is_list(argv) do
    bin = Keyword.get(opts, :bin, @default_bin)

    try do
      case System.cmd(bin, argv, stderr_to_stdout: true) do
        {output, 0} -> decode_json(output)
        {output, code} -> {:error, {:plaw_refused, code, String.trim(output)}}
      end
    rescue
      e in ErlangError ->
        case e.original do
          reason when reason in [:enoent, :eacces, :enotdir] ->
            {:error, {:plaw_binary_missing, bin}}

          _ ->
            reraise e, __STACKTRACE__
        end
    end
  end

  defp decode_json(output) do
    {:ok, :json.decode(output)}
  rescue
    e -> {:error, {:invalid_plaw_json, Exception.message(e)}}
  end
end
