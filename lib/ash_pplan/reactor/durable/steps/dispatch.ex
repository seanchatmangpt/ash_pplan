defmodule AshPPlan.Reactor.Durable.TimeoutError do
  @moduledoc "Returned when a durable wait reaches its deadline without its signal."
  defexception [:signal]

  @impl true
  def message(%{signal: signal}), do: "waiting for #{inspect(signal)} reached its deadline"
end

defmodule AshPPlan.Reactor.Durable.Steps.Await do
  @moduledoc """
  Waits for a signal: takes one already delivered, otherwise parks a waiter and halts.

  Ordering is take, park, take, block, take: a signal delivered before the step is reached is a
  non-event, and parking before the re-check closes the delivery race. `block_ms` (default 0)
  holds the process briefly for a signal expected in moments; past it the step halts with
  `%{awaiting: name, kind: :signal, deadline: dt}` and the run becomes a row holding no process.

  The deadline is measured once, when the waiter is first parked, and read back from the waiter
  on every later attempt, so it cannot move. At the deadline the step returns
  `{:error, %TimeoutError{}}` or, with `on_timeout: :return`, `{:ok, {:timeout, name}}`.

  Options are data: `signal` (String or `{m, f, a}` called as `m.f(arguments, context, ...a)`),
  `timeout` (ms, `{m, f, a}` or nil), `on_timeout` (`:error | :return`), `block_ms`.

  Delivery boundary: `context.durable_intent_token` is written before this step runs
  (first-writer-wins `$intent` row, deterministic in run id + step name) and is identical
  across attempts — including the replay after a kill — so a signal producer that keys
  delivery on the token cannot double-deliver to a replayed wait. Steps that ignore the
  token remain at-least-once (see `Checkpointed`).

  Design derived from mbuhot/magma (MIT per its mix.exs).
  """
  use Reactor.Step

  alias AshPPlan.Reactor.Durable.{Clock, Key, TimeoutError}

  @poll_slice 10
  # Upper cap on `block_ms`: longer waits must halt and park as a row, not hold the process.
  @max_block_ms 30_000

  @doc """
  Clamps a requested `block_ms` into `0..#{@max_block_ms}`; non-integers become 0.

      iex> AshPPlan.Reactor.Durable.Steps.Await.clamp_block_ms(-5)
      0
      iex> AshPPlan.Reactor.Durable.Steps.Await.clamp_block_ms(250)
      250
      iex> AshPPlan.Reactor.Durable.Steps.Await.clamp_block_ms(999_999_999)
      30_000
  """
  @spec clamp_block_ms(term()) :: non_neg_integer()
  def clamp_block_ms(ms) when is_integer(ms), do: ms |> max(0) |> min(@max_block_ms)
  def clamp_block_ms(_), do: 0

  @impl true
  def run(arguments, context, options) do
    case AshPPlan.Reactor.Durable.StatutoryGate.admit(arguments, context, options) do
      :ok -> run_gated(arguments, context, options)
      {:error, _} = refused -> refused
    end
  end

  defp run_gated(arguments, context, options) do
    :ok = assert_own_step!(context)
    %{store: store, run_id: run_id} = context.durable
    mod = store_module(context)
    name = resolve_name(Keyword.fetch!(options, :signal), arguments, context)

    case take(mod, store, run_id, name, context, options) do
      {:ok, payload} -> {:ok, payload}
      :none -> park_and_block(mod, store, run_id, name, arguments, context, options)
    end
  end

  defp park_and_block(mod, store, run_id, name, arguments, context, options) do
    deadline = park(mod, store, run_id, name, arguments, context, options)

    case take(mod, store, run_id, name, context, options) do
      {:ok, payload} ->
        {:ok, payload}

      :none ->
        wait_fn = Keyword.get(options, :wait_fn, &default_wait/1)
        block(clamp_block_ms(Keyword.get(options, :block_ms, 0)), mod, store, run_id, name, wait_fn)

        case take(mod, store, run_id, name, context, options) do
          {:ok, payload} -> {:ok, payload}
          :none -> expired_or_halt(mod, store, run_id, name, options, deadline)
        end
    end
  end

  defp block(ms, _mod, _store, _run_id, _name, _wait_fn) when ms <= 0, do: :ok

  defp block(ms, mod, store, run_id, name, wait_fn) do
    block_until(System.monotonic_time(:millisecond) + ms, mod, store, run_id, name, wait_fn)
  end

  defp block_until(deadline, mod, store, run_id, name, wait_fn) do
    remaining = deadline - System.monotonic_time(:millisecond)

    cond do
      mod.pending_signal(store, run_id, name) ->
        :ok

      remaining <= 0 ->
        :ok

      true ->
        # SLEEP-CLASS: POLL-STEP (bounded by monotonic deadline from block_ms; observable = pending_signal checked every @poll_slice)
        wait_fn.(min(remaining, @poll_slice))
        block_until(deadline, mod, store, run_id, name, wait_fn)
    end
  end

  defp default_wait(ms) do
    receive do
    after
      ms -> :ok
    end
  end

  defp expired_or_halt(mod, store, run_id, name, options, deadline) do
    if deadline && DateTime.compare(Clock.now(), deadline) != :lt do
      :ok = mod.release(store, run_id, name)

      case Keyword.get(options, :on_timeout, :error) do
        :return -> {:ok, {:timeout, name}}
        :error -> {:error, %TimeoutError{signal: name}}
      end
    else
      {:halt, %{awaiting: name, kind: :signal, deadline: deadline}}
    end
  end

  # Consume-once and atomic: one store message finds the pending signal, adopts-or-inserts the
  # step's checkpoint with the payload as output, consumes the signal and releases the waiter.
  # A crash after the store commit replays the checkpoint (adopt) - the signal is never lost or
  # double-delivered. Losing a concurrent race is impossible by construction (single message).
  defp take(mod, store, run_id, name, context, options) do
    checkpoint_name = Keyword.get(options, :checkpoint_name, context.durable_step.name)
    step_key = Key.for_name(checkpoint_name)

    case mod.take_signal(
           store,
           run_id,
           name,
           step_key,
           Key.label(checkpoint_name),
           %{name: name},
           Clock.now()
         ) do
      {:ok, cp} -> {:ok, cp.output}
      :none -> :none
    end
  end

  # A parked waiter's deadline is read back, never recomputed.
  defp park(mod, store, run_id, name, arguments, context, options) do
    case mod.get_waiter(store, run_id, name) do
      %{deadline: deadline} ->
        deadline

      nil ->
        deadline =
          case resolve_timeout(Keyword.get(options, :timeout), arguments, context) do
            nil -> nil
            ms -> Clock.add(Clock.now(), ms)
          end

        {:ok, waiter} = mod.park(store, run_id, name, :signal, deadline, [])
        waiter.deadline
    end
  end

  defp resolve_name(name, _a, _c) when is_binary(name), do: name
  defp resolve_name({m, f, a}, arguments, context), do: apply(m, f, [arguments, context | a])

  defp resolve_timeout({m, f, a}, arguments, context),
    do: apply(m, f, [arguments, context | a])

  defp resolve_timeout(ms, _arguments, _context), do: ms

  @doc false
  def assert_own_step!(context),
    do: AshPPlan.Reactor.Durable.Run.assert_own_step!(context, "Durable.Steps.Await")

  @doc false
  def store_module(context) do
    case Map.get(context.durable, :store_module) do
      nil -> AshPPlan.Reactor.Durable.Run.store_module([])
      mod -> AshPPlan.Reactor.Durable.Run.store_module(store_module: mod)
    end
  end
