defmodule AshPPlan.POWL.Verifiers.VerifyPowl2ActionBinding do
  @moduledoc """
  Compile-time `Spark.Dsl.Verifier` and Ring-1 runtime admission verifier enforcing
  POWL 2.0 action-binding invariants:

  1. Frontier-only external agent step admission (`0xE898`): external agent steps
     (`:a2a`, `:mcp`, `:external_agent`, or `AshPPlan.Reactor.Steps.Await`) are
     admitted only at explicit `:frontier` boundaries and never inside interior
     execution blocks (`map`, `around`, transactions, or interior-marked slots).
  2. `G_VAULT` stripping & non-disclosure (`0xE549`): outbound external agent
     bindings and triples MUST NOT carry `G_VAULT` triples, keys, or non-zero
     vault bytes (`strip_g_vault/1` strips before boundary egress; unstripped
     contamination fails closed with `0xE549`).

  100% pure Elixir (`FMAM_POPCORN=1` compatible, zero ambient clock, zero crypto).
  """

  use Spark.Dsl.Verifier

  alias AshPPlan.POWL.Dsl
  alias Spark.Error.DslError

  @external_transports [:a2a, :mcp, :external_agent, "a2a", "mcp", "external_agent"]
  @external_prefixes ["a2a.", "mcp.", "external.", "agent."]
  @interior_containers [
    Reactor.Dsl.Map,
    Reactor.Dsl.Around,
    Ash.Reactor.Dsl.Transaction
  ]
  @vault_markers ["G_VAULT", "g_vault", "urn:ap:graph:G_VAULT", "ash-pplan#G_VAULT"]

  @impl Spark.Dsl.Verifier
  @spec verify(map()) :: :ok | {:error, DslError.t()}
  def verify(dsl_state) do
    case violations(dsl_state) do
      [] -> :ok
      [single] -> {:error, single}
      [first | _] = many -> {:error, combine_errors(first, many)}
    end
  end

  @doc """
  Returns all POWL 2.0 action-binding violations on `dsl_state` as
  `%Spark.Error.DslError{}` structs.
  """
  @spec violations(map()) :: [DslError.t()]
  def violations(dsl_state) do
    cfg = Dsl.extract_config(dsl_state)
    reactor_steps = Dsl.reactor_steps(dsl_state)
    workflow_steps = Dsl.workflow_steps(dsl_state)

    []
    |> check_reactor_bindings(cfg, reactor_steps, [:reactor], false)
    |> check_workflow_bindings(cfg, workflow_steps)
    |> Enum.reverse()
  end

  @doc """
  Verify a single action-binding map or step specification against frontier-only
  admission (`0xE898`) and `G_VAULT` non-disclosure (`0xE549`).

  Options:
  - `:strip_vault` (boolean, default `false`): when `true`, strips `G_VAULT` keys
    and triples before returning `{:ok, sanitized}`; when `false` (default), any
    `G_VAULT` contamination fails closed with `{:error, :"0xE549", reason}`.
  """
  @spec verify_binding(map(), keyword()) ::
          {:ok, map()} | {:error, :"0xE898" | :"0xE549", String.t()}
  def verify_binding(binding, opts \\ []) when is_map(binding) and is_list(opts) do
    with {:ok, clean_binding} <-
           check_or_strip_vault(binding, Keyword.get(opts, :strip_vault, false)),
         :ok <- check_frontier_admission(clean_binding) do
      {:ok, clean_binding}
    end
  end

  @doc """
  Verify a list of step/binding maps in sequence (`0xE898` / `0xE549`), returning
  `{:ok, verified_steps}` or the first typed refusal.
  """
  @spec verify_steps([map()], keyword()) ::
          {:ok, [map()]} | {:error, :"0xE898" | :"0xE549", String.t()}
  def verify_steps(steps, opts \\ []) when is_list(steps) and is_list(opts) do
    Enum.reduce_while(steps, {:ok, []}, fn step, {:ok, acc} ->
      case verify_binding(step, opts) do
        {:ok, clean} -> {:cont, {:ok, [clean | acc]}}
        {:error, _code, _msg} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, rev} -> {:ok, Enum.reverse(rev)}
      err -> err
    end
  end

  @doc """
  Admit an external agent step at `boundary` (`:frontier` required) after enforcing
  `G_VAULT` non-disclosure (`0xE549`) and frontier-only placement (`0xE898`).
  """
  @spec admit_frontier_step(map(), atom(), keyword()) ::
          {:ok, map()} | {:error, :"0xE898" | :"0xE549", String.t()}
  def admit_frontier_step(step, boundary, opts \\ [])
      when is_map(step) and is_atom(boundary) and is_list(opts) do
    step
    |> Map.put(:boundary, boundary)
    |> Map.put(:frontier?, boundary == :frontier)
    |> verify_binding(opts)
  end

  @doc """
  Strip `G_VAULT` keys, triples, and vault byte counters from an outbound external
  agent binding or payload (`0xE549`). Returns `{:ok, stripped_map, %{stripped_count: n}}`.
  """
  @spec strip_g_vault(map()) :: {:ok, map(), %{stripped_count: non_neg_integer()}}
  def strip_g_vault(bundle) when is_map(bundle) do
    {stripped, count} = do_strip_map(bundle, 0)

    cleaned =
      stripped
      |> Map.put(:contains_g_vault_triples, false)
      |> Map.put(:g_vault_present?, false)
      |> Map.put(:outbound_vault_bytes, 0)
      |> Map.put(:vault_stripped?, true)

    {:ok, cleaned, %{stripped_count: count}}
  end

  # --- Private: Spark DSL Traversal ---

  defp check_reactor_bindings(acc, cfg, steps, path, in_interior?) do
    Enum.reduce(steps, acc, fn step, errs ->
      name = Map.get(step, :name)
      step_path = path ++ [name]
      step_interior? = in_interior? or step.__struct__ in @interior_containers
      info = reactor_step_info(step)

      errs =
        cond do
          vault_contaminated?(info) ->
            [
              dsl_error(
                cfg.module,
                step_path,
                "0xE549_G_VAULT_LEAK: Step `#{inspect(name)}` carries unstripped `G_VAULT` data across an action binding."
              )
              | errs
            ]

          external_agent_step?(info) and (in_interior? or not frontier_admitted?(info)) ->
            [
              dsl_error(
                cfg.module,
                step_path,
                "0xE898_FRONTIER_ACTION_BINDING: External agent step `#{inspect(name)}` is only admitted at a `:frontier` boundary."
              )
              | errs
            ]

          true ->
            errs
        end

      check_reactor_bindings(errs, cfg, nested_steps(step), step_path, step_interior?)
    end)
  end

  defp check_workflow_bindings(acc, cfg, workflow_steps) do
    Enum.reduce(workflow_steps, acc, fn wf_step, errs ->
      name = Map.fetch!(wf_step, :name)
      info = Map.from_struct(wf_step)
      path = [:workflow, name]

      cond do
        vault_contaminated?(info) ->
          [
            dsl_error(
              cfg.module,
              path,
              "0xE549_G_VAULT_LEAK: Workflow step `#{inspect(name)}` carries unstripped `G_VAULT` data."
            )
            | errs
          ]

        external_agent_step?(info) and not frontier_admitted?(info) ->
          [
            dsl_error(
              cfg.module,
              path,
              "0xE898_FRONTIER_ACTION_BINDING: External agent workflow step `#{inspect(name)}` is only admitted at a `:frontier` boundary."
            )
            | errs
          ]

        true ->
          errs
      end
    end)
  end

  defp reactor_step_info(step) do
    impl_opts =
      case Map.get(step, :impl) do
        {_mod, opts} when is_list(opts) -> Map.new(opts)
        _ -> %{}
      end

    impl_mod =
      case Map.get(step, :impl) do
        {mod, _} -> mod
        mod when is_atom(mod) -> mod
        _ -> nil
      end

    step
    |> Map.from_struct()
    |> Map.merge(impl_opts)
    |> Map.put_new(:impl_module, impl_mod)
  end

  # --- Private: Functional Checks ---

  defp check_or_strip_vault(binding, true) do
    {:ok, stripped, _meta} = strip_g_vault(binding)

    if vault_contaminated?(stripped) do
      {:error, :"0xE549", "G_VAULT contamination persisted after stripping (0xE549)"}
    else
      {:ok, stripped}
    end
  end

  defp check_or_strip_vault(binding, false) do
    if vault_contaminated?(binding) do
      {:error, :"0xE549", "unstripped G_VAULT data forbidden on POWL 2.0 action binding (0xE549)"}
    else
      {:ok, binding}
    end
  end

  defp check_frontier_admission(binding) do
    cond do
      not external_agent_step?(binding) ->
        :ok

      Map.get(binding, :inside_loop?, false) == true or
          Map.get(binding, :inside_map?, false) == true ->
        {:error, :"0xE898",
         "external agent step #{inspect(Map.get(binding, :name) || Map.get(binding, :id))} forbidden inside loop/map interior (0xE898)"}

      frontier_admitted?(binding) ->
        :ok

      true ->
        {:error, :"0xE898",
         "external agent step #{inspect(Map.get(binding, :name) || Map.get(binding, :id))} requires :frontier boundary admission (0xE898)"}
    end
  end

  defp external_agent_step?(info) when is_map(info) do
    cap = Map.get(info, :capability)
    transport = Map.get(info, :transport)
    kind = Map.get(info, :step_kind) || Map.get(info, :kind)
    impl_mod = Map.get(info, :impl_module)

    Map.get(info, :external_agent?, false) == true or
      Map.get(info, :external?, false) == true or
      Map.get(info, :agent_boundary) == :external or
      Map.get(info, :agent_role) == :external or
      kind == :external_agent or
      transport in @external_transports or
      impl_mod == AshPPlan.Reactor.Steps.Await or
      (is_binary(cap) and Enum.any?(@external_prefixes, &String.starts_with?(cap, &1)))
  end

  defp frontier_admitted?(info) when is_map(info) do
    boundary = Map.get(info, :boundary)
    placement = Map.get(info, :placement)
    admitted_at = Map.get(info, :admitted_at)
    frontier? = Map.get(info, :frontier?)
    interior? = Map.get(info, :interior?, false)

    not interior? and
      boundary != :interior and
      placement != :interior and
      frontier? != false and
      (frontier? == true or boundary == :frontier or placement == :frontier or
         admitted_at == :frontier)
  end

  @vault_flag_keys [
    :contains_g_vault_triples,
    :g_vault_present?,
    :vault_stripped?,
    :outbound_vault_bytes,
    "contains_g_vault_triples",
    "g_vault_present?",
    "vault_stripped?",
    "outbound_vault_bytes"
  ]

  defp vault_contaminated?(info) when is_map(info) do
    vault_flag_contaminated?(info) or
      Enum.any?(info, fn {k, v} ->
        key_is_vault?(k) or (k not in @vault_flag_keys and term_has_vault?(v))
      end)
  end

  defp vault_flag_contaminated?(map) when is_map(map) do
    Map.get(map, :contains_g_vault_triples, false) == true or
      Map.get(map, :g_vault_present?, false) == true or
      Map.get(map, :vault_stripped?) == false or
      (is_integer(Map.get(map, :outbound_vault_bytes)) and
         Map.get(map, :outbound_vault_bytes) > 0) or
      Map.get(map, "contains_g_vault_triples", false) == true or
      Map.get(map, "g_vault_present?", false) == true or
      Map.get(map, "vault_stripped?") == false or
      (is_integer(Map.get(map, "outbound_vault_bytes")) and
         Map.get(map, "outbound_vault_bytes") > 0)
  end

  defp key_is_vault?(k) when k in @vault_flag_keys, do: false

  defp key_is_vault?(k) do
    key_str = to_string_safe(k)
    key_down = String.downcase(key_str)

    key_down == "g_vault" or
      Enum.any?(@vault_markers, &String.contains?(key_down, String.downcase(&1)))
  end

  defp term_has_vault?({s, p, o}), do: Enum.any?([s, p, o], &term_has_vault?/1)
  defp term_has_vault?({s, p, o, g}), do: Enum.any?([s, p, o, g], &term_has_vault?/1)

  defp term_has_vault?(atom) when is_atom(atom),
    do: atom not in [nil, true, false] and term_has_vault?(Atom.to_string(atom))

  defp term_has_vault?(bin) when is_binary(bin) do
    bin_down = String.downcase(bin)
    Enum.any?(@vault_markers, &String.contains?(bin_down, String.downcase(&1)))
  end

  defp term_has_vault?(%{__struct__: _} = struct), do: term_has_vault?(Map.from_struct(struct))

  defp term_has_vault?(map) when is_map(map) do
    vault_flag_contaminated?(map) or
      Enum.any?(map, fn {k, v} ->
        key_is_vault?(k) or term_has_vault?(v)
      end)
  end

  defp term_has_vault?(list) when is_list(list), do: Enum.any?(list, &term_has_vault?/1)
  defp term_has_vault?(_), do: false

  defp do_strip_map(map, count) do
    Enum.reduce(map, {%{}, count}, fn {k, v}, {acc, c} ->
      cond do
        key_is_vault?(k) ->
          {acc, c + 1}

        is_list(v) ->
          {kept, removed} = Enum.split_with(v, &(not term_has_vault?(&1)))
          {Map.put(acc, k, kept), c + length(removed)}

        is_map(v) and not is_struct(v) ->
          {sub, sub_c} = do_strip_map(v, c)
          {Map.put(acc, k, sub), sub_c}

        term_has_vault?(v) ->
          {acc, c + 1}

        true ->
          {Map.put(acc, k, v), c}
      end
    end)
  end

  defp to_string_safe(k) when is_atom(k), do: Atom.to_string(k)
  defp to_string_safe(k) when is_binary(k), do: k
  defp to_string_safe(k), do: inspect(k)

  defp nested_steps(%{__struct__: Reactor.Dsl.Switch} = switch) do
    match_steps =
      switch
      |> Map.get(:matches, [])
      |> Enum.flat_map(&Map.get(&1, :steps, []))

    default_steps =
      case Map.get(switch, :default) do
        nil -> []
        default -> Map.get(default, :steps, [])
      end

    match_steps ++ default_steps
  end

  defp nested_steps(step) when is_struct(step) do
    case Map.get(step, :steps) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp dsl_error(module, path, message) do
    DslError.exception(module: module, path: path, message: message)
  end

  defp combine_errors(%DslError{} = first, errors) do
    joined =
      errors
      |> Enum.with_index(1)
      |> Enum.map_join("\n", fn {%DslError{message: msg}, idx} -> "#{idx}. #{msg}" end)

    DslError.exception(
      module: first.module,
      path: first.path,
      message:
        "0xE898_FRONTIER_ACTION_BINDING: POWL 2.0 action binding verification failed (#{length(errors)} violation(s)):\n#{joined}"
    )
  end
