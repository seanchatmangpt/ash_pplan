defmodule AshPPlan.Reactor.Adapters.AshReactor do
  @moduledoc "Adapter for Ash domain-action operations (Ash.Reactor)."
  @behaviour AshPPlan.Reactor.Adapter

  alias AshPPlan.Reactor.Steps

  @table %{
    domain_create: {Steps.DomainAction, [kind: :create]},
    domain_read: {Steps.DomainAction, [kind: :read]},
    domain_update: {Steps.DomainAction, [kind: :update]},
    domain_destroy: {Steps.DomainAction, [kind: :destroy]},
    domain_action: {Steps.DomainAction, [kind: :action]}
  }

  @impl true
  def id, do: :ash_reactor
  @impl true
  def available?, do: Code.ensure_loaded?(Ash.Reactor)
  @impl true
  def ops, do: Map.keys(@table)
  @impl true
  def step(op, options), do: AshPPlan.Reactor.Adapter.resolve(__MODULE__, @table, op, options)
end

defmodule AshPPlan.Reactor.Adapters.BbReactor do
  @moduledoc """
  Adapter for robot actuation and state/event awaiting via `bb_reactor`
  (`BB.Reactor.Step.Command`, `WaitForState`, `WaitForEvent`).

  `Actuator.Command` -> `:actuator_command`, `State.Await` -> `:state_await`,
  `Event.Await` -> `:event_await`. `available?/0` is false when `bb_reactor`
  is absent and `step/2` then returns a typed `:unsupported` error.
  """
  @behaviour AshPPlan.Reactor.Adapter

  @table %{
    actuator_command: {BB.Reactor.Step.Command, []},
    state_await: {BB.Reactor.Step.WaitForState, []},
    event_await: {BB.Reactor.Step.WaitForEvent, []}
  }

  @impl true
  def id, do: :bb_reactor
  @impl true
  def available?, do: Code.ensure_loaded?(BB.Reactor.Step.Command)
  @impl true
  def ops, do: Map.keys(@table)
  @impl true
  def step(op, options), do: AshPPlan.Reactor.Adapter.resolve(__MODULE__, @table, op, options)
end

defmodule AshPPlan.Reactor.Adapters.ReactorProcess do
  @moduledoc """
  Adapter for supervised-process operations via `reactor_process`.

  `reactor_process` is a dev/test-only vendored dependency, so `available?/0`
  is false when the module is absent and `step/2` then returns a typed
  `:unsupported` error instead of crashing. Pass `available?: false` in the
  options to simulate absence.
  """
  @behaviour AshPPlan.Reactor.Adapter

  @table %{
    process_start: {Reactor.Process.Step.StartChild, []},
    process_count: {Reactor.Process.Step.CountChildren, []},
    process_terminate: {Reactor.Process.Step.TerminateChild, []}
  }

  @impl true
  def id, do: :reactor_process
  @impl true
  def available?, do: Code.ensure_loaded?(Reactor.Process.Step.StartChild)
  @impl true
  def ops, do: Map.keys(@table)
  @impl true
  def step(op, options), do: AshPPlan.Reactor.Adapter.resolve(__MODULE__, @table, op, options)
end

defmodule AshPPlan.Reactor.Adapters.Local do
  @moduledoc "Adapter for in-repo step modules (event/state/actuation/scheduling/durability/observation/A2A)."
  @behaviour AshPPlan.Reactor.Adapter

  alias AshPPlan.Reactor.Durable.Clock
  alias AshPPlan.Reactor.Steps

  @table %{
    event_await: {Steps.Await, [mode: :await]},
    state_await: {Steps.Await, [mode: :await]},
    state_observe: {Steps.Await, [mode: :observe]},
    actuation_command: {Steps.Command, []},
    actuation_actuate: {Steps.Actuate, []},
    distributed_propose: {Steps.Propose, []},
    observation_telemetry: {Steps.Telemetry, []},
    # A local wakeup is a clock-gated await: the step polls the injectable
    # `Durable.Clock` and halts (`:pending`) until the clock reaches the
    # `wake_at` argument, then succeeds. The pack ontology realizes
    # Scheduling.Wakeup on adapter "local", so the honest in-process binding is
    # halt-and-resume against the shared injectable clock -- no durable ledger
    # is required for the wakeup itself (a durable variant additionally exists
    # in Adapters.Durable as a deadline-parked Poll).
    scheduling_wakeup: {Steps.Await, [probe: {__MODULE__, :wake_due, [:wake_at]}]},
    # A local checkpoint validates and normalizes the `continuation` argument,
    # returning it as the step output. Persistence is the enclosing runtime's
    # job: in a durable run the engine checkpoints every step output to the
    # ledger, so this output IS the checkpoint; in plain Reactor it surfaces in
    # the step results. An absent continuation is a typed error, not a fake.
    durability_checkpoint: {Steps.Await, [probe: {__MODULE__, :continuation, [:continuation]}]}
  }

  @impl true
  def id, do: :local
  @impl true
  def available?, do: true
  @impl true
  def ops, do: Map.keys(@table)
  @impl true
  def step(op, options), do: AshPPlan.Reactor.Adapter.resolve(__MODULE__, @table, op, options)

  @doc """
  Wakeup probe: `:pending` until the (injectable) clock reaches `arguments[key]`,
  then `{:ok, at}`. A non-`DateTime` instant is a typed error.
  """
  @spec wake_due(map(), atom()) :: {:ok, DateTime.t()} | :pending | {:error, term()}
  def wake_due(arguments, key) do
    case Map.get(arguments, key) do
      %DateTime{} = at ->
        if DateTime.compare(Clock.now(), at) == :lt, do: :pending, else: {:ok, at}

      nil ->
        {:error, {:missing_argument, key}}

      other ->
        {:error, {:invalid_wakeup_instant, other}}
    end
  end

  @doc """
  Checkpoint probe: validates that a `continuation` argument is present and
  answers `{:ok, value}`; the value becomes the step output (the checkpoint).
  """
  @spec continuation(map(), atom()) :: {:ok, term()} | {:error, term()}
  def continuation(arguments, key) do
    case Map.get(arguments, key) do
      nil -> {:error, {:missing_argument, key}}
      value -> {:ok, value}
    end
  end
