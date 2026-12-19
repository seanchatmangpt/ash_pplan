# DIRTY_TREE_DISPOSITION

Standing: `PARTIAL_ALIVE` (v26.12.18 working-tree reconciliation, pending exact-head CI; `ga_eligible = false`)

Subject: Reconciliation of the `v26.12.18` trunk `main` working tree (prior `HEAD 521faf3e8789bee174597bc1af4f1393667a019b`).
All `227` working-tree entries (original `146 M` + `28 ??` plus `mix format` and closeout metadata updates) were audited prior to commit:

## Reconciled working-tree groups

| group | state | disposition | verification |
|---|---|---|---|
| Planlaw Stage 2 (`W0`–`W4`, `v26.12.18`) | `M` / `??` | **Verified green on trunk `main`** (`priv/wasm/planlaw_wasm.wasm` 179,864 B, `receipts/wave_W0..W4_seal.toml` re-sealed for `v26.12.18`, `lib/ash_pplan/planlaw/*`, `test/courts/planlaw_integration_court_test.exs`) | `validate_stage2_rubric.py` (`7/7 PASS`), `verify_diataxis_coverage.py` (`STATUS=PASS`), `mix test test/courts/planlaw_integration_court_test.exs` (23/23 passed, `0x0316` 2-pass `delta_pages=0`, `total_recycles=0`) |
| `:tau` AST segmentation & Wave C | `M` / `??` | Retained on trunk `main`; `lib/ash_pplan/powl/transformers/segment_tau_reactor.ex`, `test/powl/segment_tau_reactor_test.exs`, `test/courts/airbus_fond_differential_test.exs`, `test/test_helper.exs` | `mix test` Wave C courts (`0` failed, `0` invalid) |
| Guillotine closures (`0xE880`, `0xE895`, `0xE820`) | `M` / `??` | Retained on trunk `main`; repo-wide blank-node, ambient-clock, and banned-crypto migrations across `lib/`, `priv/`, and `test/` | `./scripts/audit_blank_nodes.sh`, `./scripts/audit_ambient_clock.sh`, `./scripts/audit_crypto_hygiene.sh` (all exit `0`) |
| Formatting & release closeout | `M` | Retained on trunk `main`; `mix format`, `mix.exs` (`26.12.18`), `CHANGELOG.md`, `README.md`, `lib/mix/tasks/ash_pplan.gen.workflow.ex:219` (`TODO` removed) | `mix format --check-formatted`, `mix compile --warnings-as-errors`, `FMAM_POPCORN=1 mix compile --warnings-as-errors` |
| Pre-existing `lease_test.exs` & `justfile` | `M` / `??` | Reconciled & retained on trunk `main`; matches `lib/ash_pplan/cron/lease.ex` per-instance ETS isolation and fleet Justfile law | `mix test test/ash_pplan/cron/lease_test.exs`, `just --list` |
| `erl_crash.dump` | untracked | Deleted from repo root; already ignored by `.gitignore:12` (`/erl_crash.dump`) | absent on disk |

## Historical v26.12.11 note (archived context)

The 2026-12-11 Oban removal (`AshPPlan.Oban` -> `AshPPlan.Scheduler`) and `ontology/fond_policy.ttl` prefix rebinding (`https://w3id.org/ash-pplan/fond#`) already landed cleanly on `main`. No unapproved deletions remain in the working tree.

<!-- v26.12.18 audit: 2026-12-18 — updated Planlaw Stage 2 row to reflect verified green swarm state. -->
