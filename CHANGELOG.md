# Changelog

## Unreleased

- Knowledge Hook orchestration surface in progress (`lib/ash_pplan/hooks/`, court runner,
  phase0 receipt). Uncommitted WIP, not yet part of a release.

## 26.12.29 (2026-12-29)

### Highlights & Release Qualifications

- **Release (M5)**: version upgraded to `26.12.29`. BL-007, BL-017 and BL-147 resolved
  (release commit `3ccafe1`).
- **v26.12.22-window work (no separate changelog entry exists for it)**:
  - Airbus Turtle input capped at 1 MiB. `Obbba2026` module and tests added (`81e1166`).
  - `Process.sleep` and `:timer.sleep` removed from the tree. The APFS `fsync` durability
    limit is disclosed in the README Operational Limits (`c582b69`).
  - Eight operational circuit breakers policy added (auto-heal versus the `0xE84A` fiduciary
    boundary) (`95efe49`).
- **FOND and loop hardening**: `AshPPlan.validate_policy/4` clauses guarded against
  AC-CPLX-003 (`7219a51`). The autonomic loop gained a fail-closed stage integer guard
  (`6ef66d8`). The darwin fullfsync path replaced a wildcard `with`/`else` with an explicit
  `case` (`296fe3e`).
- **MirrorSim**: the ext02 compensation context passes `store_module: Ets` (`edbf397`).
- **Durability**: WAL group-commit gained `linger`/`min_batch` options, and the shapes now
  forbid `usesDcat` and private HTTP IRIs (`3d17725`). WAL writer drain-mailbox coalescing
  is bounded to `@batch_frames` (`7e0fa84`). A kill -9 WAL idempotent-replay dedup court
  landed (`c81035b`). Bench `:erlang.term_to_binary/2` now passes `[:deterministic]`
  (`85c6adc`).
- **glaw query migration**: the marketplace sim, statutory gate and pack durable-chaos
  courts moved to `glaw rdf query` (`2145fa8`, `af38b02`, `3e84f6a`).
- **hfp2**: `hfp2_guards.ttl` remapped to a public OID, with shapes falsifiers, RFC and
  IFR rules (`24efee6`).
- **VSM and gates**: `ExecuteS1.run/3` fails closed on a missing `:system_id` (`c2af641`).
  The statutory gate guards the `System.cmd` tuple so `{:error, reason}` stays reachable and
  clears an Elixir 1.20 warning (`285580f`, `ee6c082`). The `0xE550` weekend blackout now
  scopes to the human actor only (`be4e80a`).
- **Hygiene**: 80/20 ERRC file compression and Joe Armstrong hardening (`cda480e`).
  `.gitignore` tightened for local caches, venvs and store artifacts (`930e645`). Atom
  interpolation removed from `burn_cycle_bench` (`6a554d8`). External CDN tags removed from
  test support and bench, with bench standing stamped (`c30b7c3`).
- **Checkpoint**: 12 dirty files saved prior to DfCM consolidation (`42c3ae9`).

## 26.12.18 (2026-12-18)

### Highlights & Release Qualifications

- **Planlaw Ring-0/1 WASM admission bridge (`AshPPlan.Planlaw.*`)**:
  - Pinned pure `wasm32-unknown-unknown` wafer at `priv/wasm/planlaw_wasm.wasm` (`179864` B, 0 imports, 11 exports, SHA-512 `ni:///sha-512;t8OY5UZWyTsaX_awH7cI2mOID4BBM7bOfuS1hhe7Z7G4AYSp3EWfDY8d4805B1CGjJ-QHsYf_NrHOWpPqLNQBA`).
  - Dual-profile runtime adapters: `AshPPlan.Planlaw.Adapter.Wasmex` (excluded under `FMAM_POPCORN=1`) and pure-Elixir `AshPPlan.Planlaw.Adapter.Popcorn`, with `planlaw-slice-v1` codec and fail-closed `0xE605` AoD seal enforcement.
  - Bridge ontology `priv/ontology/planlaw_bridge.ttl` (0 blank nodes, 228 triples) and sealed manifest `priv/manifests/planlaw_integration.toml` (`chmod 0444`, `0xE811` drift refusal).
- **POWL `:tau` AST segmentation & Saga/Action binding**:
  - Added compile-time `AshPPlan.POWL.Transformers.SegmentTauReactor`, `AshPPlan.POWL.Verifiers.VerifyPowl2ActionBinding` (`0xE898`), `AshPPlan.Reactor.Replan`, and `AshPPlan.POWL.Planner.*`.
  - Wired `:tau` clauses through `Verifier`, `Project`, `Reachability`, and `VerifySagaCompleteness`, plus `known_compensators` and `Reactor.Durable.Unwind`.
- **Guillotine closures (`0xE880`, `0xE895`, `0xE820`)**:
  - `scripts/audit_blank_nodes.sh`: 0 blank nodes across 147 `.ttl` files.
  - `scripts/audit_ambient_clock.sh`: 0 unguarded ambient clock calls in `lib/` outside `clock.ex`.
  - `scripts/audit_crypto_hygiene.sh`: 0 active banned-crypto hits repo-wide.
- **Courts & Diataxis documentation**:
  - Added zero-mock court `test/courts/planlaw_integration_court_test.exs` (`RW-APPL-01..14`) and `test/powl/segment_tau_reactor_test.exs`.
  - Added 4-quadrant Diataxis documentation for Planlaw integration verified by `scripts/verify_diataxis_coverage.py` (`4/4` docs, `32/32` opcodes, `24/24` red witnesses, `0` broken links).
  - Markdown sweep (`v26.12.18`): archived dated `docs/{jira,sjira}/`, `docs/{COMBINE-HARDEN-MAP,POST-ARCHIVE-MAP}.md`, `notes/*.md`, `bench/` snapshots, and pre-`v26.12.18` `receipts/*.md`; updated live docs to `v26.12.18`.
- **Deferred (`HORIZON_2_QUARANTINED`)**: sibling path dependencies (`../ex4pm`, `../ash_ex4pm`, `../pm4exunit`), `~/planlaw` / `~/fmam` cross-repo alignment, and missing local `graphlaw` main CLI.

## 26.12.1 (2026-12-02)

### Highlights & Release Qualifications

- **POWL 2.0 Spark extension (`AshPPlan.POWL.Extension`)**: separable Workflow-Net validation and
  reversible Saga enforcement for Reactor and AshPPlan workflows.
  - `AshPPlan.POWL.Verifiers.VerifySeparability` and
    `AshPPlan.POWL.Verifiers.VerifySagaCompleteness` compile-time verifiers.
  - `AshPPlan.POWL.Transformers.GenerateModel` persists `%AshPPlan.POWL.Dsl.Model{}` as `:powl_model`.
  - `AshPPlan.POWL.Info` introspection (`model/1`, `powl_kind/1`, `powl_reversible?/1`, `violations/1`).
