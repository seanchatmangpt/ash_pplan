# ash_pplan

**P-PLAN/PROV-O control plane over Ash, AshStateMachine and Reactor** (see the `description` in
`mix.exs`, package `:ash_pplan` v26.12.29, MIT). `ash_pplan` is an Elixir library that owns the
semantic/control-plane layer between the Ash-process runtimes: hierarchical process representation,
FOND policy validation, compile-checked extension introspection, capability composition, Reactor
outcome observations, content-addressed execution evidence, and a native durable run ledger
(`AshPPlan.Reactor.Durable.*`). As `lib/ash_pplan.ex` states in its moduledoc, it owns no queue,
retry engine, transaction engine, state-machine executor or workflow executor (those stay with
Reactor, Ash.Reactor, AshStateMachine and Ash); its only timer is `AshPPlan.Scheduler`, plain OTP
delayed dispatch. `ontology.ttl` is canonical
(`AGENTS.md`): P-PLAN and PROV-O terms outrank Elixir names, generated files and documentation prose.
The repository README's own tagline ("P-PLAN/PROV-O semantics projected into an Ash-native process
control plane", `README.md`) is prose, not the `mix.exs` description.

| Public/process concept | Runtime/control-plane projection |
|---|---|
| `p-plan:Plan` | Reactor definition / builder |
| `p-plan:Step` | Ash.Reactor step/action binding |
| `p-plan:Variable` | Reactor input/argument/result |
| hierarchical decomposition | HDDL |
| nondeterministic policy | `AshPPlan.FOND` |
| persistent resource lifecycle | AshStateMachine + `AshPPlan.StateMachine` descriptor |
| application DO boundary | authorized Ash generic action |
| dynamic P-PLAN DO adapter | `AshPPlan.Action.Run` |
| Reactor outcome | `AshPPlan.ReactorOutcome` planner observation |
| background/temporal activation | `AshPPlan.Scheduler` (in-memory, `Process.send_after`) |
| semantic execution | `AshPPlan.Compiler` -> Reactor.Builder |
| durable run ledger (checkpoints, signals, waiters) | `AshPPlan.Reactor.Durable.Engine` over a `Store` |
| durable stores (shipped) | `Store.Ets` (single node, non-persistent), `Store.Dets` (one local file), `Store.Wal` |
| composed capability view | `AshPPlan.ControlPlane` |
| execution evidence | `AshPPlan.ExecutionReceipt` |
| release observation | CI exact-head qualification |
| release evidence | `AshPPlan.ReleaseReceipt` |
| control-plane evidence export | `AshPPlan.FrontierEvidence` |
| run standing (three-layer verdict, receipt) | `AshPPlan.Standing` (`verdict/3`, `receipt/2`), `AshPPlan.Standing.Receipt` |
| standing progression | `AshPPlan.Standing.Ladder` |
| OCEL 2.0 evidence export | `AshPPlan.Reactor.Durable.LedgerOCEL` |
| counterfactual replay | `AshPPlan.Reactor.Durable.Counterfactual` |
| in-flight run migration (rename by subject correspondence) | `AshPPlan.Reactor.Durable.Migration` |
| policy-driven step outcome | `AshPPlan.Reactor.Durable.PolicyDriver` |
| durable primitives (opt-in) | `HealthGate`, `LeaseMonitor`, `RingBuffer` (default capacity 65_536) |
| telemetry emission seam | `AshPPlan.Telemetry.Emit` behaviour + `emit/2` |
| Airbus UP transpilation (oracle) | `AshPPlan.Airbus.Transpiler` (`to_oracle_fond/3`, `to_pddl/3`, `to_stnu/1`, `verify_roundtrip!/3`) |
| knowledge-hook orchestration (in progress, `ga_eligible = false`) | `AshPPlan.Hooks`, `AshPPlan.Action.EvaluateHook` |
| verification surface | `bin/ggen-doctor`, `bin/ggen-verify`, `bin/ggen-replay-court`, `bin/ggen-engine-report` |

The Knowledge Hook orchestration namespace (`lib/ash_pplan/hooks/`) and its authorized Ash
action boundary (`lib/ash_pplan/action/evaluate_hook.ex`) are uncommitted WIP (`ga_eligible = false`):

- `AshPPlan.Action.EvaluateHook`: authorized Ash generic-action boundary for Knowledge Hook
  evaluation (`authorize?: true`). It validates server-fixed options and delegates to
  `AshPPlan.Hooks.Pipeline` without actuating.
- `AshPPlan.Hooks.Pipeline`: unified register, evaluate, and dispatch pipeline. The caller
  passes the observed Ring 0 verdict, and Ring 1 can only add refusals, never upgrade it.
