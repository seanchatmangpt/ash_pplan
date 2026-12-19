defmodule AshPPlan.POWL.Dsl do
  @moduledoc """
  Spark DSL schema, target structs, and pure introspection helpers for POWL 2.0
  separable workflow nets and reversible Reactor Sagas.
  """

  alias Spark.Dsl.{Entity, Section, Transformer}

  defmodule Edge do
    @moduledoc """
    Directed edge `(from, to)` inside a `powl` declaration.
    Represents a causal precedence pair in `:partial_order`, a routing branch in
    `:choice_graph`, or structured do/redo linkage in `:loop`.
    """
    defstruct [
      :from,
      :to,
      :guard,
      :kind,
      :__identifier__,
      :__spark_metadata__
    ]

    @type t :: %__MODULE__{
            from: atom(),
            to: atom(),
            guard: term(),
            kind: :causal | :choice | nil,
            __identifier__: term(),
            __spark_metadata__: term()
          }
  end

  defmodule Transition do
    @moduledoc """
    Optional POWL 2.0 metadata annotation bound to a named Reactor or P-Plan step.
    """
    defstruct [
      :name,
      :label,
      :compensated_by,
      :side_effect?,
      :__identifier__,
      :__spark_metadata__
    ]

    @type t :: %__MODULE__{
            name: atom(),
            label: atom() | nil,
            compensated_by: atom() | String.t() | nil,
            side_effect?: boolean() | nil,
            __identifier__: term(),
            __spark_metadata__: term()
          }
  end

  defmodule Model do
    @moduledoc """
    Verified compile-time POWL 2.0 model persisted onto the Spark DSL state under `:powl_model`.
    """
    defstruct [
      :module,
      :kind,
      :reversible?,
      :allow_async?,
      :start_node,
      :end_node,
      :do_branch,
      :redo_branch,
      :silent_steps,
      :step_names,
      :edges,
      :transitions
    ]

    @type kind :: :partial_order | :choice_graph | :loop

    @type t :: %__MODULE__{
            module: module(),
            kind: kind(),
            reversible?: boolean(),
            allow_async?: boolean(),
            start_node: atom(),
            end_node: atom(),
            do_branch: atom() | nil,
            redo_branch: atom() | nil,
            silent_steps: [atom()],
            step_names: [atom()],
            edges: [Edge.t()],
            transitions: %{optional(atom()) => Transition.t()}
          }
  end

  @edge_entity %Entity{
    name: :edge,
    describe: "Declares a directed POWL 2.0 precedence or choice edge between two nodes.",
    target: Edge,
    args: [:from, :to],
    schema: [
      from: [
        type: :atom,
        required: true,
        doc: "Source step name or `:choice_graph` start sentinel (`:start`)."
      ],
      to: [
        type: :atom,
        required: true,
        doc: "Target step name or `:choice_graph` end sentinel (`:end`)."
      ],
      guard: [
        type: :any,
        required: false,
        doc: "Optional branch predicate or label distinguishing parallel choice guards."
      ],
      kind: [
        type: {:one_of, [:causal, :choice]},
        required: false,
        doc: "Optional explicit edge role annotation."
      ]
    ]
  }

  @transition_entity %Entity{
    name: :transition,
    describe:
      "Attaches POWL 2.0 transition semantics (`:tau` label or `compensated_by`) to a step.",
    target: Transition,
    identifier: :name,
    args: [:name],
    schema: [
      name: [
        type: :atom,
        required: true,
        doc: "Name of the Reactor or workflow step."
      ],
      label: [
        type: :atom,
        required: false,
        doc: "Formal transition label; set `:tau` for pure observation/formatting steps."
      ],
      compensated_by: [
        type: {:or, [:atom, :string]},
        required: false,
        doc: "Inverse step name or P-Plan compensation IRI."
      ],
      side_effect?: [
        type: :boolean,
        required: false,
        doc: "Explicitly marks whether a step mutates external state."
      ]
    ]
  }

  @powl_section %Section{
    name: :powl,
    describe: "Declares POWL 2.0 separability structure and Saga reversibility invariants.",
    entities: [@edge_entity, @transition_entity],
    schema: [
      kind: [
        type: {:one_of, [:partial_order, :choice_graph, :loop]},
        default: :partial_order,
        doc:
          "POWL 2.0 operator governing this Reactor (`:partial_order`, `:choice_graph`, or `:loop`)."
      ],
      reversible?: [
        type: :boolean,
        default: false,
        doc:
          "When `true`, every mutating transition and composed subnet must implement Saga `undo`."
      ],
      allow_async?: [
        type: :boolean,
        default: true,
        doc: "When `false`, enforces `async?: false` across all steps and routing constructs."
      ],
      start_node: [
        type: :atom,
        default: :start,
        doc: "Start sentinel node (▷) for `:choice_graph` models."
      ],
      end_node: [
        type: :atom,
        default: :end,
        doc: "End sentinel node (□) for `:choice_graph` models."
      ],
      do_branch: [
        type: :atom,
        required: false,
        doc: "Primary body step/subnet (ψ_do) when `kind` is `:loop`."
      ],
      redo_branch: [
        type: {:or, [:atom, {:in, [nil]}]},
        required: false,
        doc: "Optional retry/reject step/subnet (ψ_redo, or `:tau`/`nil`) when `kind` is `:loop`."
      ],
      silent_steps: [
        type: {:list, :atom},
        default: [],
        doc: "Step names treated as silent τ-transitions (`l(t) = :tau`)."
      ],
      known_compensators: [
        type: {:list, {:or, [:atom, :string]}},
        default: [],
        doc:
          "Externally declared compensator names/IRIs accepted by `compensated_by` in addition to declared steps."
      ]
    ]
  }

  # Reactor's `:reactor` section entities (reactor/lib/reactor/dsl.ex) are Around, Collect,
  # Compose, Debug, Flunk, Group, Input, Map, Recurse, Step, Switch, Template; only Input is
  # a non-step. `return` is a section option, not an entity. Middleware lives in the
  # `:middlewares` subsection; nested Argument/WaitFor/Where/Guard/Switch.* are listed so they
  # are never mistaken for steps if surfaced in an entity list.
  @non_step_reactor_structs [
    Reactor.Dsl.Input,
    Reactor.Dsl.Middleware,
    Reactor.Dsl.Argument,
    Reactor.Dsl.WaitFor,
    Reactor.Dsl.Where,
    Reactor.Dsl.Guard,
    Reactor.Dsl.Switch.Match,
    Reactor.Dsl.Switch.Default
  ]

  @spec powl_section() :: Section.t()
  def powl_section, do: @powl_section

  @spec sections() :: [Section.t()]
  def sections, do: [@powl_section]

  @doc """
  Extracts normalized `:powl` options, edges, and transitions from `dsl_state`.
  """
  @spec extract_config(map()) :: %{
          module: module(),
          kind: Model.kind(),
          reversible?: boolean(),
          allow_async?: boolean(),
          start_node: atom(),
          end_node: atom(),
          do_branch: atom() | nil,
          redo_branch: atom() | nil,
          silent_steps: MapSet.t(atom()),
          known_compensators: MapSet.t(atom() | String.t()),
          edges: [Edge.t()],
          transitions: %{optional(atom()) => Transition.t()}
        }
  def extract_config(dsl_state) do
    entities = Transformer.get_entities(dsl_state, [:powl])

    edges =
      Enum.filter(entities, fn
        %Edge{} -> true
        _ -> false
      end)

    transitions =
      entities
      |> Enum.filter(fn
        %Transition{} -> true
        _ -> false
      end)
      |> Map.new(fn %Transition{name: name} = tr -> {name, tr} end)

    explicit_silent =
      case Transformer.get_option(dsl_state, [:powl], :silent_steps) do
        list when is_list(list) -> list
        _ -> []
      end

    transition_silent =
      for {name, %Transition{label: :tau}} <- transitions, do: name

    %{
      module: Transformer.get_persisted(dsl_state, :module),
      kind: option_or_default(dsl_state, [:powl], :kind, :partial_order),
      reversible?: option_or_default(dsl_state, [:powl], :reversible?, false),
      allow_async?: option_or_default(dsl_state, [:powl], :allow_async?, true),
      start_node: option_or_default(dsl_state, [:powl], :start_node, :start),
      end_node: option_or_default(dsl_state, [:powl], :end_node, :end),
      do_branch: Transformer.get_option(dsl_state, [:powl], :do_branch),
      redo_branch: Transformer.get_option(dsl_state, [:powl], :redo_branch),
      silent_steps: MapSet.new(explicit_silent ++ transition_silent),
      known_compensators:
        MapSet.new(
          case Transformer.get_option(dsl_state, [:powl], :known_compensators) do
            list when is_list(list) -> list
            _ -> []
          end
        ),
      edges: edges,
      transitions: transitions
    }
  end

  @doc """
  Returns top-level step entities declared in `[:reactor]`, excluding `input` and `middleware`.
  """
  @spec reactor_steps(map()) :: [struct()]
  def reactor_steps(dsl_state) do
    dsl_state
    |> Transformer.get_entities([:reactor])
    |> Enum.filter(&reactor_step_entity?/1)
  end

  @doc """
  Returns task/step entities declared in `[:workflow]` when attached to an `AshPPlan` workflow module.
  """
  @spec workflow_steps(map()) :: [struct()]
  def workflow_steps(dsl_state) do
    dsl_state
    |> Transformer.get_entities([:workflow])
    |> Enum.filter(fn entity ->
      is_struct(entity) and is_atom(Map.get(entity, :name)) and not is_nil(Map.get(entity, :name))
    end)
  end

  @doc """
  Extracts upstream step names referenced by `result(:dep)` or `wait_for` on a Reactor step entity.
  """
  @spec step_dependencies(struct()) :: [atom()]
  def step_dependencies(step) when is_struct(step) do
    argument_deps =
      step |> Map.get(:arguments) |> List.wrap() |> Enum.flat_map(&argument_dep/1)

    wait_for_deps =
      step |> Map.get(:wait_for) |> List.wrap() |> Enum.flat_map(&wait_for_dep/1)

    Enum.uniq(argument_deps ++ wait_for_deps)
  end

  defp reactor_step_entity?(%{__struct__: struct_mod} = entity) do
    name = Map.get(entity, :name)
    struct_mod not in @non_step_reactor_structs and is_atom(name) and not is_nil(name)
  end

  defp reactor_step_entity?(_), do: false

  # An argument's `source` (or the argument itself) being a `Reactor.Template.Result`.
  defp argument_dep(%{source: source}), do: result_dep(source)
  defp argument_dep(other), do: result_dep(other)

  defp result_dep(%{__struct__: Reactor.Template.Result, name: dep})
       when is_atom(dep) and not is_nil(dep),
       do: [dep]

  defp result_dep(_), do: []

  defp wait_for_dep(%{__struct__: Reactor.Dsl.WaitFor, names: names}) when is_list(names),
    do: Enum.filter(names, &(is_atom(&1) and not is_nil(&1)))

  defp wait_for_dep(dep) when is_atom(dep) and not is_nil(dep), do: [dep]
  defp wait_for_dep(other), do: result_dep(other)

  defp option_or_default(dsl_state, path, key, default) do
    case Transformer.get_option(dsl_state, path, key) do
      nil -> default
      value -> value
    end
  end
