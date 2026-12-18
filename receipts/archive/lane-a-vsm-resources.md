# Lane A: VSM resources

Standing: UNVERIFIED

## Files
- lib/ash_pplan/vsm.ex
- lib/ash_pplan/vsm/{viable_system,variety_channel,resource_bargain,sporadic_audit,algedonic_interrupt}.ex
- lib/ash_pplan/vsm/reactors/homeostatic_cycle.ex
- lib/ash_pplan/vsm/HANDWRITTEN.md
- test/vsm/homeostatic_cycle_test.exs

## Commands and exits
None run. This lane had no shell tool (Read/Write/Edit/Glob/Grep only), so `df -h ~`,
`mix compile --warnings-as-errors`, and `mix test test/vsm` were not executed.

## UNVERIFIED
- Compile and warnings-as-errors (the `Ash.update(..., action:)` and `require_atomic? false`
  forms, `uuid_v7_primary_key`, and `default_initial_state` DSL names are unchecked).
- Test pass/fail, including the failing-S1 -> AlgedonicInterrupt test.
- Reactor compensate semantics (assumes `:ok` return ends the step without retry).
- The `state` attribute comes from AshStateMachine, not declared by hand.
- Spec's "authority ceiling" is a `authority_ceiling/0` function per resource, not a DSL.

NEEDS ash.codegen: no (ETS only, no migrations).

## Coordinator gate run (2026-12-03)

Standing: PARTIAL — gates green; no git SHA (ash_pplan is not a git repo), so the receipt cannot bind to HEAD.

- `mix deps.get` — exit 0 (deps were absent; fetched).
- `mix compile --warnings-as-errors` — COMPILE_EXIT=0 (log /tmp/ashp_compile.log).
- `mix test test/vsm` — TEST_EXIT=0, 4 tests, 0 failures (log /tmp/ashp_vsm_test.log).
- Change made after Lane A: `ViableSystem.authority_ceiling/0` now `:do` per L0; test updated to match.
- `uuid_v7_primary_key` compiled and ran; Lane 02's UNVERIFIED item is resolved by execution.
