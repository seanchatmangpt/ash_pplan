defmodule AshPPlan.Cron.Exclusion do
  @moduledoc """
  Ulysses-Pact exclusion dominance over scheduled ticks
  (RFC-CRON-0001 §3.1 / §4.4 Example A, CRON-E007; RFC-HWC-0001 §3.2 amendment
  law, HWC-E007).

  Strict exclusion dominance: for a bounded set of candidate ticks `T_rrule`
  and the union of active Ulysses-Pact exclusion windows `T_ulysses_excl`, the
  admissible firing set is exactly

      T_admissible = T_rrule \\ T_ulysses_excl

  Any tick inside any active exclusion span is excluded with its matched span
  recorded, and a lease attempt against it must fail closed (CRON-E007) with a
  Non-Firing Attestation instead of invoking the target plan. Exclusion
  dominance is strict: a tick excluded by any source can never be re-admitted
  by another source.

  ## Exclusion sources

  `exclusions` is a list whose elements are one of:

    * `{start_sec, end_sec}` — a bare exact-integer UTC epoch span, inclusive
      on both ends (`start <= tick and tick <= end` is inside).
    * `{:spans, [{start_sec, end_sec}, ...]}` — a named group of spans.
    * `{:predicate, {mod, fun, args}}` — a caller-supplied MFA. It is invoked
      as `apply(mod, fun, [tick | args])` for each candidate tick and MUST
      return a boolean. This is a real collaborator by construction: the
      caller wires its own verdict source (e.g. hardware-lockout or Purpose
      Trust verdicts); this module never stubs crypto or lockout.

  All bounds are exact integers (integer UTC epoch seconds). IEEE 754
  floating-point bounds are refused (`:invalid_exclusion_span`), inverted
  spans (`start > end`) are refused, and a non-boolean predicate result is
  refused (`:invalid_predicate_result`) rather than silently admitted.

  ## Amendment gate

  `amend_exclusion/3` implements the RFC-HWC §3.2 law: a request to weaken or
  remove an active lock is refused (typed `{:error, ...}`, HWC-E007 class)
  unless BOTH hold:

    * `now >= requested_at + cool_down_sec` — `:now` is injected by the
      caller (no wall-clock reads here; determinism over wall-clock), and the
      pact carries `cool_down_sec` and `requested_at` as exact integers.
    * `opts[:trust_co_sig_verified] == true` — a caller-supplied verification
      RESULT: the caller computed it with real crypto against the Purpose
      Trust co-signer set. This module performs no crypto; passing `true`
      asserts the caller's real verification.

  `excluded_tick_attestation/3` renders the deterministic content map for a
  Non-Firing Attestation receipt. It seals nothing: the caller owns signing.
  """

  @enforce_keys [:tick, :span, :reason]
  defstruct [:tick, :span, :reason]

  @type tick :: integer()
  @type span :: {integer(), integer()}
  @type exclusion ::
          span()
          | {:spans, [span()]}
          | {:predicate, {module(), atom(), [term()]}}
  @type excluded_tick :: %__MODULE__{tick: tick(), span: span() | nil, reason: :span | :predicate}
  @type t :: %__MODULE__{tick: tick(), span: span() | nil, reason: :span | :predicate}

  @attestation_reason :ulysses_exclusion_dominance

  @doc """
  Splits candidate ticks into admissible and excluded under strict exclusion
  dominance.

  Returns `{:ok, %{admissible: [...], excluded: [...]}}` where `:admissible`
  preserves the input tick order and `:excluded` is a list of
  `%AshPPlan.Cron.Exclusion{}` structs, one per excluded tick, in input tick
  order, each carrying the first matching exclusion (span or predicate) in
  the order the exclusions were given. Refuses malformed ticks, malformed
  spans, malformed exclusion specs, and non-boolean predicate results with
  typed errors.
  """
  @spec admissible([tick()], [exclusion()], keyword()) ::
          {:ok, %{admissible: [tick()], excluded: [excluded_tick()]}} | {:error, map()}
  def admissible(ticks, exclusions, opts \\ [])

  def admissible(ticks, exclusions, _opts) when is_list(ticks) and is_list(exclusions) do
    with {:ok, sources} <- normalize_exclusions(exclusions) do
      partition(ticks, sources, [], [])
    end
  end

  def admissible(ticks, _exclusions, _opts),
    do: {:error, %{reason: :invalid_admissible_request, ticks: ticks}}

  @doc """
  Gates an amendment of an active Ulysses-Pact exclusion
  (RFC-HWC-0001 §3.2, HWC-E007 class).

  `pact` is caller-supplied data carrying `:cool_down_sec` and `:requested_at`
  (exact integers). `opts` MUST carry `:now` (exact integer UTC epoch seconds,
  injected — no wall-clock reads) and `:trust_co_sig_verified` (the boolean
  RESULT of the caller's real Purpose Trust co-signature verification).

  Returns `{:ok, %{amended_spans: spans}}` only when the cool-down has expired
  AND the co-signature verification result is `true`; otherwise a typed
  refusal naming the failed gate.
  """
  @spec amend_exclusion(term(), [span()], keyword()) ::
          {:ok, %{amended_spans: [span()]}} | {:error, map()}
  def amend_exclusion(pact, new_spans, opts) when is_map(pact) and is_list(new_spans) do
    with {:ok, now} <- injected_now(opts),
         {:ok, cool_down_sec} <- pact_integer(pact, :cool_down_sec),
         {:ok, requested_at} <- pact_integer(pact, :requested_at),
         {:ok, spans} <- normalize_spans(new_spans, :invalid_amendment_span),
         :ok <- check_cool_down(now, requested_at, cool_down_sec),
         :ok <- check_trust_co_sig(opts) do
      {:ok, %{amended_spans: spans}}
    end
  end

  def amend_exclusion(pact, _new_spans, _opts),
    do: {:error, %{reason: :invalid_amendment_request, pact: pact}}

  @doc """
  Renders the deterministic content map for a Non-Firing Attestation receipt
  covering `tick` under `span` (RFC-CRON-0001 §3.1: EXCLUDED_ATTESTED with
  zero plan invocation).

  `span` is the matched exclusion span, or `nil` for a predicate-excluded
  tick. The map is a pure function of its inputs (no wall clock, no crypto):
  the caller seals it into a signed receipt.
  """
  @spec excluded_tick_attestation(tick(), span() | nil, :span | :predicate) ::
          %{
            required(:tick) => tick(),
            required(:span) => span() | nil,
            required(:reason) => :ulysses_exclusion_dominance,
            required(:plan_invocations) => 0,
            required(:rfc) => String.t()
          }
          | {:error, map()}
  def excluded_tick_attestation(tick, span, reason \\ :span)

  def excluded_tick_attestation(tick, span, reason)
      when is_integer(tick) and reason in [:span, :predicate] do
    %{
      tick: tick,
      span: span,
      reason: @attestation_reason,
      plan_invocations: 0,
      rfc: "RFC-CRON-0001:3.1"
    }
  end

  def excluded_tick_attestation(tick, _span, _reason),
    do: {:error, %{reason: :invalid_attestation_tick, tick: tick}}

  # -- partition

  defp partition([], _sources, admissible_acc, excluded_acc),
    do: {:ok, %{admissible: Enum.reverse(admissible_acc), excluded: Enum.reverse(excluded_acc)}}

  defp partition([tick | rest], sources, adm_acc, exc_acc) do
    case classify(tick, sources) do
      {:error, _} = err ->
        err

      :admissible ->
        partition(rest, sources, [tick | adm_acc], exc_acc)

      %__MODULE__{} = excluded ->
        partition(rest, sources, adm_acc, [excluded | exc_acc])
    end
  end

  defp classify(tick, sources) do
    if is_integer(tick) do
      first_match(sources, tick)
    else
      {:error, %{reason: :invalid_tick, tick: tick}}
    end
  end

  defp first_match([], _tick), do: :admissible

  defp first_match([source | rest], tick) do
    case source do
      {:span, {start_sec, end_sec} = span} ->
        if inside?(tick, start_sec, end_sec),
          do: %__MODULE__{tick: tick, span: span, reason: :span},
          else: first_match(rest, tick)

      {:predicate, {mod, fun, args}} ->
        case apply(mod, fun, [tick | args]) do
          true -> %__MODULE__{tick: tick, span: nil, reason: :predicate}
          false -> first_match(rest, tick)
          other -> {:error, %{reason: :invalid_predicate_result, tick: tick, result: other}}
        end
    end
  end

  defp inside?(tick, start_sec, end_sec), do: start_sec <= tick and tick <= end_sec

  # -- normalization / validation

  # Tagged specs are matched before the bare-span clause: a bare-span clause
  # {_s, _e} would otherwise also capture every tagged 2-tuple
  # ({:spans, _}, {:predicate, _}) and misnormalize them.
  defp normalize_exclusions(exclusions) do
    Enum.reduce_while(exclusions, {:ok, []}, fn
      {:spans, spans}, {:ok, acc} when is_list(spans) ->
        case normalize_spans(spans, :invalid_exclusion_span) do
          {:ok, spans} -> {:cont, {:ok, Enum.map(spans, &{:span, &1}) ++ acc}}
          {:error, _} = err -> {:halt, err}
        end

      {:predicate, {mod, fun, args} = mfa}, {:ok, acc} ->
        cond do
          not (is_atom(mod) and is_atom(fun) and is_list(args)) ->
            {:halt,
             {:error, %{reason: :invalid_exclusion_spec, exclusion: {:predicate, mfa}}}}

          not function_exported?(mod, fun, length(args) + 1) ->
            {:halt, {:error, %{reason: :unknown_predicate, exclusion: {:predicate, mfa}}}}

          true ->
            {:cont, {:ok, [{:predicate, mfa} | acc]}}
        end

      {_start_sec, _end_sec} = span, {:ok, acc} ->
        case normalize_span(span, :invalid_exclusion_span) do
          {:ok, span} -> {:cont, {:ok, [{:span, span} | acc]}}
          {:error, _} = err -> {:halt, err}
        end

      other, {:ok, _acc} ->
        {:halt, {:error, %{reason: :invalid_exclusion_spec, exclusion: other}}}
    end)
    |> case do
      {:ok, sources} -> {:ok, Enum.reverse(sources)}
      {:error, _} = err -> err
    end
  end

  defp normalize_spans(spans, reason) do
    Enum.reduce_while(spans, {:ok, []}, fn span, {:ok, acc} ->
      case normalize_span(span, reason) do
        {:ok, span} -> {:cont, {:ok, [span | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, spans} -> {:ok, Enum.reverse(spans)}
      {:error, _} = err -> err
    end
  end

  # One malformed span must refuse the whole evaluation (fail closed), whether
  # the malformation is a float bound (IEEE 754 is banned in this surface) or
  # a non-tuple shape.
  defp normalize_span({start_sec, end_sec} = span, reason)
       when is_integer(start_sec) and is_integer(end_sec) do
    if start_sec <= end_sec do
      {:ok, {start_sec, end_sec}}
    else
      {:error, %{reason: reason, span: span, detail: :inverted}}
    end
  end

  defp normalize_span(span, reason) do
    cond do
      is_tuple(span) and tuple_size(span) == 2 ->
        span_error(span, reason, :non_integer_bounds)

      true ->
        span_error(span, reason, :not_a_span)
    end
  end

  # `reason` distinguishes the entry point (evaluation vs amendment); the
  # detail is the malformation class. When the caller supplied a bare tuple
  # that is not a 2-tuple it is reported as :not_a_span at the spec level.
  defp span_error(span, reason, detail)
       when reason in [:invalid_exclusion_span, :invalid_amendment_span],
       do: {:error, %{reason: reason, span: span, detail: detail}}

  defp pact_integer(pact, key) do
    case Map.fetch(pact, key) do
      {:ok, value} when is_integer(value) ->
        {:ok, value}

      {:ok, value} ->
        {:error, %{reason: :invalid_amendment_request, field: key, value: value}}

      :error ->
        {:error, %{reason: :invalid_amendment_request, field: key, missing: true}}
    end
  end

  defp injected_now(opts) do
    case Keyword.fetch(opts, :now) do
      {:ok, now} when is_integer(now) ->
        {:ok, now}

      {:ok, now} ->
        {:error, %{reason: :invalid_amendment_request, field: :now, value: now}}

      :error ->
        {:error, %{reason: :invalid_amendment_request, field: :now, missing: true}}
    end
  end

  defp check_cool_down(now, requested_at, cool_down_sec) do
    expires_at = requested_at + cool_down_sec

    if now >= expires_at do
      :ok
    else
      {:error,
       %{
         reason: :ulysses_cool_down_active,
         now: now,
         requested_at: requested_at,
         cool_down_sec: cool_down_sec,
         expires_at: expires_at,
         remaining_sec: expires_at - now
       }}
    end
  end

  # The co-signature gate admits only the caller's real verification RESULT:
  # `true`. `false`, `nil`, and an absent key all refuse, each carrying the
  # observed value (or :missing) so the refusal is attributable.
  defp check_trust_co_sig(opts) do
    case Keyword.fetch(opts, :trust_co_sig_verified) do
      {:ok, true} ->
        :ok

      {:ok, other} ->
        {:error,
         %{reason: :ulysses_purpose_trust_cosig_missing, trust_co_sig_verified: other}}

      :error ->
        {:error, %{reason: :ulysses_purpose_trust_cosig_missing, trust_co_sig_verified: :missing}}
    end
  end
end
