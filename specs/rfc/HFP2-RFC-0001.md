# HFP2-RFC-0001: Decidable Admission Guards for HTN, FOND, and POWL 2.0 Planning

- **Status:** Standards Track (`v0.1.0`, 2026-12-21; companion to `ontology/hfp2_guards.ttl`, currently `PARKED`)
- **Standing:** `PARTIAL_ALIVE` | `ga_eligible = false`
- **Refusal-Code Authority:** `sjira/rules/graphlaw/refusal_registry.toml` (`schema = "sjira-refusal-registry/26.12.12"`)
- **Companion Catalog:** `ontology/hfp2_guards.ttl` (`hfp2:` = `https://w3id.org/ash-pplan/hfp2#`)
- **IPR Posture:** BCP 79 (RFC 8179) royalty-free, non-assert open specification.

## 1. Scope and Normative Conventions

The key words `MUST`, `MUST NOT`, `SHALL`, `SHALL NOT`, and `MAY` follow BCP 14 (RFC 2119 and RFC 8174).

This specification defines the decidable pre-execution admission-guard contract for HTN + FOND + POWL 2.0 workflow plans in `ash_pplan`. Every guard refuses (typed refusal plus `haltLeaseOnTrigger = true`) when its violation condition holds; admission guards MUST NOT silently repair, coerce, or retry past a violation.

This specification mints zero refusal codes. Every numeric code cited below resolves to an `active` row in `sjira/rules/graphlaw/refusal_registry.toml` without restating registry senses.

## 2. Namespace and Profile Boundary

1. `hfp2:` (`https://w3id.org/ash-pplan/hfp2#`) is a closed companion profile beside root `ap:` (`https://w3id.org/ash-pplan#`) and parked `fond:` (`https://w3id.org/ash-pplan/fond#`).
2. Implementations MUST NOT merge `hfp2:` triples directly into root `ontology.ttl` without re-pinning `bin/conform` `EXACT_TRIPLES` and `COPY_PACKS` SHA-256 parity.
3. The guard catalog is closed via OWL covering and pairwise `owl:disjointWith` axioms over eight guard subclasses (`AcyclicityGuard`, `ComparisonGuard`, `VariantGuard`, `CoverageGuard`, `CardinalityGuard`, `ArithmeticGuard`, `SetExclusionGuard`, `StructuralGuard`) plus `StateEffectSpec`, `FallbackBinding`, and `FuseBinding`. Any guard pattern outside this closed union SHALL fail admission.

## 3. Registry-Bound Admission Guards

Each guard lowers to one of three execution targets: (a) graphlaw N3 denial fuse / SPARQL rule, (b) SQL-RDF anti-join, or (c) Ring 0 branchless check (`StructuralGuard` uses a Ring 0 block-stack check).

| Guard Individual | Class | Code | Registry Row | Lowering Target |
| --- | --- | --- | --- | --- |
| `hfp2:Guard_FondCoverage` | `CoverageGuard` | `0xE52D` | `FOND_NOT_STRONG_CYCLIC` | N3 / SQL-RDF anti-join |
| `hfp2:Guard_CyclicChoice` | `AcyclicityGuard` | `0xE52E` | `CYCLIC_CHOICE` | N3 / graph cycle check |
| `hfp2:Guard_HtnCoverage` | `CoverageGuard` | `0xE830` | `HTN_UNSATISFIABLE` | N3 / SQL-RDF anti-join |
| `hfp2:Guard_SagaCompensator` | `CoverageGuard` | `0xE834` | `MISSING_SAGA_COMPENSATOR` | N3 / SQL-RDF anti-join |
| `hfp2:Guard_TauStateLeak` | `SetExclusionGuard` | `0xE835` | `TAU_STATE_LEAK` | N3 / set-exclusion check |
| `hfp2:Guard_HtnCaps` | `CardinalityGuard` | `0xE88F` | `CHRONON_HORIZON_BOUND_EXCEEDED` | N3 / Ring 0 bound check (`maxBound = 64`) |
| `hfp2:Guard_PowlSeparability` | `StructuralGuard` | `0xE890` | `POWL2_SEPARABILITY_VIOLATION` | Ring 0 block-stack check |
| `hfp2:ex_fb_timeout` *(worked example)* | `FallbackBinding` | `0xE891` | `PPLAN_SAGA_OR_PIVOT_INCOMPLETE` | N3 / SQL-RDF anti-join |
| `hfp2:Guard_CompensationLineage` | `AcyclicityGuard` | `0xE897` | `SAGA_COMPENSATION_LINEAGE_CORRUPT` | N3 / graph cycle check |
| `hfp2:Guard_UnboundAction` | `CoverageGuard` | `0xE898` | `A2A_UNBOUND_POWL2_ACTION` | N3 / SQL-RDF anti-join |

