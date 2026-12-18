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
  - [`priv/wasm/planlaw_wasm.wasm`](../../../priv/wasm/planlaw_wasm.wasm) (`179,864` bytes, `0` host imports, `11` exports)
  - [`priv/ontology/planlaw_bridge.ttl`](../../../priv/ontology/planlaw_bridge.ttl) (`urn:oid:1.3.6.1.4.1.0.20.20261218.20`, `0` blank nodes)
  - [`priv/manifests/planlaw_integration.toml`](../../../priv/manifests/planlaw_integration.toml) (mode `0444`, `receipt_phase = "SHA-512-CHAIN-PHASE0"`, `ga_eligible = false`)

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

## Step 2: Start the supervised `Wasmex` pool

Start `AshPPlan.Planlaw.Supervisor` with a bounded pool of isolated `GenServer`
workers (default pool size `4`, deterministic recycle every `256` calls):

```elixir
{:ok, sup} =
  AshPPlan.Planlaw.Supervisor.start_link(
    name: :tutorial_planlaw_sup,
    pool_name: :tutorial_planlaw_pool,
    pool_size: 4,
    max_calls: 256
  )

AshPPlan.Planlaw.Engine.available?(pool: :tutorial_planlaw_pool)
#=> true

AshPPlan.Planlaw.Engine.abi_version(pool: :tutorial_planlaw_pool)
#=> {:ok, 1}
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

## Step 4: Plan, replan, and seal (`0x0305`, `0x0306`, `0x031C`, `0x0320`)

Run the pure-Elixir planner facades against the Ring-0 WASM pool:

1. **Fixed-OD FOND + STN (`0x0305` + `0x0306`)**:

   ```elixir
   {:ok, fixed} =
     AshPPlan.POWL.Planner.FixedOd.plan(
       %{
         branch_methods: %{b1: %{t1: :m1}, b2: %{t1: :m1}},
         n_states: 2,
         init: 0,
         goals: [1],
         actions: [%{state: 0, op: 7, outcomes: [1]}],
         stn: %{n: 2, constraints: [{0, 1, 10}, {1, 0, 0}]}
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

## Step 5: Unwind pre-`:tau` segments with `known_compensators`

When a post-`:tau` step fails, `AshPPlan.Reactor.Durable.Unwind.unwind_segments/3`
requires every pre-`:tau` segment to carry a valid `FORWARD` receipt (`0xE897`
otherwise) and executes compensators in reverse-causal order with zero duplicate
commits:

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

## Step 6: Run the zero-mock integration court

Run the full court suite and Diataxis coverage gate from the repository root:

```bash
mix test --warnings-as-errors test/courts/planlaw_integration_court_test.exs
python3 scripts/verify_diataxis_coverage.py
```

Clean up the test clock (`AshPPlan.Reactor.Durable.Clock.reset/0`) and stop the
tutorial supervisor when finished.
