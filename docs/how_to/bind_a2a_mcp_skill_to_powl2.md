# How-To: Bind an A2A and MCP Skill to a POWL 2.0 Frontier Step

This guide binds an exposed mutating skill to a verified POWL 2.0 step under `PPLAN-SAGA-RFC-0001`.

## Procedure

1. Declare the `saga_membrane` section with `enforce_powl2_binding? true` on the target resource.
2. Add `powl2_step :step_name` to every exposed mutating or timed `skill` declaration.
3. Keep `legacy_compat? false` and `wire_profile :v27_clean_room` so legacy shims fail compilation (`0xE864`, `0xE898`).
4. Compile the resource and verify that unbound mutating skills fail with `0xE898`.
5. Supply a fresh 86-character `ni:///sha-512;` idempotency key on every external call (`0xE896`).

<!-- v26.12.18 audit: 2026-12-18 -->
