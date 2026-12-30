# knowledge-hook-aporia-register

Standing: PARTIAL — APO-AP-01..05, 09 carry executed Stage 3/4 evidence this session
(un-piped exits cited per entry); the remaining entries carry indictment-time evidence
and stay open, cross-repo, or operator-level. Canonical RDF encoding:
`docs/aporia_register.trig` (RDF 1.2 TriG, DCAT = false), parse-verified via `glaw rdf
parse` this session. Receipt: `receipts/aporia_register_phase0.toml` with
`[aporia_court_summary]` + `[execution_discipline]`.

Scope: the ARIZ-85AS Stage 2 Aporia Contradiction Register for the v27.1.1 Knowledge
Hook surface (`/Users/sac/ash_pplan`, HEAD 7219a51, tree uncommitted). One entry per
contradiction; the 10 indictment invariants plus one cross-repo entry. Fields follow the
7-step APO template (Classification/Elenchus evidence → Su-Field model → Chesterton's
Fence → IFR + conservation → TRIZ separation → Knowledge-Hook binding → Red Witness
court). Evidence vocabulary: `MEASURED_NOW` (re-measured this session, un-piped exit
cited), `MEASURED_INDICTMENT` (measured at Stage 1 indictment, file:line cited, not
re-measured), `UNVERIFIED_TARGET` (prescribed target, never executed).

## APO-AP-01 — Sole-actuator breach (hooks surface production-unwired)

| step | content |
|---|---|
| Classification | Interface-projection contradiction: a 618-line, internally-wired, court-tested surface has zero authorized callers. `inventive_problem_class`: wiring/authority, not capability. `evidence_tag`: MEASURED_NOW |
| Elenchus evidence | Indictment P1-12: zero `lib/bin` callers of `AshPPlan.Hooks.Pipeline` (measured at Stage 1); zero changes since — the seam itself did not exist. |
| Su-Field | S1 = `Hooks.Pipeline` (Ring 1 surface), F = none (no authorized actuation field), S2 = downstream host application. Field absent → surface floats. |
| Chesterton's Fence | The fence is real and kept: pipeline law (closed IRI allowlist, Ring 0 engine allowlist, three-valued verdict, replay epoch) is preserved whole inside the new boundary — nothing trimmed. |
| IFR + conservation | IFR: the surface actuates only through the authorized Ash action. Conservation: SELECT/CONSTRUCT/DO — verdicts stay data; delta stays bounded CONSTRUCT8 (≤ 8 triples); no DO at this boundary. |
| TRIZ separation | Principle 5 (merging): audit+mutate+verify one surface — the same seam carries the action, the court, and the runner gate. |
| Knowledge-Hook binding | `kgc_sensor_predicate`: every dispatch re-passes `register_hook/1` (registration checks on the authorized path). `lifecycle_phase`: dispatch. `kappa_gate_verdict_map`: three-valued (:admit/:partial/:refuse). `five_mode_reflex`: mode dispatch (`admit_enforcement/3`). `canonical_refusal_slot`: `:hook_not_allowed` / `:invalid_hook_definition` (0xE20D) / `:invalid_action_options` / `:hook_argument_refused`. `last_epoch` required (no default) — replay law. |
| Red Witness court | Positive: P-AB-01 (repair admit, bounded delta) — exit 0 this session. Negative: RW-AB-01 foreign hook → `:hook_not_allowed`; RW-AB-05 caller `:verify_manifest` → `:verify_manifest_argument_refused`; RW-AB-04 caller `:hook` → `:hook_argument_refused` — all exit 0 as passed assertions this session. Promotion hold: standing above PARTIAL_ALIVE needs CI on the exact head. |
| Status | RESOLVED_IN_REPO — `lib/ash_pplan/action/evaluate_hook.ex` + court (10 passed, exit 0) + runner gate 6/6. Host adoption open (operator decision). |

## APO-AP-02 — Mode-ignoring enforcement (P1-1)

| step | content |
|---|---|
| Classification | Contradiction: registered mode (`:block`) vs hardcoded `:repair` enforcement. `evidence_tag`: MEASURED_NOW |
| Elenchus evidence | Indictment P1-1: `hooks/pipeline.ex:91-92` hardcoded `Enforcement.enforce(:repair, ...)` regardless of registered mode. |
| Su-Field | S1 = registered hook `mode`, F = `Enforcement.enforce/3`, S2 = candidate state. Field ignored S1 → every verdict mutated. |
| Chesterton's Fence | The enforcement ladder itself is kept; only the mode-selection clause is dispatched (`admit_enforcement/3`), because the fence's purpose (bounded, mode-respecting enforcement) was being violated, not served. |
| IFR + conservation | IFR: enforcement reflects the registered mode. Conservation: :block yields verdict data with zero delta and zero mutation; :repair yields bounded delta. |
| TRIZ separation | Time/space axis: mode routed at enforcement time, per hook, not per call site. |
| Knowledge-Hook binding | `five_mode_reflex`: :repair applies bounded CONSTRUCT8 delta (missing delta refuses); :annotate/:saga_rollback/:quarantine route through Enforcement; :block refuses with `:blocked_by_hook_mode`. `canonical_refusal_slot`: `:blocked_by_hook_mode`. |
| Red Witness court | Positive: P-AB-01 repair admit. Negative: P-AB-02 block → verdict data, no `:delta`/`:mutated` keys (exit 0 this session); knowledge-hook court RW-HP mode rows green this session. |
| Status | RESOLVED — measured via P-AB-02 this session (COURTS_EXIT=0, 76/76 of executed tests). |

## APO-AP-03 — Caller kill-switch on manifest verification (P1-2)

| step | content |
|---|---|
| Classification | Authority contradiction: caller-supplied option defeats a Ring 0 seal check. `evidence_tag`: MEASURED_NOW |
| Elenchus evidence | Indictment P1-2: `hooks/pipeline.ex:173-179` `verify_manifest: false` skips `Manifest.verify/1`; 0xE811 unreachable from callers. |
| Su-Field | S1 = caller opts, F = skip, S2 = `Manifest.verify/1`. Negative field destroys the check. |
| Chesterton's Fence | Manifest verification kept ON unconditionally at the boundary; the fence (seal check) existed to protect dispatch, and the kill-switch served only caller convenience. |
| IFR + conservation | IFR: 0xE811 is reachable from every path that reaches dispatch. Conservation: `verify_manifest` is server-fixed (`true`), never a caller argument. |
| TRIZ separation | Authority axis: the option moves from caller arguments to server-fixed implementation options. |
| Knowledge-Hook binding | `kgc_sensor_predicate`: `verify_manifest: true` merged server-side (`pipeline_opts` in `evaluate_hook.ex:66-68`). `canonical_refusal_slot`: `:verify_manifest_argument_refused`. |
| Red Witness court | Negative: RW-AB-05 caller `:verify_manifest` → typed refusal (exit 0 as passed assertion). Positive: RW-AB-08 manifest drift → `{:refuse, %{code: 0xE811}}` as verdict data (exit 0 this session). |
| Status | RESOLVED — server-fixed law; RW-AB-05 + RW-AB-08 green this session. |

## APO-AP-04 — Receipt inflation (P0-4)

