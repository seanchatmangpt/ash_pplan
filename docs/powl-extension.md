# powl-extension

Operator guide for `AshPPlan.POWL.Extension`, a `Spark.Dsl.Extension` that adds a `powl`
section to Reactor modules. It checks POWL 2.0 separability and Saga reversibility at
compile time.

## Attaching the extension

```elixir
defmodule MyApp.OrderFulfillmentReactor do
  use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]

  powl do
    kind :choice_graph
    reversible? true

    edge :start, :validate
    edge :validate, :charge_card, guard: :valid
    edge :validate, :reject_order, guard: :invalid
    edge :charge_card, :end
    edge :reject_order, :end
  end

  # input / step / switch declarations ...
end
```

The extension registers one transformer (`AshPPlan.POWL.Transformers.GenerateModel`) and two
verifiers (`VerifySeparability`, `VerifySagaCompleteness`). The transformer runs before
`Reactor.Dsl.Transformer` and after `Ash.Reactor.Dsl.ActionTransformer` and
`Ash.Reactor.Dsl.MiddlewareTransformer`.

When the `[:reactor]` section declares no steps, the checks fall back to `[:workflow]`
entities (AshPPlan workflow modules).

## The `powl` section

Options:

| option | type | default | meaning |
|---|---|---|---|
| `kind` | `:partial_order \| :choice_graph \| :loop` | `:partial_order` | POWL operator |
| `reversible?` | boolean | `false` | enforce Saga undo rules (see below) |
| `allow_async?` | boolean | `true` | when `false`, steps must be `async?: false` |
| `start_node` | atom | `:start` | start sentinel for `:choice_graph` |
| `end_node` | atom | `:end` | end sentinel for `:choice_graph` |
| `do_branch` | atom | none | body step for `:loop` |
| `redo_branch` | atom, `nil` or `:tau` | none | retry step for `:loop` |
| `silent_steps` | list of atoms | `[]` | steps treated as silent tau transitions |

Entities:

- `edge from, to` with optional `guard` (any term) and `kind` (`:causal` or `:choice`).
- `transition name` with optional `label` (atom; `:tau` marks a silent step),
  `compensated_by` (atom or string) and `side_effect?` (boolean).

Steps named in `transition` that match no declared step are rejected:
`POWL transition ... does not match any declared step.` Steps labelled `:tau` are merged
into `silent_steps`.

## Separability rules by kind

Cross-kind rules:

- `Step name ... is declared N times; POWL nodes must be distinct.`
- With `allow_async? false`: `Step ... must set async?: false when powl.allow_async? is
  false.` Every `switch` must set `allow_async? false`:
  `POWL 2.0 exclusive routing requires allow_async? false on switch ...`.
- A `compose` child that also uses the extension is checked recursively:
  `Composed subnet ... violates POWL 2.0 separability (N error(s)).`
- A top-level `recurse` step is rejected in `:partial_order` and `:choice_graph`:
  `Top-level recurse step ... cannot appear directly in ...; encapsulate in compose or set
  powl.kind :loop.`

### `:partial_order`

- At least one step (`requires at least one step transition`).
- Sentinels may not appear in edges:
  `Choice Graph sentinels ... are forbidden in :partial_order edges`.
- Edges must reference declared steps:
  `Partial Order edge ... references an undeclared step.`
- No self loops (`violates irreflexivity`) and no duplicates
  (`Duplicate Partial Order edge`).
- Reactor data dependencies (`result(:dep)`, `wait_for`) join the graph. The union must be
  strictly acyclic: `must be strictly acyclic; cycle detected: ...`.

### `:choice_graph`

- At least one step and at least one `edge`.
- `start_node` and `end_node` must differ and must not collide with step names.
- No edges out of the end sentinel or into the start sentinel.
- A direct `start -> end` edge is forbidden; model a silent skip with an explicit `:tau`
  step.
- Edges must reference declared nodes; no self loops (use `kind :loop`); no duplicate
  `{from, to, guard}`.
- Strictly acyclic (`Model retry/reject loops with kind :loop`).
- Every node must be reachable from the start (`unreachable from ...`) and reach the end
  (`deadlock/sink node(s) with no path to ...`).
- Every `switch` must declare a non-empty `default` branch:
  `Choice Graph switch ... must declare a non-empty default branch`.

### `:loop`

- At least one step or `recurse`.
- Declare `do_branch`, or include a `recurse` step. A `do_branch` must name a declared step.
- `redo_branch` (unless `nil` or `:tau`) must differ from `do_branch` and name a declared
  step.
- Each `recurse` step needs an `exit_condition` and a positive integer `max_iterations`.
- A real `redo_branch` with no edges is rejected: it requires a forward edge
  `do -> redo` and a back edge `redo -> do`.
- Edges must reference declared steps; self loops are forbidden. The only permitted cycle
  is `redo_branch -> do_branch`; any other cycle is
  `an unstructured cycle outside (redo_branch -> do_branch)`.

## Saga rules

Always on, regardless of `reversible?`:

- `authorize?: false` on any step is refused (AshPPlan/FMAM authorization quarantine).
- A transition or workflow step cannot be `compensated_by` itself. A workflow step's
  atom `compensated_by` must name a declared workflow step, and a string must not be empty.

With `reversible? true`, for Reactor steps:

