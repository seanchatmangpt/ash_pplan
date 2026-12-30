# knowledge-hook-defcon-indictment

Standing: ALIVE — 27 read-only lanes landed 2026-12-29 (20 Elenchus + 7 DEFCON); every
claim below carries file:line evidence gathered this session.

Scope: v27.1.1 Knowledge Hook orchestration surface in /Users/sac/ash_pplan (HEAD 7219a51).
Premise: the prior run was fake, stubbed, vacuous, uncompiled, or unwired until disk
evidence said otherwise. This report merges the Aporia contradiction register (directive
Stage 2) with the DEFCON Stage 1 indictment. Zero edits, builds, or commits were made
during Stage 1.

## Aporia register (10 invariants)

| # | invariant | verdict | evidence |
|---|---|---|---|
| 1 | Sole actuator gamma_ep = 0 | HOLDS | Ring 0 wasm refuse-only (0 imports / 11 exports, measured); actuation confined to Ring 1 |
| 2 | Six-graph isolation 0xE409 | HOLDS* | hooks/quarantine.ex:26,61 fail-closed; extra lease keys unsealed (P2) |
| 3 | Ontology purity 0xE301 (`ONTOLOGY_HYGIENE`, D-i 2026-12-13) | FAILS | gate.ex triple-shape evasion (P0-3); knowledge_hooks.ttl invented vocabulary (P1-13) |
| 4 | Receipt conservation 768B/192B | PARTIAL | 768B verify fail-closed (pccfv2_gate.ex:45-60); header magic drift breaks Ring 0 parse (P1-5); no 192B aoq-wire seam; cross-repo 736/768 conflict (P1-18) |
| 5 | Crypto isolation 0xE820/0xE824 | HOLDS* | check_mix closed set (pccfv2_gate.ex:64-73); empty-profile vacuous pass (P2); ash_graphlaw @abi_version 1 (P1-18) |
| 6 | Decidability bounds 0xE20D/0xE301 | PARTIAL | construct8 boundary real; IRI denylist non-decidable, homoglyph bypass (P1-3) |
| 7 | Ring 0 purity 0xE304 | PARTIAL | renderer atom denylist bypass (P1-7); Python in court path (P1-16) |
| 8 | Manifest projection 0xE811 | HOLDS* | manifest.ex:37-39,88-103 fail-closed; seal matches disk; kill-switch (P1-2); receipt seals untracked surface (P0-6) |
| 9 | Workflow governance 0xE201/0xE302/0xE550 | PARTIAL | epoch guard real; caller-owned replay window (P2-1); receipt inflation (P0-4); PDT blackout bug (P1-10) |
| 10 | Interface projection guards | FAILS | unknown input keys admitted (P1-6); mask bit 0x20 constant-pass (P0-2); hardcoded ladder seal (P1-8) |

## Ranked findings

### [P0] — blocks every verification gate; execution remains DRY_RUN_INTENT_ONLY

- **P0-1 Vacuous admit + minted receipt.** `lib/ash_pplan/chronon/gate.ex:45-94`:
  `evaluate(%{})` returns `{:admit, mask 0x7F}`; every check defaults-on-missing
  (:124-126, :244-246, :287-292, :296-297, :305);
  `seal_detached_receipt/2` mints `lease_epoch: 1` (:343-349).
- **P0-2 Constant-pass bit.** `gate.ex:46-53,76`: moduledoc promises 7 checks (0x7F);
  only 6 predicates registered; bit 0x20 ORed in unconditionally. Advertised check
  count is structurally false.
- **P0-3 Triple-shape evasion.** `gate.ex:202,205,215,240`: atoms/maps/structs bypass
  blank-node and private-HTTP IRI refusals (0xE880/0xE881).
- **P0-4 Receipt inflation.** `receipts/knowledge_hook_court_phase0.toml:11` claims
  `RW-HP-01..RW-HP-08`; `bin/hook-court:28-33` wires exactly 2 red witnesses; heredoc
  writes the count unconditionally; zero per-gate command + exit code recorded.