- `AshPPlan.Hooks.Enforcement`: five deterministic modes (`:block`, `:annotate`, `:repair`,
  `:saga_rollback`, `:quarantine`). It returns the delta a mode applies and never actuates.
- `AshPPlan.Hooks.Manifest`: fail-closed SHA-512 seal verification of
  `priv/manifests/hook_dispatch.toml`. Any drift refuses `0xE811`.
- `AshPPlan.Hooks.PccfV2Gate`: 768-byte `PccfV2` envelope gate. The `0x0014`/`0x0015`
  profiles never mix, so SLH-DSA refuses `0xE824` in `0x0014`.
- `AshPPlan.Hooks.Quarantine`: six pairwise-disjoint graphs. Quarantine reads refuse
  `0xE409`, and P28-SIL v3.0 leases sink to `:g_quarantine`.

## Quickstart

```elixir
alias AshPPlan.Reactor.Durable.Testing
alias AshPPlan.Reactor.Durable.Store.Ets
alias AshPPlan.Workflow.Runtime

# 1. declare a workflow (Spark DSL or keyword model) with a human-release task
workflow = [name: "release", goal: "released", tasks: [
  [id: :select, capability: "Observation.Select", authority: :observe],
  [id: :gate, capability: "Human.Approve", after: [:select], authority: :observe]]]

# 2. start a run on the reference store; it parks on the human-release await
{:ok, store} = Ets.start_link()
{:ok, run} = Runtime.run(workflow, %{}, providers: MyApp.Providers, store: store, run_id: "rel-1")
run.observation.state                 #=> :halted

# 3. signal the release and resume; the recorded steps are replayed, not re-executed
[wait] = Testing.waiting_on(store, "rel-1")
{:ok, done} = Runtime.resume(run, signal: {wait, %{released: true}})
done.observation.state                #=> :succeeded

# 4. read the tape: standing checkpoint labels in order
Testing.tape(store, "rel-1")
```

Providers (`MyApp.Providers`) realize the capabilities; `test/workflow/durable_runtime_test.exs` is
the runnable version of this flow. `Human.Approve` and the `DurableGate` provider are fixture
vocabulary from `test/support/examples/providers/` (`durable_gate.ex`, `selfhost_gate.ex`), not a
shipped catalog capability: a quickstart run needs those providers or your own realizing the same
capability string. The Diataxis tutorial `docs/diataxis/tutorials/durable-engine-tutorial.md` walks
the same loop, and `docs/diataxis/tutorials/install-and-first-plan.md` starts from an empty Mix
project (dependency per that page: `{:ash_pplan, "~> 26.12"}`; a Hex release for this version is
marked unverified there, with `path:` and `github:` alternatives).

For persistence across a restart, use the DETS store: runs, checkpoints, signals, waiters and claim
leases survive a stopped or killed store process when a new store is started on the same `:path`.
A corrupted file fails closed at startup, never opens half-readable:

```elixir
{:ok, store} = AshPPlan.Reactor.Durable.Store.Dets.start_link(path: "/tmp/ash_pplan.dets")
# ... runs, checkpoints and signals are recorded; every write is synced ...
GenServer.stop(store) # or the process is killed

{:ok, restarted} = AshPPlan.Reactor.Durable.Store.Dets.start_link(path: "/tmp/ash_pplan.dets")
AshPPlan.Reactor.Durable.Store.Dets.get_run(restarted, "rel-1")  #=> the run is intact
# a corrupt file refuses to open: {:error, {:dets_open_failed, _}}
```

### Limits

- The ETS store (`Store.Ets`) is single node and non-persistent: a node restart loses every run.
  `Store.Dets` persists to one local file, still single node. `Store.Wal` is an append-only
  framed write-ahead log whose `open/1` fails closed on `{:wal_integrity, detail}` for mid-stream
  corruption and tail-truncates only a torn final append (moduledoc of
  `lib/ash_pplan/reactor/durable/store/wal.ex`). ETS, DETS and WAL are the only shipped stores
  under `lib/ash_pplan/reactor/durable/store/`; a clustered backend means implementing the
  `AshPPlan.Reactor.Durable.Store` behaviour
  (see `docs/diataxis/how-to/add-a-durable-store-backend.md`).
- `Store.Dets` syncs the DETS file on every mutating call (`:dets.sync/1` after each write), so
  durability is synchronous at the cost of write throughput.
- Effects are at-least-once across a crash: a crash between a step's effect and its checkpoint
  re-runs the effect. Use idempotency keys (`AshPPlan.Reactor.Durable.Key`).
