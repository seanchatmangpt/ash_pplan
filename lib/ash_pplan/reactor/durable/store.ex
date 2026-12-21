defmodule AshPPlan.Reactor.Durable.Store do
  @moduledoc """
  Persistence behaviour for the durable engine. Every write defines its losing behaviour
  (insert-or-adopt, consume-once, guarded transition), so concurrent attempts cannot corrupt a run.
  `store` is a pid or registered name accepted by the implementation module.
  """
  alias AshPPlan.Reactor.Durable.{Checkpoint, Record, Signal, Waiter}

  @type store :: pid() | atom()
  @type id :: String.t()

  # runs
  @doc "Start a run; returns `{:error, :exists}` if present or `{:error, reason}` on failure."
  @callback start_run(store, attrs :: map()) :: {:ok, Record.t()} | {:error, term()}
  @callback get_run(store, id) :: Record.t() | nil
  @callback list_runs(store) :: [Record.t()]
  @doc "Guarded transition: applies only if the run's status is in `from` (or `:any` non-terminal); bumps version."
  @callback transition(store, id, from :: [atom()] | :any, to :: atom(), attrs :: map()) ::
              {:ok, Record.t()} | {:error, :stale | :not_found | :illegal}
  @doc "Claim free if unclaimed, lease lapsed, or the same claimer re-enters. nil claimer never re-enters. Persists `lease_ms`/`lease_until` on the record; a nil lease fails closed."
  @callback claim(store, id, claimer :: term(), lease_ms :: pos_integer(), now :: DateTime.t()) ::
              {:ok, Record.t()} | :taken
  @callback release_claim(store, id, claimer :: term()) :: :ok
  @doc """
  Heartbeat CAS: extends the holder's lease only if `claimer` still holds the claim; a stolen
  or absent claim answers `:taken`. Uses the injectable `Clock` for `now`.
  """
  @callback renew_claim(store, id, claimer :: term(), lease_ms :: pos_integer()) ::
              {:ok, Record.t()} | :taken

  # checkpoints
  @callback checkpoints(store, id) :: %{binary() => Checkpoint.t()}
  @callback standing(store, id) :: [Checkpoint.t()]
  @doc """
  One consistent read of the run and its standing checkpoints, checkpoints in
  ascending `seq` order as of a single store message (seq-capped snapshot).
  Optional: `AshPPlan.Reactor.Durable.LedgerOCEL` falls back to `get_run` +
  `standing` (unsorted, sorted by the caller) when the implementation omits it.
  """
  @callback snapshot(store, id) :: {Record.t(), [Checkpoint.t()]} | nil
  @optional_callbacks snapshot: 2, renew_claim: 4
  @doc "Insert-or-adopt: when a row for (run, key) exists, return the standing one. A run in a terminal status refuses NEW checkpoints; `:cancelling` refuses new checkpoints with `{:error, :cancelling}` (adoption of an existing key is unchanged in both cases)."
  @callback record(
              store,
              id,
              step_key :: binary(),
              label :: String.t(),
              output :: term(),
              meta :: map()
            ) ::
              {:ok, Checkpoint.t()} | {:error, :terminal | :cancelling}
  @doc """
  Claim the undo of one standing checkpoint as a VOLATILE leased claim in store server state:
  it blocks re-claims until released, marked, or expired, but is deliberately not persisted -
  a store restart (or lease lapse) leaves the checkpoint standing again, so a crash between
  claim and effect re-runs the undo (at-least-once) instead of hiding a never-executed effect
  behind a premature `undone_at` mark.
  """
  @callback claim_undo(store, id, step_key :: binary(), now :: DateTime.t()) ::
              {:ok, Checkpoint.t()} | :taken
  @doc "Guarded idempotent mark: writes `undone_at` only AFTER the undo effect succeeded."
  @callback mark_undone(store, id, step_key :: binary(), now :: DateTime.t()) ::
              {:ok, Checkpoint.t()} | {:error, :not_found}
  @callback release_undo(store, id, step_key :: binary()) :: :ok

  # signals and waiters
  @doc """
  Atomic consume-once signal take in ONE store message (mailbox-serializable): FIFO-find the
  first pending signal for (run, name); `:none` when absent. When a checkpoint for `step_key`
  already exists (crash-after-commit replay), adopt it: mark the signal consumed, release the
  waiter and return the standing checkpoint unchanged. Otherwise insert the checkpoint
  (output = signal payload), mark the signal consumed and delete the waiter, committed together
  (DETS syncs / WAL appends before the reply). STRICT law: with NO pending signal the answer is
  `:none` for every step key — adoption fires only in response to a pending signal, never
  adopt-regardless (engine crash recovery replays from the standing checkpoint set). Consumed
  signal + recorded checkpoint + released
  waiter is one linearizable transition, closing the consume-once crash window where a kill
  between `consume_signal` and `record` lost the signal (at-least-once re-delivery needed) or
  double-delivered it.
  """
  @callback take_signal(
              store,
              id,
              name :: String.t(),
              step_key :: binary(),
              label :: String.t(),
              meta :: map(),
              now :: DateTime.t()
            ) ::
              {:ok, Checkpoint.t()} | :none
  @callback deliver_signal(store, id, name :: String.t(), payload :: term()) :: {:ok, Signal.t()}
  @callback pending_signal(store, id, name :: String.t()) :: Signal.t() | nil
  @callback consume_signal(store, signal_id :: term(), now :: DateTime.t()) ::
              {:ok, Signal.t()} | :taken
  @doc "Insert when absent; when present return the existing waiter unchanged unless `overwrite: true`."
  @callback park(
              store,
              id,
              name :: String.t(),
              kind :: :signal | :poll,
              deadline :: DateTime.t() | nil,
              opts :: keyword()
            ) ::
              {:ok, Waiter.t()}
  @callback get_waiter(store, id, name :: String.t()) :: Waiter.t() | nil
  @callback waiters(store, id) :: [Waiter.t()]
  @callback release(store, id, name :: String.t()) :: :ok
  @callback release_all(store, id) :: :ok
  @callback signals(store, id) :: [Signal.t()]
