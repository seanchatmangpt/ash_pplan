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

  defp vault_contaminated?(info) when is_map(info) do
    Map.get(info, :contains_g_vault_triples, false) == true or
      Map.get(info, :g_vault_present?, false) == true or
      Map.get(info, :vault_stripped?) == false or
      (is_integer(Map.get(info, :outbound_vault_bytes)) and
         Map.get(info, :outbound_vault_bytes) > 0) or
      Map.has_key?(info, :g_vault) or
      Map.has_key?(info, "g_vault") or
      Map.has_key?(info, "G_VAULT") or
      Enum.any?(Map.get(info, :triples, []), &term_has_vault?/1) or
      Enum.any?(Map.get(info, :quads, []), &term_has_vault?/1) or
      term_has_vault?(Map.get(info, :payload))
  end

  defp term_has_vault?({s, p, o}), do: Enum.any?([s, p, o], &term_has_vault?/1)
  defp term_has_vault?({s, p, o, g}), do: Enum.any?([s, p, o, g], &term_has_vault?/1)

  defp term_has_vault?(bin) when is_binary(bin) do
    Enum.any?(@vault_markers, &String.contains?(bin, &1))
  end

  defp term_has_vault?(map) when is_map(map) do
    Enum.any?(map, fn {k, v} ->
      to_string_safe(k) in ["g_vault", "G_VAULT"] or term_has_vault?(v)
    end)
  end

  defp term_has_vault?(list) when is_list(list), do: Enum.any?(list, &term_has_vault?/1)
  defp term_has_vault?(_), do: false

  defp do_strip_map(map, count) do
    Enum.reduce(map, {%{}, count}, fn {k, v}, {acc, c} ->
      key_str = to_string_safe(k)

      cond do
        key_str in ["g_vault", "G_VAULT"] ->
          {acc, c + 1}

        k in [:triples, :quads] and is_list(v) ->
          {kept, removed} = Enum.split_with(v, &(not term_has_vault?(&1)))
          {Map.put(acc, k, kept), c + length(removed)}

        is_map(v) and not is_struct(v) ->
          {sub, sub_c} = do_strip_map(v, c)
          {Map.put(acc, k, sub), sub_c}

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
