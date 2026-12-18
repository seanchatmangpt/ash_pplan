# Markdown Disposition Ledger — v26.12.18

Audit date: `2026-12-18` · Branch: `main` · Tracked `.md` files (`git ls-files '*.md'`): **375**

| Bucket | Count |
| :--- | ---: |
| Tracked `UPDATED` | 130 |
| Tracked `ARCHIVED` | 245 |
| Tracked `SKIPPED` | 0 |
| **Total tracked `.md`** | **375** |

## Newly Created / Moved-In `.md` Files (added in this commit)

| Path | Disposition | Notes |
| :--- | :--- | :--- |
| `docs/archive/MD-DISPOSITION-v26.12.18.md` | `UPDATED` | this disposition ledger |
| `docs/archive/dsls-regen-2026-11-07.md` | `ARCHIVED` | moved from gitignored `documentation/dsls-regen-2026-11-07.md` |
| `notes/archive/README.md` | `UPDATED` | archive index covering `notes/archive/` (30 `.md` + 4 non-`.md`) |
| `receipts/README.md` | `UPDATED` | index pointing to live `v26.12.18` `.toml` seals, `receipts/archive/`, and 10 kept referenced `.md` receipts |

## Gitignored Local `.md` Buckets

| Bucket | Before | Disposition | After / Notes |
| :--- | ---: | :--- | :--- |
| `doc/` (ExDoc HTML/MD output) | 213 | REGENERATED | `mix docs` exit 0 -> 302 `.md` files |
| `documentation/` | 3 | MOVED + REGENERATED | `dsls-regen-2026-11-07.md` moved to `docs/archive/`; 2 DSL docs regenerated via `mix ash_pplan.dsl_docs` (`--check` exit 0) |
| `tmp/` (scratch `.md` reports) | 28 | REMOVED | 28/28 removed individually (`REMAINING=0`, no `rm -rf`) |
| `scripts/` (`.venv` site-packages) | 14 | PRESERVED | all 14 are third-party Python venv files under `scripts/.venv/lib/python3.14/site-packages/` |

## Non-Markdown Support Fixes Included

- `bin/manufacture:26`: updated path comment `docs/jira/` -> `docs/archive/jira/`.
- `priv/ggen/vendor/PACKS.lock.json`: re-pinned 2 stale sha256 entries for `tokyo-depeg-burn-in-pack/{ontology.ttl,pack.toml}` left behind by `c987d66` (`BLAKE3` -> `SHA-512` migration) so `./priv/ggen/vendor/verify_lock.sh` exits 0.

## Full Tracked `.md` Disposition Table (375 files, zero exceptions)