end

defmodule AshPPlan.Reactor.Adapters.Durable do
  @moduledoc """
  Adapter for the native durable engine (`AshPPlan.Reactor.Durable.*`).

  Operations: `human_approve`, `event_await`, `actuation_publish` -> `Durable.Steps.Await` (park until a signal
  arrives), `state_await` -> `Durable.Steps.Poll` (re-check on an interval),
  `schedule_deferred` / `scheduling_deferred` -> `Poll` with a clock-reached `until`, and
  `workflow_dispatch` -> `Durable.Steps.Dispatch` (run a child workflow as its own durable run).

  Step options are data (ints, atoms, `{m, f, args}`). The defaults here are MFAs into this
  module: the signal a wait listens for is the step's own label, `state_await` is satisfied by a
  truthy `:ready` argument, and a deferred step is due once the clock reaches its `:not_before`
  argument (a `DateTime`; absent means due now). Realizations override `signal`, `until`, `every`
  and `timeout` through `stepOptions`. Nothing here grants DO authority.
  """
  @behaviour AshPPlan.Reactor.Adapter

  alias AshPPlan.Reactor.Durable.{Clock, Key}
  alias AshPPlan.Reactor.Durable.Steps

  @await [signal: {__MODULE__, :step_signal, []}]
  @state [until: {__MODULE__, :argument_until, [:ready]}, every: 1_000]
  @deferred [until: {__MODULE__, :clock_reached, [:not_before]}, every: 1_000]

  @table %{
    human_approve: {Steps.Await, @await},
    # Actuation.Publish is parked, never executed: the durable adapter holds the step on its
    # own signal (the step label) until the grant arrives. No publish side effect lives here;
    # a provider binding is a realization, never DO authority.
    actuation_publish: {Steps.Await, @await},
    event_await: {Steps.Await, @await},
    state_await: {Steps.Poll, @state},
    schedule_deferred: {Steps.Poll, @deferred},
    scheduling_deferred: {Steps.Poll, @deferred},
    # A wakeup is the timed sibling of a deferred: park a poll waiter until the
    # (injectable) clock reaches the `wake_at` argument (absent means due now),
    # then resume. Same lawful parking machinery as `scheduling_deferred`; the
    # local adapter carries the in-process analog against the shared clock.
    scheduling_wakeup:
      {Steps.Poll, [until: {__MODULE__, :clock_reached, [:wake_at]}, every: 1_000]},
    workflow_dispatch: {Steps.Dispatch, []}
  }

  @impl true
  def id, do: :durable
  @impl true
  def available?, do: true
  @impl true
  def ops, do: Map.keys(@table)
  @impl true
  def step(op, options), do: AshPPlan.Reactor.Adapter.resolve(__MODULE__, @table, op, options)

  @doc "Default signal name: the label of the running step."
  @spec step_signal(map(), map()) :: String.t()
  def step_signal(_arguments, context), do: Key.label(context.current_step.name)

  @doc "Satisfied when `arguments[key]` is truthy."
  @spec argument_until(map(), map(), atom()) :: {:ok, term()} | :not_yet
  def argument_until(arguments, _context, key) do
    case Map.get(arguments, key) do
      v when v in [nil, false] -> :not_yet
      v -> {:ok, v}
    end
  end

  @doc "Satisfied once the (injectable) clock reaches `arguments[key]`; absent means due."
  @spec clock_reached(map(), map(), atom()) :: {:ok, DateTime.t()} | :not_yet
  def clock_reached(arguments, _context, key) do
    now = Clock.now()

    case Map.get(arguments, key) do
      nil -> {:ok, now}
      %DateTime{} = at -> if DateTime.compare(now, at) == :lt, do: :not_yet, else: {:ok, now}
    end
  end
end
