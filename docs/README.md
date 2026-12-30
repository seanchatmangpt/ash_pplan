# ash_pplan documentation index (v26.12.29)

The primary entry point for documentation is the Diátaxis map:
[docs/diataxis/README.md](diataxis/README.md) — tutorials (learn),
how-to guides (accomplish a task), reference (look something up),
and explanation (understand why).

Start there; the quadrants link every documentation page. Pages are also wired into
`mix docs` via the `extras:` and `groups_for_extras:` configurations in `mix.exs`.

---

## Current Release: v26.12.29

- **Planlaw Ring-0/1 Integration (Diátaxis 4-quadrant)**:
  - [Tutorial](diataxis/tutorials/planlaw_integration.md)
  - [How-to](diataxis/how-to/planlaw_integration.md)
  - [Reference](diataxis/reference/planlaw_integration.md)
  - [Explanation](diataxis/explanation/planlaw_integration.md)
- **Wave Seals (TOML)**: live `v26.12.18` receipts live in `receipts/wave_W0_seal.toml` through `receipts/wave_W4_seal.toml` (indexed in `receipts/README.md`).
- **Benchmarks**: live Planlaw `0x0316` 2-pass & canonical baseline ledger in `bench/BASELINES-CANONICAL.md`.
- **Operations & Status**: `ops/BACKLOG-26121.md` and `ops/BLOCKED.md`.

---

## Architectural Boundaries & Principles

- [architecture.md](architecture.md) — Core architecture, descriptor law, SELECT/CONSTRUCT/DO fences, and runtime execution mapping.
- [PACKAGE-BOUNDARY.md](PACKAGE-BOUNDARY.md) — Boundary law: `ash_pplan` owns deliberation core and flight recorder; `ash_a2a` owns sensory nervous system and authority.
- [industrial-deliberation-and-durable-execution-subsystem-prd-ard.md](industrial-deliberation-and-durable-execution-subsystem-prd-ard.md) — Deliberation and durable execution PRD/ARD specification.
- [knowledge_hook_orchestration_prd_ard.md](knowledge_hook_orchestration_prd_ard.md)
  — Knowledge Hook orchestration PRD/ARD: Ring 1 hooks surface, CTQs, refusal-code
  reconciliation, and red-witness traceability.
- [knowledge-hook-defcon-indictment.md](knowledge-hook-defcon-indictment.md)
  — DEFCON Stage 1 read-only indictment of the Knowledge Hook surface. Aporia register and
  ranked findings with file:line evidence (2026-12-29).
- [aporia_court_v27_1_1.md](aporia_court_v27_1_1.md)
  — TRIZ / ARIZ-85AS (`APO-FA-XX` 7-step format) contradiction register and resolutions for
  `AP-01`..`AP-05` (`priv/ontology/aporia_resolutions.trig`).
- [semantic-execution.md](semantic-execution.md) — Semantic projection and execution lifecycle.
- [ontology-only-authoring.md](ontology-only-authoring.md) — Graph-first authoring discipline.
- [powl-extension.md](powl-extension.md) — POWL 2.0 Spark extension and `:tau` AST segmentation.
- [demonstration.md](demonstration.md) — Runnable demonstrations.
- [gcp-lifecycle-simulation.md](gcp-lifecycle-simulation.md) — In-process GCP Marketplace lifecycle simulation.
- [journal-replay-differential-court.md](journal-replay-differential-court.md) — Journal replay differential court.
- [MIRROR-SIM.md](MIRROR-SIM.md) / [MIRROR-SIM-KNOWN-DIVERGENCES.md](MIRROR-SIM-KNOWN-DIVERGENCES.md) — Mirror simulation and known divergences.
- [TEST_TIERS.md](TEST_TIERS.md) — Fast vs full test tiers and `:external_oracle` exclusions.
- [NOTICE.md](NOTICE.md) — Upstream derivations and licensing attribution.

---

## Explanations, How-Tos & Tutorials

- [explanation/lgc_chronon_architecture.md](explanation/lgc_chronon_architecture.md)
- [explanation/segmented_reactor_and_pivot_sagas.md](explanation/segmented_reactor_and_pivot_sagas.md)
- [how_to/bind_a2a_mcp_skill_to_powl2.md](how_to/bind_a2a_mcp_skill_to_powl2.md)
- [how_to/pin_rfc9636_tzif_and_fibo_slices.md](how_to/pin_rfc9636_tzif_and_fibo_slices.md)
- [how-to/powl-engine-demo.md](how-to/powl-engine-demo.md)
- [tutorials/c0_art14_oversight_seed.md](tutorials/c0_art14_oversight_seed.md)

---

## Archived Documentation (`v26.12.18` sweep)

- [archive/](archive/) — Directory of point-in-time documents, historical audits, and prior milestone snapshots (see [archive/README.md](archive/README.md)).
- [archive/jira/](archive/jira/) — Archived release epics, evaluations, and receipts (`v26.11.10`, `v26.11.17`, `v26.12.1`).
- [archive/sjira/](archive/sjira/) — Archived sjira milestone manifests and records.
- [archive/POST-ARCHIVE-MAP.md](archive/POST-ARCHIVE-MAP.md) — Post-archive roadmap and completed P1–P9 item closeouts through `v26.11.10`.
- [archive/COMBINE-HARDEN-MAP.md](archive/COMBINE-HARDEN-MAP.md) — Historical hardening and combine roadmap (archived).

<!-- v26.12.18 audit: 2026-12-18 — updated index for archived docs/archive/{jira,sjira,COMBINE-HARDEN-MAP,POST-ARCHIVE-MAP}.md. -->
<!-- v26.12.29 audit: 2026-12-29 — added knowledge-hook PRD/ARD and DEFCON indictment entries. -->
