defmodule AshPPlan.POWL.Verifier do
  @moduledoc """
  Separability verification of POWL 2.0 models (Algorithm 3 class:
  PartitionMG / PartitionSM recursive decomposition, after PETRI25
  "Hierarchical Decomposition of Separable Workflow-Nets").

  A model is SOUND iff the recursion closes without a residual
  non-decomposable block. Per operator:

  - `activity` — marked-graph leaf: sound.
  - `tau`      — silent leaf transition (`POWL.tau/2`): sound when childless.
  - `sequence` — MG chain; sound iff every child is sound.
  - `choice`   — state-machine block; sound iff every child is sound.
  - `loop`     — MG cycle; sound iff body and redo are sound. A loop whose
    body is a choice is refused (`:loop_choice_body`): the loop composes
    onto a single body-sink interface but a choice exposes per-branch
    sinks (no merge), and the bounded reachability court
    (`AshPPlan.POWL.Reachability`) exhibits the stranded branch sink as a
    reachable non-final deadlock.
  - `partial_order` — MG fork/join block; sound iff the order edges are
    acyclic and no choice-class child is interior to the poset with two or
    more incomparable in- or out-flows (the PT-handle class).
  - `choice_graph` — gamma block over ▷ start / child / □ end endpoints;
    sound iff every child is sound, endpoints are in range (no dangling
    `{:child, i}`), the edges are acyclic, and every child is reachable
    from ▷ and can reach □ (no child self-loops; unreachable children
    refused).

  ## Compiler seam

  `verify/1` is the admissibility check for POWL candidates.
  `AshPPlan.Compiler.compile_spec/3` calls `validate_powl/1`, which
  delegates to `admit_powl/2` and `AshPPlan.POWL.Verifier.verify/1`
  before compilation, re-wrapping any refusal in
  `%AshPPlan.Compiler.Error{}`.
  """

  alias AshPPlan.POWL
  alias AshPPlan.POWL.Node

  @doc "Verify a POWL model: `:ok` when sound, typed refusal otherwise."
  @spec verify(term) :: :ok | {:error, map()}
  def verify(input) do
    case POWL.normalize(input) do
      {:ok, %Node{} = root} -> verify_node(root)
      {:error, %{reason: reason}} -> {:error, %{reason: reason}}
      {:error, reason} -> {:error, %{reason: reason}}
    end
  end

  # -- operator recursion

  defp verify_node(%Node{operator: :activity}), do: :ok

  defp verify_node(%Node{operator: :tau, children: []}), do: :ok

  defp verify_node(%Node{operator: :tau, id: id}) do
    {:error, %{reason: :non_separable_block, block: %{cause: :tau_with_children, block_id: id}}}
  end

  defp verify_node(%Node{operator: :loop, id: id, children: [body, redo]}) do
    case body.operator do
      :choice ->
        {:error, %{reason: :loop_choice_body, block: %{block_id: id, body_id: body.id}}}

      _ ->
        verify_children([body, redo])
    end
  end

  defp verify_node(%Node{operator: op, children: children, id: id})
       when op in [:sequence, :choice] do
    case verify_children(children) do
      :ok -> :ok
      {:error, err} -> {:error, prefix(err, id, op)}
    end
  end

  defp verify_node(%Node{operator: :partial_order} = node) do
    %Node{id: id, children: children, order_edges: edges} = node

    with :ok <- verify_children(children),
         :ok <- check_edges(children, edges),
         :ok <- check_acyclic(id, edges) do
      check_choice_interior(id, children, edges)
    end
  end

  defp verify_node(%Node{operator: :choice_graph} = node) do
    %Node{id: id, children: children, edges: edges} = node

    with :ok <- verify_children(children),
         :ok <- check_choice_endpoints(id, children, edges),
         :ok <- check_choice_acyclic(id, edges) do
      check_choice_reachability(id, children, edges)
    end
  end

  # -- choice-graph (gamma) checks

  defp check_choice_endpoints(id, children, edges) do
    max = length(children)

    bad =
      Enum.find(edges, :__missing__, fn {f, t} ->
        out_of_range?(f, max) or out_of_range?(t, max)
      end)

    case bad do
      :__missing__ ->
        :ok

      edge ->
        {:error,
         %{reason: :dangling_choice_endpoint, block: %{block_id: id, edge: edge, children: max}}}
    end
  end

  defp out_of_range?({:child, i}, max), do: not (is_integer(i) and i >= 0 and i < max)
  defp out_of_range?(_, _), do: false

  defp check_choice_acyclic(id, edges) do
    bad_edge =
      Enum.find(edges, :__missing__, fn
        {:end, _} -> true
        {_, :start} -> true
        {:start, :end} -> true
        _ -> false
      end)

    cond do
      edges == [] ->
        {:error, %{reason: :empty_choice_graph, block: %{block_id: id}}}

      bad_edge != :__missing__ ->
        {:error, %{reason: :cyclic_choice_graph, block: %{block_id: id, cycle: [bad_edge]}}}

      true ->
        case kahn(edges) do
          :ok ->
            :ok

          {:cycle, cycle} ->
            {:error, %{reason: :cyclic_choice_graph, block: %{block_id: id, cycle: cycle}}}
        end
    end
  end

  defp check_choice_reachability(id, children, edges) do
    adj = adjacency(edges)
    from_start = reachable_set(:start, adj)
    to_end = reachable_set(:end, adjacency(reverse(edges)))

    unreachable =
      children
      |> Enum.with_index()
      |> Enum.find(:__missing__, fn {_child, i} ->
        not MapSet.member?(from_start, {:child, i}) or
          not MapSet.member?(to_end, {:child, i})
      end)

    case unreachable do
      :__missing__ ->
        :ok

      {_child, i} ->
        {:error, %{reason: :unreachable_choice_child, block: %{block_id: id, child_index: i}}}
    end
  end

  defp reachable_set(target, adj) do
    walk_set([target], MapSet.new([target]), adj)
  end

  defp walk_set([], acc, _adj), do: acc

  defp walk_set(frontier, acc, adj) do
    next =
      frontier
      |> Enum.flat_map(fn n -> Map.get(adj, n, []) end)
      |> Enum.reject(&MapSet.member?(acc, &1))

    walk_set(next, MapSet.union(acc, MapSet.new(next)), adj)
  end

  defp reverse(edges), do: Enum.map(edges, fn {f, t} -> {t, f} end)

  defp verify_children([]), do: :ok

  defp verify_children([child | rest]) do
    case verify_node(child) do
      :ok -> verify_children(rest)
      {:error, _} = err -> err
    end
  end

  # -- partial-order checks

  defp check_edges(children, edges) do
    ids = MapSet.new(children, & &1.id)

    bad =
      Enum.find(edges, :__missing__, fn {s, t} ->
        not (MapSet.member?(ids, s) and MapSet.member?(ids, t))
      end)

    case bad do
      :__missing__ ->
        :ok

      edge ->
        {:error,
         %{reason: :non_separable_block, block: %{cause: :unknown_order_edge, edge: edge}}}
    end
  end

  defp check_acyclic(id, edges) do
    case kahn(edges) do
      :ok ->
        :ok

      {:cycle, cycle} ->
        {:error,
         %{
           reason: :non_separable_block,
           block: %{cause: :order_cycle, block_id: id, cycle: cycle}
         }}
    end
  end

  # Kahn's algorithm: peel zero-in-degree nodes; leftovers touch a cycle
  defp kahn(edges) do
    nodes =
      edges |> Enum.flat_map(fn {s, t} -> [s, t] end) |> Enum.uniq()

    indeg =
      Enum.reduce(edges, %{}, fn {_, t}, acc -> Map.update(acc, t, 1, &(&1 + 1)) end)

    by_source = Enum.group_by(edges, &elem(&1, 0), &elem(&1, 1))

    frontier = Enum.filter(nodes, fn n -> not Map.has_key?(indeg, n) end)

    leftover = peel(frontier, indeg, by_source, MapSet.new(nodes))

    case leftover do
      [] -> :ok
      cycle -> {:cycle, Enum.sort(cycle)}
    end
  end

  defp peel(frontier, indeg, by_source, remaining) do
    case frontier do
      [] ->
        MapSet.to_list(remaining)

      [n | rest] ->
        children = Map.get(by_source, n, [])

        {updated_indeg, freed} =
          Enum.reduce(children, {indeg, []}, fn c, {acc, freed} ->
            d = acc[c] - 1

            if d == 0 do
              {Map.put(acc, c, 0), [c | freed]}
            else
              {Map.put(acc, c, d), freed}
            end
          end)

        remaining = MapSet.delete(remaining, n)
        peel(rest ++ freed, updated_indeg, by_source, remaining)
    end
  end

  # -- PT-handle check: choice-class child interior to the poset

  defp check_choice_interior(id, children, edges) do
    preds = predecessors(edges)
    succs = successors(edges)

    children
    |> Enum.filter(fn c -> c.operator in [:choice, :choice_graph] end)
    |> Enum.find_value(fn child ->
      interior_block(child.id, preds, succs, edges)
    end)
    |> case do
      nil -> :ok
      block -> {:error, %{reason: :non_separable_block, block: Map.put(block, :block_id, id)}}
    end
  end

  defp interior_block(cid, preds, succs, edges) do
    pin = Map.get(preds, cid, [])
    pout = Map.get(succs, cid, [])

    cond do
      length(pin) >= 2 and not totally_ordered?(pin, edges) ->
        %{cause: :pt_handle_choice_interior, side: :in, node: cid, nodes: pin}

      length(pout) >= 2 and not totally_ordered?(pout, edges) ->
        %{cause: :pt_handle_choice_interior, side: :out, node: cid, nodes: pout}

      true ->
        nil
    end
  end

  # true iff `nodes` are pairwise comparable under the transitive closure
  defp totally_ordered?(nodes, edges) do
    adj = adjacency(edges)

    pairs =
      for {x, i} <- Enum.with_index(nodes), {y, j} <- Enum.with_index(nodes), i < j do
        {x, y}
      end

    Enum.all?(pairs, fn {x, y} ->
      reachable?(x, y, adj) or reachable?(y, x, adj)
    end)
  end

  defp adjacency(edges) do
    Enum.reduce(edges, %{}, fn {s, t}, acc -> Map.update(acc, s, [t], &[t | &1]) end)
  end

  defp reachable?(from, to, adj), do: walk([from], MapSet.new([from]), to, adj)

  defp walk([], _seen, _to, _adj), do: false

  defp walk(frontier, seen, to, adj) do
    next =
      frontier
      |> Enum.flat_map(fn n -> Map.get(adj, n, []) end)
      |> Enum.reject(&MapSet.member?(seen, &1))

    cond do
      to in next -> true
      next == [] -> false
      true -> walk(next, MapSet.union(seen, MapSet.new(next)), to, adj)
    end
  end

  defp predecessors(edges) do
    Enum.reduce(edges, %{}, fn {s, t}, acc -> Map.update(acc, t, [s], &[s | &1]) end)
  end

  defp successors(edges) do
    Enum.reduce(edges, %{}, fn {s, t}, acc -> Map.update(acc, s, [t], &[t | &1]) end)
  end

  # -- error shaping

  defp prefix({:error, %{block: block} = err}, id, _op) do
    {:error, %{err | block: Map.put(block, :within, [id | Map.get(block, :within, [])])}}
  end

  defp prefix(other, _id, _op), do: other
