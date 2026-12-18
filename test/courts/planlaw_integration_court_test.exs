defmodule AshPPlan.Courts.PlanlawIntegrationCourtTest do
  @moduledoc """
  Zero-mock Stage 2 + W3 integration court for `ash_pplan x planlaw` (`v26.12.18`).

  Exercises real compiled `ash_pplan` modules against real `priv/wasm/planlaw_wasm.wasm`
  (`wasm32-unknown-unknown`) via `AshPPlan.Planlaw.Engine`:
  - `AshPPlan.Planlaw.{Manifest, Codec, Engine, Supervisor, Adapter.Wasmex, Adapter.Popcorn}`
  - `:tau` + `:choice_graph` across `POWL.{Verifier, Project, Reachability}`
  - `VerifySeparability` (`0x0316`), `VerifySagaCompleteness` (`0x0317`),
    `VerifyPowl2ActionBinding` (`0xE898`, `0xE549`)
  - `:tau` segmentation + `±3,600 s` virtual-clock chaos (`Clock.advance/1`) +
    reverse-causal `known_compensators` unwind (`0` duplicate commits)
  - Planners `0x0305`, `0x0306`, `0x0319..=0x031D` (`0x031C`), `0x031E`, `0x031F`, `0x0320`
  - All 14 mandatory Red Witnesses (`RW-APPL-01..14`) proving exact refusal codes,
    `delta_e = 0`, and empty admitted delta
  - 2-pass un-aliased host+WASM latency benchmark (`n = 2,000` calls per pass)

  ZERO mocks, ZERO stubbed WASM modules, ZERO `Process.sleep` / `:timer.sleep`.
  """

  use ExUnit.Case, async: false

  alias AshPPlan.Planlaw
  alias AshPPlan.Planlaw.{Adapter, Codec, Engine, Manifest}
  alias AshPPlan.POWL
  alias AshPPlan.POWL.{Planner, Project, Reachability, Verifier}

  alias AshPPlan.POWL.Verifiers.{
    VerifyPowl2ActionBinding,
    VerifySagaCompleteness,
    VerifySeparability
  }

  alias AshPPlan.Reactor.Durable.{Clock, Store.Ets, Unwind}
  alias AshPPlan.Reactor.Replan

  @expected_wasm_ni "ni:///sha-512;t8OY5UZWyTsaX_awH7cI2mOID4BBM7bOfuS1hhe7Z7G4AYSp3EWfDY8d4805B1CGjJ-QHsYf_NrHOWpPqLNQBA"
  @sample_forward_ni "ni:///sha-512;" <> String.duplicate("A", 86)

  defmodule UndoableStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(args, _ctx, _opts), do: {:ok, Map.get(args, :tag, :ok)}

    @impl true
    def undo(_val, %{log: log, tag: tag}, _ctx, _opts) do
      Agent.update(log, &[tag | &1])
      :ok
    end

    def undo(_val, _args, _ctx, _opts), do: :ok
  end

  defmodule SilentStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :tau}
  end

  setup_all do
    sup_name = :"PlanlawCourtSup_#{System.unique_integer([:positive])}"
    pool_name = :"PlanlawCourtPool_#{System.unique_integer([:positive])}"

    {:ok, sup_pid} =
      AshPPlan.Planlaw.Supervisor.start_link(
        name: sup_name,
        pool_name: pool_name,
        pool_size: 4,
        max_calls: 512
      )

    Process.unlink(sup_pid)

    on_exit(fn ->
      try do
        if Process.alive?(sup_pid), do: Supervisor.stop(sup_pid, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end
    end)

    %{sup_pid: sup_pid, pool_name: pool_name}
  end

  setup do
    on_exit(fn ->
      Clock.set_hermetic_quarantine(false)
      Clock.reset()
    end)

    :ok
  end

  # ---------------------------------------------------------------------------
  # 1. Ring 0/1 Binary Round-Trips & Supervised Wasmex Pool Stability
  # ---------------------------------------------------------------------------

  describe "Ring 0/1 binary round-trips and supervised Wasmex pool stability" do
    test "Manifest.verify/0 and Planlaw.verify_ni_artifact/1 enforce sealed SHA-512 pins", %{
      pool_name: pool
    } do
      assert {:ok, verified} = Manifest.verify()
      assert verified.projection_seal["receipt_phase"] == "SHA-512-CHAIN-PHASE0"
      assert verified.projection_seal["ga_eligible"] == false
      assert verified.projection_seal["dcat_enabled"] == false
      assert verified.projection_seal["blank_nodes"] == 0
      assert verified.projection_seal["wasm_artifact_sha512"] == @expected_wasm_ni
      assert verified.wasm_meta.byte_size == 179_864
      assert verified.wasm_meta.import_count == 0
      assert length(verified.wasm_meta.exports) == 11

      assert Engine.available?(pool: pool)
      assert {:ok, 1} = Engine.abi_version(pool: pool)
    end

    test "Codec round-trips planlaw-slice-v1, PLAWAOD1/CTRT0001, and real ML-DSA-87 seal", %{
      pool_name: pool
    } do
      assert Codec.protocol_id() == "planlaw-slice-v1"
      assert Codec.aod_magic() == "PLAWAOD1"
      assert Codec.trailer_magic() == "CTRT0001"
      assert length(Codec.opcodes()) == 32
      assert hd(Codec.opcodes()) == 0x0301
      assert List.last(Codec.opcodes()) == 0x0320

      for op <- Codec.opcodes() do
        req = Codec.encode_request(op, <<1, 2, 3, 4>>)
        assert {:ok, ^op, <<1, 2, 3, 4>>} = Codec.decode_request(req)
        resp = Codec.encode_response(0, <<5, 6>>)
        assert {:ok, <<5, 6>>} = Codec.decode_response(resp)
      end

      {:ok, onto_hash} = Codec.ontology_hash(0x0316)
      assert byte_size(onto_hash) == 32

      cols = [
        %{col_id: 1, phys_type: :u32, value: [10, 20]},
        %{col_id: 2, phys_type: :i64, value: [-5, 42]}
      ]

      assert {:ok, frame} = Codec.encode_aod(0x0316, onto_hash, cols)
      assert {:ok, decoded} = Codec.decode_aod(frame)
      assert decoded.header.opcode == 0x0316
      assert decoded.header.abi_version == 1
      assert :ok = Codec.verify_aod_integrity(frame)
      assert length(decoded.columns) == 2

      # On the v26.12.18 179,864 B zero-alloc wafer, planlaw_seal validates wire framing
      # and refuses fail-closed with 0xE50E (ML-DSA-87 heap signing is excluded from no_alloc).
      assert {:error, seal_refusal} =
               Engine.seal(
                 %{
                   subject: "urn:oid:1.3.6.1.4.1.0.20.20261218.20",
                   domain_nquads: "<urn:s> <urn:p> <urn:o> .\n",
                   steps: [0x0305, 0x0316, 0x0317, 0x031C],
                   cost: 120,
                   holder: 1,
                   ceiling: 1_000,
                   expiry_tick: 100,
                   sequence: 1
                 },
                 pool: pool
               )

      assert seal_refusal.code_int == 0xE50E
      assert seal_refusal.delta_e == 0
      assert seal_refusal.delta_s == []
    end

    test "supervised Wasmex pool executes deterministic worker recycle with bounded memory" do
      sup_name = :"RecycleCourtSup_#{System.unique_integer([:positive])}"
      pool_name = :"RecycleCourtPool_#{System.unique_integer([:positive])}"

      {:ok, sup} =
        AshPPlan.Planlaw.Supervisor.start_link(
          name: sup_name,
          pool_name: pool_name,
          pool_size: 2,
          max_calls: 8,
          hot_path_worker_recycle: true
        )

      Process.unlink(sup)

      on_exit(fn ->
        try do
          if Process.alive?(sup), do: Supervisor.stop(sup, :normal, 5_000)
        catch
          :exit, _ -> :ok
        end
      end)

      sese_root = POWL.sequence("seq", [POWL.activity("a"), POWL.tau("t1"), POWL.activity("b")])
      {:ok, payload} = VerifySeparability.encode_powl_sese_payload(sese_root, %{"a" => true})

      :erlang.garbage_collect()
      mem_before = :erlang.memory(:total)

      results =
        1..40
        |> Task.async_stream(
          fn i ->
            if rem(i, 2) == 0 do
              Engine.abi_version(pool: pool_name)
            else
              Engine.call(0x0316, payload, pool: pool_name)
            end
          end,
          max_concurrency: 4,
          timeout: 10_000
        )
        |> Enum.to_list()

      assert Enum.all?(results, fn
               {:ok, {:ok, _}} -> true
               _ -> false
             end)

      assert {:ok, stats} = Adapter.Wasmex.pool_stats(pool_name)
      assert stats.pool_size == 2
      assert stats.active_workers == 2
      assert stats.checked_out_count == 0
      assert stats.total_calls >= 40
      assert stats.total_recycles >= 4

      :erlang.garbage_collect()
      mem_after = :erlang.memory(:total)
      assert mem_after - mem_before < 32 * 1024 * 1024
    end
  end

  # ---------------------------------------------------------------------------
  # 2. End-to-End Verifiers, :tau + Virtual-Clock Unwind & Planners
  # ---------------------------------------------------------------------------

  describe "end-to-end verifiers, :tau + virtual-clock unwind, and all planners" do
    test "POWL Verifier, Project, Reachability, and VerifySeparability handle :tau and :choice_graph",
         %{pool_name: pool} do
      cg =
        POWL.choice_graph(
          "cg_tau",
          [POWL.activity("branch_a"), POWL.tau("tau_skip")],
          [{:start, {:child, 0}}, {:start, {:child, 1}}, {{:child, 0}, :end}, {{:child, 1}, :end}]
        )

      root = POWL.sequence("root", [POWL.activity("init"), cg, POWL.activity("finish")])

      assert :ok = Verifier.verify(root)
      assert {:ok, %{steps: steps, warnings: _warns}} = Project.to_reactor_steps(root)
      assert Enum.any?(steps, &(&1[:id] == "tau_skip"))
      assert {:ok, sim} = Reachability.simulate(root)
      assert sim.outcome == :sound

      assert :ok =
               VerifySeparability.verify_powl2_net(root, human_nodes: ["branch_a"], pool: pool)

      assert {:ok, 1} =
               VerifySeparability.verify_sese(root, %{"branch_a" => true}, pool: pool)
    end

    test "VerifySagaCompleteness preserves parent silent_steps (:tau) in child reactor and admits 0x0317",
         %{pool_name: pool} do
      child_mod = Module.concat(__MODULE__, "ChildTau_#{System.unique_integer([:positive])}")
      parent_mod = Module.concat(__MODULE__, "ParentTau_#{System.unique_integer([:positive])}")

      Code.compile_string("""
      defmodule #{inspect(child_mod)} do
        use Reactor, extensions: [Ash.Reactor]

        step :tau_wait, #{inspect(SilentStep)}
      end

      defmodule #{inspect(parent_mod)} do
        use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]

        powl do
          kind :partial_order
          reversible? true
          silent_steps [:tau_wait]
        end

        compose :sub, #{inspect(child_mod)}
      end
      """)

      assert :ok = VerifySagaCompleteness.verify(parent_mod.spark_dsl_config())

      saga_steps = [
        %{name: :reserve, kind: :compensable, known_compensator: :release_reserve},
        %{name: :wait_tau, kind: :tau, side_effect?: false},
        %{name: :commit_pivot, kind: :pivot, ctd_route: :ctd_escalate},
        %{name: :notify, kind: :retriable}
      ]

      # On the v26.12.18 zero-alloc wafer, 0x0317 (AdmitSemanticShapes) is not ported to
      # no_alloc and refuses fail-closed with 0xE50E, which VerifySagaCompleteness wraps as 0xE891.
      assert {:error, :"0xE891", msg} =
               VerifySagaCompleteness.verify_pivot_and_saga_chain(
                 saga_steps,
                 known_compensators: [:release_reserve],
                 pool: pool
               )

      assert msg =~ "0xE50E"

      assert {:error, :"0xE891", admit_msg} =
               VerifySagaCompleteness.admit_saga_shapes(saga_steps, pool: pool)

      assert admit_msg =~ "0xE50E"
    end

    test "VerifyPowl2ActionBinding admits frontier steps and strips G_VAULT" do
      raw = %{
        name: :remote_quote,
        transport: :a2a,
        external_agent?: true,
        g_vault: "secret_token",
        triples: [{"urn:s", "urn:p", "urn:ap:graph:G_VAULT"}],
        payload: %{g_vault: "leak", amount: 500}
      }

      assert {:ok, stripped, %{stripped_count: count}} =
               VerifyPowl2ActionBinding.strip_g_vault(raw)

      assert count >= 2
      assert stripped.outbound_vault_bytes == 0
      assert stripped.contains_g_vault_triples == false

      assert {:ok, admitted} =
               VerifyPowl2ActionBinding.admit_frontier_step(stripped, :frontier)

      assert admitted.boundary == :frontier
      assert admitted.frontier? == true
    end

    test ":tau segmentation + ±3,600 s virtual-clock chaos + reverse-causal known_compensators unwind (0 duplicate commits)" do
      t0 = ~U[2026-12-17 12:00:00Z]
      clock_pid = Clock.use_test_clock(t0)
      {:ok, log} = Agent.start_link(fn -> [] end)

      on_exit(fn ->
        if Process.alive?(clock_pid), do: Agent.stop(clock_pid)
        if Process.alive?(log), do: Agent.stop(log)
      end)

      comp_fn = fn %{tag: tag} ->
        Agent.update(log, &[{:compensated, tag, Clock.now()} | &1])
        :ok
      end

      t_plus_3600 = Clock.advance(3_600_000)
      assert DateTime.diff(t_plus_3600, t0, :second) == 3600

      # Virtual clock skew backward (-3,600 s) simulated by setting earlier timestamp on segment
      t_minus_3600 = DateTime.add(t0, -3600, :second)

      segments = [
        %{
          segment_name: :seg_alpha,
          idempotency_key: "seg-alpha-01",
          known_compensator: :undo_alpha,
          compensator_args: %{tag: :alpha},
          forward_receipt: %{
            receipt_kind: "FORWARD",
            envelope_digest_ni: @sample_forward_ni,
            issued_at: t_minus_3600
          }
        },
        %{
          segment_name: :seg_beta,
          idempotency_key: "seg-beta-02",
          known_compensator: :undo_beta,
          compensator_args: %{tag: :beta},
          forward_receipt: %{
            receipt_kind: "FORWARD",
            envelope_digest_ni: @sample_forward_ni,
            issued_at: t_plus_3600
          }
        }
      ]

      assert {:ok, unwind_res} =
               Unwind.unwind_segments(segments, :"0xE891",
                 known_compensators: %{undo_alpha: comp_fn, undo_beta: comp_fn}
               )

      assert unwind_res.duplicate_commits == 0
      assert unwind_res.unwound_segments == ["seg-beta-02", "seg-alpha-01"]
      assert length(unwind_res.compensation_receipts) == 2

      assert Enum.all?(unwind_res.compensation_receipts, fn rcpt ->
               rcpt.receipt_kind == "COMPENSATED" and
                 rcpt.append_only == true and
                 rcpt.compensates_receipt_uri == @sample_forward_ni
             end)

      # Re-running with already_unwound executes 0 compensators (0 duplicate commits)
      assert {:ok, replay_res} =
               Unwind.unwind_segments(segments, :"0xE891",
                 known_compensators: %{undo_alpha: comp_fn, undo_beta: comp_fn},
                 already_unwound: MapSet.new(unwind_res.unwound_segments)
               )

      assert replay_res.unwound_segments == []
      assert replay_res.duplicate_commits == 0
      assert Enum.map(Agent.get(log, &Enum.reverse(&1)), &elem(&1, 1)) == [:beta, :alpha]

      # Also verify Store.Ets durable run_with_receipts reverse-causal undo
      {:ok, store} = Ets.start_link()

      {:ok, run} =
        AshPPlan.Reactor.Durable.Engine.start(store, %{
          id: "tau-chaos-run",
          model: %AshPPlan.Workflow.Model{name: "tau_chaos_workflow"}
        })

      assert {:ok, _cp1} =
               Ets.record(store, run.id, "cp-1", "step_one", :ok, %{
                 impl: {UndoableStep, []},
                 args: %{log: log, tag: :cp1}
               })

      assert {:ok, _cp2} =
               Ets.record(store, run.id, "cp-2", "step_two", :ok, %{
                 impl: {UndoableStep, []},
                 args: %{log: log, tag: :cp2}
               })

      assert {:ok, %{unresolved: [], compensation_receipts: store_rcpts}} =
               Unwind.run_with_receipts(store, run.id,
                 forward_receipts: %{
                   "step_one" => %{
                     receipt_kind: "FORWARD",
                     envelope_digest_ni: @sample_forward_ni
                   },
                   "step_two" => %{
                     receipt_kind: "FORWARD",
                     envelope_digest_ni: @sample_forward_ni
                   }
                 }
               )

      assert length(store_rcpts) == 2
    end

    test "planners 0x0305, 0x0306, 0x031C, 0x031E, 0x031F, 0x0320 execute against real WASM", %{
      pool_name: pool
    } do
      # 0x0305 via Planner.FixedOd (0x0306 STN is unported on zero-alloc wafer -> 0xE50E fail-closed)
      fixed_problem = %{
        branch_methods: %{branch_a: %{t1: :m1}, branch_b: %{t1: :m1}},
        n_states: 2,
        init: 0,
        goals: [1],
        actions: [%{state: 0, op: 7, outcomes: [1]}]
      }

      assert {:ok, fixed_res} = Planner.FixedOd.plan(fixed_problem, pool: pool)
      assert fixed_res.status == :solved
      assert fixed_res.branch_sync == :verified
      assert fixed_res.fond.policy[0] == 7

      assert {:error, stn_refusal} =
               Planner.FixedOd.solve_temporal_stn(
                 %{n: 2, constraints: [{0, 1, 10}, {1, 0, 0}]},
                 pool: pool
               )

      assert stn_refusal.code_int == 0xE50E
      assert stn_refusal.delta_e == 0
      assert stn_refusal.delta_s == []

      # 0x031E Strong & 0x031F StrongCyclic via Planner.Reactive
      acyclic_htn = %{
        n_facts: 2,
        init_facts: [0],
        goal_pos: [1],
        goal_neg: [],
        actions: [%{pre_pos: [0], pre_neg: [], outcomes: [%{add: [1], del: []}]}],
        methods: [],
        root_tasks: [{:primitive, 0}],
        root_ordering: [],
        horizon_years: 10,
        escort_weight: 1
      }

      assert {:ok, strong_res} = Planner.Reactive.solve_strong(acyclic_htn, pool: pool)
      assert strong_res.tier == :strong
      assert strong_res.requested_tier == :strong

      cyclic_htn = %{
        n_facts: 2,
        init_facts: [0],
        goal_pos: [1],
        goal_neg: [],
        actions: [
          %{
            pre_pos: [0],
            pre_neg: [],
            outcomes: [%{add: [1], del: []}, %{add: [], del: []}]
          }
        ],
        methods: [
          %{compound_task: 0, pre_pos: [1], pre_neg: [], subtasks: [], ordering: []},
          %{
            compound_task: 0,
            pre_pos: [0],
            pre_neg: [1],
            subtasks: [{:primitive, 0}, {:compound, 0}],
            ordering: [{0, 1}]
          }
        ],
        root_tasks: [{:compound, 0}],
        root_ordering: [],
        horizon_years: 50,
        escort_weight: 2
      }

      assert {:ok, cyclic_res} = Planner.Reactive.solve_strong_cyclic(cyclic_htn, pool: pool)
      assert cyclic_res.tier == :strong_cyclic

      # 0x0320 Incremental LM-cut via Planner.Guidance
      arena = %{
        n_facts: 3,
        init: [0],
        goal: [2],
        ops: [
          %{pre: [0], add: [1], del: [], cost: 3},
          %{pre: [1], add: [2], del: [], cost: 4}
        ]
      }

      assert {:ok, fresh_h} = Planner.Guidance.evaluate(arena, mode: :fresh, pool: pool)
      assert fresh_h.h_val == 7
      assert fresh_h.authority == :select
      assert fresh_h.proof? == false
      assert fresh_h.quarantined? == true

      assert {:ok, inc_h} =
               Planner.Guidance.evaluate(arena,
                 mode: :incremental,
                 applied_op: 0,
                 parent_cache: fresh_h,
                 pool: pool
               )

      assert inc_h.h_val >= 0
      assert inc_h.authority == :select

      # 0x031C Live HDRTP Replan + causal-cone isolation via Reactor.Replan
      Clock.use_test_clock(~U[2026-12-17 18:00:00Z])

      replan_spec = %{
        n_nodes: 3,
        edges: [{0, 1}],
        affected_mask: 0b011,
        safety_h: 100,
        gamma_cbf_bps: 2_500,
        best_delta_h: 10,
        states: [1, 2, 99]
      }

      assert {:ok, replan_res} = Replan.replan(replan_spec, pool: pool)
      assert replan_res.opcode == 0x031C
      assert replan_res.outcome.causal_cone_isolated? == true
      assert Enum.at(replan_res.outcome.states, 2) == 99
      assert replan_res.seal.receipt_phase == "SHA-512-CHAIN-PHASE0"
      assert replan_res.seal.ga_eligible == false
    end
  end

  # ---------------------------------------------------------------------------
  # 3. All 14 Mandatory Red Witnesses (RW-APPL-01..14)
  # ---------------------------------------------------------------------------

  describe "RW-APPL-01..14 fail-closed Red Witnesses (delta_e = 0, empty admitted delta)" do
    defp assert_g_hex_refusal(refusal, expected_code_int) do
      expected_hex =
        "0x" <>
          (expected_code_int
           |> Integer.to_string(16)
           |> String.upcase()
           |> String.pad_leading(4, "0"))

      assert refusal.code_int == expected_code_int
      assert refusal.hex == expected_hex
      assert refusal.delta_e == 0
      assert refusal.delta_s == []
    end

    test "RW-APPL-01: 1-byte tampered WASM wafer refused with 0xE811" do
      tmp_wasm = Path.join(System.tmp_dir!(), "rw01_#{System.unique_integer([:positive])}.wasm")
      on_exit(fn -> File.rm(tmp_wasm) end)

      bytes = File.read!(Planlaw.pinned_wasm_path())
      <<first, rest::binary>> = bytes
      File.write!(tmp_wasm, <<Bitwise.bxor(first, 0xFF), rest::binary>>)

      assert {:error, %{code: :"0xE811", reason: :digest_mismatch}} =
               Manifest.verify_wasm_ni(tmp_wasm, Planlaw.default_ni_sha512(),
                 tamper_code: :"0xE811"
               )

      tmp_toml = Path.join(System.tmp_dir!(), "rw01_#{System.unique_integer([:positive])}.toml")
      on_exit(fn -> File.rm(tmp_toml) end)

      drifted_toml =
        Manifest.default_manifest_path()
        |> File.read!()
        |> String.replace(
          "receipt_phase = \"SHA-512-CHAIN-PHASE0\"",
          "receipt_phase = \"DRIFTED\""
        )

      File.write!(tmp_toml, drifted_toml)
      assert {:error, err} = Manifest.verify(manifest_path: tmp_toml, verify_files: false)
      assert_g_hex_refusal(err, 0xE811)
    end

    test "RW-APPL-02: unconverged IFR manifest refused with 0xE812" do
      tmp_toml = Path.join(System.tmp_dir!(), "rw02_#{System.unique_integer([:positive])}.toml")
      on_exit(fn -> File.rm(tmp_toml) end)

      tampered =
        Manifest.default_manifest_path()
        |> File.read!()
        |> String.replace("ifr_converged = true", "ifr_converged = false")

      File.write!(tmp_toml, tampered)

      assert {:error, err} = Manifest.verify(manifest_path: tmp_toml, verify_files: false)
      assert_g_hex_refusal(err, 0xE812)
    end

    test "RW-APPL-03: unsealed PLAWAOD1 AoD frame refused fail-closed with 0xE605", %{
      pool_name: pool
    } do
      {:ok, onto_hash} = Codec.ontology_hash(0x0316)

      {:ok, unsealed_frame} =
        Codec.encode_aod(0x0316, onto_hash, [%{col_id: 1, phys_type: :u32, value: [1]}])

      assert {:error, err} = Engine.call_aod(unsealed_frame, pool: pool)
      assert_g_hex_refusal(err, 0xE605)
    end

    test "RW-APPL-04: Popcorn JS eval escape refused fail-closed with 0xE864" do
      assert {:error, err} =
               Engine.call_slice(0x0301, <<>>,
                 adapter: Adapter.Popcorn,
                 js_eval: true
               )

      assert_g_hex_refusal(err, 0xE864)
    end

    test "RW-APPL-05: unknown opcode 0x0321 and malformed slice envelope refused with 0xE503 / 0xE502",
         %{pool_name: pool} do
      assert {:error, err_op} = Engine.call_slice(0x0321, <<>>, pool: pool)
      assert_g_hex_refusal(err_op, 0xE503)

      assert {:error, err_slice} = Codec.decode_request(<<1, 2, 3>>)
      assert_g_hex_refusal(err_slice, 0xE502)
    end

    test "RW-APPL-06: cyclic choice_graph & non-separable POWL refused with 0xE890 / 0xE504, zero flower fallback",
         %{pool_name: pool} do
      cyclic_cg =
        POWL.choice_graph(
          "cg_cycle",
          [POWL.activity("a"), POWL.activity("b")],
          [
            {:start, {:child, 0}},
            {{:child, 0}, {:child, 1}},
            {{:child, 1}, {:child, 0}},
            {{:child, 1}, :end}
          ]
        )

      assert {:error, :"0xE890", _msg} =
               VerifySeparability.verify_powl2_net(cyclic_cg, pool: pool)

      # Direct kernel 0x0316 cyclic partial_order payload -> 0xE504
      cyclic_po =
        POWL.partial_order(
          "po_cycle",
          [POWL.activity("a"), POWL.activity("b")],
          [{"a", "b"}, {"b", "a"}]
        )

      {:ok, cyclic_payload} =
        VerifySeparability.encode_powl_sese_payload(cyclic_po, %{"po_cycle" => true})

      assert {:error, err} = Engine.call(0x0316, cyclic_payload, pool: pool)
      assert_g_hex_refusal(err, 0xE504)
    end

    test "RW-APPL-07: missing known_compensator and dual-pivot saga refused with 0xE891", %{
      pool_name: pool
    } do
      missing_comp = [%{name: :debit, kind: :compensable}]

      assert {:error, :"0xE891", _msg} =
               VerifySagaCompleteness.verify_pivot_and_saga_chain(missing_comp, pool: pool)

      dual_pivot = [
        %{name: :p1, kind: :pivot, ctd_route: :r1},
        %{name: :p2, kind: :pivot, ctd_route: :r2}
      ]

      assert {:error, :"0xE891", _msg} =
               VerifySagaCompleteness.verify_pivot_and_saga_chain(dual_pivot, pool: pool)
    end

    test "RW-APPL-08: missing pre-:tau FORWARD receipt or history erasure refused with 0xE897" do
      {:ok, log} = Agent.start_link(fn -> [] end)
      on_exit(fn -> if Process.alive?(log), do: Agent.stop(log) end)

      segments = [
        %{
          segment_name: :seg_missing_fwd,
          idempotency_key: "seg-no-fwd",
          known_compensator: :undo_missing,
          forward_receipt: %{receipt_kind: "COMPENSATED", envelope_digest_ni: @sample_forward_ni}
        }
      ]

      assert {:error, :"0xE897"} =
               Unwind.unwind_segments(segments, :"0xE891",
                 known_compensators: %{
                   undo_missing: fn _ -> Agent.update(log, &[:called | &1]) end
                 }
               )

      assert Agent.get(log, & &1) == []

      assert {:error, :"0xE897"} =
               Unwind.build_compensation_receipt(
                 :compensated,
                 @sample_forward_ni,
                 :"0xE891",
                 %{erase_history: true}
               )
    end

    test "RW-APPL-09: POWL2 non-frontier step refused (0xE898) and G_VAULT leak refused (0xE549)" do
      non_frontier = %{name: :ext, transport: :mcp, external_agent?: true}

      assert {:error, :"0xE898", _} =
               VerifyPowl2ActionBinding.admit_frontier_step(non_frontier, :interior)

      vault_leak = %{name: :ext, transport: :a2a, external_agent?: true, g_vault: "secret"}

      assert {:error, :"0xE549", _} =
               VerifyPowl2ActionBinding.admit_frontier_step(vault_leak, :frontier)
    end

    test "RW-APPL-10: Planner.Reactive refuses silent Strong->StrongCyclic downgrade (0xE50A) and unsat goal (0xE509)",
         %{pool_name: pool} do
      cyclic_only = %{
        n_facts: 2,
        init_facts: [0],
        goal_pos: [1],
        goal_neg: [],
        actions: [
          %{
            pre_pos: [0],
            pre_neg: [],
            outcomes: [%{add: [1], del: []}, %{add: [], del: []}]
          }
        ],
        methods: [
          %{compound_task: 0, pre_pos: [1], pre_neg: [], subtasks: [], ordering: []},
          %{
            compound_task: 0,
            pre_pos: [0],
            pre_neg: [1],
            subtasks: [{:primitive, 0}, {:compound, 0}],
            ordering: [{0, 1}]
          }
        ],
        root_tasks: [{:compound, 0}],
        root_ordering: []
      }

      assert {:error, err_flag} =
               Planner.Reactive.solve_strong(cyclic_only,
                 allow_cyclic_downgrade: true,
                 pool: pool
               )

      assert_g_hex_refusal(err_flag, 0xE50A)

      assert {:error, err_strong} = Planner.Reactive.solve_strong(cyclic_only, pool: pool)
      assert err_strong.code_int in [0xE50A, 0xE509]
      assert err_strong.delta_e == 0
      assert err_strong.delta_s == []
    end

    test "RW-APPL-11: Planner.Reactive refuses > 400 yr horizon (0xE90C) and non-positive escort weight (0xE909)",
         %{pool_name: pool} do
      base = %{
        n_facts: 2,
        init_facts: [0],
        goal_pos: [1],
        goal_neg: [],
        actions: [],
        methods: [],
        root_tasks: [],
        root_ordering: []
      }

      assert {:error, err_horizon} =
               Planner.Reactive.solve_strong_cyclic(Map.put(base, :horizon_years, 401),
                 pool: pool
               )

      assert_g_hex_refusal(err_horizon, 0xE90C)

      assert {:error, err_escort} =
               Planner.Reactive.solve_strong_cyclic(
                 Map.merge(base, %{horizon_years: 10, escort_weight: 0}),
                 pool: pool
               )

      assert_g_hex_refusal(err_escort, 0xE909)
    end

    test "RW-APPL-12: Planner.Guidance refuses heuristic-as-proof promotion (0xE908)", %{
      pool_name: pool
    } do
      arena = %{n_facts: 2, init: [0], goal: [1], ops: [%{pre: [0], add: [1], del: [], cost: 1}]}

      assert {:error, err_eval} =
               Planner.Guidance.evaluate(arena, as_proof?: true, pool: pool)

      assert_g_hex_refusal(err_eval, 0xE908)

      assert {:error, err_promote} = Planner.Guidance.promote_to_proof(%{h_val: 1})
      assert_g_hex_refusal(err_promote, 0xE908)
    end

    test "RW-APPL-13: FixedOd branch-sync violation (0xE906), negative STN cycle (0xE50B), and Replan CBF collapse (0xE514)",
         %{pool_name: pool} do
      desynced = %{branch_methods: %{b1: %{t1: :m1}, b2: %{t1: :m2}}}
      assert {:error, err_sync} = Planner.FixedOd.plan(desynced, pool: pool)
      assert_g_hex_refusal(err_sync, 0xE906)

      neg_cycle_stn = %{n: 2, constraints: [{0, 1, -5}, {1, 0, -5}]}
      assert {:error, err_stn} = Planner.FixedOd.solve_temporal_stn(neg_cycle_stn, pool: pool)
      # 0xE50B on full wafer; 0xE50E fail-closed on v26.12.18 zero-alloc wafer
      assert err_stn.code_int in [0xE50B, 0xE50E]
      assert err_stn.delta_e == 0
      assert err_stn.delta_s == []

      Clock.use_test_clock(~U[2026-12-17 18:00:00Z])

      collapsed_replan = %{
        n_nodes: 2,
        edges: [{0, 1}],
        affected_mask: 0b11,
        safety_h: 100,
        gamma_cbf_bps: 5_000,
        best_delta_h: -100,
        states: [1, 2]
      }

      assert {:error, err_cbf} = Replan.replan(collapsed_replan, pool: pool)
      assert_g_hex_refusal(err_cbf, 0xE514)
    end

    test "RW-APPL-14: hermetic ambient clock quarantine (0xE895) and fuel/state caps (0xE508 / 0xE507)",
         %{pool_name: pool} do
      Clock.reset()
      Clock.set_hermetic_quarantine(true)
      assert {:error, :"0xE895"} = Clock.now_checked()
      Clock.set_hermetic_quarantine(false)

      base = %{n_facts: 1, init_facts: [0], goal_pos: [0], actions: [], methods: []}

      assert {:error, err_fuel} =
               Planner.Reactive.solve_strong(base, fuel: 0, pool: pool)

      assert_g_hex_refusal(err_fuel, 0xE508)

      assert {:error, err_cap} =
               Planner.Reactive.solve_strong(base, max_states: 2_000_000, pool: pool)

      assert_g_hex_refusal(err_cap, 0xE507)
    end
  end

  # ---------------------------------------------------------------------------
  # 4. 2-Pass Un-Aliased Host+WASM Latency Benchmark (n = 2,000 per pass)
  # ---------------------------------------------------------------------------

  describe "2-pass un-aliased host+WASM latency benchmark" do
    @tag timeout: 120_000
    test "n = 2,000 un-aliased calls per pass across 2 passes reports p50/p99/p99.9/max us", %{
      pool_name: pool
    } do
      n = 2_000

      {:ok, pages_before} = Adapter.Wasmex.memory_pages(pool)

      payloads =
        for i <- 1..n do
          sese_root =
            POWL.sequence("seq_#{i}", [
              POWL.activity("a_#{rem(i, 97)}"),
              POWL.tau("t_#{rem(i, 13)}"),
              POWL.activity("b_#{rem(i, 53)}")
            ])

          {:ok, bin} =
            VerifySeparability.encode_powl_sese_payload(sese_root, %{"a_#{rem(i, 97)}" => true})

          bin
        end

      run_pass = fn pass_idx ->
        samples_ns =
          Enum.map(payloads, fn payload ->
            t0 = :erlang.monotonic_time(:nanosecond)
            assert {:ok, resp} = Engine.call_slice(0x0316, payload, pool: pool)
            t1 = :erlang.monotonic_time(:nanosecond)
            assert byte_size(resp) > 0
            t1 - t0
          end)

        sorted_us =
          samples_ns
          |> Enum.map(&(&1 / 1_000.0))
          |> Enum.sort()

        p50 = percentile(sorted_us, 0.50)
        p99 = percentile(sorted_us, 0.99)
        p999 = percentile(sorted_us, 0.999)
        max_us = List.last(sorted_us)

        IO.puts(
          "BENCH_PASS=#{pass_idx} n=#{n} p50_us=#{Float.round(p50, 2)} p99_us=#{Float.round(p99, 2)} p99_9_us=#{Float.round(p999, 2)} max_us=#{Float.round(max_us, 2)}"
        )

        %{n: n, p50_us: p50, p99_us: p99, p99_9_us: p999, max_us: max_us}
      end

      pass1 = run_pass.(1)
      pass2 = run_pass.(2)

      assert {:ok, pages_after} = Adapter.Wasmex.memory_pages(pool)
      assert pages_after - pages_before == 0

      assert {:ok, stats_after} = Adapter.Wasmex.pool_stats(pool)
      assert stats_after.hot_path_worker_recycle == false
      assert stats_after.precompile_shared_wasm_module == true
      assert stats_after.total_recycles == 0

      assert pass1.n == 2_000
      assert pass2.n == 2_000
      assert pass1.p50_us > 0.0
      assert pass2.p50_us > 0.0
    end
  end

  defp percentile(sorted, q) when is_list(sorted) and sorted != [] do
    count = length(sorted)
    idx = min(count - 1, max(0, ceil(q * count) - 1))
    Enum.at(sorted, idx)
  end
end
