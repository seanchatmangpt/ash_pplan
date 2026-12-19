defmodule AshPPlan.Reactor.Durable.HealthGate do
  @moduledoc """
  NASA JPL / Mars Rover execution dual: Command Defensiveness & Pre-Actuation Health Gates.

  Introduces an explicit three-phase lifecycle to step execution:
  1. `pre_check/2`: An isolated, side-effect-free assertion (margin >= 22%, lease fresh, circuit open).
  2. `actuate/2`: The singular boundary mutation or external call.
  3. `post_telemetry/3`: Outcome verification and receipt capture.

  Fails closed: when `pre_check/2` returns `{:error, reason}`, `run_fun/2` is
  never invoked, so actuation is genuinely skipped (verified: V5 P8, the
  refusal path runs before any actuation hook). The refusal value is
  `{:error, {:refused, {:health_gate_violation, reason}}}`.

  The former V5-P8 spec/return disagreement is resolved: the `@spec` now
  declares `{:error, {:refused, term()} | term()}`, matching the
  implementation's `{:error, _}` wrapping (alignment landed).

  A step impl whose `pre_check/2` returns a non-`:ok`/non-`{:error, _}`
  value (e.g. an atom) is NOT a silent passthrough: it raises
  `CaseClauseError` (no catch-all clause on the pre-check result; FA2 probe
  2026-11-07: `pre_check/2 -> :weird` rescues as
  `%CaseClauseError{term: :weird}`). Steps without an `impl` key or without
  `function_exported?/3`-visible `pre_check/2` are never gated.
  """

  @doc """
  Executes a step through the three-phase JPL health lifecycle.
  """
  @spec execute(term(), term(), map(), (term(), map() -> {:ok, term()} | {:error, term()})) ::
          {:ok, term()} | {:error, {:refused, term()} | term()}
  def execute(step, arguments, context, run_fun) do
    step_impl =
      case step do
        %{impl: {impl, _opts}} -> impl
        %{impl: impl} -> impl
        impl when is_atom(impl) -> impl
        {impl, _opts} -> impl
        _ -> step
      end

    case validate_impl(step_impl) do
      {:error, _} = refused ->
        emit_refused(context, {:health_gate, :invalid_impl})
        refused

      :ok ->
        case run_pre_check(step_impl, arguments, context) do
          :ok ->
            case run_fun.(arguments, context) do
              {:ok, value} = success ->
                run_post_telemetry(step_impl, value, arguments, context)
                success

              {:obligation, obligation} = obl ->
                run_post_telemetry(step_impl, obligation, arguments, context)
                obl

              {:ok, value, _steps} = success ->
                run_post_telemetry(step_impl, value, arguments, context)
                success

              {:error, _reason} = error ->
                error

              other ->
                other
            end

          {:error, reason} ->
            emit_refused(context, reason)
            {:error, {:refused, {:health_gate_violation, reason}}}
        end
    end
  end

  # Fail-closed: a step impl we cannot identify is a refusal, not a silent bypass. A nil impl
  # is a documented no-impl passthrough (nothing to pre-check).
  defp validate_impl(impl) when is_atom(impl) and not is_nil(impl), do: :ok
  defp validate_impl(nil), do: :ok

  defp validate_impl(impl), do: {:error, {:refused, {:health_gate_invalid_impl, impl}}}

  defp run_pre_check(step_impl, arguments, context)
       when is_atom(step_impl) and not is_nil(step_impl) do
    # function_exported?/3 never loads a module: an unloaded impl would silently skip its gate.
    if Code.ensure_loaded?(step_impl) and function_exported?(step_impl, :pre_check, 2) do
      step_impl.pre_check(arguments, context)
    else
      :ok
    end
  end

  defp run_pre_check(_step_impl, _arguments, _context), do: :ok

  defp run_post_telemetry(step_impl, value, arguments, context)
       when is_atom(step_impl) and not is_nil(step_impl) do
    if Code.ensure_loaded?(step_impl) and function_exported?(step_impl, :post_telemetry, 3) do
      step_impl.post_telemetry(value, arguments, context)
    else
      :ok
    end
  end

  defp run_post_telemetry(_step_impl, _value, _arguments, _context), do: :ok

  # Additive telemetry: invariant_refused on the fail-closed refusal paths.
  # Fire-and-forget (never raises); never alters the refusal value.
  defp emit_refused(context, reason) do
    run_id =
      case context do
        %{durable: %{run_id: run_id}} -> run_id
        _ -> nil
      end

    AshPPlan.Telemetry.Emit.emit(
      AshPPlan.Telemetry.Emit.Event.invariant_refused(
        run_id,
        {:health_gate, :pre_check},
        detail: reason
      ),
      topic: run_id
    )
  end
end