- **P0-5 Seal of nothing.** `receipts/wave_W2_seal.toml:52-72` pins
  `lib/ash_pplan/powl/verifiers/*` and `planner/fixed_od.ex` + `reactive.ex` — absent
  from disk; `standing = "PARTIAL_ALIVE"` with compile exits while artifacts are
  missing; no supersede receipt.
- **P0-6 Untracked seal base.** phase0 receipt `git_head 7219a51` excludes `hooks/`,
  manifest, court, and the receipt itself (all untracked); PARTIAL_ALIVE is not
  reproducible from any commit.
- **P0-7 Status drift in sealed manifest.** `IMPLEMENTATION_EXECUTION_ORDER.toml`
  :50,69,91,103 `QUEUED_ON_*` vs landed wave_W1..W4 + v26_12_18_A..D seal receipts;
  file is 0444 — correction requires a declared drift event (0xE811 class).
- **P0-8 STN unwireable.** `powl/planner.ex:17,91` dispatch opcode 0x0306; the pinned
  wasm guest (`planlaw crates/planlaw-wasm/src/lib.rs:2771`, `wasm_c0`) has no 0x0306
  arm — every STN solve returns a refusal envelope. FOND 0x0305 is wired (arm :3441).
- **P0-9 Version dishonesty.** `CHANGELOG.md:3` newest entry 26.12.18 vs
  `mix.exs:4` `@version "26.12.29"`; the shipped release has no changelog record.
- **P0-10 True orphans (zero callers, no exemption).** `catalog/extra_plans.ex` (15 ln);
  `Chronon.Compiler` + `Chronon.GallLadder` (chronon/gate.ex:720, after :796);
  `RuntimeContract.Replay`
  (runtime_contract/replay.ex — also spec-claimed in runtime-overlay ontology.ttl +
  queries/07-replay.rq; removal needs an ontology annotation, not silent deletion).
  CORRECTION (Stage 2): the originally listed `HPF.PQCDomains` was REFUTED — the
  "zero callers, not even in tests" audit claim was false; 42 code-reference lines exist
  across test/hpf/pipeline_court_test.exs and test/hpf/strong_cyclic_test.exs. The
  module stays; its finding downgrades to the test-only-wired P2 class.

### [P1]

- **P1-1** Mode-ignoring enforcement: `hooks/pipeline.ex:91-92` hardcodes
  `Enforcement.enforce(:repair, ...)` regardless of registered mode (:block yields a
  mutation payload).
- **P1-2** Caller kill-switch: `hooks/pipeline.ex:173-179` `verify_manifest: false`
  skips `Manifest.verify/1`; 0xE811 unreachable.
- **P1-3** Denylist IRI checks: `hooks/pipeline.ex:119-131` substring denylist +
  prefix allowlist; homoglyph defeats dcat/duckdb bans; `"urn:uuid:" <> "http://evil"`
  passes.
- **P1-4** Integrity without authenticity: `hooks/pccfv2_gate.ex:53-57` verify accepts
  any self-consistent envelope; no seed/subject binding.
- **P1-5** PccfV2 header drift: `hooks/pccfv2_gate.ex:35` seals zero-padded headers;
  graphlaw `src/pccf.rs:47` requires `"PCCFV2\\0\\0"` at 0x200 — Ring 1 envelopes are
  refused by the Ring 0 parser. Offsets and seal formula otherwise agree.
- **P1-6** Unknown input keys admitted: `catalog/input_admission.ex:156-159` court
  iterates spec keys only; `spec = %{}` admits any input (:144 doctest).
- **P1-7** Renderer denylist is 2 atoms: `hooks/pipeline.ex:150,167-168`; string
  `"webgpu"` and non-binary elements skip the literal scan.
- **P1-8** Hardcoded ladder seal: `gate.ex:938-985` discards rung results, returns
  literal `[:c0,:c1,:c2,:c3,:c4]`; nothing is sealed.
