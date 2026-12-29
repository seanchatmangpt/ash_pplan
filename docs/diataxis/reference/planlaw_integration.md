# Reference: `ash_pplan x planlaw` Integration Surface

This reference documents the exact sealed artifacts, 32 Ring-0 opcodes
(`0x0301..=0x0320`), 24 mandatory Red Witnesses (`RW-APPL-01..24`), Elixir API
surfaces, repo-wide hygiene guillotines, `100,000`-call zero-growth soak, and
measured `v26.12.17` vs `v26.12.18` 2-pass host+WASM latency ledger for
`ash_pplan v26.12.18 x planlaw v26.12.18`.

For hands-on lessons, see the [Planlaw integration tutorial](../tutorials/planlaw_integration.md).
For recipes, see the [Planlaw integration how-to guide](../how-to/planlaw_integration.md).
For design rationale, see the [Planlaw integration explanation](../explanation/planlaw_integration.md).

## Sealed W0 Artifacts and Digests

| Artifact | Bytes | `ni:///sha-512;` Digest / Pin |
|---|---|---|
| [`priv/wasm/planlaw_wasm.wasm`](../../../priv/wasm/planlaw_wasm.wasm) | `179864` | `ni:///sha-512;t8OY5UZWyTsaX_awH7cI2mOID4BBM7bOfuS1hhe7Z7G4AYSp3EWfDY8d4805B1CGjJ-QHsYf_NrHOWpPqLNQBA` |
| [`priv/ontology/planlaw_bridge.ttl`](../../../priv/ontology/planlaw_bridge.ttl) | `13423` | `ni:///sha-512;Zq1j6lRyyN2e_W1lj1GdpCQhl0546nqvK2gn-Os7xM7SDSxsh3pvw6gT40Y7YAH3PNVb88ZNbYd3Ue13PAMulw` |
| [`priv/manifests/planlaw_integration.toml`](../../../priv/manifests/planlaw_integration.toml) | `5683` | `ni:///sha-512;RC-AApDm95zdBGJ-Yzv3VTRibjmAWl9TYuCCNvhNG29tJFsAmYQ7b4MLlnaAifdGbSOxlOOOHqVkyyskPeMR_A` |
| [`IMPLEMENTATION_EXECUTION_ORDER.toml`](../../../IMPLEMENTATION_EXECUTION_ORDER.toml) | `10812` | `ni:///sha-512;DPCuR3Bd3wzM8rGr3TnvPt78g0d3A6vjaNWzZUOWPPJ4eMiGUvwy6mnGEcIGn1OC1cknaCzy3G0CPBd1hcHQYA` |
| [`ontology.ttl`](../../../ontology.ttl) | `108728` | `ni:///sha-512;6Mbvez-wvrMZEHz8DnNmCvIfadL9HKf1vzOdasoLhZCbntvN8eeYZ0Jue5GA4iNcjeswDwQJhllQQTEriQRK4A` |

- **Source Graph OID**: `urn:oid:1.3.6.1.4.1.0.20.20261218.20`
- **Crypto Profile OID**: `urn:oid:1.3.6.1.4.1.0.20.2`
- **Receipt Phase**: `SHA-512-CHAIN-PHASE0` (`standing = "ALIVE_PHASE0"`, `ga_eligible = false`, `dcat_enabled = false`, `blank_nodes = 0`)
- **WASM Wafer Properties**: `no_std` zero-alloc `wasm32-unknown-unknown`, `179,864` B (`<= 524,288` B), `169` initial pages (`<= 192` pages, `11,075,584` B static no-alloc arena + 1 MiB stack), `36` `unreachable` traps (`<= 64`), `0` Section-2 imports, `0` float/SIMD opcodes, `11` exports (`memory`, `planlaw_abi_version`, `planlaw_alloc`, `planlaw_alloc_aod`, `planlaw_exec`, `planlaw_execute_aod`, `planlaw_free`, `planlaw_free_aod`, `planlaw_seal`, `planlaw_set_seed`, `planlaw_set_tick`), `hot_path_worker_recycle = false`, `precompile_shared_wasm_module = true`, `wasm_soak_max_page_growth = 0`.
  Zero-alloc `dispatch_slice_zero_alloc` executes `0x0305`, `0x0315`, `0x0316`, `0x0318`, `0x031C`, `0x031E`, `0x031F`, `0x0320` directly and refuses unported opcodes (e.g. `0x0306`, `0x0317`) and `planlaw_seal` fail-closed with `0xE50E` (`RW-APPL-19`).

