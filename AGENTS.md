# ash_pplan operating doctrine

## Authority
`ontology.ttl` is canonical. P-PLAN and W3C PROV-O terms outrank Elixir names, generated files, framework DSLs, documentation prose, and runtime adapters.

## Projection
`ash_pplan` is a semantic/control-plane projection, not a fourth workflow engine. Reactor owns graph execution, retries, compensation, undo, concurrency, halt/resume and dynamic expansion. Ash.Reactor owns Ash bindings. AshStateMachine owns persistent lifecycle legality. `AshPPlan.Scheduler` owns pure-OTP in-memory delayed dispatch (Oban/AshOban was removed on 2026-12-11; no Oban or Postgres dependency). Ash owns domain state, actions, policies, actors and tenancy.

## Public-contract law
First-class dependencies are integrated through their public compile-time contracts. Do not hide an AshStateMachine or AshOban API incompatibility behind reflection when the dependency is declared in `mix.exs`. Prefer public `Info`/API modules and let `mix compile --warnings-as-errors` falsify drift. Dynamic module lookup is reserved for genuinely optional surfaces.

## Descriptor law
Resolve each extension/resource surface once, then compose the resulting descriptor. A descriptor separates:

1. upstream capability support;
2. capability configuration on this specific resource;
3. observed/authorized execution.

Never promote (1) into (2), or (2) into (3). Installing an extension is not evidence that every optional capability is configured. Empty collections must not create positive capability claims through vacuous predicates.

## Ash action boundary
For downstream application actuation, enter through an authorized Ash action whenever possible. Static Reactor modules may be used directly as Ash generic-action implementations. Dynamically compiled P-PLANs use `AshPPlan.Action.Run`, so Ash performs validation, policy authorization and actor/tenant setup before `AshPPlan.execute/5` delegates orchestration to Reactor. Direct `AshPPlan.execute/5` is a lower-level engine API, not the preferred application authority boundary.

## SELECT / CONSTRUCT / DO fence
Observation and policy selection grant no actuation authority. Construction is also not actuation. `AshPPlan.Oban.construct_trigger/3` may delegate to `AshOban.build_trigger/3` and return a changeset, but insertion, scheduling and execution remain AshOban/Oban/application DO operations. Preserve the same separation for future adapters.

## Planning fence
HDDL owns hierarchical task decomposition. FOND owns policy over nondeterministic outcomes. Neither owns actuation. `AshPPlan.FOND` validates candidate strong or strong-cyclic policies; it does not execute actions. Reactor and Oban outcomes may be observed as planner inputs, but observation never grants DO authority.

## State-machine fence
Persistent resource lifecycle belongs to Ash resources and `AshStateMachine`. `ash_pplan` may introspect declared transitions and project them into FOND, but it must not reimplement transition validation or mutate resource state outside Ash actions. Preserve the distinction between the full persisted-state universe and AshStateMachine's wildcard-state universe. Expand `action: :*` only from actual Ash update actions. A FOND state is a planner state; it is not automatically an Ash resource state.

## Oban fence (historical; removed 2026-12-11)
Oban/AshOban dependencies were removed in favor of `AshPPlan.Scheduler` (pure OTP `Process.send_after/3`, in-memory, no Postgres/Oban dependency). Host applications that add Oban/AshOban externally remain responsible for worker/scheduler generation, queues, uniqueness, retries, cron, actor restoration, and tenant execution. `ash_pplan` only describes resolved configuration and classifies observed outcomes.

## Durable store fence
Reactor owns DAG execution. `AshPPlan.Reactor.Durable.*` owns the run ledger: checkpoints, signals, waiters, claims and unwinding. All persistence goes through the `AshPPlan.Reactor.Durable.Store` behaviour; engine, run, unwind and step code must not touch ETS or any backend directly. `Store.Ets` is single node and non-persistent, a reference implementation, not a durability claim. `Store.Dets` persists to one local file on one node. A new backend must pass the generated store-conformance suite (`bin/manufacture-store-conformance`) before it is used. `PolicyDriver`, `Counterfactual` and `Migration` select, replay or map structure only; none grants DO authority (ceiling `:construct`).

