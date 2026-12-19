defmodule AshPPlan.Reactor.Durable.LedgerOCEL do
  @moduledoc """
  Export a durable run's standing checkpoint ledger as process-mining evidence.

  One event per standing checkpoint (activity `task_succeeded`, ordered by the ledger's
  monotonic `seq`), plus `run_started` / `run_ended` events carrying the run's terminal
  status. Events carry the workflow subject id when the run context holds one, so the
  export binds to the same subject the standing receipt will cite.

  `task_succeeded` is the unified checkpoint term across the codebase: the observation
  middleware's `ledger_events/2` names the same standing checkpoints `task_succeeded`
  too (a taken-back checkpoint is `task_undone` there). One concept, one event type.

  Honesty note: each `task_succeeded` event carries an `undone` attribute (whether the
  checkpoint has been taken back, `undone_at` set), so the digest and export bind the
  ledger's undo dimension — a taken-back checkpoint is never digest-indistinguishable
  from a standing one.

  Honesty note: checkpoint rows carry no wall-clock timestamps. By default (`timestamps:
  :stored`) events carry the run's STORED `claimed_at` anchor when one exists — so two
  exports of an unchanged ledger are timestamp-stable instead of re-sampling the clock
  at export time — falling back to export time only for un-claimed runs. `timestamps:
  :export` reproduces the old always-export-time behavior. There is still no stored
  PER-CHECKPOINT timestamp to emit (adding one would touch the ledger schema, not this
  module), so within one run the `seq` attribute remains the authoritative order and
  this caveat is load-bearing and stays. Design lineage: mbuhot/magma's ledger idea,
  re-implemented (see `docs/NOTICE.md`).
  """

  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Status}

  @spec events(term(), String.t(), keyword()) :: {:ok, [Event.t()]} | {:error, map()}
  def events(store, run_id, opts \\ []) do
    mod = AshPPlan.Reactor.Durable.Run.store_module(opts)
    opts = Keyword.put(opts, :store_module, mod)

    if Code.ensure_loaded?(mod) and function_exported?(mod, :snapshot, 2) do
      # O(1)-call snapshotted read: the store hands back the run and its standing
      # already seq-ascending from inside one GenServer message — no per-call sort.
      case mod.snapshot(store, run_id) do
        nil ->
          {:error, %{reason: :no_such_run, run_id: run_id}}

        {run, standing} ->
          {:ok, build_events(run, standing, _presorted = true, opts)}
      end
    else
      case Engine.fetch(store, run_id, opts) do
        nil ->
          {:error, %{reason: :no_such_run, run_id: run_id}}

        run ->
          {:ok, build_events(run, mod.standing(store, run_id), _presorted = false, opts)}
      end
    end
  end

  defp build_events(run, standing, presorted?, opts) do
    # `$intent` rows are intent metadata, not completed work - never task_succeeded events.
    standing = Enum.reject(standing, &AshPPlan.Reactor.Durable.Key.intent_row?/1)
    # `timestamps: :stored` (default): anchor every event on the run's stored
    # `claimed_at` when present (carried from the ledger, stable across exports);
    # only sample the clock when the run was never claimed. `:export` = legacy
    # export-time sampling.
    now =
      case {Keyword.get(opts, :timestamps, :stored), Map.get(run, :claimed_at)} do
        {:stored, %DateTime{} = claimed} ->
          claimed

        {:stored, nil} ->
          Clock.now()

        {:export, _claimed_at} ->
          Clock.now()

        {mode, claimed_at} ->
          raise ArgumentError,
                "invalid timestamp anchor: #{inspect(mode)}, #{inspect(claimed_at)}"
      end

    run_ref = "run:" <> run.id

    subject = get_in(run.context || %{}, [:ash_pplan_workflow, :subject])

    run_started =
      %Event{
        id: "#{run_ref}/started",
        activity: "run_started",
        timestamp: now,
        objects: [{"WorkflowRun", run_ref, "run"}],
        attributes: %{plan: run.plan_iri, seq: 0},
        subject_id: subject
      }

    # snapshot path: standing arrives seq-ascending, no sort. Fallback path: standing is
    # used sorted twice (step events in seq order, run_ended seq = max+1); sort once and
    # take max from the tail instead of a second full Enum.max pass over the list
    sorted = if presorted?, do: standing, else: Enum.sort_by(standing, & &1.seq)

    step_events =
      sorted
      |> Enum.map(fn cp ->
        %Event{
          id: "#{run_ref}/#{cp.label}@#{cp.seq}",
          activity: "task_succeeded",
          timestamp: now,
          objects: [
            {"WorkflowRun", run_ref, "run"},
            {"Step", "step:" <> cp.label, "step"},
            {"Realization", "impl:" <> impl_ref(cp.impl), "realization"}
          ],
          attributes: %{
            task: cp.label,
            undone: not is_nil(cp.undone_at),
            seq: cp.seq,
            output_digest:
              AshPPlan.Digest.hash(:erlang.term_to_binary(cp.output, [:deterministic]))
              |> AshPPlan.Digest.hex()
          },
          subject_id: subject
        }
      end)

    run_ended =
      if Status.terminal?(run.status) do
        [
          %Event{
            id: "#{run_ref}/ended",
            activity: "run_ended",
            timestamp: now,
            objects: [{"WorkflowRun", run_ref, "run"}],
            attributes: %{status: to_string(run.status), seq: max_seq(sorted) + 1},
            subject_id: subject
          }
        ]
      else
        []
      end

    [run_started] ++ step_events ++ run_ended
  end

  @spec export(term(), String.t(), keyword()) ::
          {:ok, String.t()} | {:error, map()}
  def export(store, run_id, opts \\ []) do
    with {:ok, events} <- events(store, run_id, opts) do
      AshPPlan.ProcessEvidence.export(events, :ocel2_json)
    end
  end

  @doc "Content digest over the exported evidence; changes if any standing output changes."
  @spec digest(term(), String.t(), keyword()) :: {:ok, String.t()} | {:error, map()}
  def digest(store, run_id, opts \\ []) do
    with {:ok, events} <- events(store, run_id, opts) do
      {:ok,
       events
       |> Enum.map(&{&1.id, &1.activity, &1.attributes})
       |> :erlang.term_to_binary([:deterministic])
       |> then(&AshPPlan.Digest.hash(&1))
       |> AshPPlan.Digest.hex()}
    end
  end

  defp impl_ref(nil), do: "unresolved"
  defp impl_ref({m, _opts}), do: Atom.to_string(m)
  defp impl_ref(m) when is_atom(m), do: Atom.to_string(m)
  defp impl_ref(other), do: inspect(other)

  defp max_seq([]), do: 0
  # input is seq-ascending; the max is the tail — no full pass
  defp max_seq(standing), do: List.last(standing).seq
end
