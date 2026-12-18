# How to Configure, Verify, and Troubleshoot the `planlaw` Integration

This task-oriented guide provides recipes for operating the `ash_pplan` Ring-0/Ring-1
`planlaw` bridge in native BEAM and `FMAM_POPCORN=1` modes, verifying POWL 2.0
and Saga invariants, enforcing Red Witness refusals (`RW-APPL-01..14`), and
running the zero-mock court and documentation gates.

For a guided walkthrough, see the [Planlaw integration tutorial](../tutorials/planlaw_integration.md).
For full tables of opcodes and Red Witnesses, see the [Planlaw integration reference](../reference/planlaw_integration.md).
For design rationale, see the [Planlaw integration explanation](../explanation/planlaw_integration.md).

## Prerequisites

- Sealed [`priv/wasm/planlaw_wasm.wasm`](../../../priv/wasm/planlaw_wasm.wasm) and [`priv/manifests/planlaw_integration.toml`](../../../priv/manifests/planlaw_integration.toml).
- Hermetic Elixir/OTP environment (`HEX_OFFLINE=true`).

## 1. Verify the sealed manifest and detect drift (`0xE811` / `0xE812`)

Call `AshPPlan.Planlaw.Manifest.verify/1` at startup or before sensitive planning batches:

```elixir
case AshPPlan.Planlaw.Manifest.verify() do
  {:ok, meta} ->
    {:ready, meta.wasm_meta.ni_sha512}

  {:error, %{code: :"0xE811"}} ->
    {:halt, :seal_or_wafer_tampered}

  {:error, %{code: :"0xE812"}} ->
    {:halt, :ifr_not_converged}
end
```

To validate an alternate artifact path against the pinned 86-character Base64url
`ni:///sha-512;` digest (`0xE882` on malformed URI, `0xE811` on byte drift):

```elixir
AshPPlan.Planlaw.Manifest.verify_wasm_ni(
  AshPPlan.Planlaw.pinned_wasm_path(),
  AshPPlan.Planlaw.default_ni_sha512()
)
```

## 2. Run the supervised `Wasmex` pool with deterministic recycle

Supervise `AshPPlan.Planlaw.Supervisor` in your application supervision tree:

```elixir
children = [
  {AshPPlan.Planlaw.Supervisor,
   name: MyApp.PlanlawSup,
   pool_name: MyApp.PlanlawPool,
   pool_size: 4,
   max_calls: 256}
]
```

Inspect pool health and recycle counters without halting active work:

```elixir
{:ok, stats} = AshPPlan.Planlaw.Adapter.Wasmex.pool_stats(MyApp.PlanlawPool)
#=> %{pool_size: 4, active_workers: 4, checked_out_count: 0, total_calls: ..., total_recycles: ...}
```

Each worker deterministically stops and restarts its `Wasmex` instance once it
reaches `max_calls`, bounding WASM linear memory across long-running workloads.

## 3. Execute under `FMAM_POPCORN=1` without JS-eval escapes (`0xE864`)

Under `FMAM_POPCORN=1`, [`mix.exs`](../../../mix.exs) excludes
[`lib/ash_pplan/planlaw/adapter/wasmex.ex`](../../../lib/ash_pplan/planlaw/adapter/wasmex.ex),
and `AshPPlan.Planlaw.Engine.default_adapter/0` selects
`AshPPlan.Planlaw.Adapter.Popcorn`. Configure a structured `Popcorn.Proxy`
callback or process without ever passing `:js_eval` or `Popcorn.JS.run`:

```elixir
AshPPlan.Planlaw.Adapter.Popcorn.check_proxy_policy(transport: :popcorn_proxy)
#=> :ok

AshPPlan.Planlaw.Engine.call_slice(0x0301, <<>>,
  adapter: AshPPlan.Planlaw.Adapter.Popcorn,
  js_eval: true
)
#=> {:error, %{code: :"0xE864", ...}}
```

## 4. Encode `planlaw-slice-v1` and sealed `PLAWAOD1` frames (`0xE605`)

