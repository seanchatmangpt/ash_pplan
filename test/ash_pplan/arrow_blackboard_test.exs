defmodule AshPPlan.ArrowBlackboardTest do
  use ExUnit.Case, async: true

  alias AshPPlan.ArrowBlackboard

  @refusal 0xEB10
  @u64_max 0xFFFFFFFFFFFFFFFF

  defp raw_wire(opts) do
    magic = Keyword.get(opts, :magic, "AOSL")
    flags = Keyword.get(opts, :flags, 1)
    offset_bytes = Keyword.get(opts, :offset_bytes, 0)
    payload_len = Keyword.get(opts, :payload_len, 1)
    alignment_bytes = Keyword.get(opts, :alignment_bytes, 64)
    reserved = Keyword.get(opts, :reserved, <<0::256>>)

    <<
      magic::binary-size(4),
      flags::unsigned-little-integer-size(32),
      offset_bytes::unsigned-little-integer-size(64),
      payload_len::unsigned-little-integer-size(64),
      alignment_bytes::unsigned-little-integer-size(64),
      reserved::binary-size(32)
    >>
  end

  defp valid_min_struct do
    %ArrowBlackboard{
      magic: "AOSL",
      flags: 1,
      offset_bytes: 0,
      payload_len: 1,
      alignment_bytes: 64,
      reserved: <<0::256>>
    }
  end

  defp valid_4k_struct do
    %ArrowBlackboard{
      magic: "AOSL",
      flags: 1,
      offset_bytes: 4096,
      payload_len: 4096,
      alignment_bytes: 64,
      reserved: <<0::256>>
    }
  end

  describe "canonical constants and companion frame sizes" do
    test "exposes canonical 64-byte AOSL constants and 0xEB10 refusal code" do
      assert ArrowBlackboard.header_bytes() == 64
      assert ArrowBlackboard.magic() == <<0x41, 0x4F, 0x53, 0x4C>>
      assert ArrowBlackboard.flag_arrow_slab() == 1
      assert ArrowBlackboard.alignment_bytes() == 64
      assert ArrowBlackboard.refusal_code() == 0xEB10
      assert ArrowBlackboard.refusal_code() == 60_176

      assert ArrowBlackboard.companion_frame_sizes() == %{
               aoq1_v4_header_bytes: 192,
               pccf_v2_bytes: 768,
               aod2_footer_bytes: 4800
             }
    end
  end

  describe "valid_min and valid_4k admission and wire encoding" do
    test "valid_min (offset 0, payload_len 1) builds, encodes to exact 64 LE bytes, and decodes" do
      valid_min = valid_min_struct()
      assert {:ok, ^valid_min} = ArrowBlackboard.new(0, 1)
      assert {:ok, ^valid_min} = ArrowBlackboard.validate(valid_min)
      assert {:ok, wire} = ArrowBlackboard.encode(valid_min)
      assert byte_size(wire) == 64

      assert wire ==
               <<
                 0x41,
                 0x4F,
                 0x53,
                 0x4C,
                 1,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 1,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 64,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0
               >> <> <<0::256>>

      assert {:ok, ^valid_min} = ArrowBlackboard.decode(wire)
      assert {:ok, ^valid_min} = ArrowBlackboard.validate(wire)
    end

    test "valid_4k (offset 4096, payload_len 4096) builds, encodes to exact 64 LE bytes, and decodes" do
      valid_4k = valid_4k_struct()
      assert {:ok, ^valid_4k} = ArrowBlackboard.new(4096, 4096)
      assert {:ok, ^valid_4k} = ArrowBlackboard.validate(valid_4k)
      assert {:ok, wire} = ArrowBlackboard.encode(valid_4k)
      assert byte_size(wire) == 64

      assert wire ==
               <<
                 0x41,
                 0x4F,
                 0x53,
                 0x4C,
                 1,
                 0,
                 0,
                 0,
                 0x00,
                 0x10,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0x00,
                 0x10,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 64,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0,
                 0
               >> <> <<0::256>>

      assert {:ok, ^valid_4k} = ArrowBlackboard.decode(wire)
      assert {:ok, ^valid_4k} = ArrowBlackboard.validate(wire)
    end
  end

  describe "round-trip encode/decode" do
    test "round-trips valid_min, valid_4k, and boundary non-overflowing headers identically" do
      cases = [
        {0, 1},
        {64, 192},
        {4096, 4096},
        {0, @u64_max},
        {@u64_max - 63, 63}
      ]

      for {offset_bytes, payload_len} <- cases do
        assert {:ok, hdr} = ArrowBlackboard.new(offset_bytes, payload_len)
        assert {:ok, wire} = ArrowBlackboard.encode(hdr)
        assert byte_size(wire) == 64
        assert {:ok, decoded} = ArrowBlackboard.decode(wire)
        assert decoded == hdr
        assert {:ok, ^wire} = ArrowBlackboard.encode(decoded)
      end
    end

    test "accepts full 6-key canonical plain maps and round-trips through encode/decode" do
      map = %{
        magic: "AOSL",
        flags: 1,
        offset_bytes: 4096,
        payload_len: 4096,
        alignment_bytes: 64,
        reserved: <<0::256>>
      }

      assert {:ok, valid_4k_struct()} == ArrowBlackboard.validate(map)
      assert {:ok, wire} = ArrowBlackboard.encode(map)
      assert {:ok, decoded} = ArrowBlackboard.decode(wire)
      assert decoded == valid_4k_struct()
    end

    test "refuses plain maps missing any canonical key or containing unknown/string keys with 0xEB10" do
      canonical_map = Map.from_struct(valid_4k_struct())

      missing_key_maps =
        for key <- [:magic, :flags, :alignment_bytes, :offset_bytes, :payload_len, :reserved] do
          Map.delete(canonical_map, key)
        end

      unknown_key_maps = [
        Map.put(canonical_map, :extra, 1),
        Map.put(canonical_map, "extra", 1),
        canonical_map |> Map.delete(:reserved) |> Map.put(:extra, <<0::256>>)
      ]

      for bad_map <-
            [
              %{},
              %{payload_len: 1},
              %{offset_bytes: 0},
              %{offset_bytes: 4096, payload_len: 4096},
              %{"offset_bytes" => 4096, "payload_len" => 4096}
            ] ++ missing_key_maps ++ unknown_key_maps do
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_map)
        assert {:error, @refusal} = ArrowBlackboard.encode(bad_map)
      end

      default_struct = ArrowBlackboard.__struct__()
      assert default_struct.payload_len == 1
      assert {:ok, ^default_struct} = ArrowBlackboard.validate(default_struct)
    end
  end

  describe "0xEB10 negative cases" do
    test "1. bad magic refuses with 0xEB10" do
      for bad_magic <- ["NOPE", "AOS\x00", "aosl", "AOQ1"] do
        bad_struct = %{valid_min_struct() | magic: bad_magic}
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_struct)
        assert {:error, @refusal} = ArrowBlackboard.encode(bad_struct)

        bad_wire = raw_wire(magic: bad_magic)
        assert {:error, @refusal} = ArrowBlackboard.decode(bad_wire)
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_wire)
      end
    end

    test "2. flags 0 and flags 3 refuse with 0xEB10" do
      for bad_flags <- [0, 3, 2, 0x81] do
        bad_struct = %{valid_4k_struct() | flags: bad_flags}
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_struct)
        assert {:error, @refusal} = ArrowBlackboard.encode(bad_struct)

        bad_wire = raw_wire(flags: bad_flags, offset_bytes: 4096, payload_len: 4096)
        assert {:error, @refusal} = ArrowBlackboard.decode(bad_wire)
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_wire)
      end
    end

    test "3. unaligned offset refuses with 0xEB10" do
      for bad_offset <- [1, 32, 63, 65, 127, 4097] do
        assert {:error, @refusal} = ArrowBlackboard.new(bad_offset, 64)

        bad_struct = %{valid_min_struct() | offset_bytes: bad_offset}
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_struct)
        assert {:error, @refusal} = ArrowBlackboard.encode(bad_struct)

        bad_wire = raw_wire(offset_bytes: bad_offset, payload_len: 64)
        assert {:error, @refusal} = ArrowBlackboard.decode(bad_wire)
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_wire)
      end
    end

    test "4. bad alignment_bytes (!= 64) refuses with 0xEB10" do
      for bad_align <- [0, 1, 16, 32, 128, 4096] do
        bad_struct = %{valid_4k_struct() | alignment_bytes: bad_align}
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_struct)
        assert {:error, @refusal} = ArrowBlackboard.encode(bad_struct)

        bad_wire = raw_wire(alignment_bytes: bad_align, offset_bytes: 4096, payload_len: 4096)
        assert {:error, @refusal} = ArrowBlackboard.decode(bad_wire)
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_wire)
      end
    end

    test "5. zero payload_len refuses with 0xEB10" do
      assert {:error, @refusal} = ArrowBlackboard.new(0, 0)
      assert {:error, @refusal} = ArrowBlackboard.new(4096, 0)

      bad_struct = %{valid_4k_struct() | payload_len: 0}
      assert {:error, @refusal} = ArrowBlackboard.validate(bad_struct)
      assert {:error, @refusal} = ArrowBlackboard.encode(bad_struct)

      bad_wire = raw_wire(offset_bytes: 4096, payload_len: 0)
      assert {:error, @refusal} = ArrowBlackboard.decode(bad_wire)
      assert {:error, @refusal} = ArrowBlackboard.validate(bad_wire)
    end

    test "6. u64 offset_bytes + payload_len overflow refuses with 0xEB10" do
      overflow_cases = [
        {@u64_max - 63, 64},
        {@u64_max - 63, 128},
        {64, @u64_max},
        {@u64_max - 63, @u64_max}
      ]

      for {offset_bytes, payload_len} <- overflow_cases do
        assert {:error, @refusal} = ArrowBlackboard.new(offset_bytes, payload_len)

        bad_struct = %{valid_min_struct() | offset_bytes: offset_bytes, payload_len: payload_len}
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_struct)
        assert {:error, @refusal} = ArrowBlackboard.encode(bad_struct)

        bad_wire = raw_wire(offset_bytes: offset_bytes, payload_len: payload_len)
        assert {:error, @refusal} = ArrowBlackboard.decode(bad_wire)
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_wire)
      end
    end

    test "7. nonzero reserved bytes refuse with 0xEB10" do
      reserved_first_byte = <<1, 0::248>>
      reserved_last_byte = <<0::248, 1>>
      reserved_mid_byte = <<0::120, 0xFF, 0::128>>

      for bad_reserved <- [reserved_first_byte, reserved_last_byte, reserved_mid_byte] do
        bad_struct = %{valid_4k_struct() | reserved: bad_reserved}
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_struct)
        assert {:error, @refusal} = ArrowBlackboard.encode(bad_struct)

        bad_wire = raw_wire(reserved: bad_reserved, offset_bytes: 4096, payload_len: 4096)
        assert {:error, @refusal} = ArrowBlackboard.decode(bad_wire)
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_wire)
      end

      assert {:error, @refusal} =
               ArrowBlackboard.validate(%{valid_min_struct() | reserved: <<0::248>>})
    end

    test "8. wrong byte length refuses with 0xEB10" do
      {:ok, valid_wire} = ArrowBlackboard.encode(valid_4k_struct())

      short_63 = binary_part(valid_wire, 0, 63)
      long_65 = valid_wire <> <<0>>
      long_192 = valid_wire <> <<0::1024>>

      for bad_len_bin <- [<<>>, "AOSL", short_63, long_65, long_192] do
        assert {:error, @refusal} = ArrowBlackboard.decode(bad_len_bin)
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_len_bin)
      end

      for non_bin <- [nil, :invalid, 123, []] do
        assert {:error, @refusal} = ArrowBlackboard.decode(non_bin)
        assert {:error, @refusal} = ArrowBlackboard.validate(non_bin)
        assert {:error, @refusal} = ArrowBlackboard.encode(non_bin)
      end
    end

    test "9. negative/out-of-range u64 bounds refuse with 0xEB10" do
      assert {:error, @refusal} = ArrowBlackboard.new(-64, 64)
      assert {:error, @refusal} = ArrowBlackboard.new(0, -1)
      assert {:error, @refusal} = ArrowBlackboard.new(0, @u64_max + 1)

      for bad_struct <- [
            %{valid_min_struct() | offset_bytes: -64},
            %{valid_min_struct() | payload_len: -1},
            %{valid_min_struct() | payload_len: @u64_max + 1}
          ] do
        assert {:error, @refusal} = ArrowBlackboard.validate(bad_struct)
        assert {:error, @refusal} = ArrowBlackboard.encode(bad_struct)
      end
    end

    test "10. non-integer fields (0.0, \"0\", nil) refuse with 0xEB10" do
      for bad_val <- [0.0, "0", nil] do
        assert {:error, @refusal} = ArrowBlackboard.new(bad_val, 64)
        assert {:error, @refusal} = ArrowBlackboard.new(0, bad_val)

        for field <- [:flags, :alignment_bytes, :offset_bytes, :payload_len] do
          bad_struct = Map.put(valid_min_struct(), field, bad_val)
          assert {:error, @refusal} = ArrowBlackboard.validate(bad_struct)
          assert {:error, @refusal} = ArrowBlackboard.encode(bad_struct)
        end
      end
    end

    test "11. foreign struct %URI{} refuses with 0xEB10" do
      uri = %URI{}
      assert {:error, @refusal} = ArrowBlackboard.validate(uri)
      assert {:error, @refusal} = ArrowBlackboard.encode(uri)
      assert {:error, @refusal} = ArrowBlackboard.decode(uri)
    end
  end
end
