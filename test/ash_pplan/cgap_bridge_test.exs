defmodule AshPPlan.CgapBridgeTest do
  use ExUnit.Case, async: true

  alias AshPPlan.CgapBridge

  @zero32 <<0::256>>
  @origin32 :binary.copy(<<0xAB>>, 32)
  @parent32 :binary.copy(<<0xCD>>, 32)

  defp valid_root_p28 do
    %{
      license_magic: "P28S",
      version: 1,
      attestation_flags: 0x0001,
      safe_harbor_ceiling_cents: 5_000_000_000,
      origin_authority_digest: @origin32,
      upstream_receipt: @zero32
    }
  end

  describe "constants/0" do
    test "exposes exact pinned wire constants from ~/cgap" do
      c = CgapBridge.constants()

      assert c.p28.license_magic == "P28S"
      assert c.p28.attestation_version == 1
      assert c.p28.flag_root == 0x0001
      assert c.p28.flag_derivative == 0x0002
      assert c.p28.flag_transpiled == 0x0004
      assert c.p28.flag_lineage_mask == 0x0007
      assert c.p28.flag_reserved_mask == 0xFFF8
      assert c.p28.safe_harbor_ceiling_max_cents == 5_000_000_000
      assert c.p28.attestation_len == 80

      assert c.ocel2.activity_append == "receipt.append"
      assert c.ocel2.activity_session_step == "session.step"
      assert c.ocel2.activity_session_refuse == "session.refuse"
      assert c.ocel2.activity_boundary_poison == "boundary.poison"
      assert c.ocel2.tap_row_bytes == 64

      assert c.journal_export.journal_magic == "SMAL"
      assert c.journal_export.rows_carrier_at == 104
      assert c.journal_export.key_rows == "cgap:rows"
      assert c.journal_export.column_name == "v"
    end
  end

  describe "cgap-p28 wire codec, intrinsic validation, transpile, and header span" do
    test "round-trips 80-byte little-endian P28LicenseAttestation" do
      att = valid_root_p28()
      assert {:ok, bytes} = CgapBridge.encode_p28_attestation(att)
      assert byte_size(bytes) == 80
      assert {:ok, ^att} = CgapBridge.decode_p28_attestation(bytes)
      assert :ok = CgapBridge.validate_p28_intrinsic(bytes)
    end

    test "refuses non-80-byte inputs with opaque :spoliation" do
      assert {:error, :spoliation} = CgapBridge.decode_p28_attestation(<<0::632>>)
      assert {:error, :spoliation} = CgapBridge.decode_p28_attestation(<<0::648>>)
    end

    test "refuses every §5 intrinsic violation with the single opaque :spoliation class" do
      root = valid_root_p28()

      # bad magic
      assert {:error, :spoliation} =
               CgapBridge.validate_p28_intrinsic(%{root | license_magic: "NOPE"})

      # bad version
      assert {:error, :spoliation} =
               CgapBridge.validate_p28_intrinsic(%{root | version: 2})

      # zero lineage bits
      assert {:error, :spoliation} =
               CgapBridge.validate_p28_intrinsic(%{root | attestation_flags: 0x0000})

      # multiple lineage bits
      assert {:error, :spoliation} =
               CgapBridge.validate_p28_intrinsic(%{root | attestation_flags: 0x0003})

      # non-zero reserved bits
      assert {:error, :spoliation} =
               CgapBridge.validate_p28_intrinsic(%{root | attestation_flags: 0x0009})

      # root with non-zero upstream_receipt
      assert {:error, :spoliation} =
               CgapBridge.validate_p28_intrinsic(%{root | upstream_receipt: @parent32})

      # derivative with zero upstream_receipt
      assert {:error, :spoliation} =
               CgapBridge.validate_p28_intrinsic(%{root | attestation_flags: 0x0002})

      # ceiling above $50M
      assert {:error, :spoliation} =
               CgapBridge.validate_p28_intrinsic(%{
                 root
                 | safe_harbor_ceiling_cents: 5_000_000_001
               })
    end

    test "transpile_p28/2 clears parent lineage bits, sets FLAG_TRANSPILED, and binds receipt" do
      root = valid_root_p28()
      assert {:ok, child} = CgapBridge.transpile_p28(root, @parent32)
      assert child.attestation_flags == 0x0004
      assert child.upstream_receipt == @parent32
      assert :ok = CgapBridge.validate_p28_intrinsic(child)
    end

    test "instrument_header_span/1 extracts canonical header through --- separator" do
      doc = "title: P28-SIL\nversion: 1\n---\nbody text\n"
      assert {:ok, "title: P28-SIL\nversion: 1\n---\n"} = CgapBridge.instrument_header_span(doc)

      crlf = "title: P28-SIL\r\n---\r\nbody"
      assert {:ok, "title: P28-SIL\r\n---\r\n"} = CgapBridge.instrument_header_span(crlf)

      assert :error = CgapBridge.instrument_header_span("no separator here\n")
    end
  end

  describe "cgap-ocel2 projection, view DDL, tap row, and session oracle" do
    test "ocel2_ddl/0 names all three tables, flat view, and no-wall-clock invariant" do
      ddl = CgapBridge.ocel2_ddl()

      for needle <- [
            "CREATE TABLE event_table",
            "CREATE TABLE object_table",
            "CREATE TABLE event_object_table",
            "CREATE VIEW ocel_flat",
            "JOIN event_object_table",
            "JOIN object_table",
            "NOT a wall clock"
          ] do
        assert ddl.full =~ needle
      end
    end

    test "round-trips 64-byte AoqEventRow and refuses non-zero reserved bytes" do
      row = %{
        ordinal: 7,
        state: 2,
        kind: 2,
        epoch: 1,
        budget: 1024,
        fingerprint: @origin32
      }

      assert {:ok, bin} = CgapBridge.encode_tap_row(row)
      assert byte_size(bin) == 64
      assert {:ok, ^row} = CgapBridge.decode_tap_row(bin)

      # mutate reserved byte at offset 44
      tampered = binary_part(bin, 0, 44) <> <<1>> <> binary_part(bin, 45, 19)
      assert {:error, :reserved_not_zero} = CgapBridge.decode_tap_row(tampered)
    end

    test "validate_p28_full/2 verifies origin header digest and parent upstream_receipt" do
      doc = "title: P28-SIL\n---\nbody"
      hash_fun = &:crypto.hash(:sha256, &1)
      {:ok, span} = CgapBridge.instrument_header_span(doc)
      origin_digest = hash_fun.(span)

      root = %{valid_root_p28() | origin_authority_digest: origin_digest}
      assert :ok = CgapBridge.validate_p28_full(root, instrument: doc, hash_fun: hash_fun)

      assert {:error, :spoliation} =
               CgapBridge.validate_p28_full(root, instrument: "other\n---\n", hash_fun: hash_fun)

      {:ok, child} = CgapBridge.transpile_p28(root, @parent32)

      assert :ok =
               CgapBridge.validate_p28_full(child,
                 instrument: doc,
                 hash_fun: hash_fun,
                 expected_upstream_receipt: @parent32
               )

      assert {:error, :spoliation} =
               CgapBridge.validate_p28_full(child,
                 expected_upstream_receipt: @origin32
               )
    end

    test "project_ocel2/4 verifies live block digests when blocks and hash_fun are provided" do
      hash_fun = &:crypto.hash(:sha256, &1)
      block0 = "sealed-block-0"
      b0 = hash_fun.(block0)
      h0 = :binary.copy(<<0x11>>, 32)
      r0 = %{index: 0, hash: h0, block_digest: b0, prev_hash: @zero32}

      assert {:ok, %{events: [_]}} =
               CgapBridge.project_ocel2([r0], valid_root_p28(), [%{lease_id: 1}],
                 blocks: [block0],
                 hash_fun: hash_fun
               )

      assert {:error, :spoliation} =
               CgapBridge.project_ocel2([r0], valid_root_p28(), [%{lease_id: 1}],
                 blocks: ["tampered-block-0"],
                 hash_fun: hash_fun
               )
    end

    test "verify_session_transition/2 enforces the 4x5 Session::step oracle" do
      assert {:ok, 1} = CgapBridge.verify_session_transition(0, 0)
      assert {:ok, 2} = CgapBridge.verify_session_transition(1, 1)
      assert {:ok, 2} = CgapBridge.verify_session_transition(2, 2)
      assert {:ok, 2} = CgapBridge.verify_session_transition(2, 3)
      assert {:ok, 3} = CgapBridge.verify_session_transition(0, 4)
      assert {:ok, 3} = CgapBridge.verify_session_transition(1, 4)
      assert {:ok, 3} = CgapBridge.verify_session_transition(2, 4)

      assert {:error, :invalid_transition} = CgapBridge.verify_session_transition(3, 4)
      assert {:error, :invalid_transition} = CgapBridge.verify_session_transition(0, 2)
    end

    test "project_ocel2/3 projects verified chain with fallback block and file witnesses" do
      h0 = :binary.copy(<<0x11>>, 32)
      b0 = :binary.copy(<<0xAA>>, 32)
      h1 = :binary.copy(<<0x22>>, 32)
      b1 = :binary.copy(<<0xBB>>, 32)

      receipts = [
        %{index: 0, hash: h0, block_digest: b0, prev_hash: @zero32},
        %{index: 1, hash: h1, block_digest: b1, prev_hash: h0}
      ]

      witnesses = [
        %{lease_id: 10, file: nil},
        %{lease_id: 11, file: %{dev: 42, ino: 99}}
      ]

      assert {:ok, %{events: events, objects: objects, e2o: e2o}} =
               CgapBridge.project_ocel2(receipts, valid_root_p28(), witnesses)

      assert length(events) == 2
      assert Enum.map(events, & &1.event_id) == [0, 1]
      assert Enum.all?(events, &(&1.activity == "receipt.append"))

      assert length(objects) == 3

      assert Enum.map(objects, & &1.object_id) == [
               "block:aaaaaaaa",
               "block:bbbbbbbb",
               "file:42:99"
             ]

      assert length(e2o) == 3
      assert Enum.map(e2o, & &1.qualifier) == ["committed_block", "committed_block", "witness"]
    end

    test "project_ocel2/3 refuses empty chain, witness mismatch, bad license, and broken linkage" do
      h0 = :binary.copy(<<0x11>>, 32)
      b0 = :binary.copy(<<0xAA>>, 32)
      r0 = %{index: 0, hash: h0, block_digest: b0, prev_hash: @zero32}

      assert {:error, :empty_chain} = CgapBridge.project_ocel2([], valid_root_p28(), [])

      assert {:error, :witness_count_mismatch} =
               CgapBridge.project_ocel2([r0], valid_root_p28(), [])

      assert {:error, :spoliation} =
               CgapBridge.project_ocel2(
                 [r0],
                 %{valid_root_p28() | license_magic: "XXXX"},
                 [%{lease_id: 1}]
               )

      broken_r1 = %{index: 1, hash: @parent32, block_digest: b0, prev_hash: @zero32}

      assert {:error, :spoliation} =
               CgapBridge.project_ocel2([r0, broken_r1], valid_root_p28(), [
                 %{lease_id: 1},
                 %{lease_id: 2}
               ])
    end
  end

  describe "journal-export SMAL frames, sealed segments, and IPC1 window carrier" do
    test "window_len64/1 matches cgap pad_to law" do
      assert CgapBridge.window_len64(0) == 8 + 120 + 0 + 0 + 8
      assert CgapBridge.window_len64(8) == 8 + 120 + 8 + 64 + 8
      assert CgapBridge.window_len64(64) == 8 + 120 + 64 + 64 + 8
    end

    test "rows_carrier/1 extracts u64 LE at offset 104..112 and refuses zero/short buffers" do
      buf = <<0::832, 42::little-unsigned-64, 0::64>>
      assert {:ok, 42} = CgapBridge.rows_carrier(buf)

      zero_buf = <<0::832, 0::little-unsigned-64, 0::64>>
      assert {:error, :rows_carrier_missing} = CgapBridge.rows_carrier(zero_buf)
      assert {:error, :rows_carrier_missing} = CgapBridge.rows_carrier(<<0::80>>)
    end

    test "decode_u32_column/2 decodes u32 LE values and refuses layout mismatch" do
      body = <<10::little-unsigned-32, 20::little-unsigned-32, 30::little-unsigned-32>>
      assert {:ok, [10, 20, 30]} = CgapBridge.decode_u32_column(body, 3)
      assert {:error, {:body_layout, 12, 4}} = CgapBridge.decode_u32_column(body, 4)
    end

    test "encode_journal_frame/1 and parse_journal_frames/1 round-trip and enforce fail-closed order" do
      f1 = %{seq_id: 1, ts: 1000, event_type: 1, table_id: 2, key: "k1", payload: "p1"}
      f2 = %{seq_id: 2, ts: 1001, event_type: 1, table_id: 2, key: "k2", payload: "p2"}

      bin = CgapBridge.encode_journal_frame(f1) <> CgapBridge.encode_journal_frame(f2)
      assert {:ok, [^f1, ^f2]} = CgapBridge.parse_journal_frames(bin)

      # bad magic
      assert {:error, {:bad_magic, 0}} = CgapBridge.parse_journal_frames("NOPE" <> <<0::32>>)

      # truncated tail
      assert {:error, {:truncated_tail, 0, 3}} = CgapBridge.parse_journal_frames("SMA")

      # crc mismatch (flip last byte)
      tampered = binary_part(bin, 0, byte_size(bin) - 1) <> <<Bitwise.bxor(:binary.last(bin), 1)>>
      assert {:error, {:crc_mismatch, 1}} = CgapBridge.parse_journal_frames(tampered)

      # seq regression
      f_bad_seq = %{f2 | seq_id: 5}

      bad_seq_bin =
        CgapBridge.encode_journal_frame(f1) <> CgapBridge.encode_journal_frame(f_bad_seq)

      assert {:error, {:seq_regression, 2, 5}} = CgapBridge.parse_journal_frames(bad_seq_bin)
    end

    test "read_sealed_segment/1 enforces .seal -> .meta.json -> manifest sha256 -> frames" do
      tmp_dir =
        Path.join(System.tmp_dir!(), "cgap_bridge_test_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      seg_path = Path.join(tmp_dir, "0001.journal")
      f1 = %{seq_id: 1, ts: 1000, event_type: 1, table_id: 2, key: "k1", payload: "p1"}
      bin = CgapBridge.encode_journal_frame(f1)
      File.write!(seg_path, bin)

      # missing .seal
      assert {:error, :not_sealed} = CgapBridge.read_sealed_segment(seg_path)

      # add .seal, missing .meta.json
      File.write!(seg_path <> ".seal", "")
      assert {:error, :missing_meta} = CgapBridge.read_sealed_segment(seg_path)

      # add mismatched .meta.json
      wrong_hex = String.duplicate("00", 32)
      File.write!(seg_path <> ".meta.json", Jason.encode!(%{"sha256" => wrong_hex}))
      assert {:error, {:manifest_mismatch, _, _}} = CgapBridge.read_sealed_segment(seg_path)

      # add valid .meta.json
      actual_sha = :crypto.hash(:sha256, bin)
      valid_hex = Base.encode16(actual_sha, case: :lower)
      File.write!(seg_path <> ".meta.json", Jason.encode!(%{"sha256" => valid_hex}))

      assert {:ok, %{frames: [^f1], sha256: ^actual_sha}} =
               CgapBridge.read_sealed_segment(seg_path)
    end

    test "read_sealed_segment/1 refuses oversize meta and oversize (sparse) segment" do
      tmp_dir =
        Path.join(System.tmp_dir!(), "cgap_bridge_cap_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      seg_path = Path.join(tmp_dir, "0001.journal")
      File.write!(seg_path, "x")
      File.write!(seg_path <> ".seal", "")
      File.write!(seg_path <> ".meta.json", String.duplicate(" ", 65_537))

      assert {:error, {:too_large, 65_536}} = CgapBridge.read_sealed_segment(seg_path)

      # sparse file one byte past the 256 MiB default cap
      File.write!(
        seg_path <> ".meta.json",
        Jason.encode!(%{"sha256" => String.duplicate("00", 32)})
      )

      cap = 268_435_456
      {:ok, fd} = :file.open(seg_path, [:write, :raw, :binary])
      :ok = :file.pwrite(fd, cap, <<0>>)
      :ok = :file.close(fd)

      assert {:error, {:too_large, ^cap}} = CgapBridge.read_sealed_segment(seg_path)
    end
  end
end
