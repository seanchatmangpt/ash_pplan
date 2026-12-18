defmodule AshPPlan.POWL.Verifiers.VerifySeparability do
  @moduledoc """
  Compile-time `Spark.Dsl.Verifier` enforcing POWL 2.0 Separable Workflow-Net
  invariants across `:partial_order`, `:choice_graph`, and `:loop` Reactors.
  """

  use Spark.Dsl.Verifier

  alias AshPPlan.POWL.Dsl
  alias AshPPlan.POWL.Dsl.Edge
  alias Spark.Error.DslError

  @impl Spark.Dsl.Verifier
  @spec verify(map()) :: :ok | {:error, DslError.t()}
  def verify(dsl_state) do
    case violations(dsl_state) do
      [] -> :ok
      [single] -> {:error, single}
      [first | _] = many -> {:error, combine_errors(first, many)}
    end
  end

  @doc """
  Returns all POWL 2.0 separability violations as `%Spark.Error.DslError{}` structs
  so court tests can assert both compile failure and exact/minimum rejection counts.
  """
  @spec violations(map()) :: [DslError.t()]
  def violations(dsl_state) do
    cfg = Dsl.extract_config(dsl_state)
    steps = collect_top_steps(dsl_state)
    step_names = Enum.map(steps, &Map.fetch!(&1, :name))
    step_set = MapSet.new(step_names)
    all_names = steps |> flatten_steps() |> Enum.map(&Map.get(&1, :name))
    all_set = MapSet.new(all_names)

    []
    |> check_duplicate_step_names(cfg, all_names)
    |> check_transition_targets(cfg, all_set)
    |> check_async_policy(cfg, steps, [:reactor])
    |> check_switch_invariants(cfg, steps, [:reactor])
    |> check_composed_separability(cfg, steps)
    |> check_operator_kind(cfg, steps, step_names, step_set)
    |> check_sese_kernel_dsl(cfg, steps)
    |> Enum.reverse()
  end

  defp flatten_steps(steps) do
    Enum.flat_map(steps, fn step -> [step | flatten_steps(nested_steps(step))] end)
  end

  defp check_sese_kernel_dsl([], cfg, steps) when cfg.kind in [:partial_order, :choice_graph] do
    if steps != [] and engine_available?([]) do
      {root, human_nodes} = dsl_to_powl_node(cfg, steps)

      case verify_sese_kernel_only(root, human_nodes, []) do
        {:ok, _} ->
          []

        {:error, code, msg} ->
          prefix_code =
            if code == :"0xE504", do: "0xE504_ORDERING_CYCLE", else: "0xE890_POWL_SESE_REFUSED"

          [dsl_error(cfg.module, [:powl, :kind], "#{prefix_code}: #{msg}")]
      end
    else
      []
    end
  end

  defp check_sese_kernel_dsl(errs, _cfg, _steps), do: errs

  defp dsl_to_powl_node(cfg, steps) do
    children =
      Enum.map(steps, fn step ->
        name = Map.fetch!(step, :name)
        tr = Map.get(cfg.transitions, name)
        silent? = MapSet.member?(cfg.silent_steps, name) or (not is_nil(tr) and tr.label == :tau)

        if silent? do
          AshPPlan.POWL.tau(name)
        else
          AshPPlan.POWL.activity(name, Atom.to_string(name))
        end
      end)

    human_nodes =
      steps
      |> Enum.filter(&dsl_step_human?/1)
      |> MapSet.new(&Atom.to_string(Map.fetch!(&1, :name)))

    root =
      case cfg.kind do
        :partial_order ->
          edge_pairs =
            Enum.map(cfg.edges, fn %Edge{from: u, to: v} ->
              {Atom.to_string(u), Atom.to_string(v)}
            end)

          dep_pairs =
            for step <- steps,
                dep <- Dsl.step_dependencies(step),
                do: {Atom.to_string(dep), Atom.to_string(Map.fetch!(step, :name))}

          AshPPlan.POWL.partial_order(
            Atom.to_string(cfg.module || :powl_po),
            children,
            Enum.uniq(edge_pairs ++ dep_pairs)
          )

        :choice_graph ->
          idx_by_name =
            steps |> Enum.with_index() |> Map.new(fn {s, i} -> {Map.fetch!(s, :name), i} end)

          edges =
            Enum.map(cfg.edges, fn %Edge{from: u, to: v} ->
              {dsl_cg_endpoint(u, cfg.start_node, cfg.end_node, idx_by_name),
               dsl_cg_endpoint(v, cfg.start_node, cfg.end_node, idx_by_name)}
            end)

          AshPPlan.POWL.choice_graph(Atom.to_string(cfg.module || :powl_cg), children, edges)
      end

    {root, human_nodes}
  end

  defp dsl_cg_endpoint(node, start_n, _end_n, _idx) when node == start_n, do: :start
  defp dsl_cg_endpoint(node, _start_n, end_n, _idx) when node == end_n, do: :end
  defp dsl_cg_endpoint(node, _start_n, _end_n, idx), do: {:child, Map.fetch!(idx, node)}

  defp dsl_step_human?(step) do
    opts_map =
      case Map.get(step, :impl) do
        {_m, opts} when is_list(opts) -> Map.new(opts)
        _ -> %{}
      end

    Map.get(step, :human?, false) == true or
      Map.get(step, :hitl?, false) == true or
      Map.get(opts_map, :human?, false) == true or
      Map.get(opts_map, :hitl?, false) == true
  end

  defp collect_top_steps(dsl_state) do
    case Dsl.reactor_steps(dsl_state) do
      [] -> Dsl.workflow_steps(dsl_state)
      reactor_steps -> reactor_steps
    end
  end

  # --- Cross-Operator Checks ---

  defp check_duplicate_step_names(acc, cfg, step_names) do
    step_names
    |> Enum.frequencies()
    |> Enum.reduce(acc, fn
      {name, count}, errs when count > 1 ->
        [
          dsl_error(
            cfg.module,
            [:reactor, name],
            "Step name `#{inspect(name)}` is declared #{count} times; POWL nodes must be distinct."
          )
          | errs
        ]

      _, errs ->
        errs
    end)
  end

  defp check_transition_targets(acc, cfg, step_set) do
    Enum.reduce(cfg.transitions, acc, fn {name, _tr}, errs ->
      if MapSet.member?(step_set, name) do
        errs
      else
        [
          dsl_error(
            cfg.module,
            [:powl, :transition, name],
            "POWL transition `#{inspect(name)}` does not match any declared step."
          )
          | errs
        ]
      end
    end)
  end

  defp check_async_policy(acc, %{allow_async?: true}, _steps, _path), do: acc

  defp check_async_policy(acc, cfg, steps, path) do
    Enum.reduce(steps, acc, fn step, errs ->
      name = Map.get(step, :name)
      step_path = path ++ [name]

      errs =
        if Map.has_key?(step, :async?) and Map.get(step, :async?) != false do
          [
            dsl_error(
              cfg.module,
              step_path ++ [:async?],
              "Step `#{inspect(name)}` must set `async?: false` when `powl.allow_async?` is `false`."
            )
            | errs
          ]
        else
          errs
        end

      errs =
        if Map.has_key?(step, :allow_async?) and Map.get(step, :allow_async?) != false do
          [
            dsl_error(
              cfg.module,
              step_path ++ [:allow_async?],
              "Construct `#{inspect(name)}` must set `allow_async?: false` when `powl.allow_async?` is `false`."
            )
            | errs
          ]
        else
          errs
        end

      check_async_policy(errs, cfg, nested_steps(step), step_path)
    end)
  end

  defp check_switch_invariants(acc, cfg, steps, path) do
    Enum.reduce(steps, acc, fn step, errs ->
      name = Map.get(step, :name)
      step_path = path ++ [name]

      errs =
        if step.__struct__ == Reactor.Dsl.Switch do
          errs
          |> verify_switch_sync(cfg, step, step_path)
          |> verify_switch_default(cfg, step, step_path)
        else
          errs
        end

      check_switch_invariants(errs, cfg, nested_steps(step), step_path)
    end)
  end

  defp verify_switch_sync(errs, cfg, switch, path) do
    if Map.get(switch, :allow_async?) == false do
      errs
    else
      [
        dsl_error(
          cfg.module,
          path ++ [:allow_async?],
          "POWL 2.0 exclusive routing requires `allow_async? false` on switch `#{inspect(switch.name)}`."
        )
        | errs
      ]
    end
  end

  defp verify_switch_default(errs, %{kind: :choice_graph} = cfg, switch, path) do
    default_branch = Map.get(switch, :default)
    default_steps = if is_map(default_branch), do: Map.get(default_branch, :steps, []), else: []

    if is_nil(default_branch) or default_steps == [] do
      [
        dsl_error(
          cfg.module,
          path ++ [:default],
          "Choice Graph switch `#{inspect(switch.name)}` must declare a non-empty `default` branch (e.g. calling `flunk` fail-closed)."
        )
        | errs
      ]
    else
      errs
    end
  end

  defp verify_switch_default(errs, _cfg, _switch, _path), do: errs

  defp check_composed_separability(acc, cfg, steps) do
    Enum.reduce(steps, acc, fn step, errs ->
      errs =
        case step.__struct__ do
          Reactor.Dsl.Compose ->
            verify_child_reactor(errs, cfg, Map.get(step, :reactor), [
              :reactor,
              step.name,
              :reactor
            ])

          _ ->
            errs
        end

      check_composed_separability(errs, cfg, nested_steps(step))
    end)
  end

  defp verify_child_reactor(errs, cfg, child_mod, path)
       when is_atom(child_mod) and not is_nil(child_mod) and child_mod != cfg.module do
    case Code.ensure_compiled(child_mod) do
      {:module, ^child_mod} ->
        if function_exported?(child_mod, :spark_dsl_config, 0) and
             has_powl_extension?(child_mod) do
          case violations(child_mod.spark_dsl_config()) do
            [] ->
              errs

            child_errs ->
              [
                dsl_error(
                  cfg.module,
                  path,
                  "Composed subnet `#{inspect(child_mod)}` violates POWL 2.0 separability (#{length(child_errs)} error(s))."
                )
                | errs
              ]
          end
        else
          errs
        end

      _ ->
        errs
    end
  end

  defp verify_child_reactor(errs, _cfg, _other, _path), do: errs

  # Merges Reactor step data dependencies into `{upstream, step}` pairs, reporting
  # self-dependencies and undeclared upstream steps.
  # Reactor resolves `result(dep)` only against top-level step names, so a dependency
  # on a step nested in group/switch/map is undeclared here exactly as it is for Reactor.
  defp collect_dep_pairs(acc, cfg, steps, step_set, label) do
    Enum.reduce(steps, {acc, []}, fn step, {errs, pairs} ->
      target = Map.fetch!(step, :name)

      Enum.reduce(Dsl.step_dependencies(step), {errs, pairs}, fn dep, {e_acc, p_acc} ->
        cond do
          dep == target ->
            err =
              dsl_error(
                cfg.module,
                [:reactor, target],
                "Step `#{inspect(target)}` depends on itself, violating #{label}."
              )

            {[err | e_acc], p_acc}

          MapSet.member?(step_set, dep) ->
            {e_acc, [{dep, target} | p_acc]}

          true ->
            err =
              dsl_error(
                cfg.module,
                [:reactor, target],
                "Step `#{inspect(target)}` references undeclared upstream step `#{inspect(dep)}`."
              )

            {[err | e_acc], p_acc}
        end
      end)
    end)
  end

  # --- Operator A: Partial Order (POWL 2.0 Def. 3.5) ---

  defp check_operator_kind(acc, %{kind: :partial_order} = cfg, steps, step_names, step_set) do
    acc =
      if steps == [] do
        [
          dsl_error(
            cfg.module,
            [:powl, :kind],
            "POWL 2.0 `:partial_order` (Def. 3.5) requires at least one step transition."
          )
          | acc
        ]
      else
        acc
      end

    acc = reject_top_level_recurse(acc, cfg, steps, :partial_order)

    {acc, explicit_pairs, _seen} =
      Enum.reduce(cfg.edges, {acc, [], MapSet.new()}, fn %Edge{from: u, to: v} = edge,
                                                         {errs, pairs, seen} ->
        _ = edge
        pair_key = {u, v}

        cond do
          (u in [cfg.start_node, cfg.end_node] and not MapSet.member?(step_set, u)) or
              (v in [cfg.start_node, cfg.end_node] and not MapSet.member?(step_set, v)) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph sentinels `#{inspect(cfg.start_node)}` / `#{inspect(cfg.end_node)}` are forbidden in `:partial_order` edges (`#{inspect(u)} -> #{inspect(v)}`)."
              )

            {[err | errs], pairs, seen}

          not MapSet.member?(step_set, u) or not MapSet.member?(step_set, v) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Partial Order edge `#{inspect(u)} -> #{inspect(v)}` references an undeclared step."
              )

            {[err | errs], pairs, seen}

          u == v ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Partial Order self-loop `#{inspect(u)} -> #{inspect(u)}` violates irreflexivity (Def. 3.5)."
              )

            {[err | errs], pairs, seen}

          MapSet.member?(seen, pair_key) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Duplicate Partial Order edge `#{inspect(u)} -> #{inspect(v)}`."
              )

            {[err | errs], pairs, seen}

          true ->
            {errs, [{u, v} | pairs], MapSet.put(seen, pair_key)}
        end
      end)

    {acc, dep_pairs} = collect_dep_pairs(acc, cfg, steps, step_set, "Partial Order irreflexivity")

    adj = build_adjacency(step_names, explicit_pairs ++ dep_pairs)

    case find_cycle(step_names, adj) do
      nil ->
        acc

      cycle_path ->
        [
          dsl_error(
            cfg.module,
            [:powl, :kind],
            "POWL 2.0 `:partial_order` (Def. 3.5) must be strictly acyclic; cycle detected: #{format_path(cycle_path)}."
          )
          | acc
        ]
    end
  end

  # --- Operator B: Choice Graph (POWL 2.0 Def. 3.6) ---

  defp check_operator_kind(acc, %{kind: :choice_graph} = cfg, steps, step_names, step_set) do
    start_n = cfg.start_node
    end_n = cfg.end_node

    acc =
      cond do
        steps == [] ->
          [
            dsl_error(
              cfg.module,
              [:powl, :kind],
              "POWL 2.0 `:choice_graph` (Def. 3.6) requires at least one step node."
            )
            | acc
          ]

        cfg.edges == [] ->
          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "POWL 2.0 `:choice_graph` (Def. 3.6) requires explicit `edge` declarations connecting `#{inspect(start_n)}` to `#{inspect(end_n)}`."
            )
            | acc
          ]

        true ->
          acc
      end

    acc =
      if start_n == end_n do
        [
          dsl_error(
            cfg.module,
            [:powl, :start_node],
            "`start_node` and `end_node` must be distinct in `:choice_graph`."
          )
          | acc
        ]
      else
        acc
      end

    acc =
      Enum.reduce([start_n, end_n], acc, fn sentinel, errs ->
        if MapSet.member?(step_set, sentinel) do
          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "Step name `#{inspect(sentinel)}` collides with `:choice_graph` sentinel node."
            )
            | errs
          ]
        else
          errs
        end
      end)

    acc = reject_top_level_recurse(acc, cfg, steps, :choice_graph)

    valid_sources = MapSet.put(step_set, start_n)
    valid_targets = MapSet.put(step_set, end_n)

    {acc, valid_pairs, _seen} =
      Enum.reduce(cfg.edges, {acc, [], MapSet.new()}, fn %Edge{from: u, to: v} = edge,
                                                         {errs, pairs, seen} ->
        _ = edge
        edge_key = {u, v}

        cond do
          u == end_n ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph end sentinel `#{inspect(end_n)}` cannot have outgoing edges (`#{inspect(u)} -> #{inspect(v)}`)."
              )

            {[err | errs], pairs, seen}

          v == start_n ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph start sentinel `#{inspect(start_n)}` cannot have incoming edges (`#{inspect(u)} -> #{inspect(v)}`)."
              )

            {[err | errs], pairs, seen}

          u == start_n and v == end_n ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Direct edge `#{inspect(start_n)} -> #{inspect(end_n)}` is forbidden in POWL 2.0 Choice Graphs (Def. 3.6); model silent skip branches with an explicit `:tau` step."
              )

            {[err | errs], pairs, seen}

          not MapSet.member?(valid_sources, u) or not MapSet.member?(valid_targets, v) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph edge `#{inspect(u)} -> #{inspect(v)}` references an undeclared node."
              )

            {[err | errs], pairs, seen}

          u == v ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph self-loop `#{inspect(u)} -> #{inspect(u)}` violates strict acyclicity (Def. 3.6); use `kind :loop`."
              )

            {[err | errs], pairs, seen}

          MapSet.member?(seen, edge_key) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Duplicate Choice Graph edge `#{inspect(u)} -> #{inspect(v)}` (parallel edges with different guards also collapse in the adjacency; one edge per {from, to} pair)."
              )

            {[err | errs], pairs, seen}

          true ->
            {errs, [{u, v} | pairs], MapSet.put(seen, edge_key)}
        end
      end)

    {acc, dep_pairs} =
      collect_dep_pairs(acc, cfg, steps, step_set, "Choice Graph strict acyclicity")

    all_pairs = valid_pairs ++ dep_pairs
    all_nodes = [start_n | step_names] ++ [end_n]
    adj = build_adjacency(all_nodes, all_pairs)
    rev_adj = build_reverse_adjacency(all_nodes, all_pairs)

    acc =
      case find_cycle(all_nodes, adj) do
        nil ->
          acc

        cycle_path ->
          [
            dsl_error(
              cfg.module,
              [:powl, :kind],
              "POWL 2.0 `:choice_graph` (Def. 3.6) must be strictly acyclic; cycle detected: #{format_path(cycle_path)}. Model retry/reject loops with `kind :loop`."
            )
            | acc
          ]
      end

    acc =
      if steps != [] and cfg.edges != [] do
        acc
        |> check_sentinel_degree(cfg, :start, start_n, all_pairs)
        |> check_sentinel_degree(cfg, :end, end_n, all_pairs)
      else
        acc
      end

    if steps != [] and cfg.edges != [] do
      forward = bfs_reachable(start_n, adj)
      backward = bfs_reachable(end_n, rev_adj)

      unreachable =
        Enum.reject(step_names ++ [end_n], &MapSet.member?(forward, &1))

      dead_ends =
        Enum.reject([start_n | step_names], &MapSet.member?(backward, &1))

      acc =
        if unreachable == [] do
          acc
        else
          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "POWL 2.0 Choice Graph (Def. 3.6) has node(s) unreachable from `#{inspect(start_n)}`: #{inspect(unreachable)}."
            )
            | acc
          ]
        end

      if dead_ends == [] do
        acc
      else
        [
          dsl_error(
            cfg.module,
            [:powl, :edge],
            "POWL 2.0 Choice Graph (Def. 3.6) has deadlock/sink node(s) with no path to `#{inspect(end_n)}`: #{inspect(dead_ends)}."
          )
          | acc
        ]
      end
    else
      acc
    end
  end

  defp check_operator_kind(acc, %{kind: :loop} = cfg, steps, _step_names, step_set) do
    acc =
      if steps == [] do
        [
          dsl_error(
            cfg.module,
            [:powl, :kind],
            "POWL 2.0 `:loop` requires at least one step or `recurse` transition."
          )
          | acc
        ]
      else
        acc
      end

    recurse_steps = Enum.filter(steps, &(&1.__struct__ == Reactor.Dsl.Recurse))

    acc =
      cond do
        is_nil(cfg.do_branch) and recurse_steps == [] ->
          [
            dsl_error(
              cfg.module,
              [:powl, :do_branch],
              "POWL 2.0 `:loop` must declare `do_branch` or include a Reactor `recurse` step."
            )
            | acc
          ]

        not is_nil(cfg.do_branch) and not MapSet.member?(step_set, cfg.do_branch) ->
          [
            dsl_error(
              cfg.module,
              [:powl, :do_branch],
              "POWL 2.0 `:loop` `do_branch` `#{inspect(cfg.do_branch)}` does not match any declared step."
            )
            | acc
          ]

        true ->
          acc
      end

    acc =
      cond do
        cfg.redo_branch in [nil, :tau] ->
          acc

        cfg.redo_branch == cfg.do_branch ->
          [
            dsl_error(
              cfg.module,
              [:powl, :redo_branch],
              "POWL 2.0 `:loop` `redo_branch` (`#{inspect(cfg.redo_branch)}`) must be distinct from `do_branch`."
            )
            | acc
          ]

        not MapSet.member?(step_set, cfg.redo_branch) ->
          [
            dsl_error(
              cfg.module,
              [:powl, :redo_branch],
              "POWL 2.0 `:loop` `redo_branch` `#{inspect(cfg.redo_branch)}` does not match any declared step."
            )
            | acc
          ]

        true ->
          acc
      end

    acc =
      Enum.reduce(recurse_steps, acc, fn rec, errs ->
        exit_cond = Map.get(rec, :exit_condition)
        max_iter = Map.get(rec, :max_iterations)

        errs =
          if is_nil(exit_cond) do
            [
              dsl_error(
                cfg.module,
                [:reactor, rec.name, :exit_condition],
                "Loop `recurse` step `#{inspect(rec.name)}` must define an `exit_condition`."
              )
              | errs
            ]
          else
            errs
          end

        if is_integer(max_iter) and max_iter > 0 do
          errs
        else
          [
            dsl_error(
              cfg.module,
              [:reactor, rec.name, :max_iterations],
              "Loop `recurse` step `#{inspect(rec.name)}` must define a positive integer `max_iterations` bound."
            )
            | errs
          ]
        end
      end)

    acc = check_loop_sentinel_overlap(acc, cfg, step_set)
    acc = check_loop_redo_edges(acc, cfg, steps, step_set)
    check_loop_edges(acc, cfg, steps, step_set)
  end

  defp check_sentinel_degree(acc, cfg, :start, start_n, pairs) do
    if Enum.any?(pairs, fn {u, _v} -> u == start_n end) do
      acc
    else
      [
        dsl_error(
          cfg.module,
          [:powl, :start_node],
          "Choice Graph start sentinel `#{inspect(start_n)}` has no outgoing edge; no branch is enabled."
        )
        | acc
      ]
    end
  end

  defp check_sentinel_degree(acc, cfg, :end, end_n, pairs) do
    if Enum.any?(pairs, fn {_u, v} -> v == end_n end) do
      acc
    else
      [
        dsl_error(
          cfg.module,
          [:powl, :end_node],
          "Choice Graph end sentinel `#{inspect(end_n)}` has no incoming edge; no branch can complete."
        )
        | acc
      ]
    end
  end

  # --- Operator C: Structured Loop (POWL 2.0 ↺(ψ_do, ψ_redo)) ---

  defp check_loop_sentinel_overlap(acc, cfg, step_set) do
    sentinels = [cfg.start_node, cfg.end_node]

    acc =
      [{:do_branch, cfg.do_branch}, {:redo_branch, cfg.redo_branch}]
      |> Enum.reduce(acc, fn {field, value}, errs ->
        if not is_nil(value) and value in sentinels do
          [
            dsl_error(
              cfg.module,
              [:powl, field],
              "POWL 2.0 `:loop` `#{field}` `#{inspect(value)}` overlaps the `start_node`/`end_node` sentinel."
            )
            | errs
          ]
        else
          errs
        end
      end)

    Enum.reduce(sentinels, acc, fn sentinel, errs ->
      if MapSet.member?(step_set, sentinel) do
        [
          dsl_error(
            cfg.module,
            [:powl, :edge],
            "Loop step name `#{inspect(sentinel)}` collides with the `start_node`/`end_node` sentinel."
          )
          | errs
        ]
      else
        errs
      end
    end)
  end

  # A real redo branch with no declared edges has no back edge redo->do and no
  # forward edge do->redo, so the loop is structurally undefined.
  defp check_loop_redo_edges(acc, cfg, steps, step_set) do
    do_b = cfg.do_branch
    redo = cfg.redo_branch

    acc = check_loop_stray_steps(acc, cfg, steps, step_set)

    if not is_nil(do_b) and redo not in [nil, :tau] and MapSet.member?(step_set, do_b) and
         MapSet.member?(step_set, redo) do
      dep_edges =
        for step <- steps,
            dep <- Dsl.step_dependencies(step),
            do: {dep, Map.fetch!(step, :name)}

      declared = Enum.map(cfg.edges, fn %Edge{from: u, to: v} -> {u, v} end) ++ dep_edges
      has_forward = {do_b, redo} in declared
      has_back = {redo, do_b} in declared

      acc =
        if has_forward and has_back do
          acc
        else
          missing =
            [{has_forward, "forward"}, {has_back, "back"}]
            |> Enum.reject(&elem(&1, 0))
            |> Enum.map_join(" and ", &elem(&1, 1))

          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "POWL 2.0 `:loop` with `redo_branch` `#{inspect(redo)}` requires a forward edge `#{inspect(do_b)} -> #{inspect(redo)}` and a back edge `#{inspect(redo)} -> #{inspect(do_b)}` (missing: #{missing})."
            )
            | acc
          ]
        end

      Enum.reduce(cfg.edges, acc, fn %Edge{from: u, to: v}, errs ->
        if u != v and MapSet.member?(step_set, u) and MapSet.member?(step_set, v) and
             {u, v} not in [{do_b, redo}, {redo, do_b}] do
          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "Unrelated loop edge `#{inspect(u)} -> #{inspect(v)}` is neither the forward edge `#{inspect(do_b)} -> #{inspect(redo)}` nor the back edge `#{inspect(redo)} -> #{inspect(do_b)}`."
            )
            | errs
          ]
        else
          errs
        end
      end)
    else
      acc
    end
  end

  # Steps outside the do/redo subtrees (recurse steps excluded) are stray.
  defp check_loop_stray_steps(acc, %{do_branch: do_b} = cfg, steps, step_set)
       when not is_nil(do_b) do
    if MapSet.member?(step_set, do_b) do
      allowed = [do_b, cfg.redo_branch]

      steps
      |> Enum.reject(&(&1.__struct__ == Reactor.Dsl.Recurse))
      |> Enum.map(&Map.fetch!(&1, :name))
      |> Enum.reject(&(&1 in allowed))
      |> Enum.uniq()
      |> Enum.reduce(acc, fn name, errs ->
        [
          dsl_error(
            cfg.module,
            [:reactor, name],
            "Loop stray step `#{inspect(name)}` lies outside the do/redo subtrees (`#{inspect(do_b)}` / `#{inspect(cfg.redo_branch)}`)."
          )
          | errs
        ]
      end)
    else
      acc
    end
  end

  defp check_loop_stray_steps(acc, _cfg, _steps, _step_set), do: acc

  defp check_loop_edges(acc, cfg, steps, step_set) do
    allowed_back_edge =
      case {cfg.redo_branch, cfg.do_branch} do
        {redo, do_b} when is_atom(redo) and redo not in [nil, :tau] and is_atom(do_b) ->
          {redo, do_b}

        _ ->
          nil
      end

    {acc, forward_pairs} =
      Enum.reduce(cfg.edges, {acc, []}, fn %Edge{from: u, to: v}, {errs, pairs} ->
        cond do
          not MapSet.member?(step_set, u) or not MapSet.member?(step_set, v) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Loop edge `#{inspect(u)} -> #{inspect(v)}` references an undeclared step."
              )

            {[err | errs], pairs}

          u == v ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Unstructured self-loop `#{inspect(u)} -> #{inspect(u)}` is forbidden inside `:loop`."
              )

            {[err | errs], pairs}

          {u, v} == allowed_back_edge ->
            {errs, pairs}

          true ->
            {errs, [{u, v} | pairs]}
        end
      end)

    {acc, dep_pairs} = collect_dep_pairs(acc, cfg, steps, step_set, "Loop structure")

    dep_pairs = Enum.reject(dep_pairs, &(&1 == allowed_back_edge))
    nodes = step_set |> MapSet.to_list() |> Enum.sort()
    adj = build_adjacency(nodes, forward_pairs ++ dep_pairs)

    case find_cycle(nodes, adj) do
      nil ->
        acc

      cycle_path ->
        [
          dsl_error(
            cfg.module,
            [:powl, :edge],
            "POWL 2.0 `:loop` contains an unstructured cycle outside `(redo_branch -> do_branch)`: #{format_path(cycle_path)}."
          )
          | acc
        ]
    end
  end

  defp reject_top_level_recurse(acc, cfg, steps, operator) do
    Enum.reduce(steps, acc, fn step, errs ->
      if step.__struct__ == Reactor.Dsl.Recurse do
        [
          dsl_error(
            cfg.module,
            [:reactor, step.name],
            "Top-level `recurse` step `#{inspect(step.name)}` cannot appear directly in `#{inspect(operator)}`; encapsulate in `compose` or set `powl.kind :loop`."
          )
          | errs
        ]
      else
        errs
      end
    end)
  end

  # --- Graph Algorithms (Pure Adjacency Lists) ---

  defp build_adjacency(nodes, pairs) do
    base = Map.new(nodes, &{&1, []})

    Enum.reduce(pairs, base, fn {u, v}, acc ->
      existing = Map.get(acc, u, [])
      Map.put(acc, u, if(v in existing, do: existing, else: existing ++ [v]))
    end)
  end

  defp build_reverse_adjacency(nodes, pairs) do
    base = Map.new(nodes, &{&1, []})

    Enum.reduce(pairs, base, fn {u, v}, acc ->
      existing = Map.get(acc, v, [])
      Map.put(acc, v, if(u in existing, do: existing, else: existing ++ [u]))
    end)
  end

  defp bfs_reachable(start_node, adj) do
    do_bfs(:queue.from_list([start_node]), MapSet.new([start_node]), adj)
  end

  defp do_bfs(queue, visited, adj) do
    case :queue.out(queue) do
      {{:value, current}, rest} ->
        neighbors = Map.get(adj, current, [])

        {next_queue, next_visited} =
          Enum.reduce(neighbors, {rest, visited}, fn nbr, {q, vis} ->
            if MapSet.member?(vis, nbr) do
              {q, vis}
            else
              {:queue.in(nbr, q), MapSet.put(vis, nbr)}
            end
          end)

        do_bfs(next_queue, next_visited, adj)

      {:empty, _} ->
        visited
    end
  end

  defp find_cycle(nodes, adj) do
    Enum.reduce_while(Enum.sort(nodes), %{}, fn node, colors ->
      case Map.get(colors, node, :white) do
        :white ->
          case dfs_cycle(node, [node], Map.put(colors, node, :gray), adj) do
            {:cycle, path} -> {:halt, path}
            {:ok, next_colors} -> {:cont, next_colors}
          end

        _ ->
          {:cont, colors}
      end
    end)
    |> case do
      path when is_list(path) -> path
      _colors_map -> nil
    end
  end

  defp dfs_cycle(node, stack, colors, adj) do
    neighbors = Map.get(adj, node, [])

    Enum.reduce_while(neighbors, {:ok, colors}, fn nbr, {:ok, cur_colors} ->
      case Map.get(cur_colors, nbr, :white) do
        :gray ->
          cycle = extract_cycle_suffix(Enum.reverse(stack), nbr) ++ [nbr]
          {:halt, {:cycle, cycle}}

        :white ->
          case dfs_cycle(nbr, [nbr | stack], Map.put(cur_colors, nbr, :gray), adj) do
            {:cycle, _} = hit -> {:halt, hit}
            {:ok, updated} -> {:cont, {:ok, updated}}
          end

        :black ->
          {:cont, {:ok, cur_colors}}
      end
    end)
    |> case do
      {:cycle, _} = hit -> hit
      {:ok, final_colors} -> {:ok, Map.put(final_colors, node, :black)}
    end
  end

  defp extract_cycle_suffix(path, target) do
    Enum.drop_while(path, &(&1 != target))
  end

  defp format_path(nodes) do
    Enum.map_join(nodes, " -> ", &inspect/1)
  end

  defp nested_steps(%{__struct__: Reactor.Dsl.Switch} = switch) do
    match_steps =
      switch
      |> Map.get(:matches, [])
      |> Enum.flat_map(&Map.get(&1, :steps, []))

    default_steps =
      case Map.get(switch, :default) do
        nil -> []
        default -> Map.get(default, :steps, [])
      end

    match_steps ++ default_steps
  end

  defp nested_steps(step) when is_struct(step) do
    case Map.get(step, :steps) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp has_powl_extension?(mod) do
    extensions = Spark.extensions(mod)
    AshPPlan.POWL.Extension in extensions
  rescue
    _ -> false
  end

  defp dsl_error(module, path, message) do
    DslError.exception(module: module, path: path, message: hpf_tag(message))
  end

  # HPF refusal code prefix (RFC-HPF-26.12.11). Additive: the original text stays a substring.
  # Literal strings so there is no compile dependency on AshPPlan.HPF.Refusal.
  defp hpf_tag(message) do
    cond do
      String.contains?(message, "`:choice_graph` (Def. 3.6) must be strictly acyclic") or
          String.contains?(message, "Choice Graph self-loop") ->
        "0xE52E_CYCLIC_CHOICE: " <> message

      String.contains?(message, "async?") ->
        message

      true ->
        "0xE833_NON_SEPARABLE_UNSOUND: " <> message
    end
  end

  defp combine_errors(%DslError{} = first, errors) do
    joined =
      errors
      |> Enum.with_index(1)
      |> Enum.map_join("\n", fn {%DslError{message: msg}, idx} -> "#{idx}. #{msg}" end)

    DslError.exception(
      module: first.module,
      path: first.path,
      message:
        "0xE833_NON_SEPARABLE_UNSOUND: POWL 2.0 separability verification failed (#{length(errors)} violation(s)):\n#{joined}"
    )
  end

  @doc """
  Verify a standalone `%AshPPlan.POWL.Node{}` for POWL 2.0 separability, acyclic choice
  graphs (`PPLAN-SAGA-RFC-0001`, `0xE890`), bounded loop horizon (`0xE88F`), and — when
  `AshPPlan.Planlaw.Engine` is available — SESE containment via opcode `0x0316` (`0xE504`).

  Zero flower fallback: any unsound, cyclic, or kernel-refused net fails closed.
  """
  @spec verify_powl2_net(AshPPlan.POWL.Node.t(), keyword()) :: :ok | {:error, atom(), String.t()}
  def verify_powl2_net(%AshPPlan.POWL.Node{} = root, opts \\ []) when is_list(opts) do
    with :ok <- check_horizon_code(root),
         :ok <- check_node_acyclic(root),
         :ok <- check_structural_verifier(root) do
      maybe_verify_sese_kernel(root, Keyword.get(opts, :human_nodes, %{}), opts)
    end
  end

  @doc """
  Verify HITL SESE containment (`0x0316`) for `root` with `human_nodes` (a `MapSet`,
  list of node ids, or `%{id => boolean}` map) via `AshPPlan.Planlaw.Engine`.
  """
  @spec verify_sese(AshPPlan.POWL.Node.t(), MapSet.t() | [String.t()] | map(), keyword()) ::
          {:ok, non_neg_integer()} | {:error, atom(), String.t()}
  def verify_sese(%AshPPlan.POWL.Node{} = root, human_nodes \\ %{}, opts \\ [])
      when is_list(opts) do
    with :ok <- check_horizon_code(root),
         :ok <- check_node_acyclic(root),
         :ok <- check_structural_verifier(root),
         {:ok, payload} <- encode_powl_sese_payload(root, human_nodes),
         {:ok, resp} <- call_sese_engine(payload, opts) do
      decode_sese_response(resp)
    end
  end

  @doc "Encode `%AshPPlan.POWL.Node{}` and `human_nodes` into a `0x0316` slice-v1 payload."
  @spec encode_powl_sese_payload(AshPPlan.POWL.Node.t(), MapSet.t() | [String.t()] | map()) ::
          {:ok, binary()} | {:error, atom(), String.t()}
  def encode_powl_sese_payload(%AshPPlan.POWL.Node{} = root, human_nodes \\ %{}) do
    human_fn = human_predicate(human_nodes)
    {nodes, _next_idx} = flatten_powl_tree(root, 0, human_fn)
    n_nodes = length(nodes)

    kind_words = Enum.map(nodes, &<<&1.kind::unsigned-little-32>>)
    label_words = Enum.map(nodes, &<<&1.label::unsigned-little-32>>)
    human_words = Enum.map(nodes, &<<if(&1.human?, do: 1, else: 0)::unsigned-little-32>>)

    {child_off_rev, child_idx_rev, _} =
      Enum.reduce(nodes, {[0], [], 0}, fn node, {offs, idxs, cur} ->
        nxt = cur + length(node.child_indices)
        {[nxt | offs], Enum.reverse(node.child_indices, idxs), nxt}
      end)

    {edge_off_rev, edge_src_rev, edge_dst_rev, _} =
      Enum.reduce(nodes, {[0], [], [], 0}, fn node, {offs, srcs, dsts, cur} ->
        nxt = cur + length(node.local_edges)
        s = Enum.map(node.local_edges, &elem(&1, 0))
        d = Enum.map(node.local_edges, &elem(&1, 1))
        {[nxt | offs], Enum.reverse(s, srcs), Enum.reverse(d, dsts), nxt}
      end)

    child_off = Enum.reverse(child_off_rev)
    child_idx = Enum.reverse(child_idx_rev)
    edge_off = Enum.reverse(edge_off_rev)
    edge_src = Enum.reverse(edge_src_rev)
    edge_dst = Enum.reverse(edge_dst_rev)

    bin =
      IO.iodata_to_binary([
        <<n_nodes::unsigned-little-32, 0::unsigned-little-32>>,
        kind_words,
        label_words,
        Enum.map(child_off, &<<&1::unsigned-little-32>>),
        <<length(child_idx)::unsigned-little-32>>,
        Enum.map(child_idx, &<<&1::unsigned-little-32>>),
        Enum.map(edge_off, &<<&1::unsigned-little-32>>),
        <<length(edge_src)::unsigned-little-32>>,
        Enum.map(edge_src, &<<&1::unsigned-little-32>>),
        <<length(edge_dst)::unsigned-little-32>>,
        Enum.map(edge_dst, &<<&1::unsigned-little-32>>),
        human_words
      ])

    {:ok, bin}
  end

  defp check_horizon_code(root) do
    case AshPPlan.POWL.validate_horizon(root) do
      {:error, code} -> {:error, code, "loop horizon exceeds K_max = 400 yr"}
      :ok -> :ok
    end
  end

  defp check_structural_verifier(root) do
    case AshPPlan.POWL.Verifier.verify(root) do
      :ok ->
        :ok

      {:error, %{reason: reason}} ->
        {:error, :"0xE890",
         "POWL 2.0 non-separable block (#{reason}) refused with zero flower fallback (0xE890)"}
    end
  end

  defp maybe_verify_sese_kernel(root, human_nodes, opts) do
    if engine_available?(opts) do
      case verify_sese_kernel_only(root, human_nodes, opts) do
        {:ok, _n_human} -> :ok
        {:error, _code, _msg} = err -> err
      end
    else
      :ok
    end
  end

  defp verify_sese_kernel_only(root, human_nodes, opts) do
    with {:ok, payload} <- encode_powl_sese_payload(root, human_nodes),
         {:ok, resp} <- call_sese_engine(payload, opts) do
      decode_sese_response(resp)
    end
  end

  defp call_sese_engine(payload, opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    if Code.ensure_loaded?(engine) do
      engine_opts = Keyword.drop(opts, [:engine, :human_nodes])

      case apply(engine, :call_slice, [0x0316, payload, engine_opts]) do
        {:ok, resp} ->
          {:ok, resp}

        {:error, %{code: code} = refusal} ->
          {:error, map_sese_refusal_code(code),
           "planlaw 0x0316 refused SESE check (#{code}: #{inspect(Map.get(refusal, :reason))})"}

        {:error, other} ->
          {:error, :"0xE890", "planlaw 0x0316 refused SESE check (#{inspect(other)})"}
      end
    else
      {:error, :"0xE605", "AshPPlan.Planlaw.Engine unavailable for 0x0316 SESE check"}
    end
  end

  defp map_sese_refusal_code(:"0xE504"), do: :"0xE504"
  defp map_sese_refusal_code(code) when is_atom(code), do: code

  defp decode_sese_response(
         <<1::unsigned-little-32, 1::unsigned-little-32, n_human::unsigned-little-32>>
       ) do
    {:ok, n_human}
  end

  defp decode_sese_response(_) do
    {:error, :"0xE890", "malformed 0x0316 SESE response from planlaw kernel"}
  end

  defp engine_available?(opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    Code.ensure_loaded?(engine) and
      (Keyword.has_key?(opts, :engine) or Keyword.has_key?(opts, :adapter) or
         apply(engine, :available?, [Keyword.drop(opts, [:engine, :human_nodes])]))
  rescue
    _ -> false
  end

  defp human_predicate(%MapSet{} = ms), do: &MapSet.member?(ms, &1)
  defp human_predicate(list) when is_list(list), do: &(&1 in list)
  defp human_predicate(map) when is_map(map), do: &(Map.get(map, &1, false) == true)

  defp flatten_powl_tree(%AshPPlan.POWL.Node{operator: :activity, id: id}, idx, human_fn) do
    {[
       %{
         kind: 0,
         label: :erlang.phash2(id, 0xFFFF_FFFF),
         child_indices: [],
         local_edges: [],
         human?: human_fn.(id)
       }
     ], idx + 1}
  end

  defp flatten_powl_tree(%AshPPlan.POWL.Node{operator: :tau, id: id}, idx, human_fn) do
    {[%{kind: 1, label: 0, child_indices: [], local_edges: [], human?: human_fn.(id)}], idx + 1}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{operator: :sequence, id: id, children: children},
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    k = length(child_indices)
    edges = if k >= 2, do: Enum.map(0..(k - 2), &{&1, &1 + 1}), else: []

    node = %{
      kind: 2,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{
           operator: :partial_order,
           id: id,
           children: children,
           order_edges: order_edges
         },
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    pos_by_id = children |> Enum.with_index() |> Map.new(fn {c, p} -> {c.id, p} end)

    edges =
      for {s, t} <- order_edges,
          Map.has_key?(pos_by_id, s) and Map.has_key?(pos_by_id, t),
          do: {Map.fetch!(pos_by_id, s), Map.fetch!(pos_by_id, t)}

    node = %{
      kind: 2,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{operator: :choice, id: id, children: children},
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    k = length(child_indices)

    edges =
      Enum.flat_map(0..(max(k, 1) - 1), fn p ->
        if(k > 0, do: [{k, p}, {p, k + 1}], else: [{0, 1}])
      end)

    node = %{
      kind: 3,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{
           operator: :choice_graph,
           id: id,
           children: children,
           edges: raw_edges
         },
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    k = length(child_indices)

    edges =
      Enum.map(raw_edges, fn {f, t} ->
        {cg_pos(f, k), cg_pos(t, k)}
      end)

    node = %{
      kind: 3,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{operator: :loop, id: id, children: children},
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    k = length(child_indices)
    edges = if k >= 2, do: [{k, 0}, {0, 1}, {1, 0}, {0, k + 1}], else: [{k, 0}, {0, k + 1}]

    node = %{
      kind: 3,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp cg_pos(:start, k), do: k
  defp cg_pos(:end, k), do: k + 1
  defp cg_pos({:child, i}, _k), do: i

  defp flatten_children(children, start_idx, human_fn) do
    {indices_rev, nodes_acc, cur} =
      Enum.reduce(children, {[], [], start_idx}, fn child, {idxs, nodes, c_idx} ->
        {sub_nodes, nxt} = flatten_powl_tree(child, c_idx, human_fn)
        {[c_idx | idxs], nodes ++ sub_nodes, nxt}
      end)

    {Enum.reverse(indices_rev), nodes_acc, cur}
  end

  defp check_node_acyclic(%AshPPlan.POWL.Node{
         operator: :choice_graph,
         edges: edges,
         children: children
       }) do
    if graph_has_cycle?(edges) do
      {:error, :"0xE890", "cyclic POWL 2.0 choice_graph refused (0xE890)"}
    else
      check_children_acyclic(children)
    end
  end

  defp check_node_acyclic(%AshPPlan.POWL.Node{
         operator: :partial_order,
         order_edges: edges,
         children: children
       }) do
    if graph_has_cycle?(edges) do
      {:error, :"0xE890", "cyclic POWL 2.0 partial_order refused (0xE890)"}
    else
      check_children_acyclic(children)
    end
  end

  defp check_node_acyclic(%AshPPlan.POWL.Node{children: children}),
    do: check_children_acyclic(children)

  defp check_children_acyclic(children) do
    Enum.reduce_while(children, :ok, fn child, :ok ->
      case check_node_acyclic(child) do
        :ok -> {:cont, :ok}
        err -> {:halt, err}
      end
    end)
  end

  defp graph_has_cycle?(edges) do
    adj =
      Enum.reduce(edges, %{}, fn {u, v}, acc ->
        Map.update(acc, u, [v], &[v | &1])
      end)

    nodes = Map.keys(adj)

    Enum.any?(nodes, fn start ->
      dfs_cycle?(start, adj, MapSet.new(), MapSet.new())
    end)
  end

  defp dfs_cycle?(node, adj, visiting, visited) do
    cond do
      MapSet.member?(visiting, node) ->
        true

      MapSet.member?(visited, node) ->
        false

      true ->
        visiting2 = MapSet.put(visiting, node)
        neighbors = Map.get(adj, node, [])
        Enum.any?(neighbors, &dfs_cycle?(&1, adj, visiting2, visited))
    end
  end
end
