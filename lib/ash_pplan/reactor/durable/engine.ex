defmodule AshPPlan.Reactor.Durable.Engine do
  @moduledoc """
  The durable run lifecycle over a `AshPPlan.Reactor.Durable.Store`.

  An attempt claims the run with a lease, replays it through `Run`, maps the Reactor outcome to a
  guarded status transition, and releases the claim only AFTER the outcome is written, so a
  delivery landing in between sees a held run. A terminal run is never re-run; a late attempt can
  not overwrite `:cancelling`/`:unwinding` (transitions are guarded by `from`).

  Scheduling is level-triggered: `runnable?/3` reads state (pending, an unconsumed signal whose
  name matches a parked `:signal` waiter, a due waiter, a rollback nobody holds, a lapsed
  claim); no wake-up message has to survive. A non-matching unconsumed signal is stored, not a
  wake (see `signal_waiting?/3`).
  Every function takes the store first; pass `store_module: mod` in opts to use a store other
  than `AshPPlan.Reactor.Durable.Store.Ets`.

  Design derived from mbuhot/magma (MIT per its mix.exs), re-implemented.
  """

  require Logger

  alias AshPPlan.Reactor.Durable.{Clock, Key, PolicyDriver, Run, Status, Unwind}
  alias AshPPlan.Telemetry.Emit.Event, as: EmitEvent

  @lease_ms 30_000

  @type outcome ::
          {:completed, term()}
          | {:parked, atom()}
          | {:failed, term()}
          | {:rolled_back, atom()}
          | {:refused, term()}
          | :taken
          | :ended
          | :not_found

  @doc "Default claim lease in ms."
  def lease_ms, do: @lease_ms

  @doc "Start a run. Idempotent by `attrs.id`: an existing run is returned unchanged."
  @spec start(term(), map(), keyword()) ::
          {:ok, AshPPlan.Reactor.Durable.Record.t() | nil} | {:error, term()}
  def start(store, attrs, opts \\ []) do
    mod = Run.store_module(opts)
    attrs = attrs |> Map.put_new_lazy(:id, &new_id/0) |> defaults()

    case mod.start_run(store, attrs) do
      {:ok, record} -> {:ok, record}
      {:error, :exists} -> {:ok, mod.get_run(store, attrs.id)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp defaults(attrs) do
    attrs
    |> Map.put_new(:bindings, %{})
    |> Map.put_new(:inputs, %{})
    |> Map.put_new(:context, %{})
  end

  defp new_id do
    <<a::32, b::16, c::16, d::16, e::48>> = :crypto.strong_rand_bytes(16)

    hex = fn n, w ->
      n |> Integer.to_string(16) |> String.pad_leading(w, "0") |> String.downcase()
    end

    Enum.join([hex.(a, 8), hex.(b, 4), hex.(c, 4), hex.(d, 4), hex.(e, 12)], "-")
  end

  @doc "One claimed attempt at a run. See the module doc and `t:outcome/0`."
  @spec attempt(term(), String.t(), keyword()) :: outcome()
  def attempt(store, run_id, opts \\ []) do
    case admit_policy(opts) do
      :ok -> do_attempt(store, run_id, opts)
      {:error, reason} -> {:refused, reason}
    end
  end

  # Option `policy: driver` is gated before the run is even read: no claim, no effect.
  defp admit_policy(opts) do
    case Keyword.get(opts, :policy) do
      nil -> :ok
      driver -> PolicyDriver.admit(driver)
    end
  end

  defp do_attempt(store, run_id, opts) do
    mod = Run.store_module(opts)

    case mod.get_run(store, run_id) do
      nil ->
        :not_found

      %{status: status} = record ->
        if Status.terminal?(status) do
          mod.release_all(store, run_id)

          if by = Map.get(record, :claimed_by) do
            mod.release_claim(store, run_id, by)
          end

          :ended
        else
          claim_and_run(mod, store, run_id, opts)
        end
    end
  end

  defp claim_and_run(mod, store, run_id, opts) do
    claimer = Keyword.get_lazy(opts, :claimer, fn -> "claim-" <> new_id() end)
    lease = Keyword.get(opts, :lease_ms, @lease_ms)

    case mod.claim(store, run_id, claimer, lease, Clock.now()) do
      :taken ->
        :taken

      {:ok, claimed} ->
        try do
          case renew(mod, store, run_id, claimer, lease) do
            {:ok, _} ->
              outcome = drive(mod, store, mod.get_run(store, run_id) || claimed, opts)

              case renew(mod, store, run_id, claimer, lease) do
                {:ok, _} -> outcome
                :taken -> {:error, {:claim_stolen, run_id}}
              end

            :taken ->
              {:error, {:claim_stolen, run_id}}
          end
        after
          mod.release_claim(store, run_id, claimer)
        end
    end
  end

  # Pre/post-run heartbeat over the optional `renew_claim/4` CAS. An implementation without it
  # (a third-party store predating the callback) downgrades to the claim/release CAS alone.
  defp renew(mod, store, run_id, claimer, lease) do
    if Code.ensure_loaded?(mod) and function_exported?(mod, :renew_claim, 4) do
      mod.renew_claim(store, run_id, claimer, lease)
    else
      {:ok, nil}
    end
  end

  defp drive(mod, store, %{status: status} = record, opts) do
    cond do
      Status.terminal?(status) -> :ended
      Status.rolling_back?(status) -> rollback(mod, store, record, opts)
      status == :unwind_blocked -> rollback(mod, store, record, opts)
      true -> forward(mod, store, record, opts)
    end
  end

  defp forward(mod, store, record, opts) do
    run_opts = Keyword.put(opts, :store_module, mod)

    outcome =
      try do
        Run.run(store, record, run_opts)
      rescue
        e -> {:error, e}
      end

    case reload(mod, store, record) do
      {:ended, _} -> :ended
      {:rolling_back, current} -> rollback(mod, store, current, opts)
      {:ok, current} -> settle(mod, store, current, outcome, opts)
    end
  end

  # An ending stands; a rollback under way is never rolled forward again.
  defp reload(mod, store, record) do
    case mod.get_run(store, record.id) do
      nil -> {:ended, record}
      %{status: s} = cur -> reload_status(s, cur)
    end
  end

  defp reload_status(s, cur) do
    cond do
      Status.terminal?(s) -> {:ended, cur}
      s in [:cancelling] -> {:rolling_back, cur}
      true -> {:ok, cur}
    end
  end

  defp settle(mod, store, record, {:ok, result}, _opts) do
    case mod.transition(
           store,
           record.id,
           [:pending, :waiting, :polling],
           :completed,
           %{
             result: result
           }
         ) do
      {:ok, ended} ->
        emit_status(record, :completed)
        finish(mod, store, ended, {:completed, result})

      {:error, reason} ->
        Logger.error(
          "durable settle refused an illegal transition: " <>
            inspect(%{run: record.id, from: record.status, to: :completed, reason: reason})
        )

        {:failed,
         {:illegal_transition,
          %{run: record.id, from: record.status, to: :completed, reason: reason}}}
    end
  end

  # A halt landing on a rolling-back record must not park the rollback: finish taking back.
  defp settle(mod, store, %{status: :unwinding} = record, {:halted, _reactor}, opts),
    do: rollback(mod, store, record, opts)

  defp settle(mod, store, %{status: :cancelling} = record, {:halted, _reactor}, opts),
    do: rollback(mod, store, record, opts)

  defp settle(mod, store, record, {:halted, _reactor}, opts) do
    to =
      if Enum.any?(mod.waiters(store, record.id), &(&1.kind == :poll)),
        do: :polling,
        else: :waiting

    case mod.transition(store, record.id, [:pending, :waiting, :polling], to, %{}) do
      {:ok, _} ->
        emit_status(record, to)
        {:parked, to}

      {:error, reason} ->
        Logger.error(
          "durable settle refused an illegal transition: " <>
            inspect(%{run: record.id, from: record.status, to: to, reason: reason})
        )

        case reload(mod, store, record) do
          {:ended, _} ->
            :ended

          {:rolling_back, current} ->
            rollback(mod, store, current, opts)

          {:ok, _} ->
            {:failed,
             {:illegal_transition, %{run: record.id, from: record.status, to: to, reason: reason}}}
        end
    end
  end

  defp settle(mod, store, record, {:error, error}, _opts) do
    # The cause recorded by the middleware before the rollback began, if any, is the cause.
    cause = (record.status == :unwinding && record.error) || error

    case mod.transition(store, record.id, [:pending, :waiting, :polling, :unwinding], :failed, %{
           error: cause
         }) do
      {:ok, ended} ->
        emit_status(record, :failed)
        finish(mod, store, ended, {:failed, cause})

      {:error, reason} ->
        Logger.error(
          "durable settle refused an illegal transition: " <>
            inspect(%{run: record.id, from: record.status, to: :failed, reason: reason})
        )

        {:failed,
         {:illegal_transition,
          %{run: record.id, from: record.status, to: :failed, reason: reason}}}
    end
  end

  defp finish(mod, store, ended, result) do
    mod.release_all(store, ended.id)
    report_to_parent(mod, store, ended)
    result
  end

  # Driven from the checkpoints, not replayed: finish what a rollback left standing.
  defp rollback(mod, store, record, opts) do
    intent = if record.status == :unwind_blocked, do: record.intent, else: record.status
    ending = if intent == :cancelling, do: :cancelled, else: :failed

    case Unwind.run(store, record.id, Keyword.put(opts, :store_module, mod)) do
      {:ok, unresolved} ->
        attrs =
          if ending == :failed, do: %{error: record.error || :unwound}, else: %{}

        attrs =
          if unresolved != [] do
            Logger.warning(
              "durable rollback of #{record.id} finished as #{ending} with " <>
                "#{length(unresolved)} unresolved checkpoint(s): #{Enum.join(unresolved, ", ")}"
            )

            Map.put(attrs, :unresolved, unresolved)
          else
            attrs
          end

        case mod.transition(store, record.id, [record.status], ending, attrs) do
          {:ok, ended} ->
            emit_status(record, ending)
            mod.release_all(store, ended.id)
            report_to_parent(mod, store, ended)
            {:rolled_back, ending}

          {:error, _} ->
            :ended
        end

      {:error, errors} ->
        _ =
          mod.transition(store, record.id, [record.status], :unwind_blocked, %{
            error: errors,
            intent: intent
          })
          |> tap(fn
            {:ok, _} -> emit_status(record, :unwind_blocked)
            _ -> :ok
          end)

        {:failed, errors}
    end
  end

  defp report_to_parent(mod, store, %{parent_id: pid, parent_signal: sig} = ended)
       when not is_nil(pid) and not is_nil(sig) do
    mod.deliver_signal(store, pid, sig, %{child_id: ended.id, status: ended.status})
    :ok
  end

  defp report_to_parent(_mod, _store, _ended), do: :ok

  # Additive telemetry: run_status_changed on every successful Status
  # transition. Fire-and-forget (Emit.emit/2 never raises); never alters the
  # transition result.
  defp emit_status(record, to, run_id \\ nil)

  defp emit_status(%{id: id, status: from}, to, _run_id),
    do: AshPPlan.Telemetry.Emit.emit(EmitEvent.run_status_changed(id, from, to), topic: id)

  defp emit_status(_record, to, run_id) when not is_nil(run_id),
    do: AshPPlan.Telemetry.Emit.emit(EmitEvent.run_status_changed(run_id, nil, to), topic: run_id)

  defp emit_status(_record, _to, _run_id), do: :ok

  defp status_of(mod, store, run_id) do
    case mod.get_run(store, run_id) do
      %{status: s} -> s
      nil -> nil
    end
  end

  @max_policy_steps 1_000

  @doc """
  Drive a run by a FOND policy instead of sealing a step and picking the next by position.

  Options: `policy:` (a `PolicyDriver`, required), `execute:` (`fn action, ctx -> {:ok, observed}`
  where `observed` is the FOND state the action produced; `ctx` carries `:run_id`, `:step`,
  `:state`), `max_steps:`, `claimer:`, `lease_ms:`.

  Each observed outcome is checked against the domain, then one decision is written to the
  ledger (a standing checkpoint keyed by decision index holding the `policy` fingerprint,
  `from`, `action`, `observed`). On replay a recorded decision is read, not executed again, and
  it must still be what the policy decides: a different policy or action is
  `{:refused, {:policy_replay_divergence, detail}}`. Refusals leave the run non-terminal:

    * `{:refused, {:inadmissible_policy, _}}` - before the claim, nothing executed
    * `{:refused, {:outcome_outside_policy_domain, _}}` - an outcome the domain does not admit
    * `{:refused, {:policy_replay_divergence, _}}`

  Reaching a goal completes the run with `%{goal: state, decisions: [...]}`. The policy grants no
  authority: it only names the next action; `execute:` is the caller's.
  """
  @spec drive_policy(term(), String.t(), keyword()) :: outcome()
  def drive_policy(store, run_id, opts) do
    mod = Run.store_module(opts)
    driver = Keyword.fetch!(opts, :policy)
    execute = Keyword.fetch!(opts, :execute)

    with :ok <- PolicyDriver.admit(driver),
         %{status: status} <- mod.get_run(store, run_id) do
      if Status.terminal?(status) do
        :ended
      else
        claim_policy(mod, store, run_id, driver, execute, opts)
      end
    else
      nil -> :not_found
      {:error, reason} -> {:refused, reason}
    end
  end

  defp claim_policy(mod, store, run_id, driver, execute, opts) do
    claimer = Keyword.get_lazy(opts, :claimer, fn -> "claim-" <> new_id() end)
    lease = Keyword.get(opts, :lease_ms, @lease_ms)

    case mod.claim(store, run_id, claimer, lease, Clock.now()) do
      :taken ->
        :taken

      {:ok, claimed} ->
        try do
          if Status.terminal?(claimed.status) do
            :ended
          else
            if Status.rolling_back?(claimed.status) or claimed.status == :unwind_blocked do
              {:refused, claimed.status}
            else
              env = %{
                mod: mod,
                store: store,
                id: run_id,
                driver: driver,
                execute: execute,
                ledger: mod.checkpoints(store, run_id),
                limit: Keyword.get(opts, :max_steps, @max_policy_steps)
              }

              policy_loop(env, driver.initial, 0, [])
            end
          end
        after
          mod.release_claim(store, run_id, claimer)
        end
    end
  end

  defp policy_loop(%{limit: limit}, _state, n, _acc) when n >= limit,
    do: {:refused, {:policy_step_limit, limit}}

  defp policy_loop(env, state, n, acc) do
    case PolicyDriver.decide(env.driver, state) do
      {:done, goal} ->
        finish_policy(env, goal, Enum.reverse(acc))

      {:error, reason} ->
        {:refused, reason}

      {:ok, action} ->
        key = Key.for_name({:policy_decision, n})

        case Map.get(env.ledger, key) do
          nil -> fresh_decision(env, {state, action, n, key}, acc)
          cp -> replay_decision(env, {state, action, n}, cp, acc)
        end
    end
  end

  defp fresh_decision(env, {state, action, n, key}, acc) do
    with {:ok, observed} <- env.execute.(action, %{run_id: env.id, step: n, state: state}),
         {:ok, observed} <- PolicyDriver.observe(env.driver, state, action, observed) do
      decision = decision(env.driver, n, state, action, observed)

      case env.mod.record(env.store, env.id, key, "policy-decision:#{n}", decision, %{
             name: {:policy_decision, n}
           }) do
        {:ok, cp} -> policy_loop(env, cp.output.observed, n + 1, [cp.output | acc])
        {:error, :terminal} -> :ended
        {:error, :cancelling} -> {:refused, :cancelling}
      end
    else
      {:error, {:outcome_outside_policy_domain, _} = reason} -> {:refused, reason}
      other -> {:failed, {:policy_execute_failed, other}}
    end
  end

  defp replay_decision(env, {state, action, n}, cp, acc) do
    rec = cp.output
    fp = PolicyDriver.fingerprint(env.driver)

    if rec.policy == fp and rec.from == state and rec.action == action do
      policy_loop(env, rec.observed, n + 1, [rec | acc])
    else
      {:refused,
       {:policy_replay_divergence,
        %{step: n, recorded: rec, decided: %{from: state, action: action, policy: fp}}}}
    end
  end

  defp decision(driver, n, from, action, observed),
    do: %{
      step: n,
      policy: PolicyDriver.fingerprint(driver),
      from: from,
      action: action,
      observed: observed
    }

  defp finish_policy(env, goal, decisions) do
    result = %{goal: goal, decisions: decisions}
    from = status_of(env.mod, env.store, env.id)

    case env.mod.transition(env.store, env.id, [:pending, :waiting, :polling], :completed, %{
           result: result
         }) do
      {:ok, ended} ->
        emit_status(%{status: from}, :completed, env.id)
        finish(env.mod, env.store, ended, {:completed, result})

      {:error, _} ->
        :ended
    end
  end

  @doc """
  Deliver a signal to a run (consume-once, FIFO per name). A signal for a run that does not
  exist (including any non-binary run id) is a typed error, not a stored orphan: the row would
  sit unconsumed forever and the caller would believe delivery happened. A signal for a run
  in a terminal status (`:completed`/`:failed`/`:cancelled`) is likewise refused with
  `{:error, {:run_terminal, status}}` - `:cancelling`/`:unwinding` runs still accept signals
  (cancel/unwind handshakes may need them); only terminal is an orphan class.
  """
  @spec signal(term(), term(), String.t(), term(), keyword()) ::
          {:ok, AshPPlan.Reactor.Durable.Signal.t()}
          | {:error, :no_such_run | {:run_terminal, Status.t()}}
  def signal(store, run_id, name, payload, opts \\ []) do
    mod = Run.store_module(opts)

    case mod.get_run(store, run_id) do
      nil ->
        {:error, :no_such_run}

      %{status: status} ->
        if Status.terminal?(status) do
          {:error, {:run_terminal, status}}
        else
          mod.deliver_signal(store, run_id, name, payload)
        end
    end
  end

  @doc """
  Make a parked run's status honest: a parked run that is runnable now goes back to `:pending`.
  Scheduling itself is level-triggered, so this only moves the label.
  """
  @spec wake(term(), String.t(), keyword()) :: :ok | :ended | :not_found
  def wake(store, run_id, opts \\ []) do
    mod = Run.store_module(opts)

    case mod.get_run(store, run_id) do
      nil ->
        :not_found

      %{status: s} = r ->
        cond do
          Status.terminal?(s) ->
            :ended

          Status.parked?(s) and runnable?(store, r, Clock.now(), opts) ->
            case mod.transition(store, run_id, [s], :pending, %{}) do
              {:ok, _} -> emit_status(r, :pending)
              {:error, _} -> :ok
            end

            :ok

          true ->
            :ok
        end
    end
  end

  @doc """
  Cancel a run (from pending|waiting|polling), propagating to its non-terminal children.

  Cancel CLAIMS the run (claimer `cancel-...`) before transitioning, so it serializes against
  `Migration.apply`'s `migration-...` claim through the store's claim CAS: whichever wins,
  the loser gets `:taken`. A cancel that loses the race is refused with
  `{:error, {:claim_held, run_id}}`; a migration that loses simply never starts. Cancelling an
  in-flight ATTEMPT is unaffected: the attempt's claim does not block a cancel.
  """
  @spec cancel(term(), String.t(), keyword()) ::
          {:ok, AshPPlan.Reactor.Durable.Record.t()}
          | {:error, :no_such_run | :not_cancellable | {:claim_held, String.t()}}
  def cancel(store, run_id, opts \\ []) do
    mod = Run.store_module(opts)
    claimer = "cancel-" <> inspect(self())

    case mod.get_run(store, run_id) do
      nil ->
        {:error, :no_such_run}

      %{status: s} = record ->
        cond do
          not Status.cancellable?(s) ->
            {:error, :not_cancellable}

          match?(%{claimed_by: <<"migration-", _::binary>>}, record) ->
            # Fast path: the stale read already shows a migration claim; skip the CAS.
            {:error, {:claim_held, run_id}}

          true ->
            case mod.claim(store, run_id, claimer, @lease_ms, Clock.now()) do
              :taken ->
                # The CAS lost: re-read to learn who holds the claim now. A live MIGRATION
                # claim wins exclusively; an in-flight ATTEMPT claim does not (cancel
                # mid-attempt wins and the attempt's forward transitions then fail on the
                # status guard).
                re = mod.get_run(store, run_id)

                if match?(%{claimed_by: <<"migration-", _::binary>>}, re),
                  do: {:error, {:claim_held, run_id}},
                  else: {:steal, re}

              {:ok, claimed} ->
                {:claimed, claimed}

              other ->
                other
            end
            |> case do
              {:steal, _re} ->
                # Not ours and not a migration: an in-flight attempt held it. Cancel wins
                # (the attempt's forward transitions then fail on the status guard); the
                # foreign claim is left alone.
                cancel_transition(mod, store, run_id, opts)

              {:claimed, _claimed} ->
                try do
                  cancel_transition(mod, store, run_id, opts)
                after
                  mod.release_claim(store, run_id, claimer)
                end

              {:error, _} = err ->
                err
            end
        end
    end
  end

  defp cancel_transition(mod, store, run_id, opts) do
    from = status_of(mod, store, run_id)

    case mod.transition(store, run_id, [:pending, :waiting, :polling], :cancelling, %{}) do
      {:ok, rec} ->
        emit_status(%{status: from}, :cancelling, run_id)
        cancel_children(mod, store, run_id, opts)
        {:ok, rec}

      {:error, _} ->
        {:error, :not_cancellable}
    end
  end

  defp cancel_children(mod, store, run_id, opts) do
    for %{id: id, parent_id: ^run_id} <- mod.list_runs(store) do
      cancel(store, id, opts)
    end

    :ok
  end

  @doc "Fetch a run record (or nil)."
  def fetch(store, id, opts \\ []), do: Run.store_module(opts).get_run(store, id)

  @doc """
  Standing checkpoints of a run, in checkpoint order. `$intent` rows are
  filtered: they are intent metadata, not step outputs.
  """
  def steps(store, run_id, opts \\ []) do
    store
    |> Run.store_module(opts).standing(run_id)
    |> Enum.reject(&Key.intent_row?/1)
  end

  @doc "Level-triggered: should an attempt at this run do anything at `now`?"
  @spec runnable?(term(), AshPPlan.Reactor.Durable.Record.t(), DateTime.t(), keyword()) ::
          boolean()
  def runnable?(store, record, now, opts \\ []) do
    mod = Run.store_module(opts)
    s = record.status

    cond do
      Status.terminal?(s) or s == :unwind_blocked ->
        false

      held?(record, now, opts) ->
        false

      Status.rolling_back?(s) ->
        true

      record.claimed_at != nil ->
        true

      s == :pending ->
        true

      Status.parked?(s) ->
        signal_waiting?(mod, store, record) or waiter_due?(mod, store, record, now)

      true ->
        false
    end
  end

  # The lease lives on the record (persisted at claim time). A claimed record with a nil
  # `lease_until` fails CLOSED: it is held forever, never silently re-runnable.
  defp held?(%{claimed_at: nil}, _now, _opts), do: false
  defp held?(%{lease_until: nil}, _now, _opts), do: true
  defp held?(%{lease_until: until}, now, _opts), do: DateTime.compare(now, until) == :lt

  # Name-matched wake (fnox v26.11.16 S02-M5): a parked run is runnable on a signal only when an
  # UNCONSUMED signal carries the name of one of its parked `:signal` waiters. A stray or
  # duplicate signal with a non-matching name is NOT a wake: it stays stored, unconsumed, for a
  # later waiter of that name (nothing is dropped), and a scheduler draining `runnable/3` does not
  # spin re-parking the run. A parked run holding NO `:signal` waiter is name-agnostic (there is
  # no name to match against), so any unconsumed signal wakes it as before.
  defp signal_waiting?(mod, store, record) do
    pending = for s <- mod.signals(store, record.id), is_nil(s.consumed_at), do: s.name

    case pending do
      [] ->
        false

      names ->
        case for(w <- mod.waiters(store, record.id), w.kind == :signal, do: w.name) do
          [] -> true
          waiting -> Enum.any?(waiting, &(&1 in names))
        end
    end
  end

  defp waiter_due?(mod, store, record, now) do
    Enum.any?(mod.waiters(store, record.id), fn w ->
      w.deadline != nil and DateTime.compare(w.deadline, now) != :gt
    end)
  end

  @doc "Ids of runnable runs at `now`, ordered by seq."
  @spec runnable(term(), DateTime.t(), keyword()) :: [String.t()]
  def runnable(store, now, opts \\ []) do
    mod = Run.store_module(opts)

    store
    |> mod.list_runs()
    |> Enum.filter(&runnable?(store, &1, now, opts))
    |> Enum.sort_by(& &1.seq)
    |> Enum.map(& &1.id)
  end
end
