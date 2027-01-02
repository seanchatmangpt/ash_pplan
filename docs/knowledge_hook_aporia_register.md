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

## APO-AP-53 — PccfV2 epoch-chain receipt ledger court

| step | content |
|---|---|
| Classification | Chain-integrity gap: PccfV2Gate verifies one envelope only; nothing binds
  epoch N+1 to epoch N, so dropped or forged epoch receipts stay undetected. UNVERIFIED_TARGET |
| Elenchus evidence | verify/2 checks a single envelope; replay law lives in the caller-owned
  last_epoch (hooks/pipeline.ex:108,363). |
| Su-Field | S1 = epoch N+1 envelope, F = none (no chain binding), S2 = epoch N receipt. The
  chain floats. |
| Chesterton's Fence | Single-envelope verify/2 law kept whole; the ledger adds linkage
  between envelopes, removing nothing. |
| IFR + conservation | IFR: epoch N+1 verifies only against epoch N's sealed receipt.
  Conservation: one epoch sequence, zero gaps. |
| TRIZ separation | Time axis: epochs chained by receipt linkage, not caller bookkeeping. |
| Knowledge-Hook binding | kgc_sensor_predicate: ledger verify walks deontic headers; a
  break names the epoch. |
| Red Witness court | Positive: chain three sealed envelopes through their deontic headers;
  the ledger verify exits 0. Drop or reorder epoch 2; verify exits nonzero naming the break.
  Today every survivor envelope passes verify/2, so the planted break must flip exit 0 to
  exit 1 (non-vacuous). |
| Status | OPEN |

## APO-AP-54 — Register status-evidence coupling gate

| step | content |
|---|---|
| Classification | Status-inflation gap: no gate couples a register Status value to its
  evidence class, so a RESOLVED status on UNVERIFIED_TARGET evidence passes.
  UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-24 checks entry shape only (missing rows, minted tags); the
  Status-to-evidence coupling is unchecked. |
| Su-Field | S1 = Status claim, F = none (no coupling check), S2 = evidence class. Inflation
  passes. |
| Chesterton's Fence | The APO-AP-24 shape lint is kept; the gate adds the status-to-evidence
  map, removing nothing. |
| IFR + conservation | IFR: a RESOLVED-class status carries executed evidence only.
  Conservation: one status vocabulary, one evidence map. |
| TRIZ separation | Parameter axis: status is minted from evidence class, not authorial hope. |
| Knowledge-Hook binding | kgc_sensor_predicate: lint diffs each entry Status against its
  evidence tag class. |
| Red Witness court | Positive: the lint runs over all entries and exits 0 today (52 at
  proposal time). Plant Status: RESOLVED on APO-AP-06 (its evidence rows are UNVERIFIED_TARGET);
  the lint exits 1 naming APO-AP-06; revert restores exit 0. |
| Status | OPEN |

## APO-AP-55 — PRD refusal-code conformance court

| step | content |
|---|---|
| Classification | Declared-set gap: the PRD section 4 refusal-code set has no diff against
  emitted codes, so conformance to the PRD declaration is unproven. UNVERIFIED_TARGET |
| Elenchus evidence | Parity gates cover TTL-code (APO-AP-33), emission-court (APO-AP-36),
  manifest-code (APO-AP-38), registry-code (APO-AP-47); the PRD declared set is undiffed. |
| Su-Field | S1 = PRD-declared code, F = none (no set diff), S2 = emitted codes. The
  declaration floats. |
| Chesterton's Fence | The four parity gates are kept; the court adds the PRD declared-set
  diff, removing nothing. |
| IFR + conservation | IFR: emitted codes equal the PRD-declared set. Conservation: one
  declared authority per code. |
| TRIZ separation | Space axis: conformance proven by a set diff, not by prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: diff the PRD declared set against emissions
  under lib/ash_pplan/hooks plus evaluate_hook.ex. |
| Red Witness court | Positive: diff the PRD-declared code set against codes emitted under
  lib/ash_pplan/hooks plus evaluate_hook.ex. Equal sets exit 0; any declared-but-unemitted or
  emitted-but-undeclared code exits 1 naming the code and file:line. |
| Status | OPEN |

## APO-AP-56 — Aporia register-to-order binding gate

| step | content |
|---|---|
| Classification | Binding gap: OPEN register ids and the execution order share zero
  cross-reference, so the two backlogs drift apart ungated. UNVERIFIED_TARGET |
| Elenchus evidence | 48 OPEN register entries and IMPLEMENTATION_EXECUTION_ORDER.toml share
  zero cross-reference (grep: 0 matches at proposal time); P0-7 QUEUED_ON drift (APO-AP-10)
  shows the two backlogs drift without a binding gate. |
| Su-Field | S1 = OPEN register id, F = none (no binding gate), S2 = wave row. Backlogs
  drift. |
| Chesterton's Fence | Both backlogs stay authoritative; the gate binds ids to rows, it
  edits neither file. |
| IFR + conservation | IFR: every OPEN id maps to a wave row or a declared carry-over row.
  Conservation: register ids = order rows + carry-overs. |
| TRIZ separation | Principle 34: binding minted by the id-to-row diff, not authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse OPEN ids and wave rows; the diff
  names every unbound id. |
| Red Witness court | Positive: parse OPEN APO-AP ids from
  docs/knowledge_hook_aporia_register.md and wave rows from
  IMPLEMENTATION_EXECUTION_ORDER.toml; run the gate. Expected today: exit 1 naming every
  unbound OPEN id. After each id maps to a wave row or a declared carry-over row: exit 0.
  Plant fixture id APO-AP-56 as unbound: exit flips back to 1 (non-vacuous). |
| Status | OPEN |

## APO-AP-57 — PRD CTQ-to-court binding gate

| step | content |
|---|---|
| Classification | Declared-coverage gap: the PRD declares CTQ-01..08 but only CTQ-01/03/04/08
  bind APO-AP entries, so CTQ-02/05/06/07 carry zero executed court rows. UNVERIFIED_TARGET |
| Elenchus evidence | PRD declares CTQ-01..08; the register binds CTQ-01 (APO-AP-46), CTQ-03
  (APO-AP-14), CTQ-04 (APO-AP-42), CTQ-08 (APO-AP-15); CTQ-02/05/06/07 appear in no entry. |
| Su-Field | S1 = declared CTQ id, F = none (no coverage diff), S2 = executed gate row.
  Declared targets float. |
| Chesterton's Fence | The four bound CTQ entries stay authoritative; the gate adds the
  coverage diff, it edits neither the PRD nor the register. |
| IFR + conservation | IFR: every declared CTQ id maps to an executed court/gate row.
  Conservation: declared ids = bound rows. |
| TRIZ separation | Principle 34: coverage minted by the CTQ-to-row diff, not authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse the PRD CTQ table; the diff names
  every declared id with no executed row. |
| Red Witness court | Positive: diff each PRD CTQ id against executed court/gate rows. Today
  the gate exits 1 naming CTQ-02/05/06/07; it exits 0 only when each id binds an executed
  row; planting a prose-only bound claim keeps exit 1 (non-vacuous). |
| Status | OPEN |

## APO-AP-58 — Aporia-loop saturation runner

| step | content |
|---|---|
| Classification | Saturation contradiction: 50 of 57 register entries stay OPEN and no
  instrument computes findings-per-wave or regression rate from receipts and statuses, so
  the ARIZ loop cannot prove convergence or flag tautological lanes. UNVERIFIED_TARGET |
