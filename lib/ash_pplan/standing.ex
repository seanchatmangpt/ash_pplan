defmodule AshPPlan.Standing do
  @moduledoc """
  Standing of one workflow run, as a library API:

      Standing = PlanCorrect and ExecutionCorrect and ObservedConsequenceCorrect

  Three verdict layers, each a reading of evidence or real state, never of a step's own claim:

    * `plan_correct/1` reads process-evidence events (`AshPPlan.ProcessEvidence.Event`): every
      executed task belongs to the model, ran after its dependencies, was executed by the
      provider the plan selected, and the executed outcome path is admissible under the FOND
      gates (`fond_gates`: a gate task whose outcome is not admitted must have no successor).
    * `execution_correct/1` compares an observed effect map with the wanted one (exactly once
      each); the caller reads the effect counters and collaborators, this module judges.
    * `observed_consequence_correct/1` judges named boolean checks over real post-state.

  `verdict/3` combines three layer verdicts; `standing/1` evaluates a run; `receipt/2` produces
  the five-field receipt `AshPPlan.Standing.Receipt` (identity, authority, consequence, replay,
  standing) with a hash-chained ledger digest (`AshPPlan.Standing.Chain`) and, by default, the
  OCEL 2.0 JSON digest and the guarded ex4pm validation of the run's process evidence.

  A run is a map:

    * `:events` - process-evidence events; `:model`, `:selection` (task id => provider);
      `:fond_gates` (list of `%{task:, admit: [outcome], successors: [task]}`, default `[]`)
    * `:execution` - `{observed, wanted}`; `:consequence` - keyword/list of `{name, boolean}`
    * `:run_id`, `:subject_id` (default: the events' subject), `:head`/`:base` (exact git SHAs,
      optional), `:repo`, `:observation` (post-state map recorded in the receipt)

  Nothing here grants DO authority: the receipt's authority ceiling is `CONSTRUCT` unless the
  caller names a lower one, and a `DO` ceiling is refused by the receipt validator.
  """

  require Logger

  alias AshPPlan.ProcessEvidence
  alias AshPPlan.ProcessEvidence.AshEx4pm
  alias AshPPlan.Standing.{Cached, Chain, Ladder, Receipt}

  @layers [:plan_correct, :execution_correct, :observed_consequence_correct]

  @type verdict :: :ok | {:error, term()}
  @type result :: :alive | {:lost, [atom()]}

  @doc "The three verdict layers, in order."
  @spec layers() :: [atom()]
  def layers, do: @layers

  @doc "Combine three layer verdicts: `:alive`, or `{:lost, broken_layers}` in layer order."
  @spec verdict(verdict(), verdict(), verdict()) :: result()
  def verdict(plan, execution, consequence) do
    broken =
      for {layer, v} <- Enum.zip(@layers, [plan, execution, consequence]), v != :ok, do: layer

    if broken == [], do: :alive, else: {:lost, broken}
  end

  @doc "All three layer verdicts of a run as a map."
  @spec verdicts(map()) :: %{atom() => verdict()}
  def verdicts(run) when is_map(run) do
    %{
      plan_correct: plan_correct(run),
      execution_correct: execution_correct(run),
      observed_consequence_correct: observed_consequence_correct(run)
    }
  end

  def verdicts(_run),
    do: %{
      plan_correct: {:error, :plan_evidence_missing},
      execution_correct: {:error, :execution_evidence_missing},
      observed_consequence_correct: {:error, :consequence_evidence_missing}
    }

  @doc "Standing of a run: `:alive` or `{:lost, broken_layers}`."
  @spec standing(map()) :: result()
  def standing(run) do
    v = verdicts(run)
    verdict(v.plan_correct, v.execution_correct, v.observed_consequence_correct)
  end

  # ---- ladder ----

  @doc """
  The run's position on the 10-state evidentiary standing ladder
  (`AshPPlan.Standing.Ladder`, adopted from `ggen-marketplace/packs/standing-ladder-pack`),
  with the single-rung audit trail. Each rung is admitted only when derivable
  from real inputs -- no decorative states:

    * `UNKNOWN` - the run itself (always)
    * `OBSERVED` - process-evidence events are present
    * `VALIDATED` - the plan layer passes (`plan_correct/1` = `:ok`)
    * `DERIVED` - the execution layer passes (observed == wanted)
    * `CANDIDATE` - named consequence checks are present
    * `EXPERIMENTALLY_SUPPORTED` - the consequence layer passes
    * `ADMITTED` - `standing/1` = `:alive`
    * `MANUFACTURED` - `receipt/2` forms and validates
    * `ACTUATED` - a non-empty observed post-state is recorded (`run[:observation]`)
    * `VERIFIED` - the validated receipt carries the OCEL 2.0 evidence digest

  Returns `{:ok, %{state:, index:, trail:}}` where `trail` is one
  `%{from:, to:, evidence:, order:}` map per single-rung promotion, each with a
  non-empty evidence reference derived from the input that justified the rung.
  Promotion stops at the first rung not derivable from the run's inputs.
  """
  @spec ladder(map(), keyword()) ::
          {:ok, %{state: Ladder.state(), index: non_neg_integer(), trail: [map()]}}
          | {:error, map()}
  def ladder(run, opts \\ [])

  def ladder(run, _opts) when not is_map(run),
    do: {:error, %{broken_term: "STL_malformed_run", reason: :stl_malformed_run}}

  def ladder(run, opts) do
    events = run_events(run)
    v = verdicts(run)

    receipt_result =
      if Map.get(run, :run_id) && subject_id(run, events),
        do: receipt(run, opts),
        else: {:error, :no_identity}

    receipt_ok? = match?({:ok, _}, receipt_result)
    alive? = standing(run) == :alive

    derivations = %{
      UNKNOWN: {true, "run declared"},
      OBSERVED: {events != [], "process_evidence events=#{length(events)}"},
      VALIDATED: {v.plan_correct == :ok, "plan_correct=ok"},
      DERIVED: {v.execution_correct == :ok, "execution_correct=ok"},
      CANDIDATE:
        {is_list(run[:consequence]) and run[:consequence] != [],
         "consequence checks=#{consequence_count(run)}"},
      EXPERIMENTALLY_SUPPORTED:
        {v.observed_consequence_correct == :ok, "observed_consequence_correct=ok"},
      ADMITTED: {alive?, "standing=ALIVE"},
      MANUFACTURED: {receipt_ok?, "receipt validated=true"},
      ACTUATED:
        {receipt_ok? and observed?(run), "observation recorded in receipt consequence.observed"},
      VERIFIED:
        {receipt_ok? and observed?(run) and evidence_digest(receipt_result) != nil,
         "ocel2_sha512 #{evidence_digest(receipt_result) || "absent"}"}
    }

    # Rung order is the ladder's own, never re-encoded here.
    rungs = Enum.map(Ladder.states(), fn state -> {state, Map.fetch!(derivations, state)} end)

    {state, index, trail} = promote(rungs)
    {:ok, %{state: state, index: index, trail: trail}}
  end

  # Walk the rungs in order; the first non-derivable rung stops promotion at the
  # previous state (UNKNOWN is always derivable, so the trail is never empty).
  defp promote(rungs) do
    Enum.reduce_while(rungs, {:UNKNOWN, 0, []}, fn {state, {derivable?, evidence}},
                                                   {_, _, trail} = acc ->
      cond do
        # UNKNOWN is the anchor state, not a promotion: it emits no transition.
        state == :UNKNOWN and derivable? ->
          {:cont, acc}

        derivable? ->
          from = if trail == [], do: :UNKNOWN, else: List.last(trail).to

          {:cont,
           {state, Ladder.index(state),
            trail ++ [%{from: from, to: state, evidence: evidence, order: length(trail) + 1}]}}

        true ->
          {:halt, acc}
      end
    end)
  end

  defp consequence_count(%{consequence: checks}) when is_list(checks), do: length(checks)
  defp consequence_count(_), do: 0

  defp observed?(%{observation: o}), do: is_map(o) and map_size(o) > 0
  defp observed?(_), do: false

  defp evidence_digest({:ok, receipt}),
    do: receipt.replay.evidence[:ocel2_sha512]

  defp evidence_digest(_), do: nil

  # ---- layer 1: plan ----

  @doc "Plan layer over `run.events`, `run.model`, `run.selection`, `run.fond_gates`."
  @spec plan_correct(map()) :: verdict()
  def plan_correct(%{events: events, model: model, selection: selection} = run)
      when is_list(events) and is_map(model) and is_list(model.tasks) and is_map(selection) do
    tasks = Map.new(model.tasks, &{to_string(&1.id), &1})
    ordered = ordered(events)

    case Enum.find(
           ordered,
           :__missing__,
           &(not is_map(&1.attributes) or not Map.has_key?(&1.attributes, :task))
         ) do
      :__missing__ ->
        # Hoisted out of the dependency scan: recomputing the O(n) position map per
        # event made plan_correct O(n^2); first occurrence wins for retries.
        pos = position(ordered)

        case Enum.find(ordered, :__missing__, &(not Map.has_key?(tasks, &1.attributes.task))) do
          :__missing__ ->
            case Enum.find(ordered, :__missing__, &wrong_provider?(&1, selection, tasks)) do
              :__missing__ ->
                case Enum.find(ordered, :__missing__, &dependency_after?(&1, tasks, pos)) do
                  :__missing__ ->
                    fond_admissible(ordered, Map.get(run, :fond_gates, []))

                  bad ->
                    {:error, {:dependency_order, bad.attributes.task}}
                end

              bad ->
                {:error,
                 {:provider_not_selected, bad.attributes.task, bad.attributes.provider,
                  selected(selection, bad.attributes.task)}}
            end

          bad ->
            {:error, {:task_outside_model, bad.attributes.task}}
        end

      bad ->
        {:error, {:malformed_event, bad}}
    end
  end

  def plan_correct(_run), do: {:error, :plan_evidence_missing}

  @doc "Plan layer over explicit events and a context holding `:model`, `:selection`."
  @spec plan_correct([ProcessEvidence.Event.t()], map()) :: verdict()
  def plan_correct(events, ctx), do: plan_correct(Map.put(ctx, :events, events))

  # Events are only sortable/positionable when each carries a map of attributes with
  # a comparable `:seq`; anything else is evidence that cannot support a rung.
  defp ordered(events) do
    if Enum.all?(events, &event_shape_ok?/1) do
      Enum.sort_by(events, & &1.attributes.seq)
    else
      events
    end
  end

  defp event_shape_ok?(%{attributes: a}) when is_map(a),
    do: Map.get(a, :task) != nil and is_integer(Map.get(a, :seq))

  defp event_shape_ok?(_), do: false

  defp position(ordered) when is_list(ordered) do
    ordered
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {e, i}, acc -> Map.put_new(acc, e.attributes.task, i) end)
  end

  defp run_events(%{events: events}) when is_list(events), do: events
  defp run_events(_), do: []

  defp attr(%{attributes: a}, key) when is_map(a), do: Map.get(a, key)
  defp attr(_event, _key), do: nil

  # Selection is keyed by the model's task ids; look up by string id first, then
  # by an existing atom, never by synthesizing atoms from event data.
  defp selected(selection, task) do
    with nil <- selection[task],
         nil <- selection[select_key(task, selection)] do
      nil
    end
  end

  defp select_key(task, _selection) do
    try do
      String.to_existing_atom(task)
    rescue
      ArgumentError -> nil
    end
  end

  defp wrong_provider?(%{attributes: %{task: task, provider: provider}}, selection, _tasks) do
    provider != nil and provider != to_string(selected(selection, task))
  end

  defp wrong_provider?(_, _, _), do: false

  defp dependency_after?(%{attributes: %{task: task}}, tasks, position) do
    case tasks[task] do
      %{depends_on: deps} when is_list(deps) ->
        Enum.any?(deps, fn dep ->
          case Map.fetch(position, to_string(dep)) do
            {:ok, p} -> p > Map.fetch!(position, task)
            :error -> true
          end
        end)

      _ ->
        false
    end
  end

  defp dependency_after?(_, _, _), do: false

  # FOND: a gate task's outcome set is nondeterministic; only an admitted outcome has successors.
  defp fond_admissible(_events, gates) when not is_list(gates),
    do: {:error, {:malformed_gates, gates}}

  defp fond_admissible(events, gates) do
    Enum.find_value(gates, :ok, fn
      %{task: task, admit: admit, successors: successors}
      when is_list(admit) and is_list(successors) ->
        gate = Enum.find(events, :__missing__, &(&1.attributes.task == to_string(task)))
        admit = Enum.map(admit, &to_string/1)
        successors = Enum.map(successors, &to_string/1)

        if gate != :__missing__ and gate.attributes.outcome not in admit and
             Enum.any?(events, &(&1.attributes.task in successors)) do
          {:error, {:inadmissible_path, task_atom(task), gate.attributes.outcome}}
        end

      gate ->
        {:error, {:malformed_gate, gate}}
    end)
  end

  defp task_atom(task) when is_atom(task), do: task
  defp task_atom(task), do: String.to_existing_atom(task)

  # ---- layer 2: execution ----

  @doc "Execution layer: `run.execution` is `{observed, wanted}`; equal means exactly as wanted."
  @spec execution_correct(map() | {term(), term()}) :: verdict()
  def execution_correct({observed, wanted}),
    do: if(observed == wanted, do: :ok, else: {:error, {observed, wanted}})

  def execution_correct(%{execution: {_, _} = pair}), do: execution_correct(pair)
  def execution_correct(_run), do: {:error, :execution_evidence_missing}

  # ---- layer 3: observed consequence ----

  @doc "Consequence layer over named boolean checks of real post-state; fails with the names."
  @spec observed_consequence_correct(map() | [{atom(), boolean()}]) :: verdict()
  def observed_consequence_correct(%{consequence: checks}),
    do: observed_consequence_correct(checks)

  def observed_consequence_correct([]), do: {:error, :consequence_evidence_missing}

  def observed_consequence_correct(checks) when is_list(checks) do
    failed =
      Enum.reduce(checks, [], fn
        {_name, true}, acc -> acc
        {name, _other}, acc -> [name | acc]
        other, acc -> [other | acc]
      end)
      |> Enum.reverse()

    case failed do
      [] -> :ok
      failed -> {:error, failed}
    end
  end

  def observed_consequence_correct(_run), do: {:error, :consequence_evidence_missing}

  # ---- receipt ----

  @doc """
  Build and validate the receipt of a run.

  Returns `{:ok, %AshPPlan.Standing.Receipt{}}` or `{:error, %{broken_term:, field:, reason:}}`
  when a field cannot be formed (a missing field is never filled with a literal). Options:
  `:actor` (default `"ash_pplan"`), `:ceiling` (default `"CONSTRUCT"`), `:grant` (default
  `"NONE"`), `:replay_commands` (list of `%{cmd:, cwd:, exit:}`; required), `:evidence`
  (default `true`: add the OCEL 2.0 JSON sha512 and the guarded ex4pm validation status).
  """
  @spec receipt(map(), keyword()) :: {:ok, Receipt.t()} | {:error, map()}
  def receipt(run, opts \\ [])

  def receipt(run, _opts) when not is_map(run),
    do: {:error, %{broken_term: "R_missing_identity", field: :identity, reason: :not_a_map}}

  def receipt(run, opts) do
    v = verdicts(run)
    result = verdict(v.plan_correct, v.execution_correct, v.observed_consequence_correct)
    events = run_events(run)
    {ledger_digest, ledger_ok?} = ledger_digest(run, events, result)

    receipt =
      Receipt.new(%{
        identity: identity(run, events),
        authority: %{
          ceiling: Keyword.get(opts, :ceiling, "CONSTRUCT"),
          grant: Keyword.get(opts, :grant, "NONE"),
          actor: Keyword.get(opts, :actor, "ash_pplan")
        },
        consequence: consequence(run),
        replay: replay(run, events, ledger_digest, ledger_ok?, opts),
        standing: standing_field(result, ledger_digest, run)
      })

    with :ok <- Receipt.validate(receipt), do: {:ok, receipt}
  end

  @doc """
  `receipt/2` memoized on evidence identity (`AshPPlan.Standing.Cached`): same
  `{run, opts}` terms hit the cache and return a byte-identical receipt without
  recomputing the ledger digest and evidence. Different events produce a
  different identity, so the result is never stale. `receipt/2` itself is
  unchanged.
  """
  @spec receipt_cached(map(), keyword()) :: {:ok, Receipt.t()} | {:error, map()}
  def receipt_cached(run, opts \\ []) do
    Cached.get_or_compute(run, opts, fn -> receipt(run, opts) end)
  end

  defp subject_id(run, events) do
    Map.get(run, :subject_id) || Enum.find_value(events, &event_field(&1, :subject_id))
  end

  defp event_id(e), do: event_field(e, :id)

  defp event_field(%{} = e, key), do: Map.get(e, key)
  defp event_field(_, _), do: nil

  defp identity(run, events) do
    case {subject_id(run, events), Map.get(run, :run_id)} do
      {nil, _} ->
        nil

      {_, nil} ->
        nil

      {subject, run_id} ->
        %{subject: subject, run_id: run_id}
        |> put_if(:repo, run[:repo])
        |> put_if(:subject_sha, run[:head])
        |> put_if(:base_sha, run[:base])
    end
  end

  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)

  defp consequence(%{consequence: checks} = run) when is_list(checks) do
    %{
      commits: [],
      files_changed: [],
      remote_effects: Enum.map(checks, fn {name, ok?} -> "#{name}=#{ok?}" end),
      observed: Map.get(run, :observation, %{})
    }
  end

  defp consequence(_run), do: nil

  defp standing_field(result, digest, run) do
    anchor = Map.get(run, :head) || "unanchored"

    case result do
      :alive ->
        %{value: "ALIVE", derived_from: "ledger #{digest} at #{anchor}"}

      {:lost, [first | _] = broken} ->
        %{
          value: "REFUSED(#{Enum.join(broken, ",")})",
          derived_from: "ledger #{digest} at #{anchor}",
          broken_term: Receipt.layer_term(first)
        }
    end
  end

  # One pending + one outcome per executed event, then a seal; the digest is the seal's hash.
  # Built via Chain.build_sealed/4, which threads the chain tail incrementally:
  # O(n) total append cost, byte-identical output to sequential append/seal.
  defp ledger_digest(run, events, result) do
    subject = to_string(subject_id(run, events) || "")
    final = if result == :alive, do: "ALIVE", else: "REFUSED"

    triples =
      Enum.map(events, fn e ->
        event_standing =
          case attr(e, :standing) do
            s when is_binary(s) -> s
            _ -> final
          end

        {e |> event_id() |> to_string(), e |> attr(:task) |> to_string(), event_standing}
      end)

    case Chain.build_sealed(triples, "seal", final, subject) do
      {:ok, chain} ->
        {Chain.head(chain), events != [] and Chain.verify(chain)}

      {:error, reason} ->
        Logger.warning("standing ledger_digest failed: #{inspect(reason)}")
        {nil, false}
    end
  end

  defp replay(_run, _events, _digest, false, _opts), do: nil

  defp replay(_run, events, digest, true, opts) do
    case Keyword.get(opts, :replay_commands, []) do
      [] ->
        nil

      commands ->
        %{
          commands: commands,
          ledger_digest: digest,
          ledger_algorithm: Chain.algorithm(),
          evidence: if(Keyword.get(opts, :evidence, true), do: evidence(events), else: %{})
        }
    end
  end

  # OCEL 2.0 JSON digest (pure) plus the ex4pm envelope validation when ex4pm is loadable.
  # Digests are ni:///sha-512; prefixed per the family hashing policy; the Chain's own head
  # stays chain-native.
  defp evidence(events) do
    ocel =
      case safe_export(events) do
        {:ok, json} ->
          %{
            ocel2_sha512:
              "ni:///sha-512;" <>
                (:crypto.hash(:sha512, json) |> Base.url_encode64(padding: false))
          }

        {:error, {:malformed_events, e}} ->
          %{ocel2_error: Exception.message(e)}

        _ ->
          %{}
      end

    Map.put(ocel, :ex4pm, ex4pm_status(events))
  end

  # The export is a real conversion of caller-supplied events; a malformed event
  # makes the digest underivable, which is an absence of evidence, not a crash.
  defp safe_export(events) do
    ProcessEvidence.export(events, :ocel2_json)
  rescue
    e in [ArgumentError, KeyError, FunctionClauseError, Protocol.UndefinedError] ->
      {:error, {:malformed_events, e}}
  end

  defp ex4pm_status(events) do
    try do
      if Code.ensure_loaded?(AshEx4pm) and apply(AshEx4pm, :available?, []) do
        case apply(AshEx4pm, :validate, [events]) do
          {:ok, _} -> "valid"
          _ -> "invalid"
        end
      else
        "unsupported"
      end
    rescue
      UndefinedFunctionError ->
        "unsupported"

      e in [FunctionClauseError, ArgumentError, KeyError] ->
        Logger.warning(
          "ex4pm validation raised #{inspect(e.__struct__)}: #{Exception.message(e)}"
        )

        "error"
    end
  end
end
