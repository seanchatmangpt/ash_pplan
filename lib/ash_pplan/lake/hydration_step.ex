defmodule AshPPlan.Lake.HydrationStep do
  @moduledoc """
  Non-blocking, timeout-bounded Stage 2 (immutable SELECT-only QLever lake) to
  Stage 1 (GraphLaw/Ash kernel) hydration step.

  Isolates Stage 1's hot path from Stage 2 analytical latency and faults by:

  1. **Refusing unbounded slices** before any Stage 2 I/O occurs (`max_ids` and
     `max_bytes` must be positive integers within hard Stage 1 working-set
     ceilings).
  2. **Refusing mutating queries** fail-closed (Stage 2 is strictly SELECT-only).
  3. **Executing Stage 2 fetches in an unlinked, monitored worker process** so
     Stage 2 crashes or hangs never take down or stall the Stage 1 caller.
  4. **Enforcing a hard `timeout_ms` ceiling** (killing the Stage 2 worker on
     timeout) so Stage 1's p99.9 latency ceiling is preserved.
  5. **Validating returned payloads** against the requested slice bounds and
     wrapping hydrated data as a zero-authority `:candidate` envelope
     (`standing: :candidate`, `authority: :none`) with a canonical SHA-256
     digest.
  """

  use Reactor.Step

  @default_timeout_ms 50
  @max_timeout_ms 5_000

  @default_max_ids 1_000
  @max_slice_ids 10_000

  # Aligned with Stage 1's 16 MiB ABI request bound (AshGraphLaw.ABI)
  @default_max_bytes 1_048_576
  @max_slice_bytes 16 * 1024 * 1024

  @mutating_sparql_regex ~r/\b(INSERT|DELETE|LOAD|CLEAR|DROP|CREATE|COPY|MOVE|ADD|CONSTRUCT)\b/i

  @type refusal_reason ::
          :unbounded_slice
          | :slice_limit_exceeded
          | :invalid_timeout
          | :mutating_query_forbidden
          | :authority_wall_refused
          | :missing_fetcher
          | :hydration_timeout
          | :stage2_worker_crashed
          | :payload_exceeds_slice_bound
          | :stage2_fetch_error

  @type refusal :: {:refused, refusal_reason(), map()}

  @type hydrated_envelope :: %{
          standing: :candidate,
          authority: :none,
          stage: :stage2_hydrated,
          consequence: :observe,
          hydrated: boolean(),
          degraded: boolean(),
          items: list(),
          count: non_neg_integer(),
          byte_size: non_neg_integer(),
          sha256: String.t() | nil,
          elapsed_us: non_neg_integer(),
          slice: %{max_ids: pos_integer(), max_bytes: pos_integer()}
        }

  @doc """
  Returns the hard working-set and latency ceilings enforced by this step.
  """
  @spec limits() :: map()
  def limits do
    %{
      default_timeout_ms: @default_timeout_ms,
      max_timeout_ms: @max_timeout_ms,
      default_max_ids: @default_max_ids,
      max_slice_ids: @max_slice_ids,
      default_max_bytes: @default_max_bytes,
      max_slice_bytes: @max_slice_bytes
    }
  end

  @impl Reactor.Step
  def run(arguments, _context, options) do
    hydrate(arguments, options)
  end

  @doc """
  Executes a bounded, isolated Stage 2 -> Stage 1 hydration.

  ## Arguments (map)
  - `:query` (optional `String.t()`) — SPARQL query; must be SELECT-only.
  - `:slice` (optional `map()`) — `%{max_ids: pos_integer(), max_bytes: pos_integer()}`.
    May also be passed via `options` or top-level `:max_ids` / `:max_bytes`.

  ## Options (keyword list)
  - `:fetcher` (required) — `fun/1` or `{module, function, extra_args}` invoked
    inside the isolated Stage 2 worker with the normalized request map. Must
    return `{:ok, list}` or `{:error, reason}`.
  - `:timeout_ms` (optional, default `#{@default_timeout_ms}`) — hard timeout
    in milliseconds (`1..#{@max_timeout_ms}`).
  - `:max_ids` (optional, default `#{@default_max_ids}`) — max IDs/records
    (`1..#{@max_slice_ids}`). Explicitly passing `nil` or `:unbounded` is refused.
  - `:max_bytes` (optional, default `#{@default_max_bytes}`) — max payload size
    in bytes (`1..#{@max_slice_bytes}`). Explicitly passing `nil` or `:unbounded`
    is refused.
  - `:on_timeout` (optional, default `:error`) — `:error` returns
    `{:error, {:refused, :hydration_timeout, details}}`; `:degrade` returns a
    non-blocking degraded `:candidate` envelope (`hydrated: false, degraded: true`)
    so Stage 1 hot paths can proceed without Stage 2 enrichment.
  """
  @spec hydrate(map(), keyword()) :: {:ok, hydrated_envelope()} | {:error, refusal()}
  def hydrate(arguments, options \\ []) when is_map(arguments) and is_list(options) do
    started_us = System.monotonic_time(:microsecond)

    with {:ok, slice} <- validate_slice(arguments, options),
         {:ok, timeout_ms} <- validate_timeout(arguments, options),
         {:ok, query} <- validate_query(arguments),
         {:ok, _wall_decision} <- authorize_stage2_wall(arguments, options),
         {:ok, fetcher} <- validate_fetcher(arguments, options) do
      request = %{
        query: query,
        slice: slice,
        timeout_ms: timeout_ms
      }

      on_timeout = Keyword.get(options, :on_timeout, :error)
      execute_isolated(fetcher, request, slice, timeout_ms, on_timeout, started_us)
    end
  end

  # ---------------------------------------------------------------------------
  # Admission / Validation (Fail-Closed before touching Stage 2)
  # ---------------------------------------------------------------------------

  defp validate_slice(arguments, options) do
    slice_arg = Map.get(arguments, :slice, %{})

    raw_max_ids =
      cond do
        is_map(slice_arg) and Map.has_key?(slice_arg, :max_ids) -> Map.get(slice_arg, :max_ids)
        Map.has_key?(arguments, :max_ids) -> Map.get(arguments, :max_ids)
        Keyword.has_key?(options, :max_ids) -> Keyword.get(options, :max_ids)
        true -> @default_max_ids
      end

    raw_max_bytes =
      cond do
        is_map(slice_arg) and Map.has_key?(slice_arg, :max_bytes) ->
          Map.get(slice_arg, :max_bytes)

        Map.has_key?(arguments, :max_bytes) ->
          Map.get(arguments, :max_bytes)

        Keyword.has_key?(options, :max_bytes) ->
          Keyword.get(options, :max_bytes)

        true ->
          @default_max_bytes
      end

    with {:ok, max_ids} <- validate_bound(:max_ids, raw_max_ids, @max_slice_ids),
         {:ok, max_bytes} <- validate_bound(:max_bytes, raw_max_bytes, @max_slice_bytes) do
      {:ok, %{max_ids: max_ids, max_bytes: max_bytes}}
    end
  end

  defp validate_bound(field, value, _ceiling)
       when value in [nil, :unbounded, :infinity] do
    refuse(:unbounded_slice, %{field: field, value: value}, :mu_on_O)
  end

  defp validate_bound(field, value, _ceiling) when not is_integer(value) or value <= 0 do
    refuse(:unbounded_slice, %{field: field, value: value}, :mu_on_O)
  end

  defp validate_bound(field, value, ceiling) when value > ceiling do
    refuse(:slice_limit_exceeded, %{field: field, value: value, ceiling: ceiling}, :mu_on_O)
  end

  defp validate_bound(_field, value, _ceiling), do: {:ok, value}

  defp validate_timeout(arguments, options) do
    raw =
      cond do
        Map.has_key?(arguments, :timeout_ms) -> Map.get(arguments, :timeout_ms)
        Keyword.has_key?(options, :timeout_ms) -> Keyword.get(options, :timeout_ms)
        true -> @default_timeout_ms
      end

    cond do
      is_integer(raw) and raw > 0 and raw <= @max_timeout_ms ->
        {:ok, raw}

      true ->
        refuse(:invalid_timeout, %{timeout_ms: raw, max_timeout_ms: @max_timeout_ms}, :mu_on_O)
    end
  end

  defp validate_query(arguments) do
    case Map.get(arguments, :query) do
      nil ->
        {:ok, nil}

      query when is_binary(query) ->
        if Regex.match?(@mutating_sparql_regex, query) do
          refuse(:mutating_query_forbidden, %{query: query}, :R_missing_authority)
        else
          {:ok, query}
        end

      other ->
        refuse(:mutating_query_forbidden, %{query: other}, :R_missing_authority)
    end
  end

  defp authorize_stage2_wall(arguments, options) do
    wall =
      Keyword.get(options, :authority_wall) ||
        Map.get(arguments, :authority_wall) ||
        Application.get_env(:ash_pplan, :authority_wall)

    operation =
      Keyword.get(options, :operation) ||
        Map.get(arguments, :operation, :select)

    case wall do
      nil ->
        if operation in [:select, :slice] do
          {:ok,
           %{
             stage: :stage2,
             operation: operation,
             standing: :candidate,
             authority: :none,
             consequence: :observe
           }}
        else
          refuse(
            :authority_wall_refused,
            %{operation: operation, allowed: [:select, :slice]},
            :R_missing_authority
          )
        end

      fun when is_function(fun, 2) ->
        normalize_wall_result(fun.(:stage2, operation), operation)

      fun when is_function(fun, 3) ->
        normalize_wall_result(fun.(:stage2, operation, options), operation)

      mod when is_atom(mod) ->
        normalize_wall_result(mod.authorize(:stage2, operation, options), operation)

      invalid ->
        refuse(:authority_wall_refused, %{authority_wall: invalid}, :R_missing_authority)
    end
  end

  defp normalize_wall_result({:ok, decision}, _operation), do: {:ok, decision}

  defp normalize_wall_result({:error, %{detail: %{broken_term: bt}} = wall_refusal}, operation) do
    refuse(:authority_wall_refused, %{operation: operation, wall_refusal: wall_refusal}, bt)
  end

  defp normalize_wall_result({:error, wall_refusal}, operation) do
    refuse(
      :authority_wall_refused,
      %{operation: operation, wall_refusal: wall_refusal},
      :R_missing_authority
    )
  end

  defp validate_fetcher(arguments, options) do
    fetcher = Keyword.get(options, :fetcher) || Map.get(arguments, :fetcher)

    case fetcher do
      fun when is_function(fun, 1) -> {:ok, fun}
      {m, f, extra} when is_atom(m) and is_atom(f) and is_list(extra) -> {:ok, {m, f, extra}}
      _ -> refuse(:missing_fetcher, %{}, :mu_on_O)
    end
  end

  defp refuse(reason, details, broken_term) when is_map(details) do
    normalized =
      details
      |> Map.put_new(:stage, :stage2)
      |> Map.put_new(:broken_term, broken_term)

    {:error, {:refused, reason, normalized}}
  end

  # ---------------------------------------------------------------------------
  # Isolated, Timeout-Bounded Stage 2 Execution
  # ---------------------------------------------------------------------------

  defp execute_isolated(fetcher, request, slice, timeout_ms, on_timeout, started_us) do
    caller = self()
    tag = make_ref()

    {pid, monitor_ref} =
      spawn_monitor(fn ->
        result = invoke_fetcher(fetcher, request)
        send(caller, {tag, result})
      end)

    receive do
      {^tag, {:ok, items}} when is_list(items) ->
        Process.demonitor(monitor_ref, [:flush])
        validate_and_wrap_payload(items, slice, started_us)

      {^tag, {:error, reason}} ->
        Process.demonitor(monitor_ref, [:flush])
        refuse(:stage2_fetch_error, %{reason: reason}, :R_missing_consequence)

      {^tag, other} ->
        Process.demonitor(monitor_ref, [:flush])
        refuse(:stage2_fetch_error, %{unexpected_return: other}, :R_missing_consequence)

      {:DOWN, ^monitor_ref, :process, ^pid, reason} ->
        refuse(:stage2_worker_crashed, %{reason: reason}, :R_missing_consequence)
    after
      timeout_ms ->
        Process.exit(pid, :kill)
        Process.demonitor(monitor_ref, [:flush])
        flush_late_messages(tag)
        elapsed_us = System.monotonic_time(:microsecond) - started_us

        case on_timeout do
          :degrade ->
            {:ok,
             %{
               standing: :candidate,
               authority: :none,
               stage: :stage2_hydrated,
               consequence: :observe,
               hydrated: false,
               degraded: true,
               items: [],
               count: 0,
               byte_size: 0,
               sha256: nil,
               elapsed_us: elapsed_us,
               slice: slice
             }}

          _ ->
            refuse(
              :hydration_timeout,
              %{timeout_ms: timeout_ms, elapsed_us: elapsed_us},
              :R_missing_consequence
            )
        end
    end
  end

  defp invoke_fetcher(fun, request) when is_function(fun, 1), do: fun.(request)
  defp invoke_fetcher({m, f, extra}, request), do: apply(m, f, [request | extra])

  defp flush_late_messages(tag) do
    receive do
      {^tag, _} -> flush_late_messages(tag)
    after
      0 -> :ok
    end
  end

  defp validate_and_wrap_payload(
         items,
         %{max_ids: max_ids, max_bytes: max_bytes} = slice,
         started_us
       ) do
    count = length(items)
    encoded = :erlang.term_to_binary(items)
    bytes = byte_size(encoded)
    elapsed_us = System.monotonic_time(:microsecond) - started_us

    cond do
      count > max_ids ->
        refuse(
          :payload_exceeds_slice_bound,
          %{field: :max_ids, count: count, max_ids: max_ids},
          :mu_on_O
        )

      bytes > max_bytes ->
        refuse(
          :payload_exceeds_slice_bound,
          %{field: :max_bytes, byte_size: bytes, max_bytes: max_bytes},
          :mu_on_O
        )

      true ->
        digest = :crypto.hash(:sha256, encoded) |> Base.encode16(case: :lower)

        {:ok,
         %{
           standing: :candidate,
           authority: :none,
           stage: :stage2_hydrated,
           consequence: :observe,
           hydrated: true,
           degraded: false,
           items: items,
           count: count,
           byte_size: bytes,
           sha256: digest,
           elapsed_us: elapsed_us,
           slice: slice
         }}
    end
  end
end
