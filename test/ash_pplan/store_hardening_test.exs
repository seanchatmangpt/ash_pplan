defmodule AshPplan.StoreHardeningTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Wal, as: Wal
  alias Mix.Tasks.AshPplan.Gen.Workflow

  setup do
    dir = Path.join(System.tmp_dir!(), "store_hardening_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  describe "WAL size cap" do
    test "control: file under the cap opens", %{dir: dir} do
      path = Path.join(dir, "ok.wal")
      assert {:ok, wal} = Wal.open(path)
      Wal.close(wal)
    end

    test "file over the cap is refused with a typed error", %{dir: dir} do
      path = Path.join(dir, "big.wal")
      File.write!(path, :binary.copy(<<0>>, 64))
      Application.put_env(:ash_pplan, :max_wal_bytes, 16)
      on_exit(fn -> Application.delete_env(:ash_pplan, :max_wal_bytes) end)

      assert {:error, {:wal_too_large, 64, 16}} = Wal.open(path)
    end
  end

  describe "WAL truncate_tail" do
    test "torn tail is dropped via temp+rename, no temp left", %{dir: dir} do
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
  end

  describe "gen.workflow provider parsing" do
    test "control: valid names become atoms" do
      assert Workflow.provider_atom!("file_store") == :file_store
    end

    test "invalid names raise a typed Mix error" do
      for bad <- ["", "Bad", "a-b", "1x", "a b", String.duplicate("a", 65)] do
        assert_raise Mix.Error, ~r/invalid provider name/, fn -> Workflow.provider_atom!(bad) end
      end
    end
  end
end
