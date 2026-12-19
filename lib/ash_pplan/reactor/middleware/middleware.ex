defmodule AshPPlan.Reactor.Middleware.Identity do
  @moduledoc """
  Reactor middleware that refuses to start (or resume) a run whose context lost
  its workflow subject, and stamps the run identity onto the context.

  Because `init/1` runs on both first start and resumption, a run replayed by
  `AshPPlan.Reactor.Durable.Engine` is re-bound to the same subject it halted under.
  """

  use Reactor.Middleware

  @key AshPPlan.Reactor.context_key()

  @impl true
  def init(context) do
    case context do
      %{@key => %{subject: "ni:///sha-512;" <> _ = subject} = identity} ->
        {:ok, Map.put(context, @key, Map.put(identity, :bound_subject, subject))}

      _ ->
        {:error, %{reason: :missing_workflow_identity}}
    end
  end
end

defmodule AshPPlan.Reactor.Middleware.Evidence do
  @moduledoc """
  Reactor middleware that binds run evidence to the workflow subject through
  `AshPPlan.Workflow.Evidence` and emits the workflow telemetry event on
  completion, error and halt. The result a run returns is never altered, and
  evidence grants no authority.
  """

  use Reactor.Middleware

  require Logger

  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.Workflow.Evidence

  @key AshPPlan.Reactor.context_key()

  @impl true
  def complete(result, context) do
    emit(context, {:ok, result})
    {:ok, result}
  end

  @impl true
  def error(errors, context) do
    emit(context, {:error, errors})
    :ok
  end

  @impl true
  def halt(context) do
    emit(context, {:halted, %{state: :halted, intermediate_results: %{}}})
    {:ok, context}
  end

  defp emit(%{@key => %{subject: subject, workflow: workflow}} = context, outcome) do
    run_id = context |> Map.get(:run_id, "unknown") |> ExecutionReceipt.run_identifier()

    case Evidence.bind(%{id: subject, workflow: workflow},
           run_id: run_id,
           outcome: outcome,
           emit: true
         ) do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        Logger.warning("AshPPlan.Reactor.Middleware.Evidence bind failed: #{inspect(reason)}")
        :ok
    end
  end

  defp emit(_context, _outcome), do: :ok
end

