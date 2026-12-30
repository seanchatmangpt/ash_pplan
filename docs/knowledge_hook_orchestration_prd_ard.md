# Knowledge Hook Orchestration — PRD / ARD (Ring 1 `ash_pplan`)

Status: `PARTIAL_ALIVE` target and `UNVERIFIED_TARGET` until exact-head CI. Standing pins keep `ga_eligible = false`, `pushed = false`, and `crypto_mode = "SHA-512-CHAIN-PHASE0"`.

`ash_pplan` is the Ring 1 orchestrator that composes Knowledge Hook capabilities. `graphlaw` and `planlaw` stay bounded to decidable Ring 0 admission and trajectory verification. Ring 2 analytics (`frozen-duckdb`, `ash_r2rml`, CP-SAT) run offline and write only to `G_QUARANTINE`.

## 1. PRD summary

Goal: one fail-closed control plane for validation, inference, temporal aggregation, workflows, semantic UI projection, and offline analytical offload.

Capabilities cover unified hook registration across six disjoint graphs and multi-mode evaluation. The pipeline emits three-valued admission (`ADMIT` / `REFUSE` / `PARTIAL`) and five enforcement modes. The modes are block, annotate, `CONSTRUCT8` repair, Saga rollback, and quarantine. It also supports durable workflow orchestration, isolated analytical offload, and accessible inspection projection.

| CTQ | Metric | Target |
| --- | --- | --- |
| PRD-CTQ-01 | Core evaluation ticks per atomic hook | `<= 8` |
| PRD-CTQ-02 | Mixed-profile / downgraded envelopes | `0` |
| PRD-CTQ-03 | Admitted transitions with valid 768 B receipt | `100%` |
| PRD-CTQ-04 | State mutations outside sole-actuator path | `0` |
| PRD-CTQ-05 | Deadlocks / uncompensated partial faults | `0` / `0` |
| PRD-CTQ-06 | Touch target floor | `48 x 48` CSS px house (`24 x 24` statutory) |
| PRD-CTQ-07 | Admission reads from quarantine | `0` |
| PRD-CTQ-08 | Positive gate : negative control ratio | `1:1` |

## 2. ARD summary

Ring 0 (`graphlaw`, `planlaw`, `#![no_std]`) excludes DuckDB. Ring 1 contains `ash_pplan`, `ash_graphlaw`, `ash_a2a`, and `ash_surface`. Ring 2 runs offline Pro offload under a signed `P28-SIL v3.0` lease with sink `G_QUARANTINE`.

The repository implements `lib/ash_pplan/hooks/` (`Manifest`, `Quarantine`, `PccfV2Gate`, `Enforcement`, `Pipeline`) and `lib/ash_pplan/action/evaluate_hook.ex`. Ontology and manifest artifacts are `priv/ontology/knowledge_hooks.ttl`, `priv/ontology/aporia_resolutions.trig`, and `priv/manifests/hook_dispatch.toml`. Courts and runners are `test/courts/knowledge_hook_court_test.exs`, `test/courts/hook_action_boundary_court_test.exs`, and `bin/hook-court`.

## 3. Traceability and Red Witnesses

| CTQ | Invariant | Code | Witness |
| --- | --- | --- | --- |
| 01 | ARD-INV-03/05 | `0xE20D`, `0xE210`, `0xE304` | `RW-HP-01` 9-triple CONSTRUCT / Ring 0 duckdb |
| 02 | ARD-INV-07 | `0xE820`, `0xE824` | `RW-HP-02` SLH-DSA / SHA-256 in `0x0014` |
| 03 | ARD-INV-09 | `0xE607`, `0xE811` | `RW-HP-03` 1-bit flip in PccfV2 / manifest |
| 04 | ARD-INV-02/08 | `0xE201` | `RW-HP-04` stale CAS epoch |
| 05 | ARD-INV-04 | `0xE302` | `RW-HP-05` uncompensated Saga step |
| 06 | ARD-INV-10 | `STR_LITERAL_FORBIDDEN`, `NORMATIVE_GPU_UI_FORBIDDEN` | `RW-HP-06` `~H""`, WebGPU, `< 24 px` target |
| 07 | ARD-INV-01/06 | `0xE301`, `0xE409` | `RW-HP-07` `dcat:` IRI / quarantine read |
| 08 | ARD-INV-09 | `0xE812` | `RW-HP-08` vacuous / mocked witness |

Wiring status (2026-12-30): `test/courts/knowledge_hook_court_test.exs` wires all eight `RW-HP-01..08` rows as executable ExUnit describes. `bin/hook-court` runs 24 gates under hermetic `env -i`: 10 positive gates and 14 Red Witnesses (`RW-HP-001..RW-HP-014`). The 10 positive gates run `seal`, `static`, `receipts`, `trig`, `registry_parity`, two `glaw rdf parse` checks, two ExUnit courts, and child-VM `mutate_court`. `RW-HP-001..006` verify `0xE811` (`seal`), `STR_LITERAL_FORBIDDEN` (`static`), `0xE811` (`receipts`), `0xE880`/`0xE301` (`trig`), `registry_parity`, and malformed Turtle syntax under `glaw rdf parse`. `RW-HP-007..014` run `RW-HP-01..08` as `env -i` CLI Red Witnesses through `scripts/hook_rw_cli.exs`. `bin/hook-court` also runs `anti-cheat scan` sequentially and records `verifier_script`, integer `pos_passed` and `rw_passed`, and measured `anti_cheat_scan` in `[receipt_meta]`. It validates `$tmp` with `verify_receipt` before atomic rename to `receipts/knowledge_hook_court_phase0.toml`. The authorized Ash boundary is `AshPPlan.Action.EvaluateHook` (`lib/ash_pplan/action/evaluate_hook.ex`). `test/courts/hook_action_boundary_court_test.exs` covers that boundary with positives `P-AB-01..03` and Red Witnesses `RW-AB-01..12`.