- **`AshPPlan.Steps.ReversibleHandler`**: Reactor step pairing a forward handler with an optional
  inverse (`compensate/4` with `:retry_predicate`/`:max_retries`; `undo/4` fails closed with
  `:missing_undo_handler` when no `:inverse` is set).
- **Compiler inverse wiring**: a step `:inverse` compiles to `ReversibleHandler`, with an `async?`
  option (default `false`) and a `:missing_inverse_handler` compile error.
- **`AshPPlan.POWL.Dsl.Check`**: pure `separability/3` and `saga/2` check functions.
- Known: Reactor 1.0.8 undoes oldest-first on failure.

## 26.11.16 (2026-11-17)

### Highlights & Release Qualifications

- **Canonical WorkOrder & Multimodal Intake Ontology (`v26.11.16`)**:
  - Updated `ontology.ttl` (`owl:versionInfo "26.11.16"`) and SHACL shapes (`ontology/shapes.ttl`) with `WorkOrderLifecycle`, `MultimodalIntake`, `ExceptionResolution`, `ThreeMonkeys`, and `p-plan:Variable` input contracts (`nte_cents`, `quote_minutes`, `trade`, `client_id`, `provider_id`, `site_id`, `tenant_id`, `provenance`).
  - Added `AshPPlan.Catalog.InputAdmission` runtime court and `AshPPlan.Providers.GcpPubSub` provider projection.
- **Security & Court Hardening**:
  - Fixed `AshPPlan.CapabilityPack.load/1` to use `String.to_existing_atom/1` instead of `String.to_atom/1`, refusing unknown string values with `{:error, {:unknown_string_value, s}}` without minting atoms.
  - Aligned `bin/gate --fast` exclusion list, `ReleaseContractTest` path dependency assertions (`vendor/reactor_process`, `../pm4exunit`), and hardened FOND/Oban/ExecutionReceipt/Capability test contracts.

## 26.11.10 (2026-11-10)

### Highlights & Release Qualifications

- **Airbus Deliberation & Parity Test Oracle**: bilateral transpilation between
  Airbus PDDL/Unified-Planning and `ash_pplan` RDF/Turtle models
  (`AshPPlan.Airbus.Transpiler` + `AshPPlan.Airbus.Turtle`,
  `lib/ash_pplan/airbus/`), sealed with a 14-case differential parity corpus
  across HTN task expansion, FOND strong-cyclic policies, attractor
  reachability, STNU dynamic controllability, and crash replay recovery.
- **High-Throughput Durability Primitives (80/20 Layer)**:
  - `Store.Wal`: segmented append-only Write-Ahead Log store using binary
    frame wrapping (`length::32, crc32::32, payload`) with atomic index
    hydration and simulated crash recovery.
  - `RingBuffer`: Disruptor-pattern sequence ring buffer, default capacity
    65_536, atomic sequence increment (`run_seq`); solo sub-10µs (p99 9µs).
    The F1 concurrent-writer contention defect (p99 12ms at 8 writers) is
    fixed (LANE-Z5: per-push init hoisted, eviction amortized to every 512th
    push, OTP 26+ `{:decentralized_counters, true}` on the counter table);
    post-fix bench re-run receipted (LANE-F6 min-of-3, 2026-11-07:
    `receipts/lanes/f6-ring-bench.md`; measured 8-writer p50/p95/p99 =
    0/2/3µs quiet-machine best-of-3 — sub-10µs claim now MET at 8 writers,
    full table in `bench/CLAIMS-BASELINE-2026-11-07.md`).
  - `HealthGate`: JPL-grade three-phase pre-actuation verification barrier,
    opt-in wiring at the engine seam.
  - `Checkpointed`: replay fence barrier short-circuiting on cached step
    replay to prevent redundant pre-checks or secondary actuations.
- **Packaging Hardening & Release Isolation**:
  - Pruned out-of-band test qualification corpora
    (`priv/courts/airbus_parity/corpus/`), oracle daemon scripts
    (`bin/airbus-oracle-*`), and internal task journals from the Hex tarball.
  - Reduced release footprint to < 850 KB tarball.
- **Downstream Provider API Stability**:
  - Full compatibility verified with `AshA2A.Providers.PPlan` across
    `Engine.start/3`, `attempt/3`, `signal/5`, and immutable
    content-addressed `AshPPlan.ExecutionReceipt`.
- **Intent-before-effect token**: every durable step attempt mints a
  deterministic intent token (`Key.intent_id/2`,
  `lib/ash_pplan/reactor/durable/run.ex`) and records it insert-or-adopt
  BEFORE the effect runs; a retry re-mints the same token, so a step that
  derives its external idempotency key from
  `context.durable_intent_token` dedupes across replays. Honest boundary:
  a step that ignores the token remains at-least-once — the token makes
  at-most-once *reachable*, it is not enforced for token-ignoring steps.
