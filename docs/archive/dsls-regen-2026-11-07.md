# DSL Docs Regeneration Receipt — Lane Z16 — 2026-11-07

Standing: PASS

Lane: Z16 (DOCS, generated refs)
Repo: /Users/sac/ash_pplan
Owned files: documentation/dsls/* (regenerated), this receipt.

## Result

Drift found and closed. Z2's `compensation` field on the
`AshPPlan.Workflow` task entity landed during the wave; the generated
cheat-sheet was stale by exactly one table row.

Diff (DSL-AshPPlan.Workflow.md, +1 line):

```
> | [compensation](#workflow-task-compensation){: #workflow-task-compensation } | any |  | Optional compensation term (e.g. {Mod, :fun, []} MFA). |
```

`DSL-AshPPlan.Dsl.PPlan.md`: byte-identical before/after (no drift).

## Commands / exits

- `MIX_BUILD_ROOT=_build-laneZ16 mix ash_pplan.dsl_docs --check` — exit 1,
  "documentation/dsls/DSL-AshPPlan.Workflow.md is stale" (after shared-tree
  compile stabilized; see compile-freeze note below)
- `MIX_BUILD_ROOT=_build-laneZ16 mix ash_pplan.dsl_docs` — exit 0, both files
  regenerated
- re-run `--check` — exit 0, idempotent (clean)

## Scope verification (generator scope unchanged post-wave)

`grep -ci "powl\|telemetry"` on both generated files: 0 matches in each.
No powl/telemetry namespace references leak into DSL docs; generator scope
unchanged.

## Compile-freeze disclosure

First three check attempts hit shared-tree compile aborts from OTHER lanes'
mid-flight edits, resolved by their owners while I waited (bounded retry,
6×45s):

1. `health_gate.ex` — `emit_refused/2` undefined; owning lane landed the
   defp (lines 104-119) mid-session. No edit by this lane.
2. `steps/await.ex` — `take/4` undefined; resolved by owning lane. No edit
   by this lane.
3. `store/wal.ex` — `defp flush/1 already defined as def`; resolved by
   owning lane. No edit by this lane.

This lane edited only its owned files. The build root `_build-laneZ16/`
remains on disk — deletion was attempted but denied by the session
permission system; coordinator should remove it at integration (lane lease
law).

## Artifacts

- /Users/sac/ash_pplan/documentation/dsls/DSL-AshPPlan.Workflow.md (regenerated, +1 compensation row)
- /Users/sac/ash_pplan/documentation/dsls/DSL-AshPPlan.Dsl.PPlan.md (regenerated, byte-identical)
- /Users/sac/ash_pplan/documentation/dsls-regen-2026-11-07.md (this receipt)
