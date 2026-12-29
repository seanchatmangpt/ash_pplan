defmodule AshPPlan.Workflow.Project.PPlan do
  @moduledoc """
  Projects a `AshPPlan.Workflow.Model` to the pure-data plan map consumed by
  `AshPPlan.Compiler.compile_spec/2`. Step IRIs come from
  `AshPPlan.Workflow.Subject.correspondence/2`; steps are emitted in
  dependency-respecting order. The projection grants no authority.
  """

  alias AshPPlan.Workflow.{Model, Subject}

  @spec plan_iri(Model.t()) :: String.t()
  def plan_iri(%Model{name: name}), do: "urn:ash-pplan:workflow:#{name}"

  @spec step_iri(Model.t(), atom() | String.t()) :: String.t()
  def step_iri(%Model{name: name}, task), do: Subject.correspondence(name, task).pplan

  @spec project(Model.t()) :: %{iri: String.t(), label: String.t(), steps: [map()]}
  def project(%Model{} = model) do
    {:ok, order} = Model.topological_order(model)
    by_id = Map.new(model.tasks, &{&1.id, &1})

    steps =
      Enum.map(order, fn id ->
        task = Map.fetch!(by_id, id)
        iri = step_iri(model, id)
        preds = Enum.map(task.depends_on, &step_iri(model, &1))

        %{
          iri: iri,
          predecessors: preds,
          inputs: Enum.map(preds, &(&1 <> "/output")),
          outputs: [iri <> "/output"]
        }
      end)

    %{iri: plan_iri(model), label: to_string(model.name), steps: steps}
  end
end

defmodule AshPPlan.Workflow.Project.Reactor do
  @moduledoc """
  Projects a workflow model onto a Reactor via `AshPPlan.Compiler.compile_spec/2`.

  Task dependency edges become step predecessors, so Reactor alone schedules:
  ordered where a dependency exists, concurrent otherwise. `bindings` maps each
  task id to an `AshPPlan.Realization`, bound to a step by `AshPPlan.Reactor.step_for/1`; an unbound
  task is refused rather than defaulted. Grants no authority.
  """

  alias AshPPlan.Compiler
  alias AshPPlan.Workflow.Model

  @spec plan(Model.t()) :: map()
  def plan(%Model{} = model) do
    iri = plan_iri(model)

    %{
      iri: iri,
      label: model.name,
      steps:
        for t <- model.tasks do
          %{
            iri: step_iri(model, t.id),
            predecessors: Enum.map(t.depends_on, &step_iri(model, &1)),
            inputs: [],
            outputs: []
          }
        end
    }
  end

  @spec project(Model.t(), map(), keyword()) :: {:ok, Reactor.t()} | {:error, term()}
  def project(model, bindings, opts \\ [])

  def project(%Model{} = model, bindings, opts) when is_map(bindings) do
    with :ok <- Model.validate(model),
         :ok <- check_bound(model, bindings),
         {:ok, handlers} <- handlers(model, bindings, opts) do
      Compiler.compile_spec(plan(model), handlers)
    end
  end

  def project(%Model{} = model, bindings, _opts),
    do: {:error, %{reason: :invalid_bindings, model: model.name, bindings: bindings}}

  def project(other, _, _), do: {:error, %{reason: :not_a_model, value: other}}

  def plan_iri(%Model{name: name}), do: "urn:ash-pplan:workflow:#{name}"

  def step_iri(%Model{name: name}, id),
    do: AshPPlan.Workflow.Subject.correspondence(name, id).reactor

  # Realizations become steps ONLY through `AshPPlan.Reactor.step_for/1`.
  defp handlers(model, bindings, opts) do
    Enum.reduce_while(model.tasks, {:ok, %{}}, fn t, {:ok, acc} ->
      case AshPPlan.Reactor.step_for(Map.fetch!(bindings, t.id), Keyword.take(opts, [:adapters])) do
        {:ok, {mod, step_opts}} ->
          {:cont,
           {:ok,
            Map.put(
              acc,
              step_iri(model, t.id),
              if(step_opts == [], do: mod, else: {mod, step_opts})
            )}}

        {:error, detail} ->
          {:halt, {:error, %{reason: :unsupported_realization, task: t.id, detail: detail}}}
      end
    end)
  end

  defp check_bound(model, bindings) do
    case for(
           t <- model.tasks,
           not match?(%AshPPlan.Realization{}, Map.get(bindings, t.id)),
           do: t.id
         ) do
      [] -> :ok
      missing -> {:error, %{reason: :unbound_tasks, tasks: missing}}
    end
  end
