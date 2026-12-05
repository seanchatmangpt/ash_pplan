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
