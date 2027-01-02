defmodule AshPPlan.Chronon.RemoteComputeTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Chronon.RemoteCompute

  @valid_sha512 "sha512:" <> String.duplicate("a", 128)
  @valid_head "0123456789abcdef0123456789abcdef01234567"

  defp valid_receipt_toml(extra_lines \\ []) do
    base = [
      "[receipt_meta]",
      ~s{receipt_id = "rc-remote-compute-1"},
      ~s{schema = "sjira-remote-compute-receipt/v26.12.31"},
      ~s{calver = "v26.12.31"},
      ~s{timestamp_utc = "2026-12-31T00:00:00Z"},
      ~s{target_repo = "/Users/sac/ash_pplan"},
      ~s{baseline_head = "#{@valid_head}"},
      ~s{status = "PARTIAL_ALIVE"},
      ~s{seal_type = "SHA-512-CHAIN-PHASE0"},
      ~s{crypto_mode = "SHA-512-CHAIN-PHASE0"},
      ~s{extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"},
      "ga_eligible = false",
      "pushed = false",
      "dcat = false",
      ~s{verifier_script = "bin/sjira-remote-compute-loop"},
      "pos_passed = true",
      "rw_passed = true",
      ~s{anti_cheat_scan = "Overall: PASS Findings: 0 (0 blocking)"},
      ~s{storage_durability_note = "0xE308 DARWIN_APFS_FSYNC_ONLY (F_FULLFSYNC absent on APFS; non-GA)"},
      ~s{artifact_sha512 = "#{@valid_sha512}"}
    ]

    Enum.join(base ++ extra_lines, "\n") <> "\n"
  end

  defp assert_refusal({:error, reason}, expected_code) do
    code =
      cond do
        is_atom(reason) -> reason
        is_tuple(reason) -> elem(reason, 0)
        is_map(reason) -> Map.get(reason, :code)
        true -> reason
      end

    assert to_string(code) == expected_code,
           "expected refusal #{expected_code}, got: #{inspect({:error, reason})}"
  end

  defp assert_refusal(other, expected_code) do
    flunk("expected {:error, #{expected_code} ...}, got: #{inspect(other)}")
  end

  describe "positive RemoteCompute planning, routing, receipt verification, and dual-witness saga" do
    test "build_prompt/1 and parse_and_verify_receipt/2 validate pure-TOML [receipt_meta]" do
      prompt =
        RemoteCompute.build_prompt(%{
          repo: "/Users/sac/ash_pplan",
          command: "env -i HOME=/Users/sac /opt/homebrew/bin/python3.13 -V"
        })

      assert is_binary(prompt)
      assert prompt =~ "[receipt_meta]"
      refute prompt =~ "[projection_seal]"

      fenced = "```toml\n" <> valid_receipt_toml() <> "```\n"
      assert {:ok, parsed} = RemoteCompute.parse_and_verify_receipt(fenced, [])
      assert parsed.receipt_meta["ga_eligible"] == false
      assert parsed.receipt_meta["status"] == "PARTIAL_ALIVE"
      assert parsed.receipt_meta["artifact_sha512"] == @valid_sha512
    end

    test "plan_loop/1 validates stages 1..5 with honest PARTIAL_ALIVE standing" do
      assert {:ok, plan} = RemoteCompute.plan_loop(%{epoch: 1, kappa: 1})
      assert plan.stages == [1, 2, 3, 4, 5]
      assert plan.ga_eligible == false
      assert plan.standing == "PARTIAL_ALIVE"
    end

    test "route_compute_plan/1 enforces gamma_ep=0 and bounded tau_ms and routes to zcode-remote-agent.ts" do
      assert {:ok, routed} =
               RemoteCompute.route_compute_plan(%{
                 gamma_ep: 0,
                 tau_ms: 30_000,
                 utilization: 0.5,
                 prompt: "verify env -i gate"
               })

      assert Map.get(routed, :gamma_ep, 0) == 0
      assert inspect(routed) =~ "zcode-remote-agent.ts"
      refute inspect(routed) =~ "pty_runner"
    end

    test "route_compute_plan/1 admits 15-min burn-in (tau_ms: 900_000) by default" do
      assert {:ok, routed} =
               RemoteCompute.route_compute_plan(%{
                 gamma_ep: 0,
                 tau_ms: 900_000,
                 utilization: 0.5,
                 prompt: "verify 15-min burn-in"
               })

      assert routed.tau_ms == 900_000
      assert routed.max_tau_ms == 900_000
    end

    test "run_dual_witness_saga/1 executes local + remote Reactor legs with compensators cleanly" do
      assert {:ok, saga_res} =
               RemoteCompute.run_dual_witness_saga(%{
                 gamma_ep: 0,
                 tau_ms: 30_000,
                 local_leg: %{
                   run: fn _ -> {:ok, %{witness: :local_ok}} end,
                   compensate: fn _, _ -> :ok end
                 },
                 remote_leg: %{
                   run: fn _ -> {:ok, %{witness: :remote_ok}} end,
                   compensate: fn _, _ -> :ok end
                 }
               })

      assert saga_res.status == :admitted
    end
  end

  describe "red witnesses (exact refusal codes)" do
    test "0xE550: gamma_ep != 0, explore: true, or req_gamma > 0 refused" do
      for bad_opts <- [
            %{gamma_ep: 1, tau_ms: 30_000},
            %{gamma_ep: 0, explore: true, tau_ms: 30_000},
            %{gamma_ep: 0, req_gamma: 1, tau_ms: 30_000}
          ] do
        assert_refusal(RemoteCompute.route_compute_plan(bad_opts), "0xE550")
      end
    end

    test "0xE409: source_graph quarantine refused in route_compute_plan/1 and run_dual_witness_saga/1" do
      for quarantine <- [:g_quarantine, "G_QUARANTINE", "g_quarantine"] do
        assert_refusal(
          RemoteCompute.route_compute_plan(%{
            gamma_ep: 0,
            tau_ms: 30_000,
            source_graph: quarantine
          }),
          "0xE409"
        )
      end

      assert_refusal(
        RemoteCompute.run_dual_witness_saga(%{
          gamma_ep: 0,
          tau_ms: 30_000,
          source_graph: :g_quarantine,
          local_leg: %{run: fn _ -> {:ok, :ok} end, compensate: fn _, _ -> :ok end},
          remote_leg: %{run: fn _ -> {:ok, :ok} end, compensate: fn _, _ -> :ok end}
        }),
        "0xE409"
      )
    end

    test "0xE302: :os.cmd forbidden and missing compensator / failed saga leg compensates cleanly" do
      for bad_plan <- [
            %{gamma_ep: 0, tau_ms: 30_000, command: ":os.cmd('echo bad')"},
            %{gamma_ep: 0, tau_ms: 30_000, executor: :os_cmd}
          ] do
        assert_refusal(RemoteCompute.route_compute_plan(bad_plan), "0xE302")
      end

      assert {:error, {:"0xE845", details}} =
               RemoteCompute.run_dual_witness_saga(%{
                 gamma_ep: 0,
                 tau_ms: 30_000,
                 local_leg: %{
                   run: fn _ -> {:ok, :local_ok} end,
                   compensate: fn _, _ -> :ok end
                 },
                 remote_leg: %{
                   run: fn _ -> {:error, :remote_leg_failed} end,
                   compensate: fn _, _ -> :ok end
                 }
               })

      assert details.compensations != []

      assert_refusal(
        RemoteCompute.run_dual_witness_saga(%{
          gamma_ep: 0,
          tau_ms: 30_000,
          local_leg: %{run: fn _ -> {:ok, :ok} end},
          remote_leg: %{run: fn _ -> {:ok, :ok} end, compensate: fn _, _ -> :ok end}
        }),
        "0xE302"
      )
    end

    test "0xE210: unbounded tau (:infinity, nil, <= 0) or utilization > 0.80 refused" do
      for bad_tau <- [
            %{gamma_ep: 0, tau_ms: :infinity},
            %{gamma_ep: 0, tau_ms: nil},
            %{gamma_ep: 0, tau_ms: 0},
            %{gamma_ep: 0, tau_ms: -5},
            %{gamma_ep: 0, tau: :infinity},
            %{gamma_ep: 0, tau_ms: 30_000, utilization: 0.85}
          ] do
        assert_refusal(RemoteCompute.route_compute_plan(bad_tau), "0xE210")
      end
    end

    test "0xE845: --print / -p refused pre-spawn" do
      for flag <- ["-p", "--print"] do
        assert_refusal(RemoteCompute.plan_loop(extra_args: [flag]), "0xE845")
        assert_refusal(
          RemoteCompute.route_compute_plan(%{gamma_ep: 0, tau_ms: 30_000, extra_args: [flag]}),
          "0xE845"
        )
      end
    end

    test "0xE811, 0xE820, 0xE620, 0xE101: receipt verification red witnesses" do
      tampered = valid_receipt_toml(["", "[projection_seal]", ~s{sealed_by = "forger"}])
      assert_refusal(RemoteCompute.parse_and_verify_receipt(tampered, []), "0xE811")

      truncated = "sha512:" <> String.duplicate("a", 64)
      bad_sha = String.replace(valid_receipt_toml(), @valid_sha512, truncated)
      assert_refusal(RemoteCompute.parse_and_verify_receipt(bad_sha, []), "0xE820")

      ga_true = String.replace(valid_receipt_toml(), "ga_eligible = false", "ga_eligible = true")
      assert_refusal(RemoteCompute.parse_and_verify_receipt(ga_true, []), "0xE620")

      pos_false = String.replace(valid_receipt_toml(), "pos_passed = true", "pos_passed = false")
      assert_refusal(RemoteCompute.parse_and_verify_receipt(pos_false, []), "0xE620")

      bad_acs =
        String.replace(
          valid_receipt_toml(),
          "Overall: PASS Findings: 0 (0 blocking)",
          "Overall: FAIL Findings: 1 (1 blocking)"
        )

      assert_refusal(RemoteCompute.parse_and_verify_receipt(bad_acs, []), "0xE620")

      subtable_status = valid_receipt_toml(["", "[gates.gate1]", ~s{status = "PASS"}])
      assert_refusal(RemoteCompute.parse_and_verify_receipt(subtable_status, []), "0xE101")
    end

    test "0xE10C / 0xE201: internal 0xE546 / 0xE547 mapped cleanly in plan_loop/1" do
      assert_refusal(RemoteCompute.plan_loop(%{epoch: 0, kappa: 1}), "0xE10C")

      assert_refusal(
        RemoteCompute.plan_loop(transitions: [{1, 4, 1, 1, 1}], epoch: 1, kappa: 1),
        "0xE201"
      )
    end
  end
end