| step | content |
|---|---|
| Classification | Receipt-honesty contradiction: receipt claims red witnesses the runner never wires. `evidence_tag`: MEASURED_NOW |
| Elenchus evidence | Indictment P0-4: receipt claimed `RW-HP-01..08`; runner wired 2; heredoc wrote the count unconditionally; zero per-gate cmd/exit rows. |
| Su-Field | S1 = heredoc, F = unconditional write, S2 = receipt claims. Field emits claims decoupled from execution. |
| Chesterton's Fence | Receipt emission kept, but re-derived from executed gates; the fence's purpose (a durable gate record) is now served by `[[receipt_meta.gates]]` rows carrying name/cmd/expect/exit per gate. |
| IFR + conservation | IFR: every receipt claim is derived from a gate that actually ran. Conservation: red-witness ids derived from nonzero-expect gates in execution order (never a hardcoded range). |
| TRIZ separation | Principle 34 (discarding): the hardcoded claim is discarded; the executed-gate rows regenerate the receipt atomically each run. |
| Knowledge-Hook binding | `kgc_sensor_predicate`: `gate()` records label/expect/exit as data before the receipt heredoc. `canonical_refusal_slot`: runner exits 1 on any gate mismatch. |
| Red Witness court | The receipt itself is the court record. As-of note: the coordinator run sealed 6 rows (exits 0/1/0/1/0/0, RW-HP-001/002); the concurrent session later extended the runner to 10 gates (RW-HP-003 receipt-flip, RW-HP-004 trig-flip) and re-emitted the receipt as 10/10 at 00:01 — the 6-row reading is historical, superseded on disk. |
| Status | RESOLVED — receipt derived from executed gates; current disk emission is 10/10 (concurrent session, honest per Stage-1 lane L1 re-derivation). |

## APO-AP-05 — Vacuous admit on missing inputs (P0-1 mechanism)

| step | content |
|---|---|
| Classification | Fail-open contradiction: `evaluate(%{})` admits with full mask. `evidence_tag`: MEASURED_INDICTMENT + Stage 3 fix receipt; the P0-2 bit residue is a separate entry. |
| Elenchus evidence | Indictment P0-1: `chronon/gate.ex:45-94` `evaluate(%{})` → `{:admit, mask 0x7F}`; every check defaults-on-missing (:124-126, :244-246, :287-292, :296-297, :305). |
| Su-Field | S1 = missing input key, F = default-on-missing, S2 = predicate. Field fabricates the observation. |
| Chesterton's Fence | The check structure is kept; only the default-on-missing clauses were replaced by typed refusals (behavior-changing by design — the fence served vacuity). |
| IFR + conservation | IFR: a missing required input refuses; nothing admits on absence. Conservation: the check mask never exceeds the predicates that actually ran. |
| TRIZ separation | Parameter axis: absence is separated from zero — `{:missing_input, key}` is data, not a default. |
| Knowledge-Hook binding | `kgc_sensor_predicate`: `required_inputs/2` typed `0xE101` refusals (Stage 3 coordinator fix). `canonical_refusal_slot`: `0xE101` `{:missing_input, key}`. |
| Red Witness court | Negative: supplied-mask refusals (0xFF/0x00/-1 → 0xE892) already courted; RW-HP rows green this session. |
| Status | PARTIAL_RESOLVED — the missing-input mechanism is typed-refused (Stage 3); advertised-check-count residue tracked as APO-AP-06. |

## APO-AP-06 — Constant-pass bit (P0-2)

| step | content |
|---|---|
| Classification | Structural falsity: moduledoc promises 7 checks; only 6 predicates register; bit 0x20 ORed in unconditionally (`gate.ex:46-53,76`). `evidence_tag`: MEASURED_INDICTMENT (not re-measured; no fix landed) |
| Elenchus evidence | Indictment P0-2, file:line as cited. |
| Su-Field | S1 = unregistered 7th check, F = unconditional OR, S2 = mask. Field fabricates a check bit. |
| Chesterton's Fence | No fence to keep: the unconditional OR serves no admitted purpose. |
| IFR + conservation | IFR: mask bits only from executed predicates. Conservation: advertised check count = executed predicate count. |
| TRIZ separation | Parameter axis: the bit is separated from the OR and minted only on execution. |
| Knowledge-Hook binding | `kgc_sensor_predicate`: mask emitted only from executed predicates. `canonical_refusal_slot`: 0xE892 class on mask conflation. |
| Red Witness court | Target negative: a gate with the 7th predicate unregistered must refuse `0xE892`-class, exit nonzero. UNVERIFIED_TARGET — no court wired yet. |
| Status | OPEN |

## APO-AP-07 — Triple-shape evasion (P0-3)

| step | content |
|---|---|
| Classification | Fail-open contradiction: atoms/maps/structs bypass blank-node and private-HTTP-IRI refusals. `evidence_tag`: MEASURED_INDICTMENT (no fix landed) |
| Elenchus evidence | Indictment P0-3: `gate.ex:202,205,215,240`. |
| Su-Field | S1 = non-string triple term, F = shape-check skip, S2 = 0xE880/0xE881 refusals. Field skips the sensor for shapes the sensor doesn't recognize. |
| Chesterton's Fence | The refusals for string shapes are kept; the gap is shape coverage, not the refusal itself. |
| IFR + conservation | IFR: every term shape is either validated or refused — no shape silently passes. Conservation: check coverage = shape universe. |
| TRIZ separation | Structure axis: one canonicalization before the check, not per-shape branches. |
| Knowledge-Hook binding | `kgc_sensor_predicate`: term canonicalization before blank-node/IRI checks. `canonical_refusal_slot`: 0xE880/0xE881 extended to non-string shapes. |
| Red Witness court | Target negative: atom/map/struct term must refuse 0xE880/0xE881, exit nonzero. UNVERIFIED_TARGET — no court wired yet. |
| Status | OPEN |

## APO-AP-08 — True orphans (P0-10)

| step | content |
|---|---|
| Classification | Orphan contradiction: zero-caller, no-exemption modules. `evidence_tag`: PARTIAL — one orphan deleted; two unverified |
| Elenchus evidence | Indictment P0-10: `catalog/extra_plans.ex` (deleted this session — git status ` D`), `Chronon.Compiler` + `Chronon.GallLadder` (gate.ex:720, after :796), `RuntimeContract.Replay` (also spec-claimed in runtime-overlay ontology.ttl + queries/07-replay.rq — removal needs an ontology annotation, not silent deletion). HPF.PQCDomains was REFUTED as an orphan (42 code-reference lines; P2 class). |
| Su-Field | S1 = orphan module, F = none (no callers), S2 = nothing. |
| Chesterton's Fence | RuntimeContract.Replay's ontology claim is a fence: removal needs the ontology annotation first (declared transition), never a silent delete. |
| IFR + conservation | IFR: every module has a caller or a typed exemption. Conservation: deletion is an admitted transition with an ontology annotation where the spec claims the surface. |
| TRIZ separation | Principle 2 (taking out): the orphan is separated from the tree. |
| Knowledge-Hook binding | `kgc_sensor_predicate`: caller audit as the sensor. `canonical_refusal_slot`: none (workflow finding, not a refusal). |
| Red Witness court | extra_plans.ex: deletion verified by compile exit 0 this session (warnings-as-errors recompile). Chronon.Compiler/GallLadder/Replay: deletion courts UNVERIFIED_TARGET. |
| Status | PARTIAL_RESOLVED — extra_plans.ex deleted; the rest needs the ontology annotation first. |

## APO-AP-09 — Python inside a receipt-emitting court (P1-16)

| step | content |
|---|---|
| Classification | Law contradiction: `python_in_runtime = false` vs a Python court script. `evidence_tag`: MEASURED_NOW |
| Elenchus evidence | Indictment P1-16: `bin/hook-court` invoked `scripts/hook_court_static.py`. Measured now: the runner executes `scripts/hook_court_static.exs` (Elixir) — `bin/hook-court:25` — no `.py` invocation remains (read this session). |
| Su-Field | S1 = Python invocation, F = removed, S2 = court path. |
| Chesterton's Fence | The static-court checks were kept and ported to Elixir; the fence (the checks) is served by the port. |
| IFR + conservation | IFR: zero Python in runtime/court paths. Conservation: same checks, same red witnesses, one language family. |
| TRIZ separation | Principle 1 (segmentation): the court is segmented onto the runtime's own language. |
| Knowledge-Hook binding | `kgc_sensor_predicate`: static scan gate. `canonical_refusal_slot`: runner gate exits nonzero on planted violation. |
| Red Witness court | RW-HP-002 static plant → `STR_LITERAL_FORBIDDEN`, exit 1, DETECTED this session. |
| Status | RESOLVED — MEASURED_NOW. |

