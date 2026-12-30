defmodule AshPPlan.Compiler.Error do
  @moduledoc false

  defexception [:reason, details: %{}]

  @impl true
  def message(%__MODULE__{reason: reason, details: details}) do
    "ash_pplan compiler refused #{reason}: #{inspect(details)}"
  end
end

defmodule AshPPlan.Compiler do
  @moduledoc """
  Compiles admitted P-PLAN topology into Reactor's public `Reactor.Builder` API.

  The compiler owns validation and projection only. Step behavior remains a
  caller-supplied Reactor step implementation, and Reactor remains the executor.
  """

  alias AshPPlan.Compiler.Error
  alias AshPPlan.Catalog.Plan
  alias AshPPlan.POWL
  alias AshPPlan.POWL.Verifier
  alias AshPPlan.Reactor.Step.ReturnTerminals
  alias Reactor.{Argument, Builder}

  @return_step {:ash_pplan, :return}

  # Predecessor results are bound to a fixed, bounded set of argument names.
  # Reactor's `:_` convention (what `wait_for` desugars to) creates the same
  # dependency edge but is dropped from the step's argument map, so a step
  # bound that way can never observe what preceded it. Naming the arguments
  # keeps Reactor as the only scheduler while making p-plan variable flow
  # actually reach the step, without deriving atoms from ontology IRIs.
  @predecessor_argument_names [
    :predecessor_0,
    :predecessor_1,
    :predecessor_2,
    :predecessor_3,
    :predecessor_4,
    :predecessor_5,
    :predecessor_6,
    :predecessor_7,
    :predecessor_8,
    :predecessor_9,
    :predecessor_10,
    :predecessor_11,
    :predecessor_12,
    :predecessor_13,
    :predecessor_14,
    :predecessor_15
  ]

  @terminal_argument_names [
    :terminal_0,
    :terminal_1,
    :terminal_2,
    :terminal_3,
    :terminal_4,
    :terminal_5,
    :terminal_6,
    :terminal_7,
    :terminal_8,
    :terminal_9,
    :terminal_10,
    :terminal_11,
    :terminal_12,
    :terminal_13,
    :terminal_14,
    :terminal_15
  ]

  @doc """
  Compiles a generated/cataloged plan by IRI. `opts` are forwarded to
  `compile_spec/3`.
  """
  def compile(plan_iri, handlers, opts \\ [])

  def compile(plan_iri, handlers, opts) when is_binary(plan_iri) and is_map(handlers) do
    with :ok <- validate_opts(opts) do
      case Plan.fetch(plan_iri) do
        nil ->
          {:error, error(:unknown_plan, %{plan_iri: plan_iri})}

        plan ->
          compile_spec(plan, handlers, opts)
      end
    end
  end

  def compile(plan_iri, handlers, _opts) do
    {:error,
     error(:invalid_compile_arguments, %{
       plan_iri?: is_binary(plan_iri),
       handlers?: is_map(handlers)
     })}
  end

  @doc """
  Compiles a pure-data plan specification after fail-closed validation.

  Options:

    * `:async?` - boolean applied to every compiled step. When omitted, a
      step with a declared `:inverse` (wrapped by the reversible handler)
      defaults to `false`, and a plain step defaults to `true` (Reactor's
      builder default, stated explicitly here).

  A non-keyword `opts`, an unknown option key, or a non-boolean `:async?` is
  refused with reason `:invalid_options`. `compile/3` validates options before
  the plan lookup, so a bad option is reported even for an unknown plan.
  """
  def compile_spec(plan, handlers, opts \\ [])

  def compile_spec(%{iri: plan_iri, steps: steps} = plan, handlers, opts)
      when is_binary(plan_iri) and is_list(steps) and is_map(handlers) do
    with :ok <- validate_opts(opts),
         :ok <- validate_powl(plan),
         :ok <- validate_proper_list(steps),
         :ok <- validate_steps(steps),
         :ok <- validate_predecessors(steps),
         :ok <- validate_handlers(steps, handlers),
         :ok <- validate_inverses(steps, handlers),
         {:ok, ordered_steps} <- topological_order(steps),
         {:ok, reactor} <- Builder.add_input(Builder.new(plan_iri), :input),
         {:ok, reactor} <- add_steps(reactor, ordered_steps, handlers, plan_iri, opts),
         {:ok, reactor} <- add_return(reactor, plan) do
      {:ok, reactor}
    end
  end

  def compile_spec(plan, handlers, _opts) do
    {:error, error(:invalid_plan_spec, %{plan: plan, handlers?: is_map(handlers)})}
  end

  @known_opts [:async?]

  defp validate_opts(opts) when is_list(opts) do
    if Keyword.keyword?(opts) and Keyword.keys(opts) -- @known_opts == [] and
         valid_async_opt?(Keyword.fetch(opts, :async?)) do
      :ok
    else
      {:error, error(:invalid_options, %{opts: opts})}
    end
  end

  defp validate_opts(opts), do: {:error, error(:invalid_options, %{opts: opts})}

  defp valid_async_opt?(:error), do: true
  defp valid_async_opt?({:ok, value}), do: is_boolean(value)

  # POWL admissibility: a candidate that explicitly carries a POWL model
  # (`formalism: :powl`, or a `plan:` key holding a `%POWL.Node{}`/plan map)
  # is verified for separability before structural compilation. A
  # non-separable block refuses with the verifier's typed shape, re-wrapped
  # in the compiler's %Error{} vocabulary (reason preserved, block map in
  # details). Steps-only candidates carry no POWL model and take the
  # structural path unchanged.
  defp validate_powl(%{formalism: :powl} = plan) do
    plan |> POWL.normalize() |> admit_powl(strict?: true)
  end

  defp validate_powl(%{plan: powl_plan} = plan) when is_map(powl_plan) do
    if match?(%POWL.Node{}, powl_plan) do
      admit_powl({:ok, powl_plan}, strict?: false)
    else
      plan |> POWL.normalize() |> admit_powl(strict?: false)
    end
  end

  defp validate_powl(_plan), do: :ok

  defp admit_powl({:ok, node}, _opts) do
    case Verifier.verify(node) do
      :ok ->
        :ok

      {:error, %{reason: reason} = err} ->
        {:error, error(reason, Map.delete(err, :reason))}

      {:error, reason} when is_atom(reason) ->
        {:error, error(reason, %{})}
    end
  end

  defp admit_powl({:error, %{reason: :unsupported_powl_shape}}, strict?: true),
    do: {:error, error(:unsupported_powl_shape, %{})}

  defp admit_powl({:error, %{reason: :unsupported_powl_shape}}, strict?: false), do: :ok

  defp admit_powl({:error, %{reason: reason}}, _opts), do: {:error, error(reason, %{})}

  defp validate_proper_list(steps) do
    if proper_list?(steps) do
      :ok
    else
      {:error, error(:invalid_plan_spec, %{reason: :improper_step_list})}
    end
  end

  defp proper_list?([]), do: true
  defp proper_list?([_ | tail]), do: proper_list?(tail)
  defp proper_list?(_other), do: false

  defp binaries?([]), do: true
  defp binaries?([value | tail]) when is_binary(value), do: binaries?(tail)
  defp binaries?(_other), do: false

  defp validate_steps([]), do: {:error, error(:empty_plan, %{})}

  defp validate_steps(steps) do
    cond do
      not Enum.all?(steps, &valid_step?/1) ->
        {:error, error(:invalid_step_spec, %{steps: Enum.reject(steps, &valid_step?/1)})}

      true ->
        ids = Enum.map(steps, & &1.iri)
        duplicates = ids -- Enum.uniq(ids)

        if duplicates == [] do
          :ok
        else
          {:error, error(:duplicate_steps, %{steps: Enum.uniq(duplicates)})}
        end
    end
  end

  defp valid_step?(%{iri: iri, predecessors: predecessors, inputs: inputs, outputs: outputs})
       when is_binary(iri) and byte_size(iri) > 0 do
    binaries?(predecessors) and binaries?(inputs) and binaries?(outputs)
  end

  defp valid_step?(_step), do: false

  defp validate_predecessors(steps) do
    known = steps |> Enum.map(& &1.iri) |> MapSet.new()

    dangling =
      for step <- steps,
          predecessor <- Enum.uniq(step.predecessors),
          not MapSet.member?(known, predecessor),
          do: {step.iri, predecessor}

    if dangling == [] do
      :ok
    else
      {:error, error(:dangling_predecessors, %{edges: dangling})}
    end
  end

  defp validate_handlers(steps, handlers) do
    missing =
      steps
      |> Enum.map(& &1.iri)
      |> Enum.reject(&Map.has_key?(handlers, &1))
      |> Enum.sort()

    present =
      steps
      |> Enum.map(& &1.iri)
      |> Enum.filter(&Map.has_key?(handlers, &1))

    bypass = present |> Enum.filter(&authorize_bypass?(Map.fetch!(handlers, &1))) |> Enum.sort()

    invalid =
      present
      |> Enum.reject(&valid_handler?(Map.fetch!(handlers, &1)))
      |> Enum.sort()

    cond do
      missing != [] ->
        {:error, error(:missing_handlers, %{steps: missing})}

      bypass != [] ->
        {:error, error(:invalid_handlers, %{steps: bypass, reason: :authorize_bypass_refused})}

      invalid != [] ->
        {:error, error(:invalid_handlers, %{steps: invalid})}

      true ->
        :ok
    end
  end

  # A `DomainAction` handler whose options carry `authorize?` with any value but
  # `true` would bypass Ash policies; refused at compile time (the run-time
  # check in the step stays as the second fence).
  defp authorize_bypass?({AshPPlan.Reactor.Steps.DomainAction, options})
       when is_list(options) do
    proper_list?(options) and Keyword.keyword?(options) and
      Enum.any?(Keyword.get_values(options, :authorize?), &(&1 != true))
  end

  defp authorize_bypass?({AshPPlan.Steps.ReversibleHandler, options})
       when is_list(options) do
    proper_list?(options) and Keyword.keyword?(options) and
      (authorize_bypass?(Keyword.get(options, :forward)) or
         authorize_bypass?(Keyword.get(options, :inverse)))
  end

  defp authorize_bypass?(_handler), do: false

  # A step may declare an optional `:inverse` handler IRI. The inverse must be a
  # non-empty binary not matching any plan step IRI, be supplied in `handlers`,
  # not bypass authorization, and be a valid handler, else the plan is refused
  # before any reactor is built. The empty-list case falls through to the general
  # clause (find_value over [] is :ok), so no shadowed [] clause is defined.
  defp validate_inverses(steps, handlers) when is_list(steps) and is_map(handlers) do
    step_iris = MapSet.new(steps, & &1.iri)

    # Sharing one inverse IRI across steps is lawful: every step gets its own
    # ReversibleHandler wrapper (own step_iri, own arguments), and the inverse
    # is a stateless handler value resolved from `handlers`.
    case Enum.find_value(steps, fn step -> inverse_refusal(step, step_iris, handlers) end) do
      nil -> :ok
      {:error, _} = refusal -> refusal
    end
  end

  defp inverse_refusal(step, step_iris, handlers) do
    inverse_iri = Map.get(step, :inverse)

    cond do
      is_nil(inverse_iri) ->
        nil

      not is_binary(inverse_iri) or inverse_iri == "" or inverse_iri == step.iri ->
        {:error, error(:invalid_inverse, %{step: step.iri, inverse: inverse_iri})}

      inverse_iri in step_iris ->
        {:error, error(:inverse_is_plan_step, %{step: step.iri, inverse: inverse_iri})}

      not Map.has_key?(handlers, inverse_iri) ->
        {:error, error(:missing_inverse_handler, %{step: step.iri, inverse: inverse_iri})}

      authorize_bypass?(Map.fetch!(handlers, inverse_iri)) ->
        {:error,
         error(:invalid_handlers, %{steps: [inverse_iri], reason: :authorize_bypass_refused})}

      not valid_handler?(Map.fetch!(handlers, inverse_iri)) ->
        {:error, error(:invalid_handlers, %{steps: [inverse_iri]})}

      true ->
        nil
    end
  end

  # The same admission Reactor.Builder applies, so the compiler cannot admit a
  # handler the builder would then refuse.
  defp valid_handler?(module) when is_atom(module) do
    Code.ensure_loaded?(module) and Spark.implements_behaviour?(module, Reactor.Step)
  end

  defp valid_handler?({module, options}) when is_atom(module) and is_list(options) do
    proper_list?(options) and Keyword.keyword?(options) and valid_handler?(module)
  end

  defp valid_handler?(_handler), do: false

  defp topological_order(steps) do
    step_by_iri = Map.new(steps, &{&1.iri, &1})

    indegrees =
      Map.new(steps, fn step ->
        {step.iri, step.predecessors |> Enum.uniq() |> length()}
      end)

    dependents =
      Enum.reduce(steps, %{}, fn step, acc ->
        Enum.reduce(Enum.uniq(step.predecessors), acc, fn predecessor, acc ->
          case Map.fetch(acc, predecessor) do
            :error -> Map.put(acc, predecessor, [step.iri])
            {:ok, irises} -> Map.put(acc, predecessor, [step.iri | irises])
          end
        end)
      end)

    roots =
      indegrees
      |> Enum.filter(fn {_iri, degree} -> degree == 0 end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    {order, _indegrees} = walk_topology(roots, indegrees, dependents, [])

    if length(order) == length(steps) do
      {:ok, Enum.map(order, &Map.fetch!(step_by_iri, &1))}
    else
      cyclic = Map.keys(step_by_iri) -- order
      {:error, error(:cyclic_plan, %{steps: Enum.sort(cyclic)})}
    end
  end

  defp walk_topology([], indegrees, _dependents, order),
    do: {Enum.reverse(order), indegrees}

  defp walk_topology([iri | rest], indegrees, dependents, order) do
    {indegrees, newly_ready} =
      dependents
      |> Map.get(iri, [])
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.reduce({indegrees, []}, fn dependent, {indegrees, ready} ->
        degree = Map.fetch!(indegrees, dependent) - 1
        indegrees = Map.put(indegrees, dependent, degree)
        ready = if degree == 0, do: [dependent | ready], else: ready
        {indegrees, ready}
      end)

    walk_topology(Enum.sort(rest ++ newly_ready), indegrees, dependents, [iri | order])
  end

  defp add_steps(reactor, steps, handlers, plan_iri, opts) do
    Enum.reduce_while(steps, {:ok, reactor}, fn step, {:ok, reactor} ->
      case add_step(reactor, step, handlers, plan_iri, opts) do
        {:ok, reactor} -> {:cont, {:ok, reactor}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp add_step(reactor, step, handlers, plan_iri, opts) do
    predecessors = step.predecessors |> Enum.uniq() |> Enum.sort()

    with {:ok, predecessor_pairs} <- bind_predecessors(step, predecessors) do
      arguments =
        [{:input, {:input, :input}}] ++
          Enum.map(predecessor_pairs, fn {argument_name, predecessor} ->
            Argument.from_result(argument_name, predecessor)
          end)

      context = %{
        ash_pplan: %{
          plan_iri: plan_iri,
          step_iri: step.iri,
          input_variables: step.inputs,
          output_variables: step.outputs,
          predecessors: predecessors,
          predecessor_arguments:
            Map.new(predecessor_pairs, fn {argument_name, predecessor} ->
              {predecessor, argument_name}
            end)
        }
      }

      # A step-name ref instead of Reactor's default `make_ref/0` keeps the
      # compiled Reactor free of runtime-only identities, so a halted run can
      # be captured as a durable continuation.
      {impl, step_opts} = step_implementation(step, handlers, opts)

      case Builder.add_step(
             reactor,
             step.iri,
             impl,
             arguments,
             [context: context, ref: :step_name] ++ step_opts
           ) do
        {:ok, reactor} ->
          {:ok, reactor}

        {:error, reason} ->
          {:error, error(:reactor_builder_error, %{step: step.iri, reason: inspect(reason)})}
      end
    end
  end

  # A declared inverse wraps the forward handler and defaults to async?: false;
  # a plain step keeps the caller's handler and defaults to async?: true (the
  # Reactor builder default, made explicit). An `:async?` option overrides both.
  defp step_implementation(step, handlers, opts) do
    forward = Map.fetch!(handlers, step.iri)

    case Map.get(step, :inverse) do
      nil ->
        {forward, [async?: Keyword.get(opts, :async?, true)]}

      inverse_iri ->
        {{AshPPlan.Steps.ReversibleHandler,
          forward: forward, inverse: Map.fetch!(handlers, inverse_iri), step_iri: step.iri},
         [async?: Keyword.get(opts, :async?, false)]}
    end
  end

  defp bind_predecessors(_step, predecessors)
       when length(predecessors) <= length(@predecessor_argument_names) do
    {:ok, Enum.zip(@predecessor_argument_names, predecessors)}
  end

  defp bind_predecessors(step, predecessors) do
    {:error,
     error(:too_many_predecessors, %{
       step: step.iri,
       count: length(predecessors),
       maximum: length(@predecessor_argument_names)
     })}
  end

  defp add_return(reactor, %{steps: steps}) do
    depended_on =
      steps
      |> Enum.flat_map(& &1.predecessors)
      |> MapSet.new()

    terminals =
      steps
      |> Enum.map(& &1.iri)
      |> Enum.reject(&MapSet.member?(depended_on, &1))
      |> Enum.sort()

    case terminals do
      [terminal] ->
        wrap_builder(Builder.return(reactor, terminal), :return_error, %{terminal: terminal})

      terminals when length(terminals) <= length(@terminal_argument_names) ->
        terminal_pairs = Enum.zip(@terminal_argument_names, terminals)

        arguments =
          Enum.map(terminal_pairs, fn {argument_name, terminal} ->
            Argument.from_result(argument_name, terminal)
          end)

        with {:ok, reactor} <-
               wrap_builder(
                 Builder.add_step(
                   reactor,
                   @return_step,
                   {ReturnTerminals, terminals: terminal_pairs},
                   arguments,
                   async?: false,
                   ref: :step_name
                 ),
                 :return_collector_error,
                 %{terminals: terminals}
               ),
             {:ok, reactor} <-
               wrap_builder(
                 Builder.return(reactor, @return_step),
                 :return_error,
                 %{terminal: @return_step}
               ) do
          {:ok, reactor}
        end

      terminals ->
        {:error,
         error(:too_many_terminal_steps, %{
           count: length(terminals),
           maximum: length(@terminal_argument_names)
         })}
    end
  end

  defp wrap_builder({:ok, reactor}, _reason, _details), do: {:ok, reactor}

  defp wrap_builder({:error, reason}, error_reason, details) do
    {:error, error(error_reason, Map.put(details, :reason, inspect(reason)))}
  end

  defp error(reason, details), do: %Error{reason: reason, details: details}
end
