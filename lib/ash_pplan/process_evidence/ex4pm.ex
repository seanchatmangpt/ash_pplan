defmodule AshPPlan.ProcessEvidence.Ex4pm do
  @moduledoc """
  Adapter mapping `AshPPlan.ProcessEvidence.Event` to `Ex4pm.Event` /
  `Ex4pm.EventRelationship` / `Ex4pm.EventLog`.

  Ex4pm is a test/dev-only dependency: every reference is guarded by `Code.ensure_loaded?/1` and
  made via `apply/3`/`struct!/2`, so this compiles without it. When absent (or `available?: false`
  is passed) every call returns `{:error, %{reason: :unsupported, detail: :ex4pm_not_available}}`.

  `export/3` delegates serialization of the real `Ex4pm.EventLog` to the engine writer
  `Ex4pm.OCEL.Writer.encode/1` (OCEL 2.0 JSON; no local serializer) and `parse/2` reads it back
  through the real reader `Ex4pm.OCEL.normalize/1`.
  """

  @behaviour AshPPlan.ProcessEvidence

  @unsupported {:error, %{reason: :unsupported, detail: :ex4pm_not_available}}

  @doc "True when Ex4pm structs and reader are loadable."
  def available? do
    Enum.all?(
      [
        Ex4pm.Event,
        Ex4pm.EventLog,
        Ex4pm.EventRelationship,
        Ex4pm.ObjectRef,
        Ex4pm.Subject,
        Ex4pm.OCEL
      ],
      &Code.ensure_loaded?/1
    )
  end

  defp ok?(opts), do: Keyword.get_lazy(opts, :available?, &available?/0)

  @impl true
  def events(_run), do: @unsupported

  @impl true
  def export(events, format \\ :ocel2_json), do: export(events, format, [])

  @doc "Export through Ex4pm.EventLog -> OCEL 2.0 JSON. Opts: `available?: boolean`."
  def export(events, :ocel2_json, opts) when is_list(events) do
    with {:ok, log} <- to_event_log(events, opts) do
      apply(Ex4pm.OCEL.Writer, :encode, [log])
    end
  end

  def export(_events, format, _opts), do: {:error, %{reason: :unsupported_format, format: format}}

  @doc "Map events to a list of Ex4pm.Event structs."
  def to_events(events, opts \\ []) when is_list(events) do
    if ok?(opts), do: {:ok, Enum.map(events, &map_event/1)}, else: @unsupported
  end

  @doc "Map events to an Ex4pm.EventLog."
  def to_event_log(events, opts \\ []) when is_list(events) do
    if ok?(opts) do
      evs = Enum.map(events, &map_event/1)

      objects =
        events
        |> Enum.flat_map(& &1.objects)
        |> Enum.uniq_by(fn {_t, id, _q} -> id end)
        |> Map.new(fn {t, id, _q} -> {id, struct!(Ex4pm.ObjectRef, id: id, type: t)} end)

      normalized = %{events: evs, objects: objects, object_relationships: []}

      {:ok,
       struct!(Ex4pm.EventLog,
         events: evs,
         objects: objects,
         subject: apply(Ex4pm.Subject, :new, [:event_log, normalized]),
         metadata: %{event_count: length(evs), object_count: map_size(objects)}
       )}
    else
      @unsupported
    end
  end

  @doc "Parse OCEL 2.0 JSON back into an Ex4pm.EventLog via the real Ex4pm reader."
  def parse(json, opts \\ []) when is_binary(json) do
    if ok?(opts) do
      with {:ok, raw} <- Jason.decode(json) do
        case apply(Ex4pm.OCEL, :normalize, [raw]) do
          {:ok, log} -> {:ok, log}
          {:error, reason} -> {:error, %{reason: :ex4pm_refused, detail: reason}}
        end
      end
    else
      @unsupported
    end
  end

  defp map_event(e) do
    rels =
      Enum.map(e.objects, fn {_t, id, q} ->
        struct!(Ex4pm.EventRelationship, object_id: id, qualifier: q)
      end)

    struct!(Ex4pm.Event,
      id: e.id,
      activity: e.activity,
      timestamp: e.timestamp,
      object_ids: Enum.map(e.objects, fn {_t, id, _q} -> id end),
      relationships: rels,
      attributes: Map.put(e.attributes, :subject_id, e.subject_id)
    )
  end

  @doc """
  Pure-Elixir OCEL 2.0 round-trip behavioral equivalence check (`PartitionMG` / `PartitionSM` /
  `ConvertNetToPOWL`, `ARD-INV-14`, `0xE894`). Verifies every observed event activity belongs
  to the declared POWL 2.0 alphabet and respects all strict partial-order predecessor edges.
  """
  @spec verify_powl_ocel_roundtrip(AshPPlan.POWL.Node.t(), [map()]) :: :ok | {:error, atom()}
  def verify_powl_ocel_roundtrip(%AshPPlan.POWL.Node{} = root, events) when is_list(events) do
    alphabet = collect_powl_activities(root)
    order_edges = collect_powl_order_edges(root)

    seen_indices =
      events
      |> Enum.with_index()
      |> Enum.reduce(%{}, fn {ev, idx}, acc ->
        act = to_string(Map.get(ev, :activity) || Map.get(ev, "activity") || "")
        Map.put_new(acc, act, idx)
      end)

    unknown_activity? =
      Enum.any?(Map.keys(seen_indices), fn act ->
        act == "" or not MapSet.member?(alphabet, act)
      end)

    order_violated? =
      Enum.any?(order_edges, fn {pred, succ} ->
        case {Map.get(seen_indices, pred), Map.get(seen_indices, succ)} do
          {nil, nil} -> false
          {nil, _s_idx} -> true
          {p_idx, s_idx} when is_integer(s_idx) -> p_idx > s_idx
          _ -> false
        end
      end)

    if unknown_activity? or order_violated? do
      {:error, :"0xE894"}
    else
      :ok
    end
  end

  defp collect_powl_activities(%AshPPlan.POWL.Node{operator: :activity, id: id, label: label}) do
    MapSet.new(Enum.reject([id, label], &is_nil/1))
  end

  defp collect_powl_activities(%AshPPlan.POWL.Node{children: children}) do
    Enum.reduce(children, MapSet.new(), fn c, acc ->
      MapSet.union(acc, collect_powl_activities(c))
    end)
  end

  defp collect_powl_order_edges(%AshPPlan.POWL.Node{operator: :sequence, children: children}) do
    seq_edges =
      children
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.flat_map(fn [a, b] ->
        if a.operator == :activity and b.operator == :activity, do: [{a.id, b.id}], else: []
      end)

    seq_edges ++ Enum.flat_map(children, &collect_powl_order_edges/1)
  end

  defp collect_powl_order_edges(%AshPPlan.POWL.Node{
         operator: :partial_order,
         order_edges: edges,
         children: children
       }) do
    edges ++ Enum.flat_map(children, &collect_powl_order_edges/1)
  end

  defp collect_powl_order_edges(%AshPPlan.POWL.Node{children: children}) do
    Enum.flat_map(children, &collect_powl_order_edges/1)
  end
end