## Complete Opcode Registry (`0x0301..=0x0320`)

All 32 capabilities admitted by `AshPPlan.Planlaw.Codec.opcodes/0` and
[`priv/ontology/planlaw_bridge.ttl`](../../../priv/ontology/planlaw_bridge.ttl):

| Opcode | Atom Name | Variant | Rust Solver Authority |
|---|---|---|---|
| `0x0301` | `:solve_classical_satisficing` | `SolveClassicalSatisficing` | `planlaw_classical::ehc_gbfs` |
| `0x0302` | `:solve_classical_optimal` | `SolveClassicalOptimal` | `planlaw_classical::astar_lmcut` |
| `0x0303` | `:solve_width_novelty` | `SolveWidthNovelty` | `planlaw_width::iw_bfws` |
| `0x0304` | `:solve_htn_progression` | `SolveHtnProgression` | `planlaw_htn::csr_progression` |
| `0x0305` | `:solve_fond_strong_cyclic` | `SolveFondStrongCyclic` | `planlaw_fond::and_star_cyclic` |
| `0x0306` | `:solve_chronicle_stn` | `SolveChronicleStn` | `planlaw_chronicle::stn_farkas` |
| `0x0307` | `:eval_derived_datalog` | `EvalDerivedDatalog` | `planlaw_datalog::purrdf_seminaive` |
| `0x0308` | `:solve_epistemic_rollout` | `SolveEpistemicRollout` | `planlaw_epistemic::lrtdp_mcts` |
| `0x0309` | `:solve_minimax_lp` | `SolveMinimaxLp` | `planlaw_lp::simplex_saddle_i64` |
| `0x030A` | `:clear_stable_matching` | `ClearStableMatching` | `planlaw_clearing::gale_shapley_roth` |
| `0x030B` | `:clear_vcg_combinatorial` | `ClearVcgCombinatorial` | `planlaw_clearing::vcg_clarke_pivot` |
| `0x030C` | `:verify_ocel_conformance` | `VerifyOcelConformance` | `planlaw_ocel::powl_token_replay` |
| `0x030D` | `:clear_core_auction` | `ClearCoreAuction` | `planlaw_clearing::core_auction` |
| `0x030E` | `:dispatch_work_orders` | `DispatchWorkOrders` | `planlaw_clearing::dispatch_mcf` |
| `0x030F` | `:dispatch_auto_dfcm` | `DispatchAutoDfcm` | `planlaw_abi::structural_router` |
| `0x0310` | `:solve_correlated_equilibrium` | `SolveCorrelatedEquilibrium` | `planlaw_lp::ce_simplex` |
| `0x0311` | `:revenue_myerson_auction` | `RevenueMyersonAuction` | `planlaw_lp::myerson_ironed` |
| `0x0312` | `:align_ocel_optimal` | `AlignOcelOptimal` | `planlaw_ocel::align_dijkstra` |
| `0x0313` | `:detect_drift_spc` | `DetectDriftSpc` | `planlaw_ocel::drift_spc` |
| `0x0314` | `:replay_object_centric` | `ReplayObjectCentric` | `planlaw_ocel::objcentric_flatten` |
| `0x0315` | `:admit_powl_legacy` | `AdmitPowlLegacy` | `planlaw_powl::admit_legacy` |
| `0x0316` | `:check_powl_hitl_sese` | `CheckPowlHitlSese` | `planlaw_powl::check_sese` |
| `0x0317` | `:admit_semantic_shapes` | `AdmitSemanticShapes` | `planlaw_admit::admit` |
| `0x0318` | `:verify_witness_cert` | `VerifyWitnessCert` | `planlaw_cert::verify_witness` |
| `0x0319` | `:constructive_escalate` | `ConstructiveEscalate` | `planlaw_escalation::escalate_witness` |
| `0x031A` | `:social_choice_moulin` | `SocialChoiceMoulin` | `planlaw_clearing::moulin_median` |
| `0x031B` | `:clear_federated_admm` | `ClearFederatedAdmm` | `planlaw_admm::federated_clear` |
| `0x031C` | `:replan_ortact_hdrtp` | `ReplanOrtactHdrtp` | `planlaw_hdrtp::replan_ortact` |
| `0x031D` | `:clear_syndicate_escrow` | `ClearSyndicateEscrow` | `planlaw_escrow::net_syndicate` |
| `0x031E` | `:solve_fond_htn_acyclic` | `SolveFondHtnAcyclic` | `planlaw_fond::method_fond_acyclic` |
| `0x031F` | `:solve_fond_htn_cyclic` | `SolveFondHtnCyclic` | `planlaw_fond::method_fond_cyclic` |
| `0x0320` | `:solve_classical_incremental_lmcut` | `SolveClassicalIncrementalLmcut` | `planlaw_classical::lmcut_incremental` |

