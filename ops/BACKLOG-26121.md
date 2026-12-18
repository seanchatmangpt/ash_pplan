# v26.12.1 Skeptic Backlog (registered, not yet fixed)

Standing: PARTIAL

Findings from the wave-3 read-only audits (W17 compiler, W18 POWL verifiers, W16 Rust strict JSON).
Each row needs a paired positive test and a falsifier naming the exact reason before it is closed.

## Compiler and DomainAction (W17)

- [x] `lib/ash_pplan/compiler.ex:292-296`: split `:missing_inverse_handler` into `:invalid_inverse`,
  `:inverse_is_plan_step`, and keep the original for a genuinely missing handler.
- [x] `compiler.ex:268-283`: `:shared_inverse_handler` refuses a stateless shared compensator;
  drop it or document why shared identity is unsafe.
- [x] `compiler.ex:122-124`: `validate_opts` ignores unknown keys (`async: false` typo); refuse them.
- [x] `domain_action.ex:24-28`: `authorize?: false` is refused only at run time; refuse at
  compile time in `valid_handler?` with a typed reason.

## POWL verifiers (W18)

- [x] `verify_separability.ex:32,255-264`: NOT A DEFECT. Reactor 1.0.8 itself raises "cannot be found"
  for a dependency on a group-nested step; the verifier refusal is correct and now pinned by
  `test/powl/verify_separability_nested_dep_court_test.exs`.
- [x] `verify_saga_completeness.ex:654-655`: NOT REACHABLE through the DSL: `Reactor.Builder.Compose.compose/5`
  has no clause for a struct child, so only module children reach the verifier.
- [x] `verify_saga_completeness.ex:550-551`: `can?/2` on user modules is unguarded; wrap in rescue.
- [x] `verify_saga_completeness.ex:611-612`: `Dsl.extract_config` on non-POWL children is unguarded.

## Rust/Elixir strict JSON parity (W16)

- [ ] Refusal class differs for `{"a":1,"a":2}garbage` (Rust DuplicateKey vs Elixir bare error).
- [ ] `bank_07_policy.rs:622-625`: duplicate key recovered by parsing an error string; use a side channel.
- [x] `quarantine.ex:3437`: quadratic duplicate check; accumulate in a Map.
- [x] `quarantine.ex:3478`: depth pre-scan lets depth go negative on stray closers.

## Registry

- [ ] `AshPPlan.Capability.normalize/1` yields `file.Write` and `file.write` for two spellings;
  unifying requires a registry-key migration across providers and tests.

## New findings from wave 4

- [ ] `wrappers/ts/fmam.ts:7637,7978-8002`: causality-diode nullifier diverges from the core
  definition (`crates/fmam-core/src/inference_distiller.rs:762-787`: BLAKE3, domain
  `FMAM_DFCM_T5_DIODE_NULLIFIER_V1`, u64-LE length prefixes). The wrapper uses SHA-256, domain
  `FMAM-DFCM-T2-CAUSALITY-DIODE-v1`, u32-BE prefixes. No wafer op exists; route through 0x0501
  with the core preimage layout and add a parity test against `compute_causality_diode_nullifier`.
- [ ] `test/burn_in/ocel_digest_endurance_test.exs:157-167`: the ratio fence's baseline grows with the
  ledger, so it can pass vacuously; `assert stable` (line 137) is tautological. Needs a
  size-fixed baseline store.
- [ ] `test/support/marketplace_sim/web/dashboard_live.ex:76-91`: watcher attaches telemetry after
  mount returns (events between mount and attach are lost; an attach failure is silent). Ack the
  attach to the LiveView with a bounded receive.
- [x] `hosts/js/fmam_host.mjs`: `waferBlake3Hex` accepted a wafer with no `verify()` or raw witness
  (4 sites). Now refuses `REFUSED_WITNESS_INVALID`; falsifier in the `clearing_shell` host test.

## Wave 5 dispatch (2026-12-02)

Standing: UNVERIFIED (no row ticked; each tick waits on coordinator gates after its lane lands).
Lane-to-row pairing follows dispatch order W5-1,2,3,5,6 against the open rows in file order;
the lane number is the coordinator's, files are the ones cited by the row.

| Row (line) | Lane | Owned file(s) | Standing |
|---|---|---|---|
| 30 duplicate-key refusal class, Rust vs Elixir | W5-1 | `otp/lib/fmam_otp/quarantine.ex` | UNVERIFIED |
| 31 duplicate key via error-string parse | W5-2 | `crates/fmam-core/src/bank_07_policy.rs:622-625` | UNVERIFIED |
| 42 causality-diode nullifier parity | W5-3 | `wrappers/ts/fmam.ts`, `wrappers/wrappers.test.mjs` | UNVERIFIED |
| 47 ocel digest endurance ratio fence | W5-5 | `test/burn_in/ocel_digest_endurance_test.exs` | UNVERIFIED |
| 50 dashboard_live telemetry attach ack | W5-6 | `test/support/marketplace_sim/web/dashboard_live.ex` | UNVERIFIED |

Still open with no Wave 5 lane: row 37 (`AshPPlan.Capability.normalize/1` registry-key migration).

## Wave 5 gate findings (2026-12-02)

- [ ] `test/durable/ring_buffer_test.exs:26` "pruning old acknowledged entries" fails in the full
  suite (ap_full8) but passes alone (10/10 twice): the global `:ash_pplan_ring_buffer` ack watermark
  leaks from earlier tests (unmodified file; order-dependent).
- [ ] `test/stress/tokyo_pipeline_stress_test.exs:90` "expected all runs present post-restart"
  failed in ap_full8 (kill-9 cycle; soak `GenServer.call` EXIT killed); not re-run in isolation.
- [x] `CMP-04-missing-handlers-admitted` mutant anchor re-pinned to the post-X1 compiler clause;
  `mutants_core_test.exs` passes.

## v26.12.18 Status Refresh (2026-12-18)

- **Repo test gate (`mix check`)**: GREEN (`2913` passed, `0` failed, `0` skipped, `51` `:external_oracle` excluded: `49` TLC `tla2tools.jar`, `1` Airbus single-file transpiler CLI, `1` external `gcp-marketplace-saas-pack` sync).
- **Non-goal / deferred external items (tracked in `ops/BLOCKED.md`)**:
  - `mix hex.audit`: exit `1` — `32` OSV/EEF advisories across `10` resolved Hex packages (`0` retired deps); `mix.lock` intentionally untouched for `v26.12.18`.
  - `test/courts/providers/` empty on disk — `MANUFACTURE_DRY_RUN=1 ./bin/manufacture` reports `planned: write` for 12 `*_provider_court_test.exs` files while all 19 generated `lib/` and `priv/ggen/generated/protocol-court/` files are unchanged.
  - Missing local `tla2tools.jar` 1.7.4 (`~/.cache/autofde-lab/tla2tools/1.7.4/tla2tools.jar`) and `graphlaw` main CLI.

<!-- v26.12.18 audit: 2026-12-18 — refreshed backlog status with live v26.12.18 observations. -->