## APO-AP-10 — Cross-repo / operator contradictions (consolidated)

| step | content |
|---|---|
| Classification | Authority-outside-ownership contradictions. `evidence_tag`: MEASURED_INDICTMENT |
| Elenchus evidence | P0-7 `IMPLEMENTATION_EXECUTION_ORDER.toml:50,69,91,103` `QUEUED_ON_*` vs landed waves (0444 — needs a declared drift event, 0xE811 class). P0-8 planlaw wasm lacks the 0x0306 STN arm (`planlaw crates/planlaw-wasm/src/lib.rs:2771` vs `powl/planner.ex:17,91`). P0-5 `receipts/wave_W2_seal.toml:52-72` pins absent artifacts, no supersede receipt. P0-9 `CHANGELOG.md:3` vs `mix.exs:4` version skew (CHANGELOG.md is modified in the working tree — re-measure before claiming resolution). P1-14 minted `ALIVE + PHASE0` standing vocabulary in wave receipts. P1-15 wave receipt count/byte drift, no superseding receipt. P1-18 ash_graphlaw `@pccf_len 736` + `@abi_version 1` vs ABI v2 sha512 law. P1-20 catalog strays without ledger rows. P1-13 invented vocabulary vs declared graphlaw `kh:` authority. |
| Su-Field | S1 = sealed/protected artifacts in other repos or 0444 files, F = none (no lawful edit field), S2 = this repo's claims. Field absent → contradictions persist across repos. |
| Chesterton's Fence | 0444 permissions and cross-repo boundaries are fences: correction requires the declared transition (drift event, supersede receipt, annotation), never a silent write. |
| IFR + conservation | IFR: every sealed artifact matches disk or carries a declared supersession. Conservation: standing vocabulary stays in the closed set. |
| TRIZ separation | Authority axis: each item moves to its owning repo/session. |
| Knowledge-Hook binding | `kgc_sensor_predicate`: receipt re-reads at use time. `canonical_refusal_slot`: 0xE811-class drift events. |
| Red Witness court | Each needs its owning court; UNVERIFIED_TARGET here. |
| Status | OPEN — outside Stage 2 ownership; carried to the operator. |

## APO-AP-11 — Unknown-key fail-open input admission

| step | content |
|---|---|
| Classification | Fail-open excess: admit/3 reads spec keys only. UNVERIFIED_TARGET |
| Elenchus evidence | input_admission.ex:156-159 reads spec only; doctest :144 admits empty maps. |
| Su-Field | S1 = input key off-spec, F = spec-key iteration, S2 = verdict. Field misses S1. |
| Chesterton's Fence | Per-key refusals kept; fence served scope, not silent excess. |
| IFR + conservation | IFR: key-set equality gates admission. Excess is named, not dropped. |
| TRIZ separation | Parameter axis: off-spec keys mint violations. |
| Knowledge-Hook binding | kgc_sensor_predicate: key-set diff; refuse law: :unknown_key. |
| Red Witness court | Positive: ghost-key/empty-spec admit rows must refuse; gate 1 now, 0 post. |
| Status | OPEN |

## APO-AP-12 — Seal-base coverage gate (P0-6)

| step | content |
|---|---|
| Classification | Seal honesty: identity recorded; no untracked refusal. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court:80-103,146-166 records shas + head; no untracked refusal. |
| Su-Field | S1 = untracked hook law/court/receipt, F = none, S2 = seal base. Seal floats. |
| Chesterton's Fence | Identity block kept; fence served recorded identity, not reproducibility. |
| IFR + conservation | IFR: every pinned path tracked at HEAD. Seal = HEAD + tracked closure. |
| TRIZ separation | Coverage axis: tracked closure checked at gate time. |
| Knowledge-Hook binding | kgc_sensor_predicate: ls-files unmatch per pin; HEAD re-check. |
| Red Witness court | Positive: ls-files gate exits 1 naming untracked paths; 0 after landing. |
| Status | OPEN |

## APO-AP-13 — Envelope authenticity red witness (P1-4 residue)

| step | content |
|---|---|
| Classification | Authenticity ungated: binding exists, no court row. UNVERIFIED_TARGET |
| Elenchus evidence | pccfv2_gate.ex:66-118 refuses :seed_digest_mismatch; no gate row (P1-4). |
| Su-Field | S1 = wrong-seed verify, F = none (no court row), S2 = claim. Claim floats. |
| Chesterton's Fence | verify/2 binding law kept whole; only the missing witness row is added. |
| IFR + conservation | IFR: every refusal arm carries a gate row. Rows = refusal arms. |
| TRIZ separation | Principle 34: claim minted by executed rows, not prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: seal A, verify B; refuse :seed_digest_mismatch. |
| Red Witness court | Positive: seed-B verify returns :seed_digest_mismatch; row wired green. |
| Status | OPEN |

## APO-AP-14 — Cross-Ring PccfV2 wire-parity court

| step | content |
|---|---|
| Classification | Parity ungated: Ring1/Ring0 parity is moduledoc-only. UNVERIFIED_TARGET |
| Elenchus evidence | pccfv2_gate.ex:39-44 parity is prose; no cross-Ring replay; CTQ-03 open. |
| Su-Field | S1 = Ring1 envelope, F = none (no replay), S2 = Ring0 src/pccf.rs. Parity floats. |
| Chesterton's Fence | seal_phase0 law kept; fence served self-consistency, not parity proof. |
| IFR + conservation | IFR: Ring1 envelope verifies under re-derived Ring0 law. One wire law. |
| TRIZ separation | Space axis: parity proven by replay court, not prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: re-derive law from pinned pccf.rs; replay seal. |
| Red Witness court | Positive: replay exits 0 now; refuses 0xE607-class on drift either side. |
| Status | OPEN |

## APO-AP-15 — Court-assertion strictness gate

| step | content |
|---|---|
| Classification | Court strength unmeasured: subset binds + unmeasured ratio. UNVERIFIED_TARGET |
| Elenchus evidence | P-02 subset bind at court test :83; runner ratio 6:4, no mechanical check. |
| Su-Field | S1 = subset-bound payload, F = none, S2 = court strength. Strength unmeasured. |
| Chesterton's Fence | Assertions kept; only a strictness measurement gate is added over them. |
| IFR + conservation | IFR: strength is measured, not assumed. Asserted keys <= bound keys. |
| TRIZ separation | Parameter axis: strictness counted, not claimed. |
| Knowledge-Hook binding | kgc_sensor_predicate: count subset binds/wildcards; ratio vs 1:1. |
| Red Witness court | Positive: static gate lists P-02 and 6:4 today; 0 at 1:1 post-tighten. |
| Status | OPEN |

## APO-AP-16 — Court-ladder coverage gate

| step | content |
|---|---|
| Classification | Coverage gap: most courts run outside any gate. UNVERIFIED_TARGET |
| Elenchus evidence | `bin/hook-court:70-71` wires two courts; the rest run ungated. |
| Su-Field | S1 = court file, F = none (no runner row), S2 = gate claim. Claim floats. |
| Chesterton's Fence | Wired gates kept; the fence served their rows, not total coverage. |
| IFR + conservation | IFR: every court file maps to one runner gate row. Rows = courts. |
| TRIZ separation | Coverage axis: coverage counted by static scan, not claimed. |
| Knowledge-Hook binding | kgc_sensor_predicate: scan maps court files to gate rows. |
| Red Witness court | Positive: gate 1 naming saga_steps_wiring + store_hardening; 0 post. |
| Status | OPEN |

