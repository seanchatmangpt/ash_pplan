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
          {:ok, spans} -> {:cont, {:ok, Enum.reverse(Enum.map(spans, &{:span, &1}), acc)}}
          {:error, _} = err -> {:halt, err}
        end

      {:predicate, {mod, fun, args} = mfa}, {:ok, acc} ->
        cond do
          not (is_atom(mod) and is_atom(fun) and is_list(args)) ->
            {:halt, {:error, %{reason: :invalid_exclusion_spec, exclusion: {:predicate, mfa}}}}

          not (Code.ensure_loaded?(mod) and function_exported?(mod, fun, length(args) + 1)) ->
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
      {:ok, value} when is_integer(value) and (key != :cool_down_sec or value >= 1) ->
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
        {:error, %{reason: :ulysses_purpose_trust_cosig_missing, trust_co_sig_verified: other}}

      :error ->
        {:error, %{reason: :ulysses_purpose_trust_cosig_missing, trust_co_sig_verified: :missing}}
    end
  end
end

defmodule AshPPlan.Cron.Lease do
  @moduledoc """
  Monotonic firing-lease arbiter for autonomic schedules
  (RFC-CRON-0001 Boundary 6 and §3.2; state machine §6.1:
  `LEASE_ACQUIRED` -> `FIRED_COMPLETED` | `LEASE_EXPIRED_COMPENSATED`;
  wire codes CRON-E003 / CRON-E008 / CRON-E012 / CRON-E013).

  Single-writer, at-most-once firing-lease arbiter keyed by the Canonical
  Tick Identifier `(schedule_id, scheduled_utc_sec)`, backed by a
  GenServer-owned private ETS table. Every mutation is a `GenServer.call`,
  so acquisition is serialized per arbiter instance: concurrent acquires on
  one schedule have exactly one winner by construction.

  All time is injected. `acquire/4` and `complete/4` take `:now` (exact
  integer UTC epoch seconds) and `:ttl` (positive integer seconds). There is
  no wall-clock read anywhere in this module and every stored timestamp is an
  exact integer; float spellings are refused (CRON-E013).

  ## Laws

  1. **Terminal fencing (CRON-E003)** — once a Canonical Tick Identifier has
     sealed any terminal state (`:fired_completed`,
     `:lease_expired_compensated`, `:missed_skipped_attested`, ...), it can
     never be re-acquired: any later acquire is a typed replay refusal.
  2. **Strict tick monotonicity (CRON-E003)** — `:tick_seq` must
     equal the stored committed sequence plus one; the first tick_seq is 1.
     A skip or gap is refused.
  3. **Receipt digest chain (CRON-E003)** — when a terminal receipt digest is
     already sealed for the schedule, `opts[:prev_digest]` is required and
     must equal it; a missing or mismatched digest is refused.
  4. **Non-overlapping single-writer lease (CRON-E008)** — while an unexpired
     `:lease_active` lease exists on the schedule (whether a duplicate
     trigger for the live tick or tick k+1 while k holds), any acquire on
     that schedule is refused and the active lease is preserved undisturbed.
  5. **TTL expiry (§6.1)** — expiry is detected only through the injected
     clock, on the next `acquire/4`. The expired tick seals terminal
     `:lease_expired_compensated`, the rollback MFA carried on the lease
     (supplied as `:on_expire` at grant time) is invoked exactly once,
     synchronously inside the arbiter before the detecting acquire replies,
     and the schedule then admits the detecting acquire. The sealed terminal
     state structurally prevents a second compensation.
  6. **Bounded FOND recovery (CRON-E011/E012)** — `classify_missed/3`
     classifies missed ticks under the schedule's declared recovery policy.
     `:skip_missed_emit_receipt` (K_max = 0), `:coalesce_latest_once`
     (K_max = 1) and `:escalate_halt_breaker` (K_max = 0) carry fixed
     declared K_max constants: a caller-supplied `k_max` inconsistent with
     the mode is a typed refusal. `:bounded_replay_n` replays the latest
     `min(k_max, n)` ticks sequentially and refuses
     (`:thundering_herd_catchup_breach`, CRON-E012) when the missed-tick
     count exceeds the declared cap — fail-closed, never a silent
     cap-and-continue (per the lane brief; the capped positive path is
     exercised at n <= k_max).

  Refusal shape follows the repo idiom `{:error, %{reason: atom, ...}}`,
  with the RFC wire code carried as `:wire_code`.
  """

  use GenServer

  alias AshPPlan.Digest

  @default_ttl_sec 300

  @enforce_keys [:table]
  defstruct [:table]

  @typedoc "Arbiter server: pid or registered name owning the ETS table."
  @type server :: GenServer.server()
  @type schedule_id :: term()
  @type epoch_sec :: integer()
  @type digest :: String.t()

  @typedoc "RFC-CRON §6.1 recovery policy enum."
  @type recovery_policy ::
          :skip_missed_emit_receipt
          | :coalesce_latest_once
          | :bounded_replay_n
          | :escalate_halt_breaker

  @typedoc "Terminal tick states (RFC-CRON §6.1); once sealed, never transitioned again."
  @type terminal_state ::
          :fired_completed
          | :excluded_attested
          | :missed_skipped_attested
          | :missed_coalesced_attested
          | :halted_breaker_open
          | :lease_expired_compensated

  @typedoc "Refusal receipts carry a reason atom, an RFC wire code, and detail fields."
  @type refusal :: {:error, %{reason: atom(), wire_code: String.t() | nil}}

  # Declared K_max per RFC-CRON §3.2: fixed constants for the fixed modes;
  # `:bounded_replay_n` declares its own positive integer cap.
  @fixed_k_max %{
    skip_missed_emit_receipt: 0,
    coalesce_latest_once: 1,
    escalate_halt_breaker: 0
  }
  @recovery_policies Map.keys(@fixed_k_max) ++ [:bounded_replay_n]

  # -- Client API

  @doc """
  Starts the arbiter. `opts[:name]` names the GenServer and derives that
  instance's private ETS table label; `name: nil` starts an anonymous arbiter
  whose table label is a unique integer, so any number of arbiters coexist in
  one VM without colliding (concurrent tests, stacked Soak.run invocations).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Attempts to acquire a TTL-bounded firing lease for the tick
  `(schedule_id, scheduled_utc_sec)`.

  Required opts:

  - `:tick_seq` — exact positive integer, must equal stored seq + 1.
  - `:now` — exact integer UTC epoch seconds (injected clock).

  Optional opts:

  - `:ttl` — positive integer seconds (default #{@default_ttl_sec}); the
    lease expires at `now + ttl`.
  - `:prev_digest` — digest of the immediately preceding terminal receipt;
    required to match when the schedule has a sealed digest.
  - `:on_expire` — `{mod, fun, args}` MFA rollback handler carried on the
    granted lease; invoked exactly once with the expiry receipt appended as
    the final argument if the lease later expires (detected on the next
    acquire through the injected clock).

  Enforces, in order: TTL expiry sweep on the prior lease, terminal replay
  fencing (CRON-E003), duplicate trigger on the live lease (CRON-E008),
  tick-seq monotonicity (CRON-E003), receipt digest chain (CRON-E003), and
  single-writer non-overlap (CRON-E008).
  """
  @spec acquire(server(), schedule_id(), epoch_sec(), keyword()) ::
          {:ok, map()} | refusal()
  def acquire(server, schedule_id, scheduled_utc_sec, opts \\ []) do
    with :ok <- valid_opts(opts),
         :ok <- valid_scheduled_utc_sec(scheduled_utc_sec),
         :ok <- valid_tick_seq(opts[:tick_seq]),
         :ok <- valid_now(opts[:now]),
         :ok <- valid_ttl(opts[:ttl]),
         :ok <- valid_on_expire(opts[:on_expire]) do
      GenServer.call(server, {:acquire, schedule_id, scheduled_utc_sec, opts})
    end
  end

  @doc """
  Seals `:fired_completed` for the tick holding the active lease, before TTL
  expiry (`now <= granted_at + ttl`).

  Computes the canonical receipt digest, seals the terminal tick state,
  advances the digest chain, and releases the single-writer lock. Refuses
  when no active lease matches the tick (`:no_active_lease`) or when the
  injected clock already shows the lease expired (`:lease_already_expired`;
  the `:lease_expired_compensated` transition is recorded on the next
  acquire).
  """
  @spec complete(server(), schedule_id(), epoch_sec(), keyword()) ::
          {:ok, map()} | refusal()
  def complete(server, schedule_id, scheduled_utc_sec, opts \\ []) do
    with :ok <- valid_opts(opts),
         :ok <- valid_scheduled_utc_sec(scheduled_utc_sec),
         :ok <- valid_now(opts[:now]) do
      GenServer.call(server, {:complete, schedule_id, scheduled_utc_sec, opts[:now]})
    end
  end

  defp valid_opts(opts) do
    if is_list(opts) and Keyword.keyword?(opts),
      do: :ok,
      else: {:error, %{reason: :invalid_opts, wire_code: nil, opts: opts}}
  end

  defp valid_scheduled_utc_sec(ts) when is_integer(ts), do: :ok

  defp valid_scheduled_utc_sec(ts),
    do:
      {:error,
       %{reason: :invalid_scheduled_utc_sec, wire_code: "CRON-E013", scheduled_utc_sec: ts}}

  @doc """
  Read-only observer for one schedule: committed sequence, sealed digest,
  active lease, and the map of sealed terminal ticks
  (`%{scheduled_utc_sec => %{state: atom, receipt: map}}`).
  """
  @spec snapshot(server(), schedule_id()) :: {:ok, map()} | {:error, map()}
  def snapshot(server, schedule_id) do
    GenServer.call(server, {:snapshot, schedule_id})
  end

  @doc """
  Classifies missed ticks under `policy` (RFC-CRON §3.2 / §6.1), pure and
  deterministic.

  `missed_ticks` is the strictly ascending list of admissible missed tick
  timestamps (exact integer epoch seconds, M >= 1). `k_max` is the caller's
  declared `maxCatchupTicks`. Returns a recovery plan:

      %{
        mode: recovery_policy(),
        catchup: [epoch_sec()],
        attested: [%{scheduled_utc_sec: epoch_sec(), state: terminal_state()}],
        halted: boolean(),
        breaker: :open_tripped | nil
      }

  `catchup` lists the admissible ticks to fire (sequentially when
  `:bounded_replay_n`); `attested` lists every skipped or coalesced tick
  with its sealed non-firing terminal state.

  Refusals: unknown policy (`:invalid_recovery_policy`), non-integer or
  non-ascending ticks (`:invalid_missed_ticks`), a `k_max` inconsistent with
  the mode's declared constant or non-positive/non-integer for
  `:bounded_replay_n` (`:invalid_k_max`), an empty missed-tick list
  (`:no_missed_ticks`), and a missed-tick count above the declared cap for
  `:bounded_replay_n` (`:thundering_herd_catchup_breach`, CRON-E012).
  """
  @spec classify_missed(term(), [epoch_sec()], integer()) ::
          {:ok, map()} | {:error, map()}
  def classify_missed(policy, missed_ticks, k_max)

  def classify_missed(policy, _missed_ticks, _k_max)
      when policy not in @recovery_policies do
    {:error,
     %{
       reason: :invalid_recovery_policy,
       policy: policy,
       known: Enum.sort(@recovery_policies)
     }}
  end

  def classify_missed(_policy, missed_ticks, _k_max) when not is_list(missed_ticks) do
    {:error, %{reason: :invalid_missed_ticks, missed_ticks: missed_ticks}}
  end

  def classify_missed(policy, missed_ticks, k_max) when missed_ticks != [] do
    if ascending_integers?(missed_ticks) do
      do_classify_missed(policy, missed_ticks, k_max)
    else
      {:error, %{reason: :invalid_missed_ticks, missed_ticks: missed_ticks}}
    end
  end

  def classify_missed(policy, missed_ticks, _k_max) when missed_ticks == [] do
    {:error, %{reason: :no_missed_ticks, policy: policy}}
  end

  # Valid non-empty lists dispatch here; guards cannot call local defs
  # (ascending_integers?/1), so the validity check lives in the body above.
  defp do_classify_missed(policy, missed_ticks, k_max) do
    with {:ok, k_max} <- valid_k_max(policy, k_max),
         :ok <- check_herd(policy, length(missed_ticks), k_max) do
      {:ok, plan(policy, missed_ticks, k_max)}
    end
  end

  # -- declare-time seam (read-only projections of the private tables) --------
  #
  # AshPPlan.Cron.FondPolicy re-checks recovery-policy soundness at schedule
  # REGISTRATION (CRON-E011, moving the soundness check from classify-time to
  # declare-time). It reads the policy enum and the fixed K_max constants from
  # here so declare-time and classify-time law cannot drift apart.

  @doc """
  The declared K_max constant for a fixed recovery policy (RFC-CRON-0001
  §3.2: `0` for `:skip_missed_emit_receipt` and `:escalate_halt_breaker`,
  `1` for `:coalesce_latest_once`).

  `:bounded_replay_n` declares its own positive integer cap, so it has no
  fixed constant and this returns `:error` (unknown policies too).

  ## Examples

      iex> AshPPlan.Cron.Lease.declared_k_max(:coalesce_latest_once)
      {:ok, 1}

      iex> AshPPlan.Cron.Lease.declared_k_max(:bounded_replay_n)
      :error
  """
  @spec declared_k_max(recovery_policy()) :: {:ok, non_neg_integer()} | :error
  def declared_k_max(policy), do: Map.fetch(@fixed_k_max, policy)

  @doc """
  The known recovery policy enum (RFC-CRON-0001 §6.1).
  """
  @spec recovery_policies() :: [recovery_policy(), ...]
  def recovery_policies, do: @recovery_policies

  # -- GenServer

  @impl true
  def init(opts) do
    table =
      case lease_table_label(opts) do
        # Named arbiter: the name doubles as a debug-visible table label.
        {:named, label} -> :ets.new(label, [:set, :private, :named_table])
        # Anonymous arbiter: an UNNAMED table (reference-only) - ERTS labels
        # must be atoms, and an unnamed table cannot collide by construction.
        # Unnamed: the label is not registered (:named_table absent), so the
        # table stays reference-only and collision-free by construction.
        :anonymous -> :ets.new(:cron_lease_table, [:set, :private])
      end

    {:ok, %__MODULE__{table: table}}
  end

  # Per-instance private table label derived from the name opt (W-INT defect,
  # FM_BURNIN_8H driver: two stacked Soak.run invocations shared the one fixed
  # label :ash_pplan_cron_lease regardless of the name opt). A named arbiter
  # derives the label from its name atom; an anonymous one (name: nil) gets
  # an UNNAMED table (reference-only), which cannot collide by construction.
  # All reads and writes go through the table reference stored in the state
  # struct, never through the label.
  defp lease_table_label(opts) do
    case Keyword.fetch(opts, :name) do
      # Anonymous arbiter: unnamed table (reference-only; ERTS labels must be
      # atoms, and an unnamed table cannot collide by construction).
      {:ok, nil} -> :anonymous
      # Named arbiter: the name doubles as a debug-visible table label.
      {:ok, name} when is_atom(name) -> {:named, name}
      # No :name opt: start_link registers the server as __MODULE__, so the
      # label mirrors that effective name atom.
      :error -> {:named, __MODULE__}
      {:ok, _other} -> :anonymous
    end
  end

  # The schedule row is always persisted from the returned tuple: a refusing
  # acquire rewrites nothing of its own request (zero partial mutation), but
  # it may legitimately complete the PRIOR lease through the expiry sweep —
  # that transition (terminal tick seal + cleared active lease + advanced
  # digest chain) must survive the refusal or compensation could fire twice.
  @impl true
  def handle_call({:acquire, sid, ts, opts}, _from, %__MODULE__{table: table} = state) do
    orig_row = :ets.lookup(table, {:schedule, sid})
    {reply, schedule_row} = acquire_locked(sid, ts, opts, table)

    if orig_row != [{{:schedule, sid}, schedule_row}] do
      :ets.insert(table, {{:schedule, sid}, schedule_row})
    end

    {:reply, reply, state}
  end

  @impl true
  def handle_call({:complete, sid, ts, now}, _from, %__MODULE__{table: table} = state) do
    orig_row = :ets.lookup(table, {:schedule, sid})
    {reply, schedule_row} = complete_locked(sid, ts, now, table)

    if orig_row != [{{:schedule, sid}, schedule_row}] do
      :ets.insert(table, {{:schedule, sid}, schedule_row})
    end

    {:reply, reply, state}
  end

  @impl true
  def handle_call({:snapshot, sid}, _from, %__MODULE__{table: table} = state) do
    schedule_row = fetch_schedule(table, sid)

    match_spec = [
      {{{:tick, :"$1", :"$2"}, :"$3", :"$4"}, [{:==, :"$1", {:const, sid}}],
       [{{:"$2", :"$3", :"$4"}}]}
    ]

    ticks =
      table
      |> :ets.select(match_spec)
      |> Map.new(fn {ts, st, receipt} -> {ts, %{state: st, receipt: receipt}} end)

    {:reply, {:ok, schedule_snapshot(sid, schedule_row, ticks)}, state}
  end

  # -- Arbiter core (runs inside the serialized GenServer process)

  defp acquire_locked(sid, ts, opts, table) do
    now = Keyword.fetch!(opts, :now)
    row = fetch_schedule(table, sid)
    {:ok, row} = sweep_expired(sid, row, table, now)

    verdict =
      with :ok <- fence_terminal(sid, ts, table),
           :ok <- fence_duplicate_active(row, ts),
           :ok <- fence_seq(row, opts[:tick_seq]),
           :ok <- fence_digest(row, opts[:prev_digest]),
           :ok <- fence_overlap(row) do
        grant(sid, ts, opts, row, now)
      end

    case verdict do
      # Narrow match on the grant verdict: a bare {reply, new_row} clause
      # also captures {:error, reason} (it is a 2-tuple), which would reply
      # the bare atom :error and insert the refusal reason map as the
      # schedule row — corrupting the arbiter state on every refusal.
      {{:ok, _} = reply, new_row} -> {reply, new_row}
      {:error, _reason} = refusal -> {refusal, row}
    end
  end

  # TTL expiry: detected via the injected clock only. The expired tick seals
  # terminal :lease_expired_compensated and its rollback MFA fires exactly
  # once (the terminal row + cleared active lease are written atomically in
  # this serialized action, so the same expiry can never be detected twice).
  defp sweep_expired(_sid, %{active: nil} = row, _table, _now), do: {:ok, row}

  defp sweep_expired(sid, row, table, now) do
    active = row.active

    if now > active.expires_at do
      base = %{
        schedule_id: sid,
        scheduled_utc_sec: active.scheduled_utc_sec,
        tick_seq: active.tick_seq,
        granted_at: active.granted_at,
        state: :lease_expired_compensated,
        compensated_at: now
      }

      digest = receipt_digest(base)
      receipt = Map.put(base, :digest, digest)

      :ets.insert(
        table,
        {tick_key(sid, active.scheduled_utc_sec), :lease_expired_compensated, receipt}
      )

      on_expire_status =
        case invoke_on_expire(active.on_expire, receipt) do
          {:error, reason} ->
            require Logger

            Logger.warning(
              "cron lease on_expire callback failed for schedule=#{sid} tick=#{active.scheduled_utc_sec}: #{inspect(reason)}"
            )

            {:error, reason}

          _other ->
            :ok
        end

      recorded_receipt = Map.put(receipt, :on_expire_status, on_expire_status)

      :ets.insert(
        table,
        {tick_key(sid, active.scheduled_utc_sec), :lease_expired_compensated, recorded_receipt}
      )

      {:ok, %{row | active: nil, last_digest: digest}}
    else
      {:ok, row}
    end
  end

  defp fence_terminal(sid, ts, table) do
    case :ets.lookup(table, tick_key(sid, ts)) do
      [{_key, sealed, _receipt}] ->
        {:error,
         %{
           reason: :lease_replay_refused,
           wire_code: "CRON-E003",
           schedule_id: sid,
           scheduled_utc_sec: ts,
           sealed_state: sealed
         }}

      [] ->
        :ok
    end
  end

  defp fence_duplicate_active(%{active: active}, ts) when not is_nil(active) do
    if active.scheduled_utc_sec == ts do
      {:error,
       %{
         reason: :lease_overlap_refused,
         wire_code: "CRON-E008",
         schedule_id: active.schedule_id,
         active_tick: active.scheduled_utc_sec,
         detail: :duplicate_trigger_on_live_lease
       }}
    else
      :ok
    end
  end

  defp fence_duplicate_active(_row, _ts), do: :ok

  defp fence_seq(row, tick_seq) do
    expected = row.seq + 1

    if tick_seq == expected do
      :ok
    else
      {:error,
       %{
         reason: :tick_seq_gap_refused,
         wire_code: "CRON-E003",
         expected_seq: expected,
         got_seq: tick_seq
       }}
    end
  end

  defp fence_digest(%{last_digest: nil}, _prev_digest), do: :ok

  defp fence_digest(%{last_digest: stored}, prev_digest) do
    if prev_digest == stored do
      :ok
    else
      {:error,
       %{
         reason: :prev_digest_mismatch_refused,
         wire_code: "CRON-E003",
         expected_digest: stored,
         got_digest: prev_digest
       }}
    end
  end

  defp fence_overlap(%{active: nil}), do: :ok

  defp fence_overlap(%{active: active}) do
    {:error,
     %{
       reason: :lease_overlap_refused,
       wire_code: "CRON-E008",
       active_tick: active.scheduled_utc_sec,
       active_tick_seq: active.tick_seq,
       active_expires_at: active.expires_at
     }}
  end

  defp grant(sid, ts, opts, row, now) do
    tick_seq = Keyword.fetch!(opts, :tick_seq)
    ttl = opts[:ttl] || @default_ttl_sec

    active = %{
      schedule_id: sid,
      scheduled_utc_sec: ts,
      tick_seq: tick_seq,
      granted_at: now,
      expires_at: now + ttl,
      on_expire: opts[:on_expire]
    }

    reply = %{
      schedule_id: sid,
      scheduled_utc_sec: ts,
      tick_seq: tick_seq,
      state: :lease_active,
      granted_at: now,
      expires_at: active.expires_at,
      ttl: ttl
    }

    {{:ok, reply}, %{row | seq: tick_seq, active: active}}
  end

  defp complete_locked(sid, ts, now, table) do
    row = fetch_schedule(table, sid)
    active = row.active

    cond do
      is_nil(active) or active.scheduled_utc_sec !== ts ->
        {{:error,
          %{
            reason: :no_active_lease,
            wire_code: nil,
            schedule_id: sid,
            scheduled_utc_sec: ts
          }}, row}

      now < active.granted_at ->
        {{:error,
          %{
            reason: :clock_regression_refused,
            wire_code: "CRON-E013",
            granted_at: active.granted_at,
            got_now: now
          }}, row}

      now > active.expires_at ->
        {{:error,
          %{
            reason: :lease_already_expired,
            wire_code: nil,
            expires_at: active.expires_at,
            detail: :compensation_on_next_acquire
          }}, row}

      true ->
        base = %{
          schedule_id: sid,
          scheduled_utc_sec: ts,
          tick_seq: active.tick_seq,
          granted_at: active.granted_at,
          state: :fired_completed,
          completed_at: now
        }

        digest = receipt_digest(base)
        receipt = Map.put(base, :digest, digest)
        :ets.insert(table, {tick_key(sid, ts), :fired_completed, receipt})

        {{:ok, %{state: :fired_completed, receipt: receipt, digest: digest}},
         %{row | active: nil, last_digest: digest}}
    end
  end

  defp invoke_on_expire({mod, fun, args}, receipt) do
    apply(mod, fun, args ++ [receipt])
  rescue
    e -> {:error, {:on_expire_exception, e}}
  catch
    kind, reason -> {:error, {:on_expire_exit, kind, reason}}
  end

  defp invoke_on_expire(nil, _receipt), do: :ok

  # -- classify_missed internals

  defp valid_k_max(policy, k_max) when is_map_key(@fixed_k_max, policy) do
    expected = Map.fetch!(@fixed_k_max, policy)

    if is_integer(k_max) and k_max === expected do
      {:ok, k_max}
    else
      {:error,
       %{
         reason: :invalid_k_max,
         policy: policy,
         declared_k_max: expected,
         got_k_max: k_max
       }}
    end
  end

  defp valid_k_max(:bounded_replay_n, k_max) when is_integer(k_max) and k_max >= 1 do
    {:ok, k_max}
  end

  defp valid_k_max(:bounded_replay_n, k_max) do
    {:error, %{reason: :invalid_k_max, policy: :bounded_replay_n, got_k_max: k_max}}
  end

  defp check_herd(:bounded_replay_n, n, k_max) when n > k_max do
    {:error,
     %{
       reason: :thundering_herd_catchup_breach,
       wire_code: "CRON-E012",
       requested_catchup: n,
       declared_k_max: k_max
     }}
  end

  defp check_herd(_policy, _n, _k_max), do: :ok

  defp plan(:skip_missed_emit_receipt, ticks, _k_max) do
    %{
      mode: :skip_missed_emit_receipt,
      catchup: [],
      attested: Enum.map(ticks, &attestation(&1, :missed_skipped_attested)),
      halted: false,
      breaker: nil
    }
  end

  defp plan(:coalesce_latest_once, ticks, _k_max) do
    {older, [latest]} = Enum.split(ticks, -1)

    %{
      mode: :coalesce_latest_once,
      catchup: [latest],
      attested: Enum.map(older, &attestation(&1, :missed_coalesced_attested)),
      halted: false,
      breaker: nil
    }
  end

  defp plan(:bounded_replay_n, ticks, k_max) do
    {older, latest} = Enum.split(ticks, -k_max)

    %{
      mode: :bounded_replay_n,
      catchup: latest,
      attested: Enum.map(older, &attestation(&1, :missed_skipped_attested)),
      halted: false,
      breaker: nil,
      sequential: true
    }
  end

  defp plan(:escalate_halt_breaker, ticks, _k_max) do
    %{
      mode: :escalate_halt_breaker,
      catchup: [],
      attested: Enum.map(ticks, &attestation(&1, :halted_breaker_open)),
      halted: true,
      breaker: :open_tripped
    }
  end

  defp attestation(tick, state), do: %{scheduled_utc_sec: tick, state: state}

  # -- validation

  defp valid_tick_seq(tick_seq) when is_integer(tick_seq) and tick_seq >= 1, do: :ok
  defp valid_tick_seq(tick_seq), do: {:error, %{reason: :invalid_tick_seq, tick_seq: tick_seq}}

  defp valid_now(now) when is_integer(now), do: :ok
  defp valid_now(now), do: {:error, %{reason: :invalid_now, now: now}}

  # nil -> default ttl at grant time; anything else must be a positive integer
  # (floats refused outright — CRON-E013).
  defp valid_ttl(nil), do: :ok
  defp valid_ttl(ttl) when is_integer(ttl) and ttl >= 1, do: :ok

  defp valid_ttl(ttl),
    do: {:error, %{reason: :invalid_lease_ttl, ttl: ttl, wire_code: "CRON-E013"}}

  defp valid_on_expire(nil), do: :ok

  defp valid_on_expire({mod, fun, args}) when is_atom(mod) and is_atom(fun) and is_list(args),
    do: :ok

  defp valid_on_expire(on_expire),
    do: {:error, %{reason: :invalid_on_expire, on_expire: on_expire}}

  defp ascending_integers?([x]), do: is_integer(x)

  defp ascending_integers?([x | [y | _] = rest]) when is_integer(x) and is_integer(y) and x < y,
    do: ascending_integers?(rest)

  defp ascending_integers?(_), do: false

  # -- store helpers

  defp fetch_schedule(table, sid) do
    case :ets.lookup(table, {:schedule, sid}) do
      [{_key, row}] -> row
      [] -> %{seq: 0, last_digest: nil, active: nil}
    end
  end

  defp schedule_snapshot(sid, row, ticks) do
    %{
      schedule_id: sid,
      seq: row.seq,
      last_digest: row.last_digest,
      active: row.active,
      ticks: ticks
    }
  end

  defp tick_key(sid, ts), do: {:tick, sid, ts}

  # Canonical receipt digest: exact-integer field map hashed through the
  # injectable digest seam. Map keys are hashed in term order by
  # term_to_binary, so the digest is deterministic for equal maps.
  defp receipt_digest(base) do
    Digest.hex(Digest.hash(:erlang.term_to_binary(base, [:deterministic])))
  end
