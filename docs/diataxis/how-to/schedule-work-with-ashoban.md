# How to schedule delayed work with AshPPlan.Scheduler

`AshPPlan.Scheduler` is a supervised `GenServer` over `Process.send_after/3`. It
dispatches a job after a delay. It has no queue, database, or retry engine. The file
name keeps its old path for link stability; the Oban-based API it once described has
been removed.

## Supervise it

Add the child spec to your supervision tree. `:name` defaults to
`AshPPlan.Scheduler`.

```elixir
children = [
  {AshPPlan.Scheduler, []},
  # or a second, differently named instance:
  # {AshPPlan.Scheduler, name: MyApp.Timers}
]

Supervisor.start_link(children, strategy: :one_for_one)
```

`start_link(name: nil)` starts an unregistered instance. Pass its pid via `server:`
when scheduling (this is what the tests do).

## Schedule a job

`schedule(job, delay_ms, opts)` returns `{:ok, id}`. `opts[:server]` selects the
instance (pid or registered name). A job is one of three shapes.

```elixir
alias AshPPlan.Scheduler

# 1. Deliver a message to a pid or registered name
{:ok, id} = Scheduler.schedule({:send, self(), :tick}, 500)

# 2. Apply {module, function, args} in a fresh unlinked task
{:ok, _} = Scheduler.schedule({MyApp.Jobs, :sweep, [:daily]}, 60_000)

# 3. Call a zero-arity function in a fresh unlinked task
{:ok, _} = Scheduler.schedule(fn -> MyApp.Jobs.sweep(:daily) end, 1_000)
```

## Cancel and inspect

```elixir
Scheduler.pending()          # sorted ids of jobs not yet fired
Scheduler.cancel(id)         # :ok
Scheduler.cancel(id)         # {:error, :not_found} (already cancelled or fired)
```

Both accept a server as the first argument: `Scheduler.cancel(server, id)`,
`Scheduler.pending(server)`.

## Refusals

Bad input returns a typed error rather than raising:

- `{:error, %{reason: :invalid_scheduler_job, job: job}}` for an unrecognized job shape
  (including `{:send, target, _}` where target is not a pid or atom).
- `{:error, %{reason: :invalid_scheduler_delay, delay_ms: delay_ms}}` for a negative or
  non-integer delay.

## Restart semantics

Jobs live in the scheduler process's memory. If the scheduler crashes and its
supervisor restarts it, all pending jobs are lost and ids restart at 1. A job that has
already fired is not repeated. Tasks started by `{m, f, a}` and function jobs are
unlinked, so a crashing job does not take the scheduler down and is not retried.

For work that must survive a restart, record the continuation in the durable engine
(`AshPPlan.Reactor.Durable`) and re-`schedule/3` from your own recovery path after the
scheduler comes back up. Supervision owns restarts; the scheduler does not.

## Verified by

`test/scheduler_test.exs` covers message delivery, cancel and double-cancel, mfa and fun
jobs, and the two typed refusals, plus the moduledoc doctest.

## See Also

- [Execute a plan](execute-a-plan.md)
- [Durable engine tutorial](../tutorials/durable-engine-tutorial.md)

<!-- v26.12.18 audit: 2026-12-18 -->