- **P1-9** Canned DuckDB analytics: `domain_packs.ex:1049-1066` hardcoded SQL over a
  `VALUES` literal, output compared to a constant string.
- **P1-10** PDT blackout bug: `gate.ex:654-663` fixed UTC-8; boundary hours flip
  weekend verdicts seasonally (Mar-Nov).
- **P1-11** Dead hook exports: `construct8_max` (enforcement.ex:27), `envelope_bytes`
  (pccfv2_gate.ex:28), `lease_version` (quarantine.ex:42), `max_ticks`
  (pipeline.ex:32) — zero call sites in lib/ and test/.
- **P1-12** Hooks namespace production-unwired: 618 ln internally wired + court-tested,
  zero lib/bin callers of `Hooks.Pipeline` — sidecar surface. Same class: HPF.Pipeline.
- **P1-13** Invented vocabulary vs declared authority: `knowledge_hooks.ttl` shares zero
  IRIs with graphlaw `kh:` (`src/hooks.rs:1-48`) while `hook_dispatch.toml:6` declares
  `ifr_authority = "graphlaw"`.
- **P1-14** Minted standing vocabulary: `wave_v26_12_18_{A,B,C,D}_seal.toml` carry a
  minted concatenation of `ALIVE` + `PHASE0` as their standing value — outside the
  closed set {ALIVE, PARTIAL_ALIVE, PASS, BLOCKED, UNVERIFIED, PARTIAL}.
- **P1-15** Receipt count drift: wave_D court_passed 35 vs 40 test defs; bytes pin 54384
  vs disk 56041 (file changed post-commit, no superseding receipt); wave_C 8 vs 12.
- **P1-16** Zero-Python law tension: `bin/hook-court:9,13` + `scripts/hook_court_static.py`
  run Python inside a receipt-emitting court (`python_in_runtime = false`).
- **P1-17** Ghost Ring 0 capacity: 7/16 workspaces SOURCE_ONLY (planlaw x2, frozen-duckdb
  with dangling libduckdb symlink, glaw, ash_surface, ash_r2rml, ggen); graphlaw Rust
  stale (wasm 11:35 < src 20:24, no target/).
- **P1-18** ash_graphlaw ABI drift (other repo, operator-level): `cgap_bridge.ex:34`
  `@pccf_len 736` live hot path vs graphlaw refusing 736 (0xE112/0xE607); `abi.ex:29`
  `@abi_version 1` vs ABI v2 sha512 law; `ontology/shapes.ttl:513-514,1004-1006`
  REQUIRES `"pccf736"` witness.
- **P1-19** README/docs omit the hooks surface; `README.md:129` "Contract (v26.12.18)"
  heading stale.
- **P1-20** Header-less catalog strays: `catalog/extra_plans.ex` +
  `catalog/input_admission.ex` — no generated header, no ledger row, inside the
  legally-generated catalog/ tree (manufacture-law hazard).
- **P1-21** Loose court assertions (5 wildcard-payload) + BL-007 lacks a paired negative
  control: `knowledge_hook_court_test.exs:76,79,123,207,267`;
  `planlaw_integration_court_test.exs:1608-1611`.

### [P2]