defmodule AshPPlan.Reactor.Durable.LeaseMonitor do
  @moduledoc """
  Erlang OTP release principle: Monotonic Ephemeral Leases as Heartbeat Claims.

  Structures execution leases as `{owner_pid, epoch, ref}` with BEAM `Process.monitor/1`.
  If a worker dies, the `:DOWN` monitor signal marks the lease abandoned — no polling
  window, no 30-second zombie wait on worker crash.

  ## Verified behavior (V5 probe P9, 2026-11-07 — /tmp/v5_out.txt)

  - Holder kill releases the lease in ~16ms via the `:DOWN` monitor trip.
  - 50 concurrent claims on one run yield exactly 1 winner and 49 losers
    (GenServer serialization — exclusive by construction).
  - Heartbeat by a non-holder returns `{:error, :not_held}`; release by a
    non-holder is a no-op `:ok`; terminal state is `:vacant`.

  ### Soak distribution (F4 court, `test/durable/lease_monitor_soak_test.exs`, 2026-11-07)

  - Kill→release latency over 50 sequential cycles (bounded poll on vacancy,
    no sleeps): p50 ≈ 5µs, p95 ≈ 63µs, p99 ≈ 214µs, max ≈ 214µs — the
    monitor-trip release is sub-millisecond class, well inside the ~16ms
    single-shot probe above.
  - 200 concurrent claim attempts on one run, 10 rounds: exactly one winner
    (epoch 1) every round; losers get `{:error, {:claimed, holder, epoch}}`.
  - Renew-vs-steal interleaving (100 ops): holder heartbeat always succeeds and
    advances the epoch monotonically; non-holder claim is refused while held.
    A non-holder acquires the lease only after a lapse — explicit `release/3`
    or holder death (`:DOWN` trip). There is no other steal path.
  - Table hygiene: 100 grant/release cycles and 100 crashed holders each return
    the lease table and monitor map to exactly baseline size (0/0) — released
    and monitor-dead entries do not accumulate.
  - No clock in the loop: leases lapse on liveness (monitor), never on time;
    the court injects no timers, it polls observables under bounded deadlines.

  ### Multi-node truth (documented, not claimed)

  `Process.monitor/1` cannot span BEAM nodes — monitoring a remote pid fails
  immediately. This module therefore provides **no cross-node mutual
  exclusion**: a holder's death on another node is invisible here and the lease
  stays held until manual release. Cross-node leases require the
  store-behaviour clustering seam (a shared, liveness-aware store with its own
  takeover law). That seam **does not exist** in this codebase; this module is
  single-node only.
  """

  use GenServer

  defstruct [:table, :monitors]

  @name __MODULE__

  # Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, @name))
  end

  @doc "Attempts to claim a run for `pid` under a monotonic epoch. Returns `{:ok, epoch}`, `{:error, {:claimed, holder, epoch}}`, or `{:error, :invalid_run_id}`."
  def claim(server \\ @name, run_id, pid)

  def claim(_server, nil, pid) when is_pid(pid), do: {:error, :invalid_run_id}

  def claim(server, run_id, pid) when not is_nil(run_id) and is_pid(pid) do
    GenServer.call(server, {:claim, run_id, pid})
  end

  @doc "Releases a run claim for `pid`."
  def release(server \\ @name, run_id, pid) when is_pid(pid) do
    GenServer.call(server, {:release, run_id, pid})
  end

  @doc "Heartbeat renewing the claim."
  def heartbeat(server \\ @name, run_id, pid) when is_pid(pid) do
    GenServer.call(server, {:heartbeat, run_id, pid})
  end

  @doc "Checks the current lease status of a run. Returns `{:held, pid, epoch}` or `:vacant`."
  def status(server \\ @name, run_id) do
    GenServer.call(server, {:status, run_id})
  end

  # Server Callbacks

  @impl true
  def init(_opts) do
    table = :ets.new(:ash_pplan_lease_claims, [:set, :private])
    {:ok, %__MODULE__{table: table, monitors: %{}}}
  end

  @impl true
  def handle_call({:claim, nil, _pid}, _from, state) do
    {:reply, {:error, :invalid_run_id}, state}
  end

  def handle_call({:claim, run_id, pid}, _from, state) do
    case :ets.lookup(state.table, run_id) do
      [{^run_id, held_pid, epoch, _ref}] when held_pid != pid ->
        {:reply, {:error, {:claimed, held_pid, epoch}}, state}

      [{^run_id, ^pid, epoch, _ref}] ->
        {:reply, {:ok, epoch}, state}

      [] ->
        ref = Process.monitor(pid)
        epoch = 1
        :ets.insert(state.table, {run_id, pid, epoch, ref})
        monitors = Map.put(state.monitors, ref, run_id)
        {:reply, {:ok, epoch}, %{state | monitors: monitors}}
    end
  end

  @impl true
  def handle_call({:release, run_id, pid}, _from, state) do
    case :ets.lookup(state.table, run_id) do
      [{^run_id, ^pid, _epoch, ref}] ->
        Process.demonitor(ref, [:flush])
        :ets.delete(state.table, run_id)
        monitors = Map.delete(state.monitors, ref)
        {:reply, :ok, %{state | monitors: monitors}}

      _ ->
        {:reply, :ok, state}
    end
  end

  @impl true
  def handle_call({:heartbeat, run_id, pid}, _from, state) do
    case :ets.lookup(state.table, run_id) do
      [{^run_id, ^pid, epoch, ref}] ->
        new_epoch = epoch + 1
        :ets.insert(state.table, {run_id, pid, new_epoch, ref})
        {:reply, {:ok, new_epoch}, state}

      _ ->
        {:reply, {:error, :not_held}, state}
    end
  end

  @impl true
  def handle_call({:status, run_id}, _from, state) do
    reply =
      case :ets.lookup(state.table, run_id) do
        [{^run_id, pid, epoch, _ref}] -> {:held, pid, epoch}
        [] -> :vacant
      end

    {:reply, reply, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.fetch(state.monitors, ref) do
      {:ok, run_id} ->
        :ets.delete(state.table, run_id)
        {:noreply, %{state | monitors: Map.delete(state.monitors, ref)}}

      :error ->
        {:noreply, state}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}
end
