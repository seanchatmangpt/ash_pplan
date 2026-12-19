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
  `{:error, errors}`. `opts`:
  - `:context` (merged over the record context)
  - `:store_module` (store implementation module, default `AshPPlan.Reactor.Durable.Store.Ets`)
  - `:require_forward_receipt` (boolean, default `false`): when `true`, enforces a mandatory
    pre-`:tau` `FORWARD` receipt (`0xE897`) on every standing checkpoint before unwinding.
  """
  @spec run(term(), String.t(), keyword()) :: {:ok, [String.t()]} | {:error, [term()]}
  def run(store, run_id, opts \\ []) do
    mod = resolve_store_module(opts)

    case mod.get_run(store, run_id) do
      nil ->
        {:error, [{:no_such_run, run_id}]}

      record ->
        with :ok <- maybe_verify_forward_receipts(mod, store, record, opts),
             {:ok, context} <- prepare_ctx(mod, store, record, opts),
             {:ok, labels, _outcomes} <- unwind_with_outcomes(mod, store, record, context) do
          {:ok, labels}
        end
    end
  end

  defp prepare_ctx(mod, store, record, opts) do
    case prepare(mod, store, record, opts) do
      {:ok, context} -> {:ok, context}
      {:error, reason} -> {:error, [{:middleware_failed, reason}]}
    end
  end

  defp maybe_verify_forward_receipts(mod, store, record, opts) do
    if Keyword.get(opts, :require_forward_receipt, false) do
      standing =
        mod.standing(store, record.id)
        |> Enum.reject(&Key.intent_row?/1)

      missing =
        Enum.find(standing, :not_found, fn cp ->
          receipt = extract_checkpoint_forward_receipt(cp, opts)
          verify_pre_tau_forward_receipt(receipt) != :ok
        end)

      case missing do
        :not_found -> :ok
        cp -> {:error, [{:missing_forward_receipt, :"0xE897", cp.label}]}
      end
    else
      :ok
    end
  end

  defp extract_checkpoint_forward_receipt(cp, opts) do
    explicit = Keyword.get(opts, :forward_receipts, %{})

    Map.get(explicit, cp.step_key) ||
      Map.get(explicit, cp.label) ||
      get_in_map(cp.args, :forward_receipt) ||
      get_in_map(cp.output, :forward_receipt) ||
      %{
        receipt_kind: get_in_map(cp.args, :receipt_kind) || get_in_map(cp.output, :receipt_kind),
        forward_receipt_uri:
          get_in_map(cp.args, :forward_receipt_uri) ||
            get_in_map(cp.output, :forward_receipt_uri)
      }
  end

  defp get_in_map(map, key) when is_map(map), do: Map.get(map, key)
  defp get_in_map(_, _), do: nil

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
    kind_wire =
      case outcome do
        :compensated -> "COMPENSATED"
        :counter_action_recorded -> "COUNTER_ACTION_RECORDED"
        :algedonic_escalation -> "ALGEDONIC_ESCALATION"
      end

    encode_receipt(kind_wire, comp_uri, refusal_code, meta)
  end

  def build_compensation_receipt(_outcome, _uri, _code, _meta), do: {:error, :"0xE897"}

  defp encode_receipt(kind_wire, "ni:///sha-512;" <> b64 = comp_uri, refusal_code, meta)
       when is_binary(kind_wire) and byte_size(b64) == 86 and is_map(meta) do
    if Map.get(meta, :erase_history, false) do
      {:error, :"0xE897"}
    else
      hashed_body = %{
        receipt_kind: kind_wire,
        compensates_receipt_uri: comp_uri,
        triggering_refusal_code: to_string(refusal_code),
        append_only: true,
        meta: Map.delete(meta, :unwound_at)
      }

      body = %{hashed_body | meta: meta}

      digest =
        "ni:///sha-512;" <>
          Base.url_encode64(
            :crypto.hash(:sha512, :erlang.term_to_binary(hashed_body, [:deterministic])),
            padding: false
          )

      {:ok, Map.put(body, :receipt_uri, digest)}
    end
  end

  defp encode_receipt(_kind_wire, _uri, _code, _meta), do: {:error, :"0xE897"}

  @doc """
  Verify a mandatory pre-`:tau` `FORWARD` receipt (`0xE897`).

  Accepts a receipt map or segment map carrying `receipt_kind: "FORWARD"` (or `:FORWARD`)
  and a valid 86-character unpadded Base64url `ni:///sha-512;` URI (`envelope_digest_ni`,
  `receipt_uri`, or `forward_receipt_uri`). Refuses missing, non-`FORWARD`, or malformed
  receipts with `{:error, :"0xE897"}`.
  """
  @spec verify_pre_tau_forward_receipt(term()) :: :ok | {:error, :"0xE897"}
  def verify_pre_tau_forward_receipt(%{forward_receipt: receipt}) when is_map(receipt) do
    verify_pre_tau_forward_receipt(receipt)
  end

  def verify_pre_tau_forward_receipt(%{receipt: receipt} = seg) when is_map(receipt) do
    case verify_pre_tau_forward_receipt(receipt) do
      :ok ->
        uri = Map.get(seg, :forward_receipt_uri)

        if is_nil(uri) or valid_ni_sha512?(uri) do
          :ok
        else
          {:error, :"0xE897"}
        end

      err ->
        err
    end
  end

  def verify_pre_tau_forward_receipt(receipt) when is_map(receipt) do
    kind = Map.get(receipt, :receipt_kind) || Map.get(receipt, "receipt_kind")

    uri =
      Map.get(receipt, :envelope_digest_ni) ||
        Map.get(receipt, "envelope_digest_ni") ||
        Map.get(receipt, :receipt_uri) ||
        Map.get(receipt, "receipt_uri") ||
        Map.get(receipt, :forward_receipt_uri) ||
        Map.get(receipt, "forward_receipt_uri")

    if kind in ["FORWARD", :FORWARD] and valid_ni_sha512?(uri) do
      :ok
    else
      {:error, :"0xE897"}
    end
  end

  def verify_pre_tau_forward_receipt(_), do: {:error, :"0xE897"}

  @doc """
  Execute reverse-causal compensation across committed pre-`:tau` segments with
  mandatory `FORWARD` receipt verification (`0xE897`), idempotent zero-duplicate
  execution, and append-only 3-outcome compensation receipt emission.

  Returns `{:ok, %{unwound_segments: [term()], compensation_receipts: [map()], duplicate_commits: 0}}`
  or `{:error, :"0xE897"}` if any segment lacks a valid pre-`:tau` `FORWARD` receipt.
  """
  @spec unwind_segments([map()], atom() | String.t(), keyword()) ::
          {:ok, map()} | {:error, :"0xE897"}
  def unwind_segments(segments, refusal_code, opts \\ [])
      when is_list(segments) and is_list(opts) do
    case Enum.find_value(segments, fn seg ->
           if verify_pre_tau_forward_receipt(seg) != :ok, do: {:bad, seg}
         end) do
      nil ->
        ordered =
          if Keyword.get(opts, :already_reversed?, false),
            do: segments,
            else: Enum.reverse(segments)

        seen_init =
          opts
          |> Keyword.get(:already_unwound, MapSet.new())
          |> MapSet.new()

        known_comps = Keyword.get(opts, :known_compensators, %{})
        ctx = Keyword.get(opts, :context, %{})
        at = AshPPlan.Reactor.Durable.Clock.now()

        {rev_unwound, rev_receipts, _seen} =
          Enum.reduce(ordered, {[], [], seen_init}, fn seg, {unw, rcpts, seen} ->
            key = segment_dedup_key(seg)

            if MapSet.member?(seen, key) do
              {unw, rcpts, seen}
            else
              outcome = invoke_segment_compensator(seg, known_comps, ctx)
              fwd_uri = extract_forward_uri(seg)

              {:ok, rcpt} =
                build_compensation_receipt(outcome, fwd_uri, refusal_code, %{
                  segment: Map.get(seg, :segment_name) || Map.get(seg, :name) || key,
                  unwound_at: at
                })

              if outcome == :algedonic_escalation do
                {unw, [rcpt | rcpts], seen}
              else
                {[key | unw], [rcpt | rcpts], MapSet.put(seen, key)}
              end
            end
          end)

        {:ok,
         %{
           unwound_segments: Enum.reverse(rev_unwound),
           compensation_receipts: Enum.reverse(rev_receipts),
           duplicate_commits: 0
         }}

      _invalid ->
        {:error, :"0xE897"}
    end
  end

  @doc """
  Run durable store unwind (`run/3`) enforcing mandatory pre-`:tau` `FORWARD` receipts
  (`0xE897`) and returning emitted append-only receipts alongside any unresolved labels.

  Checkpoints whose `undo/4` succeeded and were marked undone emit `"COMPENSATED"`
  via `build_compensation_receipt/4`. Non-undoable carried-forward checkpoints
  (`undoable?/1` returning `{:ok, false}`) emit `"SKIPPED_NON_UNDOABLE"` with
  `meta: %{segment: label, undoable: false}` instead of being stamped `"COMPENSATED"`.
  Unresolved checkpoints and checkpoints already claimed by another concurrent unwind
  (`:taken`) emit no receipt.
  """
  @spec run_with_receipts(term(), String.t(), keyword()) ::
          {:ok, %{unresolved: [String.t()], compensation_receipts: [map()]}}
          | {:error, :"0xE897" | [term()]}
  def run_with_receipts(store, run_id, opts \\ []) do
    mod = resolve_store_module(opts)

    opts = Keyword.put_new(opts, :require_forward_receipt, true)
    refusal_code = Keyword.get(opts, :refusal_code, :"0xE897")

    case mod.get_run(store, run_id) do
      nil ->
        {:error, [{:no_such_run, run_id}]}

      record ->
        with :ok <- maybe_verify_forward_receipts(mod, store, record, opts),
             {:ok, context} <- prepare_ctx(mod, store, record, opts),
             {:ok, unresolved, outcomes} <- unwind_with_outcomes(mod, store, record, context),
             {:ok, receipts} <- build_run_receipts(outcomes, opts, refusal_code) do
          {:ok, %{unresolved: unresolved, compensation_receipts: receipts}}
        end
    end
  end

  defp resolve_store_module(opts) do
    case Keyword.fetch(opts, :store_module) do
      {:ok, m} ->
        AshPPlan.Reactor.Durable.Run.store_module(store_module: m)

      :error ->
        case Keyword.fetch(opts, :store_mod) do
          {:ok, m} -> AshPPlan.Reactor.Durable.Run.store_module(store_module: m)
          :error -> AshPPlan.Reactor.Durable.Run.store_module([])
        end
    end
  end

  defp build_run_receipts(outcomes, opts, refusal_code) do
    outcomes
    |> Enum.reduce_while({:ok, []}, fn outcome, {:ok, acc} ->
      case outcome do
        {:compensated, cp} ->
          fwd_uri = extract_forward_uri(extract_checkpoint_forward_receipt(cp, opts))

          case build_compensation_receipt(:compensated, fwd_uri, refusal_code, %{
                 segment: cp.label
               }) do
            {:ok, rcpt} -> {:cont, {:ok, [rcpt | acc]}}
            {:error, _} -> {:halt, {:error, :"0xE897"}}
          end

        {:skipped_non_undoable, cp} ->
          fwd_uri = extract_forward_uri(extract_checkpoint_forward_receipt(cp, opts))

          case encode_receipt("SKIPPED_NON_UNDOABLE", fwd_uri, refusal_code, %{
                 segment: cp.label,
                 undoable: false
               }) do
            {:ok, rcpt} -> {:cont, {:ok, [rcpt | acc]}}
            {:error, _} -> {:halt, {:error, :"0xE897"}}
          end

        {:unresolved, _cp} ->
          {:cont, {:ok, acc}}

        {:taken, _cp} ->
          {:cont, {:ok, acc}}

        {:error, _cp} ->
          {:cont, {:ok, acc}}
      end
    end)
    |> case do
      {:ok, rev_receipts} -> {:ok, Enum.reverse(rev_receipts)}
      {:error, _} = err -> err
    end
  end

  defp valid_ni_sha512?("ni:///sha-512;" <> b64) when byte_size(b64) == 86 do
    Regex.match?(~r/\A[A-Za-z0-9_-]{86}\z/, b64)
  end

  defp valid_ni_sha512?(_), do: false

  defp extract_forward_uri(%{forward_receipt: r}) when is_map(r), do: extract_forward_uri(r)

  defp extract_forward_uri(%{receipt: r} = seg) when is_map(r),
    do: Map.get(seg, :forward_receipt_uri) || extract_forward_uri(r)

  defp extract_forward_uri(map) when is_map(map) do
    Map.get(map, :envelope_digest_ni) ||
      Map.get(map, "envelope_digest_ni") ||
      Map.get(map, :receipt_uri) ||
      Map.get(map, "receipt_uri") ||
      Map.get(map, :forward_receipt_uri) ||
      Map.get(map, "forward_receipt_uri")
  end

  defp extract_forward_uri(_), do: nil

  defp segment_dedup_key(seg) do
    Map.get(seg, :idempotency_key) ||
      Map.get(seg, :segment_name) ||
      Map.get(seg, :name) ||
      extract_forward_uri(seg)
  end

  defp invoke_segment_compensator(seg, known_comps, ctx) do
    comp =
      case Map.fetch(seg, :compensator) do
        {:ok, value} when not is_nil(value) -> value
        _ -> Map.get(known_comps, Map.get(seg, :known_compensator))
      end

    args = Map.get(seg, :compensator_args, %{})
    seg_label = Map.get(seg, :segment_name) || Map.get(seg, :name) || segment_dedup_key(seg)

    try do
      result =
        cond do
          is_function(comp, 1) ->
            comp.(args)

          is_function(comp, 2) ->
            comp.(args, ctx)

          match?({m, f, a} when is_atom(m) and is_atom(f) and is_list(a), comp) ->
            {m, f, a} = comp
            apply(m, f, [args | a])

          true ->
            {:error, {:missing_or_invalid_compensator, comp}}
        end

      case result do
        :ok ->
          :compensated

        {:ok, _} ->
          :compensated

        {:counter_action, _} ->
          :counter_action_recorded

        other ->
          Logger.warning(
            "durable unwind compensator returned unexpected result " <>
              "(segment=#{inspect(seg_label)}): #{inspect(other)}"
          )

          :algedonic_escalation
      end
    rescue
      exception ->
        Logger.warning(
          "durable unwind compensator raised (segment=#{inspect(seg_label)}): " <>
            Exception.format(:error, exception, __STACKTRACE__)
        )

        :algedonic_escalation
    catch
      kind, reason ->
        Logger.warning(
          "durable unwind compensator #{kind} (segment=#{inspect(seg_label)}): " <>
            Exception.format(kind, reason, __STACKTRACE__)
        )

        :algedonic_escalation
    end
  end

  defp unwind_with_outcomes(mod, store, record, context) do
    standing =
      mod.standing(store, record.id)
      |> Enum.reject(&Key.intent_row?/1)
      |> Enum.sort_by(& &1.seq, :desc)

    results = Enum.map(standing, &undo_checkpoint(mod, store, &1, context))

    {unresolved, errors} =
      results
      |> Enum.flat_map(fn {events, _outcome} -> events end)
      |> Enum.split_with(&match?({:unresolved, _}, &1))

    outcomes = Enum.map(results, fn {_events, outcome} -> outcome end)

    labels = Enum.map(unresolved, fn {:unresolved, label} -> label end)

    if labels != [] do
      Logger.warning(
        "durable unwind of #{record.id} left #{length(labels)} unresolved checkpoint(s): " <>
          Enum.join(labels, ", ")
      )
    end

    case errors do
      [] -> {:ok, labels, outcomes}
      errors -> {:error, errors}
    end
  end

  defp undo_checkpoint(mod, store, checkpoint, context) do
    case step_for(checkpoint) do
      nil ->
        {[{:unresolved, checkpoint.label}], {:unresolved, checkpoint}}

      step ->
        case undoable?(step) do
          {:ok, true} ->
            drive(mod, store, step, checkpoint, context)

          {:ok, false} ->
            {[], {:skipped_non_undoable, checkpoint}}

          {:error, {:undoable_check_failed, class}} ->
            Logger.warning(
              "durable unwind: undoable check failed for #{checkpoint.label}: #{inspect(class)}"
            )

            {[{:unresolved, checkpoint.label}], {:unresolved, checkpoint}}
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
    case Code.string_to_quoted(label, existing_atoms_only: true) do
      {:ok, ast} ->
        if Macro.quoted_literal?(ast) do
          {term, _} = Code.eval_quoted(ast)
          term
        else
          label
        end

      {:error, _reason} ->
        label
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
      :taken -> {[], {:taken, checkpoint}}
    end
  end

  defp run_undo(mod, store, _step, checkpoint, _context, @max_undo_count) do
    :ok = mod.release_undo(store, checkpoint.run_id, checkpoint.step_key)
    {[{:undo_retries_exceeded, checkpoint.label}], {:error, checkpoint}}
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
        case mod.mark_undone(
               store,
               checkpoint.run_id,
               checkpoint.step_key,
               AshPPlan.Reactor.Durable.Clock.now()
             ) do
          :ok ->
            {[], {:compensated, checkpoint}}

          {:ok, _} ->
            {[], {:compensated, checkpoint}}

          {:error, reason} ->
            _ = mod.release_undo(store, checkpoint.run_id, checkpoint.step_key)
            {[{:mark_undone_failed, checkpoint.label, reason}], {:error, checkpoint}}
        end

      :retry ->
        run_undo(mod, store, step, checkpoint, context, attempt + 1)

      {:retry, _reason} ->
        run_undo(mod, store, step, checkpoint, context, attempt + 1)

      {:error, reason} ->
        :ok = mod.release_undo(store, checkpoint.run_id, checkpoint.step_key)
        {[{:undo_failed, checkpoint.label, reason}], {:error, checkpoint}}

      other ->
        :ok = mod.release_undo(store, checkpoint.run_id, checkpoint.step_key)
        {[{:undo_failed, checkpoint.label, {:bad_undo_result, other}}], {:error, checkpoint}}
    end
  end
end