## APO-AP-17 — Aporia register parity gate

| step | content |
|---|---|
| Classification | Register-authority split: two ID spaces, zero cross-check. UNVERIFIED_TARGET |
| Elenchus evidence | Parse of priv/ontology/aporia_resolutions.trig BLOCKED; no ID diff. |
| Su-Field | S1 = resolution, F = none (unparsed encoding), S2 = register claim. Claim floats. |
| Chesterton's Fence | Both registers kept; the fence served authorship, not parity. |
| IFR + conservation | IFR: md IDs and TriG IDs are one set. Parse exits 0. |
| TRIZ separation | Principle 34: parity minted by diff, not asserted. |
| Knowledge-Hook binding | kgc_sensor_predicate: glaw parse + ID-set diff. |
| Red Witness court | Positive: glaw parse exits 0 + ID diff empty; gate 1 now, 0 post. |
| Status | OPEN |

## APO-AP-18 — IRI content canonicalization sensor

| step | content |
|---|---|
| Classification | Fail-open sensor: string content bypasses the denylist. UNVERIFIED_TARGET |
| Elenchus evidence | P1-3: hooks/pipeline.ex:119-131 substring check; homoglyphs pass. |
| Su-Field | S1 = decorated banned string, F = substring match, S2 = refusal. Match misses S1. |
| Chesterton's Fence | APO-AP-07 shape refusals kept; gap is content, not shape. |
| IFR + conservation | IFR: every string is canonicalized before the denylist. |
| TRIZ separation | Structure axis: one canonicalization before the check. |
| Knowledge-Hook binding | kgc_sensor_predicate: canonicalize then denylist; 0xE301/0xE881. |
| Red Witness court | Positive: homoglyph + urn:uuid baits must refuse; gate red now. |
| Status | OPEN |

## APO-AP-19 — Ladder rung-integrity court

| step | content |
|---|---|
| Classification | Fabricated data: ladder returns a literal rung list. UNVERIFIED_TARGET |
| Elenchus evidence | P1-8: gate.ex:938-985 discards rung results; consumers trust them. |
| Su-Field | S1 = rung outcome, F = discard, S2 = verification chain. Field fakes the chain. |
| Chesterton's Fence | The ladder is kept; only the literal return is replaced by results. |
| IFR + conservation | IFR: the chain mirrors executed rungs. List = outcomes. |
| TRIZ separation | Principle 34: the literal is discarded; results regenerate it. |
| Knowledge-Hook binding | kgc_sensor_predicate: rung results returned as data. |
| Red Witness court | Positive: one failing rung must fail the court; cannot fail now. |
| Status | OPEN |

## APO-AP-20 — DST-stable weekend blackout court

| step | content |
|---|---|
| Classification | Time contradiction: fixed UTC-8 flips weekend verdicts. UNVERIFIED_TARGET |
| Elenchus evidence | P1-10: gate.ex:654-663 hardcodes UTC-8; DST boundary hours drift. |
| Su-Field | S1 = local time, F = fixed offset, S2 = weekend verdict. Offset fakes time. |
| Chesterton's Fence | The blackout is kept; only the zone source is corrected. |
| IFR + conservation | IFR: verdicts follow the true zone across DST. |
| TRIZ separation | Time axis: zone computed per timestamp, not frozen. |
| Knowledge-Hook binding | kgc_sensor_predicate: zone-correct weekend predicate. |
| Red Witness court | Positive: DST-span table keeps verdicts; fixed rows flip today. |
| Status | OPEN |

## APO-AP-21 — Court fixture dedup gate

| step | content |
|---|---|
| Classification | Fixture duplication in courts + scripts; no dedup gate. UNVERIFIED_TARGET |
| Elenchus evidence | full_proposal/1 defined twice: joe_armstrong:29, worker_and_parity:48 |
| Su-Field | S1 = fixture copies, F = none, S2 = court truth; hook fixtures sit in scripts. |
| Chesterton's Fence | Fixture bodies kept; they move to one shared support module, not trimmed. |
| IFR + conservation | IFR: one def per concept. Conservation: fixture defs = support exports. |
| TRIZ separation | Principle 2 (taking out): duplicates separated into one shared module. |
| Knowledge-Hook binding | kgc_sensor_predicate: scan counts identical fixture defs court-wide. |
| Red Witness court | Positive: scan exits 1 naming dup'd defs today; 0 after a module lands. |
| Status | OPEN |

## APO-AP-22 — Hook dispatch OCEL ledger court

| step | content |
|---|---|
| Classification | Audit gap: hook dispatches emit no telemetry or ledger. UNVERIFIED_TARGET |
| Elenchus evidence | hooks/ greps clean for telemetry; durable/ledger_ocel.ex exists, unwired |
| Su-Field | S1 = dispatch verdict data, F = none (no emit), S2 = audit. Verdicts evaporate. |
| Chesterton's Fence | Verdicts stay data; the ledger records them, it never mutates them. |
| IFR + conservation | IFR: every dispatch leaves a row. Conservation: rows mirror verdict data. |
| TRIZ separation | Principle 24 (intermediary): a ledger row mediates dispatch and replay audit. |
| Knowledge-Hook binding | kgc_sensor_predicate: emit per dispatch; OCEL ledger row per verdict. |
| Red Witness court | Positive: replay asserts byte-identical verdict data; row mutation exits 1. |
| Status | OPEN |

## APO-AP-23 — Concurrent-dispatch race court

| step | content |
|---|---|
| Classification | Concurrency gap: replay-epoch law tested sequentially only. UNVERIFIED_TARGET |
| Elenchus evidence | last_epoch is replay law; no court runs two same-epoch dispatches |
| Su-Field | S1 = two same-epoch dispatches, F = none (no race court), S2 = delta. Double-apply. |
| Chesterton's Fence | The epoch-refusal law is kept whole; only its concurrent proof is missing. |
| IFR + conservation | IFR: one epoch, one bounded delta. Conservation: delta <= CONSTRUCT8. |
| TRIZ separation | Time axis: epochs serialize dispatches; losers refuse, never reapply. |
| Knowledge-Hook binding | kgc_sensor_predicate: N same-epoch dispatches; loser must refuse. |
| Red Witness court | Positive: exactly one bounded delta applied; planted unsafe pipeline fails. |
| Status | OPEN |

## APO-AP-24 — Aporia register shape lint

| step | content |
|---|---|
| Classification | Register shape ungated: no lint over evidence/status tags. UNVERIFIED_TARGET |
| Elenchus evidence | 20 entries, closed vocab, zero checks; APO-AP-17 diffs IDs, not entry shape |
| Su-Field | S1 = malformed entry (missing witness row, new tag), F = none, S2 = register trust. |
| Chesterton's Fence | Closed vocab kept; the fence served authorship, not mechanical shape. |
| IFR + conservation | IFR: every entry carries its rows. Conservation: vocab stays closed. |
| TRIZ separation | Principle 34: shape minted by a lint run, not by authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: lint checks witness rows and closed tags. |
| Red Witness court | Positive: lint exits 1 on a planted bad entry; exits 0 over the 20 today. |
| Status | OPEN |

## APO-AP-25 — Excluded-tag budget gate

| step | content |
|---|---|
| Classification | Silent-skip gap: tag exclusions hide behind wired gates. UNVERIFIED_TARGET |
| Elenchus evidence | hook-court:114 excludes :live_receipt; tagged court test :511 ungated |
| Su-Field | S1 = excluded test tag, F = runner exclusion, S2 = gate claim. Skips hide. |
| Chesterton's Fence | Exclusions kept as rows; the fence served convenience, not silence. |
| IFR + conservation | IFR: every exclusion maps to a gate or exemption row. Rows = exclusions. |
| TRIZ separation | Principle 34: the silent exclusion is discarded into a budget row. |
| Knowledge-Hook binding | kgc_sensor_predicate: scan of @tag exclusions vs gate/exemption rows. |
| Red Witness court | Positive: exits 1 naming live_receipt today; 0 after wiring/exemption. |
| Status | OPEN |

