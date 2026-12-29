defmodule AshPPlan.ArrowEgressTest do
  use ExUnit.Case, async: true

  alias AshPPlan.ArrowEgress

  @triples_digest :crypto.hash(:sha512, "triples")

  test "encode_frame and verify_frame round-trip with full 64-byte SHA-512 digests" do
    payload = <<"col1", 1::little-64, 2::little-64>>
    assert {:ok, frame} = ArrowEgress.encode_frame(payload, @triples_digest, 3, 0x0005)
    assert byte_size(frame) == 192 + byte_size(payload) + 64

    assert {:ok, %{header: hdr, payload: ^payload}} = ArrowEgress.verify_frame(frame)
    assert hdr.schema_version == 2
    assert hdr.payload_offset == 192
    assert hdr.batch_count == 3
    assert hdr.flags == 0x0005
    assert byte_size(hdr.triples_digest) == 64
    assert byte_size(hdr.columnar_digest) == 64
    assert hdr.columnar_digest == :crypto.hash(:sha512, payload)
  end

  test "red witnesses: truncated 32-byte digest, tampered payload, and bad header fields fail closed" do
    truncated = binary_part(@triples_digest, 0, 32)
    assert {:error, :bad_triples_digest} = ArrowEgress.encode_frame("x", truncated, 1)

    {:ok, frame} = ArrowEgress.encode_frame("hello", @triples_digest, 1)

    # Tamper payload byte
    <<head::binary-size(192), _first::8, rest::binary>> = frame
    tampered = <<head::binary, 0xFF::8, rest::binary>>
    assert {:error, :columnar_digest_mismatch} = ArrowEgress.verify_frame(tampered)

    # Tamper trailing pad
    prefix_len = byte_size(frame) - 1
    <<prefix::binary-size(prefix_len), _last::8>> = frame
    assert {:error, :pad_not_zero} = ArrowEgress.verify_frame(<<prefix::binary, 1::8>>)

    # Bad magic
    <<"GLAWARRW", header_tail::binary>> = frame
    assert {:error, :bad_magic} = ArrowEgress.verify_frame(<<"BADMAGIC", header_tail::binary>>)
  end
end