- The engine has no definition versioning: a run is rebuilt from the model stored in its record.
  `AshPPlan.Reactor.Durable.Migration.plan/3` and `apply/4` map a parked or pending run onto a new
  model by subject correspondence (task renames, optional `compensate:` for orphaned checkpoints);
  they refuse terminal, running, rolling-back or blocked runs. They are not an automatic migration.
- The human-release await is park-on-signal: `Runtime.resume/2` without a `signal:` opt stays parked
  on the same waiter (no timeout firing), and a cancelled parked run is terminal; a second cancel or
  resume returns a typed refusal (`:not_cancellable` / `:not_resumable`).
- The durable ledger has no Postgres or Oban dependency by design; scheduling a parked run's wakeup
  (a background poller/deliverer) is host code, not shipped here.

### Runnable demonstrations

- **POWL engine demo** (this repo): `mix run examples/powl_engine_demo.exs`: POWL model verify, etch
  (project to tasks), admit (provider qualification at the construct ceiling), durable execute.
- **Copilot demo** (cross-repo, `ash_a2a`): `MIX_BUILD_ROOT=_build-demo mix run examples/copilot_demo.exs`
  from that checkout; drives the CEO, COO and `Attestation.Gate` chain, and its header states every
  stage calls the real landed modules with no mocks.
- **CSCB benchmark** (cross-repo, `ggen-marketplace`): `docs/how-to/run-a-cscb-benchmark.md` there.

## Contract (v26.12.29)

1. `ontology.ttl` remains the semantic source of truth.
2. `priv/ggen/ash-pplan-pack/ontology.ttl` is a regular file (real-file copy; the pack-digest court
   refuses symlinks escaping the pack root), carries a `GENERATED-PROVENANCE` header and differs from
   the root `ontology.ttl` by that header only. `AGENTS.md` requires re-copying the root bytes into
   every registered copy pack after a legitimate ontology change; `./bin/conform` enforces
   byte-equality and refuses an unregistered `priv/ggen/*/ontology.ttl`.
3. `ggen_igniter` manufactures the runtime projection catalog and executable P-PLAN plan catalog.
4. `AshPPlan.Compiler` validates admitted topology before building a Reactor.
5. Executable behavior is explicitly bound by semantic step IRI to existing `Reactor.Step` implementations.
6. P-PLAN precedence becomes Reactor result dependencies; Reactor remains the scheduler/executor.
7. `AshPPlan.FOND` validates or synthesizes candidate strong and strong-cyclic policies without
   actuating them.
8. `AshPPlan.StateMachine` calls the public AshStateMachine contract and projects its resolved
   lifecycle without reproducing lifecycle validation.
9. `AshPPlan.Scheduler` is pure OTP delayed dispatch (`Process.send_after/3`); no Oban or Postgres.
10. `AshPPlan.ControlPlane` joins already-resolved descriptors; it does not rediscover or execute
    extension behavior.
11. Dynamic process execution should normally enter through an authorized Ash generic action using
    `AshPPlan.Action.Run`; `AshPPlan.execute/5` remains the lower-level engine API.
12. `AshPPlan.ReactorOutcome` converts Reactor public results into bounded planner observations.
13. `AshPPlan.Reactor.Durable.Engine` replays a run's recorded steps through their implementations,
    parks on signals and polls, and unwinds on cancel; storage is the
    `AshPPlan.Reactor.Durable.Store` behaviour.
14. `ontology/shapes.ttl` is executable conformance: `./bin/conform` must accept and
    `./bin/conform-falsify` must prove the profile still refuses.
15. Exact release heads are observable and receiptable through `AshPPlan.ReleaseReceipt`.
16. `AshPPlan.SA2A` (Capability, PolicyCandidate, Provider, Refusal, Replay, SubjectGuard) is an
    owner-side planner provider for ash_a2a. It projects P-PLAN/FOND/POWL candidates and replay
    admission; it observes and validates only and grants no DO authority.

## Manufacture and qualification

```bash
$ mix deps.get
$ ./bin/conform
$ ./bin/conform-falsify
$ ./bin/manufacture
$ mix check
$ ./bin/verify-package
$ ./bin/receipt
```

`mix check` is the `mix.exs` alias `check` (declared with `preferred_envs: [check: :test]`): it runs
`format --check-formatted` and then the test task. `./bin/gate` (usage `bin/gate [--fast]`) runs
every step above that this machine can run, in CI's order, and reports steps it could not run (for
example the pinned-container parse, which needs Docker) as skipped, never as passed; `GATE_REQUIRE_ALL=1`
turns a partial observation into a refusal. A local pass is not standing: CI's `release-gate` job
(`.github/workflows/ci.yml`) on the exact head is.

