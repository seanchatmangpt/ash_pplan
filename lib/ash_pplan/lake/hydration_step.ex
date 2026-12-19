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
     (`standing: :candidate`, `authority: :none`) with a canonical SHA-512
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
          sha512: String.t() | nil,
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
    if Keyword.keyword?(options) do
      started_us = System.monotonic_time(:microsecond)

      with {:ok, slice} <- validate_slice(arguments, options),
           {:ok, timeout_ms} <- validate_timeout(arguments, options),
           {:ok, query} <- validate_query(arguments),
           {:ok, _wall_decision} <- authorize_stage2_wall(arguments, options),
           {:ok, fetcher} <- validate_fetcher(options) do
        request = %{
          query: query,
          slice: slice,
          timeout_ms: timeout_ms
        }

        on_timeout = Keyword.get(options, :on_timeout, :error)
        execute_isolated(fetcher, request, slice, timeout_ms, on_timeout, started_us)
      end
    else
      refuse(:missing_fetcher, %{reason: :invalid_options}, :mu_on_O)
    end
  end

  # ---------------------------------------------------------------------------
  # Admission / Validation (Fail-Closed before touching Stage 2)
  # ---------------------------------------------------------------------------

  defp validate_slice(arguments, options) do
    with {:ok, opt_slice} <- fetch_slice_map(Keyword.fetch(options, :slice)),
         {:ok, arg_slice} <- fetch_slice_map(Map.fetch(arguments, :slice)),
         {:ok, opt_max_ids} <-
           resolve_bound(:max_ids, opt_slice, options, @max_slice_ids, @default_max_ids),
         {:ok, max_ids} <-
           resolve_arg_bound(:max_ids, arg_slice, arguments, opt_max_ids),
         {:ok, opt_max_bytes} <-
           resolve_bound(:max_bytes, opt_slice, options, @max_slice_bytes, @default_max_bytes),
         {:ok, max_bytes} <-
           resolve_arg_bound(:max_bytes, arg_slice, arguments, opt_max_bytes) do
      {:ok, %{max_ids: max_ids, max_bytes: max_bytes}}
    end
  end

  defp fetch_slice_map(:error), do: {:ok, nil}
  defp fetch_slice_map({:ok, slice}) when is_map(slice), do: {:ok, slice}

  defp fetch_slice_map({:ok, invalid}),
    do: refuse(:unbounded_slice, %{field: :slice, value: invalid}, :mu_on_O)

  defp resolve_bound(field, opt_slice, options, ceiling, default) do
    cond do
      is_map(opt_slice) and Map.has_key?(opt_slice, field) ->
        validate_bound(field, Map.get(opt_slice, field), ceiling)

      Keyword.has_key?(options, field) ->
        validate_bound(field, Keyword.get(options, field), ceiling)

      true ->
        {:ok, default}
    end
  end

  defp resolve_arg_bound(field, arg_slice, arguments, opt_cap) do
    raw =
      cond do
        is_map(arg_slice) and Map.has_key?(arg_slice, field) ->
          {:ok, Map.get(arg_slice, field)}

        Map.has_key?(arguments, field) ->
          {:ok, Map.get(arguments, field)}

        true ->
          :error
      end

    case raw do
      :error ->
        {:ok, opt_cap}

      {:ok, value} ->
        validate_bound(field, value, opt_cap)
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
    opt_cap =
      if Keyword.has_key?(options, :timeout_ms) do
        Keyword.get(options, :timeout_ms)
      else
        @default_timeout_ms
      end

    with {:ok, ceiling} <- check_timeout_value(opt_cap, @max_timeout_ms) do
      case Map.fetch(arguments, :timeout_ms) do
        :error -> {:ok, ceiling}
        {:ok, raw} -> check_timeout_value(raw, ceiling)
      end
    end
  end

  defp check_timeout_value(raw, ceiling) do
    if is_integer(raw) and raw > 0 and raw <= ceiling do
      {:ok, raw}
    else
      refuse(:invalid_timeout, %{timeout_ms: raw, max_timeout_ms: ceiling}, :mu_on_O)
    end
  end

  defp validate_query(arguments) do
    case Map.get(arguments, :query) do
      nil ->
        {:ok, nil}

      query when is_binary(query) ->
        if select_only_sparql?(query) do
          {:ok, query}
        else
          refuse(:mutating_query_forbidden, %{query: query}, :R_missing_authority)
        end

      other ->
        refuse(:mutating_query_forbidden, %{query: other}, :R_missing_authority)
    end
  end

  defp select_only_sparql?(query) do
    stripped =
      query
      |> strip_sparql_strings_and_comments()
      |> strip_sparql_prologue()

    not Regex.match?(@mutating_sparql_regex, stripped) and
      Regex.match?(~r/\ASELECT\b/i, stripped)
  end

  defp strip_sparql_strings_and_comments(query) do
    query
    |> String.replace(~r/#[^\n\r]*/, " ")
    |> String.replace(
      ~r/"""(?:\\.|[^\\])*?"""|'''(?:\\.|[^\\])*?'''|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'/s,
      " "
    )
  end

  defp strip_sparql_prologue(query) do
    trimmed = String.trim_leading(query)

    cond do
      Regex.match?(~r/\ABASIC\b|\ABASE\s*<[^>]*>/i, trimmed) and
          Regex.match?(~r/\ABASE\s*<[^>]*>/i, trimmed) ->
        trimmed
        |> String.replace(~r/\ABASE\s*<[^>]*>/i, "", global: false)
        |> strip_sparql_prologue()

      Regex.match?(~r/\APREFIX\s+[A-Za-z0-9_-]*:\s*<[^>]*>/i, trimmed) ->
        trimmed
        |> String.replace(~r/\APREFIX\s+[A-Za-z0-9_-]*:\s*<[^>]*>/i, "", global: false)
        |> strip_sparql_prologue()

      true ->
        trimmed
    end
  end

  defp authorize_stage2_wall(arguments, options) do
    wall =
      case Keyword.fetch(options, :authority_wall) do
        {:ok, value} -> value
        :error -> Application.get_env(:ash_pplan, :authority_wall)
      end

    operation =
      case Keyword.fetch(options, :operation) do
        {:ok, value} -> value
        :error -> Map.get(arguments, :operation, :select)
      end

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

  defp validate_fetcher(options) do
    case Keyword.fetch(options, :fetcher) do
      {:ok, fun} when is_function(fun, 1) ->
        {:ok, fun}

      {:ok, {m, f, extra}} when is_atom(m) and is_atom(f) and is_list(extra) ->
        {:ok, {m, f, extra}}

      _ ->
        refuse(:missing_fetcher, %{}, :mu_on_O)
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
        worker = self()

        # Linked watchdog prevents orphaned Stage 2 workers if caller dies
        # mid-fetch, and exits cleanly once the worker finishes or dies.
        watchdog =
          spawn_link(fn ->
            caller_ref = Process.monitor(caller)

            receive do
              {:DOWN, ^caller_ref, :process, ^caller, _reason} ->
                Process.exit(worker, :kill)

              {:worker_done, ^worker} ->
                Process.demonitor(caller_ref, [:flush])
            end
          end)

        try do
          result =
            case invoke_fetcher(fetcher, request) do
              {:ok, items} when is_list(items) ->
                validate_payload_in_worker(items, slice)

              {:error, reason} ->
                {:error, reason}

              other ->
                {:unexpected, other}
            end

          send(caller, {tag, result})
        after
          send(watchdog, {:worker_done, worker})
        end
      end)

    receive do
      {^tag, {:validated, items, count, bytes, digest}} ->
        Process.demonitor(monitor_ref, [:flush])
        elapsed_us = System.monotonic_time(:microsecond) - started_us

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
           sha512: digest,
           elapsed_us: elapsed_us,
           slice: slice
         }}

      {^tag, {:refused_payload, reason, detail, code}} ->
        Process.demonitor(monitor_ref, [:flush])
        refuse(reason, detail, code)

      {^tag, {:error, reason}} ->
        Process.demonitor(monitor_ref, [:flush])
        refuse(:stage2_fetch_error, %{reason: reason}, :R_missing_consequence)

      {^tag, {:unexpected, other}} ->
        Process.demonitor(monitor_ref, [:flush])
        refuse(:stage2_fetch_error, %{unexpected_return: other}, :R_missing_consequence)

      {:DOWN, ^monitor_ref, :process, ^pid, reason} ->
        refuse(:stage2_worker_crashed, %{reason: reason}, :R_missing_consequence)
    after
      timeout_ms ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^monitor_ref, :process, ^pid, _reason} -> :ok
        after
          500 -> Process.demonitor(monitor_ref, [:flush])
        end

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
               sha512: nil,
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

  defp validate_payload_in_worker(items, %{max_ids: max_ids, max_bytes: max_bytes}) do
    case count_proper(items, 0) do
      {:error, :improper_list} ->
        {:refused_payload, :payload_exceeds_slice_bound, %{field: :items, reason: :improper_list},
         :mu_on_O}

      {:ok, count} when count > max_ids ->
        {:refused_payload, :payload_exceeds_slice_bound,
         %{field: :max_ids, count: count, max_ids: max_ids}, :mu_on_O}

      {:ok, count} ->
        encoded = :erlang.term_to_binary(items, [:deterministic])
        bytes = byte_size(encoded)

        if bytes > max_bytes do
          {:refused_payload, :payload_exceeds_slice_bound,
           %{field: :max_bytes, byte_size: bytes, max_bytes: max_bytes}, :mu_on_O}
        else
          digest = :crypto.hash(:sha512, encoded) |> Base.encode16(case: :lower)
          {:validated, items, count, bytes, digest}
        end
    end
  end

  defp count_proper([], acc), do: {:ok, acc}
  defp count_proper([_ | rest], acc), do: count_proper(rest, acc + 1)
  defp count_proper(_, _acc), do: {:error, :improper_list}
end