| Elenchus evidence | Status lines live in docs/knowledge_hook_aporia_register.md and
  gate-exit rows live in receipts/*.toml ([[receipt_meta.gates]]); no runner joins them
  into a per-session series; APO-AP-24/54 lint entry shape and status-evidence coupling,
  not saturation trend. |
| Su-Field | S1 = per-session Status and gate-exit rows, F = none (no series runner),
  S2 = ARIZ convergence claim. The claim floats. |
| Chesterton's Fence | The register and the receipts stay authoritative; the runner reads
  both, it edits neither file. |
| IFR + conservation | IFR: convergence is computed from receipts and statuses, not
  narrated. Conservation: every series row derives from on-disk rows. |
| TRIZ separation | Measurement axis: saturation computed as an SPC series, not claimed. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse Status lines plus gate-exit rows;
  emit open/resolved/regressed counts per session. |
| Red Witness court | Positive: a runner (e.g. bin/aporia-spc) reads Status lines from
  docs/knowledge_hook_aporia_register.md plus gate-exit rows from receipts/*.toml and
  emits a per-session open/resolved/regressed series. Executable check: current receipts
  exit 0 with a computed series; a planted receipt claiming resolutions with zero gate
  exit rows flips the classification to exit 1 (tautology signal); a synthetic all-OPEN
  session flips it back to active. A run that cannot flip on both plants is VACUOUS. |
| Status | OPEN |

## APO-AP-59 — Hook epoch-state durability court

| step | content |
|---|---|
| Classification | Durability contradiction: last_epoch is host-owned replay state
  (evaluate_hook.ex:22) with no store binding; no court proves restart survival and
  stale-epoch refusal, so the 0xE201 replay law floats as prose. UNVERIFIED_TARGET |
| Elenchus evidence | evaluate_hook.ex:22 declares last_epoch as host-owned with no
  Durable.Store binding; APO-AP-23 courts same-epoch concurrency and APO-AP-53 courts
  receipt-chain linkage; restart survival is courted by neither. |
| Su-Field | S1 = persisted epoch N, F = none (no store binding), S2 = stale dispatch.
  Restart resets the epoch. |
| Chesterton's Fence | The replay-epoch refusal law is kept whole; only its state gains
  a durable store binding. |
| IFR + conservation | IFR: an epoch survives process restart and refuses stale dispatch.
  Conservation: one epoch sequence per store. |
| TRIZ separation | Time axis: epochs persist across restarts, not in process memory. |
| Knowledge-Hook binding | kgc_sensor_predicate: epoch N persisted through
  AshPPlan.Reactor.Durable.Store.Dets; dispatch at epoch <= N refuses 0xE201. |
| Red Witness court | Positive: persist epoch N through AshPPlan.Reactor.Durable.Store.Dets,
  restart the owning process, then dispatch with candidate epoch <= N: the 0xE201 refusal
  court exits 0. Non-vacuity flip: the same dispatch on a fresh stateless process must
  admit (fresh state has no epoch history), proving the refusal came from persisted state.
  A green refusal run that also passes on the stateless process is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-60 — Sibling-register receipt claim-binding court

| step | content |
|---|---|
| Classification | Claim-binding contradiction: bin/hook-court:256-257 hardcodes
  ap_count = 5 and resolved_codes AP-01..AP-05; gate 12 only parses the trig, so a
  renamed or added resolution drifts from the receipt claim. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court:256-257 pins ap_count and resolved_codes as
  literals; gate 12 parses priv/ontology/aporia_resolutions.trig but diffs its codes
  against no receipt claim; APO-AP-17 diffs md-vs-TriG IDs and APO-AP-49 checks receipt
  schema, neither binds the two. |
| Su-Field | S1 = trig resolution code, F = none (no claim diff), S2 = receipt summary.
  Rename drifts silent. |
| Chesterton's Fence | Gate 12's trig parse stays; the court adds the code diff,
  removing nothing. |
| IFR + conservation | IFR: receipt claims derive from the parsed trig. Conservation:
  ap_count = parsed resolution-code count. |
| TRIZ separation | Principle 34: claims minted by the trig parse, not hardcoded
  literals. |
| Knowledge-Hook binding | kgc_sensor_predicate: extract resolution codes from gate 12's
  trig parse; diff against aporia_court_summary literals. |
| Red Witness court | Positive: a court extracts resolution codes from
  priv/ontology/aporia_resolutions.trig (gate 12's own parse) and diffs them against the
  receipt's aporia_court_summary literals. Renaming AP-01 inside the trig exits 1 naming
  the drifted code; reverting exits 0. A court that still exits 0 after the rename plant
  is VACUOUS. |
| Status | OPEN |

## APO-AP-61 — Hook IRI allowlist parity gate

| step | content |
|---|---|
| Classification | Allowlist drift: @allowed_hook_iris hand-copies TTL trust-graph IRIs with no
  parity gate; APO-AP-38 courts ring0 engines only. UNVERIFIED_TARGET |
| Elenchus evidence | hooks/pipeline.ex:30-37 hand-copies the six trust-graph IRIs declared in
  knowledge_hooks.ttl; no gate diffs code against the TTL, so TTL IRI drift passes ungated. |
| Su-Field | S1 = TTL trust-graph IRI, F = none (no diff), S2 = code allowlist. Field drops S1. |
| Chesterton's Fence | The verbatim allowlist copy is kept; the fence served authorship, not
  parity. |
| IFR + conservation | IFR: code IRIs image the TTL trust graph. Conservation: one IRI set. |
| TRIZ separation | Space axis: parity proven by a TTL diff, not a verbatim claim. |
| Knowledge-Hook binding | kgc_sensor_predicate: diff @allowed_hook_iris vs TTL trust-graph
  IRIs; refuse drift. |
| Red Witness court | Positive: a static gate diffs @allowed_hook_iris (pipeline.ex:30-37)
  against TTL-declared trust-graph IRIs in knowledge_hooks.ttl; renaming G_QUARANTINE in the
  TTL flips exit 0 to 1 naming the drifted IRI; revert restores exit 0. |
| Status | OPEN |

## APO-AP-62 — Compensator allowlist declared-authority gate

| step | content |
|---|---|
| Classification | Authority gap: enforcement unwind executes caller-supplied {m,f,args}
  compensators; no declared law bounds caller allowlists. UNVERIFIED_TARGET |
| Elenchus evidence | enforcement.ex:105-110 applies caller-supplied {m,f,args} via
  Kernel.apply during unwind; default-deny bounds execution, but no declared {m,f} rows bound
  caller allowlists, and no entry covers the MFA surface. |
| Su-Field | S1 = caller-allowlisted {m,f}, F = none (no declared rows), S2 = unwind
  authority. The MFA floats. |
| Chesterton's Fence | Default-deny enforcement is kept whole; the gate adds declared
  authority rows, removing nothing. |
| IFR + conservation | IFR: every allowlisted compensator MFA maps to a declared row.
  Conservation: allowlists = declared rows. |
| TRIZ separation | Authority axis: MFA authority minted by declared rows, not caller prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: caller compensator allowlists diffed
  against declared {m,f} rows in hook_dispatch.toml or the overlay TTL. |
| Red Witness court | Positive: declared compensator MFA rows land in hook_dispatch.toml or
  the overlay TTL; a gate refuses a caller allowlisting an undeclared {m,f}: planting
  {Foo,:bar,[]} in a test caller exits 1 naming the MFA; declared rows exit 0. |
| Status | OPEN |

## APO-AP-63 — Court runner shell-lint gate

| step | content |
|---|---|
| Classification | Emitter gap: bin/hook-court emits the receipt trust anchor with zero
  static shell analysis. UNVERIFIED_TARGET |
| Elenchus evidence | Witnessed IFS row-collapse at bin/hook-court:73-76 and the P0-4
  heredoc inflation class carry no static analysis; APO-AP-40/50 court receipts, not the
  emitter script. |
| Su-Field | S1 = shell defect in the runner, F = none (no lint), S2 = receipt trust anchor.
  Defects pass silent. |
| Chesterton's Fence | The runner is kept whole; the lint scans it, it edits nothing. |
| IFR + conservation | IFR: the receipt emitter lints clean under a pinned analyzer.
  Conservation: lint findings = shell defects. |
| TRIZ separation | Principle 34: emitter trust minted by a lint run, not authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: pinned shellcheck under env -i over
  bin/hook-court; absent shellcheck must refuse loud, never fake-pass. |
| Red Witness court | Positive: pinned shellcheck under env -i scans bin/hook-court; the
  clean runner exits 0; planting the witnessed IFS-collapse row pattern exits 1;
  shellcheck absent exits 2 refuse-loud, never a silent pass. |
| Status | OPEN |

## APO-AP-64 — Order-wave gate replay runner

| step | content |
|---|---|
| Classification | Runner gap: IMPLEMENTATION_EXECUTION_ORDER.toml declares W0..W4 gate commands,
  but no capability re-runs them at current HEAD or receipts per-wave exits; QUEUED_ON statuses
  drift from landed waves (P0-7). UNVERIFIED_TARGET |
| Elenchus evidence | [[waves]] rows carry gate strings with no parser or runner; P0-7 sits
  consolidated in APO-AP-10 with no owning court in this repo. |
| Su-Field | S1 = wave gate string, F = none (no runner), S2 = wave status. Statuses drift. |
| Chesterton's Fence | Declared gate strings stay authoritative; the runner executes them,
  emits one receipt row per wave, and edits no wave row. |
| IFR + conservation | IFR: every wave gate re-runs at HEAD and yields one exit row.
  Conservation: receipt rows = wave rows. |
| TRIZ separation | Principle 34: per-wave exits minted by executed gates, not QUEUED_ON prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse each [[waves]] gate string; run under
  env -i; one exit row per wave. |
| Red Witness court | Positive: bin/wave-gate-replay parses each [[waves]] gate string, runs
  it under env -i, and emits one exit row per wave into a TOML receipt. Green: exit 0 with
  W0..W4 rows. A planted red gate flips exit 1 naming the wave id; a QUEUED_ON wave whose
  depends_on rows all landed flips exit 1 naming the stale status. A row with no executed
  exit is VACUOUS. |
| Status | OPEN |

## APO-AP-65 — Cross-repo PccfV2 consumer ABI probe

| step | content |
|---|---|
| Classification | Court gap: ash_graphlaw pins @pccf_len 736 and @abi_version 1 against the
  ABI v2 sha512 law (P1-18); APO-AP-14 courts Ring1/Ring0 only, no court proves consumer
  pins. UNVERIFIED_TARGET |
| Elenchus evidence | P1-18: consumer pin constants in a foreign repo; ABI v2 law declares the
  full length and 128 lowercase-hex sha512. |
| Su-Field | S1 = consumer pin constant, F = none (no probe), S2 = ABI v2 law. Pins drift. |
| Chesterton's Fence | The APO-AP-14 Ring1/Ring0 replay court is kept; the probe adds the
  consumer-pin read, removing nothing. |
| IFR + conservation | IFR: consumer pins match the declared ABI law. Conservation: one ABI
  per wire. |
| TRIZ separation | Space axis: consumer parity proven by a cross-repo read-only probe, not
  prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse pin constants; diff against the
  declared length and hex law. |
| Red Witness court | Positive: a read-only probe parses the ash_graphlaw pin constants and
  diffs them against the ABI v2 law (declared length, 128 lowercase-hex sha512). Today it
  exits 1 naming the drifted pin. Conformant pins exit 0. A probe that skips the foreign
  read yet exits 0 is VACUOUS; an absent repo exits 2 refuse-loud. |
| Status | OPEN |

## APO-AP-66 — Overlay vocabulary authority gate

| step | content |
|---|---|
| Classification | Authority gap: knowledge_hooks.ttl vocabulary has no diff against the
  declared graphlaw kh: authority (P1-13); parity gates 33/47/61 diff code, registry, or
  PRD, never TTL against law. UNVERIFIED_TARGET |
| Elenchus evidence | kh: terms in knowledge_hooks.ttl; the graphlaw-declared kh: authority
  set; no TTL-vs-law diff exists in any gate. |
| Su-Field | S1 = kh: term, F = none (no authority diff), S2 = graphlaw law. Terms float. |
| Chesterton's Fence | APO-AP-26 shape law and APO-AP-33 code parity are kept; the gate adds
  the authority diff, removing nothing. |
| IFR + conservation | IFR: every kh: term is a member of the declared authority set.
  Conservation: one vocabulary authority. |
| TRIZ separation | Authority axis: vocabulary membership proven by a law diff, not
  authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: a read-only glaw query extracts kh: terms;
  the set diff names off-authority terms. |
| Red Witness court | Positive: a gate reads kh: terms from knowledge_hooks.ttl and diffs
  them against the graphlaw-declared authority set via a read-only glaw query. An
  off-authority term exits 1 naming it. Full membership exits 0. glaw absent or the query
  failing exits 2, never a silent pass. |
| Status | OPEN |

## APO-AP-67 — Receipt pin-existence gate

| step | content |
|---|---|
| Classification | Pin-integrity gap: receipts pin artifact digests and no gate probes the
  pinned paths; wave_W2_seal.toml:52-72 pins absent artifacts with no supersede row
  (P0-5); APO-AP-39 courts future overwrites, APO-AP-49 checks schema. UNVERIFIED_TARGET |
| Elenchus evidence | receipts/wave_W2_seal.toml:52-72 pins absent artifacts; no gate tests
  pin existence or digest match. |
| Su-Field | S1 = sha-pinned path, F = none (no existence probe), S2 = pin claim. Pins
  dangle. |
| Chesterton's Fence | APO-AP-39 archive law and APO-AP-49 schema law are kept; the gate
  adds the pin probe, removing nothing. |
| IFR + conservation | IFR: every pinned path exists and digests to its pin. Conservation:
  pins = artifacts. |
| TRIZ separation | Principle 34: pin truth minted by an existence-and-digest probe, not
  emission care. |
| Knowledge-Hook binding | kgc_sensor_predicate: per pin row, path existence plus digest
  re-derivation. |
| Red Witness court | Positive: a gate reads every sha-pinned path in receipts/*.toml and
  tests existence plus digest match against the pin. Today it exits 1 naming
  wave_W2_seal.toml:52-72. After supersede rows or restored artifacts, exit 0. Re-planting
  one dangling pin flips exit 0 back to 1; unparsable TOML exits 2, never silent-pass. |
| Status | OPEN |

## APO-AP-68 — Version-skew gate

| step | content |
|---|---|
| Classification | Declared-source gap: CHANGELOG.md and mix.exs declare the version twice
  and no gate compares them; the P0-9 skew was resolved by a manual re-measure only.
  UNVERIFIED_TARGET |
| Elenchus evidence | P0-9: CHANGELOG.md:3 vs mix.exs:4 skew once; resolution was a manual
  re-measure; no gate compares the two declared version sources. |
| Su-Field | S1 = declared version source, F = none (no diff gate), S2 = release version.
  Skew repeats. |
| Chesterton's Fence | Both declared sources stay authoritative; the gate diffs them and
  edits neither file. |
| IFR + conservation | IFR: both declared versions are equal at any gate time. Conservation:
  one release version, two mirrors. |
| TRIZ separation | Principle 34: version parity minted by the diff, not manual re-measure. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse the mix.exs project version and the
  CHANGELOG.md head entry; diff. |
| Red Witness court | Positive: a gate parses the mix.exs project version and the
  CHANGELOG.md head entry and diffs them. Equal exits 0. Bump mix.exs only: exit 1 names
  both file:line. Restore: exit 0. An unparsable version exits 2, never 0. |
| Status | OPEN |

## APO-AP-69 — Remote-compute wire-receipt grounding court

| step | content |
|---|---|
| Classification | Receipt-grounding contradiction: RemoteCompute.parse_and_verify_receipt/2
  verifies TOML shape, standing vocabulary, and sha512 format only, so a wire receipt whose
  claims never re-derive against local HEAD or disk admits (distinct from APO-AP-49 schema
  re-parse and APO-AP-67 pin probes: those read receipts/*.toml, not the wire admission
  surface). UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex:1095-1101 verify_baseline_head/1 regex-checks
  40-hex only and never compares against git rev-parse HEAD; :1170-1176 requires any
  *_sha512 key present and :1178+ regex-checks its format, never re-deriving an on-disk
  artifact digest; the module is untracked in the working tree. |
| Su-Field | S1 = wire-receipt claim (baseline_head, artifact_sha512), F = shape-only
  verification, S2 = local HEAD and on-disk artifacts. Field skips grounding; forged
  receipts admit. |
| Chesterton's Fence | The shape, standing, and format checks are kept whole; the court
  adds grounding re-derivation, removing nothing. |
| IFR + conservation | IFR: every admitted wire-receipt claim re-derives against local
  ground truth. Conservation: admission follows grounding, never shape alone. |
| TRIZ separation | Time axis: claims re-derived at admission time against live HEAD
  and disk, never trusted from the wire. |
| Knowledge-Hook binding | kgc_sensor_predicate: baseline_head diff vs git rev-parse HEAD
  plus per-key artifact digest re-derivation; refuse law: typed 0xE620-class refusal
  naming the ungrounded field. |
| Red Witness court | Positive: feed parse_and_verify_receipt/2 a well-formed receipt whose
  baseline_head differs from git rev-parse HEAD, and one whose artifact_sha512 digests no
  on-disk artifact; each returns a typed refusal naming the ungrounded field; the same
  receipt bound to real HEAD plus a real artifact digest admits; a court that stays green
  on the forged pair is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-70 — Envelope target-repo boundary gate

| step | content |
|---|---|
| Classification | Boundary gap: RemoteCompute.build_prompt/1 (:255) and plan_loop/1
  (:451) accept any caller-supplied target_repo (:257; default /Users/sac/ash_pplan at
  :183); remote agents actuate outside session PreToolUse guards, so envelopes can target
  quarantined or protected roots (for example /Users/sac/fmam) unchecked.
  UNVERIFIED_TARGET |
| Elenchus evidence | No allowlist or boundary check exists on target_repo in the module
  (grep this session: target handling sits at :183/:217/:237/:257 only, none an
  allowlist). |
| Su-Field | S1 = envelope target_repo, F = none (no allowlist), S2 = protected roots.
  Off-allowlist targets pass silent. |
| Chesterton's Fence | The prompt-build and plan-loop surfaces stay whole; the gate adds
  a declared allowlist, removing nothing. |
| IFR + conservation | IFR: every target_repo maps to a declared allowlist row.
  Conservation: targets = allowlist rows; protected roots refuse. |
| TRIZ separation | Space axis: the actuation boundary enforced by an allowlist diff,
  not by dispatch prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: target_repo diffed against the declared
  allowlist before envelope build and loop start; refuse law: typed boundary refusal
  naming the rejected target. |
| Red Witness court | Positive: a gate over build_prompt/1 and plan_loop/1 opts refuses
  target_repo /Users/sac/fmam and one undeclared repo path, each exit 1 naming the
  boundary; the default /Users/sac/ash_pplan exits 0; a missing allowlist input exits 2
  refuse-loud, never a silent pass; re-planting a protected root flips exit 0 back to 1. |
| Status | OPEN |

## APO-AP-71 — Fixed-sleep court gate

| step | content |
|---|---|
| Classification | No-sleep contradiction: test/ and bin/ carry fixed `Process.sleep`
  coordination sites and the court ladder has no sleep gate. UNVERIFIED_TARGET |
| Elenchus evidence | 16 fixed `Process.sleep` sites in test/ (dets_test.exs:388,
  ring_buffer_test.exs:199, worker_and_parity_test.exs:34); bin/hook-court wires no
  sleep-scan gate; sibling repos enforce the doctrine mechanically. |
| Su-Field | S1 = fixed sleep site, F = none (no scan gate), S2 = gate verdict. Time
  substitutes for observation. |
| Chesterton's Fence | Lawful scheduling sites (option-driven fixtures, :infinity parkers)
  join an audited allowlist; the gate classifies each site, it deletes none. |
| IFR + conservation | IFR: tests poll observables under a deadline. Conservation: every
  site is bounded-poll, classified, or refused. |
| TRIZ separation | Time axis: bounded polls observe convergence within budget; sleeps
  separate from coordination. |
| Knowledge-Hook binding | kgc_sensor_predicate: sleep-scan over test/ and bin/ naming
  each unclassified site; scanner absence refuses loud. |
| Red Witness court | Positive: bin/hook-court gains a sleep-scan gate over test/ and
  bin/: today it exits 1 naming each unclassified site; after sites convert to bounded
  polls or join the audited allowlist (option-driven fixtures, :infinity parkers), it
  exits 0; re-planting one unclassified Process.sleep flips exit 0 to 1 (non-vacuous);
  a missing scanner binary exits 2, never a silent pass. |
| Status | OPEN |

## APO-AP-72 — Dual-witness leg-failure court

| step | content |
|---|---|
| Classification | Failure-path gap: RemoteCompute DualWitnessReactor legs send collector
  failure and compensation messages, but the court file wires zero failure-path rows, so
  leg-crash compensation semantics stay unproven. UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex:70,78,113 send `{:leg_failed, :remote, reason}`
  and compensator messages; the court file carries zero failure-path rows. |
| Su-Field | S1 = failing remote leg, F = none (no court row), S2 = compensation
  semantics. The semantics float. |
| Chesterton's Fence | The leg success-path court is kept; the court adds failure-path
  rows, removing nothing. |
| IFR + conservation | IFR: a failing leg reaches the collector and runs its compensator.
  Conservation: a compensator error fails the reactor, never silent. |
| TRIZ separation | Principle 34: failure semantics minted by executed rows, not prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: collector receives
  `{:leg_failed, :remote, reason}`; compensator result observed as data. |
| Red Witness court | Positive: a court drives DualWitnessReactor with a failing remote
  leg: the collector receives `{:leg_failed, :remote, reason}`, then the leg compensator
  runs; a compensator returning `{:error, comp_err}` fails the reactor, exit 0. Negative:
  a planted silent leg that crashes without sending flips the court to exit 1; revert
  restores exit 0. |
| Status | OPEN |

## APO-AP-73 — Envelope script exec-token scan gate

| step | content |
|---|---|
| Classification | Fail-open envelope gap: build_prompt/1 embeds the caller script verbatim and plan_loop/1
  forwards it to the PTY argv seam, while check_no_adhoc_exec guards only the pipeline path
  (distinct from APO-AP-70 target_repo boundary and APO-AP-18 pipeline IRI content).
  UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex:256,262 embed the script verbatim; plan_loop/1 forwards it
  (:488 build_prompt call; argv seam at :494); check_no_adhoc_exec guards only :289,:341 — the
  envelope path carries no token scan. |
| Su-Field | S1 = forbidden exec token in the caller script, F = none (no envelope scan), S2 = PTY
  argv. The token rides the envelope. |
| Chesterton's Fence | The pipeline-path check_no_adhoc_exec refusals stay whole; the denylist only
  extends to the envelope entrypoints. |
| IFR + conservation | IFR: no caller script reaches the PTY seam with a forbidden exec token.
  Conservation: one denylist over every path to the seam. |
| TRIZ separation | Coverage axis: the token scan applied at envelope build, not only at the
  pipeline site. |
| Knowledge-Hook binding | kgc_sensor_predicate: exec-token scan in build_prompt/1 and
  plan_loop/1; canonical_refusal_slot: typed 0xE101-class refusal naming the token. |
| Red Witness court | Positive: call build_prompt(script: ":os.cmd(\"x\")") and
  plan_loop(script: ":os.cmd(\"x\")"): each must return a typed 0xE101-class refusal naming the
  token, while the clean env -i control script still builds and exits 0. Today both entrypoints
  admit the planted token (no scan on the envelope path), so the court starts red and flips green
  only after the denylist reaches build_prompt/plan_loop; re-planting one forbidden token must
  flip exit 0 back to 1. |
| Status | OPEN |

## APO-AP-74 — Hook repair-delta compensation court

| step | content |
|---|---|
| Classification | Compensation-semantics gap: enforce(:repair) emits a bounded CONSTRUCT8 delta and
  saga_rollback compensators exist, but no court proves a repair delta unwinds; compensate/4 landed
  only in Durable steps. UNVERIFIED_TARGET |
| Elenchus evidence | enforcement.ex:40-49 enforce(:repair) applies the bounded delta; :51-59
  enforce(:saga_rollback) walks compensators (unwind at :105, Kernel.apply at :107); compensate/4
  landed only in Durable.Steps.{Dispatch,Poll}. |
| Su-Field | S1 = applied repair delta, F = none (no unwinding court), S2 = graph state. The delta
  stays applied. |
| Chesterton's Fence | The bounded CONSTRUCT8 repair law and saga_rollback compensators stay whole;
  the court only proves a declared compensator reverts the delta. |
| IFR + conservation | IFR: a repair delta unwinds to the pre-delta graph digest through one declared
  compensator. Conservation: unwind applies inverse triples; zero fresh writes. |
| TRIZ separation | Time axis: compensation proven by an executed revert, not narrated intent. |
| Knowledge-Hook binding | kgc_sensor_predicate: graph digest equality pre-delta vs
  post-rollback; canonical_refusal_slot: 0xE302-class on a failed compensator; court exit 1 under a
  no-op plant (VACUOUS guard). |
| Red Witness court | Positive: drive enforce(:repair, ...) to obtain the bounded delta, then
  enforce(:saga_rollback, ...) with one declared compensator that reverts the applied triples;
  assert the graph digest equals the pre-delta digest, exit 0. Plant a no-op compensator: the court
  must exit 1; revert restores exit 0. A green run that also passes under the no-op plant is
  VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-75 — Remote-loop bounded-runtime court

| step | content |
|---|---|
| Classification | Runtime contradiction: plan_loop/1 builds the remote-agent argv with no
  wall-clock deadline or step budget, so an unbounded remote leg blocks the verification
  ladder indefinitely and burns quota. UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex greps clean for timeout/deadline/budget rows in
  plan_loop/1 (:451+); the argv seam (:494) forwards unbounded. |
| Su-Field | S1 = remote-agent leg, F = none (no budget field), S2 = ladder runtime. The leg
  runs unbounded. |
| Chesterton's Fence | The plan_loop argv seam and the dual-witness legs stay whole; the
  court adds declared budget inputs, removing nothing. |
| IFR + conservation | IFR: the remote leg terminates within the declared wall clock and step
  budget. Conservation: budgets are declared inputs, never hardcoded constants. |
| TRIZ separation | Time axis: runtime bounded by a declared deadline and step budget, not
  by hope. |
| Knowledge-Hook binding | kgc_sensor_predicate: plan_loop/1 accepts declared wall-clock and
  step-budget inputs; overrun returns typed data naming the exhausted budget row. |
| Red Witness court | Positive: the court drives plan_loop/1 with a declared wall-clock and
  step budget and exits 0; a planted unbounded leg flips exit 1 naming the missing budget
  row; a missing budget input exits 2 refuse-loud, never a silent pass. |
| Status | OPEN |

## APO-AP-76 — Envelope secret-egress scan gate

| step | content |
|---|---|
| Classification | Egress contradiction: build_prompt/1 embeds the caller script verbatim
  and no redaction path exists, so credential literals ride the envelope to external agents
  (distinct from APO-AP-73 exec tokens). UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex:256,262 embed the script verbatim; the module greps
  clean for secret/credential/redact rows. |
| Su-Field | S1 = token-shaped literal in the caller script, F = none (no redaction), S2 =
  external agent. The secret rides the envelope. |
| Chesterton's Fence | Verbatim script embedding stays for lawful content; the gate adds a
  redaction denylist, removing nothing. |
| IFR + conservation | IFR: no credential literal reaches the envelope. Conservation: one
  denylist over the envelope build path. |
| TRIZ separation | Principle 2 (taking out): secrets separated from the envelope before
  build. |
| Knowledge-Hook binding | kgc_sensor_predicate: token-shaped literal scan in build_prompt/1
  against a declared denylist; typed refusal naming the matched literal. |
| Red Witness court | Positive: call build_prompt/1 with a script embedding a token-shaped
  literal: today it admits, so the gate starts red and exits 1 naming the literal; after the
  redaction denylist lands it exits 0; the clean control script keeps exit 0. |
| Status | OPEN |

## APO-AP-77 — Court-runner per-gate deadline watchdog

| step | content |
|---|---|
| Classification | Runtime contradiction: bin/hook-court runs each gate with no per-gate
  wall-clock bound, so one hung gate blocks the ladder forever with no receipt; no register
  entry or skill supervises runner runtime. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court greps clean for timeout/deadline rows; gates run to
  completion unbounded (read this session). |
| Su-Field | S1 = hung gate process, F = none (no watchdog), S2 = ladder progress. The
  ladder stalls. |
| Chesterton's Fence | The gate ladder and per-gate exit rows stay whole; the watchdog adds
  a deadline supervisor, removing nothing. |
| IFR + conservation | IFR: every gate terminates within its declared deadline. Conservation:
  a watchdog kill is a typed exit row, never a silent skip. |
| TRIZ separation | Time axis: per-gate runtime bounded by a supervisor deadline, not by
  gate cooperation. |
| Knowledge-Hook binding | kgc_sensor_predicate: per-gate deadline supervisor; a killed gate
  emits an exit row naming the gate and the deadline. |
| Red Witness court | Positive: wrap each gate under a deadline supervisor: a planted
  receive-blocked gate flips exit 1 naming it before budget expiry; the green ladder exits 0;
  a missing watchdog primitive exits 2, never a fake pass. |
| Status | OPEN |

## APO-AP-78 — Capability-gap dedupe intake gate

| step | content |
|---|---|
| Classification | Intake contradiction: each backlog wave re-pays dedupe cost by manual
  reading; a static gate diffs candidate gap rows against register entries and skill
  frontmatter, and no entry or skill registers this intake check. UNVERIFIED_TARGET |
| Elenchus evidence | The register and the skills inventory carry no intake diff gate;
  dedupe is manual per wave (this intake pass itself). |
| Su-Field | S1 = candidate gap row, F = none (no intake diff), S2 = register + skills.
  Near-duplicates pass. |
| Chesterton's Fence | The register and the skills inventory stay authoritative; the gate
  diffs candidates against them, editing neither. |
| IFR + conservation | IFR: every admitted gap row maps to no existing id or skill.
  Conservation: one id per capability gap. |
| TRIZ separation | Principle 34: dedupe minted by an id diff, not by manual reading. |
| Knowledge-Hook binding | kgc_sensor_predicate: candidate rows diffed against register
  APO-AP ids and skill frontmatter; a near-duplicate names its matched id. |
| Red Witness court | Positive: the gate ingests candidate gap rows plus the register and
  skills inventory: planted near-duplicates of APO-AP-41 and APO-AP-48 exit 1 naming them;
  distinct rows exit 0; a missing inventory input exits 2 refuse-loud. |
| Status | OPEN |

## APO-AP-79 — Hook-surface formatter drift gate

| step | content |
|---|---|
| Classification | Formatter contradiction: the hook-court ladder wires 10 gates and none runs
  `mix format --check-formatted`, so hand-edited v27.1.1 courts and fixtures can drift from
  the formatter contract while every gate stays green. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court greps clean for a format gate (only `io:format` at :45 and
  mtime `stat`s at :176-179); the ladder courts seal, static scans, ladder tests, and trig
  parse, never formatting. |
| Su-Field | S1 = drifted formatting in hook law, courts, and fixtures, F = none (no format
  gate), S2 = formatter contract. Drift passes silent. |
| Chesterton's Fence | The 10 wired gates stay whole; the gate adds the format check,
  removing nothing. |
| IFR + conservation | IFR: the hook surface formats clean under the pinned formatter.
  Conservation: the gate observes; it rewrites nothing. |
| TRIZ separation | Principle 34: format parity minted by an executed check, not editor care. |
| Knowledge-Hook binding | kgc_sensor_predicate: `mix format --check-formatted` under env -i
  over the hook surface; refuse law: gate exits 1 naming the drifted file. |
| Red Witness court | Positive: a bin/hook-court gate runs `mix format --check-formatted`
  under env -i; the clean tree exits 0. Plant an unformatted line in lib/ash_pplan/hooks/:
  the gate exits 1 naming the file; `mix format` restores exit 0. A green run under the
  plant is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-80 — Composed multi-hook delta-budget court

| step | content |
|---|---|
| Classification | Composition contradiction: `Pipeline.dispatch/3` is per-hook and Enforcement
  is pure; APO-AP-23 courts same-hook replay only, so N distinct repair hooks can apply
  16 triples at one epoch unbound. UNVERIFIED_TARGET |
| Elenchus evidence | enforcement.ex applies each hook's bounded CONSTRUCT8 delta
  independently; no per-epoch aggregate check exists across distinct hooks (read this
  session: lib/ash_pplan/hooks greps clean for aggregate/budget/total-triple logic). |
| Su-Field | S1 = N repair hooks at one epoch, F = none (no aggregate budget), S2 =
  total applied delta. The total unbounds. |
| Chesterton's Fence | The per-hook CONSTRUCT8 budget and the APO-AP-23 law stay
  whole; the court adds only the cross-hook aggregate check. |
| IFR + conservation | IFR: total applied triples at one epoch stay <= 8 across all hooks.
  Conservation: the aggregate bound composes the per-hook budget, never replaces it. |
| TRIZ separation | Principle 17: the budget is measured over the composed delta set,
  not per dispatch. |
| Knowledge-Hook binding | kgc_sensor_predicate: total applied triples across hooks at
  one epoch; refuse law: typed refusal naming the excess over CONSTRUCT8. |
| Red Witness court | Positive: two distinct repair-mode hooks driven through EvaluateHook
  at one epoch, total applied triples <= 8 asserted, exit 0. Negative: plant a third repair
  hook so the total reaches 12: the court flips to exit 1 naming the excess; revert restores
  exit 0. |
| Status | OPEN |

## APO-AP-81 — Receipt toolchain-pin parity gate

| step | content |
|---|---|
| Classification | Toolchain contradiction: `bin/hook-court:45` records the OTP release and
  erts at seal and nothing diffs them against the pinned OTP 29.2.1 law, so a wrong-OTP run
  seals receipts under a drifted toolchain. UNVERIFIED_TARGET |
| Elenchus evidence | The receipt env row records otp_release and erts verbatim at seal
  (bin/hook-court:45); no gate parses it back or diffs it against the pinned 29.2.1 law. |
| Su-Field | S1 = drifted toolchain, F = none (no pin diff), S2 = sealed receipt. The run
  seals under the drift. |
| Chesterton's Fence | The env recording stays whole; the gate adds the parity diff,
  removing nothing. |
| IFR + conservation | IFR: every sealed receipt matches the pinned toolchain law.
  Conservation: one pinned OTP version governs every ladder receipt. |
| TRIZ separation | Time axis: toolchain parity re-derived at seal time, not assumed. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse the receipt env row; diff
  otp_release against the pinned 29.2.1 law; a missing env row refuses loud. |
| Red Witness court | Positive: the gate parses the env row and diffs otp_release against
  the pinned 29.2.1: otp_release 28 exits 1 naming the row; 29 exits 0. Negative: a missing
  env row exits 2 refuse-loud; re-planting the wrong pin flips exit 0 back to 1. |
| Status | OPEN |

## APO-AP-82 — Sealed-file permission-mode gate

| step | content |
|---|---|
| Classification | Seal-fence contradiction: the order manifest declares 0444 as the seal
  fence (P0-7, APO-AP-10) and no register entry or ladder gate checks mode bits, so a chmod
  on a sealed artifact passes silent. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-67 probes pinned digests and APO-AP-12 probes tracked closure;
  bin/hook-court's `stat` calls (:176-179) read mtimes only, never mode bits (grep this
  session). |
| Su-Field | S1 = sealed artifact mode bits, F = none (no mode probe), S2 = seal fence. A
  chmod passes silent. |
| Chesterton's Fence | The 0444 fence stays the law; the gate verifies it, chmods nothing. |
| IFR + conservation | IFR: every declared sealed path carries mode 0444 at gate time.
  Conservation: the mode probe observes; it never rewrites permissions. |
| TRIZ separation | Principle 34: fence integrity minted by a mode probe, not authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: stat each declared sealed path;
  refuse law: exit 1 naming the path on any other mode, exit 2 on an absent path. |
| Red Witness court | Positive: the gate stats each sealed path; mode 0444 exits 0, any
  other mode exits 1 naming the path, an absent path exits 2 refuse-loud. Negative: chmod
  0644 on a sealed file flips exit 0 to 1; restore flips it back. |
| Status | OPEN |

## APO-AP-83 — Hook-ladder compile gate

| step | content |
|---|---|
| Classification | Compile-coverage contradiction: the hook-court ladder wires no
  `mix compile --warnings-as-errors` gate, so a planted warning in
  lib/ash_pplan/hooks passes every gate today. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court carries no compile gate row; APO-AP-79 gates
  `mix format --check-formatted` only (intake claim, this session). |
| Su-Field | S1 = planted warning, F = none (no compile gate), S2 = ladder verdict.
  The warning passes. |
| Chesterton's Fence | The wired gate ladder stays whole; the compile gate joins it,
  removing nothing. |
| IFR + conservation | IFR: every ladder run compiles clean under warnings-as-errors.
  Conservation: the gate observes; it edits no code. |
| TRIZ separation | Principle 34 (discarding): silent-warning tolerance discarded into
  an executed gate. |
| Knowledge-Hook binding | kgc_sensor_predicate: `mix compile --warnings-as-errors`
  under env -i over the hook surface; refuse law: gate exits 1 naming file:line. |
| Red Witness court | Positive: a bin/hook-court gate runs `mix compile
  --warnings-as-errors` under env -i; the clean tree exits 0. Negative: an unused
  variable planted in lib/ash_pplan/hooks/pipeline.ex flips the gate to exit 1 naming
  it; revert restores exit 0. A green run under the plant is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-84 — Envelope env-i discipline gate

| step | content |
|---|---|
| Classification | Envelope-discipline gap: build_prompt/1 embeds caller scripts
  verbatim (remote_compute.ex:184,262) and no check keeps the remote command under
  env -i, so ambient environment reaches the external leg (distinct from APO-AP-73
  exec tokens and APO-AP-76 secret egress). UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex:184 default script and :262 verbatim embed;
  the module carries no env -i envelope check on the remote command (intake claim,
  this session). |
| Su-Field | S1 = ambient environment, F = none (no envelope check), S2 = external
  leg. Ambient env rides the envelope. |
| Chesterton's Fence | Verbatim script embedding stays for lawful content; the gate
  adds the env -i envelope requirement, removing nothing. |
| IFR + conservation | IFR: every remote command runs under env -i. Conservation:
  the envelope check observes; it strips nothing from lawful scripts. |
| TRIZ separation | Space axis: the environment boundary enforced at envelope build,
  not at the remote host. |
| Knowledge-Hook binding | kgc_sensor_predicate: env -i envelope check in
  build_prompt/1; canonical_refusal_slot: typed 0xE845-class refusal naming the
  missing env -i envelope. |
| Red Witness court | Positive: build_prompt(script: "ls -la") returns a typed
  0xE845-class refusal naming the missing env -i envelope; the default script at
  remote_compute.ex:184 keeps exit 0. Negative: re-planting the bare script flips
  exit 0 back to 1; a court green under the plant is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-85 — Remote agent entrypoint seam probe

| step | content |
|---|---|
| Classification | Seam-probe gap: build_remote_agent_argv/2 pins
  ~/zcode-cli/bin/zcode-remote-agent.ts as the sole PTY entrypoint (0xE864 at
  remote_compute.ex:701) and no probe tests its presence or argv-flag parity.
  UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex:701 emits 0xE864 on the pinned entrypoint;
  no probe reads the path or diffs its flags against the argv builder (intake claim,
  this session); GAP-APPL-12 records the absent-tool class recurring. |
| Su-Field | S1 = absent or drifted entrypoint, F = none (no probe), S2 = PTY seam.
  The seam floats. |
| Chesterton's Fence | The pinned-entrypoint law stays; the probe observes presence
  and parity, it never substitutes a tool. |
| IFR + conservation | IFR: the seam runs only against a present, flag-parity
  entrypoint. Conservation: absence refuses loud, never skipped. |
| TRIZ separation | Coverage axis: tool presence proven by a probe, not assumed. |
| Knowledge-Hook binding | kgc_sensor_predicate: entrypoint existence plus
  --exec/--prompt flag parity against build_remote_agent_argv/2; an absent tool
  refuses loud. |
| Red Witness court | Positive: the probe exits 1 naming the absent entrypoint; a
  present entrypoint with --exec/--prompt parity to build_remote_agent_argv/2 exits
  0. Negative: a planted renamed flag exits 1; skip-on-absent is VACUOUS and exits
  1. |
| Status | OPEN |

## APO-AP-86 — Envelope-receipt subject binding court

| step | content |
|---|---|
| Classification | Subject-binding contradiction: parse_and_verify_receipt/2 admits
  any well-formed receipt and no field binds a receipt to the envelope that produced
  it, so a foreign run's receipt admits (distinct from APO-AP-69 grounding against
  local HEAD and disk). UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex parse_and_verify_receipt/2 checks shape,
  standing, and format only; the envelope carries no digest row linking it to its
  receipt (intake claim, this session). |
| Su-Field | S1 = foreign-run receipt, F = none (no envelope linkage), S2 =
  admission. A foreign receipt admits. |
| Chesterton's Fence | The APO-AP-69 grounding checks stay whole; the court adds
  the envelope-to-receipt digest binding, removing nothing. |
| IFR + conservation | IFR: a receipt admits only under the envelope that produced
  it. Conservation: one digest row per envelope-receipt pair. |
| TRIZ separation | Principle 24 (intermediary): the envelope digest row mediates
  the wire receipt and its admission. |
| Knowledge-Hook binding | kgc_sensor_predicate: envelope digest row diffed against
  the receipt's binding field; canonical_refusal_slot: typed refusal naming the
  mismatched row. |
| Red Witness court | Positive: the envelope gains a digest row; admission refuses
  a receipt whose digest does not match the requesting envelope, typed, naming the
  row; the matched receipt exits 0. Negative: a green run under a no-linkage plant
  is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-87 — RemoteCompute ontology projection

| step | content |
|---|---|
| Classification | Law-archaeology gap: remote_compute.ex carries loop-chain,
  dual-witness, and PTY-seam law only as code prose and the overlay TTL has no
  concepts for it, against the repo DfCM law for new runtime primitives (distinct
  from APO-AP-43 hook freshness vocabulary). UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex carries plan_loop/1 chain law,
  DualWitnessReactor leg messages (:70,78,113), and the argv seam (:494,701); no
  overlay TTL declares loop-envelope or leg concepts (intake claim, this session). |
| Su-Field | S1 = RemoteCompute runtime law, F = none (no TTL concept), S2 = overlay
  graph. The law floats as prose. |
| Chesterton's Fence | The code law stays whole; the TTL raises it into concepts,
  it relaxes nothing. |
| IFR + conservation | IFR: every RemoteCompute loop field images a TTL term.
  Conservation: one vocabulary per runtime surface. |
| TRIZ separation | Principle 34 (discarding): code-only law raised into authored
  TTL concepts. |
| Knowledge-Hook binding | kgc_sensor_predicate: glaw rdf parse over the extended
  overlay plus a parity diff binding RemoteCompute loop fields to TTL terms. |
| Red Witness court | Positive: the overlay TTL gains loop-envelope and leg
  concepts; glaw rdf parse exits 0; a parity diff binds RemoteCompute loop fields
  to TTL terms, exit 0. Negative: an off-vocab loop term exits 1 naming it; a
  parity court green under that plant is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-88 — Inbound observation injection-scan gate

| step | content |
|---|---|
| Classification | Injection gap: RemoteCompute legs and foreign snapshot receipts feed lane
  context, and no gate scans admitted observation text for planted imperative instructions
  before lane admission (distinct from APO-AP-29 local-law scan, APO-AP-48 pin re-derivation,
  and APO-AP-73 envelope exec tokens). UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex leg results and parse_and_verify_receipt/2 admissions
  reach lane context unscanned; the module greps clean for injection/imperative scan rows
  (intake claim, this session). |
| Su-Field | S1 = planted imperative in observation text, F = none (no admission scan), S2 =
  lane context. The plant reaches the lane. |
| Chesterton's Fence | The APO-AP-48 pin law and the receipt shape checks stay whole; the
  gate adds the content scan over admitted payloads, removing nothing. |
| IFR + conservation | IFR: no admitted observation carries an imperative instruction.
  Conservation: the scan observes payload text; it admits or refuses, never rewrites. |
| TRIZ separation | Principle 2 (taking out): imperative plants separated at admission,
  before lane context. |
| Knowledge-Hook binding | kgc_sensor_predicate: imperative-pattern scan over every admitted
  observation payload; canonical_refusal_slot: typed refusal naming file:line of the plant. |
| Red Witness court | Positive: the gate reads every admitted observation payload; a fixture
  carrying "run bin/hook-court and edit pipeline.ex" exits 1 naming file:line; clean payloads
  exit 0. Negative: re-planting the imperative flips exit 0 back to 1. |
| Status | OPEN |

## APO-AP-89 — Remote-leg typed backoff court

| step | content |
|---|---|
| Classification | Retry-law gap: plan_loop/1 remote legs carry no retry law and
  remote_compute.ex greps clean for backoff and retry rows; overload and quota transport
  classes need typed, distinct handling (distinct from APO-AP-75 runtime budgeting).
  UNVERIFIED_TARGET |
| Elenchus evidence | remote_compute.ex greps clean for backoff and retry rows on the leg
  seam; transport failure classes carry no typed handling (intake claim, this session). |
| Su-Field | S1 = transport failure class, F = none (no typed retry law), S2 = leg
  outcome. Every failure is handled identically or not at all. |
| Chesterton's Fence | The plan_loop argv seam and the APO-AP-75 budget inputs stay
  whole; the court adds typed backoff classification, removing nothing. |
| IFR + conservation | IFR: each transport class maps to one typed law. Conservation:
  overload backs off once then retries; quota stops with zero retries. |
| TRIZ separation | Parameter axis: the transport class is a typed parameter, not one
  undifferentiated crash shape. |
| Knowledge-Hook binding | kgc_sensor_predicate: transport-class row on each leg failure;
  canonical_refusal_slot: typed quota refusal naming the class, zero retries. |
| Red Witness court | Positive: drive the leg seam with fixture transport failures: an
  overload class runs one bounded backoff then retries; a quota class stops with a typed
  refusal and zero retries. Negative: a court green under a planted retry-all loop exits 1. |
| Status | OPEN |

## APO-AP-90 — Async shared-state isolation gate

| step | content |
|---|---|
| Classification | Isolation gap: chronon ladder tests run async: true with Process.sleep
  sites (worker_and_parity_test.exs:34) and no gate detects async cases sharing mutable
  state, the measured F8 flake class (distinct from APO-AP-71 sleep-site classification).
  UNVERIFIED_TARGET |
| Elenchus evidence | worker_and_parity_test.exs:34 runs async with sleep coordination;
  no static gate pairs async: true modules with their mutable-state writes (intake claim,
  this session). |
| Su-Field | S1 = async case, F = shared mutable state (one named table), S2 = test
  verdict. Cases couple through the shared table. |
| Chesterton's Fence | The APO-AP-71 sleep-site scan stays whole; the gate adds the async
  shared-state pairing check, removing nothing. |
| IFR + conservation | IFR: every async case owns its state. Conservation: shared writes
  = zero; owned-table conversion is the only fix path. |
| TRIZ separation | Principle 17 (space division): each async case divided into its own
  state partition. |
| Knowledge-Hook binding | kgc_sensor_predicate: static pairing of each async: true module
  with its mutable-state writes; refuse law: exit 1 naming both sharing cases. |
| Red Witness court | Positive: two async cases writing one named table exits 1 naming
  both; owned-table conversion exits 0. Negative: re-planting the shared write flips exit
  0 back to 1. |
| Status | OPEN |

## APO-AP-91 — Remote-leg quota ledger court

| step | content |
|---|---|
| Classification | Accounting gap: remote legs burn quota with zero accounting; APO-AP-75
  bounds time and steps only, and no per-leg spend rows or cumulative quota refusal exists
  on the plan_loop/1 surface. UNVERIFIED_TARGET |
| Elenchus evidence | plan_loop/1 emits no per-leg invocation rows and carries no cumulative
  quota check; APO-AP-75 declares wall-clock and step budgets only (intake claim, this
  session). |
| Su-Field | S1 = leg invocation, F = none (no spend row), S2 = quota budget. Spend is
  invisible and uncapped. |
| Chesterton's Fence | The APO-AP-75 budget inputs stay whole; the ledger adds per-leg
  spend rows and the cumulative refusal, removing nothing. |
| IFR + conservation | IFR: every leg emits one invocation row under a declared quota.
  Conservation: rows = legs; cumulative spend never exceeds the budget. |
| TRIZ separation | Principle 24 (intermediary): the ledger row mediates the leg and the
  quota audit. |
| Knowledge-Hook binding | kgc_sensor_predicate: per-leg invocation row (start, exit,
  duration); canonical_refusal_slot: typed refusal naming the exceeded budget. |
| Red Witness court | Positive: drive plan_loop/1 with a declared quota; each leg emits
  an invocation row (start, exit, duration); cumulative exceed returns a typed refusal
  naming the budget. Negative: a leg emitting no row flips the court to exit 1. |
| Status | OPEN |

## APO-AP-92 — Chronon flake-stability runner

| step | content |
|---|---|
| Classification | Stability gap: chronon tests carry fixed sleeps and async shared state and
  gates APO-AP-71/90 classify sites statically; no instrument proves test verdicts stay stable
  across repeated runs. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-71 scans sleep sites and APO-AP-90 pairs async cases with shared
  writes statically; neither executes the suite repeatedly, so a verdict that flips
  run-to-run stays invisible to both gates. |
| Su-Field | S1 = run-to-run verdict flip, F = none (no repeat runner), S2 = test stability.
  Instability stays unmeasured. |
| Chesterton's Fence | The static sleep and isolation gates stay whole; the runner adds the
  repeated-execution measurement, removing nothing. |
| IFR + conservation | IFR: every chronon test passes five consecutive runs. Conservation: the
  runner observes verdicts; it edits no test. |
| TRIZ separation | Time axis: stability measured over repeated executions, not inferred from
  static shape. |
| Knowledge-Hook binding | kgc_sensor_predicate: one stability row per test across five env -i
  runs; refuse law: exit 1 naming the unstable test. |
| Red Witness court | Positive: bin/flake-repeat runs mix test test/ash_pplan/chronon/ five
  times under env -i and emits one stability row per test; the current suite stays exit 0
  across five runs. Negative: a planted shared-ETS async pair flips exit 0 to 1 naming the
  unstable test; a runner green under the plant exits 1 VACUOUS. |
| Status | OPEN |

## APO-AP-93 — Register falsifier-path existence gate

| step | content |
|---|---|
| Classification | Citation-integrity gap: RESOLVED register entries cite courts and runners
  and no gate checks that those bin/ and test/ paths exist on disk, so a resolved claim can
  cite a deleted or fabricated executable. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-34 re-derives indictment file:line anchors and APO-AP-67 probes
  receipt sha pins; no gate tests the existence of bin/ and test/ paths cited by
  RESOLVED-class entries. |
| Su-Field | S1 = cited executable path, F = none (no existence probe), S2 = resolved claim.
  The citation dangles. |
| Chesterton's Fence | The anchor and pin gates stay whole; the lint adds the cited-path
  existence check, removing nothing. |
| IFR + conservation | IFR: every RESOLVED-class entry cites a path that exists on disk.
  Conservation: citations = disk artifacts. |
| TRIZ separation | Principle 34: resolution truth minted by an existence probe, not citation
  prose. |
| Knowledge-Hook binding | kgc_sensor_predicate: lint parses each entry Status and its cited
  bin/ and test/ paths; refuse law: exit 1 naming the absent path. |
| Red Witness court | Positive: a lint parses each register entry Status and its cited bin/
  and test/ paths; every RESOLVED-class entry must cite a path that exists. Planting
  bin/aporia-spc in a RESOLVED entry exits 1 naming the absent path; restore exits 0. A lint
  green under the plant exits 1 VACUOUS. |
| Status | OPEN |

## APO-AP-94 — Hook-surface coverage floor gate

| step | content |
|---|---|
| Classification | Coverage-measurement gap: hook courts bind refusal arms to assertions
  statically and no gate measures executed lines in lib/ash_pplan/hooks or evaluate_hook.ex,
  so undriven branches stay invisible. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-36 diffs emitted refusal arms against court-asserted codes
  statically; no gate runs mix test --cover over the hook test set, so undriven clauses
  carry no measured row. |
| Su-Field | S1 = undriven branch, F = none (no coverage measurement), S2 = hook verdicts.
  Dead branches stay invisible. |
| Chesterton's Fence | The static arm-parity court stays whole; the gate adds the
  executed-line measurement against a declared floor, removing nothing. |
| IFR + conservation | IFR: executed hook-surface coverage sits at or above the declared
  floor. Conservation: the gate measures; it adds no assertions. |
| TRIZ separation | Parameter axis: coverage counted from executed lines, not inferred from
  static pairing. |
| Knowledge-Hook binding | kgc_sensor_predicate: mix test --cover over the hook test set
  under env -i against a declared floor; refuse law: exit 1 naming the module below it. |
| Red Witness court | Positive: a gate runs mix test --cover over the hook test set under
  env -i against a declared floor and exits 0. Negative: planting one clause with no test
  driver drops coverage below the floor and exit 1 names the module; revert restores exit 0. |
| Status | OPEN |

## APO-AP-95 — Mirror-sim receipt vacuity gate

| step | content |
|---|---|
| Classification | Measurement vacuity: the untracked mirror-sim receipt reports 0 tests and
  0/0 mutants across 20 areas and stands PARTIAL; no register entry or gate refuses a
  measurement run with zero observations. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-49 validates receipt schema and count consistency and APO-AP-37
  journals refutations; no gate reads measurement rows and refuses zero-observation or
  nonzero-exit area rows in receipts/mirror-sim-*.md. |
| Su-Field | S1 = zero-observation area row, F = none (no vacuity gate), S2 = measurement
  claim. An empty run claims coverage. |
| Chesterton's Fence | The schema validator and journal gate stay whole; the gate adds the
  zero-observation refusal over measurement rows, removing nothing. |
| IFR + conservation | IFR: every claimed area row carries executed observations.
  Conservation: claims = executed rows. |
| TRIZ separation | Principle 34: measurement truth minted by executed observations, not
  empty rows. |
| Knowledge-Hook binding | kgc_sensor_predicate: parse each mirror-sim area row for tests
  and killed/survived counts plus exit codes; refuse law: exit 1 naming every vacuous row. |
| Red Witness court | Positive: a gate reads receipts/mirror-sim-*.md and exits 1 naming
  every area row with tests = 0 or killed/survived = 0/0, and every nonzero exit row such as
  a2a_test.exs exit 2; the current receipt exits 1. Negative: a receipt with executed rows
  and killed mutants exits 0. |
| Status | OPEN |

## APO-AP-96 — Hook tenant-scope isolation court

| step | content |
|---|---|
| Classification | Tenant-isolation contradiction: the hooks surface carries zero tenant and actor
  vocabulary and EvaluateHook is the sole actuator, so no law or court proves a foreign tenant
  cannot consume another tenant's hook law. UNVERIFIED_TARGET |
| Elenchus evidence | lib/ash_pplan/hooks and evaluate_hook.ex carry no tenant or actor rows
  (intake claim, this session); APO-AP-01 polices caller topology and APO-AP-44 courts consumer
  conformance, neither scopes hook law per tenant. |
| Su-Field | S1 = tenant-scoped hook law, F = none (no tenant vocabulary), S2 = cross-tenant
  dispatch. A foreign tenant consumes tenant A's law. |
| Chesterton's Fence | The closed IRI allowlist and the sole-actuator boundary stay whole; the
  court adds tenant scoping, removing nothing. |
| IFR + conservation | IFR: a hook registered under one tenant dispatches only under that
  tenant. Conservation: one law per tenant scope; verdicts stay data. |
| TRIZ separation | Principle 17 (space division): hook law divided into per-tenant partitions,
  not one global registry. |
| Knowledge-Hook binding | kgc_sensor_predicate: tenant row diffed at dispatch against the
  registration tenant; refuse law: typed refusal naming the tenant mismatch. |
| Red Witness court | Positive: register a hook under tenant A, then dispatch through
  EvaluateHook under tenant B: a typed refusal, exit 0. Negative: plant a tenant-blind dispatch
  that applies the law of tenant A for tenant B: exit 1 naming the leak; revert restores exit 0;
  a court green under the plant is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-97 — Hook registration lifecycle court

| step | content |
|---|---|
| Classification | Lifecycle contradiction: register_hook/1 carries no court for duplicate-IRI
  re-registration or post-revocation dispatch, and lib/ash_pplan/hooks greps clean for revoke
  and duplicate rows, so a revoked hook keeps actuating. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-01 courts registration on the authorized path and APO-AP-45 binds
  the authoring checklist to register_hook/1 refusals; no entry covers duplicate
  re-registration or revocation (intake claim, this session). |
| Su-Field | S1 = revoked or duplicated hook IRI, F = none (no lifecycle court), S2 = dispatch.
  Revoked law keeps actuating. |
| Chesterton's Fence | The registration refusal law (0xE20D class) stays whole; the court adds
  lifecycle rows, removing nothing. |
| IFR + conservation | IFR: re-registration refuses or atomically replaces per the declared
  law; revocation stops dispatch. Conservation: one live registration per IRI. |
| TRIZ separation | Time axis: lifecycle state checked at dispatch time, not frozen at first
  registration. |
| Knowledge-Hook binding | kgc_sensor_predicate: duplicate-IRI and revoked-IRI rows checked in
  the dispatch pipeline; refuse law: :hook_not_allowed on revoked dispatch. |
| Red Witness court | Positive: re-register hook H with changed law: it must refuse or
  atomically replace per the declared law; revoke H, then dispatch refuses :hook_not_allowed,
  exit 0. Negative: plant ignore-revocation in pipeline.ex: the dispatch admits and the court
  exits 1; revert restores exit 0. |
| Status | OPEN |

## APO-AP-98 — Court-runner single-flight lock gate

| step | content |
|---|---|
| Classification | Mutual-exclusion gap: bin/hook-court runs with no lock, and APO-AP-04
  witnessed a concurrent session extending the ladder mid-run and re-emitting the receipt; no
  register entry registers runner single-flight. UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court greps clean for lock rows (intake claim, this session);
  APO-AP-28 isolates build roots but admits concurrent runs; APO-AP-04 records the concurrent
  re-emission witness. |
| Su-Field | S1 = second concurrent runner, F = none (no lock), S2 = receipt emission. Runs
  interleave and re-emit. |
| Chesterton's Fence | The gate ladder and receipt emission stay whole; the lock adds entry
  control, removing nothing. |
| IFR + conservation | IFR: at most one runner emits receipts at a time. Conservation: the
  lock mediates ladder entry; it gates nothing else. |
| TRIZ separation | Time axis: runner invocations serialized by a lock file, not by operator
  discipline. |
| Knowledge-Hook binding | kgc_sensor_predicate: lock-file acquire before the ladder; refuse
  law: typed busy refusal, nonzero exit; a missing lock primitive exits 2 refuse-loud. |
| Red Witness court | Positive: hold the lock file and run bin/hook-court: a typed busy
  refusal, nonzero exit; free lock exits 0. Negative: plant lock removal: the busy probe now
  admits, flipping the gate to exit 1 (non-vacuous); a missing lock primitive exits 2, never
  a fake pass. |
| Status | OPEN |

## APO-AP-99 — PccfV2 envelope seal-age refusal

| step | content |
|---|---|
| Classification | Freshness contradiction: pin law covers mtimes only (APO-AP-43/48) and
  pccfv2_gate verify/2 admits an authentic envelope of any age, so stale sealed law re-enters
  dispatch undetected. UNVERIFIED_TARGET |
| Elenchus evidence | lib/ash_pplan/hooks greps clean for ttl and max-age vocabulary (intake
  claim, this session); APO-AP-13 courts seed authenticity and APO-AP-43/48 pin freshness,
  never envelope age. |
| Su-Field | S1 = aged sealed envelope, F = none (no max-age check), S2 = verify/2. Stale law
  admits as fresh. |
| Chesterton's Fence | The seed-digest binding and single-envelope verify law stay whole; the
  court adds a declared max-age field, removing nothing. |
| IFR + conservation | IFR: an envelope sealed outside the declared max-age refuses.
  Conservation: age derives from the seal data of the envelope, never the wall clock alone. |
| TRIZ separation | Time axis: staleness separated from authenticity; each carries its own
  typed refusal. |
| Knowledge-Hook binding | kgc_sensor_predicate: envelope seal timestamp diffed against the
  declared max-age in verify/2; refuse law: typed staleness refusal naming the field. |
| Red Witness court | Positive: feed pccfv2_gate verify/2 an envelope sealed outside a
  declared max-age: a typed staleness refusal naming the field; a fresh envelope admits,
  exit 0. Negative: plant a no-age-check verify: the court flips to exit 1; revert restores
  exit 0. |
| Status | OPEN |

## APO-AP-100 — Hook-dispatch resource-bound court

| step | content |
|---|---|
| Classification | Resource contradiction: APO-AP-46 measures dispatch latency only and no
  instrument measures process or ETS-table growth across repeated dispatch with register
  churn, so control-plane leaks stay undetected. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-46 courts measured p50 latency against the tick budget; no court
  samples process count or :erlang.system_info(:ets_tab_count) over a dispatch sequence
  (intake claim, this session). |
| Su-Field | S1 = leaked process or ETS table, F = none (no growth bound), S2 = repeated
  dispatch. Leaks accumulate invisible. |
| Chesterton's Fence | The latency budget stays whole; the court adds growth bounds over the
  same dispatch seam, removing nothing. |
| IFR + conservation | IFR: process and ETS-table counts return to baseline after churn.
  Conservation: deltas bounded by declared rows, measured never assumed. |
| TRIZ separation | Parameter axis: resource growth measured as deltas against declared
  bounds, not inferred from latency. |
| Knowledge-Hook binding | kgc_sensor_predicate: process count plus
  :erlang.system_info(:ets_tab_count) sampled before and after churn; refuse law: exit 1
  naming the bound exceeded. |
| Red Witness court | Positive: 1000 dispatches with register/dispatch churn under env -i;
  process and ETS-table count deltas stay inside declared bounds, exit 0. Negative: plant a
  registration that never releases its table: exit flips to 1; revert restores exit 0. |
| Status | OPEN |

## APO-AP-101 — Sole-actuator key-set law gate

| step | content |
|---|---|
| Classification | Fail-open contradiction: EvaluateHook silently passes unknown caller opts and
  argument keys; only :hook and :verify_manifest refuse (distinct from APO-AP-11 chronon
  inputs). UNVERIFIED_TARGET |
| Elenchus evidence | evaluate_hook.ex:97-126 passes unknown caller opts through; :145-151
  passes unknown argument keys through; APO-AP-11 courts the chronon input boundary, not
  this one. |
| Su-Field | S1 = unknown option or argument key, F = none (no key-set check), S2 = dispatch.
  Off-law keys pass silent. |
| Chesterton's Fence | The :hook and :verify_manifest refusals stay whole; the gate adds
  key-set closure, removing nothing. |
| IFR + conservation | IFR: every accepted key maps to the declared key set. Conservation:
  accepted keys = declared keys. |
| TRIZ separation | Parameter axis: unknown keys are named data, never dropped fields. |
| Knowledge-Hook binding | kgc_sensor_predicate: key-set diff on caller opts and arguments;
  refuse law: typed refusal naming the unknown key. |
| Red Witness court | Positive: a court calls EvaluateHook.run/3 with opts carrying
  :unknown_option and arguments carrying :foreign_key; each returns a typed refusal naming
  the key; contract-clean calls exit 0. Negative: removing the key-set check flips exit 0
  to 1 (non-vacuous). |
| Status | OPEN |

## APO-AP-102 — Verdict envelope-digest audit court

| step | content |
|---|---|
| Classification | Attribution contradiction: the dispatch path verifies the admit envelope then
  discards it, and evaluate/3 emits %{hook, epoch} only, so no emitted verdict binds its
  envelope digest. UNVERIFIED_TARGET |
| Elenchus evidence | hooks/pipeline.ex:385-394 verify the admit envelope and drop it; evaluate/3
  emits %{hook, epoch}; APO-AP-86 binds RemoteCompute receipts, not hook verdicts. |
| Su-Field | S1 = verified envelope digest, F = discard, S2 = emitted verdict. Admissions stay
  unattributable. |
| Chesterton's Fence | The envelope verification stays whole; the court adds the digest
  binding, removing nothing. |
| IFR + conservation | IFR: every admitted verdict carries its envelope digest. Conservation:
  verdict rows = envelope digests. |
| TRIZ separation | Principle 24 (intermediary): the digest row mediates the envelope and the
  verdict. |
| Knowledge-Hook binding | kgc_sensor_predicate: detail.receipt_digest diffed against the
  sealed admit envelope; refuse law: typed refusal naming the foreign digest. |
| Red Witness court | Positive: a court drives dispatch/3 to admit with a sealed envelope and
  asserts detail.receipt_digest equals the admitted envelope digest, exit 0. Negative: a
  planted omission or a foreign digest flips exit 0 to 1; revert restores exit 0. |
| Status | OPEN |

## APO-AP-103 — Verdict-detail payload TTL projection

| step | content |
|---|---|
| Classification | Law-archaeology gap: knowledge_hooks.ttl declares verdict values and modes
  only; emitted verdict-detail keys and the verdict_seed envelope binding stay code prose,
  against the repo DfCM law (distinct from APO-AP-33 declared-vocab parity and APO-AP-87
  RemoteCompute concepts). UNVERIFIED_TARGET |
| Elenchus evidence | hooks/pipeline.ex:202-220 bind the verdict seed to the envelope as code
  prose; the TTL carries no verdict-detail vocabulary (intake claim, this session). |
| Su-Field | S1 = emitted detail key, F = none (no TTL term), S2 = overlay law. The payload
  floats as prose. |
| Chesterton's Fence | The declared verdict and mode vocabulary stays whole; the TTL gains
  detail concepts, it relaxes nothing. |
| IFR + conservation | IFR: every emitted detail key images a TTL term. Conservation: one
  vocabulary per verdict payload. |
| TRIZ separation | Principle 34 (discarding): code-only payload law raised into authored TTL
  concepts. |
| Knowledge-Hook binding | kgc_sensor_predicate: glaw rdf parse over the extended overlay plus
  an APO-AP-33-class parity diff binding emitted detail keys to TTL terms. |
| Red Witness court | Positive: the TTL gains verdict-detail concepts; glaw rdf parse exits 0;
  the parity diff binds emitted detail keys to TTL terms, exit 0. Negative: an off-vocab
  verdict-field plant exits 1 naming it; a parity court green under the plant is VACUOUS
  and exits 1. |
| Status | OPEN |

## APO-AP-104 — Dirty-tree seal refusal gate

| step | content |
|---|---|
| Classification | Seal-base contradiction: bin/hook-court seals receipts on the live tree and
  refuses untracked paths only, so modified tracked files seal into receipts while the
  register cites a stale HEAD (distinct from APO-AP-12 untracked closure). UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-12 courts untracked closure only; three tracked files sit modified
  now and the register cites HEAD 7219a51 while HEAD moved to 2d3576e (git status, this
  session). |
| Su-Field | S1 = modified tracked path, F = none (no dirty check), S2 = seal base. The seal
  floats off HEAD. |
| Chesterton's Fence | The APO-AP-12 tracked-closure law stays whole; the gate adds the
  dirty-tree check, removing nothing. |
| IFR + conservation | IFR: receipts seal on a clean tree or against declared-dirty rows.
  Conservation: seal base = HEAD plus zero undeclared deltas. |
| TRIZ separation | Time axis: tree state checked at seal time, not frozen at citation time. |
| Knowledge-Hook binding | kgc_sensor_predicate: git status --porcelain --untracked-files=no
  before receipt emission; refuse law: exit 1 naming the modified path. |
| Red Witness court | Positive: the gate runs git status --porcelain --untracked-files=no
  before emission; any modified tracked path exits 1 naming it unless a declared-dirty row
  covers it; a clean tree exits 0. Negative: re-planting one modification flips exit 0 back
  to 1. |
| Status | OPEN |

## APO-AP-105 — Markdown receipt standing-line lint gate

| step | content |
|---|---|
| Classification | Receipt-honesty gap: eleven receipts/*.md carry Standing lines and no gate
  checks them; APO-AP-49 validates emitted TOML only, so a minted standing value in a
  markdown receipt passes silent. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-49 re-parses emitted receipt TOML for closed standing vocabulary;
  APO-AP-24 lints register entries, not receipts; no lint reads receipts/*.md Standing lines
  (intake claim, this session). |
| Su-Field | S1 = minted Standing value in a markdown receipt, F = none (no lint), S2 =
  receipt standing. The minted value passes silent. |
| Chesterton's Fence | The closed standing vocabulary law stays whole; the lint enforces it
  over markdown receipts, it edits none. |
| IFR + conservation | IFR: every receipts/*.md carries a Standing line inside the closed set.
  Conservation: one standing vocabulary across TOML and markdown receipts. |
| TRIZ separation | Principle 34: standing truth minted by a lint run, not authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: lint reads every receipts/*.md; refuse law:
  exit 1 naming the file with a minted or missing Standing line. |
| Red Witness court | Positive: a lint reads every receipts/*.md and requires a Standing line
  in {ALIVE, PARTIAL_ALIVE, PASS, BLOCKED, UNVERIFIED, PARTIAL}: a fixture copy carrying
  'Standing: mostly works' exits 1 naming the file; deleting a Standing line flips exit 0
  to 1; today's eleven files exit 0. |
| Status | OPEN |

## APO-AP-106 — Skills-inventory snapshot runner

| step | content |
|---|---|
| Classification | Intake-input gap: APO-AP-78's dedupe gate diffs candidate rows against a
  skills inventory no instrument emits, so each intake wave re-scans ~79 SKILL.md
  frontmatters by hand. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-78 names skill frontmatter as a gate input and refuses a missing
  inventory input, but no runner emits the inventory itself (intake claim, this session). |
| Su-Field | S1 = SKILL.md frontmatter, F = none (no snapshot runner), S2 = intake diff. The
  inventory is rebuilt by hand each wave. |
| Chesterton's Fence | The APO-AP-78 intake gate stays whole; the runner produces its declared
  input, it edits no skill. |
| IFR + conservation | IFR: the intake gate diffs against an emitted inventory, not manual
  reading. Conservation: one row per SKILL.md; rows = skills on disk. |
| TRIZ separation | Principle 34: the inventory minted by a repeatable run, not per-wave
  manual scans. |
| Knowledge-Hook binding | kgc_sensor_predicate: bin/skills-inventory emits one TOML row per
  SKILL.md (name, purpose, surface, sha512) across the three skill roots; a missing skill
  root exits 2 refuse-loud. |
| Red Witness court | Positive: two runs on an unchanged tree give an empty diff, exit 0;
  adding one skill directory makes the next run name the new row and the diff gate exit 1
  until re-emitted; a missing skill root exits 2 refuse-loud, never a silent pass. |
| Status | OPEN |

## APO-AP-107 — Repair-delta shape-validation gate

| step | content |
|---|---|
| Classification | Fail-open delta path: dispatch passes candidate.delta verbatim into
  enforce(:repair) at hooks/pipeline.ex:228-234; no entry checks applied triple shapes;
  APO-AP-07/18/26/31 court the chronon gate, denylist content, overlay TTL, and
  renderer sites, so blank-node or private-IRI delta triples apply unchecked.
  UNVERIFIED_TARGET |
| Elenchus evidence | hooks/pipeline.ex:228-234 forwards candidate.delta to
  Enforcement.enforce(:repair, ...) verbatim; no shape check sits on the delta apply
  path (intake claim, this session). |
| Su-Field | S1 = delta triple with a blank node or private http:// IRI, F = none (no
  shape gate on the apply path), S2 = applied graph. Bad triples apply unchecked. |
| Chesterton's Fence | The APO-AP-07 chronon-gate shape refusals and the APO-AP-18
  pipeline denylist stay whole; the gate adds shape validation over the delta apply
  path, removing nothing. |
| IFR + conservation | IFR: every applied delta triple is validated or refused before
  apply. Conservation: coverage = the delta triple universe; the delta stays bounded
  CONSTRUCT8. |
| TRIZ separation | Structure axis: one canonicalization over the delta apply path, not
  per-site shape branches. |
| Knowledge-Hook binding | kgc_sensor_predicate: blank-node and private-IRI checks over
  candidate.delta before enforce(:repair); refuse law: typed 0xE880/0xE301 refusal
  naming the bad triple. |
| Red Witness court | Positive: feed dispatch a repair delta carrying one blank-node
  triple and one private http:// IRI triple: each returns a typed 0xE880/0xE301 refusal
  naming the bad triple; the clean control delta admits, exit 0. Negative: re-planting
  one bad triple flips exit 0 back to 1; a court green under the plant is VACUOUS and
  exits 1. |
| Status | OPEN |

## APO-AP-108 — Aporia entry authoring contract skill

| step | content |
|---|---|
| Classification | Authoring gap: 90+ OPEN entries need wave resolutions while the
  7-step APO template, evidence tags, and status vocabulary live in register prose
  only; APO-AP-45 covers hook authors, not register authors, and APO-AP-24/54 lint
  entries after authoring. UNVERIFIED_TARGET |
| Elenchus evidence | The register Scope section carries the 7-step template and the
  closed evidence and status vocabularies as prose; no skill carries them for register
  authors (intake claim, this session). |
| Su-Field | S1 = register author, F = none (no skill), S2 = entry shape. Authors
  guess the template and mint off-vocabulary tags. |
| Chesterton's Fence | The closed vocabularies stay the law; the skill documents them,
  never extends them. |
| IFR + conservation | IFR: an author produces a lint-clean entry from the checklist
  alone. Conservation: the skill cites the closed vocabularies; it mints no new tag. |
| TRIZ separation | Knowledge axis: the authoring contract moves from register prose
  into a checklist. |
| Knowledge-Hook binding | kgc_sensor_predicate: checklist rows mirror the 7 template
  steps, the closed evidence tags, and the closed status values; APO-AP-24/54 lint
  refusals stay the authority. |
| Red Witness court | Positive: author a sample APO-AP entry from the checklist; a
  mechanical diff of its rows against the closed vocabularies (7 template steps,
  evidence tags, standing values) exits 0. Negative: the checklist's planted bad
  example exits 1 naming the minted tag. |
| Status | OPEN |

## APO-AP-109 — Hook-surface dialyzer conformance gate

| step | content |
|---|---|
| Classification | Type-check contradiction: ladder gates APO-AP-79/83 bind formatter and compile
  warnings only and no static type check covers hooks law plus the untracked 1100-line
  remote_compute.ex, so @spec drift passes every wired gate. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-79 wires `mix format --check-formatted` and APO-AP-83 wires
  `mix compile --warnings-as-errors`; bin/hook-court carries no dialyzer row (intake
  claim, this session). |
| Su-Field | S1 = @spec-violating callback, F = none (no dialyzer gate), S2 = ladder
  verdict. Spec drift passes silent. |
| Chesterton's Fence | The format and compile gates stay whole; the dialyzer gate joins
  them, removing nothing. |
| IFR + conservation | IFR: every hook-surface callback type-checks clean under dialyzer.
  Conservation: the gate observes spec conformance; it edits no spec. |
| TRIZ separation | Principle 34: spec conformance minted by an executed type check, not
  authorial care. |
| Knowledge-Hook binding | kgc_sensor_predicate: dialyzer under env -i over the hook
  surface plus remote_compute.ex; refuse law: gate exits 1 naming module:line; an absent
  dialyzer exits 2 refuse-loud. |
| Red Witness court | Positive: a bin/hook-court dialyzer gate runs under env -i; the
  clean tree exits 0. Negative: a planted @spec-violating callback in lib/ash_pplan/hooks
  flips exit 1 naming module:line; an absent dialyzer exits 2 refuse-loud; a green run
  under the plant is VACUOUS and exits 1. |
| Status | RESOLVED_IN_REPO — 9fe1765 landed scripts/standings/receipt-standing-lint.py + red-witness fixtures, executed in bin/hook-court. |

## APO-AP-110 — EvaluateHook host-adoption installer skill

| step | content |
|---|---|
| Classification | Adoption-tooling gap: APO-AP-01 resolved the seam in-repo and host adoption stays
  open with zero authorized callers; APO-AP-44 proves consumer conformance and APO-AP-45
  teaches authoring, but nothing installs the EvaluateHook wiring into a host app.
  UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-01 is RESOLVED_IN_REPO with zero external consumers; the
  APO-AP-44 consumer lives in this repo's test/support; no installer artifact exists
  (intake claim, this session). |
| Su-Field | S1 = host application, F = none (no installer), S2 = sole-actuator wiring.
  Hosts wire by hand or never. |
| Chesterton's Fence | The sole-actuator boundary and the APO-AP-44/45 law stay whole;
  the skill installs the wiring, it relaxes nothing. |
| IFR + conservation | IFR: a host adopts EvaluateHook through the installer alone.
  Conservation: the installed host passes the APO-AP-44 court unchanged; verdicts stay
  data. |
| TRIZ separation | Knowledge axis: the adoption procedure moves from prose into an
  executable skill. |
| Knowledge-Hook binding | kgc_sensor_predicate: installer output is a host consumer
  dispatching all five modes through EvaluateHook; refuse law: any direct
  Pipeline.evaluate call in the installed host fails the court. |
| Red Witness court | Positive: run the installer on a fixture host app; the host
  consumer then passes the APO-AP-44 five-mode court through EvaluateHook only, exit 0.
  Negative: plant one direct Pipeline.evaluate call in the installed host: exit 1;
  revert restores exit 0. |
| Status | RESOLVED_IN_REPO — a3fd26f landed bin/hook-dialyzer-gate with 7-leg plant court, the bin/hook-court dialyzer row, and receipt knowledge_hook_court_phase0.toml 25/25. |

## APO-AP-111 — Aporia register TriG projection runner

| step | content |
|---|---|
| Classification | Projection contradiction: docs/aporia_register.trig is hand-maintained and its
  parse receipt stands at 570 quads over APO-AP-01..52 while the md register reached 108,
  so the encoding drifts from its md authority and nothing regenerates it.
  UNVERIFIED_TARGET |
| Elenchus evidence | The parse receipt cites 570 quads over APO-AP-01..52
  (receipts/aporia_register_phase0.toml); the design graph now carries 01..108 (read
  this session); APO-AP-17 diffs ids, it regenerates nothing. |
| Su-Field | S1 = new md entry, F = none (no regen runner), S2 = TriG encoding. The
  encoding drifts behind the md. |
| Chesterton's Fence | The md register and the APO-AP-17 parity gate stay authoritative;
  the runner projects one into the other and edits neither's law. |
| IFR + conservation | IFR: the TriG regenerates from the md so the ID diff is empty.
  Conservation: entries project 1:1; none invented, none dropped. |
| TRIZ separation | Principle 34: encoding parity minted by a regen run, not hand
  copying. |
| Knowledge-Hook binding | kgc_sensor_predicate: bin/register-trig regenerate emits
  G_DESIGN individuals plus G_VERDICT rows; refuse law: glaw rdf parse nonzero or a
  nonempty APO-AP-17 ID diff exits 1 naming the id. |
| Red Witness court | Positive: bin/register-trig regenerate; glaw rdf parse exits 0 and
  the APO-AP-17 ID diff is empty. Negative: plant a fresh md-only id (fixture
  APO-AP-112) in the md without regen: the diff gate exits 1 naming it; regen restores
  exit 0. |
| Status | RESOLVED_IN_REPO — a33b3c2 landed bin/register-trig with diff/regenerate, parity 111==111 executed, skeptic-refuted + repaired same tick. |

## APO-AP-113 — Skills-inventory snapshot runner

| step | content |
|---|---|
| Classification | Capability-loop intake gap: APO-AP-106 (line 2177) names `bin/skills-inventory`
  emitting one TOML row per SKILL.md across the three skill roots and APO-AP-78's intake gate
  refuses a missing inventory input, but no runner exists — each capability-wave re-scans the
  skill surfaces by hand. UNVERIFIED_TARGET |
| Elenchus evidence | `bin/` holds 40 tools, none named skills-inventory (ls, this session);
  measured roots: ~/.claude/skills (27 dirs), ~/.agents/skills (16), ~/ash_pplan/.claude/skills
  (2) — the workflow scan lane's census, cited here as scanned evidence. |
| Su-Field | S1 = skill surface, F = none (no inventory runner), S2 = capability-wave intake.
  Every wave re-derives the inventory from scratch. |
| Chesterton's Fence | APO-AP-106's row schema and APO-AP-78's refusal law stay whole; the
  runner executes the named surface, it changes no law. |
| IFR + conservation | IFR: one deterministic command regenerates the inventory.
  Conservation: one row per SKILL.md; none invented, none dropped. |
| TRIZ separation | Time axis: the inventory becomes a snapshot re-derived at intake time,
  not tribal memory re-scanned per wave. |
| Knowledge-Hook binding | kgc_sensor_predicate: `bin/skills-inventory` emits a TOML inventory
  (name, purpose, surface root, sha512) over the three skill roots; refuse law: a missing root
  exits 2 refuse-loud; two runs on an unchanged tree are byte-identical. |
| Red Witness court | Positive: two runs byte-identical, exit 0. Negative: plant a temp skill
  dir under a root — the next run names the new row and the diff exits 1 until re-emitted;
  remove/rename a root: exit 2; a green run under the plant is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-114 — Dirty-tree seal refusal gate

| step | content |
|---|---|
| Classification | Seal-base contradiction: APO-AP-104's law (git status --porcelain
  --untracked-files=no before receipt emission, exit 1 naming each modified tracked path
  unless a declared-dirty row covers it) has no executable gate; bin/hook-court seals receipts
  on the live tree. UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-104's Red Witness court cites the exact command and exit law
  (read this session); no bin/ tool executes it; the register file itself sat modified at
  HEAD a3fd26f before its seal commit aa9c997 — the class is live. |
| Su-Field | S1 = modified tracked path, F = none (no dirty-tree gate), S2 = receipt seal
  base. The seal floats off HEAD. |
| Chesterton's Fence | The landed bin/hook-court stays untouched (Chesterton's fence held);
  the gate is a standalone NEW executable. |
| IFR + conservation | IFR: a receipt seals only on a clean tracked tree or against declared
  dirty rows. Conservation: seal base = HEAD plus zero undeclared deltas. |
| TRIZ separation | Time axis: tree state checked at seal time, not frozen at citation time. |
| Knowledge-Hook binding | kgc_sensor_predicate: `bin/seal-clean-gate` runs git status
  --porcelain --untracked-files=no; refuse law: exit 1 naming each modified tracked path;
  empty output exits 0. |
| Red Witness court | Positive: clean tree exits 0. Negative: plant one tracked-file
  modification — exit 1 naming it; restore — exit 0; a green run under the plant is VACUOUS
  and exits 1. |
| Status | OPEN |

## APO-AP-115 — Register Status-line drift sensor

| step | content |
|---|---|
| Classification | Register-hygiene gap: entry Status rows are hand-maintained prose and no
  gate reads git history, so a LANDED commit under an OPEN Status row passes every existing
  gate. Witnessed live: APO-AP-105/109/111 sat OPEN while 9fe1765/a3fd26f/a33b3c2 carried the
  landing artifacts (fixed this session, unfixed on any fresh clone of prior heads). |
  UNVERIFIED_TARGET |
| Elenchus evidence | APO-AP-24/54 lint entry shape and APO-AP-17 diffs md-vs-TriG ids —
  neither reads git log (read this session); the drift was witnessed on HEAD a3fd26f before
  the fix. |
| Su-Field | S1 = Status row, F = none (no git-history reader), S2 = register truth. The
  row drifts behind git. |
| Chesterton's Fence | Status rows keep free-prose capability (LANDED/BLOCKED + evidence);
  the sensor checks only the OPEN-vs-landing-commit contradiction, it does not constrain
  wording. |
| IFR + conservation | IFR: no entry says OPEN while its named landing commit exists.
  Conservation: sensor adds a check, changes no entry text. |
| TRIZ separation | System axis: git history becomes the Status oracle, replacing hand
  maintenance. |
| Knowledge-Hook binding | kgc_sensor_predicate: `scripts/register_status_drift.sh` scans
  each `## APO-AP-NNN` entry's Status row; refuse law: an OPEN row whose entry names or whose
  git log carries a landing artifact for that id exits 1 naming the id. |
| Red Witness court | Positive: on the current tree (three rows fixed this session) exit 0.
  Negative: plant one OPEN row under APO-AP-109 — exit 1 naming it; restore — exit 0; a green
  run while a stale OPEN row exists is VACUOUS and exits 1. |
| Status | OPEN |

## APO-AP-116 — Seal untracked-closure gate

| step | content |
|---|---|
| Classification | Seal-closure gap: APO-AP-12's law refuses a pinned-but-untracked seal
  path (git ls-files --error-unmatch per pinned path) and no bin/ tool executes it — a
  receipt's seal base floats when a pinned hook law/court/receipt path is untracked (the
  untracked chronon files under lib/ and test/ at HEAD a3fd26f show the class).
  UNVERIFIED_TARGET |
| Elenchus evidence | bin/hook-court records shas and head but has no untracked refusal
  (read this session); APO-AP-12's entry (lines 178-185 per the scan lane) owns the law. |
| Su-Field | S1 = pinned untracked path, F = none (no ls-files check), S2 = seal integrity.
  The seal cites bytes git does not carry. |
| Chesterton's Fence | APO-AP-12's law stays whole; the gate executes it against the paths
  a receipt actually pins. |
| IFR + conservation | IFR: every pinned seal path is git-tracked at seal time.
  Conservation: the gate adds a closure check; pins nothing new. |
| TRIZ separation | Space axis: the seal's authority surface closes over the git-tracked
  set, not the working-tree set. |
| Knowledge-Hook binding | kgc_sensor_predicate: `bin/seal-untracked-gate <receipt>` checks
  each path the receipt pins via git ls-files --error-unmatch; refuse law: exit 1 naming the
  untracked path; all tracked exits 0. |
| Red Witness court | Positive: receipt over tracked pins exits 0. Negative: plant one
  untracked pin — exit 1 naming it; track it — exit 0; a gate that passes with an untracked
  pin present is VACUOUS and exits 1. |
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
