defmodule AshPPlan.Workflow.Subject do
  @moduledoc """
  One content-addressed identity for a workflow plus the explicit correspondence of
  that identity across projections. Correspondence is computed, never inferred
  from coincidental names.
  """

  alias AshPPlan.Workflow.Model

  @schema "ash_pplan/workflow-subject/v1"

  @spec bind(Model.t()) :: map()
  def bind(%Model{} = model) do
    canonical = Model.canonical(model)

    raw = :crypto.hash(:sha512, :erlang.term_to_binary(canonical, [:deterministic]))
    digest = Base.url_encode64(raw, padding: false)

    %{
      schema: @schema,
      id: "ni:///sha-512;" <> digest,
      digest: digest,
      workflow: model.name,
      correspondence: Map.new(model.tasks, &{&1.id, correspondence(model.name, &1.id)})
    }
  end

  @spec same?(map(), map()) :: boolean()
  def same?(%{id: id}, %{id: id}), do: true
  def same?(_, _), do: false

  @doc "Projection-specific names for one semantic task id."
  @spec correspondence(String.t(), atom() | String.t()) :: map()
  def correspondence(workflow, task) do
    iri = "urn:ash-pplan:workflow:#{workflow}##{task}"

    %{
      semantic: iri,
      pplan: iri,
      hddl: "t_#{task}",
      fond: to_string(task),
      reactor: "urn:ash-pplan:workflow:#{workflow}#step-#{task}"
    }
  end

  @kinds [:pplan, :hddl, :fond, :reactor]

  @doc """
  Per-task correspondence audit of one projection: `:ok` when the projection carries exactly
  the correspondence ids the model binds for `kind`, else `{:error, %{missing:, extra:, drift:}}`
  where `drift` pairs each missing id with the extra id that replaced it (a swapped task id).
  `projection` may be a raw projection (read via `verify_projection/3` readers) or a list of ids.
  """
  @spec verify_correspondence(Model.t(), atom(), term()) :: :ok | {:error, map()}
  def verify_correspondence(%Model{} = model, kind, projection) when kind in @kinds do
    expected = expected_ids(model, kind)

    found =
      case projection do
        ids when is_list(ids) and (ids == [] or is_binary(hd(ids))) ->
          ids

        other ->
          case observe(model, kind, other) do
            {:ok, %{ids: ids}} -> ids
            {:error, _} -> :unreadable
          end
      end

    if found == :unreadable do
      {:error, %{missing: expected, extra: [], drift: []}}
    else
      allowed = expected ++ extra_allowed(model, kind)
      missing = Enum.sort(expected -- found)
      extra = Enum.sort(found -- allowed)

      if missing == [] and extra == [] do
        :ok
      else
        {:error, %{missing: missing, extra: extra, drift: Enum.zip(missing, extra)}}
      end
    end
  end

  @doc """
  Checks that `projection` carries exactly the correspondence ids the model
  binds for `kind` (no task lost, none invented) and, where the projection
  encodes ordering, that it respects the model's dependencies and is acyclic.
  """
  @spec verify_projection(Model.t(), :pplan | :hddl | :fond | :reactor, term()) ::
          :ok | {:error, map()}
  def verify_projection(%Model{} = model, kind, projection) when kind in @kinds do
    with :ok <- Model.validate(model) do
      subject = bind(model)
      expected = expected_ids(model, kind)

      case observe(model, kind, projection) do
        {:ok, %{ids: found} = obs} ->
          check_ids(subject, kind, expected, found, model) |> then(&check_order(&1, model, obs))

        {:error, _} = err ->
          err
      end
    end
  end

  def verify_projection(%Model{}, kind, _),
    do: {:error, %{reason: :unknown_projection, kind: kind}}

  def verify_projection(other, _, _), do: {:error, %{reason: :not_a_model, value: other}}

  defp expected_ids(model, kind) do
    for t <- model.tasks, do: Map.fetch!(correspondence(model.name, t.id), kind)
  end

  defp check_ids(subject, kind, expected, found, model) do
    allowed = MapSet.new(expected ++ extra_allowed(model, kind))
    found = MapSet.new(found)
    missing = expected |> MapSet.new() |> MapSet.difference(found) |> Enum.sort()
    unexpected = found |> MapSet.difference(allowed) |> Enum.sort()

    if missing == [] and unexpected == [] do
      :ok
    else
      {:error,
       %{
         reason: :projection_diverges,
         kind: kind,
         subject: subject.id,
         missing: missing,
         unexpected: unexpected
       }}
    end
  end

  defp extra_allowed(model, :hddl) do
    Enum.flat_map(model.methods, &["t_#{&1.task}", "t_#{&1.id}"])
  end

  defp extra_allowed(_, _), do: []

  defp check_order(:ok, model, %{edges: nil}), do: acyclic_only(model)

  defp check_order(:ok, model, %{edges: edges, kind: kind}) do
    # edges: %{id => [predecessor ids]} in the projection's own naming.
    wanted =
      Map.new(model.tasks, fn t ->
        {Map.fetch!(correspondence(model.name, t.id), kind),
         Enum.map(t.depends_on, &Map.fetch!(correspondence(model.name, &1), kind))}
      end)

    broken =
      for {id, preds} <- wanted,
          missing = preds -- Map.get(edges, id, []),
          missing != [],
          do: {id, missing}

    cond do
      broken != [] ->
        {:error, %{reason: :projection_order_lost, kind: kind, dependencies: Enum.sort(broken)}}

      cyclic?(edges) ->
        {:error, %{reason: :projection_cyclic, kind: kind}}

      true ->
        :ok
    end
  end

  defp check_order(err, _, _), do: err

  defp acyclic_only(model) do
    case Model.topological_order(model) do
      {:ok, _} -> :ok
      err -> err
    end
  end

  defp cyclic?(edges) do
    deps = Map.new(edges, fn {id, preds} -> {id, MapSet.new(preds)} end)
    ids = MapSet.new(Map.keys(deps))
    deps = Map.new(deps, fn {id, d} -> {id, MapSet.intersection(d, ids)} end)
    peel(deps)
  end

  defp peel(deps) when map_size(deps) == 0, do: false

  defp peel(deps) do
    case for({id, d} <- deps, MapSet.size(d) == 0, do: id) do
      [] ->
        true

      ready ->
        deps
        |> Map.drop(ready)
        |> Map.new(fn {i, d} -> {i, MapSet.difference(d, MapSet.new(ready))} end)
        |> peel()
    end
  end

  # -- projection readers -------------------------------------------------

  defp observe(model, :pplan, %{steps: steps} = plan) when is_list(steps) do
    iri = fn s -> s[:iri] || s["iri"] end
    preds = fn s -> List.wrap(s[:predecessors] || s["predecessors"]) end
    ids = Enum.map(steps, iri)

    cond do
      Enum.uniq(ids) != ids ->
        {:error, %{reason: :projection_diverges, kind: :pplan, duplicates: ids -- Enum.uniq(ids)}}

      not is_nil(plan[:iri]) and not String.contains?(to_string(plan[:iri]), model.name) ->
        {:error, %{reason: :projection_wrong_subject, kind: :pplan, iri: plan[:iri]}}

      true ->
        {:ok, %{kind: :pplan, ids: ids, edges: Map.new(steps, &{iri.(&1), preds.(&1)})}}
    end
  end

  defp observe(_model, :hddl, text) when is_binary(text) do
    ids = ~r/\bt_[A-Za-z0-9_\-]+/ |> Regex.scan(text) |> List.flatten() |> Enum.uniq()
    {:ok, %{kind: :hddl, ids: ids, edges: nil}}
  end

  defp observe(_model, :hddl, term) when is_map(term) or is_list(term) do
    ids =
      term |> collect_strings([]) |> Enum.filter(&String.starts_with?(&1, "t_")) |> Enum.uniq()

    {:ok, %{kind: :hddl, ids: ids, edges: nil}}
  end

  defp observe(_model, :fond, %{domain: domain}), do: observe(nil, :fond, domain)

  defp observe(_model, :fond, %AshPPlan.FOND{transitions: transitions}) do
    ids =
      transitions
      |> Map.values()
      |> Enum.flat_map(&Map.keys/1)
      |> Enum.map(&fond_action_id/1)
      |> Enum.uniq()

    {:ok, %{kind: :fond, ids: ids, edges: nil}}
  end

  defp observe(_model, :reactor, %{steps: steps}) when is_list(steps) do
    ids = steps |> Enum.map(&to_string(&1.name)) |> Enum.uniq()
    {:ok, %{kind: :reactor, ids: ids, edges: nil}}
  end

  defp observe(_model, kind, projection),
    do:
      {:error,
       %{reason: :unreadable_projection, kind: kind, projection: inspect(projection, limit: 5)}}

  # FOND actions are `{:run, task}` tuples (or bare atoms); the task id is the correspondence key.
  defp fond_action_id({:run, task}), do: to_string(task)
  defp fond_action_id(action), do: to_string(action)

  defp collect_strings(term, acc) when is_binary(term), do: [term | acc]

  defp collect_strings(term, acc)
       when is_atom(term) and not is_nil(term) and not is_boolean(term),
       do: [Atom.to_string(term) | acc]

  defp collect_strings(%{__struct__: _} = s, acc), do: collect_strings(Map.from_struct(s), acc)

  defp collect_strings(term, acc) when is_map(term),
    do: Enum.reduce(term, acc, fn {k, v}, a -> collect_strings(v, collect_strings(k, a)) end)

  defp collect_strings(term, acc) when is_list(term),
    do: Enum.reduce(term, acc, &collect_strings/2)

  defp collect_strings(term, acc) when is_tuple(term),
    do: collect_strings(Tuple.to_list(term), acc)

  defp collect_strings(_, acc), do: acc
