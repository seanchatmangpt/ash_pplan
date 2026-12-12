defmodule AshPPlan.MirrorSim.Run do
  @moduledoc """
  Mirror-sim area `/run/*`: drives the real `AshPPlan.Action.Run` refusal boundary
  over HTTP. Terms are rendered to JSON by `jsonable/1`.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json

  plug(:match)
  plug(:dispatch)

  @doc "Routes mounted by this area."
  @spec surfaces() :: [map()]
  def surfaces do
    [%{module: AshPPlan.Action.Run, fun: :run, arity: 3, route: "/run/run"}]
  end

  @doc """
  Render any term as JSON-safe data: atoms and structs become strings, tuples
  become lists, maps get string keys.
  """
  @spec jsonable(term()) :: term()
  def jsonable(nil), do: nil
  def jsonable(v) when is_boolean(v) or is_number(v) or is_binary(v), do: v
  def jsonable(v) when is_atom(v), do: Atom.to_string(v)
  def jsonable(v) when is_list(v), do: Enum.map(v, &jsonable/1)
  def jsonable(v) when is_tuple(v), do: v |> Tuple.to_list() |> Enum.map(&jsonable/1)

  def jsonable(%_{} = v), do: inspect(v, limit: 30)

  def jsonable(v) when is_map(v),
    do: Map.new(v, fn {k, val} -> {key(k), jsonable(val)} end)

  def jsonable(v), do: inspect(v, limit: 30)

  defp key(k) when is_binary(k), do: k
  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k), do: inspect(k)

  post "/run" do
    params = conn.params
    opts = run_opts(params["opts"])
    args = run_args(params["arguments"])

    case AshPPlan.Action.Run.run(%{arguments: args}, opts, %{}) do
      {:error, %AshPPlan.Action.Run.Refusal{} = e} ->
        Json.refuse(conn, e.reason, e.details)

      {:error, other} ->
        Json.refuse(conn, "action_error", inspect(other, limit: 20))

      {:ok, v} ->
        Json.send_json(conn, 200, %{"ok" => jsonable(v)})
    end
  end

  match _ do
    Json.refuse(conn, "unknown_route", "no run route #{conn.method} #{conn.request_path}", 404)
  end

  defp run_opts(%{} = o) do
    []
    |> maybe_put(:plans, o["plans"])
    |> maybe_put(:handlers, if(o["handlers"] == true, do: %{}, else: nil))
    |> maybe_put(:allow_halt?, o["allow_halt?"])
  end

  defp run_opts(_), do: []

  defp maybe_put(kw, _k, nil), do: kw
  defp maybe_put(kw, k, v), do: Keyword.put(kw, k, v)

  defp run_args(%{} = a) do
    Enum.reduce(a, %{}, fn
      {"plan_iri", v}, acc -> Map.put(acc, :plan_iri, v)
      {"input", v}, acc -> Map.put(acc, :input, v)
      {"handlers", v}, acc -> Map.put(acc, :handlers, v)
      _, acc -> acc
    end)
  end

  defp run_args(_), do: %{}
end
