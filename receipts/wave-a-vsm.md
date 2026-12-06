# wave-a-vsm

Standing: UNVERIFIED

## Changes
- `lib/ash_pplan/vsm/algedonic_interrupt.ex`: `crcb_receipt_hex` now `allow_nil? false`;
  `:admit` validates it against `@hex64` unconditionally (was gated on `present`).
- `test/vsm/dark_cockpit_test.exs`: helper supplies a valid 64-hex `crcb_receipt_hex`; new test
  refuses omitted, malformed, and nil values.

## Not changed
- `homeostatic_cycle.ex:87` `apply(m, f, a)`: left as is. `s1_mfa` is a reactor step input
  consumed with an `{:invalid_s1_mfa, _}` refusal path; replacing it with a captured fun
  changes the input contract for every caller and the Reactor definition, so it is not
  behavior-preserving within the owned files.

## UNVERIFIED
- No compile or test run. Other tests or callers creating AlgedonicInterrupt outside the owned
  files were not searched and may need a `crcb_receipt_hex`.

NEEDS ash.codegen (attribute allow_nil? changed; ETS data layer, so likely no migration).