## APO-AP-26 — Overlay ontology shape court

| step | content |
|---|---|
| Classification | knowledge_hooks.ttl shape law ungated; parse + seal pin. UNVERIFIED_TARGET |
| Elenchus evidence | bin/conform gates the root ontology.ttl; the overlay gets parse + seal pin. |
| Su-Field | S1 = overlay defect (blank node, private IRI, off-vocab mode), F = none, S2 = law. |
| Chesterton's Fence | Parse and seal kept; the fence served syntax, not shape. |
| IFR + conservation | IFR: overlay obeys root shape law. Conservation: one shape universe. |
| TRIZ separation | Coverage axis: one shape law extends from root to overlay. |
| Knowledge-Hook binding | kgc_sensor_predicate: shape scan over the overlay TTL. |
| Red Witness court | Positive: blank node/IRI/mode plant exits 1 each; clean graph exits 0. |
| Status | OPEN |

## APO-AP-27 — Exact-head replay runner

| step | content |
|---|---|
| Classification | No runner replays gates at the receipt's recorded head. UNVERIFIED_TARGET |
| Elenchus evidence | receipt pins git_head; exact-head CI is absent (APO-AP-01 hold). |
| Su-Field | S1 = sealed receipt, F = none (no replay), S2 = gate truth. Claims float. |
| Chesterton's Fence | The ladder is kept whole; replay moves to a pristine extraction. |
| IFR + conservation | IFR: a receipt replays green at its own head. Conservation: one truth. |
| TRIZ separation | Time axis: verification replays at the sealed head, not the working tree. |
| Knowledge-Hook binding | kgc_sensor_predicate: archive + ladder re-run; refusal on mismatch. |
| Red Witness court | Positive: replay at git_head exits 0 matching receipt; fake pass exits 1. |
| Status | OPEN |

## APO-AP-28 — Per-run isolated build root

| step | content |
|---|---|
| Classification | IFR audit: shared _build/test makes gate runs exogenous. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court claims build_ceiling=1 yet shares _build/test across runs. |
| Su-Field | S1 = foreign compile, F = shared build tree, S2 = gate verdict. Runs couple. |
| Chesterton's Fence | The gate ladder is kept; only its build root becomes run-scoped. |
| IFR + conservation | IFR: verdicts reflect own inputs only. Roots deleted on exit. |
| TRIZ separation | Space axis: one build root per run; concurrent runs never share state. |
| Knowledge-Hook binding | kgc_sensor_predicate: per-run root; delete on exit enforced. |
| Red Witness court | Positive: two runs on per-run roots exit 0; planted compile flips nothing. |
| Status | OPEN |

## APO-AP-29 — Authored-law injection scan gate

| step | content |
|---|---|
| Classification | docs/ law steers future sessions; no gate scans it. UNVERIFIED_TARGET |
| Elenchus evidence | anti-cheat scans 7 code paths (bin/hook-court:130-138); law text unscanned. |
| Su-Field | S1 = planted imperative line, F = none (no scan), S2 = future sessions. |
| Chesterton's Fence | The 7 code-path scans stay; only authored law text joins the scan set. |
| IFR + conservation | IFR: no plant reaches a session. Conservation: scan set = law set. |
| TRIZ separation | Principle 2 (taking out): plants are separated from the law corpus. |
| Knowledge-Hook binding | kgc_sensor_predicate: imperative-pattern scan over law text. |
| Red Witness court | Positive: planted imperatives exit 1 naming file:line; clean exits 0. |
| Status | OPEN |

## APO-AP-30 — Indictment-absorption gate

| step | content |
|---|---|
| Classification | Absorption gap: indicted P-ids lack APO-AP entries. UNVERIFIED_TARGET |
| Elenchus evidence | P1-7/P1-9/P1-17/P1-19 unmapped; P1-11 sits adjacent to APO-AP-08. |
| Su-Field | S1 = indictment P-id, F = none (no diff gate), S2 = elenchus rows. Field drops S1. |
| Chesterton's Fence | Entries kept; the fence served authored coverage, not absorption proof. |
| IFR + conservation | IFR: every P-id maps to an entry or a declared carry-over row. |
| TRIZ separation | Principle 34: absorption minted by the P-id diff, not authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: P-id diff vs elenchus; refuse unmapped ids. |
| Red Witness court | Positive: exits 1 naming P1-7/P1-9/P1-17/P1-19 today; 0 once each id maps. |
| Status | OPEN |

## APO-AP-31 — Renderer denylist coverage court

| step | content |
|---|---|
| Classification | Fail-open renderer scan skips string and list shapes. UNVERIFIED_TARGET |
| Elenchus evidence | P1-7: pipeline.ex:150,167-168 skips "webgpu" and non-binary elements. |
| Su-Field | S1 = split renderer token, F = literal scan, S2 = 0xE304 refusal. Field skips S1. |
| Chesterton's Fence | Shape and content refusals kept (07/18); the gap is the renderer site. |
| IFR + conservation | IFR: renderer inputs tokenize before the denylist; coverage = shapes. |
| TRIZ separation | Structure axis: one tokenization before the renderer check. |
| Knowledge-Hook binding | kgc_sensor_predicate: token scan; canonical_refusal_slot: 0xE304. |
| Red Witness court | Positive: ["web","gpu"], "webgpu", homoglyph refuse 0xE304; clean exits 0. |
| Status | OPEN |

## APO-AP-32 — Verification-ladder manifest runner

| step | content |
|---|---|
| Classification | Runner gap: ladder replays manually; no per-step receipt. UNVERIFIED_TARGET |
| Elenchus evidence | Ladder + hook-court + glaw parse rerun by hand per session (as-of note). |
| Su-Field | S1 = per-step exit, F = none (no runner), S2 = one receipt. Exits evaporate. |
| Chesterton's Fence | The ladder steps kept whole; only their emission becomes receipt rows. |
| IFR + conservation | IFR: one receipt mirrors every step exit. Conservation: rows = steps. |
| TRIZ separation | Principle 34: manual replay discarded into a manifest runner. |
| Knowledge-Hook binding | kgc_sensor_predicate: bin/verify-ladder per-step exits; refuse red. |
| Red Witness court | Positive: red step exits 1 naming it; green run exits 0, rows match. |
| Status | OPEN |

## APO-AP-33 — Overlay vocabulary-code parity court

| step | content |
|---|---|
| Classification | Code-law drift: hook atoms ungated against TTL vocabulary. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-26 gates TTL shape only; no diff binds code atoms to TTL vocab. |
| Su-Field | S1 = off-vocab atom in hook code, F = none, S2 = TTL law. Drift floats. |
| Chesterton's Fence | Shape court 26 kept; only a code-facing parity court is added. |
| IFR + conservation | IFR: code atoms image the TTL vocab; atoms = TTL terms. |
| TRIZ separation | Space axis: parity proven by a diff, not prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: atom diff vs TTL terms; refuse drift. |
| Red Witness court | Positive: planted off-TTL mode atom exits 1 naming it; restored exits 0. |
| Status | OPEN |

## APO-AP-34 — Evidence-anchor re-derivation gate

| step | content |
|---|---|
| Classification | Anchor-drift gap: cited file:line evidence is never re-derived against disk. UNVERIFIED_TARGET |
| Elenchus evidence | Five entries carry indictment gate.ex anchors; gate.ex is edited now. |
| Su-Field | S1 = cited anchor, F = none (no scan), S2 = register claim. Field lets S1 drift. |
| Chesterton's Fence | Indictment citations stay; the gate only re-derives them against disk. |
| IFR + conservation | IFR: anchors re-derived against disk at gate time. Citations = disk. |
| TRIZ separation | Time axis: anchors re-derived at gate time, not frozen at indictment. |
| Knowledge-Hook binding | kgc_sensor_predicate: MEASURED_INDICTMENT anchor scan vs live disk. |
| Red Witness court | Positive: insert above gate.ex:46 exits 1 on stale anchor; revert exits 0. |
| Status | OPEN |