`bin/conform` and `bin/conform-falsify` need `rdflib` and `pyshacl`; `ecosystem.lock.toml` records
the pins CI installs. Several dev/test dependencies are sibling path checkouts (`../ex4pm`,
`../ash_ex4pm`, `../pm4exunit`) that CI places explicitly (`.github/workflows/ci.yml`, step
"Place sibling path deps"); without them dependency resolution fails on a fresh clone.

The TLC differential court needs the pinned tla2tools 1.7.4 jar; `./bin/fetch-tlc` downloads it
into the cache and verifies it against the committed digest pin (without it, the differential
tests skip locally; CI sets `ASH_PPLAN_REQUIRE_TLC=1` so there it raises instead).

The generated source must remain unchanged after manufacture:

```bash
$ ./bin/manufacture
$ git diff --exit-code -- lib/ash_pplan/catalog lib/ash_pplan/workflow lib/ash_pplan/providers
```

The repository pins its producer identities in `ecosystem.lock.toml`. CI independently validates the
ontology inside the pinned `ggen-ecosystem` container, regenerates the Elixir catalogs with
`ggen_igniter`, verifies the package from its own contents, and binds the release receipt to the
exact checked-out Git head. The pack manufacture scripts honor `MANUFACTURE_MANIFEST_ROOT` to
redirect generated ggen manifest output away from the default `tmp/`; `bin/demonstrate` sets it to a
per-process directory so its regeneration steps replay in isolation.

## FOND policy validation

A FOND domain is pure data:

```elixir
{:ok, domain} =
  AshPPlan.fond_domain(
    %{
      pending: %{attempt: [:pending, :succeeded]},
      succeeded: %{}
    },
    [:succeeded]
  )

policy = %{pending: :attempt}

{:ok, %{semantics: :strong_cyclic}} =
  AshPPlan.validate_policy(domain, policy, :pending, :strong_cyclic)
```

Strong validation requires all nondeterministic executions to reach a goal without relying on
fairness. Strong-cyclic validation admits retry cycles when every reachable policy state retains a
path to a goal under the fairness assumption. The validator selects or rejects policy structure only;
it does not call Reactor, Ash actions, external APIs, queues, or schedulers.

Policies can also be constructed: `AshPPlan.synthesize_policy(domain, :pending, :strong_cyclic)`
returns `{:ok, policy}` (restricted to the policy-reachable states and admitted by
`AshPPlan.validate_policy/4`) or a typed refusal such as `{:error, {:unsolvable, mode,
witness_states}}`. `AshPPlan.FOND.Synthesis.solvable_states/2` exposes the winning region. Synthesis
is SELECT/CONSTRUCT only: a synthesized policy carries no actuation authority.

### TLA+ projection and TLC court

`AshPPlan.FOND.to_tla/5` renders the same domain, policy and initial state as a TLA+ module and TLC
config (render only; it never runs a checker):

```elixir
{:ok, %{module: tla, cfg: cfg, module_name: "FONDPolicy"}} =
  AshPPlan.FOND.to_tla(domain, policy, :pending, :strong_cyclic)
```

Each decided non-goal state becomes one action whose body is the disjunction of its nondeterministic
outcome branches; goals are absorbing; the checked property is `<>Goal`. `:strong` renders no
fairness over outcomes (only `WF_vars(Next)` progress); `:strong_cyclic` conjoins `SF_vars` over
every outcome branch. `test/fond_tla_test.exs` runs the pinned TLC 1.7.4 jar
(`~/.cache/autofde-lab/tla2tools/1.7.4/tla2tools.jar`, SHA-256 checked) and requires its verdict to
equal `validate_policy/4` on every corpus case in both modes.

`test/fond_tla_hardening_test.exs` adds a second, JVM-free court: `AshPPlan.Test.TLAReader` re-reads
the rendered TLA+ text (and nothing else), decides deadlock and `<>Goal` under the rendered
`SF`/`WF` fairness, and must agree with `validate_policy/4` on the corpus and on 400 seeded random
domains (`@random_count 400` in that file). CI fetches the pinned jar, checks its SHA-256 and sets
`ASH_PPLAN_REQUIRE_TLC=1`, so there the TLC court raises instead of skipping. Module names that are
TLA+ reserved words, standard modules or rendered identifiers are refused, and comment text is
printable ASCII. `bench/fond_tla_bench.exs` records render/reader/validator timings;
`test/fond_tla_bench_test.exs` bounds BEAM reductions (linear growth).

## AshStateMachine descriptor

`ash_state_machine` is a first-class dependency (`mix.exs`) because lifecycle projection is a
supported package capability rather than a dynamically discovered optional surface.
`AshPPlan.StateMachine` calls the public extension API directly so contract drift becomes a
compile-time failure instead of a silent adapter degradation.

