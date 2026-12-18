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
    Digest.hex(Digest.hash(:erlang.term_to_binary(term)))
  end
end
