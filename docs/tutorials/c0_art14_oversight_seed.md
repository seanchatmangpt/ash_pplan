# Tutorial: Run the GALL C0 Article 14 Biological Oversight Seed

This tutorial runs the `GALL.ttl` checkpoint `C0` vertical slice offline in under five seconds.

## Prerequisites

1. Verify that the offline timezone bundle exists under `priv/tzif/`.
2. Verify that `CHRONON_SAGA_BUNDLE.ttl` passes closed-world SHACL validation.

## Procedure

1. Run the `GW-GALL-C0` positive admission check with a rested overseer outside sleep windows.
2. Confirm that the Kappa Gate returns `ADMIT` with mask `0x7F` and an 86-character `ni:///sha-512;` receipt.
3. Run the `RW-GALL-C0` negative control with an overseer inside a declared circadian sleep interval.
4. Confirm that the gate returns `PARTIAL` and refuses forced coercion with `0xE892`.
5. Confirm that all seven `GALL.ttl` legs seal before checkpoint `C1` starts (`0xE871`, `0xE872`).

<!-- v26.12.18 audit: 2026-12-18 -->