```elixir
{:ok, lifecycle} = AshPPlan.state_machine(MyApp.Subscription)
{:ok, domain} = AshPPlan.state_machine_domain(MyApp.Subscription, [:active])
{:ok, next_states} = AshPPlan.state_machine_next_states(subscription)
{:ok, mermaid} = AshPPlan.state_machine_diagram(MyApp.Subscription, :state)
```

The descriptor distinguishes the full persisted-state universe from AshStateMachine's wildcard
universe. Deprecated states remain valid persisted values but are not automatically included in `:*`
expansion. `action: :*` expands against the concrete Ash update-action universe; no planner action
is invented. `ash_pplan` never mutates the resource: applications still transition through
authorized Ash actions, and AshStateMachine remains authoritative for transition legality, atomic
transition behavior, preflight checks, initial-state rules, and diagrams.

## Scheduler

`AshPPlan.Scheduler` is a supervised `GenServer` over `Process.send_after/3`. There is no Oban,
Postgres, queue or retry engine; supervision owns restarts. A job is `{:send, pid_or_name, msg}`,
`{module, function, args}` or a zero-arity function (the last two run in a fresh unlinked task):

```elixir
{:ok, id} = AshPPlan.Scheduler.schedule({:send, self(), :tick}, 500)
[^id] = AshPPlan.Scheduler.pending()
:ok = AshPPlan.Scheduler.cancel(id)
```

Jobs live in memory and do not survive a scheduler restart. Callers needing restart-survival record
the continuation in `AshPPlan.Reactor.Durable` and re-`schedule/3` from their own recovery path.
Invalid jobs or delays return a typed `{:error, %{reason: ...}}` refusal. Add it to a supervision
tree with `{AshPPlan.Scheduler, name: AshPPlan.Scheduler}`.

## Composed control plane

```elixir
{:ok, control_plane} = AshPPlan.control_plane(MyApp.Subscription)
```

`AshPPlan.ControlPlane` resolves each extension descriptor once and joins:

```text
Ash action
  x AshStateMachine lifecycle membership
  x in-memory delayed dispatch (AshPPlan.Scheduler)
  x FOND policy surface
  x Reactor observation surface
  x durable run ledger
```

The join is descriptive. It maximizes visible combinations before selection without converting
observation into authority.

## Preferred Ash-native execution boundary

For a dynamically compiled P-PLAN, configure a generic Ash action around `AshPPlan.Action.Run`:

```elixir
action :run_plan, :map do
  argument :plan_iri, :string, allow_nil?: false
  argument :input, :map, allow_nil?: false

  run {AshPPlan.Action.Run,
       handlers: %{
         "https://w3id.org/ash-pplan#AuthorizePayment" => MyApp.AuthorizePaymentStep,
         "https://w3id.org/ash-pplan#RenewSubscription" => MyApp.RenewSubscriptionStep
       },
       plans: ["https://w3id.org/ash-pplan#SubscriptionRenewal"]}
end
```

This preserves the normal Ash lifecycle: input validation, authorization, actor and tenant context
happen before dynamic plan compilation/execution. `AshPPlan.Action.Run` then delegates the graph to
Reactor and returns the observed outcome plus `AshPPlan.ExecutionReceipt`.

Production rules (from the `AshPPlan.Action.Run` moduledoc):

- Configure `handlers:` on the server. A caller-supplied `:handlers` action argument is accepted
  only when no `handlers:` option is configured; otherwise it is refused with
  `:handlers_argument_refused`, because the argument would let the caller choose which
  `Reactor.Step` modules run. Do not expose it through a public API.
- `plans:` is an allowlist; a plan IRI outside it is refused with `:plan_not_allowed`.
- A failed Reactor outcome returns `{:error, errors}`, so Ash rolls back. A halt is refused with
  `:reactor_halted` unless `allow_halt?: true`.
- Inside a data-layer transaction Reactor runs with `async?: false`, so every step participates in
  that transaction.
- Refusals are `AshPPlan.Action.Run.Refusal` errors of class `:invalid`.

For lower-level engine code, the direct API remains available:

```elixir
handlers = %{
  "https://w3id.org/ash-pplan#AuthorizePayment" => MyApp.AuthorizePaymentStep,
  "https://w3id.org/ash-pplan#RenewSubscription" => MyApp.RenewSubscriptionStep
}

{{:ok, result}, receipt} =
  AshPPlan.execute(
    "https://w3id.org/ash-pplan#SubscriptionRenewal",
    handlers,
    %{subscription_id: "sub_123"},
    %{},
    run_id: "renewal-123"
  )
```