end

defmodule AshPPlan.Workflow.Evidence do
  @moduledoc """
  Evidence profile bound to one workflow subject.

  A run of a workflow produces four evidence kinds, every one carrying the
  subject id of the workflow that was run:

    * `:prov` - PROV-O N-Triples rendered by `AshPPlan.ExecutionReceipt.to_rdf/1`,
      plus a link from the receipt to the workflow subject
    * `:ocel` - an OCEL-shaped event (event, objects, attributes)
    * `:telemetry` - a `:telemetry`-shaped `{event_name, measurements, metadata}`
    * `:receipt` - the `AshPPlan.ExecutionReceipt` struct

  Evidence describes what was observed. It grants no authority.

  ## Literal hardening

  `bind/2` and `prov/2` are total over their inputs: a receipt whose literal
  slots (`:plan_iri`, `:status`, `:outcome_digest`, `:duration_us`,
  `:started_at`, `:finished_at`) carry a nil or otherwise unrenderable value
  yields `{:error, %{reason: :invalid_literal, field: field, value: value}}` —
  a typed failure naming the slot — rather than an untyped bad-generator raise
  deep in N-Triples escaping (`{:bad_generator, nil}`, ZD2 court 2026-10-04).
  Identity triples are never silently dropped: the failure is returned, not
  skipped. Subject ids are rendered through `ExecutionReceipt.escape_literal/1`
  (`escape_literal(run_identifier(subject_id))`), so a hostile subject id
  cannot break out of its string literal or inject triples.
  """

  defmodule LiteralError do
    @moduledoc """
    Typed shape carried in `{:error, %{reason: :invalid_literal}}` evidence
    failures: `field` is the receipt slot and `value` the offending value.
    """
    defexception [:field, :value]

    @impl true
    def message(%__MODULE__{field: field, value: value}),
      do: "invalid evidence literal for #{inspect(field)}: #{inspect(value)}"
  end

  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.Workflow.{Model, Subject}

  @kinds [:prov, :ocel, :telemetry, :receipt]
  @ap "https://w3id.org/ash-pplan#"
  @telemetry_event [:ash_pplan, :workflow, :run]

  @spec kinds() :: [atom()]
  def kinds, do: @kinds

  @doc "Telemetry event name emitted for a workflow run."
  @spec telemetry_event() :: [atom()]
  def telemetry_event, do: @telemetry_event

  @doc """
  The evidence profile of a workflow: the kinds every run must produce, plus the
  evidence kinds each task declares, keyed by task id.
  """
  @spec profile(Model.t() | map()) :: map()
  def profile(%Model{} = model) do
    subject = Subject.bind(model)

    %{
      subject: subject.id,
      required: @kinds,
      tasks: Map.new(model.tasks, &{&1.id, &1.evidence})
    }
  end

  def profile(%{id: id}), do: %{subject: id, required: @kinds, tasks: %{}}

  @doc """
  Produce all required evidence for a run, bound to the subject.

  Options: `:run_id` (default generated), `:outcome` (a Reactor-shaped outcome,
  default `{:ok, %{}}`), `:started_at`, `:started_mono`, `:emit` (emit the
  telemetry event, default `false`), `:corresponds_to_steps` (list of step IRIs
  forwarded into `to_rdf/2`'s `p-plan:correspondsToStep` emission; absent/empty
  emits none).
  """
  @spec bind(Model.t() | map(), keyword()) :: {:ok, map()} | {:error, map()}
  def bind(subject_or_model, opts \\ [])

  def bind(%Model{} = model, opts), do: bind(Subject.bind(model), opts)

  def bind(%{id: "ni:///sha-512;" <> _ = subject_id, workflow: workflow}, opts) do
    run_id =
      Keyword.get_lazy(opts, :run_id, fn ->
        "run-" <> Integer.to_string(System.unique_integer([:positive]))
      end)

    outcome = Keyword.get(opts, :outcome, {:ok, %{}})
    started_at = Keyword.get_lazy(opts, :started_at, &AshPPlan.Reactor.Durable.Clock.now/0)

    started_mono =
      Keyword.get_lazy(opts, :started_mono, fn -> System.monotonic_time(:microsecond) end)

    receipt =
      ExecutionReceipt.observe(
        plan_iri(subject_id),
        run_id,
        outcome,
        started_at,
        started_mono,
        receipt_opts(opts)
      )

    with {:ok, prov_nt} <-
           prov(receipt, subject_id, Keyword.get(opts, :corresponds_to_steps, [])) do
      evidence = %{
        subject_id: subject_id,
        workflow: workflow,
        receipt: receipt,
        prov: prov_nt,
        ocel: ocel(receipt, subject_id, workflow),
        telemetry: telemetry(receipt, subject_id, workflow)
      }

      if Keyword.get(opts, :emit, false), do: emit(evidence.telemetry)
      {:ok, evidence}
    end
  end

  def bind(_other, _opts), do: {:error, %{reason: :unbound_subject}}

  # Receipt-binding opts forwarded into ExecutionReceipt.observe/6 (P6): the
  # workflow subject is the plan, the run inputs and the run tape come from the
  # caller, and the observed outcome completes the canonical binding.
  defp receipt_opts(opts) do
    case Keyword.get(opts, :receipt_binding) do
      binding when is_map(binding) -> [receipt_binding: binding]
      _ -> []
    end
  end

  @doc "Subject-bound plan IRI used as `prov:used` target."
  @spec plan_iri(String.t()) :: String.t()
  def plan_iri("ni:///sha-512;" <> digest), do: "urn:ash-pplan:workflow-subject:" <> digest

  @doc """
  Check that every required evidence kind is present and bound to `subject_id`.
  """
  @spec verify(map(), String.t()) :: :ok | {:error, map()}
  def verify(evidence, subject_id) when is_map(evidence) do
    missing = Enum.reject(@kinds, &Map.get(evidence, &1))

    cond do
      missing != [] ->
        {:error, %{reason: :missing_evidence, kinds: missing}}

      evidence[:subject_id] != subject_id ->
        {:error, %{reason: :subject_mismatch, expected: subject_id, got: evidence[:subject_id]}}

      true ->
        unbound = Enum.reject(@kinds, &bound?(&1, evidence, subject_id))
        if unbound == [], do: :ok, else: {:error, %{reason: :unbound_evidence, kinds: unbound}}
    end
  end

  defp bound?(:receipt, e, id), do: e.receipt.plan_iri == plan_iri(id)

  defp bound?(:prov, e, id),
    do:
      String.contains?(e.prov, "<" <> plan_iri(id) <> ">") and
        String.contains?(
          e.prov,
          ~s("#{ExecutionReceipt.escape_literal(ExecutionReceipt.run_identifier(id))}")
        )

  defp bound?(:ocel, e, id), do: get_in(e.ocel, [:attributes, :subject_id]) == id
  defp bound?(:telemetry, e, id), do: elem(e.telemetry, 2)[:subject_id] == id

  @doc """
  Render the PROV-O N-Triples for a receipt, typed over its literal slots.

  The slots `to_rdf/2` and the identity triple below render as RDF literals —
  `:plan_iri`, `:status`, `:outcome_digest`, `:duration_us`, `:started_at`,
  `:finished_at` —
  are validated first. A nil or otherwise unrenderable value yields
  `{:error, %{reason: :invalid_literal, field: field, value: value}}` instead
  of an untyped bad-generator raise deep in N-Triples escaping
  (`{:bad_generator, nil}`, ZD2 court 2026-10-04). Identity triples are never
  silently dropped: the failure is returned, not skipped.
  """
  @spec prov(ExecutionReceipt.t(), String.t(), [term()]) ::
          {:ok, String.t()} | {:error, %{reason: :invalid_literal, field: atom(), value: term()}}
  def prov(receipt, subject_id, corresponds_to_steps \\ [])

  def prov(receipt, subject_id, corresponds_to_steps) do
    with :ok <- validate_literal_slots(receipt) do
      {:ok, render_prov(receipt, subject_id, corresponds_to_steps)}
    end
  end

  # Literal slots rendered by ExecutionReceipt.to_rdf/2 and the workflowSubject
  # identity triple. A hand-built receipt struct (the `counterfactual.ex`
  # class) can carry a nil in any of them; escape_literal/1 would blow up as a
  # bad bitstring generator rather than fail typed.
  @literal_slots [:plan_iri, :status, :outcome_digest, :duration_us, :started_at, :finished_at]

  defp validate_literal_slots(receipt) do
    Enum.find_value(@literal_slots, :ok, fn field ->
      value = Map.get(receipt, field)

      if literal_slot_valid?(field, value),
        do: nil,
        else: {:error, %{reason: :invalid_literal, field: field, value: value}}
    end)
  end

  defp literal_slot_valid?(:plan_iri, v), do: is_binary(v)
  defp literal_slot_valid?(:status, v), do: is_atom(v) and not is_nil(v)
  defp literal_slot_valid?(:outcome_digest, v), do: is_binary(v)
  defp literal_slot_valid?(:duration_us, v), do: is_integer(v) and v >= 0
  defp literal_slot_valid?(:started_at, v), do: match?(%DateTime{}, v)
  defp literal_slot_valid?(:finished_at, v), do: match?(%DateTime{}, v)

  defp render_prov(receipt, subject_id, corresponds_to_steps) do
    receipt_iri =
      "urn:ash-pplan:receipt:" <>
        URI.encode(ExecutionReceipt.run_identifier(receipt.run_id), &URI.char_unreserved?/1) <>
        ":" <> receipt.outcome_digest

    ExecutionReceipt.to_rdf(receipt, corresponds_to_steps: corresponds_to_steps) <>
      "<#{receipt_iri}> <#{@ap}workflowSubject> \"" <>
      ExecutionReceipt.escape_literal(ExecutionReceipt.run_identifier(subject_id)) <>
      "\" .\n"
  end

  defp ocel(receipt, subject_id, workflow) do
    run_id = ExecutionReceipt.run_identifier(receipt.run_id)

    %{
      id: "e-" <> run_id,
      type: "workflow.run",
      time: DateTime.to_iso8601(receipt.finished_at),
      objects: [
        %{id: subject_id, type: "workflow_subject"},
        %{id: run_id, type: "workflow_run"},
        %{id: receipt.outcome_digest, type: "receipt"}
      ],
      attributes: %{
        subject_id: subject_id,
        workflow: workflow,
        status: receipt.status
      }
    }
  end

  defp telemetry(receipt, subject_id, workflow) do
    {@telemetry_event, %{duration_us: receipt.duration_us},
     %{
       subject_id: subject_id,
       workflow: workflow,
       status: receipt.status,
       run_id: ExecutionReceipt.run_identifier(receipt.run_id)
     }}
  end

  defp emit({event, measurements, metadata}),
    do: :telemetry.execute(event, measurements, metadata)
