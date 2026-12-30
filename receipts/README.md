# receipts/

Release and wave receipts.

## Live `v26.12.29+` Receipts (`[receipt_meta]` Schema vs `0xE811` Allowlist)

Compared against the 3-file frozen `v26.12.18` `[projection_seal]` allowlist below,
live `v26.12.29+` verification receipts emitted by `bin/hook-court` (such as
`receipts/knowledge_hook_court_phase0.toml`) carry `[receipt_meta]`,
`[execution_discipline]`, `[aporia_court_summary]`, and `[[receipt_meta.gates]]`
tables instead of `[projection_seal]`. As verified by the falsifiers
`scripts/hook_court_static.exs receipts`, `receipt_flip` (Red Witness), and
`verify_receipt`, any `[projection_seal]` table outside the 3-file allowlist
is refused fail-closed with `0xE811`.

## Frozen `v26.12.18` Historical Seal Receipts (`.toml`)

Only the exact three frozen `v26.12.18` historical receipts below are allowlisted
to retain `[projection_seal]` tables (pinned byte-for-byte by
`IMPLEMENTATION_EXECUTION_ORDER.toml` (`0444`) and Stage 2 historical pins):

- `release_v26_12_18_phase0.toml` (`[projection_seal]` allowlisted, frozen `v26.12.18`)
- `wave_v26_12_18_A_seal.toml` (`[projection_seal]` allowlisted, frozen `v26.12.18`)
- `wave_W0_seal.toml` (`[projection_seal]` allowlisted, frozen `v26.12.18`)

Other `v26.12.18` `.toml` seal receipts (without `[projection_seal]`):

- `wave_v26_12_18_B_seal.toml`
- `wave_v26_12_18_C_seal.toml`
- `wave_v26_12_18_D_seal.toml`
- Earlier wave seals: `wave_W1_seal.toml`, `wave_W2_seal.toml`, `wave_W3_seal.toml`, `wave_W4_seal.toml`

## Archived Historical Receipts (`archive/`)

119 unreferenced pre-`v26.12.18` markdown receipts were moved into `receipts/archive/` with their directory structure preserved (`engine-reports-2026-10-03/`, `generation-determinism-2026-10-01/`, `lanes/`, and top-level dated receipts).

Note: `scripts/mirror_sim/run_all.sh` and `AshPPlan.MirrorSim.Runner` still write new mirror-sim receipts to `receipts/mirror-sim-<sha>.md` at runtime.

## Kept Referenced Historical Receipts (`.md`)

These 10 pre-`v26.12.18` receipts remain at their original paths because they are referenced directly by `lib/HANDWRITTEN.md` or `test/courts/fixtures/law_export_baseline.txt`:

- `e2-falsifier-runs-2026-10-04.md` (`lib/HANDWRITTEN.md`)
- `e2b-reactor-projection-falsifier-2026-10-04.md` (`lib/HANDWRITTEN.md`)
- `e3-falsifier-batch-2026-10-04.md` (`lib/HANDWRITTEN.md`)
- `integration-ledger-2026-10-04.md` (`test/courts/fixtures/law_export_baseline.txt`)
- `r4-falsifier-runs-2026-10-04.md` (`lib/HANDWRITTEN.md`)
- `r4b-state-transition-falsifier-2026-10-04.md` (`lib/HANDWRITTEN.md`)
- `ra1-reclassifications-2026-10-04.md` (`lib/HANDWRITTEN.md`)
- `ra3a-chain-falsifier-2026-10-04.md` (`lib/HANDWRITTEN.md`)
- `ra3b-sa2a-falsifier-2026-10-04.md` (`lib/HANDWRITTEN.md`)
- `ra4-no-reopen-2026-10-04.md` (`lib/HANDWRITTEN.md`)
