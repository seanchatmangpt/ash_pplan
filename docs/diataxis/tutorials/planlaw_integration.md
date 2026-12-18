# Tutorial: Integrate `ash_pplan` with the `planlaw` Ring-0 WASM Wafer

This learning-oriented tutorial walks you step by step through verifying the
sealed `planlaw_wasm.wasm` wafer, starting the supervised `Wasmex` worker pool,
invoking deterministic Ring-0 opcodes through `AshPPlan.Planlaw.Engine`, and
executing a `:tau`-segmented POWL 2.0 workflow with virtual-clock unwind and a
`SHA-512-CHAIN-PHASE0` seal.

For task-oriented recipes, see the [Planlaw integration how-to guide](../how-to/planlaw_integration.md).
For opcode and Red Witness tables, see the [Planlaw integration reference](../reference/planlaw_integration.md).
For the architectural rationale, see the [Planlaw integration explanation](../explanation/planlaw_integration.md).

## Before you start

- `ash_pplan` compiled in native BEAM mode (`mix compile --warnings-as-errors`).
- Sealed Stage 2 artifacts present on disk:
  - [`priv/wasm/planlaw_wasm.wasm`](../../../priv/wasm/planlaw_wasm.wasm) (`179,864` bytes zero-alloc wafer, `169 <= 192` initial pages, `36 <= 64` `unreachable` traps, `0` host imports, `11` exports)
  - [`priv/ontology/planlaw_bridge.ttl`](../../../priv/ontology/planlaw_bridge.ttl) (`urn:oid:1.3.6.1.4.1.0.20.20261218.20`, `0` blank nodes)
  - [`priv/manifests/planlaw_integration.toml`](../../../priv/manifests/planlaw_integration.toml) (mode `0444`, `receipt_phase = "SHA-512-CHAIN-PHASE0"`, `standing_target = "ALIVE_PHASE0"`, `ga_eligible = false`, `hot_path_worker_recycle = false`, `precompile_shared_wasm_module = true`)

## Step 1: Verify the sealed manifest and pure WASM wafer

Start `iex -S mix` and verify both the TOML manifest and the pinned `ni:///sha-512;`
digest of `priv/wasm/planlaw_wasm.wasm` before executing any solver:

```elixir
{:ok, verified} = AshPPlan.Planlaw.Manifest.verify()
verified.projection_seal["receipt_phase"]
#=> "SHA-512-CHAIN-PHASE0"

verified.wasm_meta.byte_size
#=> 179_864

verified.wasm_meta.import_count
#=> 0
```

If even one byte of `planlaw_wasm.wasm` or `planlaw_integration.toml` drifts,
`AshPPlan.Planlaw.Manifest.verify/1` fails closed with `0xE811` (`RW-APPL-01`).

## Step 2: Start the supervised `Wasmex` pool (zero hot-path recycle)

Start `AshPPlan.Planlaw.Supervisor`, which precompiles ONE shared `Wasmex.Module` at
boot and disables synchronous hot-path worker recycling (`hot_path_worker_recycle: false`
by default, eliminating the `v26.12.17` `58.22 ms` Pass-2 `p99.9` spike):

```elixir
{:ok, sup} =
  AshPPlan.Planlaw.Supervisor.start_link(
    name: :tutorial_planlaw_sup,
    pool_name: :tutorial_planlaw_pool,
    pool_size: 4
  )

AshPPlan.Planlaw.Engine.available?(pool: :tutorial_planlaw_pool)
#=> true

AshPPlan.Planlaw.Engine.abi_version(pool: :tutorial_planlaw_pool)
#=> {:ok, 1}

AshPPlan.Planlaw.Adapter.Wasmex.memory_pages(:tutorial_planlaw_pool)
#=> {:ok, 676}  # 4 workers * 169 initial pages (0 page growth across 100k soak)
```

## Step 3: Verify a `:tau`-segmented POWL 2.0 net (`0x0316`)

Build a POWL 2.0 tree containing a `:choice_graph` and a silent `:tau` branch,
project it to Reactor steps, and verify SESE containment through opcode `0x0316`:

```elixir
alias AshPPlan.POWL
alias AshPPlan.POWL.Verifiers.VerifySeparability

cg =
  POWL.choice_graph(
    "cg_tau",
    [POWL.activity("approve"), POWL.tau("tau_skip")],
    [{:start, {:child, 0}}, {:start, {:child, 1}}, {{:child, 0}, :end}, {{:child, 1}, :end}]
  )

root = POWL.sequence("plan_root", [POWL.activity("prepare"), cg, POWL.activity("settle")])

:ok = AshPPlan.POWL.Verifier.verify(root)
{:ok, _steps} = AshPPlan.POWL.Project.to_reactor_steps(root)
{:ok, 1} = VerifySeparability.verify_sese(root, %{"approve" => true}, pool: :tutorial_planlaw_pool)
```

## Step 4: Plan, replan, and enforce zero-alloc wafer bounds (`0x0305`, `0x031C`, `0x0320`)

