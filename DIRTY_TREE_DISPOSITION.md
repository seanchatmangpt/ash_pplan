# DIRTY_TREE_DISPOSITION

Standing: UNVERIFIED

Subject: ash_pplan working tree, reported as 215 D, 223 M, 9 ??. Counts come from the lane
brief; per-file lists were not re-derived (no shell). Every tracked deletion below is
AWAITING D-3 approval. Nothing here authorizes deleting or committing them.

## Tracked deletions: 215, all AWAITING D-3 approval

| group | count | status |
|---|---|---|
| lib/ash_pplan/oban.ex | 1 | AWAITING D-3 approval |
| tests (Oban-bound and others) | 214 | AWAITING D-3 approval |

Justification coverage: ops/ERRC_DELETED_TESTS.txt lists 192 tests, so 22 of the 214 test
deletions have no recorded justification. The coordinator computes the 22 with
`git status --porcelain | grep '^ D test/' ` minus the paths in ops/ERRC_DELETED_TESTS.txt;
each of the 22 is UNJUSTIFIED and must be restored or justified before D-3 can cover it.

## Oban to Scheduler replacement

Intent: Oban worker integration (AshPPlan.Oban) replaced by the Scheduler. Evidence still to
confirm by the coordinator: a tracked Scheduler module and tests exist among the 9 untracked
files, and no remaining lib code references AshPPlan.Oban.

mix.lock drift (confirm intent, owner decision):

- drops ash_oban, oban, ecto_sql, postgrex, petal_components, phoenix_ecto: consistent with
  removing Oban, but ecto_sql/postgrex/phoenix_ecto/petal_components removal must be matched by
  mix.exs deps; verify no other module still requires them.
- gettext 1.1.0 to 1.0.2 is a downgrade with no Oban rationale: UNCONFIRMED. Treat as
  accidental until confirmed; regenerate the lock with `mix deps.update gettext` if unintended.

## AshPPlan.Oban consumers (searched)

- Inside ash_pplan: docs/jira/ECO-ASHRESOURCE-TEMPLATES.md, docs/architecture.md,
  docs/diataxis/reference/modules/ashpplan_oban.md, AGENTS.md,
  docs/jira/v26.11.10/evaluations/EVAL-01-ZACH-DANIEL.md,
  docs/archive/dfcm-ash-extension-closure.md (documentation only; stale after removal).
- ash_a2a, ash_surface: no references in .ex/.exs/.md (ash_a2a) or .ex/.exs (ash_surface).
- xaas/vendor/ash_pplan (a vendored copy, not a consumer of this tree): lib/ash_pplan.ex,
  lib/ash_pplan/oban.ex, lib/ash_pplan/control_plane.ex, test/oban_test.exs,
  test/mirror_sim/oban_test.exs, test/mirror_sim/ext11_test.exs, test/oban_actor_persister_test.exs,
  test/hardening/compiler_oban_hardening_test.exs, plus test support files. Removing
  AshPPlan.Oban upstream does not break xaas until the vendor copy is re-synced.
- A full-home search timed out; other repos remain UNVERIFIED.

## Ontology prefix

ontology/fond_policy.ttl line 7 rebound to https://w3id.org/ash-pplan/fond# (matches
fond_tla.ttl and fond_tla_shapes.ttl). Old-IRI string uses
(https://seanchatmangpt.github.io/ash_pplan/fond#), reported not edited:
docs/diataxis/reference/ontology-and-shapes.md lines 210 and 365. No hits in lib, test.

## Per-file ledger

BLOCKED: awaiting `git status --porcelain` output from the coordinator.
