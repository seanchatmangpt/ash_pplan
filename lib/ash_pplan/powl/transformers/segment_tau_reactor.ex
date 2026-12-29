defmodule AshPPlan.POWL.Transformers.SegmentTauReactor do
  @moduledoc """
  Compile-time `Spark.Dsl.Transformer` that segments any `Ash.Reactor` or `Reactor`
  containing `:tau` or `INPUT_REQUIRED` boundary steps into discrete segment plans
  (`:seg_0`, `:seg_1`, ...).

  For every segment preceding a `:tau` / `INPUT_REQUIRED` boundary:
  - Persists a discrete segment plan under `:powl_tau_segments` (`AshPPlan.POWL.Info.tau_segments/1`).
  - Injects a mandatory pre-`:tau` `FORWARD` receipt persistence step (`0xE897`) wired ahead
    of the boundary step (`Reactor.Dsl.Step` using `ForwardReceiptStep`).
  - Extracts each step's compensator payload and wires segment compensators as pure-data
    MFAs under `known_compensators` directly into `AshPPlan.Reactor.Durable.Unwind` (`0xE891`).
  """

  use Spark.Dsl.Transformer

  alias AshPPlan.Chronon.Gate
  alias AshPPlan.POWL.Dsl
  alias AshPPlan.POWL.Dsl.Edge
  alias AshPPlan.POWL.Verifiers.{VerifySagaCompleteness, VerifySeparability}
  alias AshPPlan.Reactor.Durable.{Clock, Unwind}
  alias Spark.Dsl.Transformer

  @input_required_markers [:input_required, :INPUT_REQUIRED, "INPUT_REQUIRED"]
  @max_segments 64
  @segment_slots (for idx <- 0..(@max_segments - 1) do
                    {
                      :"seg_#{idx}",
                      :"__powl_forward_receipt_seg_#{idx}",
                      :"compensate_seg_#{idx}"
                    }
                  end)
                 |> List.to_tuple()

  @mutating_ash_structs [
    Ash.Reactor.Dsl.Action,
    Ash.Reactor.Dsl.Create,
    Ash.Reactor.Dsl.Update,
    Ash.Reactor.Dsl.Destroy,
    Ash.Reactor.Dsl.BulkCreate,
    Ash.Reactor.Dsl.BulkUpdate,
    Ash.Reactor.Dsl.BulkDestroy
  ]

  @silent_structs [
    Reactor.Dsl.Debug,
    Reactor.Dsl.Template,
    Reactor.Dsl.Collect,
    Reactor.Dsl.Flunk,
    Ash.Reactor.Dsl.Read,
    Ash.Reactor.Dsl.ReadOne,
    Ash.Reactor.Dsl.Load,
    Ash.Reactor.Dsl.Change
  ]

  defmodule ForwardReceiptStep do
    @moduledoc """
    Injected Reactor step that persists a mandatory pre-`:tau` `FORWARD` receipt (`0xE897`)
    prior to entering a `:tau` or `INPUT_REQUIRED` wait boundary.
    """

    use Reactor.Step

    alias AshPPlan.POWL.Transformers.SegmentTauReactor

    @impl true
    def run(arguments, context, opts) do
      segment = %{
        segment_name: Keyword.get(opts, :segment_name, :seg_0),
        idempotency_key: Keyword.get(opts, :idempotency_key),
        boundary_step: Keyword.get(opts, :boundary_step),
        boundary_kind: Keyword.get(opts, :boundary_kind, :tau),
        known_compensator: Keyword.get(opts, :known_compensator)
      }

      persist_opts = [
        durable: Map.get(context, :durable),
        prior_state_uri: Map.get(arguments, :prior_state_uri),
        fail_persistence?: Keyword.get(opts, :fail_persistence?, false),
        persist_mfa: Keyword.get(opts, :persist_mfa)
      ]

      SegmentTauReactor.persist_forward_receipt(segment, persist_opts)
    end

    @impl true
    def undo(_result, _arguments, _context, _opts), do: :ok
  end

  @impl Spark.Dsl.Transformer
  def before?(Reactor.Dsl.Transformer), do: true
  def before?(_), do: false

  @impl Spark.Dsl.Transformer
  def after?(AshPPlan.POWL.Transformers.GenerateModel), do: true
  def after?(VerifySeparability), do: true
  def after?(VerifySagaCompleteness), do: true
  def after?(Ash.Reactor.Dsl.ActionTransformer), do: true
  def after?(Ash.Reactor.Dsl.MiddlewareTransformer), do: true
  def after?(_), do: false

  @impl Spark.Dsl.Transformer
  def transform(dsl_state) do
    with :ok <- VerifySeparability.verify(dsl_state),
         :ok <- VerifySagaCompleteness.verify(dsl_state),
         {:ok, plan} <- plan_segments(dsl_state) do
      dsl_state =
        dsl_state
        |> maybe_inject_forward_receipt_steps(plan)
        |> Transformer.persist(:powl_tau_segments, plan)

      {:ok, dsl_state}
    end
  end

  @doc """
  Retrieves the compiled segment plan persisted under `:powl_tau_segments` for a
  Reactor module or `dsl_state` map.
  """
  @spec segment_plan(module() | map()) :: {:ok, map()} | :error
  def segment_plan(module) when is_atom(module) do
    if function_exported?(module, :spark_dsl_config, 0) do
      segment_plan(module.spark_dsl_config())
    else
      :error
    end
  end

  def segment_plan(dsl_state) when is_map(dsl_state) do
    case Transformer.get_persisted(dsl_state, :powl_tau_segments) do
      %{} = plan -> {:ok, plan}
      _ -> :error
    end
  end

  @doc """
  Computes the discrete `:tau` / `INPUT_REQUIRED` segment plan from a Spark `dsl_state` map.
  """
  @spec plan_segments(map()) :: {:ok, map()}
  def plan_segments(dsl_state) when is_map(dsl_state) do
    cfg = Dsl.extract_config(dsl_state)

    steps =
      case Dsl.reactor_steps(dsl_state) do
        [] -> Dsl.workflow_steps(dsl_state)
        reactor_steps -> reactor_steps
      end

    plan =
      segment_steps(steps,
        module: cfg.module,
        kind: cfg.kind,
        reversible?: cfg.reversible?,
        edges: cfg.edges,
        transitions: cfg.transitions,
        silent_steps: cfg.silent_steps,
        declared_known_compensators: cfg.known_compensators,
        do_branch: cfg.do_branch,
        redo_branch: cfg.redo_branch
      )

    {:ok, plan}
  end

  @doc """
  Pure segmentation over an ordered or dependency-linked list of Reactor/workflow steps.

  Splits steps at every `:tau` or `INPUT_REQUIRED` step into discrete segment plans
  (`:seg_0`, `:seg_1`, ...), marks mandatory pre-`:tau` `FORWARD` receipt persistence
  (`0xE897`), and wires segment compensator payloads into `known_compensators` (`0xE891`).
  """
  @spec segment_steps([map()], keyword()) :: map()
  def segment_steps(steps, opts \\ []) when is_list(steps) and is_list(opts) do
    cfg = normalize_opts(opts)
    ordered = topo_sort_steps(steps, cfg)
    {raw_segments, tau_steps, input_required_steps} = partition_segments(ordered, cfg)
    segmented? = tau_steps != [] or input_required_steps != []

    segments =
      Enum.map(raw_segments, fn {idx, seg_steps, boundary} ->
        build_segment(idx, seg_steps, boundary, segmented?, cfg)
      end)

    known_compensators =
      Enum.reduce(segments, %{}, fn seg, acc ->
        Map.merge(acc, seg.known_compensators)
      end)

    %{
      module: cfg.module,
      kind: cfg.kind,
      reversible?: cfg.reversible?,
      segmented?: segmented?,
      tau_steps: tau_steps,
      input_required_steps: input_required_steps,
      segment_names: Enum.map(segments, & &1.name),
      segments: segments,
      known_compensators: known_compensators
    }
  end

  @doc """
  Persists or builds a mandatory pre-`:tau` `FORWARD` receipt (`0xE897`) in
  `SHA-512-CHAIN-PHASE0` format using `AshPPlan.Reactor.Durable.Clock.now/0`.
  """
  @spec persist_forward_receipt(map() | atom(), keyword()) :: {:ok, map()} | {:error, :"0xE897"}
  def persist_forward_receipt(segment, opts \\ []) when is_list(opts) do
    cond do
      Keyword.get(opts, :fail_persistence?, false) == true ->
        {:error, :"0xE897"}

      true ->
        do_persist_forward_receipt(segment, opts)
    end
  end

  defp do_persist_forward_receipt(segment, opts) do
    seg_name =
      case segment do
        %{segment_name: name} -> name
        %{name: name} -> name
        name when is_atom(name) or is_binary(name) -> name
        _ -> nil
      end

    if is_nil(seg_name) do
      {:error, :"0xE897"}
    else
      idem =
        (is_map(segment) && Map.get(segment, :idempotency_key)) ||
          Keyword.get(opts, :idempotency_key) ||
          segment_idempotency_key(seg_name, opts[:module])

      prior =
        Keyword.get(opts, :prior_state_uri) ||
          Gate.hash_ni_sha512("genesis:" <> to_string(seg_name))

      delta_payload = %{
        segment: seg_name,
        idempotency_key: idem,
        boundary: is_map(segment) && Map.get(segment, :boundary_step)
      }

      delta_uri = Gate.hash_ni_sha512(:erlang.term_to_binary(delta_payload, [:deterministic]))
      new_uri = Gate.hash_ni_sha512(prior <> "|" <> delta_uri)
      issued_at = Keyword.get_lazy(opts, :issued_at, &Clock.now/0)

      body = %{
        receipt_kind: "FORWARD",
        segment_name: seg_name,
        idempotency_key: idem,
        prior_state_uri: prior,
        admitted_delta_uri: delta_uri,
        new_state_uri: new_uri,
        issued_at: issued_at,
        seal_mode: "SHA-512-CHAIN-PHASE0"
      }

      digest = Gate.hash_ni_sha512(:erlang.term_to_binary(body, [:deterministic]))
      receipt = Map.put(body, :envelope_digest_ni, digest)

      with :ok <- Unwind.verify_pre_tau_forward_receipt(receipt),
           :ok <- maybe_record_in_durable_store(receipt, seg_name, opts),
           :ok <- maybe_invoke_persist_mfa(receipt, Keyword.get(opts, :persist_mfa)) do
        {:ok, receipt}
      end
    end
  end

  defp maybe_record_in_durable_store(receipt, seg_name, opts) do
    case Keyword.get(opts, :durable) do
      %{store: store, store_module: mod, run_id: run_id}
      when not is_nil(store) and not is_nil(mod) ->
        key = "forward-receipt:#{seg_name}"

        case mod.record(store, run_id, key, to_string(seg_name), %{forward_receipt: receipt}, %{
               forward_receipt: receipt
             }) do
          {:ok, _} -> :ok
          _ -> {:error, :"0xE897"}
        end

      _ ->
        :ok
    end
  end

  defp maybe_invoke_persist_mfa(_receipt, nil), do: :ok

  defp maybe_invoke_persist_mfa(receipt, {m, f, a})
       when is_atom(m) and is_atom(f) and is_list(a) do
    case apply(m, f, [receipt | a]) do
      :ok -> :ok
      {:ok, _} -> :ok
      _ -> {:error, :"0xE897"}
    end
  end

  defp maybe_invoke_persist_mfa(_receipt, _other), do: {:error, :"0xE897"}

  @doc """
  Verifies pre-`:tau` `FORWARD` receipts (`0xE897`), checks segment compensator bindings
  (`0xE891`), and executes reverse-causal compensation via `AshPPlan.Reactor.Durable.Unwind.unwind_segments/3`.
  """
  @spec unwind_segments(module() | map(), atom() | String.t(), keyword()) ::
          {:ok, map()} | {:error, :"0xE897" | :"0xE891"}
  def unwind_segments(target, refusal_code \\ :"0xE891", opts \\ [])

  def unwind_segments(module, refusal_code, opts) when is_atom(module) and is_list(opts) do
    case segment_plan(module) do
      {:ok, plan} -> unwind_segments(plan, refusal_code, opts)
      :error -> {:error, :"0xE891"}
    end
  end

  def unwind_segments(dsl_or_plan, refusal_code, opts)
      when is_map(dsl_or_plan) and is_list(opts) do
    with {:ok, plan} <- resolve_plan(dsl_or_plan),
         {:ok, selected} <- select_segments_for_unwind(plan, opts),
         {:ok, wired_known} <- verify_and_merge_compensators(selected, plan, opts),
         {:ok, unwind_payloads} <- attach_forward_receipts(selected, opts) do
      unwind_opts =
        opts
        |> Keyword.drop([:committed_segments, :forward_receipts, :segment_args])
        |> Keyword.put(:known_compensators, wired_known)

      Unwind.unwind_segments(unwind_payloads, refusal_code, unwind_opts)
    end
  end

  @doc """
  Builds `AshPPlan.Reactor.Durable.Unwind.unwind_segments/3`-ready segment payloads from
  a segment plan, enforcing mandatory pre-`:tau` `FORWARD` receipts (`0xE897`) and
  compensator resolution (`0xE891`).
  """
  @spec to_unwind_segments(map(), map(), keyword()) ::
          {:ok, [map()], map()} | {:error, :"0xE897" | :"0xE891"}
  def to_unwind_segments(plan, forward_receipts \\ %{}, opts \\ [])
      when is_map(plan) and is_map(forward_receipts) and is_list(opts) do
    opts = Keyword.put_new(opts, :forward_receipts, forward_receipts)

    with {:ok, selected} <- select_segments_for_unwind(plan, opts),
         {:ok, wired_known} <- verify_and_merge_compensators(selected, plan, opts),
         {:ok, unwind_payloads} <- attach_forward_receipts(selected, opts) do
      {:ok, unwind_payloads, wired_known}
    end
  end

  @doc """
  MFA target wired into `known_compensators` for executing a segment's step compensators
  in reverse causal order during `AshPPlan.Reactor.Durable.Unwind.unwind_segments/3`.
  """
  @spec run_segment_compensator(map(), [map()]) ::
          :ok | {:counter_action, term()} | {:error, term()}
  def run_segment_compensator(args, payloads) when is_map(args) and is_list(payloads) do
    ctx = Map.get(args, :context, %{})
    override_comps = Map.get(args, :step_compensators, %{})

    payloads
    |> Enum.reverse()
    |> Enum.reduce_while(:ok, fn payload, :ok ->
      case invoke_step_payload(payload, args, ctx, override_comps) do
        :ok -> {:cont, :ok}
        {:ok, _} -> {:cont, :ok}
        {:counter_action, _} = ca -> {:halt, ca}
        other -> {:halt, {:error, other}}
      end
    end)
  end

  # --- Compile-Time Step Injection ---

  defp maybe_inject_forward_receipt_steps(dsl_state, %{segmented?: false}), do: dsl_state
  defp maybe_inject_forward_receipt_steps(dsl_state, %{kind: :loop}), do: dsl_state

  defp maybe_inject_forward_receipt_steps(dsl_state, plan) do
    if Dsl.reactor_steps(dsl_state) == [] do
      dsl_state
    else
      reactor_steps = Dsl.reactor_steps(dsl_state)
      step_by_name = Map.new(reactor_steps, &{Map.fetch!(&1, :name), &1})

      plan.segments
      |> Enum.filter(& &1.forward_receipt_required?)
      |> Enum.reduce(dsl_state, fn seg, acc_dsl ->
        fwd_name = seg.forward_receipt_step

        if Map.has_key?(step_by_name, fwd_name) do
          acc_dsl
        else
          fwd_entity = build_forward_step_entity(seg)

          acc_dsl =
            Transformer.add_entity(acc_dsl, [:reactor], fwd_entity, type: :prepend)

          acc_dsl = wire_boundary_wait_for(acc_dsl, seg.boundary_step, fwd_name)

          if plan.kind == :choice_graph do
            splice_choice_graph_edges(acc_dsl, seg.boundary_step, fwd_name)
          else
            acc_dsl
          end
        end
      end)
    end
  end

  defp build_forward_step_entity(seg) do
    wait_args =
      case seg.steps do
        [] -> []
        deps -> [%Reactor.Dsl.WaitFor{names: deps}]
      end

    %Reactor.Dsl.Step{
      __identifier__: seg.forward_receipt_step,
      name: seg.forward_receipt_step,
      async?: false,
      arguments: wait_args,
      impl:
        {ForwardReceiptStep,
         [
           segment_name: seg.name,
           idempotency_key: seg.idempotency_key,
           boundary_step: seg.boundary_step,
           boundary_kind: seg.boundary_kind,
           known_compensator: seg.known_compensator
         ]}
    }
  end

  defp wire_boundary_wait_for(dsl_state, boundary_name, fwd_name) do
    steps = Dsl.reactor_steps(dsl_state)

    case Enum.find(steps, :__missing__, &(Map.get(&1, :name) == boundary_name)) do
      :__missing__ ->
        dsl_state

      step when is_map(step) ->
        wait_ent = %Reactor.Dsl.WaitFor{names: [fwd_name]}

        updated =
          cond do
            Map.has_key?(step, :arguments) ->
              Map.update!(step, :arguments, &(&1 ++ [wait_ent]))

            Map.has_key?(step, :wait_for) ->
              Map.update!(step, :wait_for, &(&1 ++ [wait_ent]))

            true ->
              step
          end

        Transformer.replace_entity(dsl_state, [:reactor], updated, fn rec ->
          rec.__struct__ == step.__struct__ and Map.get(rec, :name) == boundary_name
        end)
    end
  end

  defp splice_choice_graph_edges(dsl_state, boundary_name, fwd_name) do
    edges =
      dsl_state
      |> Transformer.get_entities([:powl])
      |> Enum.filter(&match?(%Edge{}, &1))

    incoming = Enum.filter(edges, &(&1.to == boundary_name))

    if incoming == [] do
      dsl_state
    else
      dsl_state =
        Transformer.remove_entity(dsl_state, [:powl], fn
          %Edge{to: ^boundary_name} -> true
          _ -> false
        end)

      dsl_state =
        Enum.reduce(incoming, dsl_state, fn %Edge{} = edge, acc ->
          spliced_in = %Edge{edge | to: fwd_name, __identifier__: {:spliced, edge.from, fwd_name}}
          Transformer.add_entity(acc, [:powl], spliced_in, type: :append)
        end)

      bridge = %Edge{
        from: fwd_name,
        to: boundary_name,
        kind: :causal,
        __identifier__: {:spliced, fwd_name, boundary_name}
      }

      Transformer.add_entity(dsl_state, [:powl], bridge, type: :append)
    end
  end

  # --- Segmentation & Topology ---

  defp normalize_opts(opts) do
    explicit_silent = Keyword.get(opts, :silent_steps, MapSet.new()) |> MapSet.new()
    transitions = Keyword.get(opts, :transitions, %{})

    transition_silent =
      for {name, tr} <- transitions, Map.get(tr, :label) == :tau, into: MapSet.new(), do: name

    %{
      module: Keyword.get(opts, :module),
      kind: Keyword.get(opts, :kind, :partial_order),
      reversible?: Keyword.get(opts, :reversible?, false),
      edges: Keyword.get(opts, :edges, []),
      transitions: transitions,
      silent_steps: MapSet.union(explicit_silent, transition_silent),
      declared_known_compensators:
        Keyword.get(opts, :declared_known_compensators, MapSet.new()) |> MapSet.new(),
      do_branch: Keyword.get(opts, :do_branch),
      redo_branch: Keyword.get(opts, :redo_branch)
    }
  end

  defp topo_sort_steps(steps, cfg) do
    names = Enum.map(steps, &Map.fetch!(&1, :name))
    step_set = MapSet.new(names)
    by_name = Map.new(steps, &{Map.fetch!(&1, :name), &1})
    index_by_name = names |> Enum.with_index() |> Map.new()

    back_edge =
      if cfg.kind == :loop and is_atom(cfg.redo_branch) and is_atom(cfg.do_branch) do
        {cfg.redo_branch, cfg.do_branch}
      else
        nil
      end

    edge_pairs =
      for %Edge{from: u, to: v} <- cfg.edges,
          MapSet.member?(step_set, u),
          MapSet.member?(step_set, v),
          u != v,
          {u, v} != back_edge,
          do: {u, v}

    dep_pairs =
      for step <- steps,
          dep <- safe_step_deps(step),
          MapSet.member?(step_set, dep),
          dep != step.name,
          {dep, step.name} != back_edge,
          do: {dep, step.name}

    pairs = Enum.uniq(edge_pairs ++ dep_pairs)

    {adj, in_deg} =
      Enum.reduce(pairs, {Map.new(names, &{&1, []}), Map.new(names, &{&1, 0})}, fn {u, v},
                                                                                   {a, deg} ->
        {Map.update!(a, u, &[v | &1]), Map.update!(deg, v, &(&1 + 1))}
      end)

    ready =
      names
      |> Enum.filter(&(Map.fetch!(in_deg, &1) == 0))
      |> Enum.sort_by(&Map.fetch!(index_by_name, &1))

    ordered_names = kahn_drain(ready, adj, in_deg, index_by_name, [])

    if length(ordered_names) == length(names) do
      Enum.map(ordered_names, &Map.fetch!(by_name, &1))
    else
      steps
    end
  end

  defp kahn_drain([], _adj, _in_deg, _idx, acc), do: Enum.reverse(acc)

  defp kahn_drain([node | rest], adj, in_deg, idx, acc) do
    {next_ready, next_deg} =
      Enum.reduce(Map.get(adj, node, []), {rest, in_deg}, fn nbr, {q, deg} ->
        new_d = Map.fetch!(deg, nbr) - 1
        deg = Map.put(deg, nbr, new_d)
        q = if new_d == 0, do: [nbr | q], else: q
        {q, deg}
      end)

    sorted_ready = Enum.sort_by(next_ready, &Map.fetch!(idx, &1))
    kahn_drain(sorted_ready, adj, next_deg, idx, [node | acc])
  end

  defp safe_step_deps(step) when is_struct(step), do: Dsl.step_dependencies(step)

  defp safe_step_deps(step) when is_map(step) do
    deps = Map.get(step, :wait_for, []) ++ Map.get(step, :depends_on, [])
    Enum.filter(deps, &is_atom/1)
  end

  defp partition_segments(ordered, cfg) do
    {segs, current, idx, taus, reqs} =
      Enum.reduce(ordered, {[], [], 0, [], []}, fn step, {segs, cur, idx, taus, reqs} ->
        name = Map.fetch!(step, :name)

        case boundary_kind(step, cfg) do
          nil ->
            {segs, [step | cur], idx, taus, reqs}

          :tau ->
            seg = {idx, Enum.reverse(cur), {:tau, name}}
            {[seg | segs], [], idx + 1, [name | taus], reqs}

          :input_required ->
            seg = {idx, Enum.reverse(cur), {:input_required, name}}
            {[seg | segs], [], idx + 1, taus, [name | reqs]}
        end
      end)

    segs =
      if current != [] or segs == [] do
        [{idx, Enum.reverse(current), nil} | segs]
      else
        segs
      end

    {Enum.reverse(segs), Enum.reverse(taus), Enum.reverse(reqs)}
  end

  defp boundary_kind(step, cfg) do
    name = Map.fetch!(step, :name)

    tr_label =
      case Map.get(cfg.transitions, name) do
        nil -> nil
        tr -> Map.get(tr, :label)
      end

    markers = [
      Map.get(step, :kind),
      Map.get(step, :state),
      Map.get(step, :label),
      impl_opt(step, :kind),
      impl_opt(step, :state),
      impl_opt(step, :label),
      tr_label
    ]

    cond do
      Map.get(step, :input_required?) == true or impl_opt(step, :input_required?) == true or
          Enum.any?(markers, &(&1 in @input_required_markers)) ->
        :input_required

      MapSet.member?(cfg.silent_steps, name) or Map.get(step, :tau?) == true or
        impl_opt(step, :tau?) == true or Enum.any?(markers, &(&1 in [:tau, "tau"])) ->
        :tau

      true ->
        nil
    end
  end

  defp impl_opt(step, key) do
    case Map.get(step, :impl) do
      {_mod, opts} when is_list(opts) -> Keyword.get(opts, key)
      _ -> nil
    end
  end

  # Compile-time Spark transformer contract: Reactor.Dsl.Step names, forward receipt
  # steps, and compensator keys must be deterministic atoms (:seg_0,
  # :__powl_forward_receipt_seg_0, :compensate_seg_0, ...). `idx` is strictly a
  # non-negative integer 0..N-1 from `partition_segments/2` (never arbitrary user text),
  # bounded by the number of :tau / INPUT_REQUIRED boundaries in the step list.
  defp build_segment(idx, seg_steps, boundary, segmented?, cfg)
       when is_integer(idx) and idx >= 0 do
    if idx >= @max_segments do
      raise ArgumentError, "segment count #{idx + 1} exceeds compile-time ceiling #{@max_segments}"
    end

    {seg_name, raw_fwd_step, seg_comp_key} = elem(@segment_slots, idx)
    step_names = Enum.map(seg_steps, &Map.fetch!(&1, :name))

    {b_kind, b_step} =
      case boundary do
        {kind, step_name} -> {kind, step_name}
        nil -> {nil, nil}
      end

    forward_required? = segmented? and not is_nil(b_step)
    fwd_step = if forward_required?, do: raw_fwd_step, else: nil
    idem_key = segment_idempotency_key(seg_name, cfg.module)

    payloads =
      seg_steps
      |> Enum.map(&extract_compensator_payload(&1, cfg))
      |> Enum.reject(&is_nil/1)

    {seg_known_comp, known_comps} =
      if payloads != [] do
        comp_key = seg_comp_key
        base = %{comp_key => {__MODULE__, :run_segment_compensator, [payloads]}}

        comps =
          Enum.reduce(payloads, base, fn p, acc ->
            case p.known_compensator do
              nil -> acc
              key -> Map.put(acc, key, {__MODULE__, :run_segment_compensator, [[p]]})
            end
          end)

        {comp_key, comps}
      else
        {nil, %{}}
      end

    %{
      name: seg_name,
      segment_name: seg_name,
      index: idx,
      idempotency_key: idem_key,
      steps: step_names,
      step_details: Enum.map(seg_steps, &step_summary/1),
      boundary_step: b_step,
      boundary_kind: b_kind,
      forward_receipt_required?: forward_required?,
      forward_receipt_refusal: :"0xE897",
      forward_receipt_step: fwd_step,
      known_compensator: seg_known_comp,
      compensator_payloads: payloads,
      known_compensators: known_comps
    }
  end

  defp step_summary(step) do
    %{
      name: Map.fetch!(step, :name),
      struct: Map.get(step, :__struct__),
      impl: Map.get(step, :impl)
    }
  end

  defp extract_compensator_payload(step, cfg) do
    name = Map.fetch!(step, :name)
    mod = Map.get(step, :__struct__)
    tr = Map.get(cfg.transitions, name)

    tr_comp =
      (tr && Map.get(tr, :compensated_by)) || Map.get(step, :known_compensator) ||
        Map.get(step, :compensated_by)

    impl = Map.get(step, :impl)

    cond do
      mod in @silent_structs ->
        nil

      mod in @mutating_ash_structs ->
        %{
          step: name,
          kind: :ash_action,
          resource: Map.get(step, :resource),
          undo: Map.get(step, :undo),
          undo_action: Map.get(step, :undo_action),
          known_compensator: tr_comp || name
        }

      match?({AshPPlan.Steps.ReversibleHandler, opts} when is_list(opts), impl) ->
        {AshPPlan.Steps.ReversibleHandler, opts} = impl

        %{
          step: name,
          kind: :reversible_handler,
          impl: impl,
          inverse: Keyword.get(opts, :inverse),
          forward: Keyword.get(opts, :forward),
          known_compensator: tr_comp || name
        }

      is_function(Map.get(step, :undo)) ->
        %{
          step: name,
          kind: :inline_undo,
          undo: Map.get(step, :undo),
          known_compensator: tr_comp || name
        }

      match?({Reactor.Step.AnonFn, opts} when is_list(opts), impl) ->
        {Reactor.Step.AnonFn, opts} = impl

        if is_function(Keyword.get(opts, :undo)) do
          %{
            step: name,
            kind: :anon_undo,
            undo: Keyword.get(opts, :undo),
            known_compensator: tr_comp || name
          }
        end

      step_impl_undoable?(impl) ->
        %{
          step: name,
          kind: :step_module,
          impl: normalize_impl(impl),
          known_compensator: tr_comp || name
        }

      not is_nil(tr_comp) or Map.get(step, :side_effect?) == true ->
        %{
          step: name,
          kind: :declared_compensator,
          compensator: Map.get(step, :compensator),
          known_compensator: tr_comp
        }

      true ->
        nil
    end
  end

  defp step_impl_undoable?({step_mod, _opts}) when is_atom(step_mod) and not is_nil(step_mod),
    do: step_module_undoable?(step_mod)

  defp step_impl_undoable?(step_mod) when is_atom(step_mod) and not is_nil(step_mod),
    do: step_module_undoable?(step_mod)

  defp step_impl_undoable?(_), do: false

  defp step_module_undoable?(step_mod) do
    Code.ensure_loaded?(step_mod) and function_exported?(step_mod, :undo, 4)
  end

  defp normalize_impl({mod, opts}) when is_atom(mod) and is_list(opts), do: {mod, opts}
  defp normalize_impl(mod) when is_atom(mod), do: {mod, []}

  defp segment_idempotency_key(seg_name, module) do
    Gate.hash_ni_sha512("segment-idem:#{inspect(module)}:#{seg_name}")
  end

  # --- Unwind Wiring Helpers ---

  defp resolve_plan(%{segments: segments} = plan) when is_list(segments), do: {:ok, plan}

  defp resolve_plan(dsl_state) when is_map(dsl_state) do
    case segment_plan(dsl_state) do
      {:ok, plan} -> {:ok, plan}
      :error -> plan_segments(dsl_state)
    end
  end

  defp select_segments_for_unwind(plan, opts) do
    case Keyword.get(opts, :committed_segments) do
      nil ->
        {:ok, Enum.filter(plan.segments, & &1.forward_receipt_required?)}

      list when is_list(list) ->
        by_name = Map.new(plan.segments, &{&1.name, &1})

        Enum.reduce_while(list, {:ok, []}, fn
          name, {:ok, acc} when is_atom(name) ->
            case Map.get(by_name, name) do
              nil -> {:halt, {:error, :"0xE891"}}
              seg -> {:cont, {:ok, [seg | acc]}}
            end

          %{} = custom_seg, {:ok, acc} ->
            {:cont, {:ok, [custom_seg | acc]}}

          _, _ ->
            {:halt, {:error, :"0xE891"}}
        end)
        |> case do
          {:ok, rev} -> {:ok, Enum.reverse(rev)}
          err -> err
        end
    end
  end

  defp verify_and_merge_compensators(selected, plan, opts) do
    user_known = Keyword.get(opts, :known_compensators, %{})
    merged = Map.merge(Map.get(plan, :known_compensators, %{}), user_known)

    missing? =
      Enum.any?(selected, fn seg ->
        payloads = Map.get(seg, :compensator_payloads, [])
        comp_key = Map.get(seg, :known_compensator)
        inline_comp = Map.get(seg, :compensator)

        cond do
          not is_nil(inline_comp) ->
            false

          payloads == [] and is_nil(comp_key) ->
            false

          is_nil(comp_key) ->
            true

          not Map.has_key?(merged, comp_key) ->
            true

          true ->
            false
        end
      end)

    if missing?, do: {:error, :"0xE891"}, else: {:ok, merged}
  end

  defp attach_forward_receipts(selected, opts) do
    receipts_map = Keyword.get(opts, :forward_receipts, %{})
    seg_args = Keyword.get(opts, :segment_args, %{})
    ctx = Keyword.get(opts, :context, %{})

    Enum.reduce_while(selected, {:ok, []}, fn seg, {:ok, acc} ->
      seg_name = Map.get(seg, :segment_name) || Map.get(seg, :name)

      receipt =
        Map.get(receipts_map, seg_name) ||
          Map.get(receipts_map, to_string(seg_name)) ||
          Map.get(seg, :forward_receipt) ||
          Map.get(seg, :receipt)

      case Unwind.verify_pre_tau_forward_receipt(receipt) do
        :ok ->
          args =
            seg_args
            |> Map.get(seg_name, %{})
            |> Map.put(:context, ctx)
            |> Map.put_new(:step_compensators, Keyword.get(opts, :step_compensators, %{}))

          wired =
            seg
            |> Map.put(:forward_receipt, receipt)
            |> Map.put(:compensator_args, args)

          {:cont, {:ok, [wired | acc]}}

        {:error, :"0xE897"} ->
          {:halt, {:error, :"0xE897"}}
      end
    end)
    |> case do
      {:ok, rev} -> {:ok, Enum.reverse(rev)}
      err -> err
    end
  end

  defp invoke_step_payload(%{step: step_name} = payload, args, ctx, override_comps) do
    case Map.get(override_comps, step_name) do
      fun when is_function(fun, 1) ->
        fun.(args)

      fun when is_function(fun, 2) ->
        fun.(args, ctx)

      {m, f, a} when is_atom(m) and is_atom(f) and is_list(a) ->
        apply(m, f, [args | a])

      nil ->
        execute_builtin_payload(payload, args, ctx)
    end
  end

  defp execute_builtin_payload(
         %{kind: :step_module, impl: {mod, step_opts}, step: name},
         args,
         ctx
       ) do
    step = %Reactor.Step{name: name, impl: {mod, step_opts}, arguments: []}

    mod.undo(Map.get(args, name), args, ctx, step_opts)
    |> case do
      :ok -> :ok
      other -> {:error, {step.name, other}}
    end
  end

  defp execute_builtin_payload(
         %{kind: :reversible_handler, impl: {mod, step_opts}, step: name},
         args,
         ctx
       ) do
    mod.undo(Map.get(args, name), args, ctx, step_opts)
  end

  defp execute_builtin_payload(%{kind: :inline_undo, undo: fun, step: name}, args, ctx)
       when is_function(fun) do
    call_undo_fun(fun, Map.get(args, name), args, ctx)
  end

  defp execute_builtin_payload(%{kind: :anon_undo, undo: fun, step: name}, args, ctx)
       when is_function(fun) do
    call_undo_fun(fun, Map.get(args, name), args, ctx)
  end

  defp execute_builtin_payload(%{kind: :declared_compensator, compensator: comp}, args, ctx) do
    cond do
      is_function(comp, 1) ->
        comp.(args)

      is_function(comp, 2) ->
        comp.(args, ctx)

      match?({m, f, a} when is_atom(m) and is_atom(f) and is_list(a), comp) ->
        {m, f, a} = comp
        apply(m, f, [args | a])

      true ->
        {:error, {:missing_or_invalid_compensator, comp}}
    end
  end

  defp execute_builtin_payload(%{kind: :ash_action, step: step}, _args, _ctx) do
    {:error, {:unexecuted_ash_compensation, step}}
  end

  defp call_undo_fun(fun, val, _args, _ctx) when is_function(fun, 1), do: fun.(val)
  defp call_undo_fun(fun, val, args, _ctx) when is_function(fun, 2), do: fun.(val, args)
  defp call_undo_fun(fun, val, args, ctx) when is_function(fun, 3), do: fun.(val, args, ctx)
end
