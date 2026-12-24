# ash_pplan — One-Page Technical Brief

**Package:** `:ash_pplan` v`26.12.18` (MIT, Elixir `~> 1.17`)  
**Source:** <https://github.com/seanchatmangpt/ash_pplan>  
**Description (`mix.exs`):** P-PLAN/PROV-O control plane over Ash, AshStateMachine, and Reactor  
**Standing (`README.md`):** `PARTIAL_ALIVE` (`ga_eligible = false`), pending human push (`SAC_MANUAL_PUSH_ACK=1`, `0xE541`) and exact-head CI. Local runs never grant `ALIVE`.

---

## What It Owns (and Does Not Own)

`ash_pplan` is the semantic/control-plane layer over Ash, AshStateMachine, and Reactor. `ontology.ttl` is canonical (P-PLAN 1.3 and PROV-O terms vendored under `priv/vendor/` outrank Elixir names and prose).

Per `lib/ash_pplan.ex` (cited in `README.md`), it owns **no** queue, retry engine, transaction engine, state-machine executor, or workflow executor. Those remain with Reactor, Ash.Reactor, AshStateMachine, and Ash. Its only timer is `AshPPlan.Scheduler`, pure OTP `Process.send_after/3`.

---

## Verified Capabilities

### 1. Durable Run Ledger (`AshPPlan.Reactor.Durable.*`)
Design derived from `mbuhot/magma` (MIT) and re-implemented without a `magma` dependency (`docs/NOTICE.md`).
- **Execution engine (`Engine`):** `start/3` (idempotent by run id), `attempt/3` (lease claim, replay, guarded status transitions), `signal/5`, `wake/3`, `cancel/3`, `runnable?/4`, `runnable/3`.
- **Replay & undo (`Run`, `Unwind`):** rebuilds Reactor from the stored model and bindings, wraps every step in `Checkpointed`, and unwinds checkpointed steps newest-first on cancel or failure. Recorded steps replay through their implementations to populate the undo stack while returning recorded output instead of re-executing the effect.
- **Data-only step primitives:** `Steps.Await`, `Steps.Poll`, and `Steps.Dispatch` take data options (integers, atoms, `{m, f, args}`), not closures.
- **Shipped `Store` backends:** `Store.Ets` (single node, non-persistent), `Store.Dets` (single local file; `:dets.sync/1` on every mutating call; refuses corrupt files with `{:error, {:dets_open_failed, _}}`), and `Store.Wal` (append-only framed log; `open/1` fails closed on `{:wal_integrity, detail}` for mid-stream corruption and tail-truncates only a torn final append).
- **Idempotency hook:** checkpoints a deterministic intent token (`context.durable_intent_token`, `AshPPlan.Reactor.Durable.Key.intent_id/2`) before each effect so token-aware steps can deduplicate externally.
- **Companion modules:** `LedgerOCEL` (OCEL 2.0 export), `Counterfactual` (replay), `Migration` (`plan/3`, `apply/4` by subject correspondence), `PolicyDriver`, and opt-in primitives (`HealthGate`, `LeaseMonitor`, `RingBuffer` with default capacity `65_536`).

### 2. POWL Admission and Execution
- **Separability & projection:** when a candidate carries `formalism: :powl` or a `plan:` key holding `%POWL.Node{}`, `AshPPlan.Compiler.compile_spec/2` normalizes and admits it through `AshPPlan.POWL.Verifier` and `AshPPlan.POWL.Project` before building a Reactor.
- **Spark DSL & reversible steps:** `AshPPlan.POWL.Extension` and `AshPPlan.Steps.ReversibleHandler` (`docs/powl-extension.md`, `CHANGELOG.md` 26.12.1).
- **Runnable demo:** `mix run examples/powl_engine_demo.exs` (verify, etch to tasks, admit at construct ceiling, durable execute).
- **A2A planner surface:** `AshPPlan.SA2A` projects P-PLAN/FOND/POWL candidates and replay admission for `ash_a2a` (observe/validate only; no DO authority).

### 3. Zero-New-Deps Law (`mix.exs`)
- **No Postgres, Ecto, Oban, or `magma` dependency.** No database-adapter package is locked transitively (`mix.exs` notes removal of the third-party UI kit and its overrides).
- **Runtime dependencies (`full_deps/0`):** `ash` (`~> 3.0 and >= 3.38.0`), `db_connection` (`~> 2.0 and >= 2.10.3`), `reactor` (`~> 1.0`), `reactor_req` (`~> 0.1`), `reactor_file` (`~> 0.18`), `ash_state_machine` (`~> 0.2.13`), `spark` (`~> 2.7`), `simple_sat` (`~> 0.1`), `jason` (`~> 1.4`), plus optional `opentelemetry_api` (`~> 1.4`).
- **OTP `extra_applications`:** `[:logger, :crypto]`.
- **Minimal `FMAM_POPCORN=1` profile:** `ash`, `db_connection`, `reactor`, `ash_state_machine`, `spark`, `jason`.