- **Status qualifications (finalized post-wave; supersedes lane D3's mid-wave
  PARTIAL status)**: the durability primitives above are LANDED and
  court-qualified on the current tree (re-landed from the killed-lane WIP
  snapshot ea21645):
  - Unwind effect-then-mark: `claim_undo/4` takes a volatile leased claim;
    `mark_undone/4` writes `undone_at` only AFTER the undo effect (P1).
    Proof: `test/durable/wal_unwind_semantics_test.exs`,
    `test/durable/unwind_crash_test.exs`.
  - Claim lease on the record: `lease_ms`/`lease_until` persisted at claim;
    nil lease fails closed; optional `renew_claim/4` holder-only CAS
    heartbeat, engine renews pre-/post-run and answers
    `{:error, {:claim_stolen, run_id}}` on takeover (P2).
    Proof: `test/durable/engine_lease_test.exs` +
    conformance laws `claim_persists_lease`/`renew_claim_cas`/
    `missing_lease_fails_closed`/`release_clears_lease`
    (`test/support/durable/store_conformance.ex`).
  - Terminal-signal refusal: `Engine.signal/5` on a terminal run answers
    `{:error, {:run_terminal, status}}`; `:cancelling`/`:unwinding` runs
    still accept handshake signals
    (`lib/ash_pplan/reactor/durable/engine.ex`).
    Proof: `test/durable/engine_terminal_signal_test.exs`.
  - Cancel/unwind record refusal on terminal records (same seam).
    Proof: `test/durable/engine_terminal_signal_test.exs`.
  - WAL integrity policy + conformance 14/14 laws passing for `Store.Wal`
    (the `undo_once` law was regenerated in
    `priv/ggen/ash-pplan-store-conformance-pack/ontology.ttl` to the landed
    effect-then-mark semantics — divergence closed; verified this session:
    `store_conformance_wal_test.exs` 19 tests / 0 failures, exit 0).
    Proof: `test/durable/store_conformance_wal_test.exs`,
    `test/durable/store_wal_integrity_test.exs`.
  - Ring bound: `RingBuffer` default capacity 65_536.
    Proof: `test/durable/ring_buffer_test.exs`.
  - HealthGate three-phase JPL lifecycle, opt-in wiring at the engine seam.
    Proof: `test/durable/health_gate_test.exs`,
    `test/durable/health_gate_wiring_test.exs`.
  - Telemetry emission registry: `AshPPlan.Telemetry.Emit` behaviour + events,
    no-op default impl. Proof: `lib/ash_pplan/telemetry/emit.ex`,
    `lib/ash_pplan/telemetry/emit/`.
  - Replay fence: `Checkpointed` short-circuits cached step replay.
    Proof: `test/durable/chaos/replay_fence_test.exs`.
  - Consume-once signal atomicity: atomic `take_signal` on the store
    behaviour (`lib/ash_pplan/reactor/durable/store.ex`,
    implementations in `store/ets.ex` / `store/dets.ex`) removes the
    consume-then-filter race; FIFO take under the store process. Strict
    law (LANE-W2): a re-take — by any caller, under a different step key,
    or after a killed caller's crash — answers `:none`; the signal is
    consumed exactly once.
    Proof: `test/durable/store_take_signal_test.exs`.
  - Store triod differential coverage.
    Proof: `test/durable/store_triod_test.exs`.
  Boundary decision this release: P-PLAN twins relocated to ash_a2a;
  ash_pplan no longer carries the twin surface (verified: no `Twin` modules
  remain under `lib/`).

### New Modules

- `AshPPlan.POWL.Verifier` + `AshPPlan.POWL.Project` (`lib/ash_pplan/powl/`):
  POWL model verification and projection.
- `AshPPlan.Airbus.Transpiler` + `AshPPlan.Airbus.Turtle`
  (`lib/ash_pplan/airbus/`): bilateral Airbus transpilation with Turtle
  serialization.
- `AshPPlan.Telemetry.Emit` behaviour + `Emit.Event`/`Emit.BufferingEmitter`/
  `Emit.Noop` (`lib/ash_pplan/telemetry/`): fire-and-forget emission seam;
  the default impl is a no-op, so wiring points are inert until a
  broadcaster-backed impl is admitted.
- Durable primitives `HealthGate`/`LeaseMonitor`/`RingBuffer`/`Store.Wal` with
  a measured baseline (`bench/CLAIMS-BASELINE-2026-11-07.md`): ring solo
  sub-10µs (p99 9µs); concurrent-writer contention fixed — 8-writer p50/p95/p99
  = 0/2/3µs (LANE-F6 min-of-3 receipt, `receipts/lanes/f6-ring-bench.md`),
  superseding the earlier UNMET p99-12ms datapoint.

### Breaking Changes

- Receipt digest v2: outcome digests are version-tagged
  `{:ash_pplan_receipt_digest, 2}` (`@digest_version`,
  `lib/ash_pplan/execution_receipt.ex`). No migration: digests are
  within-build evidence, not cross-version identities.
- Authority vocabulary unification across the capability/pack surfaces
  (`AshPPlan.Capability.normalize/1` canonical spelling, registry keys).
- `Config.durable_store_module/0` is fail-closed NOW: it returns
  `{:ok, module} | {:error, %{reason: :durable_store_unconfigured}}`; an
  explicit `nil` is refused rather than silently defaulting to `Store.Ets`,
  and `Reactor.Durable.Run.run/3` surfaces the refusal before any step
  executes (`lib/ash_pplan/config.ex`).
- FSM unwinding semantics: a completion landing on a mid-run `:unwinding`
  record completes it (`st:tr_unwinding_to_completed` in `ontology.ttl`)
  instead of silently `:ended`; settle `{:error, _}` answers are loud typed
  refusals (`{:failed, {:illegal_transition, detail}}`).

### Added (durability + hardening, lanes W1/W5)

- P1 — unwind crash window: `Store.claim_undo/4` now takes a VOLATILE leased
  claim (server state, never persisted) instead of writing `undone_at` at
  claim time; a rollback killed between claim and effect leaves the checkpoint
  standing (the undo re-runs) once the claim lapses or the store restarts.
  New guarded idempotent `mark_undone/4` store callback writes `undone_at`
  only AFTER the undo effect (`Unwind.drive/run_undo`, `Run.mark_undone`,
  `Migration.rekey!` and `compensate_orphans` updated; conformance law
  `undo_once` rewritten to the new semantics).
- P2 — claim lease persists on the record (`lease_ms`/`lease_until` written at
  claim); the ETS leases map and the DETS `{:lease, id}` side-key are deleted.
  `claimable?` and the engine's `held?` read the record; a claimed record with
  a nil lease fails CLOSED. Optional `renew_claim/4` holder-only CAS heartbeat;
  the engine renews pre- and post-run and answers `{:error, {:claim_stolen,
  run_id}}` when the claim was taken over. New conformance laws:
  `claim_persists_lease`, `renew_claim_cas`, `missing_lease_fails_closed`,
  `release_clears_lease`.
- P14 — `st:tr_unwinding_to_completed` transition added to `ontology.ttl`
  (`Status` regenerated): a completion landing on a mid-run `:unwinding`
  record completes it instead of silently `:ended`. `settle({:halted, _})`
  from a rolling-back record routes to `rollback/4` instead of parking the
  rollback, and every settle `{:error, _}` answer is loud: it is logged and
  returned as `{:failed, {:illegal_transition, detail}}` (halted path:
  `{:parked, status}`) with `run/from/to/reason`.

### Added (FOND/StateMachine/Config seams, lane W5)

- `AshPPlan.FOND.Replay.hashable?/1`: total predicate for deterministic-hash
  safety (functions/pids/refs/ports and containers carrying them are
  unhashable); `Replay.build/5` pre-flights `:initial` and `:seed` and refuses
  `{:error, {:unhashable_term, :initial | :seed}}` instead of raising inside
  `:erlang.term_to_binary([:deterministic])`.
- `AshPPlan.StateMachine.possible_next_states/1,2`: upstream ArgumentError for
  an unselected state attribute is contained as a typed
  `{:error, %{reason: :state_not_selected}}` refusal at both arities.