## Mandatory Red Witnesses (`RW-APPL-01..24`)

Executed against real compiled `ash_pplan` and `priv/wasm/planlaw_wasm.wasm` in
[`test/courts/planlaw_integration_court_test.exs`](../../../test/courts/planlaw_integration_court_test.exs).
Every witness enforces fail-closed refusal, `delta_e = 0`, and empty admitted
delta (`delta_s = []`):

| ID | Attack / Fault Condition | Refusal Code(s) | Enforcing Surface |
|---|---|---|---|
| `RW-APPL-01` | 1-byte tampered WASM wafer or sealed manifest drift | `0xE811` | `AshPPlan.Planlaw.Manifest.verify_wasm_ni/3` |
| `RW-APPL-02` | Unconverged IFR (`ifr_converged = false`) in manifest | `0xE812` | `AshPPlan.Planlaw.Manifest.verify/1` |
| `RW-APPL-03` | Unsealed `PLAWAOD1` frame lacking ML-DSA-87 proof | `0xE605` | `AshPPlan.Planlaw.Engine.call_aod/2` |
| `RW-APPL-04` | `Popcorn.JS.run/3` / `:js_eval` escape attempt | `0xE864` | `AshPPlan.Planlaw.Adapter.Popcorn` |
| `RW-APPL-05` | Unknown opcode (`0x0321`) or malformed `planlaw-slice-v1` frame | `0xE503`, `0xE502` | `AshPPlan.Planlaw.Engine.call_slice/3`, `Codec` |
| `RW-APPL-06` | Cyclic `choice_graph` / non-separable POWL (`0x0316`, no flower fallback) | `0xE890`, `0xE504` | `AshPPlan.POWL.Verifiers.VerifySeparability` |
| `RW-APPL-07` | Missing `known_compensator` or dual `:pivot` in Saga chain | `0xE891` | `AshPPlan.POWL.Verifiers.VerifySagaCompleteness` |
| `RW-APPL-08` | Missing pre-`:tau` `FORWARD` receipt or history erasure | `0xE897` | `AshPPlan.Reactor.Durable.Unwind` |
| `RW-APPL-09` | Non-frontier external agent step (`0xE898`) & `G_VAULT` leak (`0xE549`) | `0xE898`, `0xE549` | `AshPPlan.POWL.Verifiers.VerifyPowl2ActionBinding` |
| `RW-APPL-10` | Silent Strong to StrongCyclic downgrade or unsat Strong goal | `0xE50A`, `0xE509` | `AshPPlan.POWL.Planner.Reactive` |
| `RW-APPL-11` | Loop variant horizon `> 400` yr (`0xE90C`) or non-positive escort weight (`0xE909`) | `0xE90C`, `0xE909` | `AshPPlan.POWL.Planner.Reactive` |
| `RW-APPL-12` | Promoting LM-cut heuristic guidance to proof / DO authority | `0xE908` | `AshPPlan.POWL.Planner.Guidance` |
| `RW-APPL-13` | `FixedOd` branch-sync conflict (`0xE906`), negative STN cycle (`0xE50B`/`0xE50E`), CBF collapse (`0xE514`) | `0xE906`, `0xE50B`, `0xE50E`, `0xE514` | `Planner.FixedOd`, `Reactor.Replan` |
| `RW-APPL-14` | Ambient clock under hermetic quarantine (`0xE895`) & fuel/state caps (`0xE508`/`0xE507`) | `0xE895`, `0xE508`, `0xE507` | `Durable.Clock`, `Planner.Reactive` |
| `RW-APPL-15` | WASM soak linear-memory page growth (`0xE90D`) & `v26.12.18` manifest bounds drift (`0xE811`) | `0xE90D`, `0xE811` | `Adapter.Wasmex.memory_pages/1`, `Manifest.verify/1` |
| `RW-APPL-16` | Banned legacy crypto algorithms (`SHA-256`, `BLAKE3`, `ML-DSA-65`, `RSA`, `ECDSA-P256`; CNSA 2.0 FAQ v2.2 profile `0x0014` permits `SHA-384` alongside `SHA-512`, house default `SHA-512`) | `0xE820` | `AshPPlan.Chronon.Gate`, `scripts/audit_crypto_hygiene.sh` |
| `RW-APPL-17` | Turtle blank nodes (`0xE880`) and DCAT / private HTTP IRIs (`0xE881`) | `0xE880`, `0xE881` | `AshPPlan.Chronon.Gate`, `Manifest`, `scripts/audit_blank_nodes.sh` |
| `RW-APPL-18` | Malformed or 1-char mismatched `ni:///sha-512;` URI pin | `0xE882` | `AshPPlan.Planlaw.verify_ni_artifact/1`, `Manifest.verify/1` |
| `RW-APPL-19` | Unported opcodes (`0x0306`, `0x0317`) and `planlaw_seal` on `179,864 B` zero-alloc wafer | `0xE50E` | `AshPPlan.Planlaw.Engine`, `planlaw_wasm.wasm` |
| `RW-APPL-20` | `SegmentTauReactor` missing pre-`:tau` `FORWARD` receipt (`0xE897`) or missing compensator (`0xE891`) | `0xE897`, `0xE891` | `AshPPlan.POWL.Transformers.SegmentTauReactor` |
| `RW-APPL-21` | Mutating `Ash.Reactor` step disguised as `:tau` (`0xE835`) & self-compensating Saga (`0xE891`) | `0xE835`, `0xE891` | `AshPPlan.POWL.Verifiers.VerifySagaCompleteness` |
| `RW-APPL-22` | Causal-cone out-of-mask mutation (`0xE512`) & sheaf support obstruction (`0xE513`) on `0x031C` | `0xE512`, `0xE513` | `AshPPlan.Reactor.Replan` |
| `RW-APPL-23` | WASM Section-2 host import injection (`0xE501`) & slice/node ceiling (`0xE507`) | `0xE501`, `0xE507` | `AshPPlan.Planlaw`, `AshPPlan.Reactor.Replan` |
| `RW-APPL-24` | Heuristic upward commit (`0xE620`), crypto profile mismatch (`0xE824`), `Clock.system_time` quarantine (`0xE895`) | `0xE620`, `0xE824`, `0xE895` | `Chronon.Gate`, `Manifest`, `Durable.Clock` |