Two additional active registry codes are cited in `ontology/hfp2_guards.ttl` without concrete guard individuals yet: `0xE833` (`NON_SEPARABLE_UNSOUND`) and `0xE896` (`A2A_MCP_IDEMPOTENCY_CONFLICT`). They remain reserved for explicit predicate separation in a subsequent hygiene pass.

## 4. Symbolic-Only Guards (Unallocated Hex Codes)

The following constructs MUST remain symbolic-only until allocated via `HEX-REG-RFC-0001` in `sjira/rules/graphlaw/refusal_registry.toml`:

| Individual | Class | Symbolic Name | Admission Predicate |
| --- | --- | --- | --- |
| `hfp2:Guard_VariantDecrease` | `VariantGuard` | `HFP2_VARIANT_NOT_DECREASING` | `toVariant >= fromVariant` or below `floorValue = 0` |
| `hfp2:Guard_ResourceRank` | `ComparisonGuard` | `HFP2_RESOURCE_RANK_ORDER` | `requestsResource.hasRank <= holdsResource.hasRank` |
| `hfp2:Fuse_ProofTamper` | `FuseBinding` | `HFP2_FUSE_PROOF_TAMPER` | Missing or tampered proof handle on exit-65 fused refusal |

## 5. Colliding-Code Hard Block

HFP2 guards MUST NOT bind or emit any of the following five codes:

- `0xE201` (active `ERR_DFLSS_LEASE_EXPIRED_OR_REPLAYED`, `spec = "S086"` in `refusal_registry.toml:1799-1804`; MUST NOT be bound to `hfp2:PlanningGuard`)
- `0xE501` (`foreign_do_not_emit` — `planlaw:0xE501`)
- `0xE502` (`foreign_do_not_emit` — `planlaw:0xE502`, pending X-lane move)
- `0xE503` (`foreign_do_not_emit` — `planlaw:0xE503`)
- `0xE893` (active `CHRONON_FIBO_ACTUS_DRIFT` in `CHRONON-FIBO-RFC-0001`; MUST NOT be bound to resource-rank inversion)

## 6. N3 / IFR Rules Companion

The Term 2 N3 denial-rule skeleton lives at `ontology/hfp2_ifr_rules.n3`, following the same `ggen law validate` dialect as `ontology/law_parity.n3` (no hyphenated prefix names, exact `http://www.w3.org/2000/10/swap/log#` namespace, `=> false` denial heads).

## 7. Honest Limits

1. `ontology/hfp2_guards.ttl` and `ontology/hfp2_ifr_rules.n3` are `PARKED` companion profiles and enforce zero runtime or CI gates until wired into `ontology/hfp2_guards_shapes.ttl` and `bin/conform-falsify`.
2. Formal proof receipts in `hfp2-lean/receipts/hfp2_lean_seal.toml` carry `ga_eligible = false` and `macos_lake_check_status = "HOST_SANDBOX_UNSUPPORTED_MACOS"`.
3. Runtime `lib/ash_pplan/planlaw/codec.ex` drift documented in `docs/HFP2_GUARDS_INTEGRATION_PLAN.md` §5 is out of scope for this specification revision.
