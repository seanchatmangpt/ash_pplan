# Explanation: Why `ash_pplan` Bridges `planlaw` via a Pure WASM Wafer

This page explains the design rationale behind the `ash_pplan v26.12.18 x planlaw v26.12.18`
integration: why `planlaw_wasm.wasm` is hosted as a zero-import `wasm32-unknown-unknown`
wafer behind a dual-profile adapter, why `:tau`, `known_compensators`, and
`VerifyPowl2ActionBinding` live in Ring 1, and why heuristic guidance and
Phase-0 receipts remain strictly quarantined.

For hands-on lessons, see the [Planlaw integration tutorial](../tutorials/planlaw_integration.md).
For recipes, see the [Planlaw integration how-to guide](../how-to/planlaw_integration.md).
For exact specs and tables, see the [Planlaw integration reference](../reference/planlaw_integration.md).

## Why a zero-import `wasm32-unknown-unknown` wafer instead of WASI or a NIF

Stage 1 forensic discovery (`GAP-APPL-02`, `GAP-APPL-05`) identified two failure modes
in earlier integrations:

1. **WASI host leakage**: `wasm32-wasip1` artifacts import WASI syscalls (`clock_time_get`,
   `random_get`, `fd_write`), giving the kernel implicit access to ambient wall-clock
   time and OS entropy.
2. **Hard-linked NIF coupling**: compiling a Rustler NIF into `ash_pplan` breaks
   `FMAM_POPCORN=1` pure-Elixir browser/wafer builds that forbid native `.so`/`.dylib`
   artifacts.

By copying the `no_std` zero-alloc `wasm32-unknown-unknown` build into
[`priv/wasm/planlaw_wasm.wasm`](../../../priv/wasm/planlaw_wasm.wasm) (`179,864` B
`<= 524,288` B, `169 <= 192` initial pages, `36 <= 64` `unreachable` traps, `0`
Section-2 imports, `0` float/SIMD opcodes, `11` deterministic exports) and pinning
its FIPS 180-4 SHA-512 `ni:///sha-512;` digest inside
[`priv/manifests/planlaw_integration.toml`](../../../priv/manifests/planlaw_integration.toml),
`ash_pplan` ensures that:

- Time and randomness enter **only** via explicit `planlaw_set_tick` and
  `planlaw_set_seed` ABI calls (`0xE895` otherwise).
- Any 1-byte tamper in the WASM wafer or TOML manifest is refused fail-closed with
  `0xE811` before a single instruction executes (`RW-APPL-01`).
- Unported slice opcodes (`0x0306`, `0x0317`) and `planlaw_seal` fail closed with
  `0xE50E` rather than allocating on a hidden heap (`RW-APPL-19`).
- `AshPPlan.Planlaw.Supervisor` precompiles **one** shared `Wasmex.Module` at boot
  and disables hot-path worker recycling (`hot_path_worker_recycle = false`),
  eliminating the `v26.12.17` `58.22 ms` Pass-2 `p99.9` spike while keeping
  `delta_pages == 0` (`0xE90D` guard) across `100,000` continuous calls.
  [`lib/ash_pplan/planlaw/adapter/wasmex.ex`](../../../lib/ash_pplan/planlaw/adapter/wasmex.ex)
  is excluded from `FMAM_POPCORN=1` builds via [`mix.exs`](../../../mix.exs).

## Why dual-profile BEAM + Popcorn without `Popcorn.JS.run/3`

Under `FMAM_POPCORN=1`, [`AshPPlan.Planlaw.Engine`](../../../lib/ash_pplan/planlaw/engine.ex)
routes calls to [`AshPPlan.Planlaw.Adapter.Popcorn`](../../../lib/ash_pplan/planlaw/adapter/popcorn.ex),
which communicates over structured `Popcorn.Proxy` tuples carrying `planlaw-slice-v1`
and `PLAWAOD1` binaries. Calling `Popcorn.JS.run/3` or `:js_eval` escapes the typed
binary ABI and is unconditionally refused with `0xE864` (`RW-APPL-04`). Both profiles
share the pure-Elixir [`AshPPlan.Planlaw.Codec`](../../../lib/ash_pplan/planlaw/codec.ex)
and [`AshPPlan.Planlaw.Manifest`](../../../lib/ash_pplan/planlaw/manifest.ex),
eliminating `:erlang.md5` and internal JSON serialization (`GAP-APPL-03`).

## Why `:tau`, `known_compensators`, and `VerifyPowl2ActionBinding` live in Ring 1

Stage 1 (`GAP-APPL-06`, `GAP-APPL-07`, `GAP-APPL-08`) uncovered three structural gaps
between `ash_pplan`'s POWL 2.0 model and `fmam`'s absorbed modules:

1. **Silent `:tau` boundaries**: `%AshPPlan.POWL.Node{operator: :tau}` represents a
   temporal wait or `INPUT_REQUIRED` boundary, not a side-effecting step. Without
   explicit `:tau` clauses in [`Verifier`](../../../lib/ash_pplan/powl/verifier.ex),
   [`Project`](../../../lib/ash_pplan/powl/project.ex), and
   [`Reachability`](../../../lib/ash_pplan/powl/reachability.ex), and without
   preserving parent `silent_steps` across child reactors in
   [`VerifySagaCompleteness`](../../../lib/ash_pplan/powl/verifiers/verify_saga_completeness.ex),
   valid segmented sagas crashed or triggered false compensation warnings.
