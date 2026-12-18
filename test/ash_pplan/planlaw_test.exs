defmodule AshPPlan.PlanlawTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Planlaw
  alias AshPPlan.Planlaw.Adapter
  alias AshPPlan.Planlaw.Codec
  alias AshPPlan.POWL
  alias AshPPlan.POWL.Verifiers.VerifySeparability

  describe "Green Witnesses (real zero-import zero-alloc planlaw_wasm.wasm)" do
    test "verify_artifact/0 and verify_ni_artifact/0 admit 179,864 B wafer with SHA-512 NI pin and 11 exports" do
      assert Planlaw.default_wasm_bytes() == 179_864
      assert Planlaw.max_wasm_bytes() == 524_288

      assert {:ok, meta} = Planlaw.verify_artifact()
      assert meta.ni_sha512 == Planlaw.default_ni_sha512()
      assert meta.byte_size == 179_864
      assert meta.byte_size <= Planlaw.max_wasm_bytes()
      assert meta.import_count == 0
      assert Planlaw.required_exports() -- meta.exports == []
      refute Map.has_key?(meta, :bytes)
      assert Planlaw.available?()

      assert {:ok, ni_meta} = Planlaw.verify_ni_artifact()
      assert ni_meta.ni_sha512 == Planlaw.default_ni_sha512()
      assert byte_size(ni_meta.bytes) == 179_864
    end

    test "abi_version/0 and execute(:planlaw_abi_version, <<>>) execute inside real Wasmex" do
      assert {:ok, abi_ver} = Planlaw.abi_version()
      assert is_integer(abi_ver) and abi_ver >= 1

      assert {:ok, result} = Planlaw.execute(:planlaw_abi_version, <<>>)
      assert result.engine == :planlaw
      assert result.standing == :alive
      assert result.value == %{abi_version: abi_ver}
      assert result.evidence.executed == true
      assert result.evidence.wasm_ni_sha512 == Planlaw.default_ni_sha512()
      assert result.evidence.import_count == 0
    end

    test "exec_slice/2 and exec_slice/3 execute real planlaw_exec binary slice-v1 on zero-import WASM" do
      sese_root = POWL.sequence("seq", [POWL.activity("a"), POWL.tau("t1"), POWL.activity("b")])
      {:ok, sese_payload} = VerifySeparability.encode_powl_sese_payload(sese_root, %{"a" => true})

      slice_frame = Codec.encode_request(0x0316, sese_payload)

      assert {:ok, out_bytes} = Planlaw.exec_slice(slice_frame)
      assert is_binary(out_bytes)
      assert byte_size(out_bytes) > 0

      assert {:ok, ^out_bytes} = Planlaw.exec_slice(0x0316, sese_payload, [])
    end

    test "Supervisor precompiles shared Wasmex.Module, disables hot-path recycle, and exposes memory_pages/1" do
      sup_name = :"PlanlawUnitSup_#{System.unique_integer([:positive])}"
      pool_name = :"PlanlawUnitPool_#{System.unique_integer([:positive])}"

      {:ok, sup} =
        AshPPlan.Planlaw.Supervisor.start_link(
          name: sup_name,
          pool_name: pool_name,
          pool_size: 2,
          max_calls: 4
        )

      Process.unlink(sup)

      on_exit(fn ->
        try do
          if Process.alive?(sup), do: Supervisor.stop(sup, :normal, 5_000)
        catch
          :exit, _ -> :ok
        end
      end)

      assert {:ok, stats_before} = Adapter.Wasmex.pool_stats(pool_name)
      assert stats_before.pool_size == 2
      assert stats_before.active_workers == 2
      assert stats_before.hot_path_worker_recycle == false
      assert stats_before.precompile_shared_wasm_module == true
      assert Enum.all?(stats_before.workers, &(&1.shared_module? == true))

      assert {:ok, pages_before} = Adapter.Wasmex.memory_pages(pool_name)
      assert pages_before == 2 * 169

      sese_root = POWL.sequence("seq", [POWL.activity("a"), POWL.tau("t1"), POWL.activity("b")])
      {:ok, sese_payload} = VerifySeparability.encode_powl_sese_payload(sese_root, %{"a" => true})

      for _ <- 1..20 do
        assert {:ok, resp} =
                 AshPPlan.Planlaw.Engine.call_slice(0x0316, sese_payload, pool: pool_name)

        assert byte_size(resp) > 0
      end

      assert {:ok, pages_after} = Adapter.Wasmex.memory_pages(pool_name)
      assert pages_after - pages_before == 0

      assert {:ok, stats_after} = Adapter.Wasmex.pool_stats(pool_name)
      assert stats_after.total_calls == 20
      assert stats_after.total_recycles == 0
    end
  end

  describe "Red Witnesses (fail-closed SHA-512 refusals)" do
    test "RW-1 (0xE882): refuses 1-char ni:///sha-512; digest mismatch and malformed URI" do
      valid_ni = Planlaw.default_ni_sha512()
      <<"ni:///sha-512;", first::binary-size(1), rest::binary>> = valid_ni
      flipped = if first == "A", do: "B", else: "A"
      bad_ni = "ni:///sha-512;" <> flipped <> rest

      assert {:error, %{code: :"0xE882", reason: :digest_mismatch, expected: ^bad_ni}} =
               Planlaw.verify_artifact(expected_ni_sha512: bad_ni)

      assert {:error, %{code: :"0xE882", reason: :digest_mismatch}} =
               Planlaw.abi_version(expected_ni_sha512: bad_ni)

      assert {:error, %{code: :"0xE882", reason: :invalid_ni_sha512}} =
               Planlaw.verify_artifact(expected_ni_sha512: "ni:///sha-512;too_short")
    end

    test "RW-2 (0xE501): refuses WASM binary with non-zero Section 2 imports" do
      # Minimal valid WASM header + Section 2 (Import section) with 1 import entry.
      # Payload: count=1, module="m", name="f", kind=0x00 (func), type_idx=0
      import_payload = <<1, 1, "m", 1, "f", 0x00, 0>>

      wasm_with_import =
        <<0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00, 2, byte_size(import_payload)>> <>
          import_payload

      ni = Planlaw.compute_ni_sha512(wasm_with_import)

      tmp_path =
        Path.join(
          System.tmp_dir!(),
          "ash_pplan_rw2_import_#{System.unique_integer([:positive])}.wasm"
        )

      File.write!(tmp_path, wasm_with_import)
      on_exit(fn -> File.rm(tmp_path) end)

      assert {:error, %{code: :"0xE501", reason: :forbidden_wasm_imports, import_count: 1}} =
               Planlaw.verify_artifact(wasm_path: tmp_path, expected_ni_sha512: ni)
    end

    test "RW-3 (0xE501): refuses minimal zero-import WASM binary missing required exports" do
      minimal_wasm = <<0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00>>
      minimal_ni = Planlaw.compute_ni_sha512(minimal_wasm)

      tmp_path =
        Path.join(
          System.tmp_dir!(),
          "ash_pplan_rw3_minimal_#{System.unique_integer([:positive])}.wasm"
        )

      File.write!(tmp_path, minimal_wasm)
      on_exit(fn -> File.rm(tmp_path) end)

      assert {:error, %{code: :"0xE501", reason: :missing_required_exports, missing: missing}} =
               Planlaw.verify_artifact(
                 wasm_path: tmp_path,
                 expected_ni_sha512: minimal_ni
               )

      assert Enum.sort(missing) == Enum.sort(Planlaw.required_exports())
    end

    test "RW-4 (0xE605): refuses execution cleanly when Planlaw engine is unavailable" do
      refute Planlaw.available?(available?: false)

      assert {:error,
              %{code: :"0xE605", reason: :unsupported, detail: :planlaw_engine_not_available}} =
               Planlaw.abi_version(available?: false)

      assert {:error,
              %{code: :"0xE605", reason: :unsupported, detail: :planlaw_engine_not_available}} =
               Planlaw.exec_slice(<<0, 1, 2, 3>>, available?: false)

      assert {:error,
              %{code: :"0xE605", reason: :unsupported, detail: :planlaw_engine_not_available}} =
               Planlaw.execute(:planlaw_abi_version, <<>>, available?: false)
    end
  end
end
