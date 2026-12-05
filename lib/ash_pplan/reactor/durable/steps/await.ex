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

    case take(mod, store, run_id, name, context) do
      {:ok, payload} -> {:ok, payload}
      :none -> park_and_block(mod, store, run_id, name, arguments, context, options)
    end
  end

  defp park_and_block(mod, store, run_id, name, arguments, context, options) do
    deadline = park(mod, store, run_id, name, arguments, context, options)

    case take(mod, store, run_id, name, context) do
      {:ok, payload} ->
        {:ok, payload}

      :none ->
        block(clamp_block_ms(Keyword.get(options, :block_ms, 0)), mod, store, run_id, name)

        case take(mod, store, run_id, name, context) do
          {:ok, payload} -> {:ok, payload}
          :none -> expired_or_halt(mod, store, run_id, name, options, deadline)
        end
    end
  end

  defp block(ms, _mod, _store, _run_id, _name) when ms <= 0, do: :ok

  defp block(ms, mod, store, run_id, name) do
    block_until(System.monotonic_time(:millisecond) + ms, mod, store, run_id, name)
  end

  defp block_until(deadline, mod, store, run_id, name) do
    remaining = deadline - System.monotonic_time(:millisecond)

    cond do
      mod.pending_signal(store, run_id, name) ->
        :ok

      remaining <= 0 ->
        :ok

      true ->
        # SLEEP-CLASS: POLL-STEP (bounded by monotonic deadline from block_ms; observable = pending_signal checked every @poll_slice)
        Process.sleep(min(remaining, @poll_slice))
        block_until(deadline, mod, store, run_id, name)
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
  defp take(mod, store, run_id, name, context) do
    step_key = Key.for_name(context.durable_step.name)

    case mod.take_signal(
           store,
           run_id,
           name,
           step_key,
           Key.label(context.durable_step.name),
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
  def assert_own_step!(%{durable: %{}, durable_step: _}), do: :ok

  def assert_own_step!(_context) do
    raise ArgumentError,
          "Durable.Steps.Await must run as a step of its own durable plan (no context.durable_step)"
  end

  @doc false
  def store_module(context),
    do: Map.get(context.durable, :store_module, AshPPlan.Reactor.Durable.Store.Ets)
end
