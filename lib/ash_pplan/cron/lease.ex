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
    with :ok <- valid_tick_seq(opts[:tick_seq]),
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
    with :ok <- valid_now(opts[:now]) do
      GenServer.call(server, {:complete, schedule_id, scheduled_utc_sec, opts[:now]})
    end
  end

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
    end
  end

  # The schedule row is always persisted from the returned tuple: a refusing
  # acquire rewrites nothing of its own request (zero partial mutation), but
  # it may legitimately complete the PRIOR lease through the expiry sweep —
  # that transition (terminal tick seal + cleared active lease + advanced
  # digest chain) must survive the refusal or compensation could fire twice.
  @impl true
  def handle_call({:acquire, sid, ts, opts}, _from, %__MODULE__{table: table} = state) do
    {reply, schedule_row} = acquire_locked(sid, ts, opts, table)
    :ets.insert(table, {{:schedule, sid}, schedule_row})
    {:reply, reply, state}
  end

  @impl true
  def handle_call({:complete, sid, ts, now}, _from, %__MODULE__{table: table} = state) do
    {reply, schedule_row} = complete_locked(sid, ts, now, table)
    :ets.insert(table, {{:schedule, sid}, schedule_row})
    {:reply, reply, state}
  end

  @impl true
  def handle_call({:snapshot, sid}, _from, %__MODULE__{table: table} = state) do
    schedule_row = fetch_schedule(table, sid)

    # :ets.select with a literal binary inside the match-spec head is an
    # invalid match specification on this OTP; match_object with a literal
    # pattern is the equivalent lawful read.
    ticks =
      table
      |> :ets.match_object({{:tick, sid, :_}, :_, :_})
      |> Map.new(fn {{:tick, _sid, ts}, st, receipt} -> {ts, %{state: st, receipt: receipt}} end)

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

      invoke_on_expire(active.on_expire, receipt)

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
      is_nil(active) or active.scheduled_utc_sec != ts ->
        {{:error,
          %{
            reason: :no_active_lease,
            wire_code: nil,
            schedule_id: sid,
            scheduled_utc_sec: ts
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

  defp invoke_on_expire({mod, fun, args}, receipt), do: apply(mod, fun, args ++ [receipt])

  defp invoke_on_expire(nil, _receipt), do: :ok

  # -- classify_missed internals

  defp valid_k_max(policy, k_max) when is_map_key(@fixed_k_max, policy) do
    expected = Map.fetch!(@fixed_k_max, policy)

    if k_max == expected do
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
    Digest.hex(Digest.hash(:erlang.term_to_binary(base)))
  end
end