## APO-AP-35 — Court-doc claim-binding gate

| step | content |
|---|---|
| Classification | Executable-outcome doc claims carry no gate row. UNVERIFIED_TARGET |
| Elenchus evidence | Six bare compile-exit claims sit in aporia_court_v27_1_1.md; worst at :91. |
| Su-Field | S1 = doc claim, F = none (no binding gate), S2 = executed gate rows. Claims float. |
| Chesterton's Fence | The court doc stays; the fence served narration, not gate binding. |
| IFR + conservation | IFR: every outcome claim maps to a gate row or a tag. Claims = rows. |
| TRIZ separation | Principle 34: binding minted by executed rows, not doc prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: doc-claim scan vs [[receipt_meta.gates]] rows. |
| Red Witness court | Positive: exits 1 naming court doc :91; 0 once claims bind rows or tags. |
| Status | OPEN |

## APO-AP-36 — Hook refusal-arm court-parity gate

| step | content |
|---|---|
| Classification | Refusal-arm gap: emitted codes bind no court assertion. UNVERIFIED_TARGET |
| Elenchus evidence | ~30 refusal codes/slots in pipeline.ex, pccfv2_gate.ex, evaluate_hook.ex. |
| Su-Field | S1 = emitted refusal arm, F = none, S2 = court rows. Field drops S1. |
| Chesterton's Fence | registry_parity bans foreign codes only; no arm-to-court binding exists. |
| IFR + conservation | IFR: every emitted arm maps to a court assertion. Arms = asserted codes. |
| TRIZ separation | Principle 34: arm coverage minted by the emission diff, not authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: emissions diffed against court-asserted codes. |
| Red Witness court | Positive: :uncourted_probe plant exits 1 naming file:line; revert exits 0. |
| Status | OPEN |

## APO-AP-37 — DEFCON refutation-journal gate

| step | content |
|---|---|
| Classification | Refutation gap: refuted findings stay prose, no journal. UNVERIFIED_TARGET |
| Elenchus evidence | ifr-sovereign-modeling-v27-1-1.md §3 journals refutations; zero gates. |
| Su-Field | S1 = refuted finding, F = none (no journal), S2 = cycles. Field drops S1. |
| Chesterton's Fence | APO-AP-30/35 gates kept; they bind P-ids and doc claims, not refutations. |
| IFR + conservation | IFR: every refutation carries a probe + un-piped exit. None stay prose. |
| TRIZ separation | Principle 34: refutation standing minted by probe rows, not prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: scan of v27.1.1 artifacts for refutation claims. |
| Red Witness court | Positive: prose-only refutation plant exits 1; probe cited exits 0. |
| Status | OPEN |

## APO-AP-38 — Ring 0 engine-allowlist parity gate

| step | content |
|---|---|
| Classification | Allowlist drift: ring0 engines hand-copied, no parity gate. UNVERIFIED_TARGET |
| Elenchus evidence | pipeline.ex:38-49 hand-copies ring0_sensors from hook_dispatch.toml:14. |
| Su-Field | S1 = manifest list, F = none (no diff), S2 = engine list. Field drops S1. |
| Chesterton's Fence | The verbatim copy is kept; the fence served authorship, not parity. |
| IFR + conservation | IFR: code engines image the sealed manifest. Conservation: one engine set. |
| TRIZ separation | Space axis: parity proven by a manifest diff, not a verbatim claim. |
| Knowledge-Hook binding | kgc_sensor_predicate: diff manifest ring0_sensors vs @ring0_engines. |
| Red Witness court | Positive: WINDOW2 plant exits 1 naming pipeline.ex:41; equal lists exit 0. |
| Status | OPEN |

## APO-AP-39 — Receipt supersede chain

| step | content |
|---|---|
| Classification | Archive gap: prior receipt overwritten, no supersede chain. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court:301 mv -f; no archive or superseded_sha512 row (P0-5 class). |
| Su-Field | S1 = prior receipt, F = mv -f overwrite, S2 = audit. Field destroys S1. |
| Chesterton's Fence | Fresh receipt emission kept; the fence served current truth, not history. |
| IFR + conservation | IFR: overwrite archives prior bytes. Conservation: chain = archive. |
| TRIZ separation | Principle 24 (intermediary): an archive mediates overwrite and history. |
| Knowledge-Hook binding | kgc_sensor_predicate: archive sha re-check at seal time. |
| Red Witness court | Positive: rerun with a changed pin; prior bytes kept; mismatch 1, clean 0. |
| Status | OPEN |

## APO-AP-40 — Typed red-witness exit gate

| step | content |
|---|---|
| Classification | Exit-typing gap: any nonzero exit reads as a red witness. UNVERIFIED_TARGET |
| Elenchus evidence | hook-court:86-93 counts any nonzero exit; 0xE812 check_witness/1 ignored. |
| Su-Field | S1 = crashed arm, F = nonzero-is-detect, S2 = receipt count. Field fakes the catch. |
| Chesterton's Fence | Red witnesses kept; the fence served detection, not typed exit truth. |
| IFR + conservation | IFR: detect = claimed refusal code ran. Conservation: count = typed exits. |
| TRIZ separation | Parameter axis: exit codes typed per arm; crash is separated from detection. |
| Knowledge-Hook binding | kgc_sensor_predicate: per-arm typed exit check vs claimed code. |
| Red Witness court | Positive: crash plant exits 1 naming the untyped row; typed arms exit 0. |
| Status | OPEN |

## APO-AP-41 — Parameterized court mutation-flip harness

| step | content |
|---|---|
| Classification | Vacuity gap: plant-flip proof covers one court subject. UNVERIFIED_TARGET |
| Elenchus evidence | mutate_court flips one subject; store_hardening and saga_steps_wiring
  courts carry no flip witness. |
| Su-Field | S1 = planted defect, F = none (one-subject harness), S2 = verdict. Green court. |
| Chesterton's Fence | mutate_court kept whole; only its subject list becomes a parameter. |
| IFR + conservation | IFR: every named court flips under its plant. One harness, N pairs. |
| TRIZ separation | Parameter axis: the court subject is a parameter, not a hardcoded arm. |
| Knowledge-Hook binding | kgc_sensor_predicate: plant per court:plant pair; VACUOUS flag. |
| Red Witness court | Positive: store_hardening + saga_steps_wiring plants flip each court
  to exit 1; restore byte-exact, SHA-512 unchanged; green-under-plant exits 1 VACUOUS. |
| Status | OPEN |

## APO-AP-42 — Sole-actuator caller gate

| step | content |
|---|---|
| Classification | Caller-topology gap: direct Pipeline callers bypass the sole-actuator
  boundary; CTQ-04 ungated. UNVERIFIED_TARGET |
| Elenchus evidence | Three direct `Pipeline.evaluate/dispatch` callers outside EvaluateHook:
  `ash_pplan.ex:472,481`; `chronon/gate.ex:613`; no caller-topology gate exists. |
| Su-Field | S1 = direct Pipeline caller, F = none (no topology gate), S2 = CTQ-04. Bypass. |
| Chesterton's Fence | The EvaluateHook boundary is kept whole; only a static caller scan is
  added over it. |
| IFR + conservation | IFR: every Pipeline call sits in evaluate_hook.ex or an exemption row.
  Conservation: callers = boundary + declared exemptions. |
| TRIZ separation | Coverage axis: caller topology counted by static scan, not claimed. |
| Knowledge-Hook binding | kgc_sensor_predicate: scan of Pipeline dispatch/evaluate/register_hook
  callers outside evaluate_hook.ex. |