## 4. Reconciliation notes (against `~/sjira/rules/graphlaw/refusal_registry.toml`)

- The PRD cites `0xE102` for private-IRI and DCAT refusal. Since D-i 2026-12-13, `0xE301` (`ONTOLOGY_HYGIENE`) absorbs that sense while `0xE102` keeps its ACRD wire-lattice sense. Emitters here use `0xE301`.
- In `~/sjira/rules/graphlaw/refusal_registry.toml`, `0xE301` is `ONTOLOGY_HYGIENE` and `0xE302` is `SHACL_CLOSED_WORLD_VIOLATION` (both `active`, owner `sjira`). Hooks use `0xE302` on uncompensated Saga rollback per §3, alongside `active` `0xE834` (`MISSING_SAGA_COMPENSATOR`, owner `sjira`).
- Hooks emit `0xE20D` (`ERR_HFP2_REASONER_TIMEOUT`, `active`) for `CONSTRUCT8` overflow, alongside `active` `0xE892` (`KAPPA_GATE_PARTIAL_OR_CONSTRUCT8_OVERFLOW`, owner `sjira`).
- All of `0xE201`, `0xE20D`, `0xE210`, `0xE304`, `0xE409`, and `0xE607` are registered `active` in `~/sjira/rules/graphlaw/refusal_registry.toml`. `0xE304` (`RING0_FORBIDDEN_DEPENDENCY`) is owned by `dfcm-conformance-edge`, and the other five are owned by `sjira`. `0xE308` (`DARWIN_APFS_FSYNC_ONLY`, owner `dfcm-conformance-edge`) and `0xE401` (`CNSA2_NSS_CRYPTO_PROFILE_DOWNGRADE`, owner `sjira`) are also registered `active`.
- `0xE605` (`PROOF_BEFORE_NARRATIVE_HOLD`, owner `planlaw`) is `foreign_do_not_emit`. Therefore `RW-HP-08` uses `0xE812` (`VACUOUS_TEST`, `active`, owner `sjira`).
- Registry facts counted from `~/sjira/rules/graphlaw/refusal_registry.toml` total `210` `[[code]]` entries. The sense of `0xE824` is `CRYPTO_PROFILE_MISMATCH_OR_AMBIGUOUS`, and the sense of `0xE101` is `ERR_WIRE_GRAMMAR_INVALID`.
- The superseded `l1bb.wasm` size claims are retired. The authoritative wafer is `priv/wasm/planlaw_wasm.wasm` (`179,864 B`, `0` imports, `11` exports), left untouched.
- On the `v26.12.29` host, `/Users/sac/.local/bin/glaw` (`cli 26.9.1`, `76,599,536 B`) exists. `bin/hook-court` probes it dynamically into `[receipt_meta]` (`glaw_present`, `glaw_path`, `glaw_sha512`). The frozen `0444` manifest `priv/manifests/planlaw_integration.toml` (`v26.12.18`, `git_head_at_seal = 521faf3e...`) keeps `graphlaw_main_cli_status = "MISSING_LOCAL"` and stays immutable (`0xE811` / `0xE812`).
- Declarative aporia resolutions (`AP-01`..`AP-05`) live in `priv/ontology/aporia_resolutions.trig` and `docs/aporia_court_v27_1_1.md`. The TriG file uses RDF 1.2 across `G_TBOX`..`G_VERDICT`, `DCAT = false`, `0` blank nodes, and `<urn:oid:1.3.6.1.4.1.0.20.41.*>` IRIs.
- For Darwin WAL durability (`0xE308`), `Mix.Tasks.Compile.DarwinFullfsync` compiles `c_src/darwin_fullfsync.c` into `_build/<env>/lib/ash_pplan/darwin_fullfsync`. `AshPPlan.Reactor.Durable.Store.Wal.fullfsync_path/1` invokes that helper explicitly. Because the hot `Writer` group-commit path uses `:file.datasync/1` and Linux `O_DIRECT` plus FUA remain unverified, `ga_eligible = false` holds.

## 5. Definition of Done

1. `G_TBOX` pins by SHA-512, `DCAT = false`, and private HTTP IRIs are absent.
2. Ring 0 artifacts remain DuckDB-free.
3. `ash_pplan` stays the sole Ring 1 orchestrator with zero Ash signals.
4. Ring 2 offload writes only to `G_QUARANTINE`.
5. Projected manifests pass seal verification with zero drift.
6. All 24 gates in `bin/hook-court` pass in hermetic `env -i` (`10` positive gates and `14` Red Witnesses `RW-HP-001..RW-HP-014`). The run includes `registry_parity`, `glaw rdf parse`, CLI Red Witnesses `RW-HP-01..08`, child-VM `mutate_court`, and measured `anti-cheat scan`. `bin/hook-court` validates the receipt with `verify_receipt` before atomic rename, while ExUnit courts run `RW-HP-01..08` and `RW-AB-01..12`.
7. One `[receipt_meta]` record (with `verifier_script`, integer `pos_passed` and `rw_passed`, and measured `anti_cheat_scan`) is emitted alongside `[execution_discipline]` and `[aporia_court_summary]`. The receipt contains zero `[projection_seal]`, with `verdict = "DRY_RUN_INTENT_ONLY"`, `ga_eligible = false`, `pushed = false`, and `pre_push_guard = "AUTONOMOUS_PUSH_FORBIDDEN"`.