end

defmodule AshPPlan.Reactor.Durable.Record do
  @moduledoc "Durable run record. Persists the Model + bindings (data), never a module. The claim lease lives on the record (`lease_ms`/`lease_until`), so a store restart cannot invent a lease or drop one."
  @enforce_keys [:id]
  defstruct id: nil,
            plan_iri: nil,
            model: nil,
            bindings: %{},
            inputs: %{},
            context: %{},
            status: :pending,
            result: nil,
            error: nil,
            intent: nil,
            parent_id: nil,
            parent_signal: nil,
            claimed_at: nil,
            claimed_by: nil,
            lease_ms: nil,
            lease_until: nil,
            version: 0,
            seq: 0

  @type t :: %__MODULE__{}
end

defmodule AshPPlan.Reactor.Durable.Checkpoint do
  @moduledoc "One standing step output. `impl`/`args` are snapshotted so unwind needs no rebuild."
  @enforce_keys [:run_id, :step_key]
  defstruct run_id: nil,
            step_key: nil,
            label: nil,
            name: nil,
            output: nil,
            impl: nil,
            args: nil,
            seq: 0,
            undone_at: nil

  @type t :: %__MODULE__{}
end

defmodule AshPPlan.Reactor.Durable.Signal do
  @moduledoc "A delivered signal, consumed at most once, FIFO per name by `seq`."
  @enforce_keys [:id, :run_id, :name]
  defstruct id: nil, run_id: nil, name: nil, payload: nil, consumed_at: nil, seq: 0

  @type t :: %__MODULE__{}
end

defmodule AshPPlan.Reactor.Durable.Waiter do
  @moduledoc "What a parked run waits on. `deadline` is measured once."
  @enforce_keys [:run_id, :name]
  defstruct run_id: nil, name: nil, kind: :signal, deadline: nil

  @type t :: %__MODULE__{}
end

defmodule AshPPlan.Reactor.Durable.Checkpoints do
  @moduledoc """
  Keyed get/put over a `Durable.Store` run: one run id owns many opaque checkpoints.
  `put_checkpoint/5` is insert-or-adopt (the standing value wins), so concurrent writers
  of the same key converge on one output.
  """
  alias AshPPlan.Reactor.Durable.Store

  @type store :: Store.store()

  @spec ensure_run(module(), store, String.t()) :: :ok
  def ensure_run(impl, store, run_id) do
    case impl.start_run(store, %{id: run_id}) do
      {:ok, _} -> :ok
      {:error, :exists} -> :ok
    end
  end

  @spec get_checkpoint(module(), store, String.t(), String.t()) :: {:ok, term()} | :miss
  def get_checkpoint(impl, store, run_id, key) do
    case Map.fetch(impl.checkpoints(store, run_id), key) do
      {:ok, %{output: out}} -> {:ok, out}
      :error -> :miss
    end
  end

  @spec put_checkpoint(module(), store, String.t(), String.t(), term()) ::
          {:ok, term()} | {:error, :terminal | :cancelling}
  def put_checkpoint(impl, store, run_id, key, value) do
    with {:ok, %{output: out}} <- impl.record(store, run_id, key, key, value, %{}), do: {:ok, out}
  end
end

