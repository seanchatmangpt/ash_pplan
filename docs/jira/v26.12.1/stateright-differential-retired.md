# stateright-differential-retired

Standing: BLOCKED

## Subject

Durable stateright differential: the stateright model must agree with the tla-rs
verdicts for the durable TLA pack.

## Blocker

- `stateright@0.18` depends on `actix-http 0.2.11`.
- `actix-http 0.2.11` does not compile on current rustc: `time` crate API mismatch,
  E0308/E0277 in actix-http `cookie/mod.rs`.
- Verified 2026-10-13 (per comments in `test/durable/native_tla_court_test.exs`).

## Current state

- The generated model `priv/tla/durable/stateright/model.rs` exists and is
  dependency-free.
- Template: `priv/ggen/ash-pplan-durable-tla-pack/templates/stateright_model.rs.eex`.
- The court test (`@tag :stateright_pending`) is skipped with the reason above and
  its body is `flunk("stateright differential check pending")`. It is recorded
  pending, not faked green.

## Close condition

A buildable stateright version is pinned. Then re-add the differential as a real
court: unskip the test and assert verdict agreement with tla-rs.

## See Also

- `test/durable/native_tla_court_test.exs`
