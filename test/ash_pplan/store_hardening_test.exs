defmodule AshPplan.StoreHardeningTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Wal
  alias Mix.Tasks.AshPplan.Gen.Workflow

  setup do
    dir = Path.join(System.tmp_dir!(), "store_hardening_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  describe "WAL size cap" do
    test "admits under cap and refuses over cap with a typed error", %{dir: dir} do
      ok_path = Path.join(dir, "ok.wal")
      assert {:ok, wal} = Wal.open(ok_path)
      Wal.close(wal)

      big_path = Path.join(dir, "big.wal")
      File.write!(big_path, :binary.copy(<<0>>, 64))
      prev = Application.fetch_env(:ash_pplan, :max_wal_bytes)
      Application.put_env(:ash_pplan, :max_wal_bytes, 16)

      on_exit(fn ->
        case prev do
          {:ok, v} -> Application.put_env(:ash_pplan, :max_wal_bytes, v)
          :error -> Application.delete_env(:ash_pplan, :max_wal_bytes)
        end
      end)

      assert {:error, {:wal_too_large, 64, 16}} = Wal.open(big_path)
    end
  end

  test "WAL truncate_tail drops torn tail via temp+rename, leaving no temp file", %{dir: dir} do
    path = Path.join(dir, "torn.wal")
    {:ok, wal} = Wal.open(path)
    Wal.close(wal)
    good = File.read!(path)

    File.write!(path, good <> <<1, 2, 3>>)
    assert {:ok, wal} = Wal.open(path)
    Wal.close(wal)

    assert File.read!(path) == good
    refute File.exists?(path <> ".truncate.tmp")
  end

  test "gen.workflow provider_atom! accepts valid names and refuses invalid ones" do
    assert Workflow.provider_atom!("file_store") == :file_store

    for bad <- ["", "Bad", "a-b", "1x", "a b", String.duplicate("a", 65)] do
      assert_raise Mix.Error, ~r/invalid provider name/, fn -> Workflow.provider_atom!(bad) end
    end
  end
end