defmodule AshPPlan.Reactor.Durable.Key do
  @moduledoc """
  Step identity for the checkpoint ledger.

  A step is identified by the deterministic encoding of its Reactor name, so a reordered step
  replays and a renamed step re-runs. Design derived from mbuhot/magma (MIT per its mix.exs),
  re-implemented; `minor_version: 2` is pinned so float encoding cannot re-key across OTP releases.
  """

  @spec for_name(term()) :: binary()
  def for_name(name),
    do: AshPPlan.Digest.hash(:erlang.term_to_binary(name, [:deterministic, minor_version: 2]))

  @doc """
  Deterministic intent token for one (run, step): the stable external idempotency
  key a step may derive from `context.durable_intent_token`. Reuses the Digest seam
  with a separator byte so `("run1", "ab")` and `("run2", "a")`-style splits stay
  distinct (same law as `child_id/2`). The token is identical on every attempt of
  the same step in the same run — including the replay after a kill between the
  effect and the record — because it is a pure function of `(run_id, step name)`,
  and the standing `$intent` checkpoint row adopts exactly this value.
  """
  @spec intent_id(String.t(), term()) :: String.t()
  def intent_id(run_id, step_name) when is_binary(run_id) do
    AshPPlan.Digest.hex(AshPPlan.Digest.hash([run_id, 0, for_name(step_name)]))
  end

  @doc "Label prefix marking an intent checkpoint row (never a step output; filtered from replay)."
  @spec intent_label_prefix() :: String.t()
  def intent_label_prefix, do: "$intent"

  @doc "True when a checkpoint row is an intent row (keyed on the LABEL, not the key shape)."
  @spec intent_row?(%{label: term()}) :: boolean()
  def intent_row?(%{label: label}) when is_binary(label),
    do: String.starts_with?(label, intent_label_prefix())

  def intent_row?(_), do: false

  @doc "Human-readable label for a step name (never used for identity)."
  @spec label(term()) :: String.t()
  def label(name) when is_atom(name), do: inspect(name)
  def label(name), do: inspect(name, limit: :infinity, printable_limit: 4000)

  @doc """
  Deterministic UUIDv7-shaped child run id derived from the parent id and the dispatching step key.
  A separator keeps `("ab", "c")` and `("a", "bc")` distinct.
  """
  @spec child_id(String.t(), term()) :: String.t()
  def child_id(parent_id, step_name) when is_binary(parent_id) do
    <<a::48, _v::4, b::12, _var::2, c::62, _::binary>> =
      AshPPlan.Digest.hash([parent_id, 0, for_name(step_name)])

    <<h1::32, h2::16, h3::16, h4::16, h5::48>> = <<a::48, 7::4, b::12, 2::2, c::62>>

    [h1, h2, h3, h4, h5]
    |> Enum.zip([8, 4, 4, 4, 12])
    |> Enum.map_join("-", fn {n, w} ->
      n |> Integer.to_string(16) |> String.pad_leading(w, "0")
    end)
    |> String.downcase()
  end
end

defmodule AshPPlan.Reactor.Durable.Portable do
  @moduledoc """
  ETF portability check for values recorded in the durable ledger.

  A checkpoint output must survive the originating BEAM process: pids, ports, references and
  local closures are runtime identities, not values, and recording one would manufacture
  durability for something that cannot be replayed. External funs (`&Mod.fun/arity`) are names,
  not identities, and are admitted when the module is loadable and exports the function.

  `check/1` is the gate a store applies before it persists an output; `decode/1` reads a trusted
  ledger blob (`binary_to_term/2` with `:safe`; a blob naming an unloaded atom is refused as
  `:invalid_payload`).

  Design derived from mbuhot/magma (MIT per its mix.exs), re-implemented.
  """

  @doc "True when `term` holds only durable values at any depth (map keys, tuples, improper tails)."
  @spec portable?(term()) :: boolean()
  def portable?(term) when is_pid(term) or is_port(term) or is_reference(term), do: false
  def portable?(term) when is_function(term), do: portable_function?(term)

  def portable?(term) when is_tuple(term),
    do: term |> Tuple.to_list() |> Enum.all?(&portable?/1)

  def portable?(term) when is_map(term),
    do: term |> :maps.to_list() |> Enum.all?(fn {k, v} -> portable?(k) and portable?(v) end)

  def portable?([]), do: true
  def portable?([head | tail]), do: portable?(head) and portable?(tail)
  def portable?(_term), do: true

  @doc "`:ok` for a portable term, else a typed refusal."
  @spec check(term()) :: :ok | {:error, :non_portable_runtime_term}
  def check(term), do: if(portable?(term), do: :ok, else: {:error, :non_portable_runtime_term})

  @doc "Encode a portable term (deterministic, compressed) or refuse."
  @spec encode(term()) :: {:ok, binary()} | {:error, :non_portable_runtime_term}
  def encode(term) do
    with :ok <- check(term),
         do: {:ok, :erlang.term_to_binary(term, [:compressed, :deterministic])}
  end

  @doc "Decode a blob written by `encode/1`; the decoded term is re-checked."
  @spec decode(binary()) ::
          {:ok, term()} | {:error, :invalid_payload | :non_portable_runtime_term}
  def decode(blob) when is_binary(blob) do
    term = :erlang.binary_to_term(blob, [:safe])
    with :ok <- check(term), do: {:ok, term}
  rescue
    ArgumentError -> {:error, :invalid_payload}
  end

  def decode(_), do: {:error, :invalid_payload}

  defp portable_function?(fun) do
    case Function.info(fun, :type) do
      {:type, :external} ->
        {:module, module} = Function.info(fun, :module)
        {:name, name} = Function.info(fun, :name)
        {:arity, arity} = Function.info(fun, :arity)
        Code.ensure_loaded?(module) and function_exported?(module, name, arity)

      {:type, :local} ->
        false
    end
  end
end