- P19 hardening seams: `Config.digest_module/0` raises on an explicit `nil`
  (no silent SHA256 fallback); `Config.durable_store_module/0` returns tagged
  `{:ok, module} | {:error, %{reason: :durable_store_unconfigured}}` and
  `Reactor.Durable.Run.run/3` surfaces the refusal before any step executes;
  `Config.durable_halt_timeout/0` and `standing_flight_timeout_ms/0` raise
  ArgumentError on non-pos-integer values; `Reactor.Durable.Run.run/3`
  validates `:halt_timeout`/`:max_concurrency` opts at the seam.

### Changed

- Provider property qualification (B10-D1 law,
  `lib/ash_pplan/providers/resolver.ex`): a *namespaced annotation property*
  (binary containing `:` — curie form such as `powl:id=a`, emitted per-step by
  `AshPPlan.POWL.Project`) qualifies by construction as provenance metadata
  and is carried through to the realization; execution properties (atom or
  plain binary) still require strict membership in the provider's static
  `properties/0`. Genuine refusals never weaken: an undeclared required
  execution property still refuses `missing_properties`, and a provider
  declaring a conflicting static set refuses the same way. Registry court
  passing (13/0).
- `AshPPlan.CapabilityPack.load/1`: empty keyword list refuses typed instead
  of raising `hd([])`; string keys/values convert via a lowercase-identifier
  allowlist plus `String.to_existing_atom/1` — hostile strings refuse with
  `{:unknown_string_value, s}` and no atom is minted.
- `AshPPlan.StateMachine` `from/to` list expansion uses flat-map semantics:
  `[:*, :legacy]` is the wildcard universe plus `:legacy` (wildcard no longer
  eclipses explicit states). `state_always_selected?` is version-gated on
  `ash_state_machine` >= 0.2.14. The `policy_preflight?` probe counts
  ValidNextState checks in nested policy groups and behind bypasses.
- `AshPPlan.Capability.normalize/1` canonicalizes the family segment
  (`Macro.underscore/1`): `:"File.Write"`, `"File.Write"` and `"file.write"`
  all normalize to `"file.write"` — one canonical spelling for registry keys
  and pack comparisons.
- Oban batching descriptor: `%AshOban.Chunks{}` surfaces only when
  `AshOban.Info.pro?/0` holds; without Pro the descriptor is nil.
- `SubjectGuard.preserve/2` is total: a non-map candidate refuses with
  `:missing_subject` instead of raising FunctionClauseError.

### Known Issues (open)

- `Store.Wal` does not implement the optional `snapshot/2` callback
  (`@optional_callbacks snapshot: 2` in
  `lib/ash_pplan/reactor/durable/store.ex`).
- TLC jar absent from the default environment: the TLC court is a named skip
  unless `ASH_PPLAN_REQUIRE_TLC=1` (`test/durable/tla_court_test.exs`) —
  skip-loud, never a faked pass.

## 26.10.8-1 - 2026-10-08

### Fixed

- Post-tag version fix-forward (tag v26.10.8 stays at a39971f): mix.exs and all
  version companions aligned to 26.10.8-1 — test/ash_pplan_test.exs hardcoded
  pin, ontology.ttl `owl:versionInfo` (plus ash-pplan-pack and
  ash-pplan-workflow-pack mirrors), ecosystem.lock.toml `release` line.
- Vendor re-pin to marketplace v26.10.8 (a39971f): marketplace moved
  ba21c22a -> 29c57908 on `feat/aaif-gcp-roadmap-v26.10.5` (fast-forward);
  `sync.sh` `rt_expected_sha` re-pinned with a dated re-pin receipt,
  `PACKS.lock.json`/`provenance.ttl` regenerated (vendored bytes identical),
  `pack_gate_witness_court_test.exs` `@pinned_marketplace_sha` re-pinned;
  `verify_lock.sh` OK (9 packs). Documented in
  `docs/diataxis/reference/vendor-pinning.md`.

## 26.10.7 - 2026-10-07

### Fixed

- Version companions aligned with the mix.exs 26.10.7 bump (W650j, gate card
  w984cx2-pplan-gates.md): hardcoded test version pin
  (test/ash_pplan_test.exs), ontology.ttl `owl:versionInfo`, producer-lock
  `release` line (ecosystem.lock.toml).

## 26.10.3 - 2026-10-03 (unreleased additions)

### Added

- Case-study layer: canonical worked examples under `docs/case-studies/`, referenced
  from the README with the honesty contract (numbers cite receipts under `receipts/`;
  reproduction via `bin/case-study`); receipt line pending `bin/case-study` execution.
- Hardening test suites: `test/hardening/` (capability-policy and compiler/Oban hardening
  courts), `test/durable/{error_path,ledger_ocel,store}_hardening_test.exs`,
  `test/fond/fond_harden_h4_test.exs`, and `test/fond/fond_horizon_burn_test.exs`.
- Tokyo-depeg scenario courts and runner, test-only: the five stage courts under
  `test/tokyo_depeg/` (identity/fencing, envelope, conformance/alignment, actuation boundary,
  revocation receipt, hardening) backed by the `test/support/tokyo_depeg/` corpus (canonical
  JCS canonicalizer, alignment, affidavit, refusals, revocation support, generated stages);
  `docs/diataxis/explanation/tokyo-depeg-burn-in.md` and
  `docs/diataxis/how-to/run-the-tokyo-burn-in.md`.
- Bench/burn-in/stress artifacts: `bench/hot_paths_bench.exs`,
  `bench/standing_closure_bench.exs`, `bench/store_scaling.exs`,
  `bench/tdb_burn_in_bench.exs`, `bench/tokyo_stage_costs.exs` (plus their raw JSON results and
  baseline notes), `bench/README.md`, and the `bin/bench` entry point.
- Standing receipt cache: `AshPPlan.Standing.receipt_cached/2` and the
  `AshPPlan.Standing.Cached` LRU cache (eviction-lock serialized bound, exact
  256/256 under storm), with single-flight cold fills — concurrent same-key
  callers share one compute via `await_flight/4` claims with bounded extension
  and dead-holder takeover — giving a 188.9x hit-path speedup on that probe
  (`bench/standing_receipt_cache_probe.exs`); the post-chain-digest-fix
  scaling courts give the honest end-to-end hit speedups of 14.6-29.1x
  across cache sizes, superseding the stale ~2100-2200x pre-chain-fix
  scaling figures (addendum in
  `bench/STANDING-CLOSURE-BASELINE-2026-10-03.md`).
- Post-archive fuzz courts (P2): `test/hardening/compiler_options_matrix_test.exs`
  (compiler partial-eval options matrix), `test/hardening/state_machine_charts_fuzz_test.exs`
  (invalid chart terms), `test/hardening/authority_ceiling_fuzz_test.exs`
  (`AuthorityCeiling.admit/1` non-member atoms), `test/hardening/sa2a_replay_fuzz_test.exs`
  (malformed bundles, truncated chains), and `test/hardening/policy_offers_fuzz_test.exs`
  (`Fond.PolicySupervisor.Offers` under kill/timeout).
