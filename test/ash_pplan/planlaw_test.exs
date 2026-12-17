defmodule AshPPlan.PlanlawTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Planlaw

  @ferroplan_wasm Path.expand("../../../ex4pm/priv/ferroplan/ferroplan_wasm.wasm", __DIR__)

  describe "Green Witnesses (real zero-import planlaw_wasm.wasm)" do
    test "verify_artifact/0 admits pinned zero-import planlaw_wasm.wasm with all 11 exports" do
      assert {:ok, meta} = Planlaw.verify_artifact()
      assert meta.sha256 == Planlaw.default_sha256()
      assert meta.byte_size == 704_799
      assert meta.import_count == 0
      assert Planlaw.required_exports() -- meta.exports == []
      assert Planlaw.available?()
    end

    test "abi_version/0 and execute(:planlaw_abi_version, <<>>) execute inside real Wasmex" do
      assert {:ok, abi_ver} = Planlaw.abi_version()
      assert is_integer(abi_ver) and abi_ver >= 1

      assert {:ok, result} = Planlaw.execute(:planlaw_abi_version, <<>>)
      assert result.engine == :planlaw
      assert result.standing == :alive
      assert result.value == %{abi_version: abi_ver}
      assert result.evidence.executed == true
      assert result.evidence.wasm_sha256 == "sha256:" <> Planlaw.default_sha256()
      assert result.evidence.import_count == 0
    end

    test "exec_slice/1 executes real planlaw_exec binary slice-v1 on zero-import WASM" do
      assert {:ok, out_bytes} = Planlaw.exec_slice(<<0, 1, 2, 3>>)
      assert is_binary(out_bytes)
      assert byte_size(out_bytes) > 0
    end
  end

  describe "Red Witnesses (fail-closed refusals)" do
    test "RW-1 (0xE882): refuses 1-nibble SHA-256 digest mismatch" do
      bad_sha = String.replace_prefix(Planlaw.default_sha256(), "2", "3")

      assert {:error, %{code: :"0xE882", reason: :digest_mismatch, expected: ^bad_sha}} =
               Planlaw.verify_artifact(planlaw_expected_sha256: bad_sha)

      assert {:error, %{code: :"0xE882", reason: :digest_mismatch}} =
               Planlaw.abi_version(planlaw_expected_sha256: bad_sha)
    end

    test "RW-2 (0xE501): refuses real WASI ferroplan_wasm.wasm due to non-zero host imports" do
      assert File.regular?(@ferroplan_wasm)
      ferroplan_bytes = File.read!(@ferroplan_wasm)
      ferroplan_sha = :crypto.hash(:sha256, ferroplan_bytes) |> Base.encode16(case: :lower)

      assert {:error, %{code: :"0xE501", reason: :forbidden_wasm_imports, import_count: count}} =
               Planlaw.verify_artifact(
                 planlaw_artifact: @ferroplan_wasm,
                 planlaw_expected_sha256: ferroplan_sha
               )

      assert count > 0
    end

    test "RW-3 (0xE501): refuses minimal zero-import WASM binary missing required exports" do
      minimal_wasm = <<0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00>>
      minimal_sha = :crypto.hash(:sha256, minimal_wasm) |> Base.encode16(case: :lower)

      tmp_path =
        Path.join(
          System.tmp_dir!(),
          "ash_pplan_rw3_minimal_#{System.unique_integer([:positive])}.wasm"
        )

      File.write!(tmp_path, minimal_wasm)
      on_exit(fn -> File.rm(tmp_path) end)

      assert {:error, %{code: :"0xE501", reason: :missing_required_exports, missing: missing}} =
               Planlaw.verify_artifact(
                 planlaw_artifact: tmp_path,
                 planlaw_expected_sha256: minimal_sha
               )

      assert Enum.sort(missing) == Enum.sort(Planlaw.required_exports())
    end

    test "RW-4 (0xE605): refuses execution cleanly when Ex4pm.Engine.Planlaw is unavailable" do
      refute Planlaw.available?(available?: false)

      assert {:error,
              %{code: :"0xE605", reason: :unsupported, detail: :ex4pm_planlaw_not_available}} =
               Planlaw.abi_version(available?: false)

      assert {:error,
              %{code: :"0xE605", reason: :unsupported, detail: :ex4pm_planlaw_not_available}} =
               Planlaw.exec_slice(<<0, 1, 2, 3>>, available?: false)

      assert {:error,
              %{code: :"0xE605", reason: :unsupported, detail: :ex4pm_planlaw_not_available}} =
               Planlaw.execute(:planlaw_abi_version, <<>>, available?: false)
    end
  end
end