On `v26.12.18`'s `179,864 B` `no_std` zero-alloc wafer, `dispatch_slice_zero_alloc`
executes `0x0305`, `0x0315`, `0x0316`, `0x0318`, `0x031C`, `0x031E`, `0x031F`, and
`0x0320` directly, while unported slice opcodes (e.g. `0x0306` STN, `0x0317` SHACL)
and `planlaw_seal` fail closed with `0xE50E` (`RW-APPL-19`).

1. **Fixed-OD FOND (`0x0305`)**:

   ```elixir
   {:ok, fixed} =
     AshPPlan.POWL.Planner.FixedOd.plan(
       %{
         branch_methods: %{b1: %{t1: :m1}, b2: %{t1: :m1}},
         n_states: 2,
         init: 0,
         goals: [1],
         actions: [%{state: 0, op: 7, outcomes: [1]}]
       },
       pool: :tutorial_planlaw_pool
     )
   ```

2. **Admissible LM-cut heuristic guidance (`0x0320`)**:

   ```elixir
   {:ok, h} =
     AshPPlan.POWL.Planner.Guidance.evaluate(
       %{n_facts: 3, init: [0], goal: [2], ops: [%{pre: [0], add: [1], del: [], cost: 3}, %{pre: [1], add: [2], del: [], cost: 4}]},
       mode: :fresh,
       pool: :tutorial_planlaw_pool
     )
   h.authority
   #=> :select
   h.proof?
   #=> false
   ```

3. **Live HDRTP replanning with causal-cone isolation (`0x031C`)**:

   ```elixir
   clock = AshPPlan.Reactor.Durable.Clock.use_test_clock(~U[2026-12-17 18:00:00Z])

   {:ok, replan} =
     AshPPlan.Reactor.Replan.replan(
       %{
         n_nodes: 3,
         edges: [{0, 1}],
         affected_mask: 0b011,
         safety_h: 100,
         gamma_cbf_bps: 2_500,
         best_delta_h: 10,
         states: [1, 2, 99]
       },
       pool: :tutorial_planlaw_pool
     )

   replan.outcome.causal_cone_isolated?
   #=> true
   ```

## Step 5: Segment `:tau` Reactors at compile time (`SegmentTauReactor`) and unwind

[`AshPPlan.POWL.Transformers.SegmentTauReactor`](../../../lib/ash_pplan/powl/transformers/segment_tau_reactor.ex)
splits any `Ash.Reactor` / `Reactor` containing `:tau` or `INPUT_REQUIRED` steps into
discrete segment plans (`:seg_0`, `:seg_1`, ...), injects mandatory pre-`:tau`
`FORWARD` receipt steps (`0xE897`), and wires segment compensators into
`AshPPlan.Reactor.Durable.Unwind.unwind_segments/3` (`known_compensators`, `0xE891`):

```elixir
{:ok, plan} = AshPPlan.POWL.Info.tau_segments(MySegmentedReactor)
plan.segment_names
#=> [:seg_0, :seg_1]

{:ok, unwind_res} =
  AshPPlan.POWL.Transformers.SegmentTauReactor.unwind_segments(
    MySegmentedReactor,
    :"0xE891",
    forward_receipts: %{seg_0: pre_tau_forward_receipt},
    step_compensators: %{charge_card: fn _ -> :ok end}
  )

unwind_res.duplicate_commits
#=> 0
```

When driving [`AshPPlan.Reactor.Durable.Unwind.unwind_segments/3`](../../../lib/ash_pplan/reactor/durable/unwind.ex)
directly, every pre-`:tau` segment must also carry a valid `FORWARD` receipt
(`0xE897` otherwise), executing compensators in reverse-causal order with zero
duplicate commits:

```elixir
fwd_uri = "ni:///sha-512;" <> String.duplicate("A", 86)

segments = [
  %{segment_name: :seg_1, idempotency_key: "k1", known_compensator: :undo_1,
    forward_receipt: %{receipt_kind: "FORWARD", envelope_digest_ni: fwd_uri}},
  %{segment_name: :seg_2, idempotency_key: "k2", known_compensator: :undo_2,
    forward_receipt: %{receipt_kind: "FORWARD", envelope_digest_ni: fwd_uri}}
]

{:ok, res} =
  AshPPlan.Reactor.Durable.Unwind.unwind_segments(segments, :"0xE891",
    known_compensators: %{undo_1: fn _ -> :ok end, undo_2: fn _ -> :ok end}
  )

res.unwound_segments
#=> ["k2", "k1"]
res.duplicate_commits
#=> 0
```

## Step 6: Run the zero-mock court, repo-wide guillotines, and Diataxis gate

Run the full court suite (`RW-APPL-01..24`, 2-pass flat `p99.9`, `100,000`-call soak),
repo-wide hygiene guillotines (`0xE820`, `0xE895`, `0xE880`), and Diataxis coverage gate:

```bash
sh scripts/audit_crypto_hygiene.sh
sh scripts/audit_ambient_clock.sh
sh scripts/audit_blank_nodes.sh
mix test --warnings-as-errors test/courts/planlaw_integration_court_test.exs
python3 scripts/verify_diataxis_coverage.py
```

Clean up the test clock (`AshPPlan.Reactor.Durable.Clock.reset/0`) and stop the
tutorial supervisor when finished.

<!-- v26.12.18 audit: 2026-12-18 -->
