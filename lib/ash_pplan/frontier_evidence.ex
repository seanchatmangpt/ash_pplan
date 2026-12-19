defmodule AshPPlan.FrontierEvidence do
  @moduledoc """
  Deterministic FrontierEvidence v1 projection for ash_pplan control-plane data.

  The input descriptors and FOND validation results must already exist. This
  adapter performs no Ash action, lifecycle transition, job scheduling,
  Reactor execution, or continuation resume. It preserves ash_pplan's descriptive
  SELECT/CONSTRUCT boundary while making that evidence portable to a downstream
  admission court.
  """

  @schema "frontier-evidence/v1"
  @producer "ash_pplan"
  @authority_ceiling "CONSTRUCT"

  @spec from_control_plane(map(), term(), keyword()) :: map()
  def from_control_plane(control_plane, fond_validation, opts \\ []) when is_map(control_plane) do
    producer_head = Keyword.fetch!(opts, :producer_head)
    standing = Keyword.get(opts, :standing, "CANDIDATE")

    evidence = %{
      control_plane: control_plane,
      fond_validation: fond_validation
    }

    body = %{
      schema: @schema,
      producer: @producer,
      producer_head: producer_head,
      standing: standing,
      authority_ceiling: @authority_ceiling,
      evidence: evidence,
      refused: [
        "ash_action_execution",
        "state_transition",
        "job_schedule",
        "reactor_execution",
        "actuation_authority"
      ]
    }

    Map.put(body, :artifact_hash, fingerprint(body))
  end

  @doc """
  Verifies that a FrontierEvidence v1 envelope's `:artifact_hash` matches its canonical payload.
  """
  @spec verify(map()) :: {:ok, map()} | {:refusal, :digest_mismatch}
  def verify(%{} = envelope) do
    has_atom = Map.has_key?(envelope, :artifact_hash)
    has_str = Map.has_key?(envelope, "artifact_hash")

    if has_atom and has_str do
      {:refusal, :digest_mismatch}
    else
      claimed =
        if has_atom,
          do: Map.get(envelope, :artifact_hash),
          else: Map.get(envelope, "artifact_hash")

      computed =
        envelope
        |> Map.delete(:artifact_hash)
        |> Map.delete("artifact_hash")
        |> fingerprint()

      if is_binary(claimed) and claimed == computed do
        {:ok, envelope}
      else
        {:refusal, :digest_mismatch}
      end
    end
  end

  def verify(_), do: {:refusal, :digest_mismatch}

  defp fingerprint(term) do
    term
    |> canonical_term()
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha512, &1))
    |> Base.url_encode64(padding: false)
    |> then(&("ni:///sha-512;" <> &1))
  end

  defp canonical_term(%mod{} = struct),
    do: {:struct, mod, struct |> Map.from_struct() |> canonical_term()}

  defp canonical_term(map) when is_map(map) do
    pairs =
      map
      |> Enum.map(fn {key, value} -> {to_string(key), canonical_term(value)} end)
      |> Enum.sort()

    {:map, pairs}
  end

  defp canonical_term(list) when is_list(list),
    do: {:list, Enum.map(list, &canonical_term/1)}

  defp canonical_term(tuple) when is_tuple(tuple),
    do: {:tuple, tuple |> Tuple.to_list() |> Enum.map(&canonical_term/1)}

  defp canonical_term(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp canonical_term(other), do: other
end

defmodule AshPPlan.Breaker do
  @moduledoc """
  Fail-closed 3-state blast-radius circuit breaker (RFC-HWC-0001 §3.2/§3.3, §6.2 M_CB;
  wire codes HWC-E008 / HWC-E009 / HWC-E011 / HWC-E015).

  State machine: `:closed -> :open_tripped -> :half_open_probe -> :closed`.

  - **CLOSED**: `admit/3` projects each per-dimension integer cost onto the
    cumulative window and refuses atomically (tripping the breaker) when any
    projected spend exceeds its exact-integer ceiling. Every admitted actuation
    resets the consecutive-refusal counter.
  - **OPEN_TRIPPED**: every admit refuses (`HWC-E008`, reason
    `:breaker_open_tripped`). Entry records a trip receipt carrying the trip
    reason, projected-vs-ceiling integers, `actuations_halted: true` and
    `reset_requires_purpose_trust_cosig: true`.
  - **OPEN_TRIPPED -> HALF_OPEN_PROBE**: gated by `request_probe/4` — allowed
    ONLY after the injected cool-down has elapsed (`now >= tripped_at +
    cool_down`, exact integer epoch seconds) AND a non-empty remediation-proof
    digest is supplied. ONE caller-supplied probe MFA then runs; a pass
    restores CLOSED with window counters reset to zero, any anomaly re-latches
    OPEN_TRIPPED with a fresh trip receipt.
  - Any other OPEN_TRIPPED -> CLOSED path (`force_reset/2`) is refused
    `HWC-E009` (`:unauthorized_breaker_reset`).

  Trips (`HWC-E008` family): blast-radius ceiling breach, consecutive-refusal
  spike >= `r_max`, caller-reported clearance breach (`HWC-E015`), probe
  anomaly.

  ## Determinism law

  This library never reads the wall clock. Every state-transitioning call
  takes `now:` as an exact integer UTC epoch second, injected by the caller;
  a call without `now:` is refused (`:missing_injected_now`). Timestamps
  recorded in receipts are exactly the injected integers.

  ## Reentrancy constraint

  The probe MFA runs inside the breaker process and MUST NOT call back into
  the same breaker (`GenServer.call` to self deadlocks).

  ## Compiler seam

  Intended call point: an actuation pre-gate, e.g.
  `AshPPlan.Breaker.admit(breaker, cost_map, now: t)` before dispatch. No
  existing module was edited (lane ownership); the seam is disclosed here.
  """

  use GenServer

  @enforce_keys [
    :breaker_id,
    :policy,
    :r_max,
    :cool_down,
    :state,
    :window,
    :consecutive_refusals
  ]

  defstruct [
    :breaker_id,
    :policy,
    :r_max,
    :cool_down,
    :state,
    :window,
    :consecutive_refusals,
    :trip_receipt,
    :tripped_at
  ]

  @type state_name :: :closed | :open_tripped | :half_open_probe
  @type dimension :: term()
  @type policy :: %{optional(dimension()) => non_neg_integer()}
  @type cost_map :: %{optional(dimension()) => non_neg_integer()}
  @type epoch_seconds :: non_neg_integer()
  @type trip_reason :: :ceiling_breach | :refusal_spike | :clearance_breach | :probe_failed
  @type probe :: {module(), atom(), [term()]}
  @type trip_receipt :: %{
          required(:breaker_id) => term(),
          required(:prior_state) => state_name(),
          required(:new_state) => state_name(),
          required(:refusal_code) => String.t(),
          required(:reason) => trip_reason(),
          required(:actuations_halted) => true,
          required(:reset_requires_purpose_trust_cosig) => true,
          required(:tripped_at) => epoch_seconds(),
          optional(:dimension) => dimension(),
          optional(:projected) => cost_map(),
          optional(:ceiling) => policy(),
          optional(:detail) => term()
        }

  # -- lifecycle

  @doc """
  Starts a breaker. Required option: `policy` (static `%{dimension => integer
  ceiling}` map). Options: `breaker_id` (default `:breaker`), `r_max`
  (consecutive-refusal spike threshold, integer >= 1, default 3), `cool_down`
  (integer epoch seconds >= 0, default 300), `name`.

  A float ceiling refuses at start (`HWC-E011` precision refusal) — the
  zero-float law is enforced on the policy map before the process accepts a
  single admit.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) when is_list(opts) do
    # Fail-closed BEFORE spawn: on this OTP, init {:stop, reason} from a
    # start_link'd GenServer kills the linked caller with the raw reason,
    # so the typed refusal must be produced without a process handshake.
    with {:ok, _policy} <- validate_policy(Keyword.get(opts, :policy, %{})),
         :ok <- validate_r_max(Keyword.get(opts, :r_max, 3)),
         :ok <- validate_cool_down(Keyword.get(opts, :cool_down, 300)) do
      GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name))
    end
  end

  @impl true
  def init(opts) do
    policy = Keyword.get(opts, :policy, %{})
    breaker_id = Keyword.get(opts, :breaker_id, :breaker)
    r_max = Keyword.get(opts, :r_max, 3)
    cool_down = Keyword.get(opts, :cool_down, 300)

    with {:ok, policy} <- validate_policy(policy),
         :ok <- validate_r_max(r_max),
         :ok <- validate_cool_down(cool_down) do
      {:ok,
       %__MODULE__{
         breaker_id: breaker_id,
         policy: policy,
         r_max: r_max,
         cool_down: cool_down,
         state: :closed,
         window: Map.new(policy, fn {dim, _ceiling} -> {dim, 0} end),
         consecutive_refusals: 0,
         trip_receipt: nil,
         tripped_at: nil
       }}
    else
      # The reason inside `{:stop, reason}` is the bare refusal map:
      # `{:stop, {:error, map}}` would surface to the caller (through
      # GenServer.start_link) as a double-wrapped `{:error, {:error, map}}`.
      {:error, reason} -> {:stop, reason}
    end
  end

  # -- public API

  @doc """
  Gates one actuation of `cost_map` (exact-integer per-dimension spend)
  against the cumulative window and the static ceiling policy.

  Returns `{:ok, receipt}` with the projected window when the actuation fits;
  returns a typed refusal and leaves zero state delta when it does not. A
  ceiling breach trips the breaker atomically: the refusal carries the trip
  receipt and the projected-vs-ceiling integers, and every subsequent admit
  refuses while the breaker is OPEN_TRIPPED.

  `opts` must carry `now:` (exact integer UTC epoch second).
  """
  @spec admit(GenServer.server(), cost_map(), keyword()) ::
          {:ok, map()} | {:error, map()}
  def admit(server, cost_map, opts \\ []) do
    with {:ok, now} <- require_now(opts) do
      GenServer.call(server, {:admit, cost_map, now})
    end
  end

  @doc """
  Records one caller-observed downstream refusal. When the consecutive count
  reaches `r_max` while CLOSED, the breaker trips (`:refusal_spike`,
  `HWC-E008`). `opts` must carry `now:`.
  """
  @spec report_refusal(GenServer.server(), keyword()) :: {:ok, map()}
  def report_refusal(server, opts \\ []) do
    with {:ok, now} <- require_now(opts) do
      GenServer.call(server, {:report_refusal, now})
    end
  end

  @doc """
  Trips the breaker immediately on a caller-reported clearance breach
  (`HWC-E015`). `opts` must carry `now:`.
  """
  @spec report_clearance_breach(GenServer.server(), term(), keyword()) ::
          {:ok, %{state: :open_tripped, trip: trip_receipt()}}
  def report_clearance_breach(server, detail, opts \\ []) do
    with {:ok, now} <- require_now(opts) do
      GenServer.call(server, {:report_clearance_breach, detail, now})
    end
  end

  @doc """
  The ONLY lawful recovery path from OPEN_TRIPPED.

  Requires (a) the injected cool-down elapsed: `now >= tripped_at +
  cool_down`, (b) a non-empty binary remediation-proof digest, and (c) a
  caller-supplied probe MFA `{mod, fun, args}` (a real collaborator, run
  once, inside the breaker process). A probe pass (`:ok` or `{:ok, _}`)
  restores CLOSED with window counters reset; any other result — or a
  raise/throw from the probe — re-latches OPEN_TRIPPED with a fresh trip
  receipt whose `tripped_at` restarts the cool-down.

  Every premature or malformed attempt is refused `HWC-E009` and the breaker
  stays OPEN_TRIPPED.
  """
  @spec request_probe(GenServer.server(), probe(), term(), keyword()) ::
          {:ok, map()} | {:error, map()}
  def request_probe(server, probe, remediation_digest, opts \\ []) do
    with {:ok, now} <- require_now(opts) do
      GenServer.call(server, {:request_probe, probe, remediation_digest, now})
    end
  end

  @doc """
  Attempts a direct OPEN_TRIPPED -> CLOSED reset outside the probe gate.

  This is always refused with the typed unauthorized-reset refusal
  (`HWC-E009`); the breaker state is unchanged. The only lawful recovery is
  `request_probe/4`.
  """
  @spec force_reset(GenServer.server()) :: {:error, map()}
  def force_reset(server), do: GenServer.call(server, :force_reset)

  @doc "Returns the breaker's observable state: state name, window counters, consecutive refusals and the last trip receipt."
  @spec status(GenServer.server()) :: map()
  def status(server), do: GenServer.call(server, :status)

  # -- handle_call

  @impl true
  def handle_call({:admit, cost_map, now}, _from, %__MODULE__{} = breaker) do
    with {:ok, now} <- validate_now(now),
         :ok <- validate_cost_map(cost_map, breaker.policy) do
      case breaker.state do
        :closed -> admit_closed(breaker, cost_map, now)
        :open_tripped -> {:reply, {:error, open_error(breaker)}, breaker}
        :half_open_probe -> {:reply, {:error, probe_in_flight_error()}, breaker}
      end
    else
      {:error, _} = err -> {:reply, err, breaker}
    end
  end

  def handle_call({:report_refusal, now}, _from, %__MODULE__{} = breaker) do
    with {:ok, now} <- validate_now(now) do
      count = breaker.consecutive_refusals + 1

      if breaker.state == :closed and count >= breaker.r_max do
        {tripped, receipt} = trip(breaker, :refusal_spike, now, %{})

        {:reply, {:ok, %{consecutive_refusals: count, state: :open_tripped, trip: receipt}},
         tripped}
      else
        {:reply, {:ok, %{consecutive_refusals: count, state: breaker.state, trip: nil}},
         %{breaker | consecutive_refusals: count}}
      end
    else
      {:error, _} = err -> {:reply, err, breaker}
    end
  end

  def handle_call({:report_clearance_breach, detail, now}, _from, %__MODULE__{} = breaker) do
    with {:ok, now} <- validate_now(now) do
      if breaker.state in [:closed, :half_open_probe] do
        {tripped, receipt} = trip(breaker, :clearance_breach, now, %{detail: detail})
        {:reply, {:ok, %{state: :open_tripped, trip: receipt}}, tripped}
      else
        {:reply, {:ok, %{state: breaker.state, trip: breaker.trip_receipt}}, breaker}
      end
    else
      {:error, _} = err -> {:reply, err, breaker}
    end
  end

  def handle_call({:request_probe, probe, digest, now}, _from, %__MODULE__{} = breaker) do
    with {:ok, now} <- validate_now(now),
         :ok <- validate_probe_request(probe, digest) do
      case breaker.state do
        :closed ->
          {:reply, {:error, not_tripped_error()}, breaker}

        :half_open_probe ->
          {:reply, {:error, probe_in_flight_error()}, breaker}

        :open_tripped ->
          elapsed = now - breaker.tripped_at

          if elapsed >= breaker.cool_down do
            run_probe(%{breaker | state: :half_open_probe}, probe, digest, now)
          else
            {:reply,
             {:error,
              %{
                reason: :cool_down_not_elapsed,
                refusal_code: "HWC-E009",
                breaker_state: :open_tripped,
                cool_down: breaker.cool_down,
                tripped_at: breaker.tripped_at,
                now: now,
                elapsed: elapsed
              }}, breaker}
          end
      end
    else
      {:error, _} = err -> {:reply, err, breaker}
    end
  end

  def handle_call(:force_reset, _from, %__MODULE__{} = breaker) do
    err =
      case breaker.state do
        :open_tripped ->
          %{
            reason: :unauthorized_breaker_reset,
            refusal_code: "HWC-E009",
            breaker_state: :open_tripped,
            required: [:cool_down_elapsed, :remediation_proof, :probe_pass]
          }

        :half_open_probe ->
          probe_in_flight_error()

        :closed ->
          not_tripped_error()
      end

    {:reply, {:error, err}, breaker}
  end

  def handle_call(:status, _from, %__MODULE__{} = breaker) do
    {:reply,
     %{
       breaker_id: breaker.breaker_id,
       state: breaker.state,
       policy: breaker.policy,
       window: breaker.window,
       consecutive_refusals: breaker.consecutive_refusals,
       r_max: breaker.r_max,
       cool_down: breaker.cool_down,
       trip_receipt: breaker.trip_receipt,
       tripped_at: breaker.tripped_at
     }, breaker}
  end

  # -- admit (CLOSED)

  defp admit_closed(%__MODULE__{} = breaker, cost_map, now) do
    projected =
      Enum.reduce(cost_map, breaker.window, fn {dim, cost}, window ->
        Map.update!(window, dim, &(&1 + cost))
      end)

    breach =
      cost_map
      |> Map.keys()
      |> Enum.sort()
      |> Enum.find(:__missing__, fn dim ->
        Map.fetch!(projected, dim) > Map.fetch!(breaker.policy, dim)
      end)

    case breach do
      :__missing__ ->
        receipt = %{
          breaker_id: breaker.breaker_id,
          state: :closed,
          projected: projected,
          ceiling: breaker.policy,
          admitted_at: now
        }

        {:reply, {:ok, receipt}, %{breaker | window: projected, consecutive_refusals: 0}}

      dim ->
        {tripped, receipt} =
          trip(breaker, :ceiling_breach, now, %{
            dimension: dim,
            projected: %{dim => Map.fetch!(projected, dim)},
            ceiling: %{dim => Map.fetch!(breaker.policy, dim)}
          })

        {:reply,
         {:error,
          %{
            reason: :blast_radius_ceiling_breach,
            refusal_code: "HWC-E008",
            breaker_state: :open_tripped,
            dimension: dim,
            projected: Map.fetch!(projected, dim),
            ceiling: Map.fetch!(breaker.policy, dim),
            trip: receipt
          }}, tripped}
    end
  end

  # -- probe execution (HALF_OPEN_PROBE, runs inside the breaker process)

  defp run_probe(%__MODULE__{state: :half_open_probe} = breaker, {m, f, a}, digest, now) do
    result =
      try do
        apply(m, f, a)
      rescue
        e -> {:error, %{reason: :probe_raised, exception: Exception.format(:error, e)}}
      catch
        kind, value -> {:error, %{reason: :probe_threw, kind: kind, value: inspect(value)}}
      end

    case result do
      :ok ->
        recover(breaker, digest, result, now)

      {:ok, _value} ->
        recover(breaker, digest, result, now)

      anomaly ->
        {tripped, receipt} = trip(breaker, :probe_failed, now, %{detail: anomaly})

        {:reply,
         {:error,
          %{
            reason: :probe_failed,
            refusal_code: "HWC-E008",
            breaker_state: :open_tripped,
            probe_result: anomaly,
            trip: receipt
          }}, tripped}
    end
  end

  defp recover(breaker, digest, probe_result, now) do
    receipt = %{
      breaker_id: breaker.breaker_id,
      prior_state: :half_open_probe,
      state: :closed,
      remediation_digest: digest,
      probe_result: probe_result,
      recovered_at: now
    }

    reset_window = Map.new(breaker.policy, fn {dim, _ceiling} -> {dim, 0} end)

    {:reply, {:ok, receipt},
     %{
       breaker
       | state: :closed,
         window: reset_window,
         consecutive_refusals: 0,
         tripped_at: nil
     }}
  end

  # -- trip

  defp trip(%__MODULE__{} = breaker, reason, now, extras) do
    receipt =
      Map.merge(
        %{
          breaker_id: breaker.breaker_id,
          prior_state: breaker.state,
          new_state: :open_tripped,
          refusal_code: trip_refusal_code(reason),
          reason: reason,
          actuations_halted: true,
          reset_requires_purpose_trust_cosig: true,
          tripped_at: now
        },
        extras
      )

    {%{
       breaker
       | state: :open_tripped,
         trip_receipt: receipt,
         tripped_at: now,
         consecutive_refusals: 0
     }, receipt}
  end

  defp trip_refusal_code(:clearance_breach), do: "HWC-E015"
  defp trip_refusal_code(_reason), do: "HWC-E008"

  defp open_error(breaker) do
    %{
      reason: :breaker_open_tripped,
      refusal_code: "HWC-E008",
      breaker_state: :open_tripped,
      trip: breaker.trip_receipt
    }
  end

  defp probe_in_flight_error do
    %{
      reason: :breaker_probe_in_flight,
      refusal_code: "HWC-E008",
      breaker_state: :half_open_probe
    }
  end

  defp not_tripped_error do
    %{
      reason: :breaker_not_tripped,
      refusal_code: "HWC-E009",
      breaker_state: :closed
    }
  end

  # -- validation (fail-closed, deterministic order)

  defp require_now(opts) do
    case Keyword.fetch(opts, :now) do
      {:ok, now} -> {:ok, now}
      :error -> {:error, %{reason: :missing_injected_now, breaker_law: :determinism}}
    end
  end

  defp validate_now(now) when is_integer(now) and now >= 0, do: {:ok, now}
  defp validate_now(now), do: {:error, %{reason: :invalid_injected_now, now: now}}

  defp validate_policy(policy) when is_map(policy) do
    policy
    |> Enum.sort(fn {a, _}, {b, _} -> a < b end)
    |> Enum.reduce_while(:ok, fn {dim, ceiling}, :ok ->
      cond do
        is_float(ceiling) ->
          {:halt,
           {:error,
            %{
              reason: :float_precision_refused,
              refusal_code: "HWC-E011",
              dimension: dim,
              value: ceiling
            }}}

        not is_integer(ceiling) or ceiling < 0 ->
          {:halt, {:error, %{reason: :invalid_ceiling, dimension: dim, value: ceiling}}}

        true ->
          {:cont, :ok}
      end
    end)
    |> case do
      :ok -> {:ok, policy}
      {:error, _} = err -> err
    end
  end

  defp validate_policy(policy), do: {:error, %{reason: :invalid_policy, policy: policy}}

  defp validate_r_max(r_max) when is_integer(r_max) and r_max >= 1, do: :ok
  defp validate_r_max(r_max), do: {:error, %{reason: :invalid_r_max, r_max: r_max}}

  defp validate_cool_down(cool_down) when is_integer(cool_down) and cool_down >= 0, do: :ok

  defp validate_cool_down(cool_down),
    do: {:error, %{reason: :invalid_cool_down, cool_down: cool_down}}

  defp validate_cost_map(cost_map, policy) when is_map(cost_map) do
    cost_map
    |> Enum.sort(fn {a, _}, {b, _} -> a < b end)
    |> Enum.reduce_while(:ok, fn {dim, cost}, :ok ->
      cond do
        is_float(cost) ->
          {:halt,
           {:error,
            %{
              reason: :float_precision_refused,
              refusal_code: "HWC-E011",
              dimension: dim,
              value: cost
            }}}

        not is_integer(cost) or cost < 0 ->
          {:halt, {:error, %{reason: :invalid_cost, dimension: dim, value: cost}}}

        not Map.has_key?(policy, dim) ->
          {:halt,
           {:error, %{reason: :undeclared_dimension, dimension: dim, declared: Map.keys(policy)}}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  defp validate_cost_map(cost_map, _policy),
    do: {:error, %{reason: :invalid_cost_map, cost_map: cost_map}}

  defp validate_probe_request(probe, digest) do
    cond do
      not valid_probe_mfa?(probe) ->
        {:error, %{reason: :invalid_probe_request, refusal_code: "HWC-E009", probe: probe}}

      not is_binary(digest) or digest == "" ->
        {:error,
         %{
           reason: :invalid_remediation_proof,
           refusal_code: "HWC-E009",
           remediation_digest: digest
         }}

      true ->
        :ok
    end
  end

  defp valid_probe_mfa?({m, f, a}) when is_atom(m) and is_atom(f) and is_list(a), do: true
  defp valid_probe_mfa?(_probe), do: false
end
