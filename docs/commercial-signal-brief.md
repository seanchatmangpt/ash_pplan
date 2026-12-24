# Commercial Enforcement-Signal Brief — `ash_pplan`

> **Package:** `:ash_pplan` v`26.12.18` (MIT, Elixir `~> 1.17`)  
> **Role:** P-PLAN/PROV-O control plane over Ash (`~> 3.0`), AshStateMachine (`~> 0.2.13`), and Reactor (`~> 1.0`).  
> **Standing:** `PARTIAL_ALIVE` (pending exact-head CI; `ga_eligible = false`).

## 1. Target Buyer

Platform, FinOps, and regulated-systems engineering teams running multi-step Ash/Reactor workflows in Elixir who must prove **what ran, what rolled back, and why a run exited** — without adopting Postgres/Oban for workflow durability or trusting unverified orchestration glue.

## 2. Live Enforcement Signals Answered

- **Durable step execution for audit-defensible exits:** `AshPPlan.Reactor.Durable.Engine` executes plans over a pluggable `Store` behaviour (`start/3`, `attempt/3` with lease claim and guarded status transitions, `signal/5`, `wake/3`, `cancel/3`). Replayed steps land on the undo stack and reuse recorded checkpoints instead of re-running side effects.
- **Saga compensation / unwind on cancel or failure:** `AshPPlan.Reactor.Durable.Unwind` performs newest-first undo of checkpointed steps when a run fails or is cancelled. Terminal runs cannot be re-run; a second cancel or resume returns a typed refusal (`:not_cancellable` / `:not_resumable`).
- **Pre-execution policy and admission gates:** `AshPPlan.Compiler` rejects malformed graphs, cycles, dangling predecessors, duplicate steps, and missing/invalid handlers before Reactor runs. `AshPPlan.Action.Run` enforces server-side `handlers:` binding (`:handlers_argument_refused` if caller-supplied) and `plans:` allowlisting (`:plan_not_allowed`).
- **Content-addressed audit evidence:** `ExecutionReceipt`, `FrontierEvidence` (`frontier-evidence/v1`, `ni:///sha-512;`), `ReleaseReceipt` (bound to exact Git head), and `LedgerOCEL` / `ProcessEvidence` (OCEL 2.0 JSON + PROV-O N-Triples) provide tamper-evident exit records.

## 3. Verified Capabilities (Grounded in Repo)

| Capability | Module / Surface |
|---|---|
| Durable run ledger & unwind | `AshPPlan.Reactor.Durable.{Engine, Run, Unwind, Steps.{Await, Poll, Dispatch}}` |
| Shipped stores | `Store.Ets` (in-memory), `Store.Dets` (single-file synced, fails closed on corruption), `Store.Wal` (append-only framed WAL, fails closed on mid-stream corruption) |
| Idempotency hook | `AshPPlan.Reactor.Durable.Key` (`context.durable_intent_token`, checkpointed before effect) |
| Policy validation & synthesis | `AshPPlan.FOND` (`:strong` and `:strong_cyclic`), `AshPPlan.FOND.to_tla/5` (differential court against pinned TLC 1.7.4) |
| Lifecycle projection | `AshPPlan.StateMachine` (direct `ash_state_machine` API projection, read-only) |
| Composed view & evidence | `AshPPlan.ControlPlane`, `AshPPlan.Standing` (`verdict/3`, `receipt/2`), `AshPPlan.ExecutionReceipt`, `AshPPlan.FrontierEvidence`, `AshPPlan.Reactor.Durable.LedgerOCEL` |
| In-flight migration & replay | `AshPPlan.Reactor.Durable.Migration` (manual, subject correspondence), `Counterfactual`, `PolicyDriver` |
| Verification gates | `./bin/conform`, `./bin/conform-falsify`, `./bin/manufacture`, `mix check`, `./bin/verify-package`, `./bin/receipt` |

## 4. Honest Limits (Zero Overclaims)

- **No clustered store shipped:** `Store.Ets` is non-persistent single-node; `Store.Dets` and `Store.Wal` are single-node local files (`Store.Dets` calls `:dets.sync/1` on every mutating call, trading throughput for durability). A clustered backend requires implementing the `AshPPlan.Reactor.Durable.Store` behaviour and passing the generated conformance suite.
- **At-least-once delivery window:** A crash between a step's external effect and its checkpoint re-runs the effect. `durable_intent_token` closes this window only for steps that pass the token as an external idempotency key.
- **No automatic versioning or wakeup scheduler:** Runs rebuild from their stored model. `Migration` is explicit (refuses terminal, running, rolling-back, or blocked runs). `AshPPlan.Scheduler` is in-memory `Process.send_after/3` (no Oban/Postgres); host code owns persistent polling/wakeup delivery.
- **No authority granted by evidence or planning layers:** `FOND`, `ControlPlane`, `FrontierEvidence`, `ProcessEvidence`, `PolicyDriver`, `Counterfactual`, `Migration`, `SA2A`, and `ReleaseReceipt` observe, validate, or construct only — none grants `DO` authority.
- **Release & packaging caveats:** Standing is `PARTIAL_ALIVE` (`ga_eligible = false`), not `ALIVE`. Exact-head CI is required for standing; Hex release availability for `26.12.x` is unverified; dev/test sibling path deps (`../ex4pm`, `../ash_ex4pm`, `../pm4exunit`) are required on fresh clones. No production latency, throughput, SLA, or ROI metrics are claimed here.