Use `AshPPlan.Planlaw.Codec` for binary wire framing. Note that unsealed
`PLAWAOD1` frames are rejected fail-closed with `0xE605` (`RW-APPL-03`):

```elixir
onto_hash = AshPPlan.Planlaw.Codec.ontology_hash(0x0316)
cols = [%{col_id: 1, phys_type: :u32, values: [10, 20]}]
{:ok, unsealed} = AshPPlan.Planlaw.Codec.encode_aod(0x0316, onto_hash, cols)

# Unsealed frame fails closed with 0xE605:
{:error, %{code: :"0xE605"}} = AshPPlan.Planlaw.Engine.call_aod(unsealed)

# Generate an ML-DSA-87 receipt via planlaw_seal:
{:ok, seal} =
  AshPPlan.Planlaw.Engine.seal(%{
    subject: "urn:oid:1.3.6.1.4.1.0.20.20261218.20",
    domain_nquads: "<urn:s> <urn:p> <urn:o> .\n",
    steps: [0x0316]
  })
```

## 5. Enforce POWL 2.0 separability (`0x0316`), Saga chains (`0x0317`), and frontier bindings (`0xE898` / `0xE549`)

- **POWL 2.0 & HITL SESE**:

  ```elixir
  :ok = AshPPlan.POWL.Verifiers.VerifySeparability.verify_powl2_net(root, human_nodes: ["review"])
  ```

- **Segmented Saga with `known_compensators` and single `:pivot`**:

  ```elixir
  steps = [
    %{name: :debit, kind: :compensable, known_compensator: :credit_back},
    %{name: :pause, kind: :tau, side_effect?: false},
    %{name: :settle, kind: :pivot, ctd_route: :manual_escalation},
    %{name: :notify, kind: :retriable}
  ]

  :ok =
    AshPPlan.POWL.Verifiers.VerifySagaCompleteness.verify_pivot_and_saga_chain(
      steps,
      known_compensators: [:credit_back]
    )
  ```

- **Strip `G_VAULT` before admitting external A2A/MCP steps**:

  ```elixir
  {:ok, clean, _stats} = AshPPlan.POWL.Verifiers.VerifyPowl2ActionBinding.strip_g_vault(step_map)
  {:ok, admitted} = AshPPlan.POWL.Verifiers.VerifyPowl2ActionBinding.admit_frontier_step(clean, :frontier)
  ```

## 6. Run virtual-clock chaos unwinds without ambient clocks (`0xE895` / `0xE897`)

Never call `DateTime.utc_now/0` or `System.system_time` directly. Install a
controllable test clock via `AshPPlan.Reactor.Durable.Clock.use_test_clock/1`,
advance virtual time with `Clock.advance/1`, and verify that ambient clock reads
fail closed under `Clock.set_hermetic_quarantine(true)`:

```elixir
AshPPlan.Reactor.Durable.Clock.set_hermetic_quarantine(true)
{:error, :"0xE895"} = AshPPlan.Reactor.Durable.Clock.now_checked()
```

Use `AshPPlan.Reactor.Durable.Unwind.unwind_segments/3` or `run_with_receipts/3`
with `already_unwound` tracking to guarantee zero duplicate commits on retry.

## 7. Run the Stage 2 gates

1. Stage 2 rubric gate (`7/7 PASS`):

   ```bash
   python3 scripts/validate_stage2_rubric.py
   ```

2. Native & Popcorn clean compiles:

   ```bash
   mix compile --warnings-as-errors
   FMAM_POPCORN=1 MIX_BUILD_ROOT=/private/tmp/ash_pplan_popcorn mix compile --warnings-as-errors
   ```

3. Zero-mock integration court (including `RW-APPL-01..14` and 2-pass latency):

   ```bash
   mix test --warnings-as-errors test/courts/planlaw_integration_court_test.exs
   ```

4. Diataxis 100% opcode & Red Witness coverage gate:

   ```bash
   python3 scripts/verify_diataxis_coverage.py
   ```
