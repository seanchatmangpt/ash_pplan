defmodule AshPPlan.Telemetry.Emit do
  @moduledoc """
  Behaviour for emitting telemetry events — the emission seam that lets
  existing modules publish telemetry without coupling them to a backend.

  ## Wiring points

  One line each; `Emit.emit/2` is fire-and-forget and never raises:

      # lib/ash_pplan/reactor/durable/engine.ex — after a checkpoint commits:
      AshPPlan.Telemetry.Emit.emit(
        %AshPPlan.Telemetry.Event.CheckpointCommitted{run_id: run_id, store: store},
        topic: run_id
      )

      # lib/ash_pplan/execution_receipt.ex — after a receipt is stored/observed:
      AshPPlan.Telemetry.Emit.emit(
        %AshPPlan.Telemetry.Event.ReceiptObserved{run_id: run_id, receipt_id: id},
        topic: run_id
      )

  Analogous one-liners exist for `RunStatusChanged` (state_machine.ex
  transition), `HazardTripped` (sa2a/subject_guard.ex), and `LeaseExpired`
  (reactor/durable/unwind.ex). The default impl is a no-op, so the calls are
  inert until a broadcaster-backed impl is admitted.

  ## Emission-point map

  Which engine site SHOULD emit which event.

  | Engine site                                        | Event type           | Constructor |
  |----------------------------------------------------|----------------------|-------------|
  | `reactor/durable/engine.ex` state transitions      | `run_status_changed` | `Emit.Event.run_status_changed/4` |
  | `reactor/durable/engine.ex` checkpoint commit      | `checkpoint_committed` | `Emit.Event.checkpoint_committed/3` |
  | `reactor/durable/health_gate.ex` refusal path      | `invariant_refused`  | `Emit.Event.invariant_refused/3` |
  | `reactor/durable/store/wal.ex` integrity errors (wired) | `wal_integrity` | `Emit.Event.wal_integrity/3` |
  | lease grant site (`fond/policy_supervisor.ex`)     | `lease_granted`      | `Emit.Event.lease_granted/2` |
  | lease release site (`fond/policy_supervisor.ex`)   | `lease_released`     | `Emit.Event.lease_released/2` |
  | `reactor/durable/unwind.ex` lease reclaim          | `lease_expired`      | `Emit.Event.lease_expired/2` |
  | `execution_receipt.ex` receipt observed            | `receipt_observed`   | `Emit.Event.receipt_observed/3` |
  | hazard/policy guard trip (`sa2a/subject_guard.ex`) | `hazard_tripped`     | `Emit.Event.hazard_tripped/3` |

  See Also: `AshPPlan.Telemetry.Event`, `AshPPlan.Telemetry.Emit.Event`,
  `AshPPlan.Telemetry.Emit.Noop`, `AshPPlan.Telemetry.Emit.BufferingEmitter`
  """

  require Logger

  @doc """
  Emits a typed event struct. `opts` must include `topic:`; returns `:ok`
  unconditionally (emission is advisory — never a failure path).
  """
  @callback emit(AshPPlan.Telemetry.Emit.Event.t(), keyword()) :: :ok

  @default_impl AshPPlan.Telemetry.Emit.Noop

  @doc """
  Dispatches an event to the configured emitter implementation (Application
  env `:ash_pplan, :emit_impl`, default `AshPPlan.Telemetry.Emit.Noop`).
  Fire-and-forget: never raises; returns `:ok` unconditionally (emission is
  advisory — never a failure path).
  """
  @spec emit(AshPPlan.Telemetry.Emit.Event.t(), keyword()) :: :ok
  def emit(event, opts) do
    impl = Application.get_env(:ash_pplan, :emit_impl, @default_impl)
    _ = impl.emit(event, opts)
    :ok
  rescue
    exception ->
      Logger.warning(
        "AshPPlan.Telemetry.Emit failed: #{Exception.format(:error, exception, __STACKTRACE__)}"
      )

      :ok
  catch
    :exit, reason ->
      Logger.warning("AshPPlan.Telemetry.Emit exited: #{inspect(reason)}")
      :ok
  end
end

defmodule AshPPlan.Telemetry.Emit.Noop do
  @moduledoc """
  Default `AshPPlan.Telemetry.Emit` implementation — a no-op.

  Emission is inert until a broadcaster-backed impl is admitted. This keeps
  the wiring calls in existing modules zero-cost and side-effect free out of
  the box.
  """

  @behaviour AshPPlan.Telemetry.Emit

  @impl AshPPlan.Telemetry.Emit
  def emit(_event, _opts), do: :ok
end

defmodule AshPPlan.Telemetry.Emit.Broadcaster do
  @moduledoc """
  `AshPPlan.Telemetry.Emit` implementation backed by `AshPPlan.Telemetry.Broadcaster`.

  OTP-pure: relies only on `AshPPlan.Telemetry.Broadcaster` and Erlang/Elixir stdlib.
  Advisory: when the broadcaster server is not running, `emit/2` returns `:ok`
  silently without raising.

  When `topic != "wal:telemetry"` (and `:mirror` is not `false`), the event is
  also mirrored to `"wal:telemetry"` so fleet/COP observers receive live telemetry
  across all runs without duplicating when `topic == "wal:telemetry"`.
  """

  @behaviour AshPPlan.Telemetry.Emit

  require Logger

  alias AshPPlan.Telemetry.Broadcaster

  @global_topic "wal:telemetry"

  @impl AshPPlan.Telemetry.Emit
  @spec emit(AshPPlan.Telemetry.Emit.Event.t(), keyword()) :: :ok
  def emit(event, opts) do
    server = Keyword.get(opts, :server, Broadcaster)
    topic = Keyword.get(opts, :topic, @global_topic)
    mirror? = Keyword.get(opts, :mirror, true)

    try do
      Broadcaster.broadcast(server, topic, event)

      if mirror? and topic != @global_topic do
        Broadcaster.broadcast(server, @global_topic, event)
      end

      :ok
    catch
      :exit, {:noproc, _} ->
        :ok

      :exit, reason ->
        Logger.warning(
          "AshPPlan.Telemetry.Emit.Broadcaster exited " <>
            "(server=#{inspect(server)} topic=#{inspect(topic)}): #{inspect(reason)}"
        )

        :ok
    end
  end
end
