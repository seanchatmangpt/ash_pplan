defmodule AshPPlan.L11WalDurabilityTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Wal

  setup do
    dir = Path.join(System.tmp_dir!(), "l11_wal_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, path: Path.join(dir, "wal.log")}
  end

  defp seed(path, ids) do
    {:ok, wal} = Wal.open(path)
    Enum.each(ids, fn id -> {:ok, _} = Wal.start_run(wal, %{id: id}) end)
    Wal.close(wal)
  end

  defp frame_offsets(bin, off \\ 0, acc \\ [])
  defp frame_offsets(<<>>, _off, acc), do: Enum.reverse(acc)

  defp frame_offsets(<<len::32, _crc::32, _p::binary-size(len), rest::binary>>, off, acc),
    do: frame_offsets(rest, off + 8 + len, [{off, len} | acc])

  defp flip_payload_byte(path, off) do
    bin = File.read!(path)
    <<pre::binary-size(^off + 8), b, post::binary>> = bin
    File.write!(path, <<pre::binary, Bitwise.bxor(b, 0xFF), post::binary>>)
  end

  test "acked frames are on disk after the ack (datasync path completes, file readable)", %{
    path: path
  } do
    {:ok, wal} = Wal.open(path)
    {:ok, _} = Wal.start_run(wal, %{id: "r1"})
    assert byte_size(File.read!(path)) > 8
    Wal.close(wal)
    {:ok, wal2} = Wal.open(path)
    assert Wal.get_run(wal2, "r1")
    Wal.close(wal2)
  end

  test "torn tail CRC failure truncates only the tail and keeps earlier frames", %{path: path} do
    seed(path, ["r1", "r2", "r3"])
    offs = path |> File.read!() |> frame_offsets()
    {last_off, _} = List.last(offs)
    flip_payload_byte(path, last_off)

    {:ok, wal} = Wal.open(path)
    assert Wal.get_run(wal, "r1")
    assert Wal.get_run(wal, "r2")
    assert Wal.get_run(wal, "r3") == nil
    Wal.close(wal)
    assert byte_size(File.read!(path)) == last_off
  end

  test "mid-stream CRC failure with intact later frames is a typed error, nothing dropped", %{
    path: path
  } do
    seed(path, ["r1", "r2", "r3"])
    before = File.read!(path)
    [_, {second_off, _}, _] = frame_offsets(before)
    flip_payload_byte(path, second_off)
    corrupted = File.read!(path)

    assert {:error, {:wal_integrity, {:crc_mismatch, ^second_off}}} = Wal.open(path)
    assert File.read!(path) == corrupted
  end

  test "length-field flip in a mid-stream frame is :bad_length, file untouched", %{path: path} do
    seed(path, ["r1", "r2", "r3"])
    [_, {second_off, _}, _] = path |> File.read!() |> frame_offsets()
    bin = File.read!(path)
    <<pre::binary-size(^second_off), _len::32, post::binary>> = bin
    File.write!(path, <<pre::binary, 0x7FFFFFF0::32, post::binary>>)
    corrupted = File.read!(path)

    assert {:error, {:wal_integrity, {:bad_length, ^second_off}}} = Wal.open(path)
    assert File.read!(path) == corrupted
  end

  test "genuine torn tail (partial final frame) is truncated and earlier frames kept", %{
    path: path
  } do
    seed(path, ["r1", "r2"])
    bin = File.read!(path)
    [_, {second_off, _}] = frame_offsets(bin)
    File.write!(path, binary_part(bin, 0, byte_size(bin) - 3))

    {:ok, wal} = Wal.open(path)
    assert Wal.get_run(wal, "r1")
    assert Wal.get_run(wal, "r2") == nil
    Wal.close(wal)
    assert byte_size(File.read!(path)) == second_off
  end
end
