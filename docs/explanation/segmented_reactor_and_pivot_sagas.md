# Explanation: Segmented Reactors, Single-Pivot Sagas, and Article 14 Oversight

Holding an in-memory undo stack across multi-day temporal waits or human approvals leaks state during crashes.

Segmented execution persists each forward `CONSTRUCT8` delta, serialized compensator inputs, and detached `FORWARD` receipt before entering a silent `:tau` wait.

Every saga chain allows at most one irreversible `PIVOT` step paired with a Contrary-to-Duty escalation route (`0xE891`). Steps after the pivot must remain idempotently `RETRIABLE`.

EU AI Act Article 14 biological oversight protects human reviewers without behavioral profiling (`0xE884`). During sleep, meal, or cognitive-cap windows, the gate returns `PARTIAL` and never coerces upward commits (`0xE892`).

<!-- v26.12.18 audit: 2026-12-18 -->
