# Explanation: Logic Geometry Calculus and Lossless Chronon Bitmasks

Lossy 16-byte schedule bitmasks discard explicit day-of-month combinators, DST policies, and second-level Continuous UTC guards.

`CHRONON-FIBO-RFC-0001` mandates aligned 24-byte `CronMask5` and 32-byte `CronMask6` records (`0xE887`). Two `CronMask6` records fit cleanly inside one 64-byte L1 cache line.

Civil calendar conversion uses integer Neri-Schneider Euclidean Affine Functions with zero floating-point instructions and zero heap allocations.

After `2027-05-20T00:00:00Z`, Continuous UTC retires single leap seconds. Any `:60` schedule prediction on or after that instant fails closed with `0xE88B`.

<!-- v26.12.18 audit: 2026-12-18 -->
