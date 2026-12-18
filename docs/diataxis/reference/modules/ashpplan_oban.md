# AshPPlan.Scheduler (namespace group)

Reference for `AshPPlan.Scheduler` (1 module, 5 public functions). It replaces the removed
`AshPPlan.Oban` module.

## `AshPPlan.Scheduler`

Source: [lib/ash_pplan/scheduler.ex](../../../../lib/ash_pplan/scheduler.ex)

Pure OTP delayed-job dispatch: a supervised `GenServer` over `Process.send_after/3`. Jobs are held
in memory and do not survive a scheduler restart. No queue, database or retry engine is involved;
supervision owns restarts. Callers needing restart-survival record the continuation in
`AshPPlan.Reactor.Durable` and re-`schedule/3` from their own recovery path.

### Job forms

| Job | Dispatch |
|---|---|
| `{:send, pid_or_name, message}` | `send/2` the message to the process |
| `{module, function, args}` | `apply/3` in a fresh unlinked task |
| zero-arity function | called in a fresh unlinked task |

### Public functions

| Signature | Description |
|---|---|
| `child_spec(opts)` | Permanent worker spec; `:name` defaults to `AshPPlan.Scheduler` |
| `start_link(opts \\ [])` | Starts the scheduler; `name: nil` starts it unregistered |
| `schedule(job, delay_ms, opts \\ [])` | Returns `{:ok, id}`; option `:server` selects the scheduler |
| `cancel(server \\ AshPPlan.Scheduler, id)` | `:ok`, or `{:error, :not_found}` if already fired |
| `pending(server \\ AshPPlan.Scheduler)` | Sorted ids of jobs still pending |

### Typed refusals from `schedule/3`

| Reason | Cause |
|---|---|
| `:invalid_scheduler_job` | job matches none of the three job forms |
| `:invalid_scheduler_delay` | `delay_ms` is not a non-negative integer |

### Types

`job` and `id` (`pos_integer()`).

## See Also

[Module reference index](./README.md)

<!-- v26.12.18 audit: 2026-12-18 -->