The compiler refuses malformed graphs, duplicate steps, dangling predecessors, cycles, missing
handlers, invalid handlers, and unbounded terminal fan-out before Reactor execution begins. P-PLAN
precedence is represented as real Reactor result dependencies.

Admission also runs POWL separability first when a candidate explicitly carries a POWL model
(`formalism: :powl`, or a `plan:` key holding a `%POWL.Node{}`): `Compiler.compile_spec/2` normalizes
and admits through `AshPPlan.POWL.Verifier`/`AshPPlan.POWL.Project`; steps-only candidates take the
existing non-POWL path. `docs/powl-extension.md` describes the POWL 2.0 Spark extension
(`AshPPlan.POWL.Extension`, `AshPPlan.Steps.ReversibleHandler`) that `CHANGELOG.md` lists as the
26.12.1 highlight.

## Extensibility

Adapters and capability families are host configuration, not forks: `config :ash_pplan,
:extra_adapters` merges additional adapter modules into `AshPPlan.Reactor.adapters/0`, and `config
:ash_pplan, :extra_capability_families` extends the shipped capability set (`AshPPlan.Config`). The
built-in adapter table in `lib/ash_pplan/reactor.ex` is `reactor_file`, `reactor_req`,
`reactor_process`, `ash_reactor`, `bb_reactor`, `local` and `durable`; there is no `:ultracode`
entry, so a binding with `adapter: :ultracode` must register its own adapter or migrate.
`AshPPlan.Reactor.Middleware.Observation` observes every step of a run: per-step telemetry events,
OpenTelemetry spans and `AshPPlan.ProcessEvidence` events, plus a run-level event carrying the
`ExecutionReceipt` and its PROV-O N-Triples.

## Durable ledger engine

`AshPPlan.Reactor.Durable.*` runs a workflow model as a durable ledger. Design derived from
mbuhot/magma (MIT per its mix.exs); re-implemented, with no dependency on magma. See `docs/NOTICE.md`.

```elixir
{:ok, store} = AshPPlan.Reactor.Durable.Store.Ets.start_link([])

{:ok, run} =
  AshPPlan.Reactor.Durable.Engine.start(store, %{
    id: "renewal-123",
    model: model,
    bindings: bindings,
    inputs: %{subscription_id: "sub_123"},
    context: %{},
    parent: nil
  })

AshPPlan.Reactor.Durable.Engine.attempt(store, run.id)
# {:completed, result} | {:parked, :waiting | :polling} | {:failed, error} | {:rolled_back, status}
# | {:refused, reason} | :taken | :ended | :not_found

{:ok, _signal} = AshPPlan.Reactor.Durable.Engine.signal(store, run.id, "approved", %{by: "ops"})
AshPPlan.Reactor.Durable.Engine.attempt(store, run.id)
```

Parts (all under `lib/ash_pplan/reactor/durable/`):

- `Engine`: `start/3` (idempotent by run id), `attempt/3` (claim with lease, replay, guarded status
  transitions), `signal/5`, `wake/3`, `cancel/3`, `runnable?/4`, `runnable/3` (trailing `opts`
  optional on each).
- `Run`: rebuilds the Reactor from the record's model and bindings, wraps every step in
  `Checkpointed`, and runs it.
- `Unwind`: newest-first undo of checkpointed steps on cancel or failure.
- `Steps.Await`, `Steps.Poll`, `Steps.Dispatch`: signal wait, poll-until, and child-workflow steps.
  Options are data (integers, atoms, `{m, f, args}`), not closures.
- `Store`: the persistence behaviour. `Store.Ets` is the reference implementation: single node and
  non-persistent, so a node restart loses runs. `Store.Dets` and `Store.Wal` also ship; a new backend
  implements the same behaviour and passes the generated store-conformance suite
  (`bin/manufacture-store-conformance`) before it is used (`AGENTS.md`).
- `Testing`: `drain/2`, `tape/2`, `recorded/3`, `age_deadline/4` and signal helpers for
  deterministic tests with a test clock.

Replay semantics: an attempt re-runs the plan; a step with a recorded checkpoint is replayed through
its implementation so it lands on the undo stack, and its recorded output is used instead of
re-executing the effect. A parked deadline is never recomputed. A terminal run is never re-run.

Delivery boundary: the engine is at-least-once. A crash between running a step's effect and
recording its checkpoint re-runs the effect on the next attempt. Before every effect the wrapper
checkpoints a deterministic intent token (`context.durable_intent_token`,
`AshPPlan.Reactor.Durable.Key.intent_id/2`): on the replay it is adopted unchanged, so a step that
derives its external idempotency key from the token dedupes at the external system and the duplicate
window closes for token-using steps. Steps that ignore the token remain at-least-once in that
window: the boundary is the checkpoint record, and the token is a hook for the step's own
idempotency, not a replacement for it.

