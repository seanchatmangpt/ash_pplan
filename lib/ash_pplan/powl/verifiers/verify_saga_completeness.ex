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
        Reactor.Dsl.Map,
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

    with true <- is_atom(resource) and not is_nil(resource),
         {:module, ^resource} <- Code.ensure_compiled(resource),
         true <- function_exported?(resource, :spark_dsl_config, 0) do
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
      _ ->
        [
          dsl_error(
            cfg.module,
            path ++ [:resource],
            "Cannot resolve resource `#{inspect(resource)}` of step `#{inspect(name)}` to a compiled Ash resource to verify `undo_action`."
          )
          | errs
        ]
    end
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