end

defmodule AshPPlan.Workflow.Project.FOND do
  @moduledoc """
  Projects a workflow model's task outcome topology into a FOND domain.

  A FOND state is the sorted list of completed task ids. The action
  `{:run, task}` is admitted once every dependency of `task` is complete. Each
  task outcome is one nondeterministic branch: the first success-like outcome
  (`"success"`, else the first declared outcome) completes the task, every other
  live (non-terminal) outcome is a retry branch that leaves the state unchanged.
  A task may declare `terminal_outcomes` — outcomes that end the run, such as a
  `"BLOCKED"` refusal — which contribute no branch; a task that declares
  outcomes and declares every one of them terminal contributes no action at
  all, leaving its state with an empty action map (a legal, losing FOND state).
  Goal is the state where all tasks are complete.

  The transition map is built by breadth-first search forward from the initial
  state over admitted actions and their branch successors, so only reachable
  states are projected (the previous power-set walk admitted every subset). A
  visited check at dequeue dedupes retry self-loops, so cyclic retry branches
  terminate.

  A policy is synthesized with `AshPPlan.synthesize_policy/3` when the domain is
  solvable. `unsupported` lists every `{task, outcome}` that no declared
  evidence can observe, so no outcome is silently assumed observable.

  Render only: no authority is granted (ceiling `:construct`).
  """

  alias AshPPlan.Workflow.Model

  @type result :: %{
          domain: AshPPlan.FOND.t(),
          initial: [term()],
          policy: map() | nil,
          mode: :strong | :strong_cyclic,
          refusal: term() | nil,
          observable: [{term(), term()}],
          unsupported: [{term(), term()}]
        }

  @spec project(Model.t(), keyword()) :: {:ok, result()} | {:error, map()}
  def project(model, opts \\ [])

  def project(%Model{} = model, opts) do
    mode = Keyword.get(opts, :mode, :strong_cyclic)

    with :ok <- Model.validate(model),
         {:ok, order} <- Model.topological_order(model),
         {:ok, domain} <- AshPPlan.fond_domain(transitions(model), [Enum.sort(order)]) do
      initial = []

      {policy, refusal} =
        case AshPPlan.synthesize_policy(domain, initial, mode) do
          {:ok, policy} -> {policy, nil}
          {:error, reason} -> {nil, reason}
        end

      {observable, unsupported} = split_outcomes(model)

      {:ok,
       %{
         domain: domain,
         initial: initial,
         policy: policy,
         mode: mode,
         refusal: refusal,
         observable: observable,
         unsupported: unsupported
       }}
    end
  end

  def project(other, _opts), do: {:error, %{reason: :not_a_model, value: other}}

  @doc "Outcomes of every task, split into observable (task declares evidence) and unsupported."
  @spec split_outcomes(Model.t()) :: {[{term(), term()}], [{term(), term()}]}
  def split_outcomes(%Model{tasks: tasks}) do
    pairs = for t <- tasks, o <- t.outcomes, do: {t, o}
    {obs, unsup} = Enum.split_with(pairs, fn {t, _o} -> t.evidence != [] end)
    {Enum.map(obs, fn {t, o} -> {t.id, o} end), Enum.map(unsup, fn {t, o} -> {t.id, o} end)}
  end

  defp transitions(%Model{tasks: tasks}) do
    by_id = Map.new(tasks, &{&1.id, &1})

    dependents =
      Enum.reduce(tasks, %{}, fn t, acc ->
        Enum.reduce(t.depends_on, acc, fn dep, acc ->
          case Map.fetch(acc, dep) do
            :error -> Map.put(acc, dep, [t.id])
            {:ok, ids} -> Map.put(acc, dep, [t.id | ids])
          end
        end)
      end)

    initial =
      for t <- tasks, t.depends_on == [], branches(t, [], []) != [], into: %{} do
        {{:run, t.id}, branches(t, [], [])}
      end

    bfs(:queue.from_list([{[], initial}]), by_id, dependents, %{})
  end

  # Breadth-first from the initial state `[]` over admitted actions and their
  # branch successors. The visited set is the relation map itself, checked at
  # dequeue, so a state enqueued twice (a retry branch re-reaching an ancestor)
  # is expanded once and retry self-loops terminate. Each queue entry carries
  # the parent's action set, so a successor's action set is derived
  # incrementally — drop the completed task's action, re-render the surviving
  # actions' branches at the successor, add the newly ready dependents — making
  # the walk linear in the projected relation instead of a per-state scan of
  # every task. The derivation is path-independent: an action is admitted at a
  # state exactly when its dependencies are complete, whichever parent first
  # reaches the state.
  defp bfs(queue, by_id, dependents, acc) do
    case :queue.out(queue) do
      {:empty, _queue} ->
        acc

      {{:value, {state, actions}}, queue} ->
        if Map.has_key?(acc, state) do
          bfs(queue, by_id, dependents, acc)
        else
          queue = enqueue_successors(actions, queue, by_id, dependents)
          bfs(queue, by_id, dependents, Map.put(acc, state, actions))
        end
    end
  end

  # Branch structure is `[forward]` or `[forward, retry]` by construction: the
  # retry branch re-reaches the state itself and is deduped at dequeue, so only
  # the forward head is ever enqueued.
  defp enqueue_successors(actions, queue, by_id, dependents) do
    Enum.reduce(actions, queue, fn {{:run, id}, [next_state | _retry]}, queue ->
      successor = successor_actions(next_state, id, actions, by_id, dependents)
      :queue.in({next_state, successor}, queue)
    end)
  end

  # The successor's admitted actions, derived from the parent's: the completed
  # task's action is dropped, every surviving action's branches are re-rendered
  # at the successor state, and only the completed task's dependents are checked
  # for newly ready admission (completion is the only event that can change
  # readiness).
  defp successor_actions(next, completed_id, actions, by_id, dependents) do
    # The descending twin of `next` makes the common branch construction a flat
    # cons; see insert/3.
    desc = :lists.reverse(next)

    kept =
      actions
      |> Map.delete({:run, completed_id})
      |> Map.new(fn {action, _branches} ->
        {:run, id} = action
        {action, branches(Map.fetch!(by_id, id), next, desc)}
      end)

    newly_ready =
      dependents
      |> Map.get(completed_id, [])
      |> Enum.filter(fn id ->
        # No `id not in next` guard: in a reachable state a dependent of the
        # just-completed task cannot itself be complete — it would have needed
        # this task's completion first.
        Enum.all?(Map.fetch!(by_id, id).depends_on, &(&1 in next))
      end)
      |> Map.new(fn id ->
        {{:run, id}, branches(Map.fetch!(by_id, id), next, desc)}
      end)

    # an all-terminal task contributes no action wherever it would be admitted
    Map.merge(kept, newly_ready)
    |> Map.reject(fn {_action, branches} -> branches == [] end)
  end

  # A task's live outcomes are the non-terminal ones. The first live outcome
  # completes the task; every further live outcome is a retry. With one live
  # outcome the action is deterministic. A task that declares outcomes and
  # declares every one of them terminal contributes no branch: its action is
  # omitted downstream (the FOND kernel refuses empty outcome lists), leaving
  # the state with an empty action map (legal, losing). A task with no declared
  # outcomes at all stays deterministic — the pre-terminal behavior.
  defp branches(task, state, desc) do
    {next, _next_desc} = insert(task.id, state, desc)
    live_count = count_live_outcomes(task.outcomes, task.terminal_outcomes)

    cond do
      live_count == 0 ->
        if(task.outcomes == [], do: [next], else: [])

      live_count == 1 ->
        [next]

      true ->
        [next, state]
    end
  end

  defp count_live_outcomes(outcomes, []), do: length(outcomes)

  defp count_live_outcomes(outcomes, terminals) do
    Enum.count(outcomes, fn outcome -> not Enum.member?(terminals, outcome) end)
  end

  # States are sorted task-id lists; the sortedness must survive inserting the
  # one newly completed id. The twin `desc` (descending) representation makes
  # the common case — the new id sorts after every completed id — a flat cons
  # plus a flat `++`; only a mid-list insert walks (and both halves of that
  # walk are charged once, not per closure). Ordering is plain term order, the
  # same order `Enum.sort` gave the pre-BFS projection.
  defp insert(id, asc, [max | _] = desc) when id > max, do: {asc ++ [id], [id | desc]}
  defp insert(id, _asc, []), do: {[id], [id]}

  defp insert(id, _asc, desc) do
    next_desc = insert_desc(id, desc)
    {:lists.reverse(next_desc), next_desc}
  end

  defp insert_desc(id, [h | _] = list) when id > h, do: [id | list]
  defp insert_desc(id, [h | t]), do: [h | insert_desc(id, t)]
  defp insert_desc(id, []), do: [id]