- Merkle-style receipt identity (P3): `AshPPlan.Standing.Cached` identity is now a
  domain-tagged sha256 over non-event fields + one sha256 leaf per evidence event
  (`term_to_binary` per event), with a bounded memoized leaf table so repeated identities
  over an append-only evidence ledger do not re-serialize unchanged events; cached vs raw
  receipts stay byte-identical (identity tag `ash-pplan-standing-identity-v2`).
- OCEL export perf + concurrency court (P4): `LedgerOCEL.export/3` sorts standing once and
  takes `max_seq` from the sorted tail (no second full pass), and
  `test/stress/ocel_export_kill_test.exs` grows a mixed read/write concurrency court
  (4 writers x 250 writes, 8 readers exporting during checkpoint writes, mid-flight kill,
  acked-prefix stability post-reopen) with per-export digest of a consistent prefix snapshot.
- DSL verifier court (P6): `test/workflow/dsl_verifiers_court_test.exs` — targeted refusals
  for unresolvable outcome refs, dependency cycles, unparseable capabilities, duplicate ids,
  and transformer output invariants; includes the documented-vs-implemented finding that
  `OutcomeClosure`'s moduledoc claimed "closure under the dependency relation" with no DSL
  referent — the moduledoc was corrected to the real closure property
  (`terminal_outcomes ⊆ outcomes`, enforced by `Model.validate/1`).
- Coverage index (P7): `docs/archive/coverage-index-2026-10-03.md` — re-scan of the P7 module→test
  gap on the post-rename tree (138 lib modules; 43 name-matched, 92 of 95 remainder covered by
  identified courts, 3 uncovered), superseding the map's stale "34 modules" figure.
- Fuzz courts: `test/hardening/control_plane_fuzz_test.exs` (garbage inputs
  over the composed control-plane view) and
  `test/hardening/receipts_fuzz_test.exs` (garbage reactors digested via
  `safe_intermediate_results/1`; `ReleaseReceipt` head refusals typed).
- Stress/burn-in suites: `test/stress/standing_churn_test.exs`,
  `test/stress/chain_seal_storm_test.exs`,
  `test/stress/sa2a_propose_isolation_test.exs`, and the ledger/OCEL endurance
  hardening (`test/durable/ledger_ocel_hardening_test.exs`), alongside the
  DETS burn-in, engine-cancel, FOND-propose, and multi-store storm tests.
- Compiler cost curve and burn-cycle baselines: `bench/compiler_cost_curve.exs`
  + `bench/COMPILER-BASELINE-2026-10-03.md`, `bench/burn_cycle_bench.exs` +
  `bench/BASELINE-2026-10-03.md`, and the standing-closure baseline refresh
  (`bench/STANDING-CLOSURE-BASELINE-2026-10-03.md`).
- Diataxis explanation page: `docs/diataxis/explanation/cross-repo-vocabulary.md`.
- Verdict notes: `notes/ferroplan-fond-verdict-2026-10-03.md` and
  `notes/sa2a-adapter-verdict-2026-10-03.md`.

### Fixed

- `Store.Dets` concurrent-open race: a node-local path lock refuses a second open of the same
  DETS file with `{:error, {:path_in_use, path}}` (DETS itself permits double opens); the lock
  table is owned by an unlinked daemon so its creator's death can no longer silently release
  every held lock, a dead owner's lock is taken over, and a failed open no longer traps exits
  into the caller; a takeover also purges the stale owner entry before re-inserting,
  so a takeover loop cannot livelock on the dead lock record.
- `Durable.Engine.signal/5` orphan-signal refusal: a signal for a run that does not exist
  (including non-binary run ids) returns `{:error, :no_such_run}` instead of storing an
  unconsumable row forever.
- `unwind_blocked -> unwind_blocked` is now a legal self-transition (a second failed rollback
  records its fresh error over the stale one), updated in `Status`, `priv/tla/durable/transitions.exs`
  and the durable-tla pack ontology (TLA surface regenerated).
- Standing/Ladder typed refusals: non-map runs, malformed events/gates, missing
  attributes/selection lookups, and unknown ladder layers are typed errors
  (`STL_malformed_run`, `R_unknown_layer`, `R_missing_identity`, `{:malformed_event, _}`,
  `{:malformed_gate, _}`) instead of crashes; selection lookup never synthesizes atoms from
  event data.
- Typed refusals at the control-plane boundaries: `Oban.describe_resource/activations/
  capabilities/fetch_activation` and `Providers.Resolver.resolve/3` return typed errors for
  non-atom resources and non-map requirements (with a raised `qualify/2` demoting the provider
  to a rejected candidate); `CapabilityPack.load/1` refuses bare lists and non-string keys
  instead of raising; `Compiler` refuses empty-string step IRIs; `FOND.Counterexample` classifies
  malformed validator refusals.
- `PolicySwitch.sweep/4` clause grouping: argument validation moved ahead of the sweep so a
  bad `:modes`/`:horizon` opt is a typed refusal at `select/3`, not a crash inside the reduce.
- `PolicySwitch` exhaustion law: a sweep that exhausts at exactly the horizon returns the
  typed `{:error, {:horizon_exceeded, k, witness}}` shape from `FOND.PolicySupervisor.observe/3`
  (the supervisor may be born exhausted; the sweep surfaces the same shape) instead of a bare
  `:no_admitted_policy`.
- `ControlPlane.describe/1` typed refusals: non-atom (and nil) resources return
  `{:error, %{reason: :invalid_resource, resource: resource}}` instead of crashing inside the
  composed `StateMachine`/`Oban` surface assembly.
- DETS wedge fix (`Store.Dets`): sync-on-write-only (reads no longer pay a
  full-table `:dets.sync`), a 60s bounded-call timeout that converts a wedged
  server into a typed refusal instead of an `:infinity` hang, and signal
  lookups pushed down into DETS match specs (`sigs/2` map-pattern filter
  instead of O(total-signal) post-filtering). Kill-storm soak: 0 wedges across
  4 runs vs ~70 wedges/run on the pre-fix baseline
  (`lib/ash_pplan/reactor/durable/store/dets.ex`,
  `test/stress/checkpoint_burst_kill_test.exs`); the wedge regression court
  `test/hardening/dets_read_no_sync_test.exs` pins the 8-msg read AST set, the
  bounded-call contract, and write durability post-kill (11 tests).