end

# SPDX-FileCopyrightText: 2026 ash_pplan contributors <https://github.com/seanchatmangpt/ash_pplan/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule AshPPlan.POWL.Dsl.Check do
  @moduledoc """
  Pure structural checks for the POWL DSL (no Spark, no processes).

  Follows Kourani & van der Aalst, "POWL 2.0" (choice graphs, Def. 3.6) and
  the Kahn peel kernel of `AshPPlan.POWL.Verifier`, so there is one
  algorithm for acyclicity.

  Choice graphs are acyclic: they have a unique source `:start`, a unique
  sink `:halt`, and every node lies on a directed path `:start -> :halt`.
  Repetition is expressed by the `:loop` kind (nodes `:do` and `:redo`),
  never by a cycle in a choice graph. Because a finite acyclic graph with a
  unique source and unique sink has every node on such a path, no separate
  reachability check exists.

  The `:loop` kind uses a fixed vocabulary: the body node `:do` and the
  redo node `:redo`, with edges limited to `{:do, :redo}` (required) and
  `{:redo, :do}` (optional).

  `cyclic_*` results name only nodes that lie on a cycle, never nodes that
  merely hang off one.

  All functions are total: malformed input (non-lists, improper lists,
  non-pair edges, malformed steps) yields
  `{:error, %{reason: :malformed, nodes: []}}`.

  ## Examples

      iex> AshPPlan.POWL.Dsl.Check.separability(:partial_order, [{:a, :b}])
      :ok

      iex> AshPPlan.POWL.Dsl.Check.separability(:partial_order, [{:a, :a}])
      {:error, %{reason: :reflexive_edge, nodes: [:a]}}

      iex> AshPPlan.POWL.Dsl.Check.separability(:choice_graph, [])
      {:error, %{reason: :bad_start, nodes: []}}

      iex> AshPPlan.POWL.Dsl.Check.separability(:loop, [{:do, :redo}, {:redo, :do}])
      :ok

      iex> AshPPlan.POWL.Dsl.Check.separability(:partial_order, [{:a, :b}, {:b, :c}, {:c, :b}])
      {:error, %{reason: :cyclic_partial_order, nodes: [:b, :c]}}

      iex> AshPPlan.POWL.Dsl.Check.separability(:partial_order, [{:a, :b} | :tail])
      {:error, %{reason: :malformed, nodes: []}}

      iex> AshPPlan.POWL.Dsl.Check.saga(true, [%{name: :pay, side_effecting?: true, inverse: nil}])
      {:error, %{reason: :missing_undo, nodes: [:pay]}}

      iex> step = %{name: :pay, side_effecting?: true, inverse: nil}
      iex> AshPPlan.POWL.Dsl.Check.saga(true, [step, step])
      {:error, %{reason: :missing_undo, nodes: [:pay]}}
  """

  @type kind :: :partial_order | :choice_graph | :loop
  @type edge :: {term, term}
  @type result :: :ok | {:error, %{reason: atom, nodes: [term]}}

  @malformed {:error, %{reason: :malformed, nodes: []}}

  @doc "Check that `edges` form a separable block of the given `kind`."
  @spec separability(kind | term, [edge] | term, keyword) :: result
  def separability(kind, edges, opts \\ [])

  def separability(kind, edges, _opts)
      when kind in [:partial_order, :choice_graph, :loop] and is_list(edges) do
    if proper_list?(edges) and Enum.all?(edges, &match?({_, _}, &1)) do
      check(kind, edges)
    else
      @malformed
    end
  end

  def separability(_kind, _edges, _opts), do: @malformed

  @doc """
  Check saga reversibility: when `reversible?` is true every side-effecting
  step needs a non-nil `inverse`.
  """
  @spec saga(boolean | term, [map] | term) :: result
  def saga(false, steps) when is_list(steps) do
    if well_formed_steps?(steps), do: :ok, else: @malformed
  end

  def saga(true, steps) when is_list(steps) do
    if well_formed_steps?(steps) do
      case for(%{side_effecting?: true, inverse: nil, name: n} <- steps, do: n) do
        [] -> :ok
        names -> {:error, %{reason: :missing_undo, nodes: sorted_uniq(names)}}
      end
    else
      @malformed
    end
  end

  def saga(_reversible?, _steps), do: @malformed

  defp well_formed_steps?(steps) do
    proper_list?(steps) and
      Enum.all?(steps, fn
        %{name: _, side_effecting?: b, inverse: _} when is_boolean(b) -> true
        _ -> false
      end)
  end

  # -- kinds

  defp check(:partial_order, edges) do
    case sorted_uniq(for {n, n} <- edges, do: n) do
      [] ->
        case kahn(edges) do
          :ok -> :ok
          {:cycle, nodes} -> {:error, %{reason: :cyclic_partial_order, nodes: nodes}}
        end

      nodes ->
        {:error, %{reason: :reflexive_edge, nodes: nodes}}
    end
  end

  defp check(:choice_graph, edges) do
    nodes = nodes_of(edges)
    sources = nodes_without(nodes, Enum.map(edges, &elem(&1, 1)))
    sinks = nodes_without(nodes, Enum.map(edges, &elem(&1, 0)))

    cond do
      sources != [:start] ->
        {:error, %{reason: :bad_start, nodes: offenders(nodes, sources, :start)}}

      sinks != [:halt] ->
        {:error, %{reason: :bad_end, nodes: offenders(nodes, sinks, :halt)}}

      true ->
        choice_graph_paths(edges)
    end
  end

  defp check(:loop, edges) do
    allowed = [{:do, :redo}, {:redo, :do}]
    nodes = nodes_of(edges)

    bad =
      sorted_uniq(
        Enum.reject(nodes, &(&1 in [:do, :redo])) ++
          for({f, t} = e <- edges, e not in allowed, n <- [f, t], do: n)
      )

    cond do
      bad != [] -> {:error, %{reason: :bad_loop, nodes: bad}}
      {:do, :redo} not in edges -> {:error, %{reason: :bad_loop, nodes: [:do, :redo]}}
      true -> :ok
    end
  end

  # A finite DAG with unique source :start and unique sink :halt has every
  # node on a :start -> :halt path, so acyclicity is the only remaining check.
  defp choice_graph_paths(edges) do
    case kahn(edges) do
      {:cycle, cyc} -> {:error, %{reason: :cyclic_choice_graph, nodes: cyc}}
      :ok -> :ok
    end
  end

  # Offending nodes for a bad unique source/sink: the extra zero-degree
  # nodes, plus the designated node when it carries the forbidden degree.
  defp offenders(nodes, zero_degree, designated) do
    extra = Enum.reject(zero_degree, &(&1 == designated))

    wrong_degree =
      if designated in nodes and designated not in zero_degree,
        do: [designated],
        else: []

    sorted_uniq(extra ++ wrong_degree)
  end

  # -- shared kernel (mirrors AshPPlan.POWL.Verifier)

  defp nodes_of(edges), do: edges |> Enum.flat_map(fn {s, t} -> [s, t] end) |> sorted_uniq()

  defp nodes_without(nodes, covered), do: Enum.reject(nodes, &(&1 in covered))

  defp sorted_uniq(list), do: list |> Enum.uniq() |> Enum.sort()

  defp proper_list?([]), do: true
  defp proper_list?([_ | t]), do: proper_list?(t)
  defp proper_list?(_), do: false

  # Kahn's algorithm: peel zero-in-degree nodes; the leftovers are cycle
  # members plus nodes downstream of a cycle. Only nodes that lie ON a cycle
  # (reach themselves via >= 1 edge) are reported.
  defp kahn(edges) do
    nodes = nodes_of(edges)
    indeg = Enum.frequencies_by(edges, fn {_, t} -> t end)
    by_source = Enum.group_by(edges, &elem(&1, 0), &elem(&1, 1))
    frontier = Enum.reject(nodes, &Map.has_key?(indeg, &1))

    case peel(frontier, indeg, by_source, MapSet.new(nodes)) do
      [] -> :ok
      left -> {:cycle, left |> Enum.filter(&on_cycle?(&1, by_source)) |> Enum.sort()}
    end
  end

  defp on_cycle?(n, by_source),
    do: reaches?(Map.get(by_source, n, []), n, by_source, MapSet.new())

  defp reaches?([], _target, _adj, _seen), do: false

  defp reaches?([n | rest], target, adj, seen) do
    cond do
      n == target -> true
      MapSet.member?(seen, n) -> reaches?(rest, target, adj, seen)
      true -> reaches?(Map.get(adj, n, []) ++ rest, target, adj, MapSet.put(seen, n))
    end
  end

  defp peel([], _indeg, _by_source, remaining), do: MapSet.to_list(remaining)

  defp peel([n | rest], indeg, by_source, remaining) do
    {indeg, freed} =
      by_source
      |> Map.get(n, [])
      |> Enum.reduce({indeg, []}, fn c, {acc, freed} ->
        d = acc[c] - 1
        acc = Map.put(acc, c, d)
        if d == 0, do: {acc, [c | freed]}, else: {acc, freed}
      end)

    peel(rest ++ freed, indeg, by_source, MapSet.delete(remaining, n))
  end
end
