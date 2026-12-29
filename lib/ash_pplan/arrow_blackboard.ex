defmodule AshPPlan.ArrowBlackboard do
  @moduledoc """
  Canonical 64-byte little-endian Arrow Blackboard header (`AOSL`) codec and validator.

  Wire layout (exact 64 bytes, 64-byte alignment contract):

  - `[0..4]`   `magic`: `<<"AOSL">>` (`[0x41, 0x4F, 0x53, 0x4C]`)
  - `[4..8]`   `flags`: `u32` LE (must equal `1`, `FLAG_ARROW_SLAB = 1 <<< 0`)
  - `[8..16]`  `offset_bytes`: `u64` LE (must be a multiple of `64`)
  - `[16..24]` `payload_len`: `u64` LE (must be `> 0`, with `offset_bytes + payload_len <= 0xFFFFFFFFFFFFFFFF`)
  - `[24..32]` `alignment_bytes`: `u64` LE (must equal `64`)
  - `[32..64]` `reserved`: 32 bytes (must all be `0x00`)

  Any structural, alignment, or `u64` overflow violation fails closed with
  `{:error, 0xEB10}` (`60176`).

  Companion cache-line framing sizes (`AoQ1 v4 = 192 B`, `PccfV2 = 768 B`,
  `AOD2 footer = 4800 B`) describe deterministic binary layout boundaries only.
  """

  @header_bytes 64
  @magic "AOSL"
  @flag_arrow_slab 1
  @alignment_bytes 64
  @reserved_zero <<0::256>>
  @u64_max 0xFFFFFFFFFFFFFFFF
  @refusal_code 0xEB10

  @aoq1_v4_header_bytes 192
  @pccf_v2_bytes 768
  @aod2_footer_bytes 4800

  @enforce_keys [:offset_bytes, :payload_len]
  defstruct magic: @magic,
            flags: @flag_arrow_slab,
            offset_bytes: 0,
            payload_len: 1,
            alignment_bytes: @alignment_bytes,
            reserved: @reserved_zero

  @type refusal_code :: 0xEB10

  @type t :: %__MODULE__{
          magic: binary(),
          flags: non_neg_integer(),
          offset_bytes: non_neg_integer(),
          payload_len: non_neg_integer(),
          alignment_bytes: non_neg_integer(),
          reserved: binary()
        }

  @doc "Canonical header size in bytes (`64`)."
  @spec header_bytes() :: 64
  def header_bytes, do: @header_bytes

  @doc "Canonical 4-byte magic tag (`<<\"AOSL\">>`)."
  @spec magic() :: binary()
  def magic, do: @magic

  @doc "Canonical `FLAG_ARROW_SLAB` flag bit (`1`)."
  @spec flag_arrow_slab() :: 1
  def flag_arrow_slab, do: @flag_arrow_slab

  @doc "Canonical alignment requirement in bytes (`64`)."
  @spec alignment_bytes() :: 64
  def alignment_bytes, do: @alignment_bytes

  @doc "Refusal code returned on any header violation (`0xEB10`)."
  @spec refusal_code() :: refusal_code()
  def refusal_code, do: @refusal_code

  @doc "Companion frame sizes in bytes (`AoQ1 v4`, `PccfV2`, `AOD2` footer)."
  @spec companion_frame_sizes() :: %{
          aoq1_v4_header_bytes: 192,
          pccf_v2_bytes: 768,
          aod2_footer_bytes: 4800
        }
  def companion_frame_sizes do
    %{
      aoq1_v4_header_bytes: @aoq1_v4_header_bytes,
      pccf_v2_bytes: @pccf_v2_bytes,
      aod2_footer_bytes: @aod2_footer_bytes
    }
  end

  @doc """
  Constructs and validates an `AOSL` header struct from `offset_bytes` and `payload_len`.
  """
  @spec new(non_neg_integer(), pos_integer()) :: {:ok, t()} | {:error, refusal_code()}
  def new(offset_bytes, payload_len) do
    validate(%__MODULE__{
      offset_bytes: offset_bytes,
      payload_len: payload_len
    })
  end

  @doc """
  Validates an `AOSL` header struct, map, or 64-byte little-endian binary.

  Returns `{:ok, %AshPPlan.ArrowBlackboard{}}` on success or `{:error, 0xEB10}` on any violation.
  """
  @spec validate(t() | map() | binary()) :: {:ok, t()} | {:error, refusal_code()}
  def validate(bin) when is_binary(bin), do: decode(bin)

  def validate(
        %__MODULE__{
          magic: @magic,
          flags: @flag_arrow_slab,
          offset_bytes: offset_bytes,
          payload_len: payload_len,
          alignment_bytes: @alignment_bytes,
          reserved: @reserved_zero
        } = header
      )
      when is_integer(offset_bytes) and is_integer(payload_len) and
             offset_bytes >= 0 and offset_bytes <= @u64_max and
             rem(offset_bytes, @alignment_bytes) == 0 and
             payload_len > 0 and payload_len <= @u64_max and
             offset_bytes + payload_len <= @u64_max do
    {:ok, header}
  end

  def validate(
        %{
          magic: magic,
          flags: flags,
          alignment_bytes: alignment_bytes,
          offset_bytes: offset_bytes,
          payload_len: payload_len,
          reserved: reserved
        } = map
      )
      when not is_struct(map) and map_size(map) == 6 do
    validate(%__MODULE__{
      magic: magic,
      flags: flags,
      alignment_bytes: alignment_bytes,
      offset_bytes: offset_bytes,
      payload_len: payload_len,
      reserved: reserved
    })
  end

  def validate(_), do: {:error, @refusal_code}

  @doc """
  Validates and encodes an `AOSL` header struct or map into a canonical 64-byte
  little-endian binary.
  """
  @spec encode(t() | map()) :: {:ok, binary()} | {:error, refusal_code()}
  def encode(header) when is_map(header) do
    with {:ok, %__MODULE__{} = valid} <- validate(header) do
      {:ok,
       <<
         @magic::binary,
         valid.flags::unsigned-little-integer-size(32),
         valid.offset_bytes::unsigned-little-integer-size(64),
         valid.payload_len::unsigned-little-integer-size(64),
         valid.alignment_bytes::unsigned-little-integer-size(64),
         0::unsigned-size(256)
       >>}
    end
  end

  def encode(_), do: {:error, @refusal_code}

  @doc """
  Decodes and validates a 64-byte little-endian `AOSL` header binary via binary
  pattern matching.
  """
  @spec decode(binary()) :: {:ok, t()} | {:error, refusal_code()}
  def decode(<<
        "AOSL",
        @flag_arrow_slab::unsigned-little-integer-size(32),
        offset_bytes::unsigned-little-integer-size(64),
        payload_len::unsigned-little-integer-size(64),
        @alignment_bytes::unsigned-little-integer-size(64),
        0::unsigned-size(256)
      >>)
      when rem(offset_bytes, @alignment_bytes) == 0 and
             payload_len > 0 and
             offset_bytes + payload_len <= @u64_max do
    {:ok,
     %__MODULE__{
       magic: @magic,
       flags: @flag_arrow_slab,
       offset_bytes: offset_bytes,
       payload_len: payload_len,
       alignment_bytes: @alignment_bytes,
       reserved: @reserved_zero
     }}
  end

  def decode(_), do: {:error, @refusal_code}
end