Nesting composites (group, around, recurse, compose) must not contain durable steps; the verifier
refuses them. `PolicyDriver`, `Counterfactual` and `Migration` select, replay or map structure only;
none grants DO authority (ceiling `:construct`). In `ontology.ttl`, `ap:projection-persistent-continuation`
(order 9) projects `ap:PersistentContinuation` onto `AshPPlan.Reactor.Durable` (primitive "durable
ledger checkpoint store", owner "durable", status "reuse"). That projection targets the durable
ledger, not a shipped default: the non-persistent ETS store alone does not close it, and persistence
rides the DETS or WAL store or a host backend implementing the `Store` behaviour.

## Planning artifacts

The repository distinguishes planning for constructing ash_pplan from planning for using ash_pplan
downstream (`planning/README.md`):

- `planning/archive/ash_pplan_v26_9_6.hddl`: release/construction hierarchy (archived v26.9.6).
- `planning/archive/ash_pplan_v26_9_7.hddl`: semantic execution hierarchy (archived v26.9.7).
- `planning/ash_pplan_control_plane.hddl`: HDDL ownership composition across policy, lifecycle,
  Reactor and observation.
- `planning/ash_pplan_construction.fond.pddl`: nondeterministic construction/qualification outcomes.
- `planning/ash_pplan_downstream.fond.pddl`: downstream policy example with retry/refusal outcomes.

HDDL decomposes intent; FOND controls nondeterministic choices; Ash validates application
actions/resource transitions; Reactor executes the graph; receipts observe consequences.

## Control-plane evidence export

`AshPPlan.FrontierEvidence.from_control_plane/3` is a deterministic FrontierEvidence v1 projection
of control-plane data: it takes already-resolved control-plane descriptors and FOND validation
results and emits a schema-`frontier-evidence/v1`, content-addressed (`ni:///sha-512;` `artifact_hash`)
evidence envelope carrying a `CONSTRUCT` authority ceiling, for a downstream admission court. The
adapter refuses nothing and actuates nothing: no Ash action, lifecycle transition, Oban
job scheduling, Reactor execution, or durable run attempt.

Execution-side evidence rides the same boundary: `AshPPlan.ProcessEvidence` converts an
`AshPPlan.ExecutionReceipt` and its subject into task-level events (`task_attempted`,
`task_succeeded`, `task_failed`) and exports pure OCEL 2.0 JSON. When the `ex4pm`/`ash_ex4pm`
dev/test dependencies are present, the `ProcessEvidence.AshEx4pm` adapter validates and ingests the
same events through the `Ex4pm` envelope API. It observes and emits only; it grants no authority.

## Release evidence

```bash
$ ./bin/receipt
```

A release receipt binds the exact Git head plus semantic/manufactured source identities. It is
evidence, not authority: it publishes, tags and approves nothing.

## Canonical case studies

The case studies under `docs/case-studies/` (`order-to-cash.md`, `procure-to-pay.md`,
`finance-transformation.md`, `comparison.md`, `roi-model.md`) are the canonical worked examples of
this contract. Honesty rule: every figure in them cites its receipt under `docs/case-studies/receipts/`;
each case study is reproducible with `bin/case-study` (see `docs/case-studies/REPRODUCE.md`).

Further reading: `docs/README.md` (documentation index), `docs/diataxis/README.md` (Diataxis map),
`docs/architecture.md`, `docs/PACKAGE-BOUNDARY.md`, `docs/semantic-execution.md`, and the
working-backwards press releases for v26.9.6/v26.9.7 under `docs/archive/`.

## Upstream ontologies and the GCP lifecycle simulation

ash_pplan does not maintain a private P-PLAN. The canonical P-PLAN 1.3 (archived from
`vocab.linkeddata.es`, CC-BY-4.0, Garijo/Gil) and PROV-O (`w3.org`) are vendored under `priv/vendor/`.
The court `test/courts/pplan_upstream_court_test.exs` pins the vendored files to the canonical
distributions and refuses any `p-plan:` or `prov:` term used in `ontology.ttl` that is not declared
upstream. See `docs/ontology-only-authoring.md` for the authoring-law consequence.

`test/support/marketplace_sim/` simulates the GCP Marketplace lifecycle in-process: a Google-side
ProcurementApi (13-event entitlement state fold) and Pubsub (ordered per-topic fan-out, duplicate
delivery), and vendor-side Portal (JWT signup tokens), MeteringServer (dedup and half-open-window
usage aggregation) and Billing (EDP committed-spend drawdown over ETS). Each participant is a real
GenServer (Billing: real shared ETS) driven by courts under Chicago rules. The full 8-step lifecycle
plan is `test/support/marketplace_sim/lifecycle_plan.ttl`. See `docs/gcp-lifecycle-simulation.md`.

## Simulation and dashboard surfaces

- Marketplace sim courts: `test/marketplace_sim/metering_billing_court_test.exs` and
  `test/support/marketplace_sim/pubsub_portal_court_test.exs`.
- Lifecycle plan structural and execution court: `test/courts/gcp_lifecycle_plan_court_test.exs`.
- Petal web dashboard: GCP lifecycle explorer (`/`) and real-time fleet dashboard (`/dashboard`,
  real durable runs and telemetry): `bin/dashboard --port 4100`; sources in
  `test/support/marketplace_sim/web/`.
- COP playground (live run/step view over the durable ledger): `bin/playground` (default port
  4200); sources in `test/support/playground/`. Status per the tree: in development, not part of
  the stable public surface.
- Protocol court: TLA+, Stateright and Elixir transition surfaces rendered from one protocol-court
  pack ontology; manufacture with `bin/manufacture-protocol-court`, gate with
  `test/durable/protocol_court_test.exs`.
- Pack-inventory court (`ggen.toml` against on-disk packs): `test/courts/pack_inventory_court_test.exs` (absent/retired on disk; deleted in `1993d43`).
- Realization-adapter court: `test/courts/realization_adapter_court_test.exs`.
- Catalog-execution court: `test/courts/catalog_execution_court_test.exs`.
- Runtime contract courts: zero-row cross-contract courts over the SPARQL queries in
  `priv/ash-pplan-runtime-overlay/queries/` (48 `.rq` files: `git ls-tree -r --name-only HEAD |
  grep -cE '^priv/ash-pplan-runtime-overlay/queries/.*\.rq$'`); runner `bin/runtime-contract-courts`,
  also `test/durable/runtime_contract_court_test.exs`.
- P-PLAN upstream court: `test/courts/pplan_upstream_court_test.exs`.
- Claims benchmark: `bench/claims_bench.exs`, archived baseline `bench/archive/CLAIMS-BASELINE-2026-11-07.md`; live v26.12.18 Planlaw `0x0316` 2-pass summary in `bench/BASELINES-CANONICAL.md`.
- Chaos courts: `test/durable/chaos/replay_fence_test.exs` and `test/durable/store_triod_test.exs`.

## Repository status

| Field | Value | How it was derived |
|---|---|---|
| Release version | `26.12.29` | `mix.exs` `@version` |
| Standing target | `PARTIAL_ALIVE` (pending exact-head CI; `ga_eligible = false`) | Pending human push (`SAC_MANUAL_PUSH_ACK=1`, `0xE541`) and exact-head CI; local runs never grant `ALIVE` |
| Branch | `main` | `git branch --show-current`; remote `https://github.com/seanchatmangpt/ash_pplan.git` |
| Source files (`lib/` + `test/`) | `261` `.ex` + `160` `.exs` (`2026-12-29` committed `HEAD` baseline) | `find lib test -name '*.ex'`, `find lib test -name '*.exs'` (before the uncommitted Knowledge Hook wave) |
| Test modules | `153` `*_test.exs` files (`2026-12-29` committed `HEAD` baseline) | `find test -name '*_test.exs' \| wc -l` (before the uncommitted Knowledge Hook wave) |
| Turtle ontologies | `191` `.ttl` files (`0` blank nodes; `2026-12-29` committed `HEAD` baseline) | `./scripts/audit_blank_nodes.sh` (`0xE880`, before the uncommitted Knowledge Hook wave) |
| Last updated | `2026-12-29` | `v26.12.29` local audit of committed `HEAD` (counts exclude the uncommitted Knowledge Hook wave; exact-head CI required for `ALIVE`) |

## Operational Limits (Phase 0)

- **Darwin durability (`:apfs_fsync_only_0xe308`):** On macOS/APFS, `Store.Wal` durability is limited to `fsync` semantics (`:apfs_fsync_only_0xe308`). Because POSIX `fsync` on APFS does not guarantee physical flush across power loss without `F_FULLFSYNC`, do not treat local Darwin runs as full power-loss durability evidence.
- **Supervision gap (`Store.Wal.open/1`, no top-level `application.ex`):** `ash_pplan` ships no top-level OTP `application.ex` supervision tree. `Store.Wal.open/1` spawns an unsupervised `Writer` process; host applications must supervise or explicitly manage the lifecycle of WAL writers (and `AshPPlan.Scheduler`) in their own supervision trees.

<!-- v26.12.29 audit: 2026-12-29 -->