end

defmodule AshPPlan.POWL.Verifiers.VerifySagaCompleteness do
  @moduledoc """
  Compile-time `Spark.Dsl.Verifier` enforcing reversible Saga invariants across
  `Reactor` v1.0.8 steps, `Ash.Reactor` resource mutations, composed SESE
  sub-reactors, loops, and `AshPPlan` `compensated_by` workflow tasks.
  """

  use Spark.Dsl.Verifier

  alias AshPPlan.POWL.Dsl
  alias AshPPlan.POWL.Dsl.Transition
  alias Spark.Error.DslError

  @silent_reactor_structs [
    Reactor.Dsl.Debug,
    Reactor.Dsl.Template,
    Reactor.Dsl.Collect,
    Reactor.Dsl.Flunk
  ]

  @silent_ash_structs [
    Ash.Reactor.Dsl.Read,
    Ash.Reactor.Dsl.ReadOne,
    Ash.Reactor.Dsl.Load,
    Ash.Reactor.Dsl.Change
  ]

  @mutating_ash_structs [
    Ash.Reactor.Dsl.Action,
    Ash.Reactor.Dsl.Create,
    Ash.Reactor.Dsl.Update,
    Ash.Reactor.Dsl.Destroy,
    Ash.Reactor.Dsl.BulkCreate,
    Ash.Reactor.Dsl.BulkUpdate,
    Ash.Reactor.Dsl.BulkDestroy
  ]

  @container_structs [
    Reactor.Dsl.Switch,
    Reactor.Dsl.Group,
    Reactor.Dsl.Around,
    Ash.Reactor.Dsl.Transaction
  ]

  @mutating_workflow_kinds [:actuate, :domain_action, :command]

  @impl Spark.Dsl.Verifier
  @spec verify(map()) :: :ok | {:error, DslError.t()}
  def verify(dsl_state) do
    case violations(dsl_state) do
      [] -> :ok
      [single] -> {:error, single}
      [first | _] = many -> {:error, combine_errors(first, many)}
    end
  end

  @doc """
  Returns all Saga completeness and security quarantine violations as
  `%Spark.Error.DslError{}` structs.
  """
  @spec violations(map()) :: [DslError.t()]
  def violations(dsl_state) do
    cfg = Dsl.extract_config(dsl_state)
    reactor_steps = Dsl.reactor_steps(dsl_state)
    workflow_steps = Dsl.workflow_steps(dsl_state)
    workflow_names = MapSet.new(Enum.map(workflow_steps, &Map.fetch!(&1, :name)))

    errs =
      []
      |> check_authorize_quarantine(cfg, reactor_steps, [:reactor])
      |> check_compensation_references(cfg, workflow_steps, workflow_names)

    errs =
      if cfg.reversible? do
        errs
        |> check_reactor_saga_steps(cfg, reactor_steps, [:reactor])
        |> check_workflow_saga_steps(cfg, workflow_steps, workflow_names)
      else
        errs
      end

    Enum.reverse(errs)
  end

  # --- Always-On Quarantine & Reference Integrity ---

  defp check_authorize_quarantine(acc, cfg, steps, path) do
    Enum.reduce(steps, acc, fn step, errs ->
      name = Map.get(step, :name)
      step_path = path ++ [name]

      errs =
        if Map.get(step, :authorize?) == false do
          [
            dsl_error(
              cfg.module,
              step_path ++ [:authorize?],
              "Step `#{inspect(name)}` sets `authorize?: false`, which is forbidden by AshPPlan/FMAM authorization quarantine."
            )
            | errs
          ]
        else
          errs
        end

      check_authorize_quarantine(errs, cfg, nested_steps(step), step_path)
    end)
  end

  defp check_compensation_references(acc, cfg, workflow_steps, workflow_names) do
    known = Map.get(cfg, :known_compensators, MapSet.new())

    acc =
      Enum.reduce(cfg.transitions, acc, fn {name, %Transition{compensated_by: comp}}, errs ->
        cond do
          comp == name ->
            [
              dsl_error(
                cfg.module,
                [:powl, :transition, name, :compensated_by],
                "0xE834_MISSING_SAGA_COMPENSATOR: Transition `#{inspect(name)}` cannot declare itself as `compensated_by`."
              )
              | errs
            ]

          not is_nil(comp) and MapSet.size(known) > 0 and not MapSet.member?(known, comp) and
              not MapSet.member?(workflow_names, comp) ->
            [
              dsl_error(
                cfg.module,
                [:powl, :transition, name, :compensated_by],
                "0xE834_MISSING_SAGA_COMPENSATOR: Transition `#{inspect(name)}` declares `compensated_by` `#{inspect(comp)}` that is neither a declared step nor a member of `known_compensators`."
              )
              | errs
            ]

          true ->
            errs
        end
      end)

    Enum.reduce(workflow_steps, acc, fn wf_step, errs ->
      name = Map.fetch!(wf_step, :name)
      comp = Map.get(wf_step, :compensated_by)

      cond do
        is_nil(comp) ->
          errs

        comp == name ->
          [
            dsl_error(
              cfg.module,
              [:workflow, name, :compensated_by],
              "0xE834_MISSING_SAGA_COMPENSATOR: Workflow step `#{inspect(name)}` cannot declare itself as `compensated_by`."
            )
            | errs
          ]

        is_atom(comp) and MapSet.size(workflow_names) > 0 and
          not MapSet.member?(workflow_names, comp) and not MapSet.member?(known, comp) ->
          [
            dsl_error(
              cfg.module,
              [:workflow, name, :compensated_by],
              "0xE834_MISSING_SAGA_COMPENSATOR: Workflow step `#{inspect(name)}` declares unknown `compensated_by` step `#{inspect(comp)}`."
            )
            | errs
          ]

        is_binary(comp) and String.trim(comp) == "" ->
          [
            dsl_error(
              cfg.module,
              [:workflow, name, :compensated_by],
              "0xE834_MISSING_SAGA_COMPENSATOR: Workflow step `#{inspect(name)}` declares an empty `compensated_by` IRI."
            )
            | errs
          ]

        MapSet.size(known) > 0 and not MapSet.member?(workflow_names, comp) and
            not MapSet.member?(known, comp) ->
          [
            dsl_error(
              cfg.module,
              [:workflow, name, :compensated_by],
              "0xE834_MISSING_SAGA_COMPENSATOR: Workflow step `#{inspect(name)}` declares `compensated_by` `#{inspect(comp)}` that is neither a declared step nor a member of `known_compensators`."
            )
            | errs
          ]

        true ->
          errs
      end
    end)
  end

  # --- Reversible Reactor Saga Verification (`reversible?: true`) ---

  defp check_reactor_saga_steps(acc, cfg, steps, path, in_tx? \\ false) do
    Enum.reduce(steps, acc, fn step, errs ->
      name = Map.get(step, :name)
      step_path = path ++ [name]
      transition = Map.get(cfg.transitions, name)

      errs = verify_single_reactor_step(errs, cfg, step, transition, step_path, in_tx?)
      child_in_tx? = in_tx? or step.__struct__ == Ash.Reactor.Dsl.Transaction
      check_reactor_saga_steps(errs, cfg, nested_steps(step), step_path, child_in_tx?)
    end)
  end

  defp verify_single_reactor_step(errs, cfg, step, transition, path, in_tx?) do
    name = Map.fetch!(step, :name)
    mod = step.__struct__
    declared_silent? = silent_annotation?(name, transition, cfg)

    cond do
      mod in @mutating_ash_structs and declared_silent? ->
        [
          dsl_error(
            cfg.module,
            path,
            "0xE835_TAU_STATE_LEAK: Mutating Ash.Reactor step `#{inspect(name)}` (`#{inspect(mod)}`) cannot be marked as a silent `:tau` step to bypass Saga rollback."
          )
          | errs
        ]

      mod in @silent_reactor_structs or mod in @silent_ash_structs ->
        errs

      mod == Reactor.Dsl.Map ->
        verify_map_container(errs, cfg, step, declared_silent?, path)

      declared_silent? and mod in @container_structs and
          Enum.any?(nested_steps(step), &mutating_tree?/1) ->
        [
          dsl_error(
            cfg.module,
            path,
            "0xE835_TAU_STATE_LEAK: Container step `#{inspect(name)}` (`#{inspect(mod)}`) cannot be marked as a silent `:tau` step because it contains a mutating Ash.Reactor step."
          )
          | errs
        ]

      mod in [
        Reactor.Dsl.Switch,
        Reactor.Dsl.Group,
        Reactor.Dsl.Around,
        Ash.Reactor.Dsl.Transaction
      ] ->
        errs

      mod in @mutating_ash_structs ->
        verify_ash_mutating_step(errs, cfg, step, path, in_tx?)

      mod == Reactor.Dsl.Compose ->
        verify_compose_reversibility(errs, cfg, step, path)

      mod == Reactor.Dsl.Recurse ->
        verify_recurse_reversibility(errs, cfg, step, path)

      declared_silent? ->
        errs

      true ->
        verify_reactor_step_impl(errs, cfg, step, path)
    end
  end

  defp verify_map_container(errs, cfg, step, declared_silent?, path) do
    name = Map.fetch!(step, :name)
    nested = nested_steps(step)

    cond do
      declared_silent? and Enum.any?(nested, &mutating_tree?/1) ->
        [
          dsl_error(
            cfg.module,
            path,
            "0xE835_TAU_STATE_LEAK: Container step `#{inspect(name)}` (`Reactor.Dsl.Map`) cannot be marked as a silent `:tau` step because it contains a mutating Ash.Reactor step."
          )
          | errs
        ]

      Enum.any?(nested, &mutating_tree?/1) ->
        [
          dsl_error(
            cfg.module,
            path,
            "Reactor `map` step `#{inspect(name)}` contains mutating steps whose `undo` is not run by `Reactor.Step.Map`; a `reversible?: true` Saga cannot nest mutating steps in `map`."
          )
          | errs
        ]

      true ->
        errs
    end
  end

  defp mutating_tree?(step) when is_struct(step) do
    step.__struct__ in @mutating_ash_structs or Enum.any?(nested_steps(step), &mutating_tree?/1)
  end

  defp mutating_tree?(_other), do: false

  defp verify_ash_mutating_step(errs, cfg, step, path, in_tx?) do
    name = Map.fetch!(step, :name)
    undo_mode = Map.get(step, :undo)
    undo_action = Map.get(step, :undo_action)

    errs =
      cond do
        undo_mode == :always ->
          errs

        undo_mode == :outside_transaction and not in_tx? ->
          errs

        undo_mode == :outside_transaction ->
          [
            dsl_error(
              cfg.module,
              path ++ [:undo],
              "Ash.Reactor step `#{inspect(name)}` uses `undo :outside_transaction` but sits inside a transaction, where it is never undone; use `undo :always`."
            )
            | errs
          ]

        true ->
          [
            dsl_error(
              cfg.module,
              path ++ [:undo],
              "Reversible POWL Saga requires `undo :always` (or `:outside_transaction` outside a transaction) on Ash.Reactor step `#{inspect(name)}` (got `#{inspect(undo_mode)}`)."
            )
            | errs
          ]
      end

    if is_atom(undo_action) and not is_nil(undo_action) do
      verify_undo_action_exists(errs, cfg, step, name, undo_action, path)
    else
      [
        dsl_error(
          cfg.module,
          path ++ [:undo_action],
          "Reversible POWL Saga requires a valid `undo_action` on Ash.Reactor step `#{inspect(name)}`."
        )
        | errs
      ]
    end
  end

  defp verify_undo_action_exists(errs, cfg, step, name, undo_action, path) do
    resource = Map.get(step, :resource)

    with {:valid_module, true} <- {:valid_module, is_atom(resource) and not is_nil(resource)},
         {:module, ^resource} <- Code.ensure_compiled(resource),
         {:ash_resource, true} <-
           {:ash_resource, function_exported?(resource, :spark_dsl_config, 0)} do
      case Ash.Resource.Info.action(resource, undo_action) do
        nil ->
          [
            dsl_error(
              cfg.module,
              path ++ [:undo_action],
              "`undo_action` `#{inspect(undo_action)}` on step `#{inspect(name)}` is not an action of `#{inspect(resource)}`."
            )
            | errs
          ]

        action ->
          check_undo_action_type(errs, cfg, step, name, action, path)
      end
    else
      {:valid_module, false} ->
        undo_resource_error(errs, cfg, resource, name, path, "expected a module atom")

      {:error, reason} ->
        undo_resource_error(
          errs,
          cfg,
          resource,
          name,
          path,
          "`Code.ensure_compiled/1` returned `#{inspect(reason)}`"
        )

      {:ash_resource, false} ->
        undo_resource_error(
          errs,
          cfg,
          resource,
          name,
          path,
          "module does not export `spark_dsl_config/0`"
        )
    end
  end

  defp undo_resource_error(errs, cfg, resource, name, path, detail) do
    [
      dsl_error(
        cfg.module,
        path ++ [:resource],
        "Cannot resolve resource `#{inspect(resource)}` of step `#{inspect(name)}` to a compiled Ash resource to verify `undo_action` (#{detail})."
      )
      | errs
    ]
  end

  defp check_undo_action_type(errs, cfg, step, name, action, path) do
    type = Map.get(action, :type)
    allowed = allowed_undo_types(step.__struct__)

    if type in allowed do
      errs
    else
      [
        dsl_error(
          cfg.module,
          path ++ [:undo_action],
          "`undo_action` `#{inspect(action.name)}` (type `#{inspect(type)}`) on step `#{inspect(name)}` has an incompatible action type; expected one of #{inspect(allowed)}."
        )
        | errs
      ]
    end
  end

  defp allowed_undo_types(Ash.Reactor.Dsl.Create), do: [:destroy, :update]
  defp allowed_undo_types(Ash.Reactor.Dsl.BulkCreate), do: [:destroy, :update]
  defp allowed_undo_types(Ash.Reactor.Dsl.Update), do: [:update]
  defp allowed_undo_types(Ash.Reactor.Dsl.BulkUpdate), do: [:update]
  defp allowed_undo_types(_other), do: [:create, :update, :destroy, :action]

  defp callable_undo?(fun) when is_function(fun), do: true
  defp callable_undo?(_), do: false

  defp bad_inline_undo(errs, cfg, name, path, value) do
    [
      dsl_error(
        cfg.module,
        path ++ [:undo],
        "Step `#{inspect(name)}` has non-callable `undo` `#{inspect(value)}`; expected a function or capture (`{module, function, args}` is not accepted by Reactor)."
      )
      | errs
    ]
  end

  defp verify_reactor_step_impl(errs, cfg, step, path) do
    name = Map.fetch!(step, :name)
    impl = Map.get(step, :impl)
    inline_undo = Map.get(step, :undo)
    inline_comp = Map.get(step, :compensate)

    case impl do
      nil ->
        if not is_nil(inline_undo) do
          if callable_undo?(inline_undo),
            do: errs,
            else: bad_inline_undo(errs, cfg, name, path, inline_undo)
        else
          hint =
            if not is_nil(inline_comp),
              do:
                " (`compensate` only retries/handles local failure; `undo` is required for downstream Saga rollback).",
              else: "."

          [
            dsl_error(
              cfg.module,
              path ++ [:undo],
              "0xE834_MISSING_SAGA_COMPENSATOR: Reversible POWL Saga step `#{inspect(name)}` is missing an `undo` handler#{hint}"
            )
            | errs
          ]
        end

      {Reactor.Step.AnonFn, opts} when is_list(opts) ->
        opts_undo = Keyword.get(opts, :undo)

        if not is_nil(opts_undo) or not is_nil(inline_undo) do
          cond do
            not is_nil(opts_undo) and not callable_undo?(opts_undo) ->
              bad_inline_undo(errs, cfg, name, path, opts_undo)

            not is_nil(inline_undo) and not callable_undo?(inline_undo) ->
              bad_inline_undo(errs, cfg, name, path, inline_undo)

            true ->
              errs
          end
        else
          hint =
            if not is_nil(Keyword.get(opts, :compensate)),
              do:
                " (`compensate` alone does not roll back succeeded transitions on downstream failure).",
              else: "."

          [
            dsl_error(
              cfg.module,
              path ++ [:undo],
              "0xE834_MISSING_SAGA_COMPENSATOR: Reversible POWL Saga anonymous step `#{inspect(name)}` must provide an `undo` function#{hint}"
            )
            | errs
          ]
        end

      {AshPPlan.Steps.ReversibleHandler, opts} when is_list(opts) ->
        inverse = Keyword.get(opts, :inverse)
        forward = Keyword.get(opts, :forward)

        cond do
          is_nil(inverse) or inverse == false ->
            [
              dsl_error(
                cfg.module,
                path ++ [:impl],
                "`AshPPlan.Steps.ReversibleHandler` on step `#{inspect(name)}` is missing a non-nil `:inverse` undo handler (got `#{inspect(inverse)}`)."
              )
              | errs
            ]

          not handler_ok?(inverse, :inverse) ->
            [
              dsl_error(
                cfg.module,
                path ++ [:impl],
                "`AshPPlan.Steps.ReversibleHandler` on step `#{inspect(name)}` has `:inverse` `#{inspect(inverse)}` that does not export `undo/4` and is not a Reactor step module."
              )
              | errs
            ]

          not handler_ok?(forward, :forward) ->
            [
              dsl_error(
                cfg.module,
                path ++ [:impl],
                "`AshPPlan.Steps.ReversibleHandler` on step `#{inspect(name)}` has missing or invalid `:forward` handler `#{inspect(forward)}`."
              )
              | errs
            ]

          true ->
            errs
        end

      {step_mod, opts} when is_atom(step_mod) and is_list(opts) ->
        verify_step_module_undo(errs, cfg, name, step_mod, opts, path)

      step_mod when is_atom(step_mod) ->
        verify_step_module_undo(errs, cfg, name, step_mod, [], path)

      other ->
        [
          dsl_error(
            cfg.module,
            path ++ [:impl],
            "Step `#{inspect(name)}` has unsupported irreversible implementation `#{inspect(other)}`."
          )
          | errs
        ]
    end
  end

  defp handler_ok?({mod, opts}, kind) when is_atom(mod) and not is_nil(mod) and is_list(opts),
    do: handler_module_ok?(mod, kind)

  defp handler_ok?({mod, fun}, _kind) when is_atom(mod) and not is_nil(mod) and is_atom(fun) do
    match?({:module, _}, Code.ensure_compiled(mod)) and function_exported?(mod, fun, 2)
  end

  defp handler_ok?(mod, kind) when is_atom(mod) and not is_nil(mod) and mod != false,
    do: handler_module_ok?(mod, kind)

  defp handler_ok?(_other, _kind), do: false

  defp handler_module_ok?(mod, kind) do
    case Code.ensure_compiled(mod) do
      {:module, ^mod} ->
        step_module? = function_exported?(mod, :run, 3)

        if kind == :inverse,
          do: function_exported?(mod, :undo, 4) or step_module?,
          else: step_module?

      _ ->
        false
    end
  end

  defp verify_step_module_undo(errs, cfg, _name, step_mod, _opts, _path)
       when step_mod == cfg.module do
    errs
  end

  defp verify_step_module_undo(errs, cfg, name, step_mod, opts, path) do
    case Code.ensure_compiled(step_mod) do
      {:module, ^step_mod} ->
        case probe_reversible(step_mod, name, opts) do
          {:ok, true} ->
            errs

          {:crash, kind, reason} ->
            [
              dsl_error(
                cfg.module,
                path ++ [:impl],
                "Step `#{inspect(name)}` module `#{inspect(step_mod)}` crashed during `can?(step, :undo)` probe (`#{kind}`: `#{inspect(reason)}`)."
              )
              | errs
            ]

          {:ok, false} ->
            [
              dsl_error(
                cfg.module,
                path ++ [:impl],
                "0xE834_MISSING_SAGA_COMPENSATOR: Step `#{inspect(name)}` module `#{inspect(step_mod)}` does not implement `Reactor.Step` `undo/4` (`can?(step, :undo)` is `false`)."
              )
              | errs
            ]
        end

      {:error, reason} ->
        [
          dsl_error(
            cfg.module,
            path ++ [:impl],
            "Step `#{inspect(name)}` module `#{inspect(step_mod)}` could not be compiled (`#{inspect(reason)}`)."
          )
          | errs
        ]
    end
  end

  defp probe_reversible(step_mod, name, opts) do
    if function_exported?(step_mod, :can?, 2) do
      probe = struct(Reactor.Step, name: name, impl: {step_mod, opts})
      {:ok, step_mod.can?(probe, :undo) == true}
    else
      {:ok, function_exported?(step_mod, :undo, 4)}
    end
  rescue
    e -> {:crash, :error, e}
  catch
    kind, reason -> {:crash, kind, reason}
  end

  defp verify_compose_reversibility(errs, cfg, compose, path) do
    name = Map.fetch!(compose, :name)

    errs =
      if Map.get(compose, :support_undo?) == false do
        [
          dsl_error(
            cfg.module,
            path ++ [:support_undo?],
            "Composed SESE subnet `#{inspect(name)}` cannot set `support_undo?: false` inside a `reversible?: true` POWL Saga."
          )
          | errs
        ]
      else
        errs
      end

    verify_child_reactor_saga(errs, cfg, Map.get(compose, :reactor), path ++ [:reactor], name)
  end

  defp verify_recurse_reversibility(errs, cfg, recurse, path) do
    name = Map.fetch!(recurse, :name)
    verify_child_reactor_saga(errs, cfg, Map.get(recurse, :reactor), path ++ [:reactor], name)
  end

  defp verify_child_reactor_saga(errs, cfg, child_mod, path, step_name)
       when is_atom(child_mod) and not is_nil(child_mod) and child_mod != cfg.module do
    case Code.ensure_compiled(child_mod) do
      {:module, ^child_mod} ->
        if function_exported?(child_mod, :spark_dsl_config, 0) do
          child_dsl = child_mod.spark_dsl_config()
          powl? = has_powl_extension?(child_mod)
          child_cfg = child_config(cfg, child_dsl, child_mod, powl?)

          cond do
            powl? and not child_cfg.reversible? ->
              [
                dsl_error(
                  cfg.module,
                  path,
                  "Step `#{inspect(step_name)}` embeds `#{inspect(child_mod)}`, whose `powl.reversible?` is `false`."
                )
                | errs
              ]

            true ->
              case force_reversible_check(child_dsl, child_cfg, child_mod) do
                [] ->
                  errs

                child_errs ->
                  [
                    dsl_error(
                      cfg.module,
                      path,
                      "Step `#{inspect(step_name)}` embeds irreversible Reactor `#{inspect(child_mod)}` (#{length(child_errs)} violation(s))."
                    )
                    | errs
                  ]
              end
          end
        else
          unresolvable_child(errs, cfg, path, step_name, child_mod, :not_a_reactor)
        end

      {:error, reason} ->
        unresolvable_child(errs, cfg, path, step_name, child_mod, reason)
    end
  end

  defp verify_child_reactor_saga(errs, cfg, child_mod, _path, _step_name)
       when child_mod == cfg.module,
       do: errs

  defp verify_child_reactor_saga(errs, cfg, %Reactor{steps: steps} = child, path, step_name)
       when is_list(steps) do
    forced_cfg = %{
      cfg
      | reversible?: true,
        transitions: %{},
        silent_steps: Map.get(cfg, :silent_steps, MapSet.new()),
        known_compensators: Map.get(cfg, :known_compensators, MapSet.new())
    }

    case check_reactor_saga_steps([], forced_cfg, steps, [:reactor]) do
      [] ->
        errs

      child_errs ->
        [
          dsl_error(
            cfg.module,
            path,
            "Step `#{inspect(step_name)}` embeds irreversible `%Reactor{}` struct `#{inspect(child.id)}` (#{length(child_errs)} violation(s))."
          )
          | errs
        ]
    end
  end

  defp verify_child_reactor_saga(errs, cfg, %Reactor{} = child, path, step_name),
    do: unresolvable_child(errs, cfg, path, step_name, child.id, :unsupported_reactor_struct)

  defp verify_child_reactor_saga(errs, cfg, other, path, step_name),
    do: unresolvable_child(errs, cfg, path, step_name, other, :not_a_module)

  defp child_config(cfg, child_dsl, _child_mod, true) do
    child = Dsl.extract_config(child_dsl)

    %{
      child
      | silent_steps: MapSet.union(Map.get(cfg, :silent_steps, MapSet.new()), child.silent_steps),
        known_compensators:
          MapSet.union(
            Map.get(cfg, :known_compensators, MapSet.new()),
            child.known_compensators
          )
    }
  end

  defp child_config(cfg, _child_dsl, child_mod, false),
    do: %{
      cfg
      | module: child_mod,
        reversible?: true,
        transitions: %{},
        silent_steps: Map.get(cfg, :silent_steps, MapSet.new()),
        known_compensators: Map.get(cfg, :known_compensators, MapSet.new())
    }

  defp unresolvable_child(errs, cfg, path, step_name, child, reason) do
    [
      dsl_error(
        cfg.module,
        path,
        "Step `#{inspect(step_name)}` references child reactor `#{inspect(child)}` that cannot be resolved to a compiled Reactor module (`#{inspect(reason)}`)."
      )
      | errs
    ]
  end

  defp force_reversible_check(child_dsl, child_cfg, child_mod) do
    forced_cfg = %{child_cfg | module: child_mod, reversible?: true}
    child_steps = Dsl.reactor_steps(child_dsl)
    check_reactor_saga_steps([], forced_cfg, child_steps, [:reactor])
  end

  # --- P-Plan `[:workflow]` Saga Verification ---

  defp check_workflow_saga_steps(acc, cfg, workflow_steps, workflow_names) do
    comps = Map.new(workflow_steps, fn s -> {Map.fetch!(s, :name), effective_comp(s, cfg)} end)

    acc =
      if Enum.any?(workflow_steps, &(Map.get(&1, :kind) in [:compensable, :pivot, :retriable])) do
        saga_steps =
          Enum.map(workflow_steps, fn s ->
            %{
              name: Map.fetch!(s, :name),
              kind: Map.get(s, :kind),
              known_compensator: effective_comp(s, cfg),
              ctd_route: Map.get(s, :ctd_route),
              side_effect?: Map.get(s, :side_effect?)
            }
          end)

        known_list = cfg |> Map.get(:known_compensators, MapSet.new()) |> MapSet.to_list()

        case verify_pivot_and_saga_chain(saga_steps, known_compensators: known_list) do
          :ok ->
            acc

          {:error, _code, msg} ->
            [dsl_error(cfg.module, [:workflow], msg) | acc]
        end
      else
        acc
      end

    Enum.reduce(workflow_steps, acc, fn wf_step, errs ->
      name = Map.fetch!(wf_step, :name)
      transition = Map.get(cfg.transitions, name)
      comp = Map.fetch!(comps, name)
      mutating_wf? = mutating_workflow_step?(wf_step, transition)
      path = [:workflow, name, :compensated_by]

      cond do
        mutating_wf? and is_nil(comp) ->
          [
            dsl_error(
              cfg.module,
              path,
              "0xE834_MISSING_SAGA_COMPENSATOR: Reversible POWL workflow step `#{inspect(name)}` must declare `compensated_by`."
            )
            | errs
          ]

        is_nil(comp) ->
          errs

        is_atom(comp) and not MapSet.member?(workflow_names, comp) and
            not MapSet.member?(Map.get(cfg, :known_compensators, MapSet.new()), comp) ->
          [
            dsl_error(
              cfg.module,
              path,
              "0xE834_MISSING_SAGA_COMPENSATOR: Workflow step `#{inspect(name)}` has compensator `#{inspect(comp)}` (from `compensated_by`) that is not a workflow step."
            )
            | errs
          ]

        compensation_cycle?(name, comps) ->
          [
            dsl_error(
              cfg.module,
              path,
              "Workflow step `#{inspect(name)}` is part of a `compensated_by` cycle; compensation would never terminate."
            )
            | errs
          ]

        is_atom(comp) and silent_annotation?(comp, Map.get(cfg.transitions, comp), cfg) ->
          [
            dsl_error(
              cfg.module,
              path,
              "0xE835_TAU_STATE_LEAK: Workflow step `#{inspect(name)}` is compensated by `#{inspect(comp)}`, which is a silent `:tau` step and cannot compensate."
            )
            | errs
          ]

        true ->
          errs
      end
    end)
  end

  defp effective_comp(wf_step, cfg) do
    case Map.get(wf_step, :compensated_by) do
      nil ->
        case Map.get(cfg.transitions, Map.fetch!(wf_step, :name)) do
          nil -> nil
          transition -> transition.compensated_by
        end

      comp ->
        comp
    end
  end

  defp compensation_cycle?(start, comps),
    do: follow_compensation(Map.get(comps, start), start, comps, [start])

  defp follow_compensation(nil, _start, _comps, _seen), do: false
  defp follow_compensation(next, start, _comps, _seen) when next == start, do: true

  defp follow_compensation(next, start, comps, seen) do
    if next in seen do
      false
    else
      follow_compensation(Map.get(comps, next), start, comps, [next | seen])
    end
  end

  defp mutating_workflow_step?(wf_step, transition) do
    kind = Map.get(wf_step, :kind) || entity_kind_from_struct(wf_step.__struct__)

    cond do
      not is_nil(transition) and transition.side_effect? == false -> false
      not is_nil(transition) and transition.side_effect? == true -> true
      Map.get(wf_step, :side_effect?) == false -> false
      Map.get(wf_step, :side_effect?) == true -> true
      kind in @mutating_workflow_kinds -> true
      true -> false
    end
  end

  defp entity_kind_from_struct(mod) do
    case Module.split(mod) |> List.last() do
      "Actuate" -> :actuate
      "DomainAction" -> :domain_action
      "Command" -> :command
      _ -> nil
    end
  end

  defp silent_annotation?(name, transition, cfg) do
    cond do
      not is_nil(transition) and transition.side_effect? == true ->
        false

      not is_nil(transition) and (transition.label == :tau or transition.side_effect? == false) ->
        true

      MapSet.member?(cfg.silent_steps, name) ->
        true

      true ->
        false
    end
  end

  defp nested_steps(%{__struct__: Reactor.Dsl.Switch} = switch) do
    match_steps =
      switch
      |> Map.get(:matches, [])
      |> Enum.flat_map(&Map.get(&1, :steps, []))

    default_steps =
      case Map.get(switch, :default) do
        nil -> []
        default -> Map.get(default, :steps, [])
      end

    match_steps ++ default_steps
  end

  defp nested_steps(step) when is_struct(step) do
    case Map.get(step, :steps) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp has_powl_extension?(mod) do
    AshPPlan.POWL.Extension in Spark.extensions(mod)
  rescue
    _ -> false
  end

  defp dsl_error(module, path, message) do
    DslError.exception(module: module, path: path, message: message)
  end

  defp combine_errors(%DslError{} = first, errors) do
    joined =
      errors
      |> Enum.with_index(1)
      |> Enum.map_join("\n", fn {%DslError{message: msg}, idx} -> "#{idx}. #{msg}" end)

    DslError.exception(
      module: first.module,
      path: first.path,
      message:
        "POWL 2.0 Saga completeness verification failed (#{length(errors)} violation(s)):\n#{joined}"
    )
  end

  @doc """
  Verify a `PPLAN-SAGA-RFC-0001` segmented saga step chain (`0xE891`):
  - Every `:compensable` step MUST declare a non-nil `known_compensator` (and when
    `:known_compensators` is given in `opts`, it must be a member of that set).
  - At most one (`<= 1`) `:pivot` step per saga chain; any `:pivot` MUST declare a `ctd_route`.
  - Every step after `:pivot` MUST be `:retriable` (idempotent forward recovery only).
  - Silent `:tau` steps may appear anywhere as segment boundaries (unless `side_effect?: true`).
  - When `AshPPlan.Planlaw.Engine` is available, executes `0x0317` closed-world SHACL
    shape admission (`planlaw_admit::admit`) fail-closed (`0xE891`).
  """
  @spec verify_pivot_and_saga_chain([map()], keyword()) :: :ok | {:error, atom(), String.t()}
  def verify_pivot_and_saga_chain(steps, opts \\ []) when is_list(steps) and is_list(opts) do
    known =
      case Keyword.get(opts, :known_compensators, []) do
        %MapSet{} = ms -> ms
        list when is_list(list) -> MapSet.new(list)
        _ -> MapSet.new()
      end

    pivots = Enum.filter(steps, &(Map.get(&1, :kind) == :pivot))

    with :ok <- check_pivot_count_and_routes(pivots),
         :ok <- check_step_order(steps, false, known) do
      maybe_verify_shapes_kernel(steps, opts)
    end
  end

  @doc """
  Encode a saga step chain as closed-world SHACL shapes + triples and invoke
  `AshPPlan.Planlaw.Engine` opcode `0x0317` (`AdmitSemanticShapes`).
  """
  @spec admit_saga_shapes([map()], keyword()) ::
          {:ok, non_neg_integer()} | {:error, atom(), String.t()}
  def admit_saga_shapes(steps, opts \\ []) when is_list(steps) and is_list(opts) do
    with {:ok, payload} <- encode_saga_shapes_payload(steps),
         {:ok, resp} <- call_admit_engine(payload, opts) do
      decode_admit_response(resp)
    end
  end

  @doc "Encode a saga step chain into `0x0317` closed-world SHACL admission binary payload."
  @spec encode_saga_shapes_payload([map()]) :: {:ok, binary()}
  def encode_saga_shapes_payload(steps) when is_list(steps) do
    # Closed classes:
    # 1 = :compensable (requires pred 10 known_compensator: min 1, max 1)
    # 2 = :pivot (requires pred 11 ctd_route: min 1, max 1)
    # 3 = :retriable (0 required props)
    # 4 = :tau (0 required props; 0 mutating props)
    classes = [
      {1, 1, [{10, 1, 1}]},
      {2, 1, [{11, 1, 1}]},
      {3, 1, []},
      {4, 1, []}
    ]

    type_pred = 1

    triples =
      steps
      |> Enum.with_index(100)
      |> Enum.flat_map(fn {step, subj} ->
        kind = Map.get(step, :kind)

        class_id =
          case kind do
            :compensable -> 1
            :pivot -> 2
            :retriable -> 3
            :tau -> 4
            _ -> 99
          end

        comp = Map.get(step, :known_compensator) || Map.get(step, :compensated_by)
        route = Map.get(step, :ctd_route)

        base = [[subj, type_pred, class_id]]

        comp_t =
          if is_nil(comp),
            do: [],
            else: [[subj, 10, 10_000 + :erlang.phash2(comp, 1_000_000)]]

        route_t =
          if blank_route?(route),
            do: [],
            else: [[subj, 11, 20_000 + :erlang.phash2(route, 1_000_000)]]

        base ++ comp_t ++ route_t
      end)

    bin =
      IO.iodata_to_binary([
        <<length(classes)::unsigned-little-32>>,
        Enum.map(classes, fn {term, closed, props} ->
          [
            <<term::unsigned-little-32, closed::unsigned-little-32,
              length(props)::unsigned-little-32>>,
            Enum.map(props, fn {p, min, max} ->
              <<p::unsigned-little-32, min::unsigned-little-32, max::unsigned-little-32>>
            end)
          ]
        end),
        <<type_pred::unsigned-little-32, length(triples)::unsigned-little-32>>,
        Enum.map(triples, fn [s, p, o] ->
          <<s::unsigned-little-32, p::unsigned-little-32, o::unsigned-little-32>>
        end)
      ])

    {:ok, bin}
  end

  defp check_pivot_count_and_routes(pivots) do
    cond do
      length(pivots) > 1 ->
        {:error, :"0xE891", "dual PIVOT steps forbidden in a single saga chain (0xE891)"}

      Enum.any?(pivots, &blank_route?(Map.get(&1, :ctd_route))) ->
        {:error, :"0xE891", "PIVOT step must declare a Contrary-to-Duty ctd_route (0xE891)"}

      true ->
        :ok
    end
  end

  defp maybe_verify_shapes_kernel(steps, opts) do
    if engine_available?(opts) do
      case admit_saga_shapes(steps, opts) do
        {:ok, _n_triples} -> :ok
        {:error, _code, _msg} = err -> err
      end
    else
      :ok
    end
  end

  defp call_admit_engine(payload, opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    if Code.ensure_loaded?(engine) do
      engine_opts = Keyword.drop(opts, [:engine, :known_compensators])

      case apply(engine, :call_slice, [0x0317, payload, engine_opts]) do
        {:ok, resp} ->
          {:ok, resp}

        {:error, %{code: code} = refusal} ->
          {:error, :"0xE891",
           "planlaw 0x0317 saga shape admission refused (#{code}: #{inspect(Map.get(refusal, :reason))}) (0xE891)"}

        {:error, other} ->
          {:error, :"0xE891",
           "planlaw 0x0317 saga shape admission refused (#{inspect(other)}) (0xE891)"}
      end
    else
      {:error, :"0xE605", "AshPPlan.Planlaw.Engine unavailable for 0x0317 check"}
    end
  end

  defp decode_admit_response(
         <<1::unsigned-little-32, _n_words::unsigned-little-32, n_triples::unsigned-little-32,
           _rest::binary>>
       ) do
    {:ok, n_triples}
  end

  defp decode_admit_response(_) do
    {:error, :"0xE891", "malformed 0x0317 admission response from planlaw kernel (0xE891)"}
  end

  defp engine_available?(opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    Code.ensure_loaded?(engine) and
      (Keyword.has_key?(opts, :engine) or Keyword.has_key?(opts, :adapter) or
         apply(engine, :available?, [Keyword.drop(opts, [:engine, :known_compensators])]))
  rescue
    _ -> false
  end

  defp blank_route?(nil), do: true
  defp blank_route?(route) when is_binary(route), do: String.trim(route) == ""
  defp blank_route?(_), do: false

  defp check_step_order([], _seen_pivot?, _known), do: :ok

  defp check_step_order([step | rest], seen_pivot?, known) do
    kind = Map.get(step, :kind)
    name = Map.get(step, :name)
    comp = Map.get(step, :known_compensator) || Map.get(step, :compensated_by)

    cond do
      kind == :tau and Map.get(step, :side_effect?, false) == true ->
        {:error, :"0xE835",
         "silent :tau step #{inspect(name)} cannot mutate external state (0xE835)"}

      kind == :tau ->
        check_step_order(rest, seen_pivot?, known)

      kind == :compensable and seen_pivot? ->
        {:error, :"0xE891",
         "compensable step cannot follow PIVOT; post-pivot steps must be :retriable (0xE891)"}

      kind == :compensable and is_nil(comp) ->
        {:error, :"0xE891",
         "compensable step #{inspect(name)} missing known_compensator (0xE891)"}

      kind == :compensable and comp == name ->
        {:error, :"0xE891", "compensable step #{inspect(name)} cannot compensate itself (0xE891)"}

      kind == :compensable and MapSet.size(known) > 0 and not MapSet.member?(known, comp) ->
        {:error, :"0xE891",
         "compensable step #{inspect(name)} compensator #{inspect(comp)} not in known_compensators (0xE891)"}

      kind == :compensable ->
        check_step_order(rest, seen_pivot?, known)

      kind == :pivot ->
        check_step_order(rest, true, known)

      kind == :retriable ->
        check_step_order(rest, seen_pivot?, known)

      true ->
        {:error, :"0xE891", "unknown saga step kind #{inspect(kind)} (0xE891)"}
    end
  end
end

defmodule AshPPlan.POWL.Verifiers.VerifySeparability do
  @moduledoc """
  Compile-time `Spark.Dsl.Verifier` enforcing POWL 2.0 Separable Workflow-Net
  invariants across `:partial_order`, `:choice_graph`, and `:loop` Reactors.
  """

  use Spark.Dsl.Verifier

  alias AshPPlan.POWL.Dsl
  alias AshPPlan.POWL.Dsl.Edge
  alias Spark.Error.DslError

  @impl Spark.Dsl.Verifier
  @spec verify(map()) :: :ok | {:error, DslError.t()}
  def verify(dsl_state) do
    case violations(dsl_state) do
      [] -> :ok
      [single] -> {:error, single}
      [first | _] = many -> {:error, combine_errors(first, many)}
    end
  end

  @doc """
  Returns all POWL 2.0 separability violations as `%Spark.Error.DslError{}` structs
  so court tests can assert both compile failure and exact/minimum rejection counts.
  """
  @spec violations(map()) :: [DslError.t()]
  def violations(dsl_state) do
    cfg = Dsl.extract_config(dsl_state)
    steps = collect_top_steps(dsl_state)
    step_names = Enum.map(steps, &Map.fetch!(&1, :name))
    step_set = MapSet.new(step_names)
    all_names = steps |> flatten_steps() |> Enum.map(&Map.get(&1, :name))
    all_set = MapSet.new(all_names)

    []
    |> check_duplicate_step_names(cfg, all_names)
    |> check_transition_targets(cfg, all_set)
    |> check_async_policy(cfg, steps, [:reactor])
    |> check_switch_invariants(cfg, steps, [:reactor])
    |> check_composed_separability(cfg, steps)
    |> check_operator_kind(cfg, steps, step_names, step_set)
    |> check_sese_kernel_dsl(cfg, steps)
    |> Enum.reverse()
  end

  defp flatten_steps(steps) do
    Enum.flat_map(steps, fn step -> [step | flatten_steps(nested_steps(step))] end)
  end

  defp check_sese_kernel_dsl([], cfg, steps) when cfg.kind in [:partial_order, :choice_graph] do
    if steps != [] and engine_available?([]) do
      {root, human_nodes} = dsl_to_powl_node(cfg, steps)

      case verify_sese_kernel_only(root, human_nodes, []) do
        {:ok, _} ->
          []

        {:error, code, msg} ->
          prefix_code =
            if code == :"0xE504", do: "0xE504_ORDERING_CYCLE", else: "0xE890_POWL_SESE_REFUSED"

          [dsl_error(cfg.module, [:powl, :kind], "#{prefix_code}: #{msg}")]
      end
    else
      []
    end
  end

  defp check_sese_kernel_dsl(errs, _cfg, _steps), do: errs

  defp dsl_to_powl_node(cfg, steps) do
    children =
      Enum.map(steps, fn step ->
        name = Map.fetch!(step, :name)
        tr = Map.get(cfg.transitions, name)
        silent? = MapSet.member?(cfg.silent_steps, name) or (not is_nil(tr) and tr.label == :tau)

        if silent? do
          AshPPlan.POWL.tau(name)
        else
          AshPPlan.POWL.activity(name, Atom.to_string(name))
        end
      end)

    human_nodes =
      steps
      |> Enum.filter(&dsl_step_human?/1)
      |> MapSet.new(&Atom.to_string(Map.fetch!(&1, :name)))

    root =
      case cfg.kind do
        :partial_order ->
          edge_pairs =
            Enum.map(cfg.edges, fn %Edge{from: u, to: v} ->
              {Atom.to_string(u), Atom.to_string(v)}
            end)

          dep_pairs =
            for step <- steps,
                dep <- Dsl.step_dependencies(step),
                do: {Atom.to_string(dep), Atom.to_string(Map.fetch!(step, :name))}

          AshPPlan.POWL.partial_order(
            Atom.to_string(cfg.module || :powl_po),
            children,
            Enum.uniq(edge_pairs ++ dep_pairs)
          )

        :choice_graph ->
          idx_by_name =
            steps |> Enum.with_index() |> Map.new(fn {s, i} -> {Map.fetch!(s, :name), i} end)

          edges =
            Enum.map(cfg.edges, fn %Edge{from: u, to: v} ->
              {dsl_cg_endpoint(u, cfg.start_node, cfg.end_node, idx_by_name),
               dsl_cg_endpoint(v, cfg.start_node, cfg.end_node, idx_by_name)}
            end)

          AshPPlan.POWL.choice_graph(Atom.to_string(cfg.module || :powl_cg), children, edges)
      end

    {root, human_nodes}
  end

  defp dsl_cg_endpoint(node, start_n, _end_n, _idx) when node == start_n, do: :start
  defp dsl_cg_endpoint(node, _start_n, end_n, _idx) when node == end_n, do: :end
  defp dsl_cg_endpoint(node, _start_n, _end_n, idx), do: {:child, Map.fetch!(idx, node)}

  defp dsl_step_human?(step) do
    opts_map =
      case Map.get(step, :impl) do
        {_m, opts} when is_list(opts) -> Map.new(opts)
        _ -> %{}
      end

    Map.get(step, :human?, false) == true or
      Map.get(step, :hitl?, false) == true or
      Map.get(opts_map, :human?, false) == true or
      Map.get(opts_map, :hitl?, false) == true
  end

  defp collect_top_steps(dsl_state) do
    case Dsl.reactor_steps(dsl_state) do
      [] -> Dsl.workflow_steps(dsl_state)
      reactor_steps -> reactor_steps
    end
  end

  # --- Cross-Operator Checks ---

  defp check_duplicate_step_names(acc, cfg, step_names) do
    step_names
    |> Enum.frequencies()
    |> Enum.reduce(acc, fn
      {name, count}, errs when count > 1 ->
        [
          dsl_error(
            cfg.module,
            [:reactor, name],
            "Step name `#{inspect(name)}` is declared #{count} times; POWL nodes must be distinct."
          )
          | errs
        ]

      _, errs ->
        errs
    end)
  end

  defp check_transition_targets(acc, cfg, step_set) do
    Enum.reduce(cfg.transitions, acc, fn {name, _tr}, errs ->
      if MapSet.member?(step_set, name) do
        errs
      else
        [
          dsl_error(
            cfg.module,
            [:powl, :transition, name],
            "POWL transition `#{inspect(name)}` does not match any declared step."
          )
          | errs
        ]
      end
    end)
  end

  defp check_async_policy(acc, %{allow_async?: true}, _steps, _path), do: acc

  defp check_async_policy(acc, cfg, steps, path) do
    Enum.reduce(steps, acc, fn step, errs ->
      name = Map.get(step, :name)
      step_path = path ++ [name]

      errs =
        if Map.has_key?(step, :async?) and Map.get(step, :async?) != false do
          [
            dsl_error(
              cfg.module,
              step_path ++ [:async?],
              "Step `#{inspect(name)}` must set `async?: false` when `powl.allow_async?` is `false`."
            )
            | errs
          ]
        else
          errs
        end

      errs =
        if Map.has_key?(step, :allow_async?) and Map.get(step, :allow_async?) != false do
          [
            dsl_error(
              cfg.module,
              step_path ++ [:allow_async?],
              "Construct `#{inspect(name)}` must set `allow_async?: false` when `powl.allow_async?` is `false`."
            )
            | errs
          ]
        else
          errs
        end

      check_async_policy(errs, cfg, nested_steps(step), step_path)
    end)
  end

  defp check_switch_invariants(acc, cfg, steps, path) do
    Enum.reduce(steps, acc, fn step, errs ->
      name = Map.get(step, :name)
      step_path = path ++ [name]

      errs =
        if step.__struct__ == Reactor.Dsl.Switch do
          errs
          |> verify_switch_sync(cfg, step, step_path)
          |> verify_switch_default(cfg, step, step_path)
        else
          errs
        end

      check_switch_invariants(errs, cfg, nested_steps(step), step_path)
    end)
  end

  defp verify_switch_sync(errs, cfg, switch, path) do
    if Map.get(switch, :allow_async?) == false do
      errs
    else
      [
        dsl_error(
          cfg.module,
          path ++ [:allow_async?],
          "POWL 2.0 exclusive routing requires `allow_async? false` on switch `#{inspect(switch.name)}`."
        )
        | errs
      ]
    end
  end

  defp verify_switch_default(errs, %{kind: :choice_graph} = cfg, switch, path) do
    default_branch = Map.get(switch, :default)
    default_steps = if is_map(default_branch), do: Map.get(default_branch, :steps, []), else: []

    if is_nil(default_branch) or default_steps == [] do
      [
        dsl_error(
          cfg.module,
          path ++ [:default],
          "Choice Graph switch `#{inspect(switch.name)}` must declare a non-empty `default` branch (e.g. calling `flunk` fail-closed)."
        )
        | errs
      ]
    else
      errs
    end
  end

  defp verify_switch_default(errs, _cfg, _switch, _path), do: errs

  defp check_composed_separability(acc, cfg, steps) do
    Enum.reduce(steps, acc, fn step, errs ->
      errs =
        case step.__struct__ do
          Reactor.Dsl.Compose ->
            verify_child_reactor(errs, cfg, Map.get(step, :reactor), [
              :reactor,
              step.name,
              :reactor
            ])

          _ ->
            errs
        end

      check_composed_separability(errs, cfg, nested_steps(step))
    end)
  end

  defp verify_child_reactor(errs, cfg, child_mod, path)
       when is_atom(child_mod) and not is_nil(child_mod) and child_mod != cfg.module do
    case Code.ensure_compiled(child_mod) do
      {:module, ^child_mod} ->
        if function_exported?(child_mod, :spark_dsl_config, 0) and
             has_powl_extension?(child_mod) do
          case violations(child_mod.spark_dsl_config()) do
            [] ->
              errs

            child_errs ->
              [
                dsl_error(
                  cfg.module,
                  path,
                  "Composed subnet `#{inspect(child_mod)}` violates POWL 2.0 separability (#{length(child_errs)} error(s))."
                )
                | errs
              ]
          end
        else
          errs
        end

      _ ->
        errs
    end
  end

  defp verify_child_reactor(errs, _cfg, _other, _path), do: errs

  # Merges Reactor step data dependencies into `{upstream, step}` pairs, reporting
  # self-dependencies and undeclared upstream steps.
  # Reactor resolves `result(dep)` only against top-level step names, so a dependency
  # on a step nested in group/switch/map is undeclared here exactly as it is for Reactor.
  defp collect_dep_pairs(acc, cfg, steps, step_set, label) do
    Enum.reduce(steps, {acc, []}, fn step, {errs, pairs} ->
      target = Map.fetch!(step, :name)

      Enum.reduce(Dsl.step_dependencies(step), {errs, pairs}, fn dep, {e_acc, p_acc} ->
        cond do
          dep == target ->
            err =
              dsl_error(
                cfg.module,
                [:reactor, target],
                "Step `#{inspect(target)}` depends on itself, violating #{label}."
              )

            {[err | e_acc], p_acc}

          MapSet.member?(step_set, dep) ->
            {e_acc, [{dep, target} | p_acc]}

          true ->
            err =
              dsl_error(
                cfg.module,
                [:reactor, target],
                "Step `#{inspect(target)}` references undeclared upstream step `#{inspect(dep)}`."
              )

            {[err | e_acc], p_acc}
        end
      end)
    end)
  end

  # --- Operator A: Partial Order (POWL 2.0 Def. 3.5) ---

  defp check_operator_kind(acc, %{kind: :partial_order} = cfg, steps, step_names, step_set) do
    acc =
      if steps == [] do
        [
          dsl_error(
            cfg.module,
            [:powl, :kind],
            "POWL 2.0 `:partial_order` (Def. 3.5) requires at least one step transition."
          )
          | acc
        ]
      else
        acc
      end

    acc = reject_top_level_recurse(acc, cfg, steps, :partial_order)

    {acc, explicit_pairs, _seen} =
      Enum.reduce(cfg.edges, {acc, [], MapSet.new()}, fn %Edge{from: u, to: v} = edge,
                                                         {errs, pairs, seen} ->
        _ = edge
        pair_key = {u, v}

        cond do
          (u in [cfg.start_node, cfg.end_node] and not MapSet.member?(step_set, u)) or
              (v in [cfg.start_node, cfg.end_node] and not MapSet.member?(step_set, v)) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph sentinels `#{inspect(cfg.start_node)}` / `#{inspect(cfg.end_node)}` are forbidden in `:partial_order` edges (`#{inspect(u)} -> #{inspect(v)}`)."
              )

            {[err | errs], pairs, seen}

          not MapSet.member?(step_set, u) or not MapSet.member?(step_set, v) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Partial Order edge `#{inspect(u)} -> #{inspect(v)}` references an undeclared step."
              )

            {[err | errs], pairs, seen}

          u == v ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Partial Order self-loop `#{inspect(u)} -> #{inspect(u)}` violates irreflexivity (Def. 3.5)."
              )

            {[err | errs], pairs, seen}

          MapSet.member?(seen, pair_key) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Duplicate Partial Order edge `#{inspect(u)} -> #{inspect(v)}`."
              )

            {[err | errs], pairs, seen}

          true ->
            {errs, [{u, v} | pairs], MapSet.put(seen, pair_key)}
        end
      end)

    {acc, dep_pairs} = collect_dep_pairs(acc, cfg, steps, step_set, "Partial Order irreflexivity")

    adj = build_adjacency(step_names, explicit_pairs ++ dep_pairs)

    case find_cycle(step_names, adj) do
      nil ->
        acc

      cycle_path ->
        [
          dsl_error(
            cfg.module,
            [:powl, :kind],
            "POWL 2.0 `:partial_order` (Def. 3.5) must be strictly acyclic; cycle detected: #{format_path(cycle_path)}."
          )
          | acc
        ]
    end
  end

  # --- Operator B: Choice Graph (POWL 2.0 Def. 3.6) ---

  defp check_operator_kind(acc, %{kind: :choice_graph} = cfg, steps, step_names, step_set) do
    start_n = cfg.start_node
    end_n = cfg.end_node

    acc =
      cond do
        steps == [] ->
          [
            dsl_error(
              cfg.module,
              [:powl, :kind],
              "POWL 2.0 `:choice_graph` (Def. 3.6) requires at least one step node."
            )
            | acc
          ]

        cfg.edges == [] ->
          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "POWL 2.0 `:choice_graph` (Def. 3.6) requires explicit `edge` declarations connecting `#{inspect(start_n)}` to `#{inspect(end_n)}`."
            )
            | acc
          ]

        true ->
          acc
      end

    acc =
      if start_n == end_n do
        [
          dsl_error(
            cfg.module,
            [:powl, :start_node],
            "`start_node` and `end_node` must be distinct in `:choice_graph`."
          )
          | acc
        ]
      else
        acc
      end

    acc =
      Enum.reduce([start_n, end_n], acc, fn sentinel, errs ->
        if MapSet.member?(step_set, sentinel) do
          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "Step name `#{inspect(sentinel)}` collides with `:choice_graph` sentinel node."
            )
            | errs
          ]
        else
          errs
        end
      end)

    acc = reject_top_level_recurse(acc, cfg, steps, :choice_graph)

    valid_sources = MapSet.put(step_set, start_n)
    valid_targets = MapSet.put(step_set, end_n)

    {acc, valid_pairs, _seen} =
      Enum.reduce(cfg.edges, {acc, [], MapSet.new()}, fn %Edge{from: u, to: v} = edge,
                                                         {errs, pairs, seen} ->
        _ = edge
        edge_key = {u, v}

        cond do
          u == end_n ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph end sentinel `#{inspect(end_n)}` cannot have outgoing edges (`#{inspect(u)} -> #{inspect(v)}`)."
              )

            {[err | errs], pairs, seen}

          v == start_n ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph start sentinel `#{inspect(start_n)}` cannot have incoming edges (`#{inspect(u)} -> #{inspect(v)}`)."
              )

            {[err | errs], pairs, seen}

          u == start_n and v == end_n ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Direct edge `#{inspect(start_n)} -> #{inspect(end_n)}` is forbidden in POWL 2.0 Choice Graphs (Def. 3.6); model silent skip branches with an explicit `:tau` step."
              )

            {[err | errs], pairs, seen}

          not MapSet.member?(valid_sources, u) or not MapSet.member?(valid_targets, v) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph edge `#{inspect(u)} -> #{inspect(v)}` references an undeclared node."
              )

            {[err | errs], pairs, seen}

          u == v ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Choice Graph self-loop `#{inspect(u)} -> #{inspect(u)}` violates strict acyclicity (Def. 3.6); use `kind :loop`."
              )

            {[err | errs], pairs, seen}

          MapSet.member?(seen, edge_key) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Duplicate Choice Graph edge `#{inspect(u)} -> #{inspect(v)}` (parallel edges with different guards also collapse in the adjacency; one edge per {from, to} pair)."
              )

            {[err | errs], pairs, seen}

          true ->
            {errs, [{u, v} | pairs], MapSet.put(seen, edge_key)}
        end
      end)

    {acc, dep_pairs} =
      collect_dep_pairs(acc, cfg, steps, step_set, "Choice Graph strict acyclicity")

    all_pairs = valid_pairs ++ dep_pairs
    all_nodes = [start_n | step_names] ++ [end_n]
    adj = build_adjacency(all_nodes, all_pairs)
    rev_adj = build_reverse_adjacency(all_nodes, all_pairs)

    acc =
      case find_cycle(all_nodes, adj) do
        nil ->
          acc

        cycle_path ->
          [
            dsl_error(
              cfg.module,
              [:powl, :kind],
              "POWL 2.0 `:choice_graph` (Def. 3.6) must be strictly acyclic; cycle detected: #{format_path(cycle_path)}. Model retry/reject loops with `kind :loop`."
            )
            | acc
          ]
      end

    acc =
      if steps != [] and cfg.edges != [] do
        acc
        |> check_sentinel_degree(cfg, :start, start_n, all_pairs)
        |> check_sentinel_degree(cfg, :end, end_n, all_pairs)
      else
        acc
      end

    if steps != [] and cfg.edges != [] do
      forward = bfs_reachable(start_n, adj)
      backward = bfs_reachable(end_n, rev_adj)

      unreachable =
        Enum.reject(step_names ++ [end_n], &MapSet.member?(forward, &1))

      dead_ends =
        Enum.reject([start_n | step_names], &MapSet.member?(backward, &1))

      acc =
        if unreachable == [] do
          acc
        else
          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "POWL 2.0 Choice Graph (Def. 3.6) has node(s) unreachable from `#{inspect(start_n)}`: #{inspect(unreachable)}."
            )
            | acc
          ]
        end

      if dead_ends == [] do
        acc
      else
        [
          dsl_error(
            cfg.module,
            [:powl, :edge],
            "POWL 2.0 Choice Graph (Def. 3.6) has deadlock/sink node(s) with no path to `#{inspect(end_n)}`: #{inspect(dead_ends)}."
          )
          | acc
        ]
      end
    else
      acc
    end
  end

  defp check_operator_kind(acc, %{kind: :loop} = cfg, steps, _step_names, step_set) do
    acc =
      if steps == [] do
        [
          dsl_error(
            cfg.module,
            [:powl, :kind],
            "POWL 2.0 `:loop` requires at least one step or `recurse` transition."
          )
          | acc
        ]
      else
        acc
      end

    recurse_steps = Enum.filter(steps, &(&1.__struct__ == Reactor.Dsl.Recurse))

    acc =
      cond do
        is_nil(cfg.do_branch) and recurse_steps == [] ->
          [
            dsl_error(
              cfg.module,
              [:powl, :do_branch],
              "POWL 2.0 `:loop` must declare `do_branch` or include a Reactor `recurse` step."
            )
            | acc
          ]

        not is_nil(cfg.do_branch) and not MapSet.member?(step_set, cfg.do_branch) ->
          [
            dsl_error(
              cfg.module,
              [:powl, :do_branch],
              "POWL 2.0 `:loop` `do_branch` `#{inspect(cfg.do_branch)}` does not match any declared step."
            )
            | acc
          ]

        true ->
          acc
      end

    acc =
      cond do
        cfg.redo_branch in [nil, :tau] ->
          acc

        cfg.redo_branch == cfg.do_branch ->
          [
            dsl_error(
              cfg.module,
              [:powl, :redo_branch],
              "POWL 2.0 `:loop` `redo_branch` (`#{inspect(cfg.redo_branch)}`) must be distinct from `do_branch`."
            )
            | acc
          ]

        not MapSet.member?(step_set, cfg.redo_branch) ->
          [
            dsl_error(
              cfg.module,
              [:powl, :redo_branch],
              "POWL 2.0 `:loop` `redo_branch` `#{inspect(cfg.redo_branch)}` does not match any declared step."
            )
            | acc
          ]

        true ->
          acc
      end

    acc =
      Enum.reduce(recurse_steps, acc, fn rec, errs ->
        exit_cond = Map.get(rec, :exit_condition)
        max_iter = Map.get(rec, :max_iterations)

        errs =
          if is_nil(exit_cond) do
            [
              dsl_error(
                cfg.module,
                [:reactor, rec.name, :exit_condition],
                "Loop `recurse` step `#{inspect(rec.name)}` must define an `exit_condition`."
              )
              | errs
            ]
          else
            errs
          end

        if is_integer(max_iter) and max_iter > 0 do
          errs
        else
          [
            dsl_error(
              cfg.module,
              [:reactor, rec.name, :max_iterations],
              "Loop `recurse` step `#{inspect(rec.name)}` must define a positive integer `max_iterations` bound."
            )
            | errs
          ]
        end
      end)

    acc = check_loop_sentinel_overlap(acc, cfg, step_set)
    acc = check_loop_redo_edges(acc, cfg, steps, step_set)
    check_loop_edges(acc, cfg, steps, step_set)
  end

  defp check_sentinel_degree(acc, cfg, :start, start_n, pairs) do
    if Enum.any?(pairs, fn {u, _v} -> u == start_n end) do
      acc
    else
      [
        dsl_error(
          cfg.module,
          [:powl, :start_node],
          "Choice Graph start sentinel `#{inspect(start_n)}` has no outgoing edge; no branch is enabled."
        )
        | acc
      ]
    end
  end

  defp check_sentinel_degree(acc, cfg, :end, end_n, pairs) do
    if Enum.any?(pairs, fn {_u, v} -> v == end_n end) do
      acc
    else
      [
        dsl_error(
          cfg.module,
          [:powl, :end_node],
          "Choice Graph end sentinel `#{inspect(end_n)}` has no incoming edge; no branch can complete."
        )
        | acc
      ]
    end
  end

  # --- Operator C: Structured Loop (POWL 2.0 ↺(ψ_do, ψ_redo)) ---

  defp check_loop_sentinel_overlap(acc, cfg, step_set) do
    sentinels = [cfg.start_node, cfg.end_node]

    acc =
      [{:do_branch, cfg.do_branch}, {:redo_branch, cfg.redo_branch}]
      |> Enum.reduce(acc, fn {field, value}, errs ->
        if not is_nil(value) and value in sentinels do
          [
            dsl_error(
              cfg.module,
              [:powl, field],
              "POWL 2.0 `:loop` `#{field}` `#{inspect(value)}` overlaps the `start_node`/`end_node` sentinel."
            )
            | errs
          ]
        else
          errs
        end
      end)

    Enum.reduce(sentinels, acc, fn sentinel, errs ->
      if MapSet.member?(step_set, sentinel) do
        [
          dsl_error(
            cfg.module,
            [:powl, :edge],
            "Loop step name `#{inspect(sentinel)}` collides with the `start_node`/`end_node` sentinel."
          )
          | errs
        ]
      else
        errs
      end
    end)
  end

  # A real redo branch with no declared edges has no back edge redo->do and no
  # forward edge do->redo, so the loop is structurally undefined.
  defp check_loop_redo_edges(acc, cfg, steps, step_set) do
    do_b = cfg.do_branch
    redo = cfg.redo_branch

    acc = check_loop_stray_steps(acc, cfg, steps, step_set)

    if not is_nil(do_b) and redo not in [nil, :tau] and MapSet.member?(step_set, do_b) and
         MapSet.member?(step_set, redo) do
      dep_edges =
        for step <- steps,
            dep <- Dsl.step_dependencies(step),
            do: {dep, Map.fetch!(step, :name)}

      declared = Enum.map(cfg.edges, fn %Edge{from: u, to: v} -> {u, v} end) ++ dep_edges
      has_forward = {do_b, redo} in declared
      has_back = {redo, do_b} in declared

      acc =
        if has_forward and has_back do
          acc
        else
          missing =
            [{has_forward, "forward"}, {has_back, "back"}]
            |> Enum.reject(&elem(&1, 0))
            |> Enum.map_join(" and ", &elem(&1, 1))

          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "POWL 2.0 `:loop` with `redo_branch` `#{inspect(redo)}` requires a forward edge `#{inspect(do_b)} -> #{inspect(redo)}` and a back edge `#{inspect(redo)} -> #{inspect(do_b)}` (missing: #{missing})."
            )
            | acc
          ]
        end

      Enum.reduce(cfg.edges, acc, fn %Edge{from: u, to: v}, errs ->
        if u != v and MapSet.member?(step_set, u) and MapSet.member?(step_set, v) and
             {u, v} not in [{do_b, redo}, {redo, do_b}] do
          [
            dsl_error(
              cfg.module,
              [:powl, :edge],
              "Unrelated loop edge `#{inspect(u)} -> #{inspect(v)}` is neither the forward edge `#{inspect(do_b)} -> #{inspect(redo)}` nor the back edge `#{inspect(redo)} -> #{inspect(do_b)}`."
            )
            | errs
          ]
        else
          errs
        end
      end)
    else
      acc
    end
  end

  # Steps outside the do/redo subtrees (recurse steps excluded) are stray.
  defp check_loop_stray_steps(acc, %{do_branch: do_b} = cfg, steps, step_set)
       when not is_nil(do_b) do
    if MapSet.member?(step_set, do_b) do
      allowed = [do_b, cfg.redo_branch]

      steps
      |> Enum.reject(&(&1.__struct__ == Reactor.Dsl.Recurse))
      |> Enum.map(&Map.fetch!(&1, :name))
      |> Enum.reject(&(&1 in allowed))
      |> Enum.uniq()
      |> Enum.reduce(acc, fn name, errs ->
        [
          dsl_error(
            cfg.module,
            [:reactor, name],
            "Loop stray step `#{inspect(name)}` lies outside the do/redo subtrees (`#{inspect(do_b)}` / `#{inspect(cfg.redo_branch)}`)."
          )
          | errs
        ]
      end)
    else
      acc
    end
  end

  defp check_loop_stray_steps(acc, _cfg, _steps, _step_set), do: acc

  defp check_loop_edges(acc, cfg, steps, step_set) do
    allowed_back_edge =
      case {cfg.redo_branch, cfg.do_branch} do
        {redo, do_b} when is_atom(redo) and redo not in [nil, :tau] and is_atom(do_b) ->
          {redo, do_b}

        _ ->
          nil
      end

    {acc, forward_pairs} =
      Enum.reduce(cfg.edges, {acc, []}, fn %Edge{from: u, to: v}, {errs, pairs} ->
        cond do
          not MapSet.member?(step_set, u) or not MapSet.member?(step_set, v) ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Loop edge `#{inspect(u)} -> #{inspect(v)}` references an undeclared step."
              )

            {[err | errs], pairs}

          u == v ->
            err =
              dsl_error(
                cfg.module,
                [:powl, :edge],
                "Unstructured self-loop `#{inspect(u)} -> #{inspect(u)}` is forbidden inside `:loop`."
              )

            {[err | errs], pairs}

          {u, v} == allowed_back_edge ->
            {errs, pairs}

          true ->
            {errs, [{u, v} | pairs]}
        end
      end)

    {acc, dep_pairs} = collect_dep_pairs(acc, cfg, steps, step_set, "Loop structure")

    dep_pairs = Enum.reject(dep_pairs, &(&1 == allowed_back_edge))
    nodes = step_set |> MapSet.to_list() |> Enum.sort()
    adj = build_adjacency(nodes, forward_pairs ++ dep_pairs)

    case find_cycle(nodes, adj) do
      nil ->
        acc

      cycle_path ->
        [
          dsl_error(
            cfg.module,
            [:powl, :edge],
            "POWL 2.0 `:loop` contains an unstructured cycle outside `(redo_branch -> do_branch)`: #{format_path(cycle_path)}."
          )
          | acc
        ]
    end
  end

  defp reject_top_level_recurse(acc, cfg, steps, operator) do
    Enum.reduce(steps, acc, fn step, errs ->
      if step.__struct__ == Reactor.Dsl.Recurse do
        [
          dsl_error(
            cfg.module,
            [:reactor, step.name],
            "Top-level `recurse` step `#{inspect(step.name)}` cannot appear directly in `#{inspect(operator)}`; encapsulate in `compose` or set `powl.kind :loop`."
          )
          | errs
        ]
      else
        errs
      end
    end)
  end

  # --- Graph Algorithms (Pure Adjacency Lists) ---

  defp build_adjacency(nodes, pairs) do
    base = Map.new(nodes, &{&1, []})

    Enum.reduce(pairs, base, fn {u, v}, acc ->
      existing = Map.get(acc, u, [])
      Map.put(acc, u, if(v in existing, do: existing, else: existing ++ [v]))
    end)
  end

  defp build_reverse_adjacency(nodes, pairs) do
    base = Map.new(nodes, &{&1, []})

    Enum.reduce(pairs, base, fn {u, v}, acc ->
      existing = Map.get(acc, v, [])
      Map.put(acc, v, if(u in existing, do: existing, else: existing ++ [u]))
    end)
  end

  defp bfs_reachable(start_node, adj) do
    do_bfs(:queue.from_list([start_node]), MapSet.new([start_node]), adj)
  end

  defp do_bfs(queue, visited, adj) do
    case :queue.out(queue) do
      {{:value, current}, rest} ->
        neighbors = Map.get(adj, current, [])

        {next_queue, next_visited} =
          Enum.reduce(neighbors, {rest, visited}, fn nbr, {q, vis} ->
            if MapSet.member?(vis, nbr) do
              {q, vis}
            else
              {:queue.in(nbr, q), MapSet.put(vis, nbr)}
            end
          end)

        do_bfs(next_queue, next_visited, adj)

      {:empty, _} ->
        visited
    end
  end

  defp find_cycle(nodes, adj) do
    Enum.reduce_while(Enum.sort(nodes), %{}, fn node, colors ->
      case Map.get(colors, node, :white) do
        :white ->
          case dfs_cycle(node, [node], Map.put(colors, node, :gray), adj) do
            {:cycle, path} -> {:halt, path}
            {:ok, next_colors} -> {:cont, next_colors}
          end

        _ ->
          {:cont, colors}
      end
    end)
    |> case do
      path when is_list(path) -> path
      _colors_map -> nil
    end
  end

  defp dfs_cycle(node, stack, colors, adj) do
    neighbors = Map.get(adj, node, [])

    Enum.reduce_while(neighbors, {:ok, colors}, fn nbr, {:ok, cur_colors} ->
      case Map.get(cur_colors, nbr, :white) do
        :gray ->
          cycle = extract_cycle_suffix(Enum.reverse(stack), nbr) ++ [nbr]
          {:halt, {:cycle, cycle}}

        :white ->
          case dfs_cycle(nbr, [nbr | stack], Map.put(cur_colors, nbr, :gray), adj) do
            {:cycle, _} = hit -> {:halt, hit}
            {:ok, updated} -> {:cont, {:ok, updated}}
          end

        :black ->
          {:cont, {:ok, cur_colors}}
      end
    end)
    |> case do
      {:cycle, _} = hit -> hit
      {:ok, final_colors} -> {:ok, Map.put(final_colors, node, :black)}
    end
  end

  defp extract_cycle_suffix(path, target) do
    Enum.drop_while(path, &(&1 != target))
  end

  defp format_path(nodes) do
    Enum.map_join(nodes, " -> ", &inspect/1)
  end

  defp nested_steps(%{__struct__: Reactor.Dsl.Switch} = switch) do
    match_steps =
      switch
      |> Map.get(:matches, [])
      |> Enum.flat_map(&Map.get(&1, :steps, []))

    default_steps =
      case Map.get(switch, :default) do
        nil -> []
        default -> Map.get(default, :steps, [])
      end

    match_steps ++ default_steps
  end

  defp nested_steps(step) when is_struct(step) do
    case Map.get(step, :steps) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp has_powl_extension?(mod) do
    extensions = Spark.extensions(mod)
    AshPPlan.POWL.Extension in extensions
  rescue
    _ -> false
  end

  defp dsl_error(module, path, message) do
    DslError.exception(module: module, path: path, message: hpf_tag(message))
  end

  # HPF refusal code prefix (RFC-HPF-26.12.11). Additive: the original text stays a substring.
  # Literal strings so there is no compile dependency on AshPPlan.HPF.Refusal.
  defp hpf_tag(message) do
    cond do
      String.contains?(message, "`:choice_graph` (Def. 3.6) must be strictly acyclic") or
          String.contains?(message, "Choice Graph self-loop") ->
        "0xE52E_CYCLIC_CHOICE: " <> message

      String.contains?(message, "async?") ->
        message

      true ->
        "0xE833_NON_SEPARABLE_UNSOUND: " <> message
    end
  end

  defp combine_errors(%DslError{} = first, errors) do
    joined =
      errors
      |> Enum.with_index(1)
      |> Enum.map_join("\n", fn {%DslError{message: msg}, idx} -> "#{idx}. #{msg}" end)

    DslError.exception(
      module: first.module,
      path: first.path,
      message:
        "0xE833_NON_SEPARABLE_UNSOUND: POWL 2.0 separability verification failed (#{length(errors)} violation(s)):\n#{joined}"
    )
  end

  @doc """
  Verify a standalone `%AshPPlan.POWL.Node{}` for POWL 2.0 separability, acyclic choice
  graphs (`PPLAN-SAGA-RFC-0001`, `0xE890`), bounded loop horizon (`0xE88F`), and — when
  `AshPPlan.Planlaw.Engine` is available — SESE containment via opcode `0x0316` (`0xE504`).

  Zero flower fallback: any unsound, cyclic, or kernel-refused net fails closed.
  """
  @spec verify_powl2_net(AshPPlan.POWL.Node.t(), keyword()) :: :ok | {:error, atom(), String.t()}
  def verify_powl2_net(%AshPPlan.POWL.Node{} = root, opts \\ []) when is_list(opts) do
    with :ok <- check_horizon_code(root),
         :ok <- check_node_acyclic(root),
         :ok <- check_structural_verifier(root) do
      maybe_verify_sese_kernel(root, Keyword.get(opts, :human_nodes, %{}), opts)
    end
  end

  @doc """
  Verify HITL SESE containment (`0x0316`) for `root` with `human_nodes` (a `MapSet`,
  list of node ids, or `%{id => boolean}` map) via `AshPPlan.Planlaw.Engine`.
  """
  @spec verify_sese(AshPPlan.POWL.Node.t(), MapSet.t() | [String.t()] | map(), keyword()) ::
          {:ok, non_neg_integer()} | {:error, atom(), String.t()}
  def verify_sese(%AshPPlan.POWL.Node{} = root, human_nodes \\ %{}, opts \\ [])
      when is_list(opts) do
    with :ok <- check_horizon_code(root),
         :ok <- check_node_acyclic(root),
         :ok <- check_structural_verifier(root),
         {:ok, payload} <- encode_powl_sese_payload(root, human_nodes),
         {:ok, resp} <- call_sese_engine(payload, opts) do
      decode_sese_response(resp)
    end
  end

  @doc "Encode `%AshPPlan.POWL.Node{}` and `human_nodes` into a `0x0316` slice-v1 payload."
  @spec encode_powl_sese_payload(AshPPlan.POWL.Node.t(), MapSet.t() | [String.t()] | map()) ::
          {:ok, binary()} | {:error, atom(), String.t()}
  def encode_powl_sese_payload(%AshPPlan.POWL.Node{} = root, human_nodes \\ %{}) do
    human_fn = human_predicate(human_nodes)
    {nodes, _next_idx} = flatten_powl_tree(root, 0, human_fn)
    n_nodes = length(nodes)

    kind_words = Enum.map(nodes, &<<&1.kind::unsigned-little-32>>)
    label_words = Enum.map(nodes, &<<&1.label::unsigned-little-32>>)
    human_words = Enum.map(nodes, &<<if(&1.human?, do: 1, else: 0)::unsigned-little-32>>)

    {child_off_rev, child_idx_rev, _} =
      Enum.reduce(nodes, {[0], [], 0}, fn node, {offs, idxs, cur} ->
        nxt = cur + length(node.child_indices)
        {[nxt | offs], Enum.reverse(node.child_indices, idxs), nxt}
      end)

    {edge_off_rev, edge_src_rev, edge_dst_rev, _} =
      Enum.reduce(nodes, {[0], [], [], 0}, fn node, {offs, srcs, dsts, cur} ->
        nxt = cur + length(node.local_edges)
        s = Enum.map(node.local_edges, &elem(&1, 0))
        d = Enum.map(node.local_edges, &elem(&1, 1))
        {[nxt | offs], Enum.reverse(s, srcs), Enum.reverse(d, dsts), nxt}
      end)

    child_off = Enum.reverse(child_off_rev)
    child_idx = Enum.reverse(child_idx_rev)
    edge_off = Enum.reverse(edge_off_rev)
    edge_src = Enum.reverse(edge_src_rev)
    edge_dst = Enum.reverse(edge_dst_rev)

    bin =
      IO.iodata_to_binary([
        <<n_nodes::unsigned-little-32, 0::unsigned-little-32>>,
        kind_words,
        label_words,
        Enum.map(child_off, &<<&1::unsigned-little-32>>),
        <<length(child_idx)::unsigned-little-32>>,
        Enum.map(child_idx, &<<&1::unsigned-little-32>>),
        Enum.map(edge_off, &<<&1::unsigned-little-32>>),
        <<length(edge_src)::unsigned-little-32>>,
        Enum.map(edge_src, &<<&1::unsigned-little-32>>),
        <<length(edge_dst)::unsigned-little-32>>,
        Enum.map(edge_dst, &<<&1::unsigned-little-32>>),
        human_words
      ])

    {:ok, bin}
  end

  defp check_horizon_code(root) do
    case AshPPlan.POWL.validate_horizon(root) do
      {:error, code} -> {:error, code, "loop horizon exceeds K_max = 400 yr"}
      :ok -> :ok
    end
  end

  defp check_structural_verifier(root) do
    case AshPPlan.POWL.Verifier.verify(root) do
      :ok ->
        :ok

      {:error, %{reason: reason}} ->
        {:error, :"0xE890",
         "POWL 2.0 non-separable block (#{reason}) refused with zero flower fallback (0xE890)"}
    end
  end

  defp maybe_verify_sese_kernel(root, human_nodes, opts) do
    if engine_available?(opts) do
      case verify_sese_kernel_only(root, human_nodes, opts) do
        {:ok, _n_human} -> :ok
        {:error, _code, _msg} = err -> err
      end
    else
      :ok
    end
  end

  defp verify_sese_kernel_only(root, human_nodes, opts) do
    with {:ok, payload} <- encode_powl_sese_payload(root, human_nodes),
         {:ok, resp} <- call_sese_engine(payload, opts) do
      decode_sese_response(resp)
    end
  end

  defp call_sese_engine(payload, opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    if Code.ensure_loaded?(engine) do
      engine_opts = Keyword.drop(opts, [:engine, :human_nodes])

      case apply(engine, :call_slice, [0x0316, payload, engine_opts]) do
        {:ok, resp} ->
          {:ok, resp}

        {:error, %{code: code} = refusal} ->
          {:error, map_sese_refusal_code(code),
           "planlaw 0x0316 refused SESE check (#{code}: #{inspect(Map.get(refusal, :reason))})"}

        {:error, other} ->
          {:error, :"0xE890", "planlaw 0x0316 refused SESE check (#{inspect(other)})"}
      end
    else
      {:error, :"0xE605", "AshPPlan.Planlaw.Engine unavailable for 0x0316 SESE check"}
    end
  end

  defp map_sese_refusal_code(:"0xE504"), do: :"0xE504"
  defp map_sese_refusal_code(code) when is_atom(code), do: code

  defp decode_sese_response(
         <<1::unsigned-little-32, 1::unsigned-little-32, n_human::unsigned-little-32>>
       ) do
    {:ok, n_human}
  end

  defp decode_sese_response(_) do
    {:error, :"0xE890", "malformed 0x0316 SESE response from planlaw kernel"}
  end

  defp engine_available?(opts) do
    engine = Keyword.get(opts, :engine, AshPPlan.Planlaw.Engine)

    Code.ensure_loaded?(engine) and
      (Keyword.has_key?(opts, :engine) or Keyword.has_key?(opts, :adapter) or
         apply(engine, :available?, [Keyword.drop(opts, [:engine, :human_nodes])]))
  rescue
    _ -> false
  end

  defp human_predicate(%MapSet{} = ms), do: &MapSet.member?(ms, &1)
  defp human_predicate(list) when is_list(list), do: &(&1 in list)
  defp human_predicate(map) when is_map(map), do: &(Map.get(map, &1, false) == true)

  defp flatten_powl_tree(%AshPPlan.POWL.Node{operator: :activity, id: id}, idx, human_fn) do
    {[
       %{
         kind: 0,
         label: :erlang.phash2(id, 0xFFFF_FFFF),
         child_indices: [],
         local_edges: [],
         human?: human_fn.(id)
       }
     ], idx + 1}
  end

  defp flatten_powl_tree(%AshPPlan.POWL.Node{operator: :tau, id: id}, idx, human_fn) do
    {[%{kind: 1, label: 0, child_indices: [], local_edges: [], human?: human_fn.(id)}], idx + 1}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{operator: :sequence, id: id, children: children},
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    k = length(child_indices)
    edges = if k >= 2, do: Enum.map(0..(k - 2), &{&1, &1 + 1}), else: []

    node = %{
      kind: 2,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{
           operator: :partial_order,
           id: id,
           children: children,
           order_edges: order_edges
         },
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    pos_by_id = children |> Enum.with_index() |> Map.new(fn {c, p} -> {c.id, p} end)

    edges =
      for {s, t} <- order_edges,
          Map.has_key?(pos_by_id, s) and Map.has_key?(pos_by_id, t),
          do: {Map.fetch!(pos_by_id, s), Map.fetch!(pos_by_id, t)}

    node = %{
      kind: 2,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{operator: :choice, id: id, children: children},
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    k = length(child_indices)

    edges =
      Enum.flat_map(0..(max(k, 1) - 1), fn p ->
        if(k > 0, do: [{k, p}, {p, k + 1}], else: [{0, 1}])
      end)

    node = %{
      kind: 3,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{
           operator: :choice_graph,
           id: id,
           children: children,
           edges: raw_edges
         },
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    k = length(child_indices)

    edges =
      Enum.map(raw_edges, fn {f, t} ->
        {cg_pos(f, k), cg_pos(t, k)}
      end)

    node = %{
      kind: 3,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp flatten_powl_tree(
         %AshPPlan.POWL.Node{operator: :loop, id: id, children: children},
         idx,
         human_fn
       ) do
    {child_indices, child_nodes, next_idx} = flatten_children(children, idx + 1, human_fn)
    k = length(child_indices)
    edges = if k >= 2, do: [{k, 0}, {0, 1}, {1, 0}, {0, k + 1}], else: [{k, 0}, {0, k + 1}]

    node = %{
      kind: 3,
      label: 0,
      child_indices: child_indices,
      local_edges: edges,
      human?: human_fn.(id)
    }

    {[node | child_nodes], next_idx}
  end

  defp cg_pos(:start, k), do: k
  defp cg_pos(:end, k), do: k + 1
  defp cg_pos({:child, i}, _k), do: i

  defp flatten_children(children, start_idx, human_fn) do
    {indices_rev, nodes_acc, cur} =
      Enum.reduce(children, {[], [], start_idx}, fn child, {idxs, nodes, c_idx} ->
        {sub_nodes, nxt} = flatten_powl_tree(child, c_idx, human_fn)
        {[c_idx | idxs], nodes ++ sub_nodes, nxt}
      end)

    {Enum.reverse(indices_rev), nodes_acc, cur}
  end

  defp check_node_acyclic(%AshPPlan.POWL.Node{
         operator: :choice_graph,
         edges: edges,
         children: children
       }) do
    if graph_has_cycle?(edges) do
      {:error, :"0xE890", "cyclic POWL 2.0 choice_graph refused (0xE890)"}
    else
      check_children_acyclic(children)
    end
  end

  defp check_node_acyclic(%AshPPlan.POWL.Node{
         operator: :partial_order,
         order_edges: edges,
         children: children
       }) do
    if graph_has_cycle?(edges) do
      {:error, :"0xE890", "cyclic POWL 2.0 partial_order refused (0xE890)"}
    else
      check_children_acyclic(children)
    end
  end

  defp check_node_acyclic(%AshPPlan.POWL.Node{children: children}),
    do: check_children_acyclic(children)

  defp check_children_acyclic(children) do
    Enum.reduce_while(children, :ok, fn child, :ok ->
      case check_node_acyclic(child) do
        :ok -> {:cont, :ok}
        err -> {:halt, err}
      end
    end)
  end

  defp graph_has_cycle?(edges) do
    adj =
      Enum.reduce(edges, %{}, fn {u, v}, acc ->
        Map.update(acc, u, [v], &[v | &1])
      end)

    nodes = Map.keys(adj)

    Enum.reduce_while(nodes, {:ok, MapSet.new()}, fn start, {:ok, visited} ->
      if MapSet.member?(visited, start) do
        {:cont, {:ok, visited}}
      else
        case dfs_cycle?(start, adj, MapSet.new(), visited) do
          {:cycle, _} -> {:halt, :cycle}
          {:ok, visited2} -> {:cont, {:ok, visited2}}
        end
      end
    end) == :cycle
  end

  defp dfs_cycle?(node, adj, visiting, visited) do
    cond do
      MapSet.member?(visiting, node) ->
        {:cycle, node}

      MapSet.member?(visited, node) ->
        {:ok, visited}

      true ->
        visiting2 = MapSet.put(visiting, node)
        neighbors = Map.get(adj, node, [])

        result =
          Enum.reduce_while(neighbors, {:ok, visited}, fn nb, {:ok, acc_vis} ->
            case dfs_cycle?(nb, adj, visiting2, acc_vis) do
              {:cycle, _} = c -> {:halt, c}
              {:ok, acc_vis2} -> {:cont, {:ok, acc_vis2}}
            end
          end)

        case result do
          {:cycle, _} = c -> c
          {:ok, acc_vis} -> {:ok, MapSet.put(acc_vis, node)}
        end
    end
  end
end
