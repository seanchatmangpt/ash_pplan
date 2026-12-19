defmodule AshPPlan.POWL do
  @moduledoc """
  POWL 2.0 process-model AST for AshPPlan.

  Prior art: `ex4pm lib/ex4pm_engine/powl.ex` (read-only, consulted via git show
  into /tmp scratch). Operators: activity leaves, sequence, choice, loop, and
  partial orders (strict order relations over children), and choice
  graphs (gamma blocks with ▷ start / child / □ end endpoints).

  Models are trees of `%AshPPlan.POWL.Node{}`. Verify with
  `AshPPlan.POWL.Verifier.verify/1`.
  """

  defmodule Node do
    @moduledoc false

    defstruct [:id, :operator, :label, children: [], order_edges: [], edges: [], metadata: %{}]

    @type choice_endpoint :: :start | {:child, non_neg_integer()} | :end

    @type t :: %__MODULE__{
            id: String.t(),
            operator:
              :activity | :tau | :sequence | :choice | :loop | :partial_order | :choice_graph,
            label: String.t() | nil,
            children: [t()],
            order_edges: [{String.t(), String.t()}],
            edges: [{choice_endpoint(), choice_endpoint()}],
            metadata: map()
          }
  end

  @type powl_node :: Node.t()
  @type edge :: {String.t(), String.t()}
  @type endpoint :: :start | {:child, non_neg_integer()} | :end

  @doc "Activity leaf: one labeled transition."
  @spec activity(term, term) :: powl_node()
  def activity(id, label \\ nil) do
    %Node{id: to_id(id), operator: :activity, label: label && to_string(label)}
  end

  @doc "Silent temporal wait or INPUT_REQUIRED boundary (`:tau`, PPLAN-SAGA-RFC-0001)."
  @spec tau(term, map()) :: powl_node()
  def tau(id, metadata \\ %{}) when is_map(metadata) do
    %Node{id: to_id(id), operator: :tau, label: "tau", metadata: metadata}
  end

  @doc "Validate bounded loop/recurrence horizon (`K_max = 400` years -> `0xE88F`)."
  @spec validate_horizon(powl_node()) :: :ok | {:error, atom()}
  def validate_horizon(%Node{operator: :loop, metadata: meta, children: children}) do
    years = Map.get(meta, :horizon_years, 0)

    cond do
      not is_integer(years) or years < 0 or years > 400 ->
        {:error, :"0xE88F"}

      Map.get(meta, :unbounded, false) == true ->
        {:error, :"0xE88F"}

      true ->
        Enum.reduce_while(children, :ok, fn c, :ok ->
          case validate_horizon(c) do
            :ok -> {:cont, :ok}
            err -> {:halt, err}
          end
        end)
    end
  end

  def validate_horizon(%Node{children: children}) do
    Enum.reduce_while(children, :ok, fn c, :ok ->
      case validate_horizon(c) do
        :ok -> {:cont, :ok}
        err -> {:halt, err}
      end
    end)
  end

  @doc "Sequential composition of children."
  @spec sequence(term, [powl_node()]) :: powl_node()
  def sequence(id, children) when is_list(children) do
    %Node{id: to_id(id), operator: :sequence, children: children}
  end

  @doc "Exclusive choice between children."
  @spec choice(term, [powl_node()]) :: powl_node()
  def choice(id, children) when is_list(children) do
    %Node{id: to_id(id), operator: :choice, children: children}
  end

  @doc "Loop with a body and a redo branch."
  @spec loop(term, powl_node(), powl_node()) :: powl_node()
  def loop(id, body, redo) do
    %Node{id: to_id(id), operator: :loop, children: [body, redo]}
  end

  @doc "Partial order over children with strict-order edges."
  @spec partial_order(term, [powl_node()], [edge()]) :: powl_node()
  def partial_order(id, children, order_edges) when is_list(children) and is_list(order_edges) do
    %Node{
      id: to_id(id),
      operator: :partial_order,
      children: children,
      order_edges: Enum.map(order_edges, fn {s, t} -> {to_id(s), to_id(t)} end)
    }
  end

  @doc """
  Choice graph (gamma): children wired through ▷ start / child / □ end
  endpoints. Endpoint vocabulary re-derived from beam4pm's
  `ChoiceGraphEndpoint` ("Start" | {"Child": i} | "End") — no cross-repo
  import.

  An edge `{from, to}` where `from`/`to` is `:start`, `:end`, or
  `{:child, i}` indexing `children`.
  """
  @spec choice_graph(term, [powl_node()], [{endpoint(), endpoint()}]) :: powl_node()
  def choice_graph(id, children, edges) when is_list(children) and is_list(edges) do
    %Node{
      id: to_id(id),
      operator: :choice_graph,
      children: children,
      edges: Enum.map(edges, fn {f, t} -> {to_endpoint(f), to_endpoint(t)} end)
    }
  end

  @doc """
  Normalize divergent representations into a POWL node.

  Accepts a `%Node{}`, a candidate map `%{formalism: :powl, plan: plan}` or
  `%{plan: plan}`, or a catalog plan map `%{steps: [...]}` where each step
  carries `iri`, `label`, and `predecessors`.
  """
  @spec normalize(term) :: {:ok, powl_node()} | {:error, %{reason: atom()}}
  def normalize(%Node{} = node), do: {:ok, node}

  def normalize(%{formalism: :powl, plan: plan}), do: normalize(plan)

  def normalize(%{plan: plan}) when is_map(plan), do: normalize(plan)

  def normalize(%{steps: steps}) when is_list(steps) do
    children =
      Enum.map(steps, fn step ->
        activity(step[:iri] || step[:label], step[:label])
      end)

    ids = MapSet.new(children, & &1.id)

    edges =
      Enum.flat_map(steps, fn step ->
        step_id = to_id(step[:iri] || step[:label])
        preds = step[:predecessors] || []

        Enum.map(preds, fn p -> {to_id(p), step_id} end)
      end)

    case Enum.find(edges, :__missing__, fn {s, t} ->
           not MapSet.member?(ids, s) or not MapSet.member?(ids, t)
         end) do
      :__missing__ ->
        root_id = "po_" <> root_suffix(steps)

        {:ok,
         %Node{
           id: root_id,
           operator: :partial_order,
           children: children,
           order_edges: edges
         }}

      {s, t} ->
        {:error, %{reason: :unknown_predecessor, edge: {s, t}}}
    end
  end

  def normalize(_other), do: {:error, %{reason: :unsupported_powl_shape}}

  defp root_suffix([first | _]) do
    first
    |> case do
      %{iri: iri} when is_binary(iri) -> iri
      %{label: label} when is_binary(label) -> label
      _ -> "anon"
    end
    |> to_string()
    |> String.replace(~r/\W+/, "_")
  end

  defp root_suffix([]), do: "empty"

  defp to_id(id) when is_binary(id), do: id
  defp to_id(id), do: to_string(id)

  defp to_endpoint(:start), do: :start
  defp to_endpoint(:end), do: :end
  defp to_endpoint({:child, i}) when is_integer(i) and i >= 0, do: {:child, i}
  defp to_endpoint(i) when is_integer(i) and i >= 0, do: {:child, i}
end
