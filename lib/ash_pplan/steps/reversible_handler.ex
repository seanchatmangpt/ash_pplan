defmodule AshPPlan.Steps.ReversibleHandler do
  @moduledoc """
  Reactor step pairing a forward handler with an optional inverse.

  Options:

    * `:forward` (required) - handler invoked by `run/3`
    * `:inverse` - handler invoked by `undo/4`; `nil` or absent fails closed
    * `:retry_predicate` - 1-arity fun over the failure reason; `true` => `:retry`
    * `:step_iri` - identifier carried in the `:missing_undo_handler` refusal

  A handler is one of:

    * `fun/2` called as `fun.(arguments, context)`
    * `{mod, fun}` called as `mod.fun(arguments, context)`
    * a module implementing `Reactor.Step`, called as `mod.run(arguments, context, [])`
    * `{mod, opts}` (keyword `opts`) for such a module, `mod.run(arguments, context, opts)`

  Additional option: `:max_retries` - non-negative integer; `:retry` is returned only
  while `context.current_try < max_retries`.

  `:__forward_result__` is injected into the arguments of every inverse invocation that
  goes through `fun/2`, `{mod, fun}`, or a module's `run/3`; it is removed only for
  `Reactor.Step` modules exporting `undo/4` (they receive the value as first argument).
  Undo never returns `:ok` when no inverse is configured, returns
  `{:error, {:undo_raised, exception}}` if the inverse raises, and a nil/unsupported
  handler yields `{:error, {:invalid_handler, handler}}`. `can?(step, :undo)` is true
  only when a non-nil `:inverse` option is present.
  """
  use Reactor.Step

  @forward_key :__forward_result__

  @impl true
  def run(arguments, context, options) do
    invoke(Keyword.fetch!(options, :forward), arguments, context)
  end

  # Capability contract (Reactor.Step.can?/2): the default `can?/2` is
  # `function_exported?(__MODULE__, capability, 4)`, which is always true for :undo
  # here because `undo/4` is defined. Choice: `:undo` is true only when the step's
  # options carry a non-nil `:inverse` (no delegation to the forward module, since an
  # absent inverse makes `undo/4` fail closed anyway). `:compensate` stays true.
  @impl true
  def can?(%{impl: {_mod, options}}, :undo) when is_list(options),
    do: valid_handler?(Keyword.get(options, :inverse))

  def can?(_step, :undo), do: false
  def can?(_step, :compensate), do: true
  def can?(_step, _capability), do: false

  defp valid_handler?(h) when is_function(h, 2), do: true

  defp valid_handler?({mod, opts})
       when is_atom(mod) and not is_boolean(mod) and not is_nil(mod) and is_list(opts),
       do: true

  defp valid_handler?({mod, fun})
       when is_atom(mod) and not is_boolean(mod) and not is_nil(mod) and is_atom(fun),
       do: true

  defp valid_handler?(mod) when is_atom(mod) and not is_boolean(mod) and not is_nil(mod), do: true
  defp valid_handler?(_), do: false

  # Retry bound: `:retry` is returned only while `context.current_try` (injected by
  # Reactor's step runner, 0 on first attempt) is below the optional `:max_retries`
  # option. Without `:max_retries`, the step's own `max_retries` (enforced by Reactor)
  # is the only bound.
  @impl true
  def compensate(reason, _arguments, context, options) do
    case Keyword.get(options, :retry_predicate) do
      pred when is_function(pred, 1) ->
        if pred.(reason) == true and retries_allowed?(context, options), do: :retry, else: :ok

      _ ->
        :ok
    end
  end

  defp retries_allowed?(context, options) do
    case Keyword.fetch(options, :max_retries) do
      :error ->
        true

      {:ok, nil} ->
        true

      {:ok, max} when is_integer(max) and max >= 0 ->
        current = if is_map(context), do: Map.get(context, :current_try, 0), else: 0
        is_integer(current) and current < max

      {:ok, _invalid} ->
        false
    end
  end

  @impl true
  def undo(value, arguments, context, options) do
    case Keyword.get(options, :inverse) do
      nil ->
        {:error, {:missing_undo_handler, Keyword.get(options, :step_iri)}}

      inverse ->
        try do
          inverse
          |> invoke_inverse(Map.put(arguments, @forward_key, value), context, value)
          |> normalize_undo()
        rescue
          exception -> {:error, {:undo_raised, exception}}
        end
    end
  end

  defp invoke(handler, _arguments, _context) when is_boolean(handler) or is_nil(handler),
    do: {:error, {:invalid_handler, handler}}

  defp invoke(handler, arguments, context) when is_function(handler, 2),
    do: handler.(arguments, context)

  defp invoke({mod, opts}, arguments, context)
       when is_atom(mod) and not is_boolean(mod) and not is_nil(mod) and is_list(opts),
       do: mod.run(arguments, context, opts)

  defp invoke({mod, fun}, arguments, context)
       when is_atom(mod) and not is_boolean(mod) and not is_nil(mod) and is_atom(fun),
       do: apply(mod, fun, [arguments, context])

  defp invoke(mod, arguments, context) when is_atom(mod),
    do: mod.run(arguments, context, [])

  defp invoke(handler, _arguments, _context), do: {:error, {:invalid_handler, handler}}

  defp invoke_inverse(handler, arguments, context, value) do
    case step_module(handler) do
      {mod, opts} ->
        Code.ensure_loaded(mod)

        if function_exported?(mod, :undo, 4),
          do: mod.undo(value, Map.delete(arguments, @forward_key), context, opts),
          else: mod.run(arguments, context, opts)

      nil ->
        invoke(handler, arguments, context)
    end
  end

  defp step_module({mod, opts})
       when is_atom(mod) and not is_boolean(mod) and not is_nil(mod) and is_list(opts),
       do: {mod, opts}

  defp step_module(mod) when is_atom(mod) and not is_boolean(mod) and not is_nil(mod),
    do: {mod, []}

  defp step_module(_), do: nil

  defp normalize_undo(:ok), do: :ok
  defp normalize_undo({:ok, _}), do: :ok
  defp normalize_undo({:error, _} = error), do: error
  defp normalize_undo({:retry, reason}), do: {:error, {:undo_retry_unsupported, reason}}
  defp normalize_undo(:retry), do: {:error, {:undo_retry_unsupported, nil}}
  defp normalize_undo(other), do: {:error, {:invalid_undo_result, other}}
end
