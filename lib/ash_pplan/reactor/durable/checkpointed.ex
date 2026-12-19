defmodule AshPPlan.Reactor.Durable.Checkpointed do
  @moduledoc """
  The step implementation every durable step is wrapped in.

  A recorded output comes back from `run/3` (not from a guard): Reactor keeps a guard-skipped
  step off its undo stack, so a replayed value returned that way could never be taken back.
  Replaying through the impl makes it an ordinary success that lands on the undo stack.

  The step about to run is put in the context as `:durable_step`, which is how a recording or
  halting step tells that it is the outer plan's own rather than a child of a nesting composite.
  A step that returns steps is planning and holds no checkpoint; its children are decorated.

  Design derived from mbuhot/magma (MIT per its mix.exs), re-implemented.

  ## Intent token (delivery boundary, P3)

  Before the inner step runs, the wrapper writes a `$intent` checkpoint row
  (first-writer-wins via the store's insert-or-adopt `record/6`) whose output IS the
  deterministic intent token (`Key.intent_id/2` — a pure function of run id + step name),
  handed to the inner step as `context.durable_intent_token`. On the replay after a kill
  between the effect and the record, the standing intent row is adopted and the SAME token
  returns — so a step that derives its external idempotency key from the token dedupes at
  the external system and the at-least-once window closes for it. Steps that ignore the
  token remain at-least-once in that window: the boundary is the checkpoint record, the
  token is a hook for the step's own idempotency. Compose steps get an intent-only wrap:
  the intent row is written but no output checkpoint is recorded, so the nested reactor
  re-runs and undo semantics are unchanged. `$intent` rows are filtered from replay,
  tape, steps and the OCEL export — they are intent metadata, not outputs.
  """
  use Reactor.Step

  require Logger

  alias AshPPlan.Reactor.Durable.Run
  alias AshPPlan.Telemetry.Emit.Event, as: EmitEvent

  @impl true
  def run(arguments, context, options) do
    name = Keyword.fetch!(options, :durable_name)

    case Run.recorded(context, name) do
      {:ok, output} ->
        # Deterministic Replay Guard: Side-effect fence barrier
        {:ok, output}

      :miss ->
        # Live execution: opt-in JPL three-phase lifecycle (default off = zero
        # behavior change for ungated steps). Replay short-circuit above skips
        # every phase.
        case pre_check(arguments, context, options) do
          :ok ->
            run_inner(arguments, context, options, name)

          {:error, reason} ->
            # Refusal is fail-closed: no intent row, no checkpoint, no inner
            # run — zero state mutation.
            emit_refused(context, reason)
            {:error, {:health_gate_violation, reason}}
        end
    end
  end

  # Phase 1: pre_check. Runs BEFORE the intent record (Run.record/4) and
  # before inner execution. Only consulted when the step opts declare
  # `health_gate: module`.
  defp pre_check(arguments, context, options) do
    case options[:health_gate] do
      module when is_atom(module) and not is_nil(module) ->
        if Code.ensure_loaded?(module) and function_exported?(module, :pre_check, 2) do
          case module.pre_check(arguments, context) do
            :ok -> :ok
            # {:ok, _} admits too (gates may report detail alongside admission)
            {:ok, _} -> :ok
            {:error, reason} -> {:error, reason}
            other -> {:error, {:invalid_pre_check_result, other}}
          end
        else
          :ok
        end

      _ ->
        :ok
    end
  end

  # Phase 3: post_telemetry. Runs AFTER Run.record/4 success. Telemetry-only:
  # failures are logged, never raised (a telemetry fault must not fail an
  # already-recorded step).
  defp post_telemetry(value, arguments, context, options) do
    case options[:health_gate] do
      module when is_atom(module) and not is_nil(module) ->
        if Code.ensure_loaded?(module) and function_exported?(module, :post_telemetry, 3) do
          case module.post_telemetry(value, arguments, context) do
            :ok -> :ok
            {:ok, _} -> :ok
            other -> Logger.warning("health_gate post_telemetry returned #{inspect(other)}")
          end
        else
          :ok
        end

      _ ->
        :ok
    end
  end

  defp run_inner(arguments, context, options, name) do
    inner = inner_step(context, options)
    ctx = context |> Map.put(:current_step, inner) |> Map.put(:durable_step, inner)

    # Intent BEFORE the effect (P3): the deterministic intent token is checkpointed
    # first-writer-wins under a `$intent` row, then handed to the inner step via
    # `context.durable_intent_token`. On the replay after a kill-post-effect the
    # standing row is adopted and the SAME token returns, so a step that derives its
    # external idempotency key from the token dedupes at the external system; a step
    # that ignores the token stays at-least-once (documented boundary).
    ctx =
      case Run.record_intent(context, name) do
        {:ok, token} -> Map.put(ctx, :durable_intent_token, token)
        _other -> ctx
      end

    inner
    |> Reactor.Step.run(arguments, ctx)
    |> handle(arguments, context, options, name)
  end

  # Intent-only wrap (compose): the nested reactor re-runs, so the value is passed
  # through WITHOUT an output record - undo semantics unchanged.
  defp handle({:ok, value, steps}, _arguments, context, _options, _name) when is_list(steps),
    do: {:ok, value, Enum.map(steps, &Run.decorate_step(&1, context))}

  defp handle({:ok, value}, arguments, context, options, name) do
    if options[:intent_only] do
      {:ok, value}
    else
      case Run.record(context, name, value, meta(options, arguments)) do
        {:ok, recorded} ->
          post_telemetry(recorded, arguments, context, options)
          emit_checkpoint(context, name)
          {:ok, recorded}

        other ->
          other
      end
    end
  end

  defp handle(other, _arguments, _context, _options, _name), do: other

  @impl true
  def compensate(reason, arguments, context, options) do
    inner = inner_step(context, options)
    name = Keyword.fetch!(options, :durable_name)

    case Reactor.Step.compensate(inner, reason, arguments, %{context | current_step: inner}) do
      {:continue, value} ->
        if options[:intent_only] do
          {:continue, value}
        else
          case Run.record(context, name, value, meta(options, arguments)) do
            {:ok, recorded} ->
              emit_checkpoint(context, name)
              {:continue, recorded}

            {:error, :terminal} ->
              :ok

            {:error, :cancelling} ->
              :ok
          end
        end

      other ->
        other
    end
  end

  @impl true
  def undo(value, arguments, context, options) do
    inner = inner_step(context, options)
    name = Keyword.fetch!(options, :durable_name)

    case Reactor.Step.undo(inner, value, arguments, %{context | current_step: inner}) do
      :ok ->
        # Intent-only wrap holds no output checkpoint, so there is nothing to
        # mark undone - undo semantics identical to the undecorated compose.
        if options[:intent_only], do: :ok, else: Run.mark_undone(context, name)

      other ->
        other
    end
  end

  @impl true
  def can?(%{impl: {__MODULE__, options}} = step, capability),
    do: Reactor.Step.can?(%{step | impl: Keyword.fetch!(options, :durable_inner)}, capability)

  def can?(step, capability), do: super(step, capability)

  @impl true
  def async?(%{impl: {__MODULE__, options}} = step),
    do: Reactor.Step.async?(%{step | impl: Keyword.fetch!(options, :durable_inner)})

  def async?(step), do: super(step)

  @impl true
  def nested_steps(options) do
    case Keyword.fetch!(options, :durable_inner) do
      {module, inner} -> nested(module, inner)
      module -> nested(module, [])
    end
  end

  defp nested(module, inner) do
    if Code.ensure_loaded?(module) and function_exported?(module, :nested_steps, 1),
      do: module.nested_steps(inner),
      else: []
  end

  defp inner_step(context, options),
    do: %{context.current_step | impl: Keyword.fetch!(options, :durable_inner)}

  defp meta(options, arguments),
    do: %{
      impl: normalize(options[:durable_inner]),
      args: arguments,
      name: options[:durable_name]
    }

  defp normalize(m) when is_atom(m), do: {m, []}
  defp normalize(other), do: other

  # Additive telemetry (fire-and-forget, never raises):
  #  * checkpoint_committed — after Run.record/4 succeeds (run + compensate paths)
  #  * invariant_refused — on the fail-closed health-gate pre_check refusal
  defp emit_checkpoint(context, name) do
    case context do
      %{durable: %{store: store, store_module: mod, run_id: run_id}} ->
        AshPPlan.Telemetry.Emit.emit(
          EmitEvent.checkpoint_committed(run_id, mod, meta: %{store: store, step: name}),
          topic: run_id
        )

      _ ->
        :ok
    end
  end

  defp emit_refused(context, reason) do
    run_id =
      case context do
        %{durable: %{run_id: run_id}} -> run_id
        _ -> nil
      end

    AshPPlan.Telemetry.Emit.emit(
      EmitEvent.invariant_refused(run_id, {:health_gate, :pre_check}, detail: reason),
      topic: run_id
    )
  end