end

defmodule AshPPlan.Workflow.Project.HDDL do
  @moduledoc """
  HDDL projection of a workflow model (dialect of `planning/*.hddl`): a top
  compound task decomposed into the model's tasks, one `:action` per task whose
  preconditions are its dependencies, and one `:method` per model method.

  `parse/1` reads the rendered dialect back into data, and also parses HDDL
  *problem* files (`(define (problem ...) ...)`), returning a distinct map
  shape carrying `:problem`, `:objects`, `:init`, `:htn`, and `:goal`.
  `court/2` is the HDDL Court: it falsifies a rendered text that lost a
  subtask, a method, or an ordering precondition refuse-or-handle law: known
  shapes only, unknown forms are typed refusals. Grants no authority.
  """

  alias AshPPlan.Workflow.{Model, Subject}

  @typedoc "A term: a ground constant (binary) or a `{:var, name}` variable (name is a binary)."
  @type hddl_term :: binary() | {:var, binary()}

  @typedoc """
  A fact: a bare binary (zero-argument predicate, e.g. `"t_plan"` after `d-`
  stripping) or a tuple `{pred, arg, ...}` of `hddl_term`s
  (e.g. `{"released", {:var, "p"}, {:var, "r"}}`).
  """
  @type fact :: binary() | tuple()

  @spec render(Model.t()) :: String.t()
  def render(%Model{} = model) do
    {:ok, order} = Model.topological_order(model)
    by_id = Map.new(model.tasks, &{&1.id, &1})
    top = top_name(model)
    action_names = MapSet.new(model.tasks, &hname(model, &1.id))

    preds = Enum.map_join(order, " ", &"(d-#{hname(model, &1)})")

    top_sub =
      order
      |> Enum.with_index(1)
      |> Enum.map_join("\n", fn {id, i} -> "      (s#{i} (#{hname(model, id)}))" end)

    compounds =
      model.methods
      |> Enum.map(&compound_name(&1, action_names))
      |> Enum.reject(&MapSet.member?(action_names, &1))
      |> Enum.uniq()
      |> Enum.map_join("", &"  (:task #{&1} :parameters ())\n")

    methods =
      Enum.map_join(model.methods, "", fn m ->
        subs =
          m.subtasks
          |> Enum.with_index(1)
          |> Enum.map_join("\n", fn {s, i} -> "      (s#{i} (#{hname(model, s)}))" end)

        "  (:method m-#{m.id}\n    :parameters ()\n    :task (#{compound_name(m, action_names)})\n" <>
          "    :ordered-subtasks (and\n#{subs}))\n\n"
      end)

    actions =
      Enum.map_join(order, "\n", fn id ->
        t = Map.fetch!(by_id, id)
        pre = Enum.map_join(t.depends_on, " ", &"(d-#{hname(model, &1)})")

        "  (:action #{hname(model, id)}\n    :parameters ()\n    :precondition (and #{pre})\n" <>
          "    :effect (and (d-#{hname(model, id)})))"
      end)

    """
    (define (domain wf-#{model.name})
      (:requirements :typing :hierarchy)

      (:predicates #{preds})

      (:task #{top} :parameters ())
    #{compounds}
      (:method m-#{top}
        :parameters ()
        :task (#{top})
        :ordered-subtasks (and
    #{top_sub}))

    #{methods}#{actions})
    """
  end

  @doc "Parses rendered HDDL back into `%{domain, top, top_subtasks, methods, actions}`."
  @spec parse(String.t()) :: {:ok, map()} | {:error, map()}
  def parse(text) when is_binary(text) do
    parse_forms(text)
  catch
    :hddl_bad_form ->
      {:error, %{reason: :hddl_parse_error}}

    {:unsupported_precondition, form} ->
      {:error, %{reason: :hddl_parse_error, unsupported_precondition: form}}
  end

  # Typed-refusal law: a non-binary is a typed parse refusal, never a
  # FunctionClauseError.
  def parse(other), do: {:error, %{reason: :hddl_parse_error, value: other}}

  defp parse_forms(text) do
    case read(text) do
      {:ok, [{:list, ["define", {:list, ["problem", name]} | pforms]}]} ->
        parse_problem(name, pforms)

      {:ok, [{:list, ["define", {:list, ["domain", domain]} | forms]}]} ->
        parse_domain(domain, forms)

      _ ->
        {:error, %{reason: :hddl_parse_error}}
    end
  end

  defp parse_problem(name, forms) do
    # `forms` is a list of `{:list, ...}` forms, not a flat token list, so the
    # flat-token `pairs/1` helper cannot read it; build the kv map from forms.
    kv =
      Map.new(forms, fn
        {:list, [key | rest]} when is_binary(key) -> {key, rest}
        _ -> throw(:hddl_bad_form)
      end)

    domain =
      case kv[":domain"] do
        [d] when is_binary(d) -> d
        _ -> throw(:hddl_bad_form)
      end

    htn =
      case kv[":htn"] do
        nil ->
          []

        hrest when is_list(hrest) ->
          hkv = pairs(hrest)

          case hkv[":ordered-subtasks"] || hkv[":subtasks"] do
            {:list, ["and" | items]} -> subtask_instances(items)
            nil -> []
            _ -> throw(:hddl_bad_form)
          end

        _ ->
          throw(:hddl_bad_form)
      end

    {:ok,
     %{
       problem: name,
       domain: domain,
       objects: objects(kv[":objects"]),
       init: Enum.flat_map(List.wrap(kv[":init"]), &parse_fact_list/1),
       htn: htn,
       goal: Enum.flat_map(List.wrap(kv[":goal"]), &parse_fact_list/1)
     }}
  end

  defp objects(nil), do: []

  defp objects(toks) when is_list(toks), do: Enum.filter(toks, &is_binary/1)
  defp objects(_), do: throw(:hddl_bad_form)

  defp parse_domain(domain, forms) do
    methods = for {:list, [":method", id | rest]} <- forms, do: method(id, rest)

    actions =
      Map.new(for {:list, [":action", name | rest]} <- forms, do: {name, action(rest)})

    tasks =
      Map.new(for {:list, [":task", name | rest]} <- forms, do: {name, task_params(rest)})

    {top, top_subs} =
      case Enum.find(methods, :__missing__, &String.starts_with?(&1.id, "m-solve-")) do
        :__missing__ -> {nil, []}
        m -> {m.task, m.subtasks}
      end

    {:ok,
     %{
       domain: domain,
       top: top,
       top_subtasks: top_subs,
       methods: Enum.reject(methods, &String.starts_with?(&1.id, "m-solve-")),
       actions: actions,
       tasks: tasks
     }}
  end

  @doc """
  HDDL Court: `:ok` when `text` decomposes exactly the model (every task a
  top-level subtask and an action, every method with its ordered subtasks,
  every dependency a precondition); otherwise a typed divergence.
  """
  @spec court(Model.t(), String.t()) :: :ok | {:error, map()}
  def court(%Model{} = model, text) do
    with {:ok, parsed} <- parse(text) do
      expected_tasks = Enum.map(model.tasks, &hname(model, &1.id))

      expected_methods =
        Map.new(
          model.methods,
          &{"m-#{&1.id}", Enum.map(&1.subtasks, fn s -> hname(model, s) end)}
        )

      found_methods = Map.new(parsed.methods, &{&1.id, &1.subtasks})

      expected_pre =
        Map.new(model.tasks, fn t ->
          {hname(model, t.id), Enum.sort(Enum.map(t.depends_on, &hname(model, &1)))}
        end)

      found_pre = Map.new(parsed.actions, fn {n, a} -> {n, Enum.sort(a.pre)} end)

      cond do
        Enum.sort(parsed.top_subtasks) != Enum.sort(expected_tasks) ->
          {:error,
           %{
             reason: :decomposition_diverges,
             missing: expected_tasks -- parsed.top_subtasks,
             unexpected: parsed.top_subtasks -- expected_tasks
           }}

        expected_methods != found_methods ->
          {:error, %{reason: :method_diverges, expected: expected_methods, found: found_methods}}

        expected_pre != found_pre ->
          {:error, %{reason: :precondition_diverges, expected: expected_pre, found: found_pre}}

        true ->
          :ok
      end
    end
  end

  defp hname(model, task), do: Subject.correspondence(model.name, task).hddl
  defp top_name(model), do: "solve-#{model.name}"

  defp compound_name(m, action_names) do
    name = "t_#{m.task}"
    if MapSet.member?(action_names, name), do: "t_#{m.id}", else: name
  end

  # -- form parsers ---------------------------------------------------------

  defp method(id, rest) do
    kv = pairs(rest)

    task = parse_task_instance(kv[":task"])

    subs =
      case kv[":ordered-subtasks"] || kv[":subtasks"] do
        {:list, ["and" | items]} -> subtask_instances(items)
        nil -> []
        _ -> throw(:hddl_bad_form)
      end

    %{id: id, task: task, subtasks: subs, precondition: parse_fact_list(kv[":precondition"])}
  end

  defp action(rest) do
    kv = pairs(rest)

    %{
      pre: parse_fact_list(kv[":precondition"]),
      effect: parse_fact_list(kv[":effect"]),
      parameters: parse_parameters(kv[":parameters"])
    }
  end

  defp task_params(rest) do
    case rest do
      [] ->
        []

      [{:list, _} = params_form] ->
        parse_parameters(params_form)

      kv_rest ->
        kv_rest |> pairs() |> Map.get(":parameters") |> parse_parameters()
    end
  end

  # Refuse-or-handle law for preconditions/effects: only known shapes are
  # handled — `nil`, the empty form `()`, a single predicate, and `(and ...)`
  # nesting of those. Every other form is a typed refusal, never `_ -> []`.
  defp parse_fact_list(nil), do: []

  # `(not ...)` (and other unsupported heads) is a typed refusal with the
  # offending form attached, never a silent predicate read that dies later in
  # normalize_term as a bare :hddl_bad_form.
  defp parse_fact_list({:list, [head | _]} = form) when head in ["not", "or", "exists", "forall"],
    do: throw({:unsupported_precondition, form})

  defp parse_fact_list({:list, []}), do: []

  defp parse_fact_list({:list, ["and" | ps]}) do
    Enum.flat_map(ps, &parse_fact_list/1)
  end

  defp parse_fact_list({:list, [pred | _args]} = form) when is_binary(pred) do
    [normalize_fact(form)]
  end

  defp parse_fact_list(other), do: throw({:unsupported_precondition, other})

  # Ordering predicates are rendered as `d-<task>`; parse strips the `d-`
  # prefix so parse(render(m)) yields bare task names — the form the court's
  # comparison and the `fact` type doc both pin ("after `d-` stripping").
  # Render re-adds the prefix, so parse∘render is identity on the model names.
  defp normalize_fact({:list, [pred]}), do: strip_d_prefix(pred)

  defp normalize_fact({:list, [pred | args]}),
    do: List.to_tuple([pred | Enum.map(args, &normalize_term/1)])

  defp normalize_fact(_other), do: throw(:hddl_bad_form)

  defp strip_d_prefix("d-" <> name) when name != "", do: name
  defp strip_d_prefix(pred), do: pred

  # Variable names stay binaries: parsed text is input, and input never mints atoms.
  defp normalize_term("?" <> name) when name != "", do: {:var, name}
  defp normalize_term(t) when is_binary(t), do: t
  defp normalize_term(_), do: throw(:hddl_bad_form)

  # A task instance: `(name)` -> `"name"`, `(name arg ...)` -> `{name, arg, ...}`.
  defp parse_task_instance({:list, [name | args]}) when is_binary(name),
    do: normalize_fact({:list, [name | args]})

  defp parse_task_instance(_), do: throw(:hddl_bad_form)

  defp subtask_instances(items) do
    for {:list, [_label, {:list, _} = inner]} <- items, do: normalize_fact(inner)
  end

  # `kv` values are the bare token lists after the key (no "parameters" head);
  # the filter drops any literal "parameters" token so both shapes parse.
  defp parse_parameters({:list, toks}) do
    for t <- toks, is_binary(t), String.starts_with?(t, "?"), uniq: true, do: normalize_term(t)
  end

  defp parse_parameters(nil), do: []
  defp parse_parameters(_), do: throw(:hddl_bad_form)

  defp pairs(list) do
    list
    |> Enum.chunk_every(2)
    |> Enum.flat_map(fn
      [k, v] -> [{k, v}]
      _ -> throw(:hddl_bad_form)
    end)
    |> Map.new()
  end

  # -- s-expression reader ------------------------------------------------

  defp read(text) do
    tokens =
      text
      |> String.replace(~r/;[^\n]*/, "")
      |> then(&Regex.scan(~r/\(|\)|[^\s()]+/, &1))
      |> List.flatten()

    case parse_forms(tokens, []) do
      {forms, []} -> {:ok, forms}
      _ -> {:error, :unbalanced}
    end
  catch
    :unbalanced -> {:error, :unbalanced}
  end

  defp parse_forms([], acc), do: {Enum.reverse(acc), []}
  defp parse_forms([")" | _] = rest, acc), do: {Enum.reverse(acc), rest}

  defp parse_forms(["(" | rest], acc) do
    case parse_forms(rest, []) do
      {items, [")" | tail]} -> parse_forms(tail, [{:list, items} | acc])
      _ -> throw(:unbalanced)
    end
  end

  defp parse_forms([atom | rest], acc), do: parse_forms(rest, [atom | acc])
end
