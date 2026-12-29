# HFP2 Planning-Guards Integration Plan

> **Document Status:** Integration plan only — `ontology/hfp2_guards.ttl` remains `PARKED` and gates nothing today.  
> **Agent / Wave:** `H033` | `W4` | Mode: `WRITER`  
> **Standing:** `PARTIAL_ALIVE` | `ga_eligible = false`  
> **Single Refusal-Code Authority:** [`refusal_registry.toml`](file:///Users/sac/sjira/rules/graphlaw/refusal_registry.toml) (`schema = "sjira-refusal-registry/26.12.12"`, SHA-256 `28fd5ccf747686affc334fe0cf15d949b3fd98eadb09e7d8396392fa807ee94f`)  
> **Date:** 2026-12-20

---

## 1. Purpose and Scope

This document defines the phased integration plan for [`ontology/hfp2_guards.ttl`](file:///Users/sac/ash_pplan/ontology/hfp2_guards.ttl) (SHA-256 `9c5da8ab8be4591a34cbb6ea0e7b743c2a7a8a98708d08a42c3b7f104761080f`, 460 lines, `owl:versionInfo "0.1.0"`) into the `ash_pplan` conformance surface.

It reconciles:

1. Every hex refusal code cited or bound in `ontology/hfp2_guards.ttl` (`0xE830`, `0xE833`, `0xE834`, `0xE835`, `0xE52D`, `0xE52E`, `0xE890`, `0xE891`, `0xE896`, `0xE897`, `0xE898`, `0xE88F`) against `sjira/rules/graphlaw/refusal_registry.toml`.
2. The five colliding or fenced codes flagged from `HFP2-ARD-0001` §4 (`0xE201`, `0xE501`, `0xE502`, `0xE503`, `0xE893`).
3. Observed drift between `refusal_registry.toml`, `ontology/hfp2_guards.ttl`, and [`lib/ash_pplan/planlaw/codec.ex`](file:///Users/sac/ash_pplan/lib/ash_pplan/planlaw/codec.ex) (SHA-256 `275d521d9b0a697d7ff8502aff3190b37cbcc389f93fed0dee0efcda37b0d864`).

**No refusal codes are minted by this plan or by `ontology/hfp2_guards.ttl`.** No sealed or quarantined file was modified (`fmam`, `sjira/GENESIS.ttl`, `sjira/GALL.ttl`, `planlaw/ARTIFACTS.sha512`-pinned files, or the 12 sealed files in `affidavit/receipts/affidavit_v26_12_19_seal.toml`).

---

## 2. Current On-Disk Baseline

| Artifact | Path | SHA-256 | Current Status |
| :--- | :--- | :--- | :--- |
| HFP2 guard catalog | [`ontology/hfp2_guards.ttl`](file:///Users/sac/ash_pplan/ontology/hfp2_guards.ttl) | `9c5da8ab8be4591a34cbb6ea0e7b743c2a7a8a98708d08a42c3b7f104761080f` | `PARKED` (not in `ggen.toml` `[law].shapes`, not gated by `bin/conform`) |
| Parked FOND profile | [`ontology/fond_policy.ttl`](file:///Users/sac/ash_pplan/ontology/fond_policy.ttl) | `2ea017c80e6f0d64d38a7f8ab70f3d647c3ccdd02260b17c8133e7c683515da1` | `PARKED` (same namespace-split discipline: `fond:` vs `ap:`) |
| Active SHACL profile | [`ontology/shapes.ttl`](file:///Users/sac/ash_pplan/ontology/shapes.ttl) | `0ba31038404c2e83e602f72123f2549fea042e4cf29b81691a2305eedc63c66f` | Active in [`ggen.toml`](file:///Users/sac/ash_pplan/ggen.toml#L39) `[law].shapes` |
| Conformance gate | [`bin/conform`](file:///Users/sac/ash_pplan/bin/conform#L43) | — | Enforces `EXACT_TRIPLES = 2151` on root `ontology.ttl` and SHA-256 copy/overlay parity across `priv/ggen/*/` |
| Refusal registry | [`refusal_registry.toml`](file:///Users/sac/sjira/rules/graphlaw/refusal_registry.toml) | `28fd5ccf747686affc334fe0cf15d949b3fd98eadb09e7d8396392fa807ee94f` | Single authoritative refusal-code registry |
| Planlaw Elixir codec | [`codec.ex`](file:///Users/sac/ash_pplan/lib/ash_pplan/planlaw/codec.ex#L101-L151) | `275d521d9b0a697d7ff8502aff3190b37cbcc389f93fed0dee0efcda37b0d864` | 49 `@refusal_entries`; shows semantic/coverage drift vs registry (see §5) |
| CHRONON-FIBO RFC | [`CHRONON-FIBO-RFC-0001.md`](file:///Users/sac/ash_pplan/specs/rfc/CHRONON-FIBO-RFC-0001.md#L73-L80) | — | Confirms `0xE893` = `Shift/Calculate` vs `Calculate/Shift` drift |
| Lean seal receipt | [`hfp2_lean_seal.toml`](file:///Users/sac/hfp2-lean/receipts/hfp2_lean_seal.toml) | — | `standing = "WAVE_SEALED_PASS"`, `ga_eligible = false`, `toolchain = "leanprover/lean4:v4.36.0"`, 17 modules (15 proof modules), `macos_lake_check_status = "HOST_SANDBOX_UNSUPPORTED_MACOS"`, `p3_lake_check_paranoid_exit = 2` |

> **Workspace gap note:** The standalone `HFP2-ARD-0001` prose file was not found under `ash_pplan`, `sjira`, or `hfp2-lean`. Collision reconciliation in §4 therefore grounds every claim strictly in `refusal_registry.toml`, `sjira/rules/cacp/`, `sjira/docs/reference/`, `ash_pplan/specs/rfc/`, and the `HFP2-ARD-0001` §4 colliding-code list (`0xE201`, `0xE501`, `0xE502`, `0xE503`, `0xE893`).

---

## 3. Reconciliation of `ontology/hfp2_guards.ttl` Against `refusal_registry.toml`

### 3.1 Registry-Bound and Header-Cited Codes

| Code | Registry Name | Registry Spec & Lines | Registry Status | Registry `oid` Field | `hfp2_guards.ttl` Binding & Lines | Audit Status |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `0xE52D` | `FOND_NOT_STRONG_CYCLIC` | `RFC-HPF-26.12.11` (re-homed from `0xE831`, D-i 2026-12-13), lines 488–494 | `active` | **Absent** | `hfp2:Guard_FondCoverage` (lines 305–312), `registryOid "...52D"` | Match (OID missing in TOML) |
| `0xE52E` | `CYCLIC_CHOICE` | `RFC-HPF-26.12.11` (re-homed from `0xE832`, D-i 2026-12-13), lines 497–503 | `active` | **Absent** | `hfp2:Guard_CyclicChoice` (lines 316–321), `registryOid "...52E"` | Match (OID missing in TOML) |
| `0xE830` | `HTN_UNSATISFIABLE` | `RFC-HPF-26.12.11`, lines 1118–1122 | `active` | **Absent** | `hfp2:Guard_HtnCoverage` (lines 325–332), `registryOid "...830"` | Match (OID missing in TOML) |
| `0xE833` | `NON_SEPARABLE_UNSOUND` | `RFC-HPF-26.12.11`, lines 1141–1145 | `active` | **Absent** | Cited in header line 15 **only — no guard individual bound** | **Unbound header citation** |
| `0xE834` | `MISSING_SAGA_COMPENSATOR` | `RFC-HPF-26.12.11`, lines 1148–1152 | `active` | **Absent** | `hfp2:Guard_SagaCompensator` (lines 346–353), `registryOid "...834"` | Match (OID missing in TOML) |
| `0xE835` | `TAU_STATE_LEAK` | `RFC-HPF-26.12.11`, lines 1155–1159 | `active` | **Absent** | `hfp2:Guard_TauStateLeak` (lines 367–372), `registryOid "...835"` | Match (OID missing in TOML) |
| `0xE88F` | `CHRONON_HORIZON_BOUND_EXCEEDED` | `CHRONON-FIBO-RFC-0001`, lines 1689–1694 | `active` | `urn:oid:1.3.6.1.4.1.0.20.2.88F` | `hfp2:Guard_HtnCaps` (lines 389–396), `registryOid "...88F"` | Exact match |
| `0xE890` | `POWL2_SEPARABILITY_VIOLATION` | `PPLAN-SAGA-RFC-0001`, lines 1697–1702 | `active` | `urn:oid:1.3.6.1.4.1.0.20.2.890` | `hfp2:Guard_PowlSeparability` (lines 337–342), `registryOid "...890"` | Exact match |
| `0xE891` | `PPLAN_SAGA_OR_PIVOT_INCOMPLETE` | `PPLAN-SAGA-RFC-0001`, lines 1705–1710 | `active` | `urn:oid:1.3.6.1.4.1.0.20.2.891` | `hfp2:ex_fb_timeout` worked example (lines 447–453), **omitted from header line 16** | **Header omission** |
| `0xE896` | `A2A_MCP_IDEMPOTENCY_CONFLICT` | `PPLAN-SAGA-RFC-0001`, lines 1745–1750 | `active` | `urn:oid:1.3.6.1.4.1.0.20.2.896` | Cited in header line 16 **only — no guard individual bound** | **Unbound header citation** |
| `0xE897` | `SAGA_COMPENSATION_LINEAGE_CORRUPT` | `PPLAN-SAGA-RFC-0001`, lines 1753–1758 | `active` | `urn:oid:1.3.6.1.4.1.0.20.2.897` | `hfp2:Guard_CompensationLineage` (lines 358–363), `registryOid "...897"` | Exact match (note `codec.ex` drift in §5) |
| `0xE898` | `A2A_UNBOUND_POWL2_ACTION` | `PPLAN-SAGA-RFC-0001`, lines 1761–1766 | `active` | `urn:oid:1.3.6.1.4.1.0.20.2.898` | `hfp2:Guard_UnboundAction` (lines 377–384), `registryOid "...898"` | Exact match (note `codec.ex` drift in §5) |

### 3.2 Symbolic-Only Guards (No Hex Code Allocated)

These three individuals in `ontology/hfp2_guards.ttl` correctly omit `hfp2:refusalCode` and `hfp2:registryOid`. No code may be assigned locally; any future allocation must go through `HEX-REG-RFC-0001` into `refusal_registry.toml`.

| Individual | Class | Symbolic Name (`hfp2:refusalSymbol`) | Lines | Notes |
| :--- | :--- | :--- | :--- | :--- |
| `hfp2:Guard_VariantDecrease` | `hfp2:VariantGuard` | `HFP2_VARIANT_NOT_DECREASING` | 405–414 | Floor `0`; violation `hfp2:Op_GTE` (`toVariant >= fromVariant`) |
| `hfp2:Guard_ResourceRank` | `hfp2:ComparisonGuard` | `HFP2_RESOURCE_RANK_ORDER` | 420–428 | Violation `hfp2:Op_LTE`; explicitly **does not** bind `0xE893` |
| `hfp2:Fuse_ProofTamper` | `hfp2:FuseBinding` | `HFP2_FUSE_PROOF_TAMPER` | 432–434 | Missing or tampered proof handle on fused exit-65 refusal |

### 3.3 Catalog Structural Observations

1. **Header vs body sync:** `0xE833` and `0xE896` are cited in header lines 15–16 without guard individuals; `0xE891` is bound in the worked example (lines 447–453) without appearing in header line 16.
2. **OID asymmetry:** Five registry rows (`0xE52D`, `0xE52E`, `0xE830`, `0xE834`, `0xE835`) do not yet carry `oid = "urn:oid:1.3.6.1.4.1.0.20.2.NNN"` in `refusal_registry.toml`, so a Kappa gate cross-checking `hfp2:registryOid` against TOML `oid` will fail closed until those five OIDs are either added to `refusal_registry.toml` (via `sjira` governance) or marked optional for pre-OID legacy rows.
3. **Closed catalog note:** `hfp2_guards.ttl` declares `owl:equivalentClass` covering axioms and pairwise `owl:disjointWith` axioms across its 8 guard subclasses (`AcyclicityGuard`, `ComparisonGuard`, `VariantGuard`, `CoverageGuard`, `CardinalityGuard`, `ArithmeticGuard`, `SetExclusionGuard`, `StructuralGuard`) plus `StateEffectSpec`, `FallbackBinding`, and `FuseBinding`. Notice `hfp2:ArithmeticGuard` has zero concrete individuals in v0.1.0; SHACL shapes must confirm whether empty guard classes are allowed or reserved.
4. **Namespace note:** `hfp2_guards.ttl` uses `hfp2:` (`https://w3id.org/ash-pplan/hfp2#`), whereas root `ontology.ttl` / `ontology/shapes.ttl` use `ap:` (`https://w3id.org/ash-pplan#`) and parked `ontology/fond_policy.ttl` uses `fond:` (`https://w3id.org/ash-pplan/fond#`). Do not merge `hfp2:` triples directly into root `ontology.ttl` without re-pinning `bin/conform` `EXACT_TRIPLES` and `COPY_PACKS`.

---

## 4. `HFP2-ARD-0001` §4 Colliding Codes — Hard Block Matrix

**All five codes below are BLOCKED from binding to HFP2-specific senses in `ontology/hfp2_guards.ttl`.**

| Code | Authoritative Registry Entry | Status in `refusal_registry.toml` | Observed Cross-Repo Collisions | Required Action |
| :--- | :--- | :--- | :--- | :--- |
| **`0xE201`** | `sjira` / `ERR_DFLSS_LEASE_EXPIRED_OR_REPLAYED` (`spec = "S086"`, `refusal_registry.toml:1799-1804`) | `active` | The older cross-spec collision note is resolved in `refusal_registry.toml`: (1) [`cacp_admission.shacl.ttl`](file:///Users/sac/sjira/rules/cacp/cacp_admission.shacl.ttl#L44-L55) RW-03 used `0xE201` for `CACP plaintext-secret` (`ni:///sha-512;` digest grammar); (2) [`RFC-L1BB-0003.md`](file:///Users/sac/sjira/docs/reference/RFC-L1BB-0003.md#L181) and [`RFC-L1BB-0003_L1BB.md`](file:///Users/sac/sjira/docs/reference/RFC-L1BB-0003_L1BB.md#L227) used `0xE201` for `Lease monotonicity violation` (H0/H1). | **DO NOT BIND TO `hfp2:PlanningGuard`.** `0xE201` is active for `ERR_DFLSS_LEASE_EXPIRED_OR_REPLAYED`. Verify `ontology/hfp2_ifr_rules.n3` separately for `hfp2:PlanningGuard`. |
| **`0xE501`** | `planlaw` / `UNGROUNDED_FACT` (lines 283–289, `namespace = "planlaw:0xE501"`, `planlaw_variant = "E501_UngroundedFact"`) | `foreign_do_not_emit` | CACP packet claimed `0xE501` for `ERR_ALIGNMENT_VIOLATION` — **refused as collision** in `refusal_registry.toml:1286-1294` (proposed at `PROPOSED:0xE130`). `RFC-L1BB-0003.md:181` also notes confidentiality dominance on `0xE501`. | **DO NOT EMIT OR REBIND.** Foreign `planlaw-abi` code only. Never assign to HFP2 guards. |
| **`0xE502`** | `planlaw` / `BAD_SLICE` (lines 292–300, `namespace = "planlaw:0xE502"`, `planlaw_variant = "E502_BadSlice"`, `moved_to = "0xE51x"`) | `foreign_do_not_emit` (tombstone pending X-lane move) | Dual-sense collision noted in registry line 300: `RFC-L1BB-0000.md:819`, `RFC-L1BB-0003.md:181`, `RFC-CVE2REQ-0001.md:54`, and `RFC-RPI-0001_v1.1.0-dfcm.md:28` cite `0xE502` for `REFUSAL_CONSERVATION_MISMATCH`. | **DO NOT EMIT OR REBIND.** Wait for X-lane `planlaw` migration to `0xE51x`; never assign to HFP2 guards. |
| **`0xE503`** | `planlaw` / `BAD_OPCODE` (lines 303–309, `namespace = "planlaw:0xE503"`, `planlaw_variant = "E503_BadOpcode"`) | `foreign_do_not_emit` | `fmam` boundary mismatch note (`0xE503` vs `0xE508`) cited in `sjira` docs; `ash_pplan/docs/diataxis/reference/planlaw_integration.md:82` documents `0xE503` strictly as unknown Planlaw opcode. | **DO NOT EMIT OR REBIND.** Foreign `planlaw-abi` code only. Never assign to HFP2 guards. |
| **`0xE893`** | `sjira` / `CHRONON_FIBO_ACTUS_DRIFT` (lines 1721–1726, `oid = "urn:oid:1.3.6.1.4.1.0.20.2.893"`, `spec = "CHRONON-FIBO-RFC-0001"`) | `active` | Transcript-era HFP2 drafts bound `0xE893` to resource-rank inversion. Confirmed locked to FIBO/ACTUS `Shift/Calculate` vs `Calculate/Shift` drift in `CHRONON-FIBO-RFC-0001.md:73,80`. | **DO NOT BIND TO RANK INVERSION.** Keep `hfp2:Guard_ResourceRank` symbolic (`HFP2_RESOURCE_RANK_ORDER`) until `HEX-REG-RFC-0001` allocates a fresh code. |

---

## 5. Observed Drift in `lib/ash_pplan/planlaw/codec.ex`

Before wiring `hfp2_guards.ttl` to runtime checks or Ring 0 emitters, resolve the following discrepancies between [`codec.ex`](file:///Users/sac/ash_pplan/lib/ash_pplan/planlaw/codec.ex#L101-L151) and `refusal_registry.toml`:

| Code | `codec.ex` Atom | `refusal_registry.toml` Name / Status | Drift Class |
| :--- | :--- | :--- | :--- |
| `0xE52D`, `0xE52E`, `0xE830`, `0xE833`, `0xE834`, `0xE835`, `0xE896` | *(absent)* | `active` | Missing from `codec.ex` |
| `0xE801` | `:ontology_hygiene` | `REFUSAL_UNANCHORED_INTERNAL_SYNTAX` (`ONTOLOGY_HYGIENE` moved to `0xE301` per D-i 2026-12-13) | **Stale re-sensed code** |
| `0xE864` | `:popcorn_js_run_or_guard_forbidden` | `CHESTERTON_FENCE_REMOVAL` (`GALL-GRAPH-RFC-0001`) | **Semantic collision** |
| `0xE88F` | `:loop_horizon_exceeded` | `CHRONON_HORIZON_BOUND_EXCEEDED` | Naming divergence |
| `0xE890` | `:powl_non_separable_or_cyclic` | `POWL2_SEPARABILITY_VIOLATION` | Naming divergence |
| `0xE891` | `:saga_incomplete_or_dual_pivot` | `PPLAN_SAGA_OR_PIVOT_INCOMPLETE` | Naming divergence |
| `0xE897` | `:missing_pre_tau_forward_receipt` | `SAGA_COMPENSATION_LINEAGE_CORRUPT` | **Semantic divergence** |
| `0xE898` | `:powl2_non_frontier_binding` | `A2A_UNBOUND_POWL2_ACTION` | Naming divergence |
| `0xE549` | `:g_vault_leak` | `reserved_no_emit` (`alias_of = "0xE597"`) | Non-emittable code present |
| `0xE906`, `0xE908`, `0xE909` | `:branch_sync_violation`, `:heuristic_as_proof_forbidden`, `:escort_weight_non_positive` | `CONFIGSEC_LEAF_DEPRECATED_ROOT_DUPLICATE` (`reserved_no_emit`, bound to `0xE80C`, `0xE802`, `0xE826`) | Deprecated leaf codes present |
| `0xE90C`, `0xE90D` | `:loop_variant_horizon_exceeded`, `:wasm_soak_page_growth` | *(absent from `refusal_registry.toml`)* | Unregistered in single authority |

> **Compatibility rule:** Any runtime rename or deprecation in `codec.ex` belongs in its own implementation wave with court updates, not inside this documentation plan.

---

## 6. Phased Integration Plan

### Phase 0 — Registry Reconciliation (`sjira` Authority Lane)
- **Owner:** `sjira` refusal-registry lane (via `HEX-REG-RFC-0001`).
- **Actions:**
  1. Confirm that the resolved `0xE201` entry (`ERR_DFLSS_LEASE_EXPIRED_OR_REPLAYED`, `spec = "S086"`, `refusal_registry.toml:1799-1804`) has no remaining conflict. Verify `ontology/hfp2_ifr_rules.n3` separately for `hfp2:PlanningGuard`.
  2. Track X-lane move of `planlaw` `0xE502` (`BAD_SLICE`) into `0xE51x` to clear the `REFUSAL_CONSERVATION_MISMATCH` collision.
  3. Decide whether to add explicit `oid` fields to `0xE52D`, `0xE52E`, `0xE830`, `0xE834`, and `0xE835` in `refusal_registry.toml` so Kappa OID cross-checks pass cleanly.
  4. Request fresh hex allocations (if desired) for the three symbolic-only guards: `HFP2_VARIANT_NOT_DECREASING`, `HFP2_RESOURCE_RANK_ORDER`, and `HFP2_FUSE_PROOF_TAMPER`. Until allocated, they remain symbolic only.
- **Exit gate:** Zero duplicate senses across `refusal_registry.toml`. The `0xE201` ruling is recorded at `refusal_registry.toml:1799-1804` (`ERR_DFLSS_LEASE_EXPIRED_OR_REPLAYED`, `active`).

### Phase 1 — `hfp2_guards.ttl` Hygiene & RFC Text (`ash_pplan` Docs Lane)
- **Actions:**
  1. Fix the header comment in `ontology/hfp2_guards.ttl`: add `0xE891` (`PPLAN_SAGA_OR_PIVOT_INCOMPLETE`, worked example), and either bind concrete guard individuals for `0xE833` (`NON_SEPARABLE_UNSOUND`) and `0xE896` (`A2A_MCP_IDEMPOTENCY_CONFLICT`) or move them to a "cited / future binding" note.
  2. Document how `hfp2:Guard_PowlSeparability` (`0xE890`) relates to `0xE833` (`NON_SEPARABLE_UNSOUND`) — do **not** create two conflicting guards for the same violation without distinguishing their admission predicates (e.g., POWL 2.0 structural alternation vs general separability/soundness).
  3. Author an RFC companion under `ash_pplan/specs/rfc/` matching the layout of [`CHRONON-FIBO-RFC-0001.md`](file:///Users/sac/ash_pplan/specs/rfc/CHRONON-FIBO-RFC-0001.md), citing `refusal_registry.toml` by row name/code without restating registry senses.
  4. Reconcile the `hfp2:` vs `ap:` vs `fond:` namespace boundary explicitly (companion profile graph vs merged core ontology).
- **Exit gate:** RFC reviewed against `refusal_registry.toml`; header citations match body triples 1:1.

### Phase 2 — SHACL Profile & `bin/conform` Wiring (Companion Profile First)
- **Constraint:** Root `ontology.ttl` currently passes `bin/conform` with `EXACT_TRIPLES = 2151` and SHA-256 copy-equality across `COPY_PACKS` (`ash-pplan-dsl-pack`, `ash-pplan-pack`, `ash-pplan-workflow-pack`).
- **Actions:**
  1. Author `ontology/hfp2_guards_shapes.ttl` targeting the `hfp2:` namespace (mirroring how `fond_tla.ttl` + `fond_tla_shapes.ttl` stay separated from root `ontology.ttl`).
  2. Enforce in SHACL:
     - Closed covering/disjointness over `hfp2:PlanningGuard` subclasses.
     - Required `hfp2:refusalSymbol` on every `hfp2:PlanningConstruct`.
     - Pattern `^0x[0-9A-F]{4}$` on `hfp2:refusalCode` when present.
     - Explicit deny-list forbidding `0xE201`, `0xE501`, `0xE502`, `0xE503`, and `0xE893` on `hfp2:PlanningGuard` individuals.
     - Explicit rule requiring `hfp2:floorValue = 0` on `hfp2:VariantGuard`.
  3. Wire `ontology/hfp2_guards.ttl` + `ontology/hfp2_guards_shapes.ttl` into a dedicated companion profile gate (or `ggen.toml` `[law].shapes` only after verifying `law validate` parity and zero false positives against root `ontology.ttl`).
- **Exit gate:** `bin/conform` passes unchanged for root `ontology.ttl` (`EXACT_TRIPLES = 2151`) AND the new HFP2 companion validation passes cleanly on `ontology/hfp2_guards.ttl`.

### Phase 3 — Codec & Emitter Alignment
- **Actions:**
  1. Add a registry-parity check asserting that every `hfp2:refusalCode` in `ontology/hfp2_guards.ttl` resolves to an `active` row in `refusal_registry.toml` with matching `name` and (when present in TOML) matching `oid`.
  2. Reconcile `lib/ash_pplan/planlaw/codec.ex` against the drift table in §5 (`0xE801`/`0xE301`, `0xE864`, `0xE897`, missing `0xE52D`/`0xE52E`/`0xE830`/`0xE833`/`0xE834`/`0xE835`/`0xE896`, deprecated `0xE549`/`0xE906`/`0xE908`/`0xE909`, unregistered `0xE90C`/`0xE90D`).
  3. Keep `planlaw:0xE501`–`0xE514` strictly quarantined at the foreign `planlaw-abi` decode boundary; never re-emit them as HFP2 guard codes.
  4. Lower each admitted guard individual along the three declared targets in `hfp2_guards.ttl` lines 23–25: (a) graphlaw N3 fuse / SPARQL rule, (b) SQL-RDF anti-join, or (c) Ring 0 branchless check (`StructuralGuard` uses a Ring 0 block-stack check).

### Phase 4 — Adversarial Red-Witness Courts (Non-Vacuity)
- **Actions:**
  1. Extend `bin/conform-falsify` (or add a dedicated `bin/conform-falsify-hfp2`) with **failing-witness fixtures** proving every guard shape flips red on violation:
     - Uncovered FOND outcome branch (`0xE52D`).
     - Cyclic choice over `hfp2:waitsFor` (`0xE52E`).
     - Uncovered HTN compound task (`0xE830`).
     - Missing saga compensator (`0xE834`).
     - Cyclic `hfp2:compensationPredecessor` lineage (`0xE897`).
     - Tau state leak (`0xE835`).
     - Unbound POWL 2.0 action (`0xE898`).
     - HTN cap > 64 (`0xE88F`).
     - Non-decreasing variant (`HFP2_VARIANT_NOT_DECREASING`).
     - Resource-rank inversion (`HFP2_RESOURCE_RANK_ORDER`).
     - Tampered fuse proof handle (`HFP2_FUSE_PROOF_TAMPER`).
     - **Collision-regression witnesses:** injecting `0xE201`, `0xE501`, `0xE502`, `0xE503`, or `0xE893` onto an `hfp2:PlanningGuard` MUST fail closed.
  2. Require each mutation to fail for the expected guard/code (no vacuous passes).

### Phase 5 — Formal Correspondence Link (`hfp2-lean`)
- Reference [`/Users/sac/hfp2-lean/receipts/hfp2_lean_seal.toml`](file:///Users/sac/hfp2-lean/receipts/hfp2_lean_seal.toml) as the Phase-0 Lean 4 v4.36.0 proof receipt (`17` modules, `15` proof modules, `1457` declarations, `leanchecker` 17/17 pass, `audit_hfp2` clean exit `0`).
- **Known limits preserved verbatim from that receipt:**
  - `ga_eligible = false`
  - `crypto_note = "SHA-512-CHAIN-PHASE0"`
  - `macos_lake_check_status = "HOST_SANDBOX_UNSUPPORTED_MACOS"` (`p3_lake_check_paranoid_exit = 2`)
  - `Hfp2.MetaAudit` and `Hfp2.Audit` are excluded from proof traversal
  - Compiler runtime remains in TCB (no `native_decide` used across the 15 proof modules)
- Lean checks must always invoke the pre-installed toolchain directly with `env -i` (no bare `lean`/`lake`, zero network downloads).

---

## 7. Honest Limits and Non-Claims

1. **Standing:** `PARTIAL_ALIVE`; `ga_eligible = false`. `ontology/hfp2_guards.ttl` is `PARKED` and enforces zero runtime or CI gates today.
2. **Missing source prose:** `HFP2-ARD-0001` §4 full text is absent from the inspected workspaces; colliding codes (`0xE201`, `0xE501`, `0xE502`, `0xE503`, `0xE893`) were reconciled strictly against the on-disk authority `sjira/rules/graphlaw/refusal_registry.toml` and cross-referenced specs.
3. **No unverified assurance claims:** Zero `10^8`/`10^9` soak receipts, zero HSM custody, zero FIPS validation, zero 12-core speedup claims, and zero claim of full operational readiness exist for this integration path.
4. **No sealed-file mutations:** `fmam`, `sjira/GENESIS.ttl`, `sjira/GALL.ttl`, `planlaw/ARTIFACTS.sha512`-pinned files, and all 12 sealed files in `affidavit/receipts/affidavit_v26_12_19_seal.toml` remain untouched.