end

defmodule AshPPlan.Reactor.Durable.Steps.Dispatch do
  @moduledoc """
  Runs another workflow as a durable child run and waits for it.

  The child id is derived from the parent run id and this step's name
  (`AshPPlan.Reactor.Durable.Key.child_id/2`), so a replay adopts the child already there rather
  than starting a second one, and the workflow the child runs may be decided at run time while its
  identity stays stable. The child has its own run row, its own tape and its own attempts.

  Options are data: `workflow` is `{m, f, a}` called as `m.f(arguments, context, ...a)` and
  answering a `%{model:, bindings:}` child spec (or `{:ok, spec}`); `inputs` is a map, `{m, f, a}`
  (same calling convention) or nil (the step arguments); `timeout` is milliseconds, `{m, f, a}` or
  nil; `async?` (default false) returns `{:ok, %{child_id: id}}` as soon as the child exists.

  The child's row records how it ended, so a child already terminal is answered from that row; the
  completion report is only a wake-up, and an attempt that finds the child already ended consumes
  any pending report and releases the wait. A child that did not complete reaches the caller as a
  `AshPPlan.Reactor.Durable.ChildError`. If the parent unwinds, `undo/4` cancels a child that is
  still live.

  Design derived from mbuhot/magma (MIT per its mix.exs), re-implemented.
  """
  use Reactor.Step

  alias AshPPlan.Reactor.Durable.{ChildError, Clock, Compensations, Engine, Key, Status}
  alias AshPPlan.Reactor.Durable.Steps.Await

  @signal_prefix "ash_pplan.child."

  @doc "Name of the signal a child sends its parent for the dispatching step `step_name`."
  @spec signal_name(term()) :: String.t()
  def signal_name(step_name), do: @signal_prefix <> Key.label(step_name)

  @impl true
  def run(arguments, context, options) do
    case AshPPlan.Reactor.Durable.StatutoryGate.admit(arguments, context, options) do
      :ok -> run_gated(arguments, context, options)
      {:error, _} = refused -> refused
    end
  end

  defp run_gated(arguments, context, options) do
    :ok = Await.assert_own_step!(context)
    %{store: store, run_id: parent_id} = context.durable
    mod = Await.store_module(context)
    name = context.current_step.name
    child_id = Key.child_id(parent_id, name)
    signal = signal_name(name)

    case adopt_or_start(mod, store, child_id, parent_id, signal, arguments, context, options) do
      {:ended, child} ->
        clear_report(mod, store, parent_id, signal)
        outcome(child)

      {:live, _child} ->
        if Keyword.get(options, :async?, false) do
          {:ok, %{child_id: child_id}}
        else
          wait(mod, store, child_id, signal, arguments, context, options)
        end
    end
  end

  @impl true
  def undo(
        _result,
        _arguments,
        %{durable: %{store: store, run_id: parent_id}} = context,
        _options
      )
      when not is_nil(store) and not is_nil(parent_id) do
    case Map.get(context, :current_step) do
      %{name: _} ->
        mod = Await.store_module(context)

        with %{} = child <- find_child(mod, store, parent_id, context),
             false <- Status.terminal?(child.status) do
          case Engine.cancel(store, child.id, store_module: mod) do
            {:ok, _} -> :ok
            # The child ended (or is rolling back) between the read and the cancel: goal already held.
            {:error, :not_cancellable} -> :ok
            {:error, :no_such_run} -> :ok
            {:error, _} = error -> error
          end
        else
          nil -> :ok
          true -> :ok
        end

      _ ->
        :ok
    end
  end

  # No durable context means no durable child run to cancel.
  def undo(_result, _arguments, _context, _options), do: :ok

  @impl true
  def compensate(
        reason,
        arguments,
        %{durable: %{store: store, run_id: run_id} = durable} = context,
        options
      )
      when not is_nil(store) and not is_nil(run_id) do
    enriched_durable =
      case Map.get(durable, :store_module) do
        nil -> Map.put(durable, :store_module, Await.store_module(context))
        _mod -> durable
      end

    enriched_ctx = %{context | durable: enriched_durable}
    _ = undo(nil, arguments, enriched_ctx, options)

    Compensations.Dispatch.compensate(reason, arguments, enriched_ctx, options)
  end

  def compensate(reason, arguments, context, options) do
    Compensations.Dispatch.compensate(reason, arguments, context, options)
  end

  # The unwinder rebuilds the step with the checkpoint label as its name, so the child is found by
  # the signal it reports to rather than by recomputing the id.
  defp find_child(mod, store, parent_id, context) do
    case Map.get(context, :current_step) do
      %{name: name} ->
        quoted = signal_name(name)
        raw = if is_binary(name), do: @signal_prefix <> name, else: quoted

        Enum.find(mod.list_runs(store), fn r ->
          r.parent_id == parent_id and r.parent_signal in [quoted, raw]
        end)

      _ ->
        nil
    end
  end

  defp adopt_or_start(mod, store, child_id, parent_id, signal, arguments, context, options) do
    case Engine.fetch(store, child_id, store_module: mod) do
      nil ->
        {:ok, child} =
          Engine.start(
            store,
            child_attrs(child_id, parent_id, signal, arguments, context, options),
            store_module: mod
          )

        classify(child)

      child ->
        classify(child)
    end
  end

  defp classify(child),
    do: if(Status.terminal?(child.status), do: {:ended, child}, else: {:live, child})

  defp child_attrs(child_id, parent_id, signal, arguments, context, options) do
    spec = apply_mfa(Keyword.fetch!(options, :workflow), arguments, context)
    spec = with {:ok, s} <- spec, do: s

    %{
      id: child_id,
      model: Map.fetch!(spec, :model),
      bindings: Map.get(spec, :bindings, %{}),
      inputs: resolve_inputs(Keyword.get(options, :inputs), arguments, context),
      context: Map.take(context, [:actor, :tenant]),
      parent: {parent_id, signal}
    }
  end

  defp resolve_inputs(nil, arguments, _context), do: arguments
  defp resolve_inputs({_, _, _} = mfa, arguments, context), do: apply_mfa(mfa, arguments, context)
  defp resolve_inputs(inputs, _arguments, _context) when is_map(inputs), do: inputs

  defp apply_mfa({m, f, a}, arguments, context), do: apply(m, f, [arguments, context | a])

  defp wait(mod, store, child_id, signal, arguments, context, options) do
    await_opts = [
      signal: signal,
      checkpoint_name: {:dispatch_report, context.durable_step.name},
      timeout: Keyword.get(options, :timeout),
      on_timeout: :error,
      block_ms: Keyword.get(options, :block_ms, 0)
    ]

    case Await.run(arguments, context, await_opts) do
      {:ok, report} ->
        case Engine.fetch(store, child_id, store_module: mod) do
          %{} = child ->
            if Status.terminal?(child.status),
              do: outcome(child),
              else: reported(child_id, report)

          nil ->
            reported(child_id, report)
        end

      other ->
        other
    end
  end

  defp reported(_child_id, {:ok, result}), do: {:ok, result}

  defp reported(child_id, {:error, error}),
    do: {:error, %ChildError{run_id: child_id, error: error}}

  defp reported(child_id, %{status: status}) when status != :completed,
    do: {:error, %ChildError{run_id: child_id, error: status}}

  defp reported(_child_id, other), do: {:ok, other}

  defp outcome(%{status: :completed, result: result}), do: {:ok, result}

  defp outcome(%{id: id, status: status, error: error}),
    do: {:error, %ChildError{run_id: id, error: error || status}}

  # A child answered from its own row leaves nothing for the parent to hold.
  defp clear_report(mod, store, parent_id, signal) do
    case mod.pending_signal(store, parent_id, signal) do
      nil -> :ok
      pending -> mod.consume_signal(store, pending.id, Clock.now())
    end

    mod.release(store, parent_id, signal)
  end
end