| Red Witness court | Positive: scan exits 1 naming ash_pplan.ex:472,481 + chronon/gate.ex:613
  today; 0 after routing or exemptions; re-planting one caller flips it back to 1. |
| Status | OPEN |

## APO-AP-43 — Overlay freshness-law concept

| step | content |
|---|---|
| Classification | Law-archaeology gap: receipt freshness is runner code with no TTL concept.
  UNVERIFIED_TARGET |
| Elenchus evidence | WO-IFR-1 made freshness mechanical in the runner; knowledge_hooks.ttl
  carries zero freshness/receipt vocabulary (grep). |
| Su-Field | S1 = runner pin_freshness row, F = none (no TTL term), S2 = overlay law. Floats. |
| Chesterton's Fence | The runner freshness gate is kept; only its TTL law concept is added. |
| IFR + conservation | IFR: freshness law lives in the overlay graph, not code alone. Terms =
  runner rows. |
| TRIZ separation | Principle 34: the code-only law is raised into an authored TTL concept. |
| Knowledge-Hook binding | kgc_sensor_predicate: kh: pin-freshness concept (mtime <= gate-time,
  0xE811 binding) in G_TBOX. |
| Red Witness court | Positive: glaw rdf parse exits 0; parity diff (APO-AP-33 class) binds
  pin_freshness rows to TTL terms, 0; off-vocab freshness plant exits 1 naming it. |
| Status | OPEN |

## APO-AP-44 — Host-adoption consumer conformance court

| step | content |
|---|---|
| Classification | Adoption contradiction: the sole actuator (EvaluateHook) has zero external
  consumers; no court proves a host can drive all five enforcement modes through the
  authorized action. UNVERIFIED_TARGET |
| Elenchus evidence | EvaluateHook is the only authorized boundary (APO-AP-01); no external
  caller exists; no court drives all five modes through it. |
| Su-Field | S1 = host consumer, F = none (no conformance court), S2 = surface. Adoption floats. |
| Chesterton's Fence | The EvaluateHook boundary is kept; the fence served the seam, not
  consumer proof. |
| IFR + conservation | IFR: a consumer drives every mode through the action only.
  Conservation: verdicts stay data; delta stays bounded CONSTRUCT8. |
| TRIZ separation | Coverage axis: conformance proven by an executed court, not claimed. |
| Knowledge-Hook binding | kgc_sensor_predicate: five_mode_reflex driven per mode through
  EvaluateHook; three-valued verdict data per mode. |
| Red Witness court | Positive: a real consumer in test/support dispatches all five modes
  through EvaluateHook and asserts three-valued verdict data per mode, exit 0. Negative:
  planting a direct Pipeline.evaluate call in that consumer flips the run to exit 1;
  revert restores exit 0. |
| Status | OPEN |

## APO-AP-45 — Knowledge-hook authoring contract skill

| step | content |
|---|---|
| Classification | Authoring gap: hook authors lack the registration contract as a scanned
  skill; no checklist covers the IRI allowlist, five modes, tick bound, delta budget, or
  epoch law. UNVERIFIED_TARGET |
| Elenchus evidence | The contract lives in pipeline law only: closed IRI allowlist, five
  modes, ticks <= 8, CONSTRUCT8 delta budget, last_epoch law. No skill carries it; host
  adoption stays open (APO-AP-01). |
| Su-Field | S1 = hook author, F = none (no skill), S2 = registration law. Authors guess. |
| Chesterton's Fence | The pipeline law is kept whole; the skill documents it, never
  relaxes it. |
| IFR + conservation | IFR: an author produces a registerable hook from the checklist
  alone. Conservation: the skill cites the law; it adds none. |
| TRIZ separation | Knowledge axis: the contract moves from code prose into a checklist. |
| Knowledge-Hook binding | kgc_sensor_predicate: checklist rows mirror register_hook/1
  refusals (0xE20D class). |
| Red Witness court | Positive: a sample hook authored per the checklist passes
  register_hook/1 and the boundary court unchanged, exit 0. Negative: the checklist's
  banned-IRI and ticks: 9 examples refuse 0xE20D at the live pipeline, proving the
  checklist tracks law, not prose. |
| Status | OPEN |

## APO-AP-46 — Measured hook-evaluation latency court

| step | content |
|---|---|
| Classification | Measurement contradiction: PRD-CTQ-01 declares ticks <= 8 per hook;
  courts wire only the declared bound (ticks: 8; ticks: 9 refuses 0xE20D); nothing
  measures actual dispatch cost. UNVERIFIED_TARGET |
| Elenchus evidence | No benchmark measures EvaluateHook dispatch; the planlaw court
  carries the precedent shape (planlaw_integration_court_test.exs:1365). |
| Su-Field | S1 = dispatch cost, F = none (no measurement), S2 = CTQ-01. The budget floats. |
| Chesterton's Fence | The tick bound is kept; the court measures against it, never
  replaces it. |
| IFR + conservation | IFR: measured p50 dispatch cost sits under the declared budget.
  Conservation: the measurement observes; it adds no authority. |
| TRIZ separation | Parameter axis: cost is measured, not assumed from the bound. |
| Knowledge-Hook binding | kgc_sensor_predicate: benchmark gate over N real EvaluateHook
  dispatches against a declared p50 budget. |
| Red Witness court | Positive: a benchmark court measures N real dispatches against the
  declared p50 budget and exits 0 under it. Negative: a planted duplicate predicate pass
  doubles measured cost and flips the gate to exit 1; revert exits 0. |
| Status | OPEN |

## APO-AP-47 — Refusal-registry sense re-derivation gate

| step | content |
|---|---|
| Classification | Authority-drift contradiction: registry_parity checks a hardcoded
  banned-code map only (hook_court_static.exs:26); it never reads the live ~/sjira
  refusal_registry.toml. Registry codes re-sense over time, so emitted senses drift
  unverified. UNVERIFIED_TARGET |
| Elenchus evidence | hook_court_static.exs:26 pins banned codes as literals; no parse of
  the live registry exists. |
| Su-Field | S1 = registry sense, F = none (no live read), S2 = emitted senses. Drift floats. |
| Chesterton's Fence | The banned-code scan stays; the gate adds the live read, removing
  nothing. |
| IFR + conservation | IFR: every emitted sense matches a live registry row.
  Conservation: one refusal authority. |
| TRIZ separation | Time axis: senses re-derived at gate time, not frozen in literals. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse the live registry TOML; diff every
  emitted code and sense against live rows. |
| Red Witness court | Positive: the gate diffs every code emitted under lib/ash_pplan/
  hooks plus evaluate_hook.ex against live sense rows; a fixture registry copy with a
  mutated 0xE20D sense exits 1 naming the drift; the live registry exits 0. |
| Status | OPEN |

## APO-AP-48 — Cross-session drift-receipt consumer runner

| step | content |
|---|---|
| Classification | Consumption gap: WO-IFR-3 seals snapshot receipts (the emitter); no
  mechanism admits them at lane start, so foreign-session quiet-mutation observations
  stay narrated prose, not receipted evidence. UNVERIFIED_TARGET |
| Elenchus evidence | Snapshot receipts exist on disk; no runner re-derives a pin (sha
  match + mtime <= gate-time) before a lane consumes the observation. |
| Su-Field | S1 = foreign snapshot, F = none (no consumer), S2 = lane start. Evidence
  floats. |
| Chesterton's Fence | WO-IFR-1 freshness law stays; the runner applies it at consumption
  time. |
| IFR + conservation | IFR: a lane consumes only a re-derived observation. Conservation:
  admission follows re-derivation, never narration. |
| TRIZ separation | Time axis: foreign state admits only against pin law, never trusted. |
| Knowledge-Hook binding | kgc_sensor_predicate: per pin row, sha match + mtime <=
  gate-time, re-derived before admission. |