defmodule AshPPlan.Reactor.Middleware.Observation do
  @moduledoc """
  Reactor middleware that observes every step of a run and resolves each observation to the
  same task subject carried by `AshPPlan.Reactor.enrich/3`.

  Per step lifecycle (`:start`, `:stop`, `:error`, `:halt`) it emits:

    * a `:telemetry` event `[:ash_pplan, :observation, :step, phase]` whose metadata carries
      `:subject_id`, `:task`, `:run_id`, and the matching `AshPPlan.ProcessEvidence.Event`;
    * an OpenTelemetry API span `ash_pplan.step` with attributes `semantic.task` and
      `semantic.subject_id` (a no-op without an SDK, real with one);
    * a structured `Logger` lifecycle line.

  On run completion it emits `[:ash_pplan, :observation, :run, :stop | :error | :halt]` with an
  `AshPPlan.ExecutionReceipt` and its PROV-O N-Triples (`ExecutionReceipt.to_rdf/1`) in metadata.

  When the run is a durable ledger run (`context.durable` set by
  `AshPPlan.Reactor.Durable.Run`) the run-level metadata also carries `:ledger_evidence`: one
  `AshPPlan.ProcessEvidence.Event` per standing checkpoint (`task_succeeded`, or
  `task_undone` for a checkpoint taken back), in checkpoint order, bound to the run's subject.
  `ledger_events/2` is the pure mapping. `task_succeeded` is the unified checkpoint term —
  `AshPPlan.Reactor.Durable.LedgerOCEL` names the same standing checkpoints `task_succeeded`
  too.

  Steps without workflow identity are skipped; the run result is never altered and observation
  grants no authority. `AshPPlan.Reactor.Middleware.Observation.Collector` is a real sink for
  tests: it attaches telemetry handlers and accumulates what was emitted.
  """

  use Reactor.Middleware

  require Logger

  alias AshPPlan.{ExecutionReceipt, ProcessEvidence.Event}
  alias AshPPlan.Reactor.Durable.{Clock, Key}

  @key AshPPlan.Reactor.context_key()
  @started :ash_pplan_observation_started
  @step_activities %{
    start: "task_attempted",
    stop: "task_succeeded",
    error: "task_failed",
    halt: "task_halted"
  }

  # opentelemetry_api is an optional dep: the span calls live in `Observation.Otel`, compiled
  # only when the API is present, so consumers without it (fnox platform path dep, v26.11.16
  # OI-01) load this middleware with telemetry only.
  @otel AshPPlan.Reactor.Middleware.Observation.Otel

  @doc "Telemetry event names this middleware emits."
  def events do
    steps = for p <- [:start, :stop, :error, :halt], do: [:ash_pplan, :observation, :step, p]
    runs = for p <- [:stop, :error, :halt], do: [:ash_pplan, :observation, :run, p]
    steps ++ runs
  end

  @impl true
  def init(context), do: {:ok, Map.put(context, @started, {Clock.now(), mono()})}

  @impl true
  def complete(result, context), do: run_done(:succeeded, :stop, result, context)

  @impl true
  def error(errors, context) do
    run_done(:failed, :error, errors, context)
    :ok
  end

  @impl true
  def halt(context) do
    run_done(:halted, :halt, :halted, context)
    {:ok, context}
  end

  @impl true
  def event(event, step, context) do
    case AshPPlan.Reactor.identity_of(step) do
      nil -> :ok
      identity -> observe(event, identity, step, context)
    end

    :ok
  end

  @doc """
  Map the ledger checkpoints (standing and taken back) of a durable run to `ProcessEvidence.Event`s.

  Returns `[]` for a context that is not a durable run or whose store cannot be read. Each event
  is `task_succeeded` (or `task_undone` once the checkpoint was taken back) over the
  `WorkflowRun` and a `Checkpoint` object named by the step label.
  """
  @spec ledger_events(map(), String.t() | nil) :: [Event.t()]
  def ledger_events(%{durable: %{store: store, store_module: mod, run_id: durable_id}}, subject) do
    run = "run:" <> ExecutionReceipt.run_identifier(durable_id)

    checkpoints =
      try do
        {:ok, mod.checkpoints(store, durable_id)}
      rescue
        exception ->
          log_checkpoint_failure(run, :error, exception, __STACKTRACE__)
          :error
      catch
        kind, reason ->
          log_checkpoint_failure(run, kind, reason, __STACKTRACE__)
          :error
      end

    case checkpoints do
      {:ok, map} ->
        map
        |> Map.values()
        # intent rows are idempotency metadata, never step outputs: filtered from
        # replay and from process evidence (same law as Engine.steps/3).
        |> Enum.reject(&Key.intent_row?/1)
        |> Enum.sort_by(& &1.seq)
        |> Enum.map(fn cp ->
          %Event{
            id: "#{run}/#{cp.label}/ledger",
            activity: if(cp.undone_at, do: "task_undone", else: "task_succeeded"),
            timestamp: cp.undone_at || Clock.now(),
            objects: [
              {"WorkflowRun", run, "run"},
              {"Checkpoint", "cp:" <> cp.label, "checkpoint"}
            ],
            attributes: %{step: cp.label, seq: cp.seq},
            subject_id: subject
          }
        end)

      :error ->
        []
    end
  end

  def ledger_events(_context, _subject), do: []

  defp observe({:run_start, _args}, identity, _step, context) do
    span_start(identity)
    step_emit(:start, identity, context, nil)
  end

  defp observe({:run_complete, _r}, identity, _step, context) do
    span_end(identity, :ok)
    step_emit(:stop, identity, context, nil)
  end

  defp observe({:run_error, err}, identity, _step, context) do
    span_end(identity, {:error, err})
    step_emit(:error, identity, context, err)
  end

  defp observe({:run_halt, _}, identity, _step, context) do
    span_end(identity, :ok)
    step_emit(:halt, identity, context, nil)
  end

  defp observe(_other, _identity, _step, _context), do: :ok

  defp step_emit(phase, identity, context, err) do
    run_id = run_id(context)

    meta = %{
      subject_id: identity.subject,
      task: identity.task,
      workflow: identity.workflow,
      capability: identity.capability,
      run_id: run_id,
      evidence: evidence(phase, identity, run_id),
      error: err
    }

    level = if phase == :error, do: :error, else: :info

    Logger.log(level, fn ->
      "ash_pplan.step phase=#{phase} task=#{identity.task} subject=#{identity.subject} run=#{run_id}"
    end)

    :telemetry.execute(
      [:ash_pplan, :observation, :step, phase],
      %{system_time: Clock.system_time()},
      meta
    )
  end

  defp evidence(phase, identity, run_id) do
    run = "run:" <> run_id

    %Event{
      id: "#{run}/#{identity.task}/#{phase}",
      activity: @step_activities[phase],
      timestamp: Clock.now(),
      objects: [
        {"WorkflowRun", run, "run"},
        {"Capability", "cap:" <> to_string(identity.capability), "capability"}
      ],
      attributes: %{task: identity.task, phase: Atom.to_string(phase)},
      subject_id: identity.subject
    }
  end

  defp run_done(status, phase, payload, context) do
    case context do
      %{@key => %{subject: subject, workflow: workflow}} ->
        {started_at, mono0} = Map.get(context, @started, {Clock.now(), mono()})
        run_id = run_id(context)

        receipt = %ExecutionReceipt{
          plan_iri: AshPPlan.Workflow.Evidence.plan_iri(subject),
          run_id: run_id,
          status: status,
          started_at: started_at,
          finished_at: Clock.now(),
          duration_us: max(mono() - mono0, 0),
          # Same canonical digest as the direct execution path: the middleware
          # outcome is normalized to a Reactor outcome shape and delegated to
          # the public outcome_digest/1, so identical observations via either
          # path share a content address (never inspect-hash divergence).
          outcome_digest: ExecutionReceipt.outcome_digest(outcome_shape(status, payload))
        }

        Logger.info(fn ->
          "ash_pplan.run phase=#{phase} status=#{status} subject=#{subject} run=#{run_id}"
        end)

        :telemetry.execute(
          [:ash_pplan, :observation, :run, phase],
          %{duration_us: receipt.duration_us},
          %{
            subject_id: subject,
            workflow: workflow,
            run_id: run_id,
            receipt: receipt,
            prov: ExecutionReceipt.to_rdf(receipt),
            ledger_evidence: ledger_events(context, subject)
          }
        )

      _ ->
        :ok
    end

    {:ok, payload}
  end

  # Normalize the middleware's phase payload into the Reactor outcome shape
  # outcome_digest/1 understands, so both observation paths canonicalize
  # identically.
  defp outcome_shape(:succeeded, {:ok, _result} = outcome), do: outcome
  defp outcome_shape(:succeeded, {:ok, _result, _reactor} = outcome), do: outcome
  defp outcome_shape(:succeeded, {:error, _} = outcome), do: outcome
  defp outcome_shape(:succeeded, {:halted, _} = outcome), do: outcome
  defp outcome_shape(:succeeded, result), do: {:ok, result}
  defp outcome_shape(:failed, {:error, _} = outcome), do: outcome
  defp outcome_shape(:failed, errors), do: {:error, errors}
  defp outcome_shape(:halted, {:halted, _} = outcome), do: outcome
  defp outcome_shape(:halted, payload), do: {:halted, payload}
  defp outcome_shape(_other, payload), do: {:unknown, payload}

  defp log_checkpoint_failure(run, kind, reason, stacktrace) do
    Logger.warning(
      "ash_pplan.observation failed to read checkpoints for run=#{run}: " <>
        Exception.format(kind, reason, stacktrace)
    )
  end

  defp run_id(context),
    do: context |> Map.get(:run_id, "unknown") |> ExecutionReceipt.run_identifier()

  defp mono, do: System.monotonic_time(:microsecond)

  defp span_key(identity), do: {__MODULE__, :span, identity.task}

  defp span_start(identity) do
    if Code.ensure_loaded?(@otel) do
      Process.put(span_key(identity), apply(@otel, :start, [identity]))
    else
      :ok
    end
  end

  defp span_end(identity, outcome) do
    case Process.delete(span_key(identity)) do
      nil -> :ok
      ctx -> apply(@otel, :finish, [ctx, outcome])
    end
  end

  defmodule Collector do
    @moduledoc """
    Real sink for `AshPPlan.Reactor.Middleware.Observation`: an Agent plus telemetry handlers.
    """
    use Agent

    @doc "Start a collector and attach handlers for every observation event."
    def start do
      {:ok, pid} = Agent.start_link(fn -> [] end)
      id = {__MODULE__, pid}

      :telemetry.attach_many(
        id,
        AshPPlan.Reactor.Middleware.Observation.events(),
        &__MODULE__.handle/4,
        pid
      )

      {:ok, pid}
    end

    @doc "Detach handlers and stop."
    def stop(pid) do
      :telemetry.detach({__MODULE__, pid})
      Agent.stop(pid)
    end

    @doc "Collected `{event, measurements, metadata}` tuples in emission order."
    def events(pid), do: Agent.get(pid, &Enum.reverse/1)

    @doc false
    def handle(event, meas, meta, pid) do
      Agent.update(pid, &[{event, meas, meta} | &1])
    catch
      :exit, {:noproc, _} -> :ok
      :exit, {:shutdown, _} -> :ok
      :exit, {:normal, _} -> :ok
    end
  end
end

if Code.ensure_loaded?(OpenTelemetry.Tracer) do
  defmodule AshPPlan.Reactor.Middleware.Observation.Otel do
    @moduledoc """
    OpenTelemetry span seam for `AshPPlan.Reactor.Middleware.Observation`. Compiled only when
    `opentelemetry_api` (optional dep) is present; absent, the middleware emits telemetry only.
    """
    require OpenTelemetry.Tracer

    def start(identity) do
      OpenTelemetry.Tracer.start_span("ash_pplan.step", %{
        attributes: %{"semantic.task" => identity.task, "semantic.subject_id" => identity.subject}
      })
    end

    def finish(ctx, outcome) do
      case outcome do
        {:error, err} ->
          OpenTelemetry.Span.set_status(ctx, OpenTelemetry.status(:error, inspect(err)))

        _ ->
          :ok
      end

      OpenTelemetry.Span.end_span(ctx)
    end
  end
end
