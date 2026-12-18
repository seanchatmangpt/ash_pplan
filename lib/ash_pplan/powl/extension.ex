defmodule AshPPlan.POWL.Transformers.GenerateModel do
  @moduledoc """
  Compile-time `Spark.Dsl.Transformer` that runs POWL 2.0 separability and Saga
  completeness checks before `Reactor.Dsl.Transformer` plans the Reactor struct,
  persisting `%AshPPlan.POWL.Dsl.Model{}` under `:powl_model`.
  """

  use Spark.Dsl.Transformer

  alias AshPPlan.POWL.Dsl
  alias AshPPlan.POWL.Dsl.Model
  alias AshPPlan.POWL.Verifiers.{VerifySagaCompleteness, VerifySeparability}
  alias Spark.Dsl.Transformer

  @impl Spark.Dsl.Transformer
  def before?(Reactor.Dsl.Transformer), do: true
  def before?(_), do: false

  @impl Spark.Dsl.Transformer
  def after?(Ash.Reactor.Dsl.ActionTransformer), do: true
  def after?(Ash.Reactor.Dsl.MiddlewareTransformer), do: true
  def after?(_), do: false

  @impl Spark.Dsl.Transformer
  def transform(dsl_state) do
    with :ok <- VerifySeparability.verify(dsl_state),
         :ok <- VerifySagaCompleteness.verify(dsl_state) do
      cfg = Dsl.extract_config(dsl_state)

      steps =
        case Dsl.reactor_steps(dsl_state) do
          [] -> Dsl.workflow_steps(dsl_state)
          reactor_steps -> reactor_steps
        end

      model = %Model{
        module: cfg.module,
        kind: cfg.kind,
        reversible?: cfg.reversible?,
        allow_async?: cfg.allow_async?,
        start_node: cfg.start_node,
        end_node: cfg.end_node,
        do_branch: cfg.do_branch,
        redo_branch: cfg.redo_branch,
        silent_steps: MapSet.to_list(cfg.silent_steps) |> Enum.sort(),
        step_names: Enum.map(steps, &Map.fetch!(&1, :name)),
        edges: cfg.edges,
        transitions: cfg.transitions
      }

      {:ok, Transformer.persist(dsl_state, :powl_model, model)}
    end
  end
end

defmodule AshPPlan.POWL.Info do
  @moduledoc """
  Introspection helpers for compiled POWL 2.0 Reactor/Workflow modules and raw `dsl_state` maps.
  """

  alias AshPPlan.POWL.Dsl
  alias AshPPlan.POWL.Dsl.Model
  alias AshPPlan.POWL.Verifiers.{VerifySagaCompleteness, VerifySeparability}
  alias Spark.Dsl.Transformer

  @spec model(module() | map()) :: {:ok, Model.t()} | :error
  def model(module) when is_atom(module) do
    if function_exported?(module, :spark_dsl_config, 0) do
      model(module.spark_dsl_config())
    else
      :error
    end
  end

  def model(dsl_state) when is_map(dsl_state) do
    case Transformer.get_persisted(dsl_state, :powl_model) do
      %Model{} = persisted -> {:ok, persisted}
      _ -> :error
    end
  end

  @spec powl_kind(module() | map()) :: Model.kind()
  def powl_kind(target) do
    case model(target) do
      {:ok, %Model{kind: kind}} -> kind
      :error -> Dsl.extract_config(to_dsl_state(target)).kind
    end
  end

  @spec powl_reversible?(module() | map()) :: boolean()
  def powl_reversible?(target) do
    case model(target) do
      {:ok, %Model{reversible?: rev}} -> rev
      :error -> Dsl.extract_config(to_dsl_state(target)).reversible?
    end
  end

  @doc """
  Returns the compile-time `:tau` / `INPUT_REQUIRED` segment plan persisted by
  `AshPPlan.POWL.Transformers.SegmentTauReactor`.
  """
  @spec tau_segments(module() | map()) :: {:ok, map()} | :error
  def tau_segments(target) do
    AshPPlan.POWL.Transformers.SegmentTauReactor.segment_plan(target)
  end

  @spec violations(module() | map()) :: [Spark.Error.DslError.t()]
  def violations(target) do
    dsl = to_dsl_state(target)
    VerifySeparability.violations(dsl) ++ VerifySagaCompleteness.violations(dsl)
  end

  defp to_dsl_state(module) when is_atom(module), do: module.spark_dsl_config()
  defp to_dsl_state(dsl_state) when is_map(dsl_state), do: dsl_state
end

defmodule AshPPlan.POWL.Extension do
  @moduledoc """
  `Spark.Dsl.Extension` adding POWL 2.0 Separable Workflow-Net validation and
  reversible Saga enforcement to `Reactor` v1.0.8 and `AshPPlan` workflows.

  ## Usage

      defmodule MyApp.OrderFulfillmentReactor do
        use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]

        powl do
          kind :choice_graph
          reversible? true

          edge :start, :validate
          edge :validate, :charge_card, guard: :valid
          edge :validate, :reject_order, guard: :invalid
          edge :charge_card, :end
          edge :reject_order, :end
        end
        # ...
      end
  """

  alias AshPPlan.POWL.Dsl
  alias AshPPlan.POWL.Transformers.{GenerateModel, SegmentTauReactor}
  alias AshPPlan.POWL.Verifiers.{VerifySagaCompleteness, VerifySeparability}

  use Spark.Dsl.Extension,
    sections: Dsl.sections(),
    transformers: [GenerateModel, SegmentTauReactor],
    verifiers: [VerifySeparability, VerifySagaCompleteness]
end