2. **Compile-time `:tau` segmentation (`SegmentTauReactor`), pre-`:tau` `FORWARD` receipts (`0xE897`), and single-pivot discipline (`0xE891`)**:
   [`AshPPlan.POWL.Transformers.SegmentTauReactor`](../../../lib/ash_pplan/powl/transformers/segment_tau_reactor.ex)
   splits any `Ash.Reactor` / `Reactor` containing `:tau` or `INPUT_REQUIRED` steps
   at compile time into discrete segments (`:seg_0`, `:seg_1`, ...), injects
   `ForwardReceiptStep` prior to each boundary, and wires pure-data MFA
   compensators into [`AshPPlan.Reactor.Durable.Unwind`](../../../lib/ash_pplan/reactor/durable/unwind.ex).
   If a workflow crosses a `:tau` pause and later faults, `Unwind` proves each
   prior segment holds an append-only `FORWARD` `ni:///sha-512;` receipt before
   invoking `known_compensators` in reverse-causal order with zero duplicate commits
   (`RW-APPL-07`, `RW-APPL-08`, `RW-APPL-20`, `RW-APPL-21`).
3. **Frontier-only external agents & `G_VAULT` isolation (`0xE898`, `0xE549`)**:
   External A2A/MCP steps may only sit at explicit `:frontier` boundaries and must
   never leak `G_VAULT` secrets into outbound bindings (`RW-APPL-09`), enforced at
   both compile time and runtime by
   [`VerifyPowl2ActionBinding`](../../../lib/ash_pplan/powl/verifiers/verify_powl2_action_binding.ex).

## Why planners enforce strict fences (`0xE50A`, `0xE908`, `0xE90C`, `0x031C`)

Planning is strictly bounded under the `SELECT / CONSTRUCT / DO` fence:

- **Zero silent downgrade (`0xE50A`)**: [`AshPPlan.POWL.Planner.Reactive`](../../../lib/ash_pplan/powl/planner/reactive.ex)
  separates `Strong` (`0x031E`) from `StrongCyclic` (`0x031F`). A caller asking for
  an acyclic `Strong` guarantee cannot silently receive a cyclic policy (`RW-APPL-10`),
  and cyclic policies must supply positive escort weights (`0xE909`) and bounded
  horizons (`<= 400` years, `0xE90C`, `RW-APPL-11`).
- **Heuristic quarantine (`0xE908`)**: [`AshPPlan.POWL.Planner.Guidance`](../../../lib/ash_pplan/powl/planner/guidance.ex)
  (`0x0320` incremental LM-cut) always returns `authority: :select, proof?: false`.
  Any attempt to promote guidance to a proof or `:do` authority fails closed with
  `0xE908` (`RW-APPL-12`).
- **Zero-touch causal-cone replanning (`0x031C`)**: [`AshPPlan.Reactor.Replan`](../../../lib/ash_pplan/reactor/replan.ex)
  delegates `0x0319..=0x031D` exploit-seal operations, verifies that nodes outside
  `affected_mask` remain untouched, and chains sealed `SHA-512-CHAIN-PHASE0` receipts
  using injected [`Clock`](../../../lib/ash_pplan/reactor/durable/clock.ex) timestamps.

## Why repo-wide guillotines (`0xE820`, `0xE895`, `0xE880`) enforce zero drift

In `v26.12.18`, hygiene enforcement moved from per-file discipline to repo-wide
executable guillotines:

- [`scripts/audit_crypto_hygiene.sh`](../../../scripts/audit_crypto_hygiene.sh) (`0xE820`):
  forbids active banned crypto (`SHA-256`, `BLAKE3`, `MD5`, `ML-DSA-65`,
  `ML-KEM-768`, `RSA`, `ECDSA-P256`) across `lib/`, `priv/`, `ontology.ttl`, and
  `IMPLEMENTATION_EXECUTION_ORDER.toml` (`RW-APPL-16`, `RW-APPL-18`). CNSA 2.0 FAQ
  v2.2 profile `0x0014` permits `SHA-384` alongside `SHA-512` (house default `SHA-512`).
- [`scripts/audit_ambient_clock.sh`](../../../scripts/audit_ambient_clock.sh) (`0xE895`):
  routes every `DateTime.utc_now`, `NaiveDateTime.utc_now`, `System.system_time`,
  `System.os_time`, and `:os.timestamp` call in `lib/` through
  [`Clock`](../../../lib/ash_pplan/reactor/durable/clock.ex) (`RW-APPL-14`, `RW-APPL-24`).
- [`scripts/audit_blank_nodes.sh`](../../../scripts/audit_blank_nodes.sh) (`0xE880`):
  runs `rapper -i turtle -o ntriples` over every `.ttl` file in the repository,
  proving `0` anonymous blank nodes alongside `./bin/conform` (`RW-APPL-17`).

## Why `SHA-512-CHAIN-PHASE0` sets `ga_eligible = false` under `ALIVE_PHASE0`

Until `graphlaw` main CLI binary availability and cross-repo `HORIZON_2_QUARANTINED`
items (`GAP-APPL-01`, `GAP-APPL-05`, `GAP-APPL-08`, `GAP-APPL-12`, `GAP-APPL-13`)
are resolved, `v26.12.18` achieves `ALIVE_PHASE0` standing inside `~/ash_pplan`
while keeping `receipt_phase = "SHA-512-CHAIN-PHASE0"` and `ga_eligible = false`,
preserving strict `Standing` discipline versus premature GA `ALIVE`.

<!-- v26.12.18 audit: 2026-12-18 -->