## Public Elixir Modules and Entry Points

### Ring 0/1 Binary Seam (`W1`)

- [`AshPPlan.Planlaw`](../../../lib/ash_pplan/planlaw.ex): `pinned_wasm_path/0`, `default_ni_sha512/0`, `default_wasm_bytes/0`, `max_wasm_bytes/0`, `valid_ni_sha512?/1`, `compute_ni_sha512/1`, `verify_ni_artifact/1`, plus preserved legacy `verify_artifact/1`, `abi_version/1`, `exec_slice/2`, `execute/3`, `available?/1`, `required_exports/0`, `default_artifact_path/0`.
- [`AshPPlan.Planlaw.Manifest`](../../../lib/ash_pplan/planlaw/manifest.ex): `default_manifest_path/0`, `parse_toml/1`, `load/1`, `verify/1`, `verify_wasm_ni/3`.
- [`AshPPlan.Planlaw.Codec`](../../../lib/ash_pplan/planlaw/codec.ex): `protocol_id/0`, `aod_magic/0`, `trailer_magic/0`, `opcodes/0`, `opcode_registry/0`, `valid_opcode?/1`, `resolve_opcode/1`, `opcode_info/1`, `refusal_names/0`, `refusal_name/1`, `to_g_hex/1`, `g_hex_string/1`, `refusal_map/2`, `refuse/2`, `encode_request/2`, `decode_request/1`, `encode_response/2`, `decode_response/1`, `encode_seal_request/1`, `decode_seal_response/1`, `ontology_hash/1`, `verify_ontology_hash/2`, `encode_aod/4`, `decode_aod/2`, `decode_aod_response/2`, `verify_aod_integrity/2`, `verify_aod_sealed/1`, `compute_merkle_page_root/1`, `sha512_32/1`, `ni_sha512/1`.
- [`AshPPlan.Planlaw.Engine`](../../../lib/ash_pplan/planlaw/engine.ex): `default_adapter/0`, `adapter/1`, `available?/1`, `abi_version/1`, `call/3`, `call_slice/3`, `call_aod/2`, `seal/2`.
- [`AshPPlan.Planlaw.Supervisor`](../../../lib/ash_pplan/planlaw/supervisor.ex): `default_pool_size/0`, `default_pool_name/0`, `start_link/1`.
- [`AshPPlan.Planlaw.Adapter.Wasmex`](../../../lib/ash_pplan/planlaw/adapter/wasmex.ex): `default_pool_size/0`, `default_max_calls/0`, `default_hot_path_worker_recycle/0`, `precompile_shared_module/1`, `memory_pages/1`, `adapter_id/0`, `available?/1`, `abi_version/1`, `call_slice/3`, `call_aod/2`, `seal/2`, `pool_stats/1` (excluded under `FMAM_POPCORN=1`).
- [`AshPPlan.Planlaw.Adapter.Popcorn`](../../../lib/ash_pplan/planlaw/adapter/popcorn.ex): `adapter_id/0`, `available?/1`, `abi_version/1`, `call_slice/3`, `call_aod/2`, `seal/2`, `check_proxy_policy/1`.