P2-1 caller-owned replay window + vacuous registration (pipeline.ex:69,183,50) ·
P2-2 extra lease keys unsealed (quarantine.ex:58-71) · P2-3 check_profile([]) vacuous
pass (pccfv2_gate.ex:78,88) · P2-4 min/max dropped for non-integer values +
fallback anchored regex (input_admission.ex:329-344,445,449) · P2-5 mask conflation
0xE892 (gate.ex:87-90) · P2-6 IXDTF guard near-dead (gate.ex:784) · P2-7 hardcoded
preview counts (domain_packs.ex:389-391) · P2-8 holiday pin year-bounded, not refused
(domain_packs.ex:9-42) · P2-9 no wire mirror of hooks surface in mirror_sim ·
P2-10 sleep-scan regex paren hole (court test:299, hook_court_static.py:23) ·
P2-11 verify_command CWD-relative (hook_dispatch.toml:14) · P2-12 codec "complete
32-opcode" claim; planlaw doc miscount 8/32 omits 0x030F · P2-13 static red witnesses
in-memory only · P2-14 demonstration.md PASS rows cite missing test files; non-digest
evidence column · P2-15 docs hybrid shape (how_to/ + how-to/), unreferenced docs ·
P2-16 mirror-sim catalog doc rot (runner.ex:269-271, fond.ex:886,1610) · P2-17 PRD/ARD
stale claims: registry 210 (not 202/185), wasm 179,864 B (not 183,609/183,801),
0xE824 = unknown-profile refusal (not mixing), 0xE101 = ERR_WIRE_GRAMMAR_INVALID
(not ontology pin), version 26.12.29 (not 26.10.1).

## Cleared (evidence-backed, no finding)

Wasm pin parity (digest + size match, both encodings); 11/11 export parity; the
SHA-512 manifest digests match disk bytes; hooks/ internal wiring + fail-closed core (lease pattern
match, 768B ladder chain, closed mode sets, exact 0xE811 paths, no sleeps anywhere in
the surface); planlaw court RW-APPL-01 real tamper + typed flip; chronon supplied-mask
refusals (0xFF / 0x00 / -1 -> 0xE892); NOTICE.md placement lawful per AGENTS.md;
wal.ex honest `:apfs_fsync_only_0xe308`.

## Cross-repo / operator items (outside Stage 2 ownership)

- ash_graphlaw 736-vs-768 + ABI v1 (P1-18) — different repo, protected from this sweep.
- planlaw wasm rebuild for STN (P0-8) — Ring 0 toolchain; planlaw repo is SOURCE_ONLY.
- RuntimeContract.Replay ontology claim vs code (P0-10 residue).
- IMPLEMENTATION_EXECUTION_ORDER.toml 0444 correction needs a declared drift event (P0-7).

## Stage 2 authorization

All 27 lanes landed; four consecutive stable quiescence windows (last concurrent-writer
write 21:11:20Z; file set constant at 8 untracked entries). Disjoint edit-only writers
authorized: W1 chronon/gate.ex | W2 hooks/pipeline.ex | W3 hooks/{pccfv2_gate,
quarantine,enforcement,manifest}.ex | W4 test/courts/knowledge_hook_court_test.exs |
W5 bin/hook-court + scripts/hook_court_static.* | W6 README.md + CHANGELOG.md + docs |
W7 catalog/extra_plans.ex + hpf/components.ex. Zero builds in writer lanes; single
foreground verifier (Stage 3) under env -i pinned toolchains; verdict remains
DRY_RUN_INTENT_ONLY until all five gates pass.

## Stage 3 outcome (2026-12-29)

Stage 3 ran as the single foreground verifier (`build_ceiling = 1`) after every
edit-only lane landed. The receipt was regenerated by the executed gates themselves
(receipts/knowledge_hook_court_phase0.toml carries name/cmd/expect/exit per gate).
Gate exits, un-piped foreground:

1. `mix compile --warnings-as-errors` (env -i, pinned 1.20.4-otp-29 + OTP 29.2.1) — exit 0
2. `mix test planlaw_integration_court_test.exs knowledge_hook_court_test.exs` — exit 0;
   66 passed, 0 failures, 2 tier-excluded
3. `bin/hook-court` — exit 0; 5/5 gates; red witnesses RW-HP-001 (seal byte-flip) and
   RW-HP-002 (static plant) both DETECTED; receipt regenerated atomically on run 3
4. `anti-cheat scan` per touched file (7 files) — exit 0, findings 0 on each; reported
   separately from rw_passed, never conflated