- Repair-aware DETS reopen retry (`Store.Dets`): a kill mid-sync leaves the
  DETS header mid-repair, so an immediate reopen transiently fails; opens now
  retry with bounded backoff (`@repair_retries` x `@repair_backoff_ms` <=
  750ms, inside the burn-in's 10s reopen window) instead of surfacing the
  transient failure to the caller (`lib/ash_pplan/reactor/durable/store/dets.ex`,
  `test/hardening/dets_reopen_retry_test.exs`).
- Burn-in loop base-case fix (test-only): the witnessed "dets hang" was a missing cycle
  guard in the burn-in test loop, not a lib defect; the loop now bottoms out and the
  DETS burn-in runs 12/12 on the canonical build.
- Tokyo canonicalizer guards: JCS canonicalization raises a typed error on `Infinity`/
  `-Infinity` and refuses distinct-map-key collisions instead of emitting ambiguous JSON.
- OCEL export no longer crashes the whole export on attribute values with no `String.Chars`
  protocol (falls back to `inspect/1`).
- `StateMachine.describe_resource/1` no longer leaks wildcard actions into `wildcard_states`
  normalization, and refuses non-atom resources with a typed error instead of crashing.
- Workflow projection typed refusals: `Workflow.Model`, `Workflow.Project.HDDL`, and the
  Reactor projection return typed errors for malformed inputs instead of raising.
- Providers: `Providers.Qualify` and the registry return typed refusals for non-conforming
  providers/candidates; Oban activations refuse non-atom subjects with a typed error.
- Pack provenance (manufacture gate): the `ash-pplan-pack` and `ash-pplan-workflow-pack`
  root `ontology.ttl` entries were symlinks escaping the pack root, which ggen_igniter
  >= 26.10.1 refuses; both are now real files with `GENERATED-PROVENANCE` headers,
  matching the other packs' convention (`test/release_contract_test.exs` asserts
  provenance-stamped real files).
- `ExecutionReceipt.digest/1` clause order: the catch-all clause shadowed
  `{:halted, reactor}`, so halts were digested as `{:unknown, inspect(...)}` instead of
  over the halt state plus completed step results; the specific clause now precedes the
  catch-all and halts digest their actual substance.

### Changed

- The `generated/` folder is eliminated: ggen-manufactured modules are first-class at natural
  paths (`AshPPlan.Catalog.Projection`/`Catalog.Plan`, `Workflow.CapabilityCatalog`,
  `Providers.Index`, `Providers.*`, `Examples.*`); the manufacture pipeline is retargeted to
  those paths; the `AshPPlan.Generated` namespace is removed.
- TokyoDepeg is a test-only scenario: the corpus and courts live under `test/support/tokyo_depeg/`
  and `test/tokyo_depeg/`, outside the shippable `lib/` surface.

## 26.10.3 - 2026-10-03

### Added