### Ring 1 Control Plane (`W2` & `v26.12.18`)

- [`AshPPlan.POWL.Extension`](../../../lib/ash_pplan/powl/extension.ex): `AshPPlan.POWL.Info.tau_segments/1`, `transformers: [GenerateModel, SegmentTauReactor]`.
- [`AshPPlan.POWL.Transformers.SegmentTauReactor`](../../../lib/ash_pplan/powl/transformers/segment_tau_reactor.ex): `segment_plan/1`, `plan_segments/1`, `segment_steps/2`, `persist_forward_receipt/2`, `to_unwind_segments/3`, `unwind_segments/3`, `run_segment_compensator/2`, `ForwardReceiptStep`.
- [`AshPPlan.Reactor.Durable.Clock`](../../../lib/ash_pplan/reactor/durable/clock.ex): `set_hermetic_quarantine/1`, `now_checked/0`, `now/0`, `use_test_clock/1`, `reset/0`, `advance/1`, `system_time/1`, `os_time/1`.
- [`AshPPlan.Chronon.Gate`](../../../lib/ash_pplan/chronon/gate.ex): `evaluate/1`, `valid_ni_sha512?/1`, `hash_ni_sha512/1`.

- [`AshPPlan.POWL.Verifier`](../../../lib/ash_pplan/powl/verifier.ex): `verify/1` (`%Node{operator: :tau, children: []}`).
- [`AshPPlan.POWL.Project`](../../../lib/ash_pplan/powl/project.ex): `to_reactor_steps/1` (`:tau` and `:choice_graph`).
- [`AshPPlan.POWL.Reachability`](../../../lib/ash_pplan/powl/reachability.ex): `simulate/2`, `simulate!/2` (`:tau` compilation).
- [`AshPPlan.POWL.Verifiers.VerifySeparability`](../../../lib/ash_pplan/powl/verifiers/verify_separability.ex): `verify/1`, `violations/1`, `verify_powl2_net/2`, `verify_sese/3`, `encode_powl_sese_payload/2`.
- [`AshPPlan.POWL.Verifiers.VerifySagaCompleteness`](../../../lib/ash_pplan/powl/verifiers/verify_saga_completeness.ex): `verify/1`, `violations/1`, `verify_pivot_and_saga_chain/2`, `admit_saga_shapes/2`, `encode_saga_shapes_payload/1`.
- [`AshPPlan.POWL.Verifiers.VerifyPowl2ActionBinding`](../../../lib/ash_pplan/powl/verifiers/verify_powl2_action_binding.ex): `verify/1`, `violations/1`, `verify_binding/2`, `verify_steps/2`, `admit_frontier_step/3`, `strip_g_vault/1`.
- [`AshPPlan.Reactor.Durable.Unwind`](../../../lib/ash_pplan/reactor/durable/unwind.ex): `run/3`, `run_with_receipts/3`, `unwind_segments/3`, `verify_pre_tau_forward_receipt/1`, `build_compensation_receipt/4`.
- [`AshPPlan.POWL.Planner.FixedOd`](../../../lib/ash_pplan/powl/planner/fixed_od.ex): `plan/2`, `verify_branch_sync/1`, `solve_fond/2`, `solve_temporal_stn/2`, `encode_fond_payload/1`, `decode_fond_response/1`, `encode_stn_payload/2`, `decode_stn_response/2`.
- [`AshPPlan.POWL.Planner.Reactive`](../../../lib/ash_pplan/powl/planner/reactive.ex): `plan/2`, `solve_strong/2`, `solve_strong_cyclic/2`, `encode_method_htn_payload/2`, `decode_method_htn_policy/1`.
- [`AshPPlan.POWL.Planner.Guidance`](../../../lib/ash_pplan/powl/planner/guidance.ex): `evaluate/2`, `promote_to_proof/1`, `check_heuristic_quarantine/2`, `encode_lmcut_payload/2`, `decode_lmcut_response/1`.
- [`AshPPlan.Reactor.Replan`](../../../lib/ash_pplan/reactor/replan.ex): `exploit_opcodes/0`, `replan/2`, `exploit_seal/3`, `encode_replan_payload/1`, `decode_replan_response/2`.