Stage 3 coordinator fixes (batch-fix discipline, one cycle per failure class):
- gate.ex: typed 0xE101 `{:missing_input, key}` refusals via `required_inputs/2`; the
  crypto ban set is canonicalized on BOTH sides (`banned_canonical`) — the RW-APPL-16
  court caught `ml_dsa_65` admission under the raw-name set (measured defect; full
  gate re-run green after the fix)
- hooks/pipeline.ex: `admit_enforcement/3` mode dispatch — :repair applies the bounded
  CONSTRUCT8 delta (missing delta refuses); :annotate/:saga_rollback/:quarantine route
  through Enforcement; :block refuses with `:blocked_by_hook_mode`, no delta, no mutation
- compiler.ex: deleted the shadowed `validate_inverses([], _)` clause
  (behavior-preserving; surfaced by the full --warnings-as-errors recompile)
- bin/hook-court + scripts/hook_court_static.exs: first-execution fixes (sha512 arg
  order, scan/1 do-keyword ambiguity, pinned binary-size) and the receipt-writer IFS
  collapse ("-" placeholder keeps five fields; witnessed: cmd landed in red_witness
  on run 1)

## Continuation (2026-12-29, same session) — P1-12 seam + batch-fix cycle 1

- **P1-12 seam executed:** `lib/ash_pplan/action/evaluate_hook.ex`
  (`AshPPlan.Action.EvaluateHook`, the authorized Ash generic-action boundary from
  `AGENTS.md`'s Ash-action-boundary law) + `test/courts/hook_action_boundary_court_test.exs`
  (P-AB-01/02 positives, RW-AB-01..08 Red Witnesses) + 6th runner gate. The surface keeps
  zero direct `lib/bin` callers by design; the authorized boundary now exists and every
  dispatch re-passes `register_hook/1` with a required `:last_epoch` (no silent default).
  Host adoption remains an operator decision.
- **Batch-fix cycle 1 (of max 2):** 6 boundary-court failures, one root cause — nested
  `defmodule` names expand under the enclosing test module (`Elixir.AshPPlan.Courts.
  HookActionBoundaryCourtTest.HookBoundaryResource`); the absolute references pointed at
  a module never defined as a DSL module ("is not a Spark DSL module"). Fixed by
  referencing the fully-expanded names (the run_allowlist_court idiom). One cycle used.
- Re-run gates, un-piped foreground exits: `mix compile --warnings-as-errors` exit 0
  (pre-compaction); full 3-file court ladder exit 0 — 76 passed, 0 failures, 2 tier-
  excluded; `bin/hook-court` exit 0 — 6/6 gates, RW-HP-001 (0xE811) and RW-HP-002
  (STR_LITERAL_FORBIDDEN) both DETECTED, receipt regenerated with per-gate rows;
  anti-cheat exit 0, 0 findings/0 blocking on all three touched files (reported
  separately from rw_passed).
- The PRD/ARD §3/§5 "design targets until wired" claims corrected to measured state
  (RW-HP-01..08 executable; six runner gates; boundary court wired).

## Verdict

PARTIAL_ALIVE — all six runner gates green per receipts/knowledge_hook_court_phase0.toml
(exit 0 per gate, run un-piped this session); the tree is uncommitted, so standing
above PARTIAL_ALIVE requires CI on the exact head after landing.
`ga_eligible = false`, `pushed = false`; no commit, no push performed
(AUTONOMOUS_PUSH_FORBIDDEN; `SAC_MANUAL_PUSH_ACK=1` required from the operator).

Open items carry forward unchanged: P1-12 hooks surface production-unwired (operator
design decision); cross-repo items (P0-8 STN wasm arm, P1-18 ash_graphlaw 736/768 +
ABI v1, P0-7 0444 manifest drift, P0-5 supersede receipt, P1-14/15 wave-receipt
vocabulary, P1-20 ledger row, RuntimeContract.Replay annotation); Elixir pin
discrepancy (rules name 1.20.5, disk has 1.20.4-otp-29 — flagged, not resolved here).