end

defmodule AshPPlan.POWL.Reachability do
  @moduledoc """
  Bounded reachability simulator over the POWL AST (T-006 property court).

  Compiles a POWL model to a Petri-net-style marking simulation and fires
  transitions from the initial marking, collecting the bounded reachable
  set. Verdict fields:

  - `outcome` — `:sound | :deadlock | :unbounded | :orphan_tokens`
  - `deadlocks` — reachable markings with no enabled transition that are
    not the final marking (T-006 case 1: the known unsound
    `loop(choice(a,b), c)` class must exhibit one of these);
  - `orphans` — places marked somewhere in the reachable set that never
    appear in any marking from which the final marking is reachable
    (tokens that can never contribute to completion);
  - `final_reachable` — whether the clean completion is reachable;
  - `budget_exhausted` — the marking budget ran out (infinite state space).

  ## Translation (authored semantics, disclosed)

  - `activity` — one transition; a `nil`-label activity is silent (`:tau`).
  - `tau` — one silent transition (`:tau`) from source to sink.
  - `choice` — silent split into each child's source; block sinks are the
    concatenation of child sinks. Choice does not merge branch sinks:
    SM-class branch threads stay distinguishable so composition defects
    stay observable.
  - `sequence` — sink(child_i) wired to source(child_{i+1}); block sinks
    are the last child's sinks.
  - `loop` — the MG-cycle class the verifier claims (verifier.ex:13):
    body -> redo -> cycle with no silent exit and no sink of its own. The
    loop composes onto a single body-sink interface; a choice body does
    not provide a single sink (no merge), so the loop wires its redo from
    `hd(body sinks)` only and any further branch sink is stranded with no
    outgoing transition. That is the composition the verifier moduledoc
    discloses as unproven; this court exhibits its consequence as a real
    reachable deadlock.
  - `partial_order` — silent fork into each child source, order edges as
    silent ordering wires sink(child_s) -> source(child_t), sinks joined
    by silent tau into one join place.
  - `choice_graph` — silent entry per `{:start, _}` edge, child-to-child
    wiring per edges, `{_, :end}` edges wired by silent tau into the
    block sink.
  """

  alias AshPPlan.POWL
  alias AshPPlan.POWL.Node

  @default_max_markings 50_000

  @typedoc "A net place (opaque key)."
  @type place :: term()

  @typedoc "A transition: input places, output places, label."
  @type transition :: {ins :: [place()], outs :: [place()], label :: term()}

  @typedoc "A marking is a set of places."
  @type marking :: MapSet.t(place())

  @typedoc "Compiled block: nets plus interface (source place, sink places)."
  @type block :: {nets :: [transition()], source :: place(), sinks :: [place()]}

  @doc "Simulate a POWL model and return the bounded reachability verdict."
  @spec simulate(term, keyword()) :: {:ok, verdict :: map()} | {:error, %{reason: atom()}}
  def simulate(input, opts \\ []) do
    max = Keyword.get(opts, :max_markings, @default_max_markings)

    case POWL.normalize(input) do
      {:ok, %Node{} = root} -> {:ok, analyse(root, max)}
      {:error, %{reason: reason}} -> {:error, %{reason: reason}}
    end
  end

  @doc "Simulate and raise on refusal (court convenience)."
  @spec simulate!(term, keyword()) :: map()
  def simulate!(input, opts \\ []) do
    case simulate(input, opts) do
      {:ok, verdict} ->
        verdict

      {:error, %{reason: reason}} ->
        raise ArgumentError, "unusable POWL model: #{inspect(reason)}"
    end
  end

  # -- analysis ---------------------------------------------------------------

  defp analyse(root, max) do
    {nets, source, sinks} = compile(root)
    final = {:final, make_ref()}

    nets = nets ++ Enum.map(sinks, fn p -> {[p], [final], :tau} end)

    initial = MapSet.new([source])
    final_marking = MapSet.new([final])

    {reachable, budget_exhausted} = explore(nets, initial, max)

    final_reachable = MapSet.member?(reachable, final_marking)

    deadlocks =
      reachable
      |> Enum.reject(&(&1 == final_marking))
      |> Enum.filter(fn marking ->
        not Enum.any?(nets, fn {ins, _outs, _label} -> enabled?(ins, marking) end)
      end)
      |> Enum.map(&MapSet.to_list/1)

    co = co_reachable(reachable, nets, final_marking)

    marked_places = reachable |> Enum.flat_map(&MapSet.to_list/1) |> MapSet.new()

    orphans =
      marked_places
      |> Enum.reject(fn place ->
        Enum.any?(co, fn marking -> MapSet.member?(marking, place) end)
      end)

    outcome =
      cond do
        deadlocks != [] -> :deadlock
        budget_exhausted -> :budget_exhausted
        not final_reachable -> :unreachable_final
        orphans != [] -> :orphan_tokens
        true -> :sound
      end

    %{
      outcome: outcome,
      deadlocks: deadlocks,
      orphans: orphans,
      final_reachable: final_reachable,
      budget_exhausted: budget_exhausted,
      markings_explored: MapSet.size(reachable)
    }
  end

  # Places marked in some reachable marking but absent from every marking
  # that can still reach the final marking.
  defp co_reachable(reachable, nets, final_marking) do
    if MapSet.member?(reachable, final_marking) do
      index = Map.new(reachable, fn m -> {m, true} end)
      grow_co(nets, reachable, index, MapSet.new([final_marking]))
    else
      MapSet.new()
    end
  end

  defp grow_co(nets, reachable, index, co) do
    next =
      Enum.reduce(reachable, co, fn marking, acc ->
        if MapSet.member?(acc, marking) do
          acc
        else
          feeds_final? =
            Enum.any?(nets, fn {ins, outs, _label} ->
              enabled?(ins, marking) and MapSet.member?(acc, fire(marking, ins, outs))
            end)

          if feeds_final?, do: MapSet.put(acc, marking), else: acc
        end
      end)

    if MapSet.equal?(next, co) do
      next
    else
      grow_co(nets, reachable, index, next)
    end
  end

  # -- exploration ------------------------------------------------------------

  defp explore(nets, initial, max) do
    explore(nets, :queue.from_list([initial]), MapSet.new([initial]), max)
  end

  defp explore(nets, queue, seen, max) do
    if MapSet.size(seen) > max, do: {seen, true}, else: explore_step(nets, queue, seen, max)
  end

  defp explore_step(nets, queue, seen, max) do
    case :queue.out(queue) do
      {:empty, _} ->
        {seen, false}

      {{:value, marking}, queue} ->
        {queue, seen} =
          nets
          |> Enum.filter(fn {ins, _outs, _label} -> enabled?(ins, marking) and ins != [] end)
          |> Enum.map(fn {ins, outs, _label} -> fire(marking, ins, outs) end)
          |> Enum.reduce({queue, seen}, fn successor, {queue, seen} ->
            if MapSet.member?(seen, successor) do
              {queue, seen}
            else
              {:queue.in(successor, queue), MapSet.put(seen, successor)}
            end
          end)

        explore(nets, queue, seen, max)
    end
  end

  defp enabled?(ins, marking) do
    Enum.all?(ins, fn p -> MapSet.member?(marking, p) end)
  end

  defp fire(marking, ins, outs) do
    marking
    |> MapSet.difference(MapSet.new(ins))
    |> MapSet.union(MapSet.new(outs))
  end

  # -- compile ----------------------------------------------------------------

  defp compile(%Node{operator: :activity, id: id, label: label}) do
    src = {:act_in, id, make_ref()}
    snk = {:act_out, id, make_ref()}
    net([{[src], [snk], label || :tau}], src, [snk])
  end

  defp compile(%Node{operator: :tau, id: id}) do
    src = {:tau_in, id, make_ref()}
    snk = {:tau_out, id, make_ref()}
    net([{[src], [snk], :tau}], src, [snk])
  end

  defp compile(%Node{operator: :sequence, children: []}) do
    p = {:empty, make_ref()}
    net([], p, [p])
  end

  defp compile(%Node{operator: :sequence, children: children}) do
    blocks = Enum.map(children, &compile/1)

    first = hd(blocks)

    {nets, _last} =
      Enum.reduce(Enum.drop(blocks, 1), {elem(first, 0), first}, fn
        block, {nets, prev} ->
          wires =
            for p <- elem(prev, 2), s <- [elem(block, 1)] do
              {[p], [s], :tau}
            end

          {nets ++ wires ++ elem(block, 0), block}
      end)

    net(nets, elem(first, 1), elem(List.last(blocks), 2))
  end

  defp compile(%Node{operator: :choice, children: []}) do
    p = {:empty_choice, make_ref()}
    net([], p, [p])
  end

  defp compile(%Node{operator: :choice, children: children}) do
    blocks = Enum.map(children, &compile/1)
    src = {:choice, make_ref()}

    split =
      for block <- blocks do
        {[src], [elem(block, 1)], :tau}
      end

    nets = Enum.flat_map(blocks, &elem(&1, 0)) ++ split

    net(nets, src, Enum.flat_map(blocks, &elem(&1, 2)))
  end

  defp compile(%Node{operator: :loop, children: [body, redo]} = node) do
    %Node{id: id} = node
    body_block = compile(body)
    redo_block = compile(redo)
    src = {:loop, id, make_ref()}

    wired_sink = hd(elem(body_block, 2))

    entry = {[src], [elem(body_block, 1)], :tau}
    redo_entry = {[wired_sink], [elem(redo_block, 1)], :tau}

    redo_return =
      for p <- elem(redo_block, 2) do
        {[p], [src], :tau}
      end

    nets =
      [entry, redo_entry] ++
        Enum.flat_map([body_block, redo_block], &elem(&1, 0)) ++ redo_return

    # MG-cycle: no silent exit, no sinks of its own; any body sink beyond
    # hd is stranded (no outgoing transition) — the disclosed-unproven
    # loop/choice composition, exhibited as a real deadlock.
    net(nets, src, [])
  end

  defp compile(%Node{operator: :partial_order, children: children, order_edges: edges}) do
    blocks = Enum.map(children, &compile/1)
    src = {:po, make_ref()}
    join = {:po_join, make_ref()}

    fork = for block <- blocks, do: {[src], [elem(block, 1)], :tau}

    by_id = Map.new(Enum.with_index(children), fn {c, i} -> {c.id, i} end)

    edge_wires =
      for {s, t} <- edges,
          is_map_key(by_id, s),
          is_map_key(by_id, t) do
        {[hd(elem(Enum.at(blocks, by_id[s]), 2))], [elem(Enum.at(blocks, by_id[t]), 1)], :tau}
      end

    join_wires =
      for block <- blocks, p <- elem(block, 2) do
        {[p], [join], :tau}
      end

    nets =
      Enum.flat_map(blocks, &elem(&1, 0)) ++
        fork ++ edge_wires ++ join_wires

    net(nets, src, [join])
  end

  defp compile(%Node{operator: :choice_graph, children: children, edges: edges}) do
    blocks = Enum.map(children, &compile/1)
    src = {:cg, make_ref()}
    snk = {:cg_end, make_ref()}

    entry =
      for {:start, {:child, i}} <- edges do
        {[src], [elem(Enum.at(blocks, i), 1)], :tau}
      end

    inner =
      for {{:child, i}, {:child, j}} <- edges do
        {[hd(elem(Enum.at(blocks, i), 2))], [elem(Enum.at(blocks, j), 1)], :tau}
      end

    exits =
      for {{:child, i}, :end} <- edges do
        {[hd(elem(Enum.at(blocks, i), 2))], [snk], :tau}
      end

    nets =
      Enum.flat_map(blocks, &elem(&1, 0)) ++ entry ++ inner ++ exits

    net(nets, src, [snk])
  end

  defp net(nets, source, sinks), do: {nets, source, sinks}
end