end

defmodule AshPPlan.Cron.Schedule do
  @first_tick_count 2

  @moduledoc """
  Unified registration gate for autonomic schedules (RFC-CRON-0001 §5
  capability boundaries 2, 4, 6 and §6.1 `TICK_PROJECTED`; WA-L4 capstone).

  `register/2` composes the four existing cron capabilities, in RFC order,
  fail-closed with first refusal wins. It reimplements nothing: every law is
  the named sibling's own, called through its public seam, and every sibling
  refusal surfaces unchanged (no reshaping, no code stamping, no wrapping).

  ## The five composition legs, in order

  1. **RRULE law** — `AshPPlan.Cron.Projector.parse_rrule/1` parses the
     declared rule. Malformed syntax, unknown/duplicate parts, and float
     numerics refuse (CRON-E006 / CRON-E013 classes surface unchanged).
  2. **DST law** — the schedule's declared `:dst_policy` must be present
     (registration strengthens the projector's optional policy into a
     mandatory declared one: `nil` is not one of the five policies) and the
     pre-flight expansion must not refuse. The pre-flight is a real
     `AshPPlan.Cron.Projector.next_ticks/3` call over the caller's declared
     `opts[:horizon_sec]` (exact integer, Projector law); the registration
     carries the first #{@first_tick_count} projected ticks at or after the
     injected `opts[:now]` as `:first_ticks`. Unknown policies, unhandled
     gap/fold ticks, unbounded rules, missing/float horizons, and pinned-table
     range breaches all refuse inside this one sibling call (CRON-E010 /
     CRON-E006 / CRON-E013 surface unchanged). Within the expansion call the
     Projector's own validation order applies.
  3. **Recovery law** — `AshPPlan.Cron.FondPolicy.validate_schedule_policies/2`
     enforces the declare-time CRON-E011 gate, including the CRON-E012
     constants law (the schedule's `:k_max` against the Lease declared
     constants, read through `AshPPlan.Cron.Lease.declared_k_max/1` inside
     FondPolicy). Refusals surface unchanged.
  4. **Exclusion law** — the declared `:exclusions` (the exact spec list
     `AshPPlan.Cron.Exclusion.admissible/3` accepts) are validated by running
     them on #{@first_tick_count} probe ticks: the registration's own
     `:first_ticks`, so the gate exercises the real declared spans against
     real projected ticks (CRON-E007 surface, refusals surface unchanged).
     Span syntax is validated even when zero ticks exist in the window
     (`admissible/3` normalizes the exclusion list before partitioning).
     An excluded probe tick is NOT a refusal: exclusion dominance is lawful,
     and the split is sealed into the exclusion proof digest.
  5. **Ulysses amendment law (presence)** — the schedule declares the fields
     its later amendment gate consumes: `:cool_down_sec` must be a positive
     exact integer and `:trust_co_sig_verified` must be present. Presence
     only: the verified co-signature is the caller's real verification at
     amendment time (`AshPPlan.Cron.Exclusion.amend_exclusion/3` consumes
     that verification RESULT); registration performs no crypto and does not
     require the flag to be `true` — a declared `false` registers lawfully
     and the flag's value flows to the amendment gate unchanged.

  ## Time, precision, and identity law

  All time is injected: `opts[:now]` (exact integer UTC epoch seconds) and
  `opts[:horizon_sec]` (exact positive integer UTC epoch seconds). There is
  no wall-clock read and no float anywhere in this module; float spellings in
  sibling field positions refuse through the owning sibling (CRON-E013). The
  registration is a deterministic function of `(schedule, opts)`:
  `:schedule_id` is `opts[:schedule_id]` when given, otherwise the canonical
  content digest of the schedule map itself — computed through the repo's
  `AshPPlan.Digest` seam with the same expression `AshPPlan.Cron.Lease` uses
  for receipt digests (map keys are hashed in term order, so equal maps
  produce equal ids). `:registered_at` is the injected `:now`.

  ## Refusal idiom

  Sibling refusals pass through byte-unchanged (`AshPPlan.Cron.Lease` /
  `AshPPlan.Cron.FondPolicy` carry `:wire_code`, the Projector carries
  `:code`, `AshPPlan.Cron.Exclusion` carries the bare reason — all as the
  sibling shaped them). Schedule-owned refusals follow the repository idiom
  `{:error, %{code: "CRON-Ennn", reason: atom, detail: map}}`: CRON-E010 for
  the missing declared policy, CRON-E013 for a float `:cool_down_sec`
  (RFC-CRON-0001 §3.2 exact-integer duration law), CRON-E007 for the
  remaining Ulysses amendment presence violations, and CRON-E006 for a
  non-map schedule / non-keyword opts request shape.
  """

  alias AshPPlan.Cron.Exclusion
  alias AshPPlan.Cron.FondPolicy
  alias AshPPlan.Cron.Projector
  alias AshPPlan.Digest

  @typedoc "Exact integer UTC epoch second."
  @type epoch_sec :: integer()

  @typedoc "Canonical content digest (lowercase hex, the AshPPlan.Digest seam)."
  @type digest :: String.t()

  @typedoc "A schedule is pure declared data; every field is validated by a sibling."
  @type schedule :: map()

  @typedoc "The deterministic registration returned by `register/2` on success."
  @type registration :: %{
          required(:schedule_id) => term(),
          required(:rrule) => String.t(),
          required(:dst_policy) => Projector.dst_policy(),
          required(:recovery_policy) => AshPPlan.Cron.Lease.recovery_policy(),
          required(:k_max) => integer(),
          required(:exclusion_count) => non_neg_integer(),
          required(:first_ticks) => [epoch_sec()],
          required(:registered_at) => epoch_sec(),
          required(:proofs) => %{
            rrule: digest(),
            dst: digest(),
            recovery: digest(),
            exclusion: digest()
          }
        }

  @typedoc "Refusal: sibling refusals pass through unchanged; gate refusals carry :code."
  @type refusal :: {:error, map()}

  @doc """
  Registers `schedule` after all five law legs pass, in RFC order,
  first refusal wins.

  `opts`:

  - `:now` — required, exact integer UTC epoch seconds (injected clock);
    floats and absences refuse through `Projector.next_ticks/3` (CRON-E013).
  - `:horizon_sec` — required, exact positive integer UTC epoch seconds
    bounding the pre-flight expansion; Projector law applies unchanged.
  - `:schedule_id` — optional explicit identity; when absent the id is the
    canonical content digest of the schedule map (deterministic: two
    registrations of equal schedules carry the same id regardless of `:now`).

  Returns `{:ok, registration}` with the deterministic identity, the content
  fields, the first ticks, the injected registration instant, and the four
  per-capability proof digests (each is the canonical content digest of the
  exact ok term the named sibling returned). Returns `{:error, map()}` —
  the first refusing sibling's refusal unchanged, or a Schedule-owned
  `{:error, %{code: _, reason: _, detail: _}}` for the gate's own laws.

  ## Examples

      iex> schedule = %{
      ...>   rrule: "FREQ=WEEKLY;BYDAY=MO;COUNT=4",
      ...>   start_utc_sec: 1_767_621_600,
      ...>   tz: "America/Los_Angeles",
      ...>   dst_policy: :skip_gap,
      ...>   recovery_policy: :skip_missed_emit_receipt,
      ...>   k_max: 0,
      ...>   exclusions: [],
      ...>   cool_down_sec: 300,
      ...>   trust_co_sig_verified: false
      ...> }
      iex> {:ok, reg} =
      ...>   AshPPlan.Cron.Schedule.register(schedule,
      ...>     now: 1_768_226_400,
      ...>     horizon_sec: 1_769_436_000
      ...>   )
      iex> {reg.recovery_policy, reg.k_max, reg.first_ticks, reg.registered_at}
      {:skip_missed_emit_receipt, 0, [1768226400, 1768831200], 1768226400}
      iex> byte_size(reg.schedule_id)
      128
      iex> map_size(reg.proofs)
      4
      iex> {:ok, named} =
      ...>   AshPPlan.Cron.Schedule.register(schedule,
      ...>     now: 1_768_226_400,
      ...>     horizon_sec: 1_769_436_000,
      ...>     schedule_id: "weekly-cron"
      ...>   )
      iex> named.schedule_id
      "weekly-cron"

      iex> {:error, refusal} =
      ...>   AshPPlan.Cron.Schedule.register(
      ...>     %{rrule: "NOT_A_RULE", dst_policy: :skip_gap},
      ...>     now: 1_768_226_400,
      ...>     horizon_sec: 1_769_436_000
      ...>   )
      iex> {refusal.code, refusal.reason}
      {"CRON-E006", :refuse_invalid_or_unbounded_rrule}
  """
  @spec register(term(), term()) :: {:ok, registration()} | refusal()
  def register(schedule, opts \\ [])

  def register(schedule, opts) when is_map(schedule) and is_list(opts) do
    if Keyword.keyword?(opts) do
      with {:ok, rule} <- Projector.parse_rrule(Map.get(schedule, :rrule)),
           {:ok, _policy} <- declared_dst_policy(schedule),
           {:ok, ticks} <-
             Projector.next_ticks(schedule, opts[:now], horizon_sec: opts[:horizon_sec]),
           {:ok, fond_proof} <- FondPolicy.validate_schedule_policies(schedule),
           exclusions = Map.get(schedule, :exclusions, []),
           first_ticks = Enum.take(ticks, @first_tick_count),
           {:ok, exclusion_split} <- Exclusion.admissible(first_ticks, exclusions),
           :ok <- ulysses_presence(schedule) do
        {:ok, registration(schedule, opts, rule, ticks, first_ticks, fond_proof, exclusion_split)}
      end
    else
      {:error,
       %{
         code: "CRON-E006",
         reason: :invalid_registration_request,
         detail: %{schedule: inspect(schedule), opts: inspect(opts)}
       }}
    end
  end

  # Typed-refusal law: a non-map schedule or non-keyword opts is a typed
  # rejection, never a FunctionClauseError.
  def register(schedule, opts) do
    {:error,
     %{
       code: "CRON-E006",
       reason: :invalid_registration_request,
       detail: %{schedule: inspect(schedule), opts: inspect(opts)}
     }}
  end

  # -- leg 2: declared DST policy presence (Schedule-owned CRON-E010) --------
  #
  # Membership in the five policies is the Projector's law, enforced inside
  # the pre-flight expansion (validate_dst_policy runs there); this gate owns
  # only PRESENCE: nil is lawful to Projector.expand/2 but is not a declared
  # policy, so registration refuses it before the expansion.

  defp declared_dst_policy(schedule) do
    case Map.fetch(schedule, :dst_policy) do
      {:ok, nil} ->
        {:error,
         %{
           code: "CRON-E010",
           reason: :missing_dst_policy,
           detail: %{field: :dst_policy, missing: true}
         }}

      {:ok, policy} ->
        {:ok, policy}

      :error ->
        {:error,
         %{
           code: "CRON-E010",
           reason: :missing_dst_policy,
           detail: %{field: :dst_policy, missing: true}
         }}
    end
  end

  # -- leg 5: Ulysses amendment field presence (Schedule-owned) --------------

  defp ulysses_presence(schedule) do
    with {:ok, _cool_down} <- declared_cool_down(schedule),
         :ok <- declared_cosig_flag(schedule) do
      :ok
    end
  end

  # :cool_down_sec must be present and a positive exact integer. Floats take
  # the CRON-E013 precision class (RFC-CRON-0001 §3.2 exact-integer duration
  # law); every other non-(positive integer) takes the CRON-E007 class of the
  # Ulysses amendment family.
  defp declared_cool_down(schedule) do
    case Map.fetch(schedule, :cool_down_sec) do
      {:ok, value} when is_integer(value) and value >= 1 ->
        {:ok, value}

      {:ok, value} when is_float(value) ->
        {:error,
         %{
           code: "CRON-E013",
           reason: :refuse_precision_or_duration_violation,
           detail: %{field: :cool_down_sec, value: value}
         }}

      {:ok, value} ->
        {:error,
         %{
           code: "CRON-E007",
           reason: :ulysses_cool_down_invalid,
           detail: %{field: :cool_down_sec, value: value}
         }}

      :error ->
        {:error,
         %{
           code: "CRON-E007",
           reason: :ulysses_cool_down_missing,
           detail: %{field: :cool_down_sec, missing: true}
         }}
    end
  end

  # Presence only: the VALUE is the caller's real verification result and
  # flows unchanged to Exclusion.amend_exclusion/3's :trust_co_sig_verified
  # opt at amendment time. Registration never inspects it (a declared false
  # registers lawfully); the flag's absence is the refusal.
  defp declared_cosig_flag(schedule) do
    if Map.has_key?(schedule, :trust_co_sig_verified) do
      :ok
    else
      {:error,
       %{
         code: "CRON-E007",
         reason: :ulysses_purpose_trust_cosig_missing,
         detail: %{field: :trust_co_sig_verified, trust_co_sig_verified: :missing}
       }}
    end
  end

  # -- the deterministic registration map ------------------------------------

  defp registration(schedule, opts, rule, ticks, first_ticks, fond_proof, exclusion_split) do
    %{
      schedule_id: opts[:schedule_id] || canonical_digest(schedule),
      rrule: Map.fetch!(schedule, :rrule),
      dst_policy: Map.fetch!(schedule, :dst_policy),
      recovery_policy: Map.fetch!(schedule, :recovery_policy),
      k_max: Map.fetch!(schedule, :k_max),
      exclusion_count: length(Map.get(schedule, :exclusions, [])),
      first_ticks: first_ticks,
      registered_at: opts[:now],
      proofs: %{
        rrule: canonical_digest(rule),
        dst: canonical_digest(ticks),
        recovery: canonical_digest(fond_proof),
        exclusion: canonical_digest(exclusion_split)
      }
    }
  end

  # Canonical content digest through the injectable digest seam — the same
  # idiom `AshPPlan.Cron.Lease` uses for receipt digests: map keys are hashed
  # in term order by term_to_binary, so the digest is deterministic for equal
  # terms (no wall clock, no pid, no reference anywhere in the inputs).
  defp canonical_digest(term) do
    Digest.hex(Digest.hash(:erlang.term_to_binary(term, [:deterministic])))
  end
end