end

defmodule AshPPlan.Reactor.Durable.Verifier do
  @moduledoc """
  Refuses a reactor that nests a durable wait step inside a composite that runs a private reactor.

  `group`, `around`, `recurse` and `compose` run their steps inline in a reactor of their own,
  which never reaches the outer plan: such a step holds no checkpoint and cannot halt to park.
  Rather than let it fail obscurely at run time, the plan is walked before it runs and refused
  loudly with `%{reason: :durable_step_in_nesting_composite, composite: name, step: name}`.

  Design derived from mbuhot/magma (MIT per its mix.exs).
  """

  @nesting [Reactor.Step.Group, Reactor.Step.Around, Reactor.Step.Recurse, Reactor.Step.Compose]
  @durable [
    AshPPlan.Reactor.Durable.Steps.Await,
    AshPPlan.Reactor.Durable.Steps.Poll,
    AshPPlan.Reactor.Durable.Steps.Dispatch
  ]

  @spec verify(Reactor.t()) :: :ok | {:error, map()}
  def verify(%Reactor{steps: steps}) do
    Enum.find_value(steps, :ok, fn step ->
      case check(step, nil) do
        :ok -> nil
        error -> error
      end
    end)
  end

  defp check(%Reactor.Step{} = step, composite) do
    case safe_unwrap(step) do
      {:error, _} = error -> error
      {:ok, {module, _opts}} -> check_module(step, module, composite)
    end
  end

  defp check(_other, _composite), do: :ok

  defp check_module(step, module, composite) do
    cond do
      composite != nil and module in @durable ->
        {:error,
         %{
           reason: :durable_step_in_nesting_composite,
           composite: composite,
           step: step.name,
           module: module
         }}

      true ->
        composite = if module in @nesting, do: composite || step.name, else: composite

        case nested(step) do
          {:ok, nested} ->
            Enum.find_value(nested, :ok, fn child ->
              case check(child, composite) do
                :ok -> nil
                error -> error
              end
            end)

          {:error, _} = error ->
            error
        end
    end
  end

  defp safe_unwrap(%Reactor.Step{impl: impl} = step) do
    {:ok, unwrap(impl)}
  rescue
    e in [FunctionClauseError, KeyError] ->
      {:error, %{reason: :unverifiable_nesting, step: step.name, exception: e}}
  end

  # Children a step carries: what `nested_steps/1` reports (map, switch) plus the steps or
  # reactors held in its options (group, around, recurse and compose keep theirs there).
  defp nested(%Reactor.Step{impl: impl} = step) do
    {module, opts} = unwrap(impl)

    declared =
      if Code.ensure_loaded?(module) and function_exported?(module, :nested_steps, 1),
        do: module.nested_steps(opts),
        else: []

    {:ok, declared ++ Enum.flat_map(opts, fn {_key, value} -> held(value) end)}
  rescue
    e in [FunctionClauseError, UndefinedFunctionError, Protocol.UndefinedError, KeyError] ->
      {:error, %{reason: :unverifiable_nesting, step: step.name, exception: e}}
  end

  defp held(%Reactor{steps: steps}), do: steps

  defp held([%Reactor.Step{} | _] = steps), do: Enum.filter(steps, &is_struct(&1, Reactor.Step))
  defp held(_), do: []

  # Look through a Checkpointed wrapper to the step it carries.
  defp unwrap({AshPPlan.Reactor.Durable.Checkpointed, opts}),
    do: opts |> Keyword.fetch!(:durable_inner) |> normalize()

  defp unwrap(impl), do: normalize(impl)

  defp normalize({m, o}), do: {m, o}
  defp normalize(m) when is_atom(m), do: {m, []}