- Standing ladder: `AshPPlan.Standing.Ladder` and the standing-pack law gates as inverted
  `verify/` companions (`verify/080_ladder_no_skipped_states.unbound.rq`,
  `verify/130_seal_once.unbound.rq`, `verify/140_parent_hash_closure.unbound.rq` -- zero rows is
  the pass condition, per ggen_igniter's gates/-vs-verify/ convention; the three
  violations-naming queries cannot pass under gates/' >= 1-row law) with per-pack `verify/`
  SPARQL gate + cardinality
  surfaces for all five ggen packs (workflow, standing, durable-chaos, durable-tla, store-conformance),
  wired into `bin/gate` and CI.
- ggen verification surface: `bin/ggen-verify`, `bin/ggen-replay-court` (fail-closed replay court
  wrapper), `bin/ggen-engine-report` (+ parse helper), `bin/ggen-doctor`; `ggen.toml` engine
  configuration.
- Diataxis documentation set under `docs/diataxis/` (how-to: run the ggen gates, adopt a
  marketplace pack; explanation: standing receipts and the ladder, process evidence and OCEL)
  plus `docs/diataxis/reference/public-api.md`.
- Chicago-school adoption: `AshPPlan.Test.Chicago` helpers (`sabotage_source!/3`,
  `assert_detected!/4`) and 5 sabotage courts pinning `Engine.wake/3` honesty,
  `Store.Dets` fail-closed/hard-kill/CAS behavior, and recipe-level regeneration detection.
- Release-prep receipts: calver policy audit, dependency-pin consistency, publish matrix and
  readiness audit, ex4pm triage (`receipts/*-2026-10-01.md`).

### Fixed

- Dependency modernization: `ash_ex4pm` moves from a pinned git ref to Hex (`>= 26.10.0`;
  resolves 26.10.2) and `ex4pm` moves to `~> 26.10` (resolves 26.10.1); the `ex4pm`
  `override: true` is gone — ash_ex4pm 26.10.x declares a compatible ex4pm requirement.
  Release-contract tests and ecosystem.lock.toml audit the hex floor instead of the git ref.
- ggen finding documented (ggen untouched): inline `VALUES` joins are silently
  vacuous under the pure-Elixir `sparql` engine (`GgenIgniter.Query.run/2`
  hardwires it), mis-scoped when joined to a BGP, and crash on
  `FILTER NOT EXISTS` + `VALUES` (witnessed 2026-10-02). The `verify/`
  companions added above are `VALUES`-free by construction.
- Manufacture repair: the mutation court is marker-based and self-healing (a killed run can no
  longer perpetuate a contaminated baseline; a script refusal over a hand edit is an admissible
  pass and a silent surviving hand edit is the only failure); the canonical-regeneration test is
  bounded at 15 minutes; per-court mutation targets are deterministic; run-unique scratch roots
  end cross-suite lock contention; template sort tiebreaks completed for byte-stable regeneration.

## 26.10.1 - 2026-10-01

### Added

- Semantic workflow framework: `AshPPlan.Workflow` (Spark DSL), canonical `Workflow.Model` with a content-addressed `Workflow.Subject` and explicit cross-projection correspondence, typed `AshPPlan.Capability`, one `AshPPlan.Provider` behaviour, `AshPPlan.Realization`, `Providers.Registry`/`Resolver` (qualify, seal a failed provider, typed refusal), and the lifecycle API `plan/resolve/run/resume/observe/inspect/explain/validate` (`AshPPlan.Workflow.Runtime`).
- Projections of one model: P-PLAN, HDDL (render/parse), FOND, Reactor; `AshPPlan.Reactor` identity/evidence middleware and dynamic-step inheritance.
- Generation-first: workflow pack `priv/ggen/ash-pplan-workflow-pack` (11 SPARQL gates, templates) generates the capability catalog, 16 providers, provider index, workflow models, HDDL files and 18 court tests from `ontology.ttl` via `bin/manufacture-workflow`. 36 capabilities, UltraCode and file_release reference workflows.
- Courts: same-subject (all four projections), regeneration, capability independence, provider failure, reactor fidelity, HDDL, FOND, dynamic inheritance, durability, evidence, authority, facade purity.
- Dependencies: reactor_req, reactor_file, reactor_process (vendored in `vendor/`, upstream pins `reactor == 1.0.6`); ash_oban 0.9.0.

- Native durable ledger engine `AshPPlan.Reactor.Durable.*`: `Engine` (start/attempt/signal/wake/cancel/runnable), `Run`, `Unwind`, `Checkpointed`, `Middleware`, `Verifier`, `Key`, `Status`, `Clock`, `Store` behaviour with `Store.Ets` (single node, non-persistent), `Testing` helpers. Design derived from mbuhot/magma (MIT per its mix.exs); see `docs/NOTICE.md`.
- `Durable.Store.Dets`: persistent single-node store (one DETS file, synced after every mutation); `Store.Ets` and `Store.Dets` share one generated conformance suite (`bin/manufacture-store-conformance`, pack `ash-pplan-store-conformance-pack`).
- Chaos, TLA+/TLC and status-conformance courts for the durable protocol, generated from the ontology (`bin/manufacture-durable-chaos`, `bin/manufacture-durable-tla`, `priv/tla/durable/**`).
- `Durable.PolicyDriver` (FOND policy consulted per observed outcome, admitted before use), `Durable.Counterfactual.replay/3` (scratch-store replay with one change), `Durable.Migration.plan/3` and `apply/4` (task correspondence for parked or pending runs).
- `AshPPlan.Standing`: PlanCorrect, ExecutionCorrect and ObservedConsequenceCorrect verdicts and a five-field receipt (`bin/manufacture-standing`).
- `docs/NOTICE.md`, README quickstart and limits, `bin/gate` and CI run every manufacture script and verify the generated directories are unchanged.
- Durable steps `Steps.Await`, `Steps.Poll`, `Steps.Dispatch`; `Workflow.Dispatch` capability family and durable adapter for event/state await and `Scheduling.Deferred`.
- Process-evidence rail: `AshPPlan.ProcessEvidence` (behaviour + `Event`) turns an `AshPPlan.ExecutionReceipt` and its subject into `task_attempted`/`task_succeeded`/`task_failed` events and exports pure OCEL 2.0 JSON (`objectTypes`/`eventTypes`/`objects`/`events`); the guarded `ProcessEvidence.AshEx4pm` adapter builds the `AshEx4pm` envelope and validates/ingests it through `Ex4pm.OCEL.validate_envelope/1`/`Ex4pm.Stream.Ingest.ingest_envelope/2` when the deps are loaded. `ex4pm`/`ash_ex4pm` are dev/test-only dependencies until published.

### Removed

- `AshPPlan.Continuation` and `capture_continuation`/`restore_continuation`/`resume_continuation`.
- `ash_durable_reactor` dependency.
- FOND runtime and supervision stubs; `policy_closure` stubs.
- Local `Durability.Checkpoint` and `Scheduling.Wakeup` adapters (superseded by the durable adapter).
- AshOban `Schedule` step.
- `capture_restore_resume` facade and legacy `Providers` modules.

### Changed

- Folds the unreleased 26.9.30 notes into this release.
- Source split: `lib/` holds only pplan machinery and generic vocabulary (App-Purity law); examples and fixtures live in `test/support`. Reactor names appear only under `lib/ash_pplan/reactor/**`.
- Delivery is at-least-once with idempotency keys; definition changes for in-flight runs go through `Durable.Migration`, there is no implicit versioning.
- Dependencies: `ex4pm` Hex 26.9.30 (override), `ash_ex4pm` pinned git, `stream_data`, `bb_reactor`, `bandit`, `plug`, optional `opentelemetry_api`; `ash_durable_reactor` removed; the only path dependency is in-repo `vendor/reactor_process` (dev/test).
- Release standing: CI has not been run for this version and the ecosystem digest is UNKNOWN.
- `TaskShape` requires an `ap:authorityCeiling`; ceilings above `construct` (`do`) remain inadmissible.

## 26.9.8 - 2026-09-28

### Security

- The `ash` requirement is now `~> 3.33 and >= 3.33.11`, excluding EEF-CVE-2026-93477 and EEF-CVE-2026-86338. The lock resolves patched `mint` (EEF-CVE-2026-82672) and `igniter` (EEF-CVE-2026-82584). `mix hex.audit` is a CI and release gate.
- `AshPPlan.Action.Run` accepts server-side `handlers:` and a `plans:` allowlist. With `handlers:` configured, a caller-supplied `:handlers` argument, which would let an API caller choose which step modules run, is refused.
- Continuations accept an optional `integrity_key:`: an HMAC-SHA256 over the envelope identity is verified in constant time before decoding. Unkeyed digests are documented as content addressing, not tamper resistance.
- The ETF codec re-applies its portability check on decode, so a forged payload carrying closures, pids, ports or references is refused.

### CI

- Eliminated: the serial `needs` chain (Elixir work no longer waits on a Docker pull), inline Python in the workflow (`bin/observe-ontology`), and drift between local and CI (`bin/gate` runs the same steps and reports what it could not run as `SKIP`).
- Reduced: cold builds (`deps` and `_build` cache keyed on the lock and toolchain), unbounded jobs (`timeout-minutes` everywhere), and mutable action tags (every third-party action pinned to a full commit SHA; checkout no longer persists credentials).
- Raised: the declared Elixir floor (1.17) is now tested, not assumed; `mix deps.get --check-locked` and `mix deps.unlock --check-unused` refuse a stale or unused lock; `version-type: strict` toolchains.
- Created: a single `release-gate` aggregate check (runs under `always()`, passes only if every job succeeded) to require in branch protection; a weekly scheduled run so live advisories surface off-PR; Dependabot for `mix` and `github-actions`; `workflow_dispatch`; and executable falsifiers in `release_contract_test.exs` for SHA pinning, job timeouts, read-only token, the aggregate gate, the Elixir floor, lock checks, the schedule and Dependabot coverage.

### Added

- `AshPPlan.FrontierEvidence.from_control_plane/3`: deterministic `frontier-evidence/v1` projection of already-resolved control-plane descriptors and FOND validation results into a content-addressed (`sha256:` `artifact_hash`) evidence envelope with a `CONSTRUCT` authority ceiling, for a downstream admission court; it refuses nothing and actuates nothing (merged in 7d9caad).
- FOND policy synthesis and TLA+ projection: strong/strong-cyclic `AshPPlan.synthesize_policy/3` with the `AshPPlan.FOND.Synthesis.solvable_states/2` winning region, render-only `AshPPlan.FOND.to_tla/4` (TLA+ module + TLC config), and the differential courts — pinned TLC 1.7.4 and a JVM-free TLA+-text reader — that must agree with `validate_policy/4` on the corpus (merged in 4e8a713).
- `AshPPlan.FOND.Synthesis`: strong and strong-cyclic policy synthesis (PR #7).
- Descriptor-first AshStateMachine and AshOban projections and `AshPPlan.ControlPlane` (PR #4).
- `AshPPlan.FOND.check/1`, and `:ignored_policy_states` in policy validation reports.
- AshStateMachine capabilities split into `supported` (upstream) and `configured` (this resource) facts.
- AshOban activations expose `active?`, `resolved_actor_persister` and `resolved_list_tenants`.
- `AshPPlan.Action.Run.Refusal` typed errors and the `allow_halt?:` option.

### Fixed

- Continuations could not capture any real halted compiled Reactor (its plan graph holds external funs and each step a `make_ref/0`), and resume failed with missing inputs. The compiler now binds deterministic step refs, the codec admits exported external funs, and resume passes the original inputs. Envelope schema is now version 2 with length-prefixed identity; version 1 envelopes are refused.
- `AshPPlan.Action.Run` returned `{:ok, _}` for failed Reactor outcomes, so Ash did not roll back. Failures now return `{:error, _}`, halts are refused unless admitted, and Reactor runs synchronously inside a transaction.
- StateMachine capabilities were hard-coded true; they are now derived from the resource's transitions, changes, policies and preparations.
- Paused/deleted AshOban triggers granted live capabilities; `stable_scheduler_identity?` was vacuously true without triggers; actor persistence and tenant fan-out ignored AshOban's runtime fallbacks; `{:snooze, period}` tuples and `:discard` results were classified as unknown.
- `construct_trigger/3` accepted foreign triggers and raised on non-Ash structs.
- `possible_next_states/2` confused an action named `:all` with "every action".
- FOND: non-list goals raised; hand-built domains with empty outcome lists were "solved"; policies keyed on states outside the domain were approved and entries the policy never follows were silently approved (they are now reported as `ignored_policy_states`); state-machine goals outside the lifecycle became phantom states; outcome normalization depended on the spelling of `1` vs `1.0`.
- FOND validation and synthesis were quadratic; a 4k-state chain drops from ~4.8s to ~20ms.
- `ExecutionReceipt.to_rdf/1` could emit multi-line triples from control characters in run identities.
- `execute/5`, `compile_spec/2` and `restore/3` raised on malformed input instead of returning typed refusals; non-keyword handler options were admitted.

## 26.9.7 - 2026-09-06

### Added

- ggen_igniter-manufactured P-PLAN plan catalog with step topology and variable flow.
- `AshPPlan.Compiler` projection from admitted semantic plans into `Reactor.Builder` graphs.
- Fail-closed compiler refusals for malformed plans, duplicate steps, dangling predecessors, missing/invalid handlers, cycles, and excessive terminal fan-out.
- Multi-terminal plan result collection without introducing another workflow runtime.
- PROV-style, content-addressed `AshPPlan.ExecutionReceipt` observations for succeeded, halted, and failed Reactor outcomes.
- Public `plans/0`, `plan/1`, `compile_plan/2`, and `execute/5` APIs.
- Independent ggen-ecosystem ontology qualification for the expanded semantic execution profile.
- Executable SHACL conformance gate (`./bin/conform`) over `ontology/shapes.ttl`, wired into CI.
- `./bin/conform-falsify`, which proves the conformance profile refuses thirteen real counterexamples rather than passing vacuously.
- SHACL coverage for P-PLAN plan/step/variable topology, projection order and source-term uniqueness, cross-plan predecessors and self-precedence.
- `AshPPlan.ReleaseReceipt` and `./bin/receipt`: content-addressed, compile-time evidence for an exact release head. This supplies the evidence the `observe` and `receipt` tasks in `planning/ash_pplan_v26_9_6.hddl` produce; the `released` predicate those tasks depend on still requires an actual publish, which this release does not perform.
- Package build gate (`mix hex.build`) on the exact release head.
- Executable falsifiers for every reachable compiler refusal reason, every receipt status, digest content-addressing, and multi-predecessor precedence. The three refusals that wrap `Reactor.Builder` failures remain defensive and unfalsified.
- `AshPPlan.predecessor_results/2`: a step can now read its P-PLAN predecessors' results, keyed by predecessor step IRI.
- `AshPPlan.ExecutionReceipt.to_rdf/1`: PROV-O N-Triples projection using the `ap:runIdentifier`, `ap:executionStatus` and `ap:resultDigest` properties the ontology already declared.
- `./bin/verify-package`, which compiles the built package from its own contents.
- `:too_many_predecessors` and `:reserved_context_keys` compiler refusals.

### Fixed

- `ontology/shapes.ttl` admitted only `reuse` and `gap`, so the ontology did not conform to its own profile once `extension` projections were added. The profile was never executed, so nothing detected it.
- The manufacture regeneration test wrote outside the authorized project root and was refused by `ggen_igniter`, failing CI.
- `AshPPlan.version/0` duplicated the version literal instead of deriving it from `mix.exs`.
- `mix check` had no CLI environment, so the release gate's central step refused in `:dev` and ran zero tests.
- `p-plan:isPrecededBy` was projected onto Reactor's `:_` convention, which Reactor drops before invoking the step, so precedence conveyed ordering but no result. Predecessor results are now bound to named, bounded arguments.
- `:run_id` was popped out of the Reactor run options, so Reactor minted an unrelated run identity and its telemetry described a different run than the receipt did.
- A failed outcome was digested over the error term, which embeds a `make_ref/0` reference and a stacktrace, so the same failure produced different digests on every run.
- Handler admission used `function_exported?/3` where Reactor uses a behaviour check, so the compiler could admit a handler `Reactor.Builder` then refused.
- A caller-supplied `:ash_pplan` context key silently replaced the compiler's step metadata, because Reactor merges the run context over the step context. It is now refused.
- `ecosystem.lock.toml` is a compile-time input of `AshPPlan.ReleaseReceipt` but was absent from the package `files:` list, so the published package would not compile.
- `ap:runIdentifier`, `ap:executionStatus` and `ap:resultDigest` were declared in the ontology and projected nowhere.

## 26.9.6 - 2026-09-06

### Added

- P-PLAN/PROV-O-first canonical ontology and SHACL profile.
- ggen_igniter pack that manufactures the projection catalog from the canonical ontology.
- Thin `AshPPlan` execution/convenience surface over existing Reactor semantics.
- Explicit mappings to Ash.Reactor, AshOban, and scheduling instead of a new workflow runtime.
- Explicit `PersistentContinuation` gap rather than an unsupported durability claim.
- HDDL project/SDL plan, architecture documentation, producer lock, and Chicago-style manufacture tests.
- CI gates using both the pinned ggen-ecosystem container and ggen_igniter regeneration.

<!-- v26.12.18 audit: 2026-12-18 -->
