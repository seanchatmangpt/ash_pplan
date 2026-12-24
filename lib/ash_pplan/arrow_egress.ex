defmodule AshPPlan.ArrowEgress do
  @moduledoc """
  Pure Elixir decoder, verifier, and encoder for the CanonArrow `GLAWARRW` v2
  wire header and frame format (mirrors `graphlaw/src/egress/arrow.rs`).

  Zero external dependencies beyond Erlang/OTP `:crypto` and stdlib `Bitwise`.

  ## Wire layout (little-endian)

    * Bytes `0..7`   — magic `"GLAWARRW"` (8 bytes)
    * Bytes `8..9`   — `schema_version` (`u16`, always `2`)
    * Bytes `10..11` — `flags` (`u16`, defined bits `0..2`: `0x0007`)
    * Bytes `12..15` — `batch_count` (`u32`)
    * Bytes `16..19` — `payload_offset` (`u32`, always `128`)
    * Bytes `20..27` — `payload_len` (`u64`)
    * Bytes `28..35` — `total_len` (`u64`, always `payload_len + 192`)
    * Bytes `36..67` — `triples_digest` (32 bytes, SHA-512[0..32])
    * Bytes `68..99` — `columnar_digest` (32 bytes, SHA-512[0..32] of payload)
    * Bytes `100..127` — reserved (28 bytes, all zero)

  A full frame is `header (128B) || payload (payload_len) || trailing_pad (64B zeros)`.
  """

  import Bitwise, only: [band: 2, bnot: 1, bor: 2]

  @magic "GLAWARRW"
  @schema_version 2
  @header_size 128
  @payload_offset 128
  @trailing_pad_size 64
  @framing_overhead @header_size + @trailing_pad_size
  @max_u32 0xFFFFFFFF
  @max_u64 0xFFFFFFFFFFFFFFFF

  @flag_has_nulls 0x0001
  @flag_big_endian 0x0002
  @flag_strict_projection_order 0x0004
  @flags_mask bor(@flag_has_nulls, bor(@flag_big_endian, @flag_strict_projection_order))

  @zero_reserved <<0::size(224)>>
  @zero_pad <<0::size(512)>>

  @type header :: %{
          magic: binary(),
          schema_version: 2,
          flags: non_neg_integer(),
          batch_count: non_neg_integer(),
          payload_offset: 128,
          payload_len: non_neg_integer(),
          total_len: non_neg_integer(),
          triples_digest: <<_::256>>,
          columnar_digest: <<_::256>>
        }

  @type header_error ::
          :bad_header_size
          | :bad_magic
          | {:bad_schema_version, non_neg_integer()}
          | {:bad_flags, non_neg_integer()}
          | {:bad_payload_offset, non_neg_integer()}
          | {:bad_total_len, non_neg_integer(), non_neg_integer()}
          | :reserved_not_zero
          | :invalid_input

  @type frame_error ::
          header_error()
          | :bad_frame_size
          | :pad_not_zero
          | :columnar_digest_mismatch

  @doc """
  Decodes and validates a 128-byte little-endian `GLAWARRW` v2 `ArrowEgressHeader`.
  """
  @spec decode_header(binary()) :: {:ok, header()} | {:error, header_error()}
  def decode_header(
        <<"GLAWARRW", 2::little-16, flags::little-16, batch_count::little-32, 128::little-32,
          payload_len::little-64, total_len::little-64, triples_digest::binary-size(32),
          columnar_digest::binary-size(32), 0::size(224)>>
      ) do
    cond do
      band(flags, bnot(@flags_mask)) != 0 ->
        {:error, {:bad_flags, flags}}

      total_len != payload_len + @framing_overhead ->
        {:error, {:bad_total_len, payload_len, total_len}}

      true ->
        {:ok,
         %{
           magic: @magic,
           schema_version: @schema_version,
           flags: flags,
           batch_count: batch_count,
           payload_offset: @payload_offset,
           payload_len: payload_len,
           total_len: total_len,
           triples_digest: triples_digest,
           columnar_digest: columnar_digest
         }}
    end
  end

  def decode_header(<<_::binary-size(@header_size)>> = header) do
    classify_header_error(header)
  end

  def decode_header(binary) when is_binary(binary), do: {:error, :bad_header_size}
  def decode_header(_), do: {:error, :invalid_input}

  @doc """
  Verifies a complete `GLAWARRW` v2 frame: header validity,
  `total_len == payload_len + 192`, exact frame byte length, all-zero 64-byte
  trailing pad, and constant-time SHA-512[0..32] digest match against
  `columnar_digest`.
  """
  @spec verify_frame(binary()) ::
          {:ok, %{header: header(), payload: binary()}} | {:error, frame_error()}
  def verify_frame(<<header_bin::binary-size(@header_size), rest::binary>> = frame) do
    with {:ok, header} <- decode_header(header_bin),
         true <- header.total_len == header.payload_len + @framing_overhead,
         true <- byte_size(frame) == header.total_len do
      payload_len = header.payload_len

      case rest do
        <<payload::binary-size(^payload_len), pad::binary-size(@trailing_pad_size)>> ->
          verify_pad_and_digest(header, payload, pad)

        _ ->
          {:error, :bad_frame_size}
      end
    else
      {:error, _} = err -> err
      false -> {:error, :bad_frame_size}
    end
  end

  def verify_frame(binary) when is_binary(binary), do: {:error, :bad_frame_size}
  def verify_frame(_), do: {:error, :invalid_input}

  @doc """
  Encodes a `GLAWARRW` v2 frame (128B header + payload + 64B trailing zero pad)
  for Elixir-to-Rust slab handoff.

  Computes `columnar_digest` as `binary_part(:crypto.hash(:sha512, payload), 0, 32)`.
  """
  @spec encode_frame(binary(), <<_::256>>, non_neg_integer(), non_neg_integer()) ::
          {:ok, binary()} | {:error, atom() | {:bad_flags, integer()}}
  def encode_frame(payload, triples_digest, batch_count, flags \\ 0)

  def encode_frame(payload, triples_digest, batch_count, flags)
      when is_binary(payload) and is_binary(triples_digest) and is_integer(batch_count) and
             is_integer(flags) do
    payload_len = byte_size(payload)
    total_len = payload_len + @framing_overhead

    cond do
      byte_size(triples_digest) != 32 ->
        {:error, :bad_triples_digest}

      batch_count < 0 or batch_count > @max_u32 ->
        {:error, :bad_batch_count}

      flags < 0 or band(flags, bnot(@flags_mask)) != 0 ->
        {:error, {:bad_flags, flags}}

      total_len > @max_u64 ->
        {:error, :payload_too_large}

      true ->
        columnar_digest = sha512_32(payload)

        header =
          <<@magic, @schema_version::little-16, flags::little-16, batch_count::little-32,
            @payload_offset::little-32, payload_len::little-64, total_len::little-64,
            triples_digest::binary-size(32), columnar_digest::binary-size(32), @zero_reserved>>

        {:ok, <<header::binary, payload::binary, @zero_pad>>}
    end
  end

  def encode_frame(_payload, _triples_digest, _batch_count, _flags), do: {:error, :invalid_input}

  defp verify_pad_and_digest(header, payload, pad) do
    cond do
      pad != @zero_pad ->
        {:error, :pad_not_zero}

      not :crypto.hash_equals(sha512_32(payload), header.columnar_digest) ->
        {:error, :columnar_digest_mismatch}

      true ->
        {:ok, %{header: header, payload: payload}}
    end
  end

  defp sha512_32(data) do
    :crypto.hash(:sha512, data)
    |> binary_part(0, 32)
  end

  defp classify_header_error(
         <<magic::binary-size(8), version::little-16, flags::little-16, _batch_count::little-32,
           offset::little-32, payload_len::little-64, total_len::little-64,
           _triples_digest::binary-size(32), _columnar_digest::binary-size(32),
           reserved::binary-size(28)>>
       ) do
    cond do
      magic != @magic ->
        {:error, :bad_magic}

      version != @schema_version ->
        {:error, {:bad_schema_version, version}}

      band(flags, bnot(@flags_mask)) != 0 ->
        {:error, {:bad_flags, flags}}

      offset != @payload_offset ->
        {:error, {:bad_payload_offset, offset}}

      total_len != payload_len + @framing_overhead ->
        {:error, {:bad_total_len, payload_len, total_len}}

      reserved != @zero_reserved ->
        {:error, :reserved_not_zero}
    end
  end
end
