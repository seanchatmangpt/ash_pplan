defmodule AshPPlan.Verifiers.VerifyThrottleLoop do
  @moduledoc """
  Compile-time `Spark.Dsl.Verifier`: a `:choice_graph` whose edges form a cycle is an unbounded
  retry and is refused. Retries must be a structured `kind :loop`, whose redo is bounded and
  backpressured by `AshPPlan.Throttle.Gate`.
  """

  use Spark.Dsl.Verifier

  alias AshPPlan.POWL.Dsl
  alias Spark.Error.DslError

  @impl Spark.Dsl.Verifier
  def verify(dsl_state) do
    cfg = Dsl.extract_config(dsl_state)

    if cfg.kind == :choice_graph do
      case cycle(Enum.map(cfg.edges, &{&1.from, &1.to})) do
        nil ->
          :ok

        path ->
          {:error,
           DslError.exception(
             module: cfg.module,
             path: [:powl, :kind],
             message:
               "0xE832_CYCLIC_CHOICE: POWL throttle: cyclic choice-graph retry #{Enum.map_join(path, " -> ", &inspect/1)}; " <>
                 "model retries with `kind :loop` (bounded redo under WIP backpressure)."
           )}
      end
    else
      :ok
    end
  end

  @doc "First cycle (as a closed node path) in `edges`, or nil."
  @spec cycle([{atom(), atom()}]) :: [atom()] | nil
  def cycle(edges) do
    adj = Enum.group_by(edges, &elem(&1, 0), &elem(&1, 1))

    edges
    |> Enum.flat_map(&Tuple.to_list/1)
    |> Enum.uniq()
    |> Enum.reduce_while(MapSet.new(), fn n, done ->
      if MapSet.member?(done, n) do
        {:cont, done}
      else
        case dfs(n, adj, [n], done) do
          {:cycle, p} -> {:halt, {:cycle, p}}
          {:ok, done} -> {:cont, done}
        end
      end
    end)
    |> case do
      {:cycle, p} -> p
      _done -> nil
    end
  end

  # `done` holds nodes whose whole subtree is proven acyclic, so each node is expanded once: O(V+E).
  defp dfs(n, adj, path, done) do
    adj
    |> Map.get(n, [])
    |> Enum.reduce_while({:ok, done}, fn m, {:ok, done} ->
      cond do
        m in path ->
          {:halt, {:cycle, ((Enum.take_while(path, &(&1 != m)) ++ [m]) |> Enum.reverse()) ++ [m]}}

        MapSet.member?(done, m) ->
          {:cont, {:ok, done}}

        true ->
          case dfs(m, adj, [m | path], done) do
            {:cycle, _} = c -> {:halt, c}
            {:ok, done} -> {:cont, {:ok, done}}
          end
      end
    end)
    |> case do
      {:ok, done} -> {:ok, MapSet.put(done, n)}
      cycle -> cycle
    end
  end
end
