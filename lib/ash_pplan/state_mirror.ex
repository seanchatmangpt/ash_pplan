defmodule AshPPlan.StateMirror do
  @moduledoc """
  OTP `:gen_statem` 4-tuple state mirror `(O*, T, Δ, π(Δ))` per participant.

  Each participant owns an isolated `:gen_statem` process holding the canonical
  4-tuple:

    * `O*` (`o_star`) — policy-sanitized, admitted observation state.
    * `T` (`t`) — append-only, hash-chained transition log of admitted updates.
    * `Δ` (`delta`) — most recently admitted delta.
    * `π(Δ)` (`pi_delta`) — atomic projection of `Δ` produced by the configured
      projector `π`.

  ## Laws

    * **Atomicity**: policy sanitization, `O*` update, `π(Δ)` projection, and `T`
      append succeed together or leave `(O*, T, Δ, π(Δ))` unchanged.
    * **Policy sanitization**: raw deltas are filtered/validated before entering
      `O*`. Refused deltas return `{:error, reason}` without mutating state.
    * **Deterministic snapshot export**: `snapshot/1` and `export_snapshot/1`
      canonicalize map keys recursively and digest the payload through
      `AshPPlan.Digest`, yielding byte-identical JSON and digests for identical
      histories regardless of map key insertion order.
    * **Lifecycle states**: `:active` -> `:parked` -> `:active`, and
      `:active | :parked` -> `:sealed` (terminal, read-only).
  """

  @behaviour :gen_statem

  alias AshPPlan.Digest
  alias AshPPlan.Session.Bridge

  @snapshot_schema "ash_pplan.state_mirror.snapshot.v1"

  @type lifecycle_state :: :active | :parked | :sealed
  @type o_star :: map()
  @type delta :: map()
  @type pi_delta :: term()
  @type transition_entry :: %{
          seq: pos_integer(),
          kind: :delta | :park | :resume | :seal,
          delta: map(),
          pi_delta: term(),
          o_star_digest: String.t(),
          prev_digest: String.t(),
          digest: String.t()
        }
  @type four_tuple :: {o_star(), [transition_entry()], delta(), pi_delta()}

  @type policy ::
          (o_star(), delta(), String.t() -> {:ok, delta()} | {:error, term()})
          | %{
              optional(:allow_keys) => [atom() | String.t()],
              optional(:deny_keys) => [atom() | String.t()],
              optional(:redact_keys) => [atom() | String.t()],
              optional(:redacted_value) => term()
            }
          | nil

  @type projector ::
          (delta(), o_star(), String.t() -> {:ok, pi_delta()} | {:error, term()})
          | (delta(), o_star() -> {:ok, pi_delta()} | {:error, term()})
          | nil

  defmodule Data do
    @moduledoc false
    defstruct [
      :participant_id,
      :policy,
      :projector,
      :bridge,
      :parked_on,
      o_star: %{},
      t: [],
      delta: %{},
      pi_delta: %{},
      seq: 0,
      head_digest: nil
    ]
  end

  # --- Public API ---

  @doc "Child specification for supervising a participant's state mirror."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) when is_list(opts) do
    participant_id = Keyword.fetch!(opts, :participant_id)

    %{
      id: {__MODULE__, participant_id},
      start: {__MODULE__, :start_link, [opts]},
      restart: Keyword.get(opts, :restart, :transient),
      shutdown: 5_000,
      type: :worker
    }
  end

  @doc """
  Starts a `:gen_statem` state mirror for a participant.

  ## Options

    * `:participant_id` (required) — non-empty binary identifying the participant.
    * `:initial_o_star` — initial `O*` map (default `%{}`), sanitized through `:policy`.
    * `:policy` — policy function or declarative map (`:allow_keys`, `:deny_keys`,
      `:redact_keys`, `:redacted_value`).
    * `:projector` — projection function `π` for atomic delta projection.
    * `:bridge` — optional `%{store: store, run_id: run_id, opts: keyword()}` for
      `AshPPlan.Session.Bridge` park/signal delegation.
    * `:name` — optional `:gen_statem` registration name (e.g. `{:local, name}` or
      `{:via, Registry, ...}`).
  """
  @spec start_link(keyword()) :: :gen_statem.start_ret()
  def start_link(opts) when is_list(opts) do
    case Keyword.get(opts, :name) do
      nil -> :gen_statem.start_link(__MODULE__, opts, [])
      name -> :gen_statem.start_link(name, __MODULE__, opts, [])
    end
  end

  @doc "Stops the state mirror process cleanly."
  @spec stop(:gen_statem.server_ref()) :: :ok
  def stop(server), do: :gen_statem.stop(server)

  @doc "Returns the current 4-tuple `{O*, T, Δ, π(Δ)}`."
  @spec state_tuple(:gen_statem.server_ref()) :: four_tuple()
  def state_tuple(server), do: :gen_statem.call(server, :state_tuple)

  @doc "Returns the current lifecycle state and summary metadata."
  @spec status(:gen_statem.server_ref()) :: map()
  def status(server), do: :gen_statem.call(server, :status)

  @doc """
  Atomically sanitizes `delta` through the mirror's policy, updates `O*`,
  computes `π(Δ)`, and appends a hash-chained transition entry to `T`.
  """
  @spec apply_delta(:gen_statem.server_ref(), delta()) ::
          {:ok, %{seq: pos_integer(), tuple: four_tuple(), digest: String.t()}}
          | {:error, term()}
  def apply_delta(server, delta), do: :gen_statem.call(server, {:apply_delta, delta})

  @doc "Transitions the mirror from `:active` to `:parked`, awaiting `signal_name`."
  @spec park(:gen_statem.server_ref(), String.t()) :: {:ok, map()} | {:error, term()}
  def park(server, signal_name) when is_binary(signal_name) do
    :gen_statem.call(server, {:park, signal_name})
  end

  @doc "Delivers `signal_name` with `payload` to resume a `:parked` mirror back to `:active`."
  @spec resume(:gen_statem.server_ref(), String.t(), term()) :: {:ok, map()} | {:error, term()}
  def resume(server, signal_name, payload \\ %{}) when is_binary(signal_name) do
    :gen_statem.call(server, {:resume, signal_name, payload})
  end

  @doc "Seals the mirror into the terminal `:sealed` state; further mutations are refused."
  @spec seal(:gen_statem.server_ref()) :: {:ok, map()} | {:error, term()}
  def seal(server), do: :gen_statem.call(server, :seal)

  @doc "Returns a deterministic, canonicalized snapshot map with its content digest."
  @spec snapshot(:gen_statem.server_ref()) :: map()
  def snapshot(server), do: :gen_statem.call(server, :snapshot)

  @doc "Exports a deterministic canonical JSON snapshot and its SHA-256 hex digest."
  @spec export_snapshot(:gen_statem.server_ref()) ::
          {:ok, %{json: String.t(), digest: String.t(), snapshot: map()}}
  def export_snapshot(server), do: :gen_statem.call(server, :export_snapshot)

  # --- :gen_statem callbacks ---

  @impl :gen_statem
  def callback_mode, do: :handle_event_function

  @impl :gen_statem
  def init(opts) do
    with {:ok, participant_id} <- validate_participant_id(Keyword.get(opts, :participant_id)),
         policy = Keyword.get(opts, :policy),
         projector = Keyword.get(opts, :projector),
         bridge = Keyword.get(opts, :bridge),
         initial_raw = Keyword.get(opts, :initial_o_star, %{}),
         {:ok, initial_o_star} <- sanitize_delta(policy, %{}, initial_raw, participant_id) do
      genesis_digest = compute_digest(%{participant_id: participant_id, o_star: initial_o_star})

      data = %Data{
        participant_id: participant_id,
        policy: policy,
        projector: projector,
        bridge: bridge,
        o_star: initial_o_star,
        t: [],
        delta: %{},
        pi_delta: %{},
        seq: 0,
        head_digest: genesis_digest
      }

      {:ok, :active, data}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl :gen_statem
  def handle_event({:call, from}, :state_tuple, _state, %Data{} = data) do
    {:keep_state_and_data, [{:reply, from, to_tuple(data)}]}
  end

  def handle_event({:call, from}, :status, state, %Data{} = data) do
    reply = %{
      participant_id: data.participant_id,
      state: state,
      seq: data.seq,
      parked_on: data.parked_on,
      head_digest: data.head_digest
    }

    {:keep_state_and_data, [{:reply, from, reply}]}
  end

  def handle_event({:call, from}, :snapshot, state, %Data{} = data) do
    {:keep_state_and_data, [{:reply, from, build_snapshot(state, data)}]}
  end

  def handle_event({:call, from}, :export_snapshot, state, %Data{} = data) do
    snap = build_snapshot(state, data)
    json = canonical_json(snap)

    {:keep_state_and_data,
     [{:reply, from, {:ok, %{json: json, digest: snap.digest, snapshot: snap}}}]}
  end

  def handle_event({:call, from}, {:apply_delta, raw_delta}, :active, %Data{} = data) do
    with {:ok, sanitized_delta} <-
           sanitize_delta(data.policy, data.o_star, raw_delta, data.participant_id),
         next_o_star = Map.merge(data.o_star, sanitized_delta),
         {:ok, projected} <-
           project_delta(data.projector, sanitized_delta, next_o_star, data.participant_id) do
      next_seq = data.seq + 1
      o_star_digest = compute_digest(next_o_star)

      entry_body = %{
        seq: next_seq,
        kind: :delta,
        delta: sanitized_delta,
        pi_delta: projected,
        o_star_digest: o_star_digest,
        prev_digest: data.head_digest
      }

      entry_digest = compute_digest(entry_body)
      entry = Map.put(entry_body, :digest, entry_digest)

      next_data = %Data{
        data
        | o_star: next_o_star,
          t: data.t ++ [entry],
          delta: sanitized_delta,
          pi_delta: projected,
          seq: next_seq,
          head_digest: entry_digest
      }

      reply = {:ok, %{seq: next_seq, tuple: to_tuple(next_data), digest: entry_digest}}
      {:keep_state, next_data, [{:reply, from, reply}]}
    else
      {:error, reason} ->
        {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  def handle_event({:call, from}, {:apply_delta, _raw_delta}, state, _data) do
    {:keep_state_and_data, [{:reply, from, {:error, {:invalid_state, state}}}]}
  end

  def handle_event({:call, from}, {:park, signal_name}, :active, %Data{} = data) do
    with :ok <- maybe_bridge_park(data.bridge, signal_name) do
      next_seq = data.seq + 1
      o_star_digest = compute_digest(data.o_star)

      entry_body = %{
        seq: next_seq,
        kind: :park,
        delta: %{parked_on: signal_name},
        pi_delta: %{lifecycle: :parked, waiting_on: signal_name},
        o_star_digest: o_star_digest,
        prev_digest: data.head_digest
      }

      entry_digest = compute_digest(entry_body)
      entry = Map.put(entry_body, :digest, entry_digest)

      next_data = %Data{
        data
        | parked_on: signal_name,
          t: data.t ++ [entry],
          seq: next_seq,
          head_digest: entry_digest
      }

      reply =
        {:ok, %{state: :parked, parked_on: signal_name, seq: next_seq, digest: entry_digest}}

      {:next_state, :parked, next_data, [{:reply, from, reply}]}
    else
      {:error, reason} ->
        {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  def handle_event({:call, from}, {:park, _signal_name}, state, _data) do
    {:keep_state_and_data, [{:reply, from, {:error, {:invalid_state, state}}}]}
  end

  def handle_event({:call, from}, {:resume, signal_name, payload}, :parked, %Data{} = data) do
    cond do
      signal_name != data.parked_on ->
        {:keep_state_and_data,
         [
           {:reply, from,
            {:error, {:unexpected_signal, expected: data.parked_on, got: signal_name}}}
         ]}

      true ->
        with :ok <- maybe_bridge_signal(data.bridge, signal_name, payload) do
          next_seq = data.seq + 1
          o_star_digest = compute_digest(data.o_star)

          entry_body = %{
            seq: next_seq,
            kind: :resume,
            delta: %{resumed_by: signal_name},
            pi_delta: %{lifecycle: :active, signal: signal_name},
            o_star_digest: o_star_digest,
            prev_digest: data.head_digest
          }

          entry_digest = compute_digest(entry_body)
          entry = Map.put(entry_body, :digest, entry_digest)

          next_data = %Data{
            data
            | parked_on: nil,
              t: data.t ++ [entry],
              seq: next_seq,
              head_digest: entry_digest
          }

          reply =
            {:ok, %{state: :active, resumed_by: signal_name, seq: next_seq, digest: entry_digest}}

          {:next_state, :active, next_data, [{:reply, from, reply}]}
        else
          {:error, reason} ->
            {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
        end
    end
  end

  def handle_event({:call, from}, {:resume, _signal_name, _payload}, state, _data) do
    {:keep_state_and_data, [{:reply, from, {:error, {:invalid_state, state}}}]}
  end

  def handle_event({:call, from}, :seal, state, %Data{} = data)
      when state in [:active, :parked] do
    next_seq = data.seq + 1
    o_star_digest = compute_digest(data.o_star)

    entry_body = %{
      seq: next_seq,
      kind: :seal,
      delta: %{},
      pi_delta: %{lifecycle: :sealed},
      o_star_digest: o_star_digest,
      prev_digest: data.head_digest
    }

    entry_digest = compute_digest(entry_body)
    entry = Map.put(entry_body, :digest, entry_digest)

    next_data = %Data{
      data
      | parked_on: nil,
        t: data.t ++ [entry],
        seq: next_seq,
        head_digest: entry_digest
    }

    reply = {:ok, %{state: :sealed, seq: next_seq, digest: entry_digest}}
    {:next_state, :sealed, next_data, [{:reply, from, reply}]}
  end

  def handle_event({:call, from}, :seal, :sealed, _data) do
    {:keep_state_and_data, [{:reply, from, {:error, {:invalid_state, :sealed}}}]}
  end

  # --- Internal helpers ---

  defp to_tuple(%Data{o_star: o_star, t: t, delta: delta, pi_delta: pi_delta}) do
    {o_star, t, delta, pi_delta}
  end

  defp validate_participant_id(id) when is_binary(id) and byte_size(id) > 0, do: {:ok, id}
  defp validate_participant_id(other), do: {:error, {:invalid_participant_id, other}}

  defp sanitize_delta(_policy, _o_star, raw_delta, _participant_id)
       when not is_map(raw_delta) do
    {:error, {:invalid_delta, :expected_map}}
  end

  defp sanitize_delta(nil, _o_star, raw_delta, _participant_id) do
    {:ok, raw_delta}
  end

  defp sanitize_delta(policy_fn, o_star, raw_delta, participant_id)
       when is_function(policy_fn, 3) do
    case policy_fn.(o_star, raw_delta, participant_id) do
      {:ok, sanitized} when is_map(sanitized) -> {:ok, sanitized}
      {:error, _} = err -> err
      other -> {:error, {:invalid_policy_return, other}}
    end
  end

  defp sanitize_delta(policy_map, _o_star, raw_delta, _participant_id)
       when is_map(policy_map) do
    deny_keys = MapSet.new(Map.get(policy_map, :deny_keys, []))
    allow_keys = Map.get(policy_map, :allow_keys)
    redact_keys = MapSet.new(Map.get(policy_map, :redact_keys, []))
    redacted_value = Map.get(policy_map, :redacted_value, "[REDACTED]")

    denied =
      raw_delta
      |> Map.keys()
      |> Enum.filter(&MapSet.member?(deny_keys, &1))
      |> Enum.sort()

    cond do
      denied != [] ->
        {:error, {:policy_denied_keys, denied}}

      is_list(allow_keys) ->
        allow_set = MapSet.new(allow_keys)

        disallowed =
          raw_delta
          |> Map.keys()
          |> Enum.reject(&MapSet.member?(allow_set, &1))
          |> Enum.sort()

        if disallowed != [] do
          {:error, {:policy_disallowed_keys, disallowed}}
        else
          {:ok, apply_redactions(raw_delta, redact_keys, redacted_value)}
        end

      true ->
        {:ok, apply_redactions(raw_delta, redact_keys, redacted_value)}
    end
  end

  defp sanitize_delta(other, _o_star, _raw_delta, _participant_id) do
    {:error, {:invalid_policy, other}}
  end

  defp apply_redactions(delta, redact_keys, redacted_value) do
    Map.new(delta, fn {k, v} ->
      if MapSet.member?(redact_keys, k), do: {k, redacted_value}, else: {k, v}
    end)
  end

  defp project_delta(nil, sanitized_delta, next_o_star, participant_id) do
    keys = sanitized_delta |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort()

    {:ok,
     %{
       participant_id: participant_id,
       changed_keys: keys,
       o_star_key_count: map_size(next_o_star),
       delta_digest: compute_digest(sanitized_delta)
     }}
  end

  defp project_delta(projector, sanitized_delta, next_o_star, participant_id)
       when is_function(projector, 3) do
    case projector.(sanitized_delta, next_o_star, participant_id) do
      {:ok, projected} -> {:ok, projected}
      {:error, _} = err -> err
      other -> {:error, {:invalid_projector_return, other}}
    end
  end

  defp project_delta(projector, sanitized_delta, next_o_star, _participant_id)
       when is_function(projector, 2) do
    case projector.(sanitized_delta, next_o_star) do
      {:ok, projected} -> {:ok, projected}
      {:error, _} = err -> err
      other -> {:error, {:invalid_projector_return, other}}
    end
  end

  defp project_delta(other, _sanitized_delta, _next_o_star, _participant_id) do
    {:error, {:invalid_projector, other}}
  end

  defp maybe_bridge_park(nil, _signal_name), do: :ok

  defp maybe_bridge_park(%{store: store, run_id: run_id} = bridge, signal_name) do
    opts = Map.get(bridge, :opts, [])

    case Bridge.park(store, run_id, signal_name, opts) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  defp maybe_bridge_signal(nil, _signal_name, _payload), do: :ok

  defp maybe_bridge_signal(%{store: store, run_id: run_id} = bridge, signal_name, payload) do
    opts = Map.get(bridge, :opts, [])

    case Bridge.signal(store, run_id, signal_name, payload, opts) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  defp build_snapshot(state, %Data{} = data) do
    payload = %{
      schema: @snapshot_schema,
      participant_id: data.participant_id,
      lifecycle_state: state,
      seq: data.seq,
      parked_on: data.parked_on,
      o_star: data.o_star,
      t: data.t,
      delta: data.delta,
      pi_delta: data.pi_delta
    }

    Map.put(payload, :digest, compute_digest(payload))
  end

  defp compute_digest(term) do
    term
    |> canonical_json()
    |> Digest.hash()
    |> Digest.hex()
  end

  defp canonical_json(term) do
    term
    |> canonicalize()
    |> Jason.encode!()
  end

  defp canonicalize(map) when is_map(map) do
    map
    |> Enum.map(fn {k, v} -> {to_string(k), canonicalize(v)} end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Jason.OrderedObject.new()
  end

  defp canonicalize(list) when is_list(list) do
    Enum.map(list, &canonicalize/1)
  end

  defp canonicalize(atom) when is_boolean(atom) or is_nil(atom), do: atom
  defp canonicalize(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp canonicalize(other), do: other
end
