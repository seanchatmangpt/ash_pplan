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
      is_struct(entity) and is_atom(Map.get(entity, :name))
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
    struct_mod not in @non_step_reactor_structs and is_atom(Map.get(entity, :name))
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
