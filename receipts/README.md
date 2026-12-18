# receipts/

Release and wave receipts.

## Live `v26.12.18` Seal Receipts (`.toml`)

- `release_v26_12_18_phase0.toml`
- `wave_v26_12_18_A_seal.toml`
- `wave_v26_12_18_B_seal.toml`
- `wave_v26_12_18_C_seal.toml`
- `wave_v26_12_18_D_seal.toml`
- Earlier wave seals: `wave_W0_seal.toml`, `wave_W1_seal.toml`, `wave_W2_seal.toml`, `wave_W3_seal.toml`, `wave_W4_seal.toml`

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
