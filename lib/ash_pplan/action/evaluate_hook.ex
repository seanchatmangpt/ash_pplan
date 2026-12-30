defmodule AshPPlan.Action.EvaluateHook do
  @moduledoc """
  Ash generic-action implementation for evaluating a registered Knowledge Hook
  (`lib/ash_pplan/hooks/pipeline.ex`).

  This is the preferred downstream boundary for the Knowledge Hook control plane
  (the P1-12 seam): Ash performs action validation, policy authorization and
  actor/tenant setup before this implementation runs; this module then delegates
  to `AshPPlan.Hooks.Pipeline.dispatch/3` (or `evaluate/3`) and returns the
  three-valued verdict as construction. It never actuates: refusals and
  enforcement payloads stay data, per the SELECT / CONSTRUCT / DO fence
  (`AGENTS.md` in this repository).

  ## Options (`run {AshPPlan.Action.EvaluateHook, opts}`)

    * `:hooks` - required map of hook id to hook definition. Every selected entry
      re-passes `AshPPlan.Hooks.Pipeline.register_hook/1` on each call, so an
      invalid definition is a typed refusal even when listed. A caller-supplied
      `:hook` argument is refused (`:hook_argument_refused`): an action argument
      would let an API caller choose hook definitions, mirroring the
      `AshPPlan.Action.Run` `:handlers` law.
    * `:last_epoch` - required non-negative integer owned by the host's replay
      state. There is no default: a silent default would defeat the replay window
      (`0xE201`) at the authorized boundary.
    * `:entry` - `:dispatch` (default) delegates to `dispatch/3`; `:evaluate`
      delegates to `evaluate/3`.
    * `manifest_path` / `:root` - optional server-fixed passthrough for fixture
      roots. `:verify_manifest` is never configurable here: pipeline law keeps it
      on, and skipping it refuses `:manifest_verification_required`.

  Arguments: `:hook_id` + `:candidate` (map). Candidate keys are those of
  `AshPPlan.Hooks.Pipeline.evaluate/3` (`:epoch`, `:queue_bytes`, `:ring0_verdict`,
  `:profile`, `:primitives`, `:receipt`, `:delta`, `:enforcement`).

  Verdict-level refusal codes surface as `{:refuse, %{code: ...}}` data, not
  exceptions. The typed `Refusal` (Splode class `:invalid`) is reserved for
  action-contract violations (missing args, hook outside the allowlist,
  caller-supplied hook argument, invalid option shapes, invalid hook definition).
  """

  use Ash.Resource.Actions.Implementation

  alias AshPPlan.Hooks.Pipeline

  defmodule Refusal do
    @moduledoc """
    Typed refusal (Splode class `{:invalid}`) returned by `AshPPlan.Action.EvaluateHook`.
    """

    use Splode.Error, fields: [:reason, details: %{}], class: :invalid

    @impl true
    def message(%{reason: reason, details: details}) do
      "ash_pplan action refused #{reason}: #{inspect(details)}"
    end
  end

  @impl true
  def run(action_input, opts, _context) when is_map(action_input) and is_list(opts) do
    with {:ok, config} <- config(opts),
         {:ok, hook_id} <- fetch_argument(action_input.arguments, :hook_id),
         :ok <- refuse_caller_arguments(action_input.arguments),
         {:ok, candidate} <- fetch_argument(action_input.arguments, :candidate),
         :ok <- validate_candidate(candidate),
         :ok <- validate_hook_id(hook_id, config.hooks),
         {:ok, hook} <- registered_hook(hook_id, config.hooks) do
      passthrough =
        opts
        |> Keyword.take([:manifest_path, :root])
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)

      pipeline_opts =
        [last_epoch: config.last_epoch, verify_manifest: true]
        |> Keyword.merge(passthrough)

      config.entry
      |> run_pipeline(hook, candidate, pipeline_opts)
      |> admit()
    end
  end

  # Typed-refusal law: a direct invocation with a malformed input/opts shape is a
  # typed refusal, never a FunctionClauseError (AshPPlan.Action.Run precedent).
  def run(_action_input, _opts, _context), do: refuse(:invalid_action_invocation, %{})

  defp run_pipeline(:dispatch, hook, candidate, opts),
    do: Pipeline.dispatch(hook, candidate, opts)

  defp run_pipeline(:evaluate, hook, candidate, opts),
    do: Pipeline.evaluate(hook, candidate, opts)

  # Verdicts are data: the single admit/1 clause returns the pipeline's
  # {verdict, detail} outcome as {:ok, ...} construction; nothing is actuated.
  defp admit({verdict, detail}) when verdict in [:admit, :partial, :refuse],
    do: {:ok, %{verdict: verdict, detail: detail}}

  defp config(opts) do
    hooks = Keyword.get(opts, :hooks)
    last_epoch = Keyword.get(opts, :last_epoch)
    entry = Keyword.get(opts, :entry, :dispatch)
    manifest_path = Keyword.get(opts, :manifest_path)
    root = Keyword.get(opts, :root)

    cond do
      not (is_map(hooks) and hooks != %{} and
               Enum.all?(hooks, fn {id, hook} -> is_binary(id) and is_map(hook) end)) ->
        refuse(:invalid_action_options, %{option: :hooks})

      not (is_integer(last_epoch) and last_epoch >= 0) ->
        refuse(:invalid_action_options, %{option: :last_epoch})

      entry not in [:evaluate, :dispatch] ->
        refuse(:invalid_action_options, %{option: :entry})

      Keyword.has_key?(opts, :verify_manifest) and Keyword.get(opts, :verify_manifest) != true ->
        refuse(:manifest_verification_required, %{option: :verify_manifest})

      not (is_nil(manifest_path) or is_binary(manifest_path)) ->
        refuse(:invalid_action_options, %{option: :manifest_path})

      not (is_nil(root) or is_binary(root)) ->
        refuse(:invalid_action_options, %{option: :root})

      true ->
        {:ok, %{hooks: hooks, last_epoch: last_epoch, entry: entry}}
    end
  end

  defp validate_candidate(candidate) when is_map(candidate), do: :ok

  defp validate_candidate(_candidate),
    do: refuse(:invalid_action_arguments, %{argument: :candidate})

  # Server-fixed allowlist law (Action.Run :handlers precedent): a hook_id outside
  # the configured map refuses; a non-binary id is a malformed-argument refusal.
  defp validate_hook_id(hook_id, hooks) when is_binary(hook_id) do
    if Map.has_key?(hooks, hook_id), do: :ok, else: refuse(:hook_not_allowed, %{hook_id: hook_id})
  end

  defp validate_hook_id(_hook_id, _hooks),
    do: refuse(:invalid_action_arguments, %{argument: :hook_id})

  # Defense in depth: a caller-chosen hook definition or a caller-chosen
  # verify_manifest would bypass the server-fixed surface; both refuse.
  defp refuse_caller_arguments(arguments) when is_map(arguments) do
    cond do
      Map.has_key?(arguments, :hook) -> refuse(:hook_argument_refused, %{})
      Map.has_key?(arguments, :verify_manifest) -> refuse(:verify_manifest_argument_refused, %{})
      true -> :ok
    end
  end

  # Every dispatch re-passes register_hook/1: an allowlisted but invalid definition
  # is a typed refusal, and the registration checks (closed IRI allowlist, Ring 0
  # engine allowlist, quarantine-input fence, tick bound, mode, UI floors) run on
  # the authorized path, not only in the court fixtures.
  defp registered_hook(hook_id, hooks) do
    case Pipeline.register_hook(Map.fetch!(hooks, hook_id)) do
      {:ok, hook} -> {:ok, hook}
      {:error, reason} -> refuse(:invalid_hook_definition, %{hook_id: hook_id, reason: reason})
    end
  end

  defp fetch_argument(arguments, name) when is_map(arguments) do
    case Map.fetch(arguments, name) do
      {:ok, value} -> {:ok, value}
      :error -> refuse(:missing_action_argument, %{argument: name})
    end
  end

  defp fetch_argument(_arguments, name) do
    refuse(:invalid_action_arguments, %{argument: name})
  end

  defp refuse(reason, details), do: {:error, Refusal.exception(reason: reason, details: details)}
end