Guarded transitions only (`Status`): a late attempt must not overwrite `:cancelling` or `:unwinding`, and a terminal run is never re-run. Replay a recorded step through its implementation; never recompute a parked deadline. Step options are data (ints, atoms, `{m, f, args}`), never closures. Durable steps are refused inside group/around/recurse/compose. Delivery is at-least-once: external effects need idempotency keys. There is no definition versioning.

The design derives from mbuhot/magma (MIT per its mix.exs; see `docs/NOTICE.md`). Re-implement, do not transcribe, and keep no dependency on magma, Oban or Postgres. The ontology's `ap:projection-persistent-continuation` remains `gap`.

## Manufacture
The manufactured source (`lib/ash_pplan/catalog/`, `lib/ash_pplan/workflow/`,
`lib/ash_pplan/providers/`) is generated by `ggen_igniter`; never repair it directly. Repair `ontology.ttl`, the SPARQL gate, or the EEx template and regenerate with `./bin/manufacture`.

`priv/ggen/ash-pplan-pack/ontology.ttl` (and every registered pack copy under `priv/ggen/*/ontology.ttl`) is a REAL byte-identical copy of the root ontology — the 4-line `GENERATED-PROVENANCE` header followed by the root bytes verbatim. Do NOT create symlinks (symlinks escaping the pack root are refused by the pack-digest court in `ggen_igniter >= 26.10.1`; `test/release_contract_test.exs` is absent on disk and no longer gates symlinks here). After a legitimate `ontology.ttl` change, re-copy the root bytes into every copy pack. `./bin/conform` enforces `EXACT_TRIPLES = 2151`, 0 blank nodes, and byte-equality: copy packs must equal header + root bytes, purpose-built overlay graphs are pinned there by sha256 with their reason, and an unregistered `priv/ggen/*/ontology.ttl` is a typed refusal (`REFUSED_PACK_ONTOLOGY_*`), never a silent skip.

## Formatter law
Import formatter contracts from Ash extensions in `.formatter.exs`. Do not maintain a second hand-copied list of Spark DSL locals in this repository.

## DfCM
Reuse existing semantics first. A new `ash_pplan` runtime primitive requires an explicit ontology concept, evidence that existing Ash/Reactor/AshStateMachine/AshOban/scheduler patterns are insufficient, and an executable falsifier for the proposed extension. Maximize composable information while minimizing duplicate runtime authority.

## Standing
Use only `UNKNOWN`, `PARTIAL_ALIVE`, `ALIVE`, `BLOCKED`, `BUILD_BROKEN`, `UNSUPPORTED`, and typed `REFUSED`. Generated source is not execution evidence. CI against an exact head is required for `ALIVE` standing.

## Conformance
`ontology/shapes.ttl` is the executable conformance profile for `ontology.ttl`. `./bin/conform` runs it; `./bin/conform-falsify` proves it still refuses. A profile that cannot refuse is not evidence, so both run in CI.

## Release gate
All of the following must pass for the exact release head:

1. `./bin/conform` -- the canonical ontology conforms to its admitted profile.
2. `./bin/conform-falsify` -- the profile refuses every admitted counterexample.
3. the pinned ggen-ecosystem container parses `ontology.ttl`.
4. `mix hex.audit` -- no resolved dependency is retired or advisory-listed.
5. `mix format --check-formatted`.
6. `mix compile --warnings-as-errors`.
7. `mix check`.
8. `./bin/manufacture` followed by generated-diff verification.
9. `./bin/verify-package` -- the built package compiles from its own contents, not just from the working tree.
10. `./bin/receipt` -- the head is observed and receipted.

A release receipt is evidence, not authority. It grants no standing on its own; a green exact-head observation is what grants standing, and the receipt records which head that was.

<!-- v26.12.18 audit: 2026-12-18 — real-file copy-pack law, Oban removal note, EXACT_TRIPLES=2151, 0 blank nodes. -->
