defmodule AshPPlan.CgapBridge do
  @moduledoc """
  Wire-exact integration bridge between `AshPPlan` and `~/cgap` contracts:

    * `cgap-p28` — 80-byte little-endian `P28LicenseAttestation` wire codec,
      non-fingerprinting §5 intrinsic validation, §4.2 transpile transform,
      and §3 canonical instrument-header span extraction.
    * `cgap-ocel2` — refuse-closed OCEL 2.0 projection membrane (events,
      objects, E2O edges, SQLite/DuckDB view DDL with no-wall-clock law) and
      64-byte `AoqEventRow` tap-row codec + 4x5 `Session::step` oracle.
    * `journal-export` — `SMAL` sealed journal segment reader/codec with exact
      fail-closed classification order, IEEE CRC-32 (`:erlang.crc32/1`),
      alignment-64 IPC1 window length (`window_len64/1`), legacy `ROWS_CARRIER_AT`
      (offset 104..112), and `u32` LE column `"v"` decoding.

  All wire constants and refusal classes mirror `~/cgap` pin-for-pin.
  """

  import Bitwise

  # ---- cgap-p28 constants (crates/cgap-p28/src/attestation.rs) ----

  @p28_magic "P28S"
  @p28_version 1
  @p28_flag_root 0x0001
  @p28_flag_derivative 0x0002
  @p28_flag_transpiled 0x0004
  @p28_flag_lineage_mask 0x0007
  @p28_flag_reserved_mask 0xFFF8
  @p28_safe_harbor_ceiling_max_cents 5_000_000_000
  @p28_attestation_len 80
  @zero_digest <<0::256>>

  # ---- cgap-ocel2 constants (crates/cgap-ocel2/src/{lib,tap,view}.rs) ----

  @activity_append "receipt.append"
  @activity_session_step "session.step"
  @activity_session_refuse "session.refuse"
  @activity_boundary_poison "boundary.poison"
  @tap_row_bytes 64
  @tap_reserved_zero <<0::160>>

  @events_ddl """
  CREATE TABLE event_table (
    event_id BIGINT NOT NULL, -- receipt-chain ordinal; NOT a wall clock
    activity VARCHAR NOT NULL, -- closed value list: 'receipt.append' | 'session.step' | 'session.refuse' | 'boundary.poison'
    receipt_digest VARCHAR NOT NULL, -- hex SHA-512 link hash
    block_digest VARCHAR NOT NULL,
    prev_hash VARCHAR NOT NULL
  );
  """

  @objects_ddl """
  CREATE TABLE object_table (
    object_id VARCHAR NOT NULL, -- 'file:<dev>:<ino>' or 'block:<hex8>'
    object_type VARCHAR NOT NULL,
    dev BIGINT, -- NULL for block-derived objects
    ino BIGINT, -- NULL for block-derived objects
    lease_id BIGINT NOT NULL
  );
  """

  @e2o_ddl """
  CREATE TABLE event_object_table (
    event_id BIGINT NOT NULL,
    object_id VARCHAR NOT NULL,
    qualifier VARCHAR NOT NULL
  );
  """

  @ocel_flat_view_ddl """
  CREATE VIEW ocel_flat AS
  SELECT e.event_id, e.activity, e.receipt_digest,
         o.object_id, o.object_type, o.lease_id, x.qualifier
  FROM event_table e
  JOIN event_object_table x ON x.event_id = e.event_id
  JOIN object_table o ON o.object_id = x.object_id;
  """

  # ---- journal-export constants (crates/journal-export/src/{lib,ipc_walk,segment_source}.rs) ----

  @journal_magic "SMAL"
  @rows_carrier_at 104
  @key_rows "cgap:rows"
  @column_name "v"
  @default_max_segment_bytes 268_435_456
  @max_meta_bytes 65_536

  @type p28_attestation :: %{
          required(:license_magic) => binary(),
          required(:version) => non_neg_integer(),
          required(:attestation_flags) => non_neg_integer(),
          required(:safe_harbor_ceiling_cents) => non_neg_integer(),
          required(:origin_authority_digest) => binary(),
          required(:upstream_receipt) => binary()
        }

  @type tap_row :: %{
          required(:ordinal) => non_neg_integer(),
          required(:state) => non_neg_integer(),
          required(:kind) => non_neg_integer(),
          required(:epoch) => non_neg_integer(),
          required(:budget) => non_neg_integer(),
          required(:fingerprint) => binary()
        }

  @type journal_frame :: %{
          required(:seq_id) => non_neg_integer(),
          required(:ts) => integer(),
          required(:event_type) => non_neg_integer(),
          required(:table_id) => non_neg_integer(),
          required(:key) => binary(),
          required(:payload) => binary()
        }

  # ============================================================================
  # Wire Constants Accessor
  # ============================================================================

  @doc "Returns the pinned wire constants for `cgap-p28`, `cgap-ocel2`, and `journal-export`."
  @spec constants() :: map()
  def constants do
    %{
      p28: %{
        license_magic: @p28_magic,
        attestation_version: @p28_version,
        flag_root: @p28_flag_root,
        flag_derivative: @p28_flag_derivative,
        flag_transpiled: @p28_flag_transpiled,
        flag_lineage_mask: @p28_flag_lineage_mask,
        flag_reserved_mask: @p28_flag_reserved_mask,
        safe_harbor_ceiling_max_cents: @p28_safe_harbor_ceiling_max_cents,
        attestation_len: @p28_attestation_len
      },
      ocel2: %{
        activity_append: @activity_append,
        activity_session_step: @activity_session_step,
        activity_session_refuse: @activity_session_refuse,
        activity_boundary_poison: @activity_boundary_poison,
        tap_row_bytes: @tap_row_bytes
      },
      journal_export: %{
        journal_magic: @journal_magic,
        rows_carrier_at: @rows_carrier_at,
        key_rows: @key_rows,
        column_name: @column_name
      }
    }
  end

  # ============================================================================
  # cgap-p28: 80-byte P28LicenseAttestation Codec & Validation
  # ============================================================================

  @doc """
  Encodes a `P28LicenseAttestation` map to its frozen 80-byte little-endian wire layout.
  """
  @spec encode_p28_attestation(p28_attestation()) :: {:ok, binary()} | {:error, :spoliation}
  def encode_p28_attestation(%{
        license_magic: <<magic::binary-size(4)>>,
        version: version,
        attestation_flags: flags,
        safe_harbor_ceiling_cents: ceiling,
        origin_authority_digest: <<origin::binary-size(32)>>,
        upstream_receipt: <<upstream::binary-size(32)>>
      })
      when is_integer(version) and version >= 0 and version <= 0xFFFF and
             is_integer(flags) and flags >= 0 and flags <= 0xFFFF and
             is_integer(ceiling) and ceiling >= 0 and ceiling <= 0xFFFF_FFFF_FFFF_FFFF do
    {:ok,
     <<magic::binary-size(4), version::little-unsigned-16, flags::little-unsigned-16,
       ceiling::little-unsigned-64, origin::binary-size(32), upstream::binary-size(32)>>}
  end

  def encode_p28_attestation(_), do: {:error, :spoliation}

  @doc """
  Decodes an 80-byte little-endian `P28LicenseAttestation` wire binary.

  Total with respect to length: any input not exactly 80 bytes returns `{:error, :spoliation}`.
  """
  @spec decode_p28_attestation(binary()) :: {:ok, p28_attestation()} | {:error, :spoliation}
  def decode_p28_attestation(
        <<magic::binary-size(4), version::little-unsigned-16, flags::little-unsigned-16,
          ceiling::little-unsigned-64, origin::binary-size(32), upstream::binary-size(32)>>
      ) do
    {:ok,
     %{
       license_magic: magic,
       version: version,
       attestation_flags: flags,
       safe_harbor_ceiling_cents: ceiling,
       origin_authority_digest: origin,
       upstream_receipt: upstream
     }}
  end

  def decode_p28_attestation(_), do: {:error, :spoliation}

  @doc """
  Runs `cgap-p28` §5 intrinsic validation (steps 2-5 and 8) in doc order.

  Every failure collapses to the single opaque `{:error, :spoliation}` class
  (no failure fingerprinting).
  """
  @spec validate_p28_intrinsic(p28_attestation() | binary()) :: :ok | {:error, :spoliation}
  def validate_p28_intrinsic(bin) when is_binary(bin) do
    with {:ok, att} <- decode_p28_attestation(bin) do
      validate_p28_intrinsic(att)
    end
  end

  def validate_p28_intrinsic(%{
        license_magic: magic,
        version: version,
        attestation_flags: flags,
        safe_harbor_ceiling_cents: ceiling,
        origin_authority_digest: <<_::binary-size(32)>>,
        upstream_receipt: <<upstream::binary-size(32)>>
      })
      when is_integer(version) and is_integer(flags) and is_integer(ceiling) do
    lineage = band(flags, @p28_flag_lineage_mask)
    reserved = band(flags, @p28_flag_reserved_mask)
    is_root = lineage == @p28_flag_root
    receipt_zero = upstream == @zero_digest

    cond do
      magic != @p28_magic -> {:error, :spoliation}
      version != @p28_version -> {:error, :spoliation}
      popcount3(lineage) != 1 -> {:error, :spoliation}
      reserved != 0 -> {:error, :spoliation}
      is_root != receipt_zero -> {:error, :spoliation}
      ceiling > @p28_safe_harbor_ceiling_max_cents -> {:error, :spoliation}
      true -> :ok
    end
  end

  def validate_p28_intrinsic(_), do: {:error, :spoliation}

  @doc """
  Runs `cgap-p28` §5 full validation: intrinsic checks (steps 2-5, 8) plus
  step 6 (`origin_authority_digest` over canonical instrument header span)
  and step 7 (`upstream_receipt` binding for non-root lineages) using the
  supplied 32-byte digest function (e.g. 32-byte legacy prefix or truncated SHA-512 prefix).

  Every failure collapses to `{:error, :spoliation}`.
  """
  @spec validate_p28_full(p28_attestation() | binary(), keyword()) :: :ok | {:error, :spoliation}
  def validate_p28_full(att_or_bin, opts \\ []) when is_list(opts) do
    with {:ok, att} <- ensure_p28_map(att_or_bin),
         :ok <- validate_p28_intrinsic(att),
         :ok <- verify_p28_origin_digest(att, opts),
         :ok <- verify_p28_parent_receipt(att, opts) do
      :ok
    end
  end

  defp ensure_p28_map(bin) when is_binary(bin), do: decode_p28_attestation(bin)
  defp ensure_p28_map(%{} = att), do: {:ok, att}
  defp ensure_p28_map(_), do: {:error, :spoliation}

  defp verify_p28_origin_digest(att, opts) do
    case {Keyword.get(opts, :instrument), Keyword.get(opts, :hash_fun)} do
      {instrument, hash_fun} when is_binary(instrument) and is_function(hash_fun, 1) ->
        with {:ok, span} <- instrument_header_span(instrument),
             {:digest, <<digest::binary-size(32)>>} <- {:digest, hash_fun.(span)},
             {:match, true} <- {:match, digest == att.origin_authority_digest} do
          :ok
        else
          :error ->
            {:error, :spoliation}

          {:digest, bad_digest} when not is_binary(bad_digest) or byte_size(bad_digest) != 32 ->
            {:error, :spoliation}

          {:match, false} ->
            {:error, :spoliation}
        end

      _ ->
        {:error, :spoliation}
    end
  end

  defp verify_p28_parent_receipt(att, opts) do
    is_root? = band(att.attestation_flags, @p28_flag_lineage_mask) == @p28_flag_root

    case Keyword.get(opts, :expected_upstream_receipt) do
      nil when is_root? ->
        :ok

      <<expected::binary-size(32)>> ->
        if att.upstream_receipt == expected, do: :ok, else: {:error, :spoliation}

      _ ->
        {:error, :spoliation}
    end
  end

  @doc """
  `cgap-p28` §2.2/§4.2 transpile transform: copies the parent record, replaces
  lineage bits with `FLAG_TRANSPILED` (`0x0004`), and binds `upstream_receipt`
  to the 32-byte transpiler output receipt.
  """
  @spec transpile_p28(p28_attestation(), binary()) ::
          {:ok, p28_attestation()} | {:error, :spoliation}
  def transpile_p28(%{attestation_flags: flags} = parent, <<receipt::binary-size(32)>>)
      when is_integer(flags) do
    new_flags = bor(band(flags, bnot(@p28_flag_lineage_mask)), @p28_flag_transpiled)
    {:ok, %{parent | attestation_flags: new_flags, upstream_receipt: receipt}}
  end

  def transpile_p28(_, _), do: {:error, :spoliation}

  @doc """
  `cgap-p28` §3 canonical instrument-header span: returns bytes from start
  through the first line that is exactly `---` (inclusive of its newline,
  supporting LF and CRLF). Returns `:error` when no separator line exists.
  """
  @spec instrument_header_span(binary()) :: {:ok, binary()} | :error
  def instrument_header_span(full) when is_binary(full) do
    find_separator_span(full, 0, byte_size(full))
  end

  defp find_separator_span(_full, start, total) when start >= total, do: :error

  defp find_separator_span(full, start, total) do
    rest_len = total - start

    line_end =
      case :binary.match(full, "\n", scope: {start, rest_len}) do
        {pos, 1} -> pos + 1
        :nomatch -> total
      end

    raw_line = binary_part(full, start, line_end - start)
    trimmed = raw_line |> String.trim_trailing("\n") |> String.trim_trailing("\r")

    if trimmed == "---" do
      {:ok, binary_part(full, 0, line_end)}
    else
      find_separator_span(full, line_end, total)
    end
  end

  defp popcount3(bits) do
    band(bits, 1) + band(bsr(bits, 1), 1) + band(bsr(bits, 2), 1)
  end

  # ============================================================================
  # cgap-ocel2: Projection Membrane, View DDL, and AoQ Tap Row
  # ============================================================================

  @doc """
  Returns the SQLite/DuckDB OCEL 2.0 DDL statements (`event_table`,
  `object_table`, `event_object_table`, and `ocel_flat` view) matching
  `cgap-ocel2/src/view.rs`.
  """
  @spec ocel2_ddl() :: %{
          events: String.t(),
          objects: String.t(),
          e2o: String.t(),
          ocel_flat_view: String.t(),
          full: String.t()
        }
  def ocel2_ddl do
    events = String.trim(@events_ddl)
    objects = String.trim(@objects_ddl)
    e2o = String.trim(@e2o_ddl)
    flat = String.trim(@ocel_flat_view_ddl)

    %{
      events: events,
      objects: objects,
      e2o: e2o,
      ocel_flat_view: flat,
      full: Enum.join([events, objects, e2o, flat], "\n")
    }
  end

  @doc """
  Encodes a 64-byte `AoqEventRow` (`cgap-ocel2/src/tap.rs`).
  """
  @spec encode_tap_row(tap_row()) :: {:ok, binary()} | {:error, :spoliation}
  def encode_tap_row(%{
        ordinal: ordinal,
        state: state,
        kind: kind,
        epoch: epoch,
        budget: budget,
        fingerprint: <<fp::binary-size(32)>>
      })
      when is_integer(ordinal) and ordinal >= 0 and ordinal <= 0xFFFF_FFFF and
             is_integer(state) and state >= 0 and state <= 0xFF and
             is_integer(kind) and kind >= 0 and kind <= 0xFF and
             is_integer(epoch) and epoch >= 0 and epoch <= 0xFFFF and
             is_integer(budget) and budget >= 0 and budget <= 0xFFFF_FFFF do
    {:ok,
     <<ordinal::little-unsigned-32, state::unsigned-8, kind::unsigned-8,
       epoch::little-unsigned-16, budget::little-unsigned-32, fp::binary-size(32),
       @tap_reserved_zero::binary>>}
  end

  def encode_tap_row(_), do: {:error, :spoliation}

  @doc """
  Decodes a 64-byte `AoqEventRow`. Refuses wrong length with `{:error, :spoliation}`
  and non-zero reserved bytes (`44..64`) with `{:error, :reserved_not_zero}`
  (matching `cgap-ocel2/src/tap.rs` `TapRefusal::ReservedNotZero`).
  """
  @spec decode_tap_row(binary()) ::
          {:ok, tap_row()} | {:error, :spoliation | :reserved_not_zero}
  def decode_tap_row(
        <<ordinal::little-unsigned-32, state::unsigned-8, kind::unsigned-8,
          epoch::little-unsigned-16, budget::little-unsigned-32, fp::binary-size(32),
          reserved::binary-size(20)>>
      ) do
    if reserved == @tap_reserved_zero do
      {:ok,
       %{
         ordinal: ordinal,
         state: state,
         kind: kind,
         epoch: epoch,
         budget: budget,
         fingerprint: fp
       }}
    else
      {:error, :reserved_not_zero}
    end
  end

  def decode_tap_row(_), do: {:error, :spoliation}

  @doc """
  Enforces the 4x5 AoQ `Session::step` transition oracle (`cgap-ocel2/src/tap.rs`):

    * `0` (HandshakeInit) + `0` (HandshakeEk) -> `1` (HandshakeWait)
    * `1` (HandshakeWait) + `1` (HandshakeFinish) -> `2` (Established)
    * `2` (Established) + `2` (AppData) -> `2` (Established)
    * `2` (Established) + `3` (Rekey) -> `2` (Established)
    * `0 | 1 | 2` + `4` (Close) -> `3` (Closed)
  """
  @spec verify_session_transition(non_neg_integer(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, :invalid_transition}
  def verify_session_transition(0, 0), do: {:ok, 1}
  def verify_session_transition(1, 1), do: {:ok, 2}
  def verify_session_transition(2, 2), do: {:ok, 2}
  def verify_session_transition(2, 3), do: {:ok, 2}
  def verify_session_transition(state, 4) when state in [0, 1, 2], do: {:ok, 3}
  def verify_session_transition(_, _), do: {:error, :invalid_transition}

  @doc """
  Refuse-closed OCEL 2.0 projection of a receipt chain (`cgap-ocel2/src/lib.rs`).

  Gate order:
    1. `length(witnesses) != length(receipts)` -> `{:error, :witness_count_mismatch}`
    2. `receipts == []` -> `{:error, :empty_chain}`
    3. `validate_p28_intrinsic(license)` -> `{:error, :spoliation}`
    4. Zero-gap ordinal (`0..n-1`) and `prev_hash` linkage check -> `{:error, :spoliation}`
    5. Pure emission of `events`, `objects`, and `e2o` tables.
  """
  @spec project_ocel2([map()], p28_attestation() | binary(), [map()], keyword()) ::
          {:ok, %{events: [map()], objects: [map()], e2o: [map()]}}
          | {:error, :witness_count_mismatch | :empty_chain | :spoliation}
  def project_ocel2(receipts, license, witnesses, opts \\ [])
      when is_list(receipts) and is_list(witnesses) and is_list(opts) do
    cond do
      length(witnesses) != length(receipts) ->
        {:error, :witness_count_mismatch}

      receipts == [] ->
        {:error, :empty_chain}

      true ->
        with :ok <- validate_p28_intrinsic(license),
             :ok <- verify_receipt_chain_linkage(receipts, 0, @zero_digest),
             :ok <- verify_ocel2_blocks(receipts, opts) do
          {:ok, emit_ocel2_tables(receipts, witnesses)}
        end
    end
  end

  defp verify_ocel2_blocks(receipts, opts) do
    case {Keyword.fetch(opts, :blocks), Keyword.fetch(opts, :hash_fun)} do
      {:error, :error} ->
        :ok

      {{:ok, blocks}, {:ok, hash_fun}} when is_list(blocks) and is_function(hash_fun, 1) ->
        if length(blocks) != length(receipts) do
          {:error, :spoliation}
        else
          receipts
          |> Enum.zip(blocks)
          |> Enum.reduce_while(:ok, fn {r, block_bytes}, :ok ->
            if is_binary(block_bytes) and hash_fun.(block_bytes) == r.block_digest do
              {:cont, :ok}
            else
              {:halt, {:error, :spoliation}}
            end
          end)
        end

      _ ->
        {:error, :spoliation}
    end
  end

  defp verify_receipt_chain_linkage([], _expected_index, _expected_prev), do: :ok

  defp verify_receipt_chain_linkage(
         [
           %{
             index: idx,
             hash: <<hash::binary-size(32)>>,
             block_digest: <<_::binary-size(32)>>,
             prev_hash: <<prev::binary-size(32)>>
           }
           | rest
         ],
         expected_index,
         expected_prev
       ) do
    if idx == expected_index and prev == expected_prev do
      verify_receipt_chain_linkage(rest, expected_index + 1, hash)
    else
      {:error, :spoliation}
    end
  end

  defp verify_receipt_chain_linkage(_, _, _), do: {:error, :spoliation}

  defp emit_ocel2_tables(receipts, witnesses) do
    {events, objects, e2o} =
      receipts
      |> Enum.zip(witnesses)
      |> Enum.reduce({[], [], []}, fn {r, w}, {ev_acc, ob_acc, e2o_acc} ->
        block_hex = Base.encode16(r.block_digest, case: :lower)
        bid = "block:" <> binary_part(block_hex, 0, 8)
        lease_id = Map.fetch!(w, :lease_id)

        event = %{
          event_id: r.index,
          activity: @activity_append,
          receipt_digest: Base.encode16(r.hash, case: :lower),
          block_digest: block_hex,
          prev_hash: Base.encode16(r.prev_hash, case: :lower)
        }

        block_obj = %{
          object_id: bid,
          object_type: "sealed_block",
          dev: nil,
          ino: nil,
          lease_id: lease_id
        }

        block_edge = %{
          event_id: r.index,
          object_id: bid,
          qualifier: "committed_block"
        }

        case Map.get(w, :file) do
          %{dev: dev, ino: ino} when is_integer(dev) and is_integer(ino) ->
            fid = "file:#{dev}:#{ino}"

            file_obj = %{
              object_id: fid,
              object_type: "file",
              dev: dev,
              ino: ino,
              lease_id: lease_id
            }

            file_edge = %{
              event_id: r.index,
              object_id: fid,
              qualifier: "witness"
            }

            {[event | ev_acc], [file_obj, block_obj | ob_acc], [file_edge, block_edge | e2o_acc]}

          _ ->
            {[event | ev_acc], [block_obj | ob_acc], [block_edge | e2o_acc]}
        end
      end)

    %{
      events: Enum.reverse(events),
      objects: Enum.reverse(objects),
      e2o: Enum.reverse(e2o)
    }
  end

  # ============================================================================
  # journal-export: SMAL Sealed Segments & IPC1 Window Carrier
  # ============================================================================

  @doc """
  Window length for an alignment-64 IPC1 window over `body_len` bytes
  (`journal-export/src/lib.rs::window_len64`):

      pad = div(body_len + 63, 64) * 64
      8 + 120 + body_len + pad + 8
  """
  @spec window_len64(non_neg_integer()) :: non_neg_integer()
  def window_len64(body_len) when is_integer(body_len) and body_len >= 0 do
    pad = div(body_len + 63, 64) * 64
    8 + 120 + body_len + pad + 8
  end

  @doc """
  Extracts the legacy-era u64 LE rows carrier at window offset `104..112`.
  Absent or zero returns `{:error, :rows_carrier_missing}`.
  """
  @spec rows_carrier(binary()) :: {:ok, pos_integer()} | {:error, :rows_carrier_missing}
  def rows_carrier(buf) when is_binary(buf) and byte_size(buf) >= @rows_carrier_at + 8 do
    <<_::binary-size(@rows_carrier_at), rows::little-unsigned-64, _::binary>> = buf
    if rows == 0, do: {:error, :rows_carrier_missing}, else: {:ok, rows}
  end

  def rows_carrier(_), do: {:error, :rows_carrier_missing}

  @doc """
  Decodes the single `u32` LE column `"v"` from a verified window body.
  Refuses if `byte_size(body) != rows * 4` with `{:error, {:body_layout, byte_size(body), rows}}`.
  """
  @spec decode_u32_column(binary(), pos_integer()) ::
          {:ok, [non_neg_integer()]} | {:error, {:body_layout, non_neg_integer(), pos_integer()}}
  def decode_u32_column(body, rows)
      when is_binary(body) and is_integer(rows) and rows > 0 do
    if byte_size(body) != rows * 4 do
      {:error, {:body_layout, byte_size(body), rows}}
    else
      values = for <<v::little-unsigned-32 <- body>>, do: v
      {:ok, values}
    end
  end

  @doc """
  Encodes a single `SMAL` journal frame with big-endian header and trailing
  IEEE CRC-32 (`:erlang.crc32/1`) over the frame body.
  """
  @spec encode_journal_frame(journal_frame()) :: binary()
  def encode_journal_frame(%{
        seq_id: seq_id,
        ts: ts,
        event_type: event_type,
        table_id: table_id,
        key: key,
        payload: payload
      })
      when is_integer(seq_id) and is_integer(ts) and is_integer(event_type) and
             is_integer(table_id) and is_binary(key) and is_binary(payload) do
    body =
      <<seq_id::big-unsigned-64, ts::big-signed-64, event_type::big-unsigned-16,
        table_id::big-unsigned-16, byte_size(key)::big-unsigned-32, key::binary,
        byte_size(payload)::big-unsigned-32, payload::binary>>

    crc = :erlang.crc32(body)
    frame_len = byte_size(body) + 4
    <<@journal_magic::binary, frame_len::big-unsigned-32, body::binary, crc::big-unsigned-32>>
  end

  @doc """
  Parses `SMAL` journal frames in exact `journal-export/src/segment_source.rs`
  fail-closed order: truncated_tail -> bad_magic -> bad_frame_len ->
  truncated_frame -> crc_mismatch -> body layout -> seq_regression.
  """
  @spec parse_journal_frames(binary()) :: {:ok, [journal_frame()]} | {:error, term()}
  def parse_journal_frames(bin) when is_binary(bin) do
    do_parse_frames(bin, 0, nil, [])
  end

  defp do_parse_frames(bin, offset, _prev_seq, acc) when offset == byte_size(bin) do
    {:ok, Enum.reverse(acc)}
  end

  defp do_parse_frames(bin, offset, prev_seq, acc) do
    have = byte_size(bin) - offset

    cond do
      have < 8 ->
        {:error, {:truncated_tail, offset, have}}

      binary_part(bin, offset, 4) != @journal_magic ->
        {:error, {:bad_magic, offset}}

      true ->
        <<frame_len::big-unsigned-32>> = binary_part(bin, offset + 4, 4)

        cond do
          frame_len < 4 ->
            {:error, {:bad_frame_len, offset, have}}

          8 + frame_len > have ->
            {:error, {:truncated_frame, offset, have}}

          true ->
            body_size = frame_len - 4
            body = binary_part(bin, offset + 8, body_size)
            <<crc::big-unsigned-32>> = binary_part(bin, offset + 8 + body_size, 4)

            if :erlang.crc32(body) != crc do
              {:error, {:crc_mismatch, length(acc)}}
            else
              with {:ok, frame} <- decode_journal_frame_body(body, offset),
                   :ok <- check_seq_advance(prev_seq, frame.seq_id) do
                do_parse_frames(bin, offset + 8 + frame_len, frame.seq_id, [frame | acc])
              end
            end
        end
    end
  end

  defp decode_journal_frame_body(body, offset) do
    body_len = byte_size(body)

    if body_len < 28 do
      {:error, {:truncated_frame, offset, body_len}}
    else
      <<seq_id::big-unsigned-64, ts::big-signed-64, event_type::big-unsigned-16,
        table_id::big-unsigned-16, key_len::big-unsigned-32, rest::binary>> = body

      if byte_size(rest) < key_len + 4 do
        {:error, {:truncated_frame, offset, body_len}}
      else
        <<key::binary-size(^key_len), payload_len::big-unsigned-32, payload::binary>> = rest

        if byte_size(payload) != payload_len do
          {:error, {:truncated_frame, offset, body_len}}
        else
          {:ok,
           %{
             seq_id: seq_id,
             ts: ts,
             event_type: event_type,
             table_id: table_id,
             key: key,
             payload: payload
           }}
        end
      end
    end
  end

  defp check_seq_advance(nil, _seq_id), do: :ok

  defp check_seq_advance(prev, seq_id) do
    if seq_id == prev + 1 do
      :ok
    else
      {:error, {:seq_regression, prev + 1, seq_id}}
    end
  end

  @doc """
  Reads a sealed journal segment fail-closed in `segment_source.rs` order:
  `.seal` -> `.meta.json` -> manifest `sha512` -> `SMAL` frames.
  """
  @spec read_sealed_segment(Path.t()) ::
          {:ok, %{frames: [journal_frame()], sha512: binary()}} | {:error, term()}
  def read_sealed_segment(path) when is_binary(path) do
    seal_path = path <> ".seal"
    meta_path = path <> ".meta.json"

    cond do
      not File.exists?(seal_path) ->
        {:error, :not_sealed}

      not File.exists?(meta_path) ->
        {:error, :missing_meta}

      true ->
        with {:ok, bin} <-
               read_capped(
                 path,
                 Application.get_env(
                   :ash_pplan,
                   :max_sealed_segment_bytes,
                   @default_max_segment_bytes
                 )
               ),
             {:ok, manifest_sha} <- read_manifest_sha512(meta_path),
             actual_sha = :crypto.hash(:sha512, bin),
             :ok <- verify_manifest_sha(manifest_sha, actual_sha),
             {:ok, frames} <- parse_journal_frames(bin) do
          {:ok, %{frames: frames, sha512: actual_sha}}
        else
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp read_capped(path, cap) do
    case File.stat(path) do
      {:ok, %{size: size}} when size > cap -> {:error, {:too_large, cap}}
      {:ok, _} -> File.read(path)
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_manifest_sha512(meta_path) do
    with {:ok, body} <- read_capped(meta_path, @max_meta_bytes),
         {:ok, %{"sha512" => hex}} when is_binary(hex) and byte_size(hex) == 128 <-
           Jason.decode(body),
         {:hex, {:ok, raw}} when raw != <<0::512>> <- {:hex, Base.decode16(hex, case: :lower)} do
      {:ok, raw}
    else
      {:error, reason} -> {:error, reason}
      {:ok, _invalid_manifest} -> {:error, :invalid_manifest}
      {:hex, _} -> {:error, :invalid_manifest_hex}
    end
  end

  defp verify_manifest_sha(got, expected) do
    if is_binary(got) and is_binary(expected) and byte_size(got) == byte_size(expected) and
         :crypto.hash_equals(got, expected) do
      :ok
    else
      {:error, {:manifest_mismatch, got, expected}}
    end
  end
end