end

defmodule AshPPlan.Workflow.Explain do
  @moduledoc """
  Answers the PRD section 37 questions about a workflow or a run: what was
  planned, why each provider was chosen or rejected, what authority exists,
  what evidence is bound, what failed and what remains lawful.

  Pure: it reads a model, a resolution, or a run state and executes nothing.
  """

  alias AshPPlan.Reactor.Durable.{Counterfactual, Engine, Run}
  alias AshPPlan.Workflow.{Evidence, Subject}

  @doc "Explain a workflow (optionally with a `resolve/2` result)."
  @spec workflow(AshPPlan.Workflow.Model.t(), map()) :: map()
  def workflow(model, resolved \\ %{}) do
    subject = Subject.bind(model)

    %{
      what: %{workflow: model.name, goal: model.goal, subject: subject.id},
      why_this_plan:
        Enum.map(
          model.tasks,
          &{&1.id, "requires #{&1.capability}, after #{inspect(&1.depends_on)}"}
        )
        |> Map.new(),
      providers: providers(resolved),
      rejected: rejected(resolved),
      authority: %{granted: [], ceiling: :construct, do_authority: false},
      evidence: Evidence.profile(model),
      failure: %{observed: nil, sealed: nil, alternatives: alternatives(resolved)}
    }
  end

  @doc "Explain a run state produced by the runtime."
  @spec run(map()) :: map()
  def run(state) do
    resolved = %{resolutions: Map.get(state, :resolutions, %{})}
    base = workflow(state.model, resolved)
    obs = state.observation

    %{
      base
      | failure: %{
          observed: obs.state,
          transition: obs.transition,
          failed_task: obs.failed_task,
          sealed: obs.sealed,
          sealed_registry: Map.get(state.registry, :sealed, %{}),
          alternatives: alternatives(resolved)
        }
    }
    |> Map.put(:run, %{
      id: state[:run_id],
      attempt: state[:attempt],
      generation: state.registry.generation
    })
    |> put_durable(state)
    |> put_counterfactual(state)
  end

  @doc """
  Counterfactual replay of a durable run state: what would have happened had `change` applied
  (`%{provider: %{task => provider_or_realization}} | %{policy: ..} | %{outputs: ..}`, see
  `AshPPlan.Reactor.Durable.Counterfactual`). Returns the compact summary
  `%{change:, original_outcome:, counterfactual_outcome:, tasks_reexecuted:, diff:}`, or a typed
  refusal. The original run is not touched.
  """
  @spec counterfactual(map(), map(), keyword()) :: {:ok, map()} | {:error, map()}
  def counterfactual(state, change, opts \\ [])

  def counterfactual(%{store: store, run_id: run_id}, change, opts) do
    with {:ok, r} <- Counterfactual.replay(store, run_id, [change: change] ++ opts) do
      {:ok,
       %{
         change: change,
         original_outcome: r.original.status,
         counterfactual_outcome: r.counterfactual.status,
         tasks_reexecuted: r.diff.tasks_reexecuted,
         original_untouched: r.untouched?,
         diff: r.diff
       }}
    end
  end

  def counterfactual(_state, _change, _opts), do: {:error, %{reason: :not_a_durable_run}}

  # "What if" section: the lawful alternative providers per task (always), plus the replayed
  # consequence of `state.counterfactual` (a change) for a durable run when one is requested.
  defp put_counterfactual(explained, state) do
    replayed =
      case {Map.get(state, :counterfactual), state} do
        {nil, _} -> nil
        {change, %{store: _, run_id: _}} -> counterfactual(state, change) |> unwrap()
        {change, _} -> %{change: change, refused: :not_a_durable_run}
      end

    Map.put(explained, :counterfactual, %{
      what_if: explained.failure.alternatives,
      replayed: replayed
    })
  end

  defp unwrap({:ok, summary}), do: summary
  defp unwrap({:error, detail}), do: %{refused: detail}

  # Durable runs additionally report the ledger status, what the run waits on and the
  # checkpoint tape (standing checkpoint labels in order). Absent for in-process runs.
  defp put_durable(explained, %{store: store, run_id: run_id}) do
    mod = Run.store_module()

    durable =
      case Engine.fetch(store, run_id) do
        %{status: status} ->
          %{
            run_id: run_id,
            status: status,
            waiting_on: store |> mod.waiters(run_id) |> Enum.map(& &1.name),
            checkpoints: store |> Engine.steps(run_id) |> Enum.map(& &1.label)
          }

        _ ->
          %{run_id: run_id, status: nil, waiting_on: [], checkpoints: []}
      end

    Map.put(explained, :durable, durable)
  end

  defp put_durable(explained, _state), do: explained

  defp providers(%{resolutions: res}),
    do:
      Map.new(res, fn {t, r} ->
        {t,
         %{
           provider: r.provider,
           adapter: Map.get(r, :adapter),
           op: Map.get(r, :op),
           reason: r.reason
         }}
      end)

  defp providers(%{error: e}), do: %{unresolved: e}
  defp providers(_), do: %{}

  defp rejected(%{resolutions: res}), do: Map.new(res, fn {t, r} -> {t, r.rejected} end)
  defp rejected(_), do: %{}

  defp alternatives(%{resolutions: res}),
    do: Map.new(res, fn {t, r} -> {t, Enum.drop(r.candidates, 1)} end)

  defp alternatives(_), do: %{}
end