| Path | Disposition | Notes |
| :--- | :--- | :--- |
| `.claude/agents/mirror-sim-engineer.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `.claude/agents/mirror-sim-mutation-author.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `.claude/agents/mirror-sim-skeptic.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `.claude/skills/mirror-sim-gate/SKILL.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `.claude/skills/mirror-sim-mutation/SKILL.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `AGENTS.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `CHANGELOG.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `DIRTY_TREE_DISPOSITION.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `HANDWRITTEN.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `bench/BASELINES-CANONICAL.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `bench/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `bench/archive/BASELINE-2026-10-03.md` | `ARCHIVED` | git mv from `bench/BASELINE-2026-10-03.md` |
| `bench/archive/CLAIMS-BASELINE-2026-11-07.md` | `ARCHIVED` | git mv from `bench/CLAIMS-BASELINE-2026-11-07.md` |
| `bench/archive/COMPILER-BASELINE-2026-10-03.md` | `ARCHIVED` | git mv from `bench/COMPILER-BASELINE-2026-10-03.md` |
| `bench/archive/OCEL-SCALING-2026-10-03.md` | `ARCHIVED` | git mv from `bench/OCEL-SCALING-2026-10-03.md` |
| `bench/archive/STANDING-CLOSURE-BASELINE-2026-10-03.md` | `ARCHIVED` | git mv from `bench/STANDING-CLOSURE-BASELINE-2026-10-03.md` |
| `bench/archive/STORE-SCALING-2026-10-03.md` | `ARCHIVED` | git mv from `bench/STORE-SCALING-2026-10-03.md` |
| `bench/archive/TDB-BASELINE-2026-10-03.md` | `ARCHIVED` | git mv from `bench/TDB-BASELINE-2026-10-03.md` |
| `bench/fleet/FLEET-BASELINE.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/MIRROR-SIM-KNOWN-DIVERGENCES.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/MIRROR-SIM.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/NOTICE.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/PACKAGE-BOUNDARY.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/TEST_TIERS.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/architecture.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/archive/COMBINE-HARDEN-MAP.md` | `ARCHIVED` | git mv from `docs/COMBINE-HARDEN-MAP.md` |
| `docs/archive/COMMIT-GROUPING-2026-10-04.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/POST-ARCHIVE-MAP.md` | `ARCHIVED` | git mv from `docs/POST-ARCHIVE-MAP.md` |
| `docs/archive/README.md` | `UPDATED` | archive index updated for v26.12.18 |
| `docs/archive/coverage-index-2026-10-03.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/coverage-index-2026-10-04.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/dfcm-ash-extension-closure.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/jira/ECO-AS-CONFIG.md` | `ARCHIVED` | git mv from `docs/jira/ECO-AS-CONFIG.md` |
| `docs/archive/jira/ECO-ASHEXT-ADDITION-VERDICT.md` | `ARCHIVED` | git mv from `docs/jira/ECO-ASHEXT-ADDITION-VERDICT.md` |
| `docs/archive/jira/ECO-ASHREACTOR-STEPS.md` | `ARCHIVED` | git mv from `docs/jira/ECO-ASHREACTOR-STEPS.md` |
| `docs/archive/jira/ECO-ASHRESOURCE-TEMPLATES.md` | `ARCHIVED` | git mv from `docs/jira/ECO-ASHRESOURCE-TEMPLATES.md` |
| `docs/archive/jira/ECO-BEAM4PM-PACK-MAPPING.md` | `ARCHIVED` | git mv from `docs/jira/ECO-BEAM4PM-PACK-MAPPING.md` |
| `docs/archive/jira/ECO-EXT-AUDIT.md` | `ARCHIVED` | git mv from `docs/jira/ECO-EXT-AUDIT.md` |
| `docs/archive/jira/ECO-FOND-PACK-RECONCILIATION.md` | `ARCHIVED` | git mv from `docs/jira/ECO-FOND-PACK-RECONCILIATION.md` |
| `docs/archive/jira/ECO-GATE-CONVENTION-DECISION.md` | `ARCHIVED` | git mv from `docs/jira/ECO-GATE-CONVENTION-DECISION.md` |
| `docs/archive/jira/ECO-GENERATED-DOCS.md` | `ARCHIVED` | git mv from `docs/jira/ECO-GENERATED-DOCS.md` |
| `docs/archive/jira/ECO-IGNITER-COMPOSE.md` | `ARCHIVED` | git mv from `docs/jira/ECO-IGNITER-COMPOSE.md` |
| `docs/archive/jira/ECO-IGNITER-DERIVED-COUNT.md` | `ARCHIVED` | git mv from `docs/jira/ECO-IGNITER-DERIVED-COUNT.md` |
| `docs/archive/jira/ECO-OTEL-WEAVER-EVAL.md` | `ARCHIVED` | git mv from `docs/jira/ECO-OTEL-WEAVER-EVAL.md` |
| `docs/archive/jira/ECO-PETAL-DEP-STRATEGY.md` | `ARCHIVED` | git mv from `docs/jira/ECO-PETAL-DEP-STRATEGY.md` |
| `docs/archive/jira/ECO-PORTABLE-CONSEQUENCE-EVAL.md` | `ARCHIVED` | git mv from `docs/jira/ECO-PORTABLE-CONSEQUENCE-EVAL.md` |
| `docs/archive/jira/ECO-PROVIDER-QUALIFICATION.md` | `ARCHIVED` | git mv from `docs/jira/ECO-PROVIDER-QUALIFICATION.md` |
| `docs/archive/jira/ECO-REACTOR-DAG.md` | `ARCHIVED` | git mv from `docs/jira/ECO-REACTOR-DAG.md` |
| `docs/archive/jira/ECO-REACTOR-GENERIC.md` | `ARCHIVED` | git mv from `docs/jira/ECO-REACTOR-GENERIC.md` |
| `docs/archive/jira/ECO-SA2A-EXECUTION.md` | `ARCHIVED` | git mv from `docs/jira/ECO-SA2A-EXECUTION.md` |
| `docs/archive/jira/ECO-SA2A-PACKS.md` | `ARCHIVED` | git mv from `docs/jira/ECO-SA2A-PACKS.md` |
| `docs/archive/jira/ECO-SAGA-COMPENSATE.md` | `ARCHIVED` | git mv from `docs/jira/ECO-SAGA-COMPENSATE.md` |
| `docs/archive/jira/ECO-SAGA-UPSTREAM-PR.md` | `ARCHIVED` | git mv from `docs/jira/ECO-SAGA-UPSTREAM-PR.md` |
| `docs/archive/jira/ECO-SEMANTIC-GATE-WITNESS.md` | `ARCHIVED` | git mv from `docs/jira/ECO-SEMANTIC-GATE-WITNESS.md` |
| `docs/archive/jira/ECO-SPARK-PATCH.md` | `ARCHIVED` | git mv from `docs/jira/ECO-SPARK-PATCH.md` |
| `docs/archive/jira/ECO-TOKYO-PROMOTION.md` | `ARCHIVED` | git mv from `docs/jira/ECO-TOKYO-PROMOTION.md` |
| `docs/archive/jira/ECO-UPSTREAM-GATE-PROMOTION.md` | `ARCHIVED` | git mv from `docs/jira/ECO-UPSTREAM-GATE-PROMOTION.md` |
| `docs/archive/jira/ECO-UPSTREAM-IGNITER-FIXES.md` | `ARCHIVED` | git mv from `docs/jira/ECO-UPSTREAM-IGNITER-FIXES.md` |
| `docs/archive/jira/ECO-UPSTREAM-WORKFLOW-PACK.md` | `ARCHIVED` | git mv from `docs/jira/ECO-UPSTREAM-WORKFLOW-PACK.md` |
| `docs/archive/jira/v26.11.10/000-SURVEY-RECEIPT.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/000-SURVEY-RECEIPT.md` |
| `docs/archive/jira/v26.11.10/ECO-DURABLE-OBLIGATION-VERDICT.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/ECO-DURABLE-OBLIGATION-VERDICT.md` |
| `docs/archive/jira/v26.11.10/ECO-HEX-PUBLISH-READINESS.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/ECO-HEX-PUBLISH-READINESS.md` |
| `docs/archive/jira/v26.11.10/ECO-POWL-SOUNDNESS-VERDICT.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/ECO-POWL-SOUNDNESS-VERDICT.md` |
| `docs/archive/jira/v26.11.10/ECO-ZERO-MOCK-DISCIPLINE.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/ECO-ZERO-MOCK-DISCIPLINE.md` |
| `docs/archive/jira/v26.11.10/EPIC-RELEASE-v26.11.10.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/EPIC-RELEASE-v26.11.10.md` |
| `docs/archive/jira/v26.11.10/HEX-RELEASE-COURT-RECEIPT.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/HEX-RELEASE-COURT-RECEIPT.md` |
| `docs/archive/jira/v26.11.10/SWARM-REVIEW-SYNTHESIS.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/SWARM-REVIEW-SYNTHESIS.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-01-ZACH-DANIEL.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-01-ZACH-DANIEL.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-02-JOE-ARMSTRONG.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-02-JOE-ARMSTRONG.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-03-JOSE-VALIM.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-03-JOSE-VALIM.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-04-CHRIS-MCCORD.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-04-CHRIS-MCCORD.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-05-PRAGMATIC-PROGRAMMERS.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-05-PRAGMATIC-PROGRAMMERS.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-06-FRANCESCO-CESARINI.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-06-FRANCESCO-CESARINI.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-07-MIKE-WILLIAMS.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-07-MIKE-WILLIAMS.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-08-ROBERT-VIRDING.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-08-ROBERT-VIRDING.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-09-FRED-HEBERT.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-09-FRED-HEBERT.md` |
| `docs/archive/jira/v26.11.10/evaluations/EVAL-10-RICH-HICKEY.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.10/evaluations/EVAL-10-RICH-HICKEY.md` |
| `docs/archive/jira/v26.11.12/TODO-FIX-AND-FINISH.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.12/TODO-FIX-AND-FINISH.md` |
| `docs/archive/jira/v26.11.15/01_test_suite_audit.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.15/01_test_suite_audit.md` |
| `docs/archive/jira/v26.11.15/02_mutation_audit.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.15/02_mutation_audit.md` |
| `docs/archive/jira/v26.11.15/03_benchmarks_and_surfaces.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.15/03_benchmarks_and_surfaces.md` |
| `docs/archive/jira/v26.11.16/migration-plan.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.16/migration-plan.md` |
| `docs/archive/jira/v26.11.17/code-alignment.md` | `ARCHIVED` | git mv from `docs/jira/v26.11.17/code-alignment.md` |
| `docs/archive/jira/v26.12.1/stateright-differential-retired.md` | `ARCHIVED` | git mv from `docs/jira/v26.12.1/stateright-differential-retired.md` |
| `docs/archive/pplan-w3c-audit-2026-10-04.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/sjira/v26.10.6/plans/w20-ash-pplan-adjudication.md` | `ARCHIVED` | git mv from `docs/sjira/v26.10.6/plans/w20-ash-pplan-adjudication.md` |
| `docs/archive/sjira/v26.10.8/CERTIFY-VERIFY.md` | `ARCHIVED` | git mv from `docs/sjira/v26.10.8/CERTIFY-VERIFY.md` |
| `docs/archive/sjira/v26.10.8/STANDING-RECEIPT.md` | `ARCHIVED` | git mv from `docs/sjira/v26.10.8/STANDING-RECEIPT.md` |
| `docs/archive/sjira/v26.10.8/reclose/RECLOSE.md` | `ARCHIVED` | git mv from `docs/sjira/v26.10.8/reclose/RECLOSE.md` |
| `docs/archive/sjira/v26.10.8/rewitness/REWITNESS.md` | `ARCHIVED` | git mv from `docs/sjira/v26.10.8/rewitness/REWITNESS.md` |
| `docs/archive/sjira/v26.10.8/round6.md` | `ARCHIVED` | git mv from `docs/sjira/v26.10.8/round6.md` |
| `docs/archive/v26.10.3/ecosystem-gap-inventory.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/v26.9.19/000-survey.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/v26.9.19/001-pr-5.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/whats-new-2026-10-04.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/working-backwards-press-release-v26.9.6.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/archive/working-backwards-press-release-v26.9.7.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `docs/case-studies/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/case-studies/REPRODUCE.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/case-studies/_template.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/case-studies/comparison.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/case-studies/corpora.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/case-studies/finance-transformation.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/case-studies/order-to-cash.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/case-studies/procure-to-pay.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/case-studies/receipts/case-study-20261004T025422Z.md` | `ARCHIVED` | historical case-study receipt retained in-place (active `bin/case-study` / `README.md` / `order-to-cash.md` ref) |
| `docs/case-studies/receipts/case-study-20261004T025521Z.md` | `ARCHIVED` | historical case-study receipt retained in-place (active `bin/case-study` / `README.md` / `order-to-cash.md` ref) |
| `docs/case-studies/receipts/case-study-20261004T030002Z.md` | `ARCHIVED` | historical case-study receipt retained in-place (active `bin/case-study` / `README.md` / `order-to-cash.md` ref) |
| `docs/case-studies/receipts/case-study-20261004T032157Z.md` | `ARCHIVED` | historical case-study receipt retained in-place (active `bin/case-study` / `README.md` / `order-to-cash.md` ref) |
| `docs/case-studies/receipts/case-study-20261004T034050Z.md` | `ARCHIVED` | historical case-study receipt retained in-place (active `bin/case-study` / `README.md` / `order-to-cash.md` ref) |
| `docs/case-studies/receipts/case-study-20261004T084906Z.md` | `ARCHIVED` | historical case-study receipt retained in-place (active `bin/case-study` / `README.md` / `order-to-cash.md` ref) |
| `docs/case-studies/receipts/case-study-20261004T091414Z.md` | `ARCHIVED` | historical case-study receipt retained in-place (active `bin/case-study` / `README.md` / `order-to-cash.md` ref) |
| `docs/case-studies/roi-model.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/demonstration.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/explanation/architecture-and-fences.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/explanation/cross-repo-vocabulary.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/explanation/durable-ledger-and-stores.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/explanation/durable-primitives.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/explanation/planlaw_integration.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/explanation/process-evidence-and-ocel.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/explanation/standing-receipts-and-the-ladder.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/explanation/tokyo-depeg-burn-in.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/a2a-facade.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/add-a-durable-store-backend.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/adopt-a-marketplace-pack.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/execute-a-plan.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/planlaw_integration.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/run-a-durable-run.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/run-the-ggen-gates.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/run-the-tokyo-burn-in.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/schedule-work-with-ashoban.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/how-to/validate-a-fond-policy.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/cli-and-release-gate.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_a2a.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_action.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_capability.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_capabilitypack.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_catalog.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_compiler.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_config.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_controlplane.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_dsl.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_executionreceipt.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_fond.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_frontierevidence.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_manufacturetargets.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_oban.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_policyclosure.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_processevidence.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_provider.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_providers.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_reactor.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_reactoroutcome.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_realization.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_releasereceipt.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_runtimecontract.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_sa2a.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_standing.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_statemachine.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/ashpplan_workflow.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/modules/mix_tasks.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/ontology-and-shapes.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/planlaw_integration.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/public-api.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/reference/vendor-pinning.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/tutorials/durable-engine-tutorial.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/tutorials/install-and-first-plan.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/diataxis/tutorials/planlaw_integration.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/explanation/lgc_chronon_architecture.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/explanation/segmented_reactor_and_pivot_sagas.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/gcp-lifecycle-simulation.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/how-to/powl-engine-demo.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/how_to/bind_a2a_mcp_skill_to_powl2.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/how_to/pin_rfc9636_tzif_and_fibo_slices.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/industrial-deliberation-and-durable-execution-subsystem-prd-ard.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/journal-replay-differential-court.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/ontology-only-authoring.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/powl-extension.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/semantic-execution.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `docs/tutorials/c0_art14_oversight_seed.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `lib/HANDWRITTEN.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `lib/ash_pplan/vsm/HANDWRITTEN.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `notes/archive/2026-q4/chicago-adoption.md` | `ARCHIVED` | git mv from `notes/chicago-adoption.md` |
| `notes/archive/2026-q4/ferroplan-fond-verdict-2026-10-03.md` | `ARCHIVED` | git mv from `notes/ferroplan-fond-verdict-2026-10-03.md` |
| `notes/archive/2026-q4/ggen-igniter-feature-audit.md` | `ARCHIVED` | git mv from `notes/ggen-igniter-feature-audit.md` |
| `notes/archive/2026-q4/graphlaw-engine.md` | `ARCHIVED` | git mv from `notes/graphlaw-engine.md` |
| `notes/archive/2026-q4/graphlaw-wasm-api-survey.md` | `ARCHIVED` | git mv from `notes/graphlaw-wasm-api-survey.md` |
| `notes/archive/2026-q4/landing-manifest-2026-11-07.md` | `ARCHIVED` | git mv from `notes/landing-manifest-2026-11-07.md` |
| `notes/archive/2026-q4/ocel-vocabulary-audit-2026-10-03.md` | `ARCHIVED` | git mv from `notes/ocel-vocabulary-audit-2026-10-03.md` |
| `notes/archive/2026-q4/receipt-schema-diff-2026-10-03.md` | `ARCHIVED` | git mv from `notes/receipt-schema-diff-2026-10-03.md` |
| `notes/archive/2026-q4/sa2a-adapter-verdict-2026-10-03.md` | `ARCHIVED` | git mv from `notes/sa2a-adapter-verdict-2026-10-03.md` |
| `notes/archive/2026-q4/seal-manifest-v3-2026-11-07.md` | `ARCHIVED` | git mv from `notes/seal-manifest-v3-2026-11-07.md` |
| `notes/archive/2026-q4/seal-rehearsal-v2-2026-11-07.md` | `ARCHIVED` | git mv from `notes/seal-rehearsal-v2-2026-11-07.md` |
| `notes/archive/2026-q4/twin-handoff-ash-a2a.md` | `ARCHIVED` | git mv from `notes/twin-handoff-ash-a2a.md` |
| `notes/archive/2026-q4/v26117-wave-ledger-2026-11-07.md` | `ARCHIVED` | git mv from `notes/v26117-wave-ledger-2026-11-07.md` |
| `notes/archive/reclaimed-home/DISK_CLEANUP_SESSION_2026-07-14.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/Fortune5_Enterprise_Integration_Patterns.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/Fortune5_JTBD_Automation_Framework.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/Fortune5_JTBD_Validation_Scenarios.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/Fortune5_MCP_Enterprise_Integration_Analysis.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/GIT-SAFETY-COMPLETE.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/ORIGINAL_REQUEST.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/PORTFOLIO_CHANGELOG_2026-04-26.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/TRUEX-COLD-LOAD.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/chatman-ecosystem-2030-press-release.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/dogplatform.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/dx-matrix.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/emitted-manifest-hooks.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/gitvan-backup-20250919-084758-BACKUP-INFO.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/hive-queen-cron-receipt.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/phoenix_test.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `notes/archive/reclaimed-home/series.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `ops/BACKLOG-26121.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `ops/BLOCKED.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `planning/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `planning/archive/README.md` | `ARCHIVED` | pre-existing archive file retained under archive/ |
| `priv/courts/airbus_parity/corpus/MANIFEST.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `priv/courts/airbus_parity/receipts/INDEX.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `priv/ggen/ash-pplan-durable-chaos-pack/MANIFEST.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/01-filesystem-network-failure-isolation/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/02-qualification-gated-release/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/03-approval-halt-resume/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/04-provider-refusal-alternate/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/05-hddl-decomposition/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/06-fond-replanning/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/07-durability-evidence/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/08-sa2a-remote-refusal/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/09-dynamic-branch-switch/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/10-recursive-bounded/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/11-authority-denied-refusal/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/ggen/vendor/workflow-corpus-pack/fixtures/12-interchangeable-realizations/expected.md` | `UPDATED` | audited in-place; preserved verbatim (hash-locked in `priv/ggen/vendor/PACKS.lock.json`) |
| `priv/vendor/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `receipts/archive/INDEX-2026-10-03.md` | `ARCHIVED` | git mv from `receipts/INDEX-2026-10-03.md` |
| `receipts/archive/INDEX-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/INDEX-2026-10-04.md` |
| `receipts/archive/alignment-wave-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/alignment-wave-2026-10-04.md` |
| `receipts/archive/ash-14.md` | `ARCHIVED` | git mv from `receipts/ash-14.md` |
| `receipts/archive/ash-5.md` | `ARCHIVED` | git mv from `receipts/ash-5.md` |
| `receipts/archive/ash-6.md` | `ARCHIVED` | git mv from `receipts/ash-6.md` |
| `receipts/archive/bench-triage-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/bench-triage-2026-10-04.md` |
| `receipts/archive/calver-policy-audit-2026-10-01.md` | `ARCHIVED` | git mv from `receipts/calver-policy-audit-2026-10-01.md` |
| `receipts/archive/case-study-layer-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/case-study-layer-2026-10-04.md` |
| `receipts/archive/demonstration-court-classification-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/demonstration-court-classification-2026-10-04.md` |
| `receipts/archive/dep-pin-consistency-2026-10-01.md` | `ARCHIVED` | git mv from `receipts/dep-pin-consistency-2026-10-01.md` |
| `receipts/archive/deps-sanity-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/deps-sanity-2026-10-04.md` |
| `receipts/archive/dets-repair-reverify-2026-10-03.md` | `ARCHIVED` | git mv from `receipts/dets-repair-reverify-2026-10-03.md` |
| `receipts/archive/docs-lint-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/docs-lint-2026-10-04.md` |
| `receipts/archive/docs-lint-fix-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/docs-lint-fix-2026-10-04.md` |
| `receipts/archive/elixir-floor-enablement-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/elixir-floor-enablement-2026-10-04.md` |
| `receipts/archive/engine-reports-2026-10-03/engine-report-ash-pplan-durable-chaos.md` | `ARCHIVED` | git mv from `receipts/engine-reports-2026-10-03/engine-report-ash-pplan-durable-chaos.md` |
| `receipts/archive/engine-reports-2026-10-03/engine-report-ash-pplan-durable-tla.md` | `ARCHIVED` | git mv from `receipts/engine-reports-2026-10-03/engine-report-ash-pplan-durable-tla.md` |
| `receipts/archive/engine-reports-2026-10-03/engine-report-ash-pplan-standing.md` | `ARCHIVED` | git mv from `receipts/engine-reports-2026-10-03/engine-report-ash-pplan-standing.md` |
| `receipts/archive/engine-reports-2026-10-03/engine-report-ash-pplan-store-conformance.md` | `ARCHIVED` | git mv from `receipts/engine-reports-2026-10-03/engine-report-ash-pplan-store-conformance.md` |
| `receipts/archive/engine-reports-2026-10-03/engine-report-ash-pplan-workflow.md` | `ARCHIVED` | git mv from `receipts/engine-reports-2026-10-03/engine-report-ash-pplan-workflow.md` |
| `receipts/archive/engine-reports-2026-10-03/engine-report-ash-pplan.md` | `ARCHIVED` | git mv from `receipts/engine-reports-2026-10-03/engine-report-ash-pplan.md` |
| `receipts/archive/engine-reports-2026-10-03/engine-report-x.md` | `ARCHIVED` | git mv from `receipts/engine-reports-2026-10-03/engine-report-x.md` |
| `receipts/archive/ex4pm-triage-2026-10-01.md` | `ARCHIVED` | git mv from `receipts/ex4pm-triage-2026-10-01.md` |
| `receipts/archive/f14.md` | `ARCHIVED` | git mv from `receipts/f14.md` |
| `receipts/archive/f8.md` | `ARCHIVED` | git mv from `receipts/f8.md` |
| `receipts/archive/final-confirm-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/final-confirm-2026-10-04.md` |
| `receipts/archive/final-release-receipt-26.10.1.md` | `ARCHIVED` | git mv from `receipts/final-release-receipt-26.10.1.md` |
| `receipts/archive/fleet-spot-check-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/fleet-spot-check-2026-10-04.md` |
| `receipts/archive/fleet-wave-w16-2026-10-03.md` | `ARCHIVED` | git mv from `receipts/fleet-wave-w16-2026-10-03.md` |
| `receipts/archive/fleet-wave-w20-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/fleet-wave-w20-2026-10-04.md` |
| `receipts/archive/fleet-wave-w21-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/fleet-wave-w21-2026-10-04.md` |
| `receipts/archive/fleet-wave-w25-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/fleet-wave-w25-2026-10-04.md` |
| `receipts/archive/gate-bin-gate-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-bin-gate-2026-10-04.md` |
| `receipts/archive/gate-bin-gate-2026-10-04b.md` | `ARCHIVED` | git mv from `receipts/gate-bin-gate-2026-10-04b.md` |
| `receipts/archive/gate-bin-gate-2026-10-04c.md` | `ARCHIVED` | git mv from `receipts/gate-bin-gate-2026-10-04c.md` |
| `receipts/archive/gate-bin-gate-2026-10-04d.md` | `ARCHIVED` | git mv from `receipts/gate-bin-gate-2026-10-04d.md` |
| `receipts/archive/gate-courts-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-courts-2026-10-04.md` |
| `receipts/archive/gate-courts-b-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-courts-b-2026-10-04.md` |
| `receipts/archive/gate-courts-c-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-courts-c-2026-10-04.md` |
| `receipts/archive/gate-courts-d-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-courts-d-2026-10-04.md` |
| `receipts/archive/gate-courts-e-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-courts-e-2026-10-04.md` |
| `receipts/archive/gate-dashboard-boot-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-dashboard-boot-2026-10-04.md` |
| `receipts/archive/gate-durable-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-durable-2026-10-04.md` |
| `receipts/archive/gate-full-suite-2026-10-04b.md` | `ARCHIVED` | git mv from `receipts/gate-full-suite-2026-10-04b.md` |
| `receipts/archive/gate-full-suite-2026-10-04c.md` | `ARCHIVED` | git mv from `receipts/gate-full-suite-2026-10-04c.md` |
| `receipts/archive/gate-full-suite-2026-10-04d.md` | `ARCHIVED` | git mv from `receipts/gate-full-suite-2026-10-04d.md` |
| `receipts/archive/gate-full-suite-2026-10-04e.md` | `ARCHIVED` | git mv from `receipts/gate-full-suite-2026-10-04e.md` |
| `receipts/archive/gate-gcp-court-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-gcp-court-2026-10-04.md` |
| `receipts/archive/gate-marketplace-sim-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-marketplace-sim-2026-10-04.md` |
| `receipts/archive/gate-marketplace-sim-b-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-marketplace-sim-b-2026-10-04.md` |
| `receipts/archive/gate-ontology-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-ontology-2026-10-04.md` |
| `receipts/archive/gate-petal-fw-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-petal-fw-2026-10-04.md` |
| `receipts/archive/gate-playwright-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-playwright-2026-10-04.md` |
| `receipts/archive/gate-playwright-b-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-playwright-b-2026-10-04.md` |
| `receipts/archive/gate-post020-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-post020-2026-10-04.md` |
| `receipts/archive/gate-replay-burnin-2026-10-03.md` | `ARCHIVED` | git mv from `receipts/gate-replay-burnin-2026-10-03.md` |
| `receipts/archive/gate-vendor-lock-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-vendor-lock-2026-10-04.md` |
| `receipts/archive/gate-verdicts-2026-10-01-03.md` | `ARCHIVED` | git mv from `receipts/gate-verdicts-2026-10-01-03.md` |
| `receipts/archive/gate-witness-courts-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-witness-courts-2026-10-04.md` |
| `receipts/archive/gate-workflow-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/gate-workflow-2026-10-04.md` |
| `receipts/archive/generation-determinism-2026-10-01/README.md` | `ARCHIVED` | git mv from `receipts/generation-determinism-2026-10-01/README.md` |
| `receipts/archive/ggen-ecosystem-observation-2026-10-01.md` | `ARCHIVED` | git mv from `receipts/ggen-ecosystem-observation-2026-10-01.md` |
| `receipts/archive/ggen-verify-final-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/ggen-verify-final-2026-10-04.md` |
| `receipts/archive/ggen-verify-post-restore-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/ggen-verify-post-restore-2026-10-04.md` |
| `receipts/archive/hex-pin-26.10.2.md` | `ARCHIVED` | git mv from `receipts/hex-pin-26.10.2.md` |
| `receipts/archive/lane-a-vsm-resources.md` | `ARCHIVED` | git mv from `receipts/lane-a-vsm-resources.md` |
| `receipts/archive/lane-b-vsm-ontology.md` | `ARCHIVED` | git mv from `receipts/lane-b-vsm-ontology.md` |
| `receipts/archive/lanes/ar1-ar9-adversarial.md` | `ARCHIVED` | git mv from `receipts/lanes/ar1-ar9-adversarial.md` |
| `receipts/archive/lanes/f1-package-gate.md` | `ARCHIVED` | git mv from `receipts/lanes/f1-package-gate.md` |
| `receipts/archive/lanes/f13-f15-pass-wave.md` | `ARCHIVED` | git mv from `receipts/lanes/f13-f15-pass-wave.md` |
| `receipts/archive/lanes/f16-f17-rootcause-pass.md` | `ARCHIVED` | git mv from `receipts/lanes/f16-f17-rootcause-pass.md` |
| `receipts/archive/lanes/f2-full-suite.md` | `ARCHIVED` | git mv from `receipts/lanes/f2-full-suite.md` |
| `receipts/archive/lanes/f3-compiler-seam.md` | `ARCHIVED` | git mv from `receipts/lanes/f3-compiler-seam.md` |
| `receipts/archive/lanes/f4-t11-handoff.md` | `ARCHIVED` | git mv from `receipts/lanes/f4-t11-handoff.md` |
| `receipts/archive/lanes/f5-checkpoint-bench.md` | `ARCHIVED` | git mv from `receipts/lanes/f5-checkpoint-bench.md` |
| `receipts/archive/lanes/f6-ring-bench.md` | `ARCHIVED` | git mv from `receipts/lanes/f6-ring-bench.md` |
| `receipts/archive/lanes/f7-f12-stopped-handoffs.md` | `ARCHIVED` | git mv from `receipts/lanes/f7-f12-stopped-handoffs.md` |
| `receipts/archive/lanes/s2-s4-support.md` | `ARCHIVED` | git mv from `receipts/lanes/s2-s4-support.md` |
| `receipts/archive/lanes/t21-dispatch-regression.md` | `ARCHIVED` | git mv from `receipts/lanes/t21-dispatch-regression.md` |
| `receipts/archive/lanes/w1-w6-killed-lanes.md` | `ARCHIVED` | git mv from `receipts/lanes/w1-w6-killed-lanes.md` |
| `receipts/archive/lanes/z1-take_signal.md` | `ARCHIVED` | git mv from `receipts/lanes/z1-take_signal.md` |
| `receipts/archive/lanes/z1-z6-wave.md` | `ARCHIVED` | git mv from `receipts/lanes/z1-z6-wave.md` |
| `receipts/archive/lanes/z13-z19-wave.md` | `ARCHIVED` | git mv from `receipts/lanes/z13-z19-wave.md` |
| `receipts/archive/lanes/z6-wal-bench.md` | `ARCHIVED` | git mv from `receipts/lanes/z6-wal-bench.md` |
| `receipts/archive/lanes/z7-z12-wave.md` | `ARCHIVED` | git mv from `receipts/lanes/z7-z12-wave.md` |
| `receipts/archive/marketplace-usage-evaluation.md` | `ARCHIVED` | git mv from `receipts/marketplace-usage-evaluation.md` |
| `receipts/archive/mirror-sim-b7da529500d8da792bd6971ba78da1652da02f36.md` | `ARCHIVED` | git mv from `receipts/mirror-sim-b7da529500d8da792bd6971ba78da1652da02f36.md` |
| `receipts/archive/ontology-delta.md` | `ARCHIVED` | git mv from `receipts/ontology-delta.md` |
| `receipts/archive/p1.md` | `ARCHIVED` | git mv from `receipts/p1.md` |
| `receipts/archive/protocol-court-count-drift-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/protocol-court-count-drift-2026-10-04.md` |
| `receipts/archive/provenance-hash-reconciliation-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/provenance-hash-reconciliation-2026-10-04.md` |
| `receipts/archive/publish-checklist-26.10.2.md` | `ARCHIVED` | git mv from `receipts/publish-checklist-26.10.2.md` |
| `receipts/archive/publish-dry-run-26.10.1.md` | `ARCHIVED` | git mv from `receipts/publish-dry-run-26.10.1.md` |
| `receipts/archive/publish-matrix-2026-10-01.md` | `ARCHIVED` | git mv from `receipts/publish-matrix-2026-10-01.md` |
| `receipts/archive/publish-readiness-audit-2026-10-01.md` | `ARCHIVED` | git mv from `receipts/publish-readiness-audit-2026-10-01.md` |
| `receipts/archive/r1.md` | `ARCHIVED` | git mv from `receipts/r1.md` |
| `receipts/archive/r6.md` | `ARCHIVED` | git mv from `receipts/r6.md` |
| `receipts/archive/ra2-capability-probe-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/ra2-capability-probe-2026-10-04.md` |
| `receipts/archive/ra3-ontology-probe-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/ra3-ontology-probe-2026-10-04.md` |
| `receipts/archive/release-verify-26.10.1-postmerge.md` | `ARCHIVED` | git mv from `receipts/release-verify-26.10.1-postmerge.md` |
| `receipts/archive/sa2a-unsupported-applied-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/sa2a-unsupported-applied-2026-10-04.md` |
| `receipts/archive/scratch-disposition-2026-10-03.md` | `ARCHIVED` | git mv from `receipts/scratch-disposition-2026-10-03.md` |
| `receipts/archive/tokyo-burn-in-2026-10-03.md` | `ARCHIVED` | git mv from `receipts/tokyo-burn-in-2026-10-03.md` |
| `receipts/archive/tool-versions-v26104-readiness-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/tool-versions-v26104-readiness-2026-10-04.md` |
| `receipts/archive/toolchain-unify-rollout-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/toolchain-unify-rollout-2026-10-04.md` |
| `receipts/archive/upstream-push-readiness-2026-10-04.md` | `ARCHIVED` | git mv from `receipts/upstream-push-readiness-2026-10-04.md` |
| `receipts/archive/v26.11.7-release-prep-2026-11-07.md` | `ARCHIVED` | git mv from `receipts/v26.11.7-release-prep-2026-11-07.md` |
| `receipts/archive/v26117-defect-register-2026-11-07.md` | `ARCHIVED` | git mv from `receipts/v26117-defect-register-2026-11-07.md` |
| `receipts/archive/v26117-hex-preflight-2026-11-07.md` | `ARCHIVED` | git mv from `receipts/v26117-hex-preflight-2026-11-07.md` |
| `receipts/archive/v26117-session-receipt-2026-11-07.md` | `ARCHIVED` | git mv from `receipts/v26117-session-receipt-2026-11-07.md` |
| `receipts/archive/v7-package-boundary-2026-11-07.md` | `ARCHIVED` | git mv from `receipts/v7-package-boundary-2026-11-07.md` |
| `receipts/archive/w2-01.md` | `ARCHIVED` | git mv from `receipts/w2-01.md` |
| `receipts/archive/w2-02.md` | `ARCHIVED` | git mv from `receipts/w2-02.md` |
| `receipts/archive/wave-a-gates.md` | `ARCHIVED` | git mv from `receipts/wave-a-gates.md` |
| `receipts/archive/wave-a-ontology.md` | `ARCHIVED` | git mv from `receipts/wave-a-ontology.md` |
| `receipts/archive/wave-a-vsm.md` | `ARCHIVED` | git mv from `receipts/wave-a-vsm.md` |
| `receipts/archive/wave2-integration-receipt-2026-10-03.md` | `ARCHIVED` | git mv from `receipts/wave2-integration-receipt-2026-10-03.md` |
| `receipts/archive/z7.md` | `ARCHIVED` | git mv from `receipts/z7.md` |
| `receipts/e2-falsifier-runs-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `lib/HANDWRITTEN.md`) |
| `receipts/e2b-reactor-projection-falsifier-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `lib/HANDWRITTEN.md`) |
| `receipts/e3-falsifier-batch-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `lib/HANDWRITTEN.md`) |
| `receipts/integration-ledger-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `test/courts/fixtures/law_export_baseline.txt`) |
| `receipts/r4-falsifier-runs-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `lib/HANDWRITTEN.md`) |
| `receipts/r4b-state-transition-falsifier-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `lib/HANDWRITTEN.md`) |
| `receipts/ra1-reclassifications-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `lib/HANDWRITTEN.md`) |
| `receipts/ra3a-chain-falsifier-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `lib/HANDWRITTEN.md`) |
| `receipts/ra3b-sa2a-falsifier-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `lib/HANDWRITTEN.md`) |
| `receipts/ra4-no-reopen-2026-10-04.md` | `ARCHIVED` | historical receipt retained in-place (referenced by `lib/HANDWRITTEN.md`) |
| `scripts/airbus_oracle_README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `specs/rfc/CHRONON-FIBO-RFC-0001.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `test/durable/mutations/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `test/support/marketplace_sim/web/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `vendor/README.md` | `UPDATED` | updated/audited for v26.12.18 currency |
| `vendor/reactor_process/CHANGELOG.md` | `UPDATED` | audited in-place; preserved verbatim (upstream vendored `reactor_process 0.5.0`, MIT) |
| `vendor/reactor_process/README.md` | `UPDATED` | audited in-place; preserved verbatim (upstream vendored `reactor_process 0.5.0`, MIT) |
| `vendor/reactor_process/documentation/dsls/DSL-Reactor.Process.md` | `UPDATED` | audited in-place; preserved verbatim (upstream vendored `reactor_process 0.5.0`, MIT) |
| `vendor/reactor_process/usage-rules.md` | `UPDATED` | audited in-place; preserved verbatim (upstream vendored `reactor_process 0.5.0`, MIT) |

<!-- v26.12.18 audit: 2026-12-18 -->