end

defmodule AshPPlan.Reactor.Durable.Middleware do
  @moduledoc """
  Reactor middleware of a durable run.

  A step failure that nothing can compensate is written to the run's row from here, before the
  rollback it triggers takes anything back, so an attempt that finds a rollback under way
  still has the cause on record (first error wins: the guarded `:unwinding` transition is
  refused once the run is already rolling back).

  Design derived from mbuhot/magma (MIT per its mix.exs).
  """
  use Reactor.Middleware

  alias AshPPlan.Reactor.Durable.Run

  @impl true
  def event({:run_error, error}, step, context) do
    unless Reactor.Step.can?(step, :compensate), do: Run.record_error(context, error)
    :ok
  end

  def event({:compensate_error, error}, _step, context), do: Run.record_error(context, error)
  def event(_event, _step, _context), do: :ok
end

defmodule AshPPlan.Reactor.Durable.ChildError do
  @moduledoc """
  How a dispatched child's failure reaches the run that dispatched it.

  `run_id` names the child, `error` is the child's own error. A chain of dispatches nests one of
  these inside the next, so the outermost message reads down to the cause.

  Design derived from mbuhot/magma (MIT per its mix.exs).
  """
  defexception [:run_id, :error]

  @type t :: %__MODULE__{run_id: String.t(), error: term()}

  @impl true
  def message(%__MODULE__{run_id: run_id, error: error}),
    do: "child run #{run_id} failed: #{describe(error)}"

  defp describe(error) when is_exception(error), do: Exception.message(error)
  defp describe(error), do: inspect(error)
end
