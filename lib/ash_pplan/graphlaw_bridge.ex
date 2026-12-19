defmodule AshPPlan.GraphLawBridge do
  @moduledoc """
  Probe-first integration bridge between `AshPPlan` workflows/sagas and `AshGraphLaw`.

  `AshGraphLaw` is an optional runtime capability: this module never introduces a
  compile-time dependency on `AshGraphLaw`. Every call probes `Code.ensure_loaded?/1`
  and dispatches through `apply/3`, failing closed with
  `{:error, {:unsupported, :ash_graphlaw}}` when the engine module is not loaded.

  GraphLaw derives and validates invariants; nothing here grants actuation authority.
  """

  alias AshPPlan.Standing
  alias AshPPlan.Workflow.Model
  alias AshPPlan.Workflow.Runtime

  @default_module AshGraphLaw
  @unsupported {:error, {:unsupported, :ash_graphlaw}}

  @type bridge_opt ::
          {:graphlaw_module, module()}
          | {:server, GenServer.server()}
          | {:timeout, pos_integer()}
          | {:signed_lease, term()}
          | {:trusted_keys, term()}
          | {:max_skew_secs, pos_integer()}
          | {:lease, term()}
          | {:unverified_lease, term()}
          | {:now_unix, integer()}

  @doc """
  Returns `true` when the configured GraphLaw module is loaded and exports `law/3`.
  """
  @spec available?([bridge_opt()]) :: boolean()
  def available?(opts \\ []) when is_list(opts) do
    mod = graphlaw_module(opts)
    Code.ensure_loaded?(mod) and function_exported?(mod, :law, 3)
  end

  @doc """
  Probes `AshGraphLaw.capabilities/1`.

  Fails closed with `{:error, {:unsupported, :ash_graphlaw}}` when unloaded.
  """
  @spec capabilities([bridge_opt()]) :: {:ok, map()} | {:error, term()}
  def capabilities(opts \\ []) when is_list(opts) do
    mod = graphlaw_module(opts)

    if Code.ensure_loaded?(mod) and function_exported?(mod, :capabilities, 1) do
      apply(mod, :capabilities, [graphlaw_opts(opts)])
    else
      @unsupported
    end
  end

  @doc """
  Verifies a workflow (module, `%AshPPlan.Workflow.Model{}`, or map/keyword spec)
  against `AshGraphLaw` invariants.

  Fails closed with `{:error, {:unsupported, :ash_graphlaw}}` when `AshGraphLaw`
  is not loaded.
  """
  @spec verify_workflow(term(), [map()], [bridge_opt()]) :: {:ok, term()} | {:error, term()}
  def verify_workflow(source, steps \\ default_workflow_steps(), opts \\ [])
      when is_list(steps) and is_list(opts) do
    if available?(opts) do
      with {:ok, %Model{} = model} <- Runtime.model(source),
           :ok <- Model.validate(model) do
        ttl = workflow_to_turtle(model)
        verify_invariants(ttl, steps, opts)
      end
    else
      @unsupported
    end
  end

  @doc """
  Verifies a standing run map or standing receipt against `AshGraphLaw` invariants.

  Fails closed with `{:error, {:unsupported, :ash_graphlaw}}` when `AshGraphLaw`
  is not loaded.
  """
  @spec verify_standing(map(), [map()], [bridge_opt()]) :: {:ok, term()} | {:error, term()}
  def verify_standing(run_or_receipt, steps \\ default_standing_steps(), opts \\ [])
      when is_map(run_or_receipt) and is_list(steps) and is_list(opts) do
    if available?(opts) do
      ttl = standing_to_turtle(run_or_receipt)
      verify_invariants(ttl, steps, opts)
    else
      @unsupported
    end
  end

  @doc """
  Low-level probe-first dispatch to `AshGraphLaw.law/3`.

  Fails closed with `{:error, {:unsupported, :ash_graphlaw}}` when unloaded.
  """
  @spec verify_invariants(String.t() | map(), [map()], [bridge_opt()]) ::
          {:ok, term()} | {:error, term()}
  def verify_invariants(data, steps, opts \\ []) when is_list(steps) and is_list(opts) do
    mod = graphlaw_module(opts)

    if Code.ensure_loaded?(mod) and function_exported?(mod, :law, 3) do
      apply(mod, :law, [data, steps, graphlaw_opts(opts)])
    else
      @unsupported
    end
  end

  @doc "Default GraphLaw admission steps for workflow invariant verification."
  @spec default_workflow_steps() :: [map()]
  def default_workflow_steps do
    [%{"op" => "validate", "profile" => "ash_pplan_workflow"}]
  end

  @doc "Default GraphLaw admission steps for standing invariant verification."
  @spec default_standing_steps() :: [map()]
  def default_standing_steps do
    [%{"op" => "validate", "profile" => "ash_pplan_standing"}]
  end

  # ---- internal ----

  defp graphlaw_module(opts), do: Keyword.get(opts, :graphlaw_module, @default_module)
  defp graphlaw_opts(opts), do: Keyword.delete(opts, :graphlaw_module)

  defp workflow_to_turtle(%Model{} = model) do
    wf_id = sanitize_id(model.name || "workflow")
    goal = escape_literal(to_string(model.goal || ""))
    version = escape_literal(to_string(model.version || "1"))

    task_triples =
      model.tasks
      |> List.wrap()
      |> Enum.map_join("\n", fn task ->
        tid = sanitize_id(Map.get(task, :id) || Map.get(task, :name) || "task")
        cap = escape_literal(to_string(Map.get(task, :capability, "")))

        deps =
          (Map.get(task, :depends_on) || Map.get(task, :after) || [])
          |> List.wrap()
          |> Enum.map_join(", ", &"pplan:task_#{sanitize_id(&1)}")

        dep_clause = if deps == "", do: "", else: " ;\n  pplan:isPrecededBy #{deps}"

        """
        pplan:task_#{tid} a pplan:Step ;
          pplan:isStepOfPlan pplan:wf_#{wf_id} ;
          ashp:capability "#{cap}"#{dep_clause} .
        """
      end)

    """
    @prefix pplan: <http://purl.org/net/p-plan#> .
    @prefix ashp: <https://ash-pplan.dev/ns#> .

    pplan:wf_#{wf_id} a pplan:Plan ;
      ashp:goal "#{goal}" ;
      ashp:version "#{version}" .

    #{task_triples}
    """
    |> String.trim()
  end

  defp standing_to_turtle(run_or_receipt) do
    standing_val =
      case Map.get(run_or_receipt, :standing) do
        nil ->
          case Standing.standing(run_or_receipt) do
            :alive -> "ALIVE"
            {:lost, layers} -> "LOST:" <> Enum.map_join(layers, ",", &Atom.to_string/1)
          end

        explicit ->
          to_string(explicit)
      end

    run_id = sanitize_id(Map.get(run_or_receipt, :run_id) || "run")

    """
    @prefix ashp: <https://ash-pplan.dev/ns#> .

    ashp:run_#{run_id} a ashp:StandingRun ;
      ashp:standing "#{escape_literal(standing_val)}" .
    """
    |> String.trim()
  end

  defp sanitize_id(value) do
    value
    |> to_string()
    |> String.replace(~r/[^a-zA-Z0-9_]/, "_")
  end

  defp escape_literal(str) do
    str
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
    |> String.replace("\r", "\\r")
    |> String.replace("\n", "\\n")
  end
end