### 4. Policy, Lifecycle, and Evidence Surfaces
- **FOND validation & synthesis:** `AshPPlan.FOND` validates/synthesizes `:strong` and `:strong_cyclic` policies (`validate_policy/4`, `synthesize_policy/3`) and renders TLA+/TLC specs (`to_tla/5`). Differential verification runs against pinned `tla2tools` 1.7.4 and a JVM-free `TLAReader` court across 400 seeded random domains (note: `test/fond_tla_test.exs` and `test/fond_tla_hardening_test.exs` were removed).
- **Ash boundaries:** compile-checked `AshPPlan.StateMachine` descriptor over `ash_state_machine`, descriptive `AshPPlan.ControlPlane` join, and `AshPPlan.Action.Run` generic action wrapper (enforces server-side `handlers:` and `plans:` allowlist).
- **Evidence & receipts:** `ExecutionReceipt`, `ReleaseReceipt`, `FrontierEvidence` (`frontier-evidence/v1`, `ni:///sha-512;`), `ProcessEvidence` (OCEL 2.0 JSON), and `Standing` / `Standing.Ladder`.

---

## Honest Limits

- **No clustered store ships:** `Store.Ets` loses all runs on restart; `Store.Dets` and `Store.Wal` are single-node local files. Clustered persistence requires implementing `AshPPlan.Reactor.Durable.Store` and passing `bin/manufacture-store-conformance`.
- **Synchronous DETS writes:** `Store.Dets` calls `:dets.sync/1` after every mutating call, trading write throughput for durability.
- **At-least-once delivery:** a crash between a step's effect and its checkpoint re-runs the effect on the next attempt. Steps that ignore `durable_intent_token` remain at-least-once in that window.
- **No definition versioning or automatic migration:** runs rebuild from the model stored in their record. `Migration.plan/3` and `apply/4` require manual correspondence and refuse terminal, running, rolling-back, or blocked runs.
- **No built-in wakeup poller or wait timeout:** `Runtime.resume/2` without `signal:` stays parked on the same waiter; cancelled parked runs are terminal. Host code owns background polling/delivery.
- **In-memory scheduler:** `AshPPlan.Scheduler` jobs do not survive a scheduler restart.
- **Composite nesting restriction:** `group`, `around`, `recurse`, and `compose` must not contain durable steps; the verifier refuses them.
- **Read/construct ceiling:** `FOND`, `PolicyDriver`, `Counterfactual`, `Migration`, `FrontierEvidence`, `ProcessEvidence`, `SA2A`, and `ReleaseReceipt` observe, select, or construct only—none grants DO authority.
- **Packaging & Hex status:** Hex publication for `26.12.18` is marked unverified in `docs/diataxis/tutorials/install-and-first-plan.md` (cited in `README.md`). `lib/mix` (`ash_pplan.gen.workflow`) is stripped from the Hex package because `igniter` is dev/test-only.
- **Fresh-clone dev/test deps:** `ex4pm`, `ash_ex4pm`, and `pm4exunit` are sibling path checkouts (`../ex4pm`, `../ash_ex4pm`, `../pm4exunit`) in `mix.exs`; without them, dep resolution fails on a fresh clone. `reactor_process` is vendored at `vendor/reactor_process`.
- **External verification tools:** `./bin/conform` and `./bin/conform-falsify` need `rdflib` and `pyshacl`; the TLC differential court needs `tla2tools` 1.7.4 (`ASH_PPLAN_REQUIRE_TLC=1` in CI); pinned-container checks need Docker.
- **Non-production surfaces:** `Human.Approve` and `DurableGate` in the quickstart are fixture vocabulary (`test/support/examples/providers/`), not shipped catalog capabilities. The COP playground (`bin/playground`) is in development and not part of the stable public surface.

---

*Sources: `README.md` (v26.12.18 audit, 2026-12-18) and `mix.exs` (`@version "26.12.18"`). Repo snapshot at audit: `418` `.ex` + `260` `.exs` files, `254` `*_test.exs` modules, `147` `.ttl` ontologies (`0` blank nodes), `48` SPARQL runtime contract queries.*
