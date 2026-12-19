defmodule AshPPlan.Reactor.Steps.DomainAction do
  @moduledoc """
  Reactor step running one Ash action against a resource.

  Options: `:resource`, `:action` (atom), `:kind` (`:create | :read | :update |
  :destroy | :action`), `:authorize?` (only `true`; any other value is refused with
  `{:authorize_bypass_refused, value}`), `:tenant`.
  Arguments: `:input` (map, default `%{}`), `:record` (required for
  update/destroy), `:actor`, `:tenant`. Caller `:actor` and `:tenant` also
  propagate from the Reactor `context` when not overridden in `arguments`.
  The action's own policies decide authorization; this step never bypasses them.
  """
  use Reactor.Step

  @impl true
  def run(arguments, context, options) do
    with :ok <- check_authorize(options),
         :ok <- AshPPlan.Reactor.Durable.StatutoryGate.admit(arguments, context, options) do
      run_gated(arguments, context, options)
    end
  end

  # Only `true` (or absent) is lawful; any other value (including duplicate keys) would bypass Ash policies.
  defp check_authorize(options) do
    case options |> Keyword.get_values(:authorize?) |> Enum.reject(&(&1 === true)) do
      [] -> :ok
      [other | _] -> {:error, {:authorize_bypass_refused, other}}
    end
  end

  defp run_gated(arguments, context, options) do
    resource = Keyword.fetch!(options, :resource)
    action = Keyword.fetch!(options, :action)
    kind = Keyword.fetch!(options, :kind)
    input = map_get(arguments, :input) || %{}
    actor = resolve_identity_key(arguments, context, options, :actor)
    tenant = resolve_identity_key(arguments, context, options, :tenant)

    opts =
      [actor: actor, authorize?: true]
      |> maybe_put(:tenant, tenant)

    do_run(kind, resource, action, input, map_get(arguments, :record), opts)
  end

  defp do_run(:create, resource, action, input, _record, opts) do
    resource |> Ash.Changeset.for_create(action, input, opts) |> Ash.create(opts)
  end

  defp do_run(:read, resource, action, input, _record, opts) do
    resource |> Ash.Query.for_read(action, input, opts) |> Ash.read(opts)
  end

  defp do_run(:update, resource, action, input, record, opts)
       when is_struct(record) and record.__struct__ == resource do
    record |> Ash.Changeset.for_update(action, input, opts) |> Ash.update(opts)
  end

  defp do_run(:destroy, resource, action, input, record, opts)
       when is_struct(record) and record.__struct__ == resource do
    record
    |> Ash.Changeset.for_destroy(action, input, opts)
    |> Ash.destroy([return_destroyed?: true] ++ opts)
  end

  defp do_run(kind, resource, _action, _input, record, _opts)
       when kind in [:update, :destroy] and not is_nil(record) do
    got = if is_struct(record), do: record.__struct__, else: record
    {:error, {:resource_mismatch, %{kind: kind, expected: resource, got: got}}}
  end

  defp do_run(:action, resource, action, input, _record, opts) do
    resource
    |> Ash.ActionInput.for_action(action, input, opts)
    |> Ash.run_action(opts)
    |> case do
      :ok -> {:ok, :ok}
      other -> other
    end
  end

  defp do_run(kind, _resource, _action, _input, _record, _opts) do
    {:error, %{reason: :invalid_domain_step, kind: kind}}
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  defp map_get(map, key) when is_map(map), do: Map.get(map, key)
  defp map_get(_other, _key), do: nil

  defp resolve_identity_key(arguments, context, options, key) do
    cond do
      is_map(arguments) and Map.has_key?(arguments, key) -> Map.get(arguments, key)
      is_map(context) and Map.has_key?(context, key) -> Map.get(context, key)
      true -> Keyword.get(options, key)
    end
  end
end