## Repo-Wide Guillotines & Verification Scripts

| Script | Code | Scope Enforced |
|---|---|---|
| [`scripts/audit_crypto_hygiene.sh`](../../../scripts/audit_crypto_hygiene.sh) | `0xE820` | `0` active banned-crypto hits (`SHA-256`, `BLAKE3`, `MD5`, `ML-DSA-65`, `ML-KEM-768`, `RSA`, `ECDSA-P256`) repo-wide (CNSA 2.0 FAQ v2.2 profile `0x0014` permits `SHA-384` alongside `SHA-512`, house default `SHA-512`) |
| [`scripts/audit_ambient_clock.sh`](../../../scripts/audit_ambient_clock.sh) | `0xE895` | `0` unguarded `DateTime.utc_now` / `NaiveDateTime.utc_now` / `System.system_time` / `System.os_time` / `:os.timestamp` in `lib/` outside `clock.ex` |
| [`scripts/audit_blank_nodes.sh`](../../../scripts/audit_blank_nodes.sh) | `0xE880` | `rapper -i turtle -o ntriples` `0` blank nodes across all `.ttl` files |
| [`scripts/validate_stage2_rubric.py`](../../../scripts/validate_stage2_rubric.py) | `0xE811` / `0xE812` | `7/7 PASS` (`179,864 B` wafer, `169 <= 192` pages, `36 <= 64` traps, `ggen 26.11.5`, 1-byte drift falsifier) |
| [`scripts/verify_diataxis_coverage.py`](../../../scripts/verify_diataxis_coverage.py) | — | `4/4` docs, `32/32` opcodes, `24/24` Red Witnesses, `0` broken links |

## 2-Pass Latency & `100,000`-Call Soak Ledger (`v26.12.17` vs `v26.12.18`)

Measured in [`test/courts/planlaw_integration_court_test.exs`](../../../test/courts/planlaw_integration_court_test.exs)
against real `priv/wasm/planlaw_wasm.wasm` via `AshPPlan.Planlaw.Engine.call_slice/3`
(`n = 2,000` un-aliased calls per pass):

| Release | Wafer & Pool Mode | Pass | `p50` (us) | `p99` (us) | `p99.9` (us) | `max` (us) | P1/P2 `p99.9` Ratio | Hot-Path Recycles |
|---|---|---|---|---|---|---|---|---|
| `v26.12.17` (baseline) | `792,103 B`, `0x0306`, `max_calls=512` recycle (verifier run) | Pass 1 | `197.38` | — | `386.26` | `461.13` | `150.7x` (`58.22 ms` spike) | `>= 4` |
| `v26.12.17` (baseline) | `792,103 B`, `0x0306`, `max_calls=512` recycle (verifier run) | Pass 2 | `199.46` | — | `58218.26` | `62866.3` | `150.7x` (`58.22 ms` spike) | `>= 4` |
| `v26.12.18` (hardened) | `179,864 B` zero-alloc, `0x0316`, shared module + lock-free `:high` dispatch | Pass 1 | `67.25` | `107.17` | `137.63` | `268.88` | `1.005x` (`<= 1.5x`) | `0` |
| `v26.12.18` (hardened) | `179,864 B` zero-alloc, `0x0316`, shared module + lock-free `:high` dispatch | Pass 2 | `70.46` | `109.04` | `138.38` | `289.17` | `1.005x` (`<= 1.5x`) | `0` |

- **`100,000`-call continuous Wasmex soak (`0x0316`, `pool_size = 4`, `hot_path_worker_recycle = false`)**:
  `total_calls = 100,000`, `pages_before = 676` (`4 * 169`), `pages_after = 676`, `delta_pages = 0` (`0xE90D` guard), `total_recycles = 0`.

<!-- v26.12.18 audit: 2026-12-18 -->
