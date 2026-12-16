defmodule AshPPlan.Reactor.Durable.Unwind do
  @moduledoc """
  Takes back the work a durable run left standing, newest checkpoint first.

  Reactor unwinds inside a live run from the undo stack it built. A rollback that must survive
  the process it started in has no executor entry point, so this walks the store's standing
  checkpoints directly. The `undone_at` marks written by `Store.claim_undo/4` are the progress
  log: a crash mid-rollback leaves the remaining checkpoints standing and the next call carries on
  from exactly there.

  Undo needs no rebuild of the reactor: each checkpoint snapshots its `impl` and `args`.
  The context is the record's context merged with `opts[:context]`, seeded with the workflow
  identity (so `AshPPlan.Reactor.Middleware.Identity` admits it) and the durable context.

  A failed undo leaves its checkpoint standing (`release_undo`) and is reported as an error; a
  checkpoint with no resolvable impl is reported unresolved and also left standing. A step that
  cannot `undo` stays standing by design (its effect is carried forward).

  Design derived from mbuhot/magma (MIT per its mix.exs), re-implemented.
  """

  require Logger

  alias AshPPlan.Reactor.Durable.Key
  alias AshPPlan.Reactor.Middleware.Identity
  alias AshPPlan.Workflow.Subject

  @max_undo_count 5
  @identity_key AshPPlan.Reactor.context_key()

  @doc """
  Take back every standing checkpoint of `run_id`. Returns `{:ok, unresolved_labels}` or
  `{:error, errors}`. `opts`: `:context` (merged over the record context), `:store_module`
  (store implementation module, default `AshPPlan.Reactor.Durable.Store.Ets`).
  """
  @spec run(term(), String.t(), keyword()) :: {:ok, [String.t()]} | {:error, [term()]}
  def run(store, run_id, opts \\ []) do
    mod =
      Keyword.get(opts, :store_module) || Keyword.get(opts, :store_mod) ||
        AshPPlan.Reactor.Durable.Store.Ets

    case mod.get_run(store, run_id) do
      nil ->
        {:error, [{:no_such_run, run_id}]}

      record ->
        case prepare(mod, store, record, opts) do
          {:ok, context} -> unwind(mod, store, record, context)
          {:error, reason} -> {:error, [{:middleware_failed, reason}]}
        end
    end
  end

  defp prepare(mod, store, record, opts) do
    checkpoints = mod.checkpoints(store, record.id) |> Map.new(fn {k, c} -> {k, c.output} end)

    context =
      (record.context || %{})
      |> Map.merge(Keyword.get(opts, :context, %{}))
      |> seed_identity(record)
      |> Map.put(:durable, %{
        store: store,
        store_module: mod,
        run_id: record.id,
        checkpoints: checkpoints
      })

    Identity.init(context)
  end

  defp seed_identity(%{@identity_key => %{subject: "ni:///sha-512;" <> _}} = context, _record),
    do: context

  defp seed_identity(%{@identity_key => %{subject: "sha256:" <> _}} = context, _record),
    do: context

  defp seed_identity(context, %{model: %AshPPlan.Workflow.Model{} = model}) do
    subject = Subject.bind(model)
    Map.put(context, @identity_key, %{subject: subject.id, workflow: model.name})
  end

  defp seed_identity(context, _record), do: context

  @doc """
  Build an append-only `PPLAN-SAGA-RFC-0001` 3-outcome compensation receipt (`0xE897`)
  causally linked to `compensates_receipt_uri` and `triggering_refusal_code`.
  """
  @spec build_compensation_receipt(atom(), String.t(), String.t() | atom(), map()) ::
          {:ok, map()} | {:error, atom()}
  def build_compensation_receipt(outcome, compensates_uri, refusal_code, meta \\ %{})

  def build_compensation_receipt(outcome, "ni:///sha-512;" <> b64 = comp_uri, refusal_code, meta)
      when outcome in [:compensated, :counter_action_recorded, :algedonic_escalation] and
             byte_size(b64) == 86 and is_map(meta) do
    if Map.get(meta, :erase_history, false) do
      {:error, :"0xE897"}
    else
      kind_wire =
        case outcome do
          :compensated -> "COMPENSATED"
          :counter_action_recorded -> "COUNTER_ACTION_RECORDED"
          :algedonic_escalation -> "ALGEDONIC_ESCALATION"
        end

      body = %{
        receipt_kind: kind_wire,
        compensates_receipt_uri: comp_uri,
        triggering_refusal_code: to_string(refusal_code),
        append_only: true,
        meta: meta
      }

      digest =
        "ni:///sha-512;" <>
          Base.url_encode64(:crypto.hash(:sha512, :erlang.term_to_binary(body)), padding: false)

      {:ok, Map.put(body, :receipt_uri, digest)}
    end
  end

  def build_compensation_receipt(_outcome, _uri, _code, _meta), do: {:error, :"0xE897"}

  defp unwind(mod, store, record, context) do
    standing =
      mod.standing(store, record.id)
      |> Enum.reject(&Key.intent_row?/1)
      |> Enum.sort_by(& &1.seq, :desc)

    {unresolved, errors} =
      standing
      |> Enum.flat_map(&undo_checkpoint(mod, store, &1, context))
      |> Enum.split_with(&match?({:unresolved, _}, &1))

    labels = Enum.map(unresolved, fn {:unresolved, label} -> label end)

    if labels != [] do
      Logger.warning(
        "durable unwind of #{record.id} left #{length(labels)} unresolved checkpoint(s): " <>
          Enum.join(labels, ", ")
      )
    end

    case errors do
      [] -> {:ok, labels}
      errors -> {:error, errors}
    end
  end

  defp undo_checkpoint(mod, store, checkpoint, context) do
    case step_for(checkpoint) do
      nil ->
        [{:unresolved, checkpoint.label}]

      step ->
        case undoable?(step) do
          {:ok, true} ->
            drive(mod, store, step, checkpoint, context)

          {:ok, false} ->
            []

          {:error, {:undoable_check_failed, class}} ->
            Logger.warning(
              "durable unwind: undoable check failed for #{checkpoint.label}: #{inspect(class)}"
            )

            [{:unresolved, checkpoint.label}]
        end
    end
  end

  defp step_for(%{impl: nil}), do: nil

  defp step_for(%{impl: impl, step_key: _} = checkpoint) do
    impl = if is_atom(impl), do: {impl, []}, else: impl

    case impl do
      {m, o} when is_atom(m) and is_list(o) ->
        if Code.ensure_loaded?(m) do
          %Reactor.Step{name: step_name(checkpoint), impl: impl, arguments: []}
        end

      _ ->
        nil
    end
  end

  # A checkpoint written without the name term (a bare store caller) still carries its
  # `inspect`ed label; a literal label is read back to the term, anything else stays the label.
  defp step_name(%{name: nil, label: label}) when is_binary(label) do
    with {:ok, ast} <- Code.string_to_quoted(label, existing_atoms_only: true),
         true <- Macro.quoted_literal?(ast) do
      {term, _} = Code.eval_quoted(ast)
      term
    else
      _ -> label
    end
  rescue
    ArgumentError -> label
  end

  defp step_name(%{name: nil, label: label}), do: label
  defp step_name(%{name: name}), do: name

  @spec undoable?(Reactor.Step.t()) ::
          {:ok, boolean()} | {:error, {:undoable_check_failed, atom()}}
  defp undoable?(step) do
    {:ok, Reactor.Step.can?(step, :undo)}
  rescue
    e in [FunctionClauseError, ArgumentError, UndefinedFunctionError] ->
      {:error, {:undoable_check_failed, e.__struct__}}
  end

  defp drive(mod, store, step, checkpoint, context) do
    # Claim before undoing: two racing rollbacks would otherwise both read the same standing row.
    case mod.claim_undo(
           store,
           checkpoint.run_id,
           checkpoint.step_key,
           AshPPlan.Reactor.Durable.Clock.now()
         ) do
      {:ok, claimed} -> run_undo(mod, store, step, claimed, context, 0)
      :taken -> []
    end
  end

  defp run_undo(mod, store, _step, checkpoint, _context, @max_undo_count) do
    :ok = mod.release_undo(store, checkpoint.run_id, checkpoint.step_key)
    [{:undo_retries_exceeded, checkpoint.label}]
  end

  defp run_undo(mod, store, step, checkpoint, context, attempt) do
    ctx = Map.put(context, :current_step, step)
    args = checkpoint.args || %{}

    result =
      try do
        Reactor.Step.undo(step, checkpoint.output, args, ctx)
      rescue
        e -> {:error, e}
      catch
        kind, reason -> {:error, {kind, reason}}
      end

    case result do
      :ok ->
        # Effect-then-mark: the durable `undone_at` is written only after the undo succeeded,
        # so a crash before the effect leaves the checkpoint standing and the undo re-runs.
        _ =
          mod.mark_undone(
            store,
            checkpoint.run_id,
            checkpoint.step_key,
            AshPPlan.Reactor.Durable.Clock.now()
          )

        []

      :retry ->
        run_undo(mod, store, step, checkpoint, context, attempt + 1)

      {:retry, _reason} ->
        run_undo(mod, store, step, checkpoint, context, attempt + 1)

      {:error, reason} ->
        :ok = mod.release_undo(store, checkpoint.run_id, checkpoint.step_key)
        [{:undo_failed, checkpoint.label, reason}]

      other ->
        :ok = mod.release_undo(store, checkpoint.run_id, checkpoint.step_key)
        [{:undo_failed, checkpoint.label, {:bad_undo_result, other}}]
    end
  end
end