- Mutating Ash.Reactor steps (`action`, `create`, `update`, `destroy`, `bulk_*`) need
  `undo :always`, or `undo :outside_transaction` when not inside a `transaction`. Inside a
  transaction `:outside_transaction` is refused because it is never undone.
- They also need a valid `undo_action`; if the resource is compiled, the action must exist.
- A mutating Ash step cannot be marked silent: `cannot be marked as a silent :tau step to
  bypass Saga rollback.`
- Read-like and structural steps (`read`, `read_one`, `load`, `change`, `debug`, `template`,
  `collect`, `flunk`, `switch`, `group`, `around`, `map`, `transaction`) are exempt.
- Plain steps need an undo, unless annotated silent:
  - no `impl`: an inline `undo` that is a function or `{m, f, a}`, otherwise
    `is missing an undo handler`.
  - anonymous function steps: an `undo` function.
  - `AshPPlan.Steps.ReversibleHandler`: a non-nil `:inverse` option.
  - other step modules: `Reactor.Step` `undo/4` (checked via `can?(step, :undo)` when the
    module exports `can?/2`).
- `compose`: `support_undo?: false` is refused. The child reactor must itself be reversible:
  `whose powl.reversible? is false` if it uses the extension, otherwise it is checked as if
  `reversible? true`.
- `recurse`: the child reactor is checked the same way.

With `reversible? true`, for `[:workflow]` steps: a mutating step must declare
`compensated_by` (on the step or its `transition`). A step is mutating when `side_effect?`
says so, or by default when its kind is `actuate`, `domain_action` or `command`.

### Silent steps

A step is silent when listed in `silent_steps`, or its transition has `label :tau` or
`side_effect? false`. A transition with `side_effect? true` is never silent.

## ReversibleHandler and the `:inverse` wiring

`AshPPlan.Steps.ReversibleHandler` pairs a `:forward` handler with an optional `:inverse`.
`can?(step, :undo)` is true only when a non-nil `:inverse` is present. Undo with no inverse
returns `{:error, {:missing_undo_handler, step_iri}}`. A raising inverse returns
`{:error, {:undo_raised, exception}}`. The inverse receives `:__forward_result__` in its
arguments, except for `Reactor.Step` modules exporting `undo/4`, which receive the value as
the first argument. Optional `:retry_predicate` and `:max_retries` bound retries.

`AshPPlan.Compiler` wires this: a plan step with an `:inverse` IRI is built with
`ReversibleHandler` (`forward:`, `inverse:`, `step_iri:`) and `async?` defaulting to
`false`. Before building, the inverse must be a binary distinct from the step IRI, be
present in `handlers`, and be a valid handler. Otherwise the plan is refused with
`:missing_inverse_handler` (or `:invalid_handlers`). Steps with no inverse keep the
caller's handler unchanged.

## AshPPlan.POWL.Info

| function | returns |
|---|---|
| `model(module_or_dsl_state)` | `{:ok, %AshPPlan.POWL.Dsl.Model{}}` or `:error` |
| `powl_kind(target)` | `:partial_order \| :choice_graph \| :loop` |
| `powl_reversible?(target)` | boolean |
| `violations(target)` | `[Spark.Error.DslError.t()]` from both verifiers |

`model/1` returns the model persisted by the transformer under `:powl_model`. `powl_kind/1`
and `powl_reversible?/1` fall back to the raw section options when no model is persisted.
`target` is a compiled module (which must export `spark_dsl_config/0`) or a `dsl_state`
map. The `Model` struct carries `module`, `kind`, `reversible?`, `allow_async?`,
`start_node`, `end_node`, `do_branch`, `redo_branch`, `silent_steps`, `step_names`, `edges`
and `transitions`.

## Known behaviours

- Reactor 1.0.8 runs `undo` oldest-first on failure (`deps/reactor` `executor.ex:281`, as
  cited in the task brief; not re-read for this document).
- `fully_reversible?: true` is required at run time for post-success undo, for example
  `Reactor.run(reactor, inputs, context, fully_reversible?: true)`. The repository tests
  that exercise undo pass it. `reversible? true` in the `powl` section is a compile-time
  check only and does not set it.
- The verifiers run twice: inside the transformer (so a violation fails before
  `Reactor.Dsl.Transformer` plans the reactor) and again as post-compile Spark verifiers.
- With several violations, the error message is
  `POWL 2.0 separability verification failed (N violation(s)):` or
  `POWL 2.0 Saga completeness verification failed (N violation(s)):`, followed by a
  numbered list.
- Child reactors are resolved with `Code.ensure_compiled`. A child that cannot be compiled
  is skipped by the separability check. In the Saga check, a failed step-module compile is
  reported, while a failed child-reactor compile is skipped.

## See Also

- `lib/ash_pplan/powl/dsl.ex`
- `lib/ash_pplan/powl/extension.ex`
- `lib/ash_pplan/powl/dsl/check.ex`
- `lib/ash_pplan/powl/verifiers/verify_separability.ex`
- `lib/ash_pplan/powl/verifiers/verify_saga_completeness.ex`
- `lib/ash_pplan/steps/reversible_handler.ex`
- `lib/ash_pplan/compiler.ex`

<!-- v26.12.18 audit: 2026-12-18 -->