| Red Witness court | Positive: the consumer re-derives each snapshot pin before a lane
  consumes the observation; a genuine snapshot exits 0 and admits the porcelain state.
  Negative: a forged digest row exits 1 naming the row. |
| Status | OPEN |

## APO-AP-49 — Receipt document validator gate

| step | content |
|---|---|
| Classification | Receipt-honesty gap: emitted receipts carry no independent post-emission
  schema check; hook-court checks standing at emission only, and hand-written
  receipts/aporia_register_phase0.toml is consumed unvalidated. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court validates gates at emission time only; no gate
  re-parses the emitted receipt TOML; APO-AP-24 lints register entries, not receipts. |
| Su-Field | S1 = emitted receipt TOML, F = none (no post-emission validator), S2 =
  receipt claims. Claims float after emission. |
| Chesterton's Fence | Emission-time gate checks kept whole; the validator adds an
  independent post-emission read, removing nothing. |
| IFR + conservation | IFR: every emitted receipt re-parses against its declared schema.
  Conservation: gates_passed = gates rows; red_witness_count = red_witness rows. |
| TRIZ separation | Principle 34: receipt trust minted by an independent re-parse, not
  by the emitter's own care. |
| Knowledge-Hook binding | kgc_sensor_predicate: validator re-parses each receipt TOML
  for required sections, closed standing vocabulary, sha512 format, count consistency. |
| Red Witness court | Positive: a dropped gate row or a minted standing value exits 1
  naming the field; the current receipts exit 0. |
| Status | OPEN |

## APO-AP-50 — Runner emission-determinism court

| step | content |
|---|---|
| Classification | Determinism contradiction: bin/hook-court rewrites the receipt each
  run and nothing proves equal inputs give equal receipt bytes, so undeclared time or
  order-derived content can hide in receipts. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court:301 re-emits the receipt every run; no court diffs
  two same-input receipts; declared volatile fields are undocumented. |
| Su-Field | S1 = two same-input runs, F = none (no diff court), S2 = receipt bytes.
  Volatile content hides undeclared. |
| Chesterton's Fence | Receipt re-emission kept; the court only normalizes declared
  volatile fields (emitted_at, pin mtimes) before diffing. |
| IFR + conservation | IFR: equal inputs give byte-equal receipts modulo declared
  volatile fields. Conservation: nondeterminism is declared, never silent. |
| TRIZ separation | Time axis: volatile fields declared and normalized; hidden
  nondeterminism separated from receipt content. |
| Knowledge-Hook binding | kgc_sensor_predicate: two-run receipt diff after normalizing
  declared volatile fields; undeclared divergence names its field. |
| Red Witness court | Positive: two runs on an unchanged tree give an empty normalized
  diff, exit 0; a planted undeclared volatile field makes the diff nonzero and the
  court exits 1. |
| Status | OPEN |

## APO-AP-51 — Wave diff-ownership gate

| step | content |
|---|---|
| Classification | Ownership contradiction: fleet law gives each wave disjoint
  owned_paths, but no mechanical check binds a candidate diff to its lease; writes
  outside owned paths land silent. UNVERIFIED_TARGET |
| Elenchus evidence | hook-court records porcelain_count in the receipt and refuses
  nothing; no gate diffs git status --porcelain paths against wave lease rows. |
| Su-Field | S1 = working-tree diff path, F = none (no lease diff), S2 = wave lease.
  Off-lease writes pass. |
| Chesterton's Fence | The lease law is kept; the gate adds the mechanical path diff,
  removing nothing. |
| IFR + conservation | IFR: every diff path maps to a lease row. Conservation: diff
  paths = lease paths. |
| TRIZ separation | Space axis: ownership proven by a path diff, not by dispatch prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: git status --porcelain diffed against
  lease rows; an off-lease path names the refusal. |
| Red Witness court | Positive: a planted write outside the lease exits 1 naming the
  path; a clean leased run exits 0. |
| Status | OPEN |

## APO-AP-52 — Dependency-freeze gate

| step | content |
|---|---|
| Classification | Freeze contradiction: the zero-new-deps law is prose only; no gate
  diffs mix.exs and mix.lock against a declared set, so hook-surface waves can add
  dependencies unchallenged. UNVERIFIED_TARGET |
| Elenchus evidence | No gate or static-court row parses mix.exs deps or mix.lock; no
  diff against a pinned declared dep set exists anywhere in the court set. |
| Su-Field | S1 = resolved dependency, F = none (no freeze diff), S2 = declared dep set.
  New deps pass silent. |
| Chesterton's Fence | The declared dep set stays the baseline; the gate adds the diff
  with exemption rows, removing nothing. |
| IFR + conservation | IFR: every resolved dep maps to a declared row or an exemption.
  Conservation: deps = declared set + exemptions. |
| TRIZ separation | Parameter axis: the dep set is pinned and diffed, not narrated. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse mix.exs deps and mix.lock; diff
  against the pinned declared set with exemption rows. |
| Red Witness court | Positive: a planted dep exits 1 naming it; the declared set
  exits 0. |
| Status | OPEN |

## Canonical RDF encoding

`docs/aporia_register.trig` encodes this register as RDF 1.2 TriG with named graphs
(G_TBOX / G_CHARTER / G_TELEMETRY / G_DESIGN / G_VERDICT), public W3C/IEEE vocabulary
only (PROV-O, P-PLAN, OWL-Time, SHACL, EARL), `DCAT = false`, zero private HTTP IRIs,
and zero blank nodes (cycle 3: the `time:hasEnd` bnode became the named IRI
`ap:run-2026-12-29-end`). Parse-verified via `glaw rdf parse` this session (570 quads
across `APO-AP-01..52`, exit 0); the parse receipt lives in
`receipts/aporia_register_phase0.toml`. The extended runner's `trig` gate (RW-HP-004's
positive counterpart) validates the sibling `priv/ontology/aporia_resolutions.trig`; this
docs-scoped register is parse-gated coordinator-side.

## Parallel register (concurrent session)

A second register exists from the concurrent session: `priv/ontology/aporia_resolutions.trig`
(urn:oid:…0.20.41 child namespace; initially ~174 quads hand-counted when machine parse
was BLOCKED in the early audit lane, subsequently parse-verified exit 0 via `glaw rdf
parse` in `bin/hook-court` gate 12) + `docs/aporia_court_v27_1_1.md` (AP-01..AP-05: refusal-code migration,
frozen-file trims, compile reality, durability wiring, store hardening). The two registers
are disjoint in subject matter and ID space (`AP-` vs `APO-AP-`) with zero cross-reference.
Carried Stage-1 findings against that surface: 6 bare-assertion court-doc claims with no
gate row (worst: "compile --warnings-as-errors exits 0", aporia_court doc :91); the saga
wiring court (`test/durable/saga_steps_wiring_court_test.exs`) is executed by no gate; two
committed chronon tests (`worker_and_parity_test.exs:50-59`,
`joe_armstrong_regression_court_test.exs:140-148`) are predicted red under the strict
`gate.ex` required-inputs rewrite, unwitnessed by any gate. These stay with the owning
session/operator — not repaired from this side. As-of note (2026-12-30 00:26): the two
predicted-red chronon tests were confirmed red by the coordinator's Stage-3B gate (6
failures, all `0xE101`), then repaired coordinator-side because they blocked the
coordinator's own verification ladder (batch-fix cycle 1: `full_proposal/1` fixtures in
both court files, 7 sites wrapped; full 6-file ladder re-run 00:32 exit 0, 113 passed /
0 failures / 6 excluded, and `bin/hook-court` re-run 00:52 exit 0, 10/10 gates,
RW-HP-001..004 DETECTED). The doc-claim and gate-coverage findings stay with the foreign
session/operator.
