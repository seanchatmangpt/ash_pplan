defmodule AshPPlan.Reactor.Durable.Store.Wal do
  @moduledoc """
  Append-only framed Write-Ahead Log (WAL) store.

  Implements `AshPPlan.Reactor.Durable.Store`. Writes framed chunks as
  `<<len::32, crc32::32, payload::binary>>`; the in-memory index is hydrated on
  `open/1` by replaying every frame.

  ## Integrity policy: refuse-or-tail-truncate

  - A frame whose CRC32 mismatches (or whose term is not a decodable known frame) is an
    integrity failure MID-STREAM: `open/1` returns `{:error, {:wal_integrity, detail}}` -
    never a silent divergence between the durable log and the rebuilt index.
  - A torn append tail (a final frame whose header advertises more bytes than remain) is
    ordinary crash recovery: the file is truncated at the last good frame and open proceeds.
    An oversized length header is first scanned: if any CRC-valid decodable frame follows
    it, that is mid-stream corruption (`{:wal_integrity, {:bad_length, offset}}`, file left
    untouched); only with no intact frame after it is the tail truncated (fsynced temp
    file + rename + best-effort parent-dir fsync).
  - Known limits (documented, not hidden): a torn tail with out-of-order page persistence
    (frame A holed, frame B landed, neither acked) is classified as mid-stream corruption
    and `open/1` refuses; bitrot confined to the final acked frame is indistinguishable
    from a torn tail and is truncated. A <8-byte trailing fragment is always truncated
    (no frame can fit behind it).
  - Writer I/O errors (write/datasync) reply `{:error, {:io_error, reason}}` to every
    pending caller and stop the Writer with `{:io_error, reason}`.

  ## Concurrency

  Read-modify-write operations (`claim`, `record`, `consume_signal`, `park`, undo claims)
  run under a per-row CAS lock (`{:lock, scope}` ETS row via `insert_new`, owned by
  `{ref, stamp, holder_pid}`; bounded retries; release deletes only the owner's ref). A lock
  whose holder process is dead is removed atomically by exact (ref, pid) match, so a dead
  holder cannot deadlock the row; a LIVE holder is never robbed, however long it runs
  (contenders get `{:error, :wal_contention}` after the wait budget).
  Claims and consumes are therefore single-winner; V5 P4's double-grant is closed.

  ## Batched append writer (Z6)

  Appends go through a per-store writer process (`__MODULE__.Writer`) holding the file
  device OPEN (`:raw + :binary + :append`); frames accumulate in a bounded server-state
  buffer and flush as ONE iodata write per batch. Flush triggers: (a) 32 buffered frames,
  (b) a 25ms deadline, (c) any read/reopen/close (durability-before-read law) - and every
  ack-class append is itself a flush of its whole batch (mailbox-drain coalescing: frames
  already queued behind the writer's current message join the same write).

  ## Callback durability classes (ack vs fire-and-forget)

  - **Ack-class (ALL mutating callbacks today)**: `start_run`, `claim`, `release_claim`,
    `renew_claim`, `record`, `mark_undone`, `transition`, `deliver_signal`,
    `consume_signal`, `park`, `release`, `release_all` - the caller blocks until its frame
    (and every frame coalesced into the same batch) is written to the open file device.
    Reply-after-flush preserves the pre-Z6 sync-before-reply semantics exactly. `record`
    and `transition` are additionally the **sync-before-side-effect law** callbacks: their
    replies gate engine progress, so they can never reply pre-flush.
  - **Fire-and-forget: NONE today.** The writer exposes an async (`cast`) path with the
    N-frame/25ms triggers for future non-ack callers; no store callback uses it. The crash
    window below applies only to that path.
  - **Crash window**: a kill between accumulate and flush loses only unflushed CAST frames.
    No acked write is ever lost: an acked frame was in a completed flush. (F1's 338/338
    kill-mid-burst pattern asserts this.)
  - **Platform durability limit (APFS / Darwin & Linux)**: `:file.sync/1` and
    `:file.datasync/1` do NOT issue Darwin `fcntl(fd, F_FULLFSYNC)`.
    `Mix.Tasks.Compile.DarwinFullfsync` compiles `c_src/darwin_fullfsync.c` into
    `_build/<env>/lib/ash_pplan/darwin_fullfsync` (never `priv/`), and `fullfsync_path/1`
    invokes that helper explicitly. The hot `Writer` group-commit path still uses
    `:file.datasync/1`, so Darwin `Writer` remains in `:apfs_fsync_only_0xe308` mode and
    Linux `O_DIRECT` + FUA remains unverified (`ga_eligible = false`). Call
    `durability_mode/0` instead of assuming `F_FULLFSYNC`.

  ## Divergences (loud)

  - **NONE.** The former undo_once one-law divergence is resolved: the
    generated conformance law `law_undo_once/3`
    (`test/support/durable/store_conformance.ex`) was regenerated to the
    `Store` behaviour contract (volatile claim followed by `mark_undone/4`,
    at-least-once undo), and `Wal` passes the full law set with no registered
    divergence — 19/0 on `test/durable/store_conformance_wal_test.exs`
    (FA2 re-run 2026-11-07; the `Ets` and `Dets` courts pass the same law set).
  - Volatile rows (`{:lock, _}`, `{:undo_claim, _}`, `{:wal_seq}`) share the index table but
    are never framed; `{:wal_seq}` is re-derived from the replayed maximum seq on open.
  """

  @behaviour AshPPlan.Reactor.Durable.Store

  alias AshPPlan.Reactor.Durable.{Checkpoint, Clock, Record, Signal, Status, Store, Waiter}
  alias AshPPlan.Reactor.Durable.Store.Wal.Writer
  alias AshPPlan.Telemetry.Emit
  alias AshPPlan.Telemetry.Emit.Event, as: EmitEvent

  defstruct [:path, :index_table, :writer]

  @type t :: %__MODULE__{
          path: String.t(),
          index_table: :ets.tid(),
          writer: pid() | nil
        }

  # Row locks: CAS via insert_new on a {:lock, scope} row owning {ref, stamp, holder_pid};
  # a lock whose holder process is dead is removed atomically, otherwise bounded retry.
  @default_max_wal_bytes 268_435_456
  @lock_wait_ms 5_000

  # Volatile undo claims expire on this lease (measured from claim_undo's `now`), so a
  # rollback worker crash between claim and mark_undone re-runs the undo (at-least-once)
  # instead of deadlocking the checkpoint behind a leaked claim.
  @undo_claim_lease_ms 30_000

  @doc """
  Reports the effective fsync durability mode for the current OS.

  Erlang's `:file.sync/1` and `:file.datasync/1` do not issue Darwin `F_FULLFSYNC`.
  On `:darwin`, this returns `:darwin_fullfsync_available` only when the compiled
  `_build/<env>/lib/ash_pplan/darwin_fullfsync` helper (`O_NOFOLLOW` +
  `fcntl(fd, F_FULLFSYNC)`, never placed in `priv/`) exists and is executable;
  otherwise it fails closed to `:apfs_fsync_only_0xe308`.
  Note: the hot batch `Writer` group-commit path continues to use `:file.datasync/1`
  unless callers explicitly invoke `fullfsync_path/1` (and Linux `O_DIRECT` + FUA remains
  unverified, `ga_eligible = false`).
  """
  @spec durability_mode() :: :apfs_fsync_only_0xe308 | :darwin_fullfsync_available | :posix_fsync
  def durability_mode do
    case :os.type() do
      {:unix, :darwin} ->
        if darwin_fullfsync_available?(),
          do: :darwin_fullfsync_available,
          else: :apfs_fsync_only_0xe308

      _ ->
        :posix_fsync
    end
  end

  @doc "Absolute path to the optional Darwin `F_FULLFSYNC` helper binary."
  @spec darwin_fullfsync_path() :: String.t()
  def darwin_fullfsync_path do
    case :code.priv_dir(:ash_pplan) do
      {:error, _} ->
        Path.expand("../../../../../_build/dev/lib/ash_pplan/darwin_fullfsync", __DIR__)

      dir ->
        dir_str = List.to_string(dir)
        build_bin = Path.join(Path.dirname(dir_str), "darwin_fullfsync")

        if File.regular?(build_bin) do
          build_bin
        else
          Path.join(dir_str, "darwin_fullfsync")
        end
    end
  end

  @doc "True iff the Darwin `F_FULLFSYNC` helper binary exists and is executable."
  @spec darwin_fullfsync_available?() :: boolean()
  def darwin_fullfsync_available? do
    path = darwin_fullfsync_path()
    File.regular?(path) and Bitwise.band(File.stat!(path).mode, 0o111) != 0
  rescue
    _ -> false
  end

  @doc """
  Issues Darwin `F_FULLFSYNC` via `darwin_fullfsync_path/0`
  (`_build/<env>/lib/ash_pplan/darwin_fullfsync`, never `priv/`) on an absolute regular
  file path. Fails closed with `{:error, :apfs_fsync_only_0xe308}` if the helper is
  unavailable.
  """
  @spec fullfsync_path(String.t()) :: :ok | {:error, term()}
  def fullfsync_path(path) when is_binary(path) do
    bin = darwin_fullfsync_path()

    if darwin_fullfsync_available?() do
      case System.cmd(bin, [Path.expand(path)], stderr_to_stdout: true) do
        {_, 0} -> :ok
        {out, code} -> {:error, {:darwin_fullfsync_failed, code, String.trim(out)}}
      end
    else
      {:error, :apfs_fsync_only_0xe308}
    end
  end

  @doc "Opens or initializes a WAL store at `path`."
  @spec open(String.t()) ::
          {:ok, t()}
          | {:error, {:wal_integrity, detail :: term()}}
          | {:error, {:wal_too_large, size :: non_neg_integer(), max :: non_neg_integer()}}
          | {:error, term()}
  def open(path) do
    dir = Path.dirname(path)

    with :ok <- File.mkdir_p(dir) do
      index_table = :ets.new(:wal_index, [:set, :public, {:read_concurrency, true}])

      wal = %__MODULE__{path: path, index_table: index_table}

      case hydrate_index(wal) do
        :ok ->
          :ok = hydrate_seq(wal)

          case Writer.start_link(path) do
            {:ok, writer} ->
              {:ok, %__MODULE__{wal | writer: writer}}

            {:error, reason} ->
              :ets.delete(index_table)
              {:error, reason}
          end

        {:error, {:wal_integrity, detail}} = err ->
          :ets.delete(index_table)
          Emit.emit(EmitEvent.wal_integrity(wal.path, detail), topic: "wal:telemetry")
          err

        {:error, detail} ->
          :ets.delete(index_table)
          {:error, detail}
      end
    end
  end

  @doc "Closes the WAL store file and clears index."
  @spec close(t()) :: :ok | {:error, {:io_error, term()}}
  def close(%__MODULE__{index_table: table, writer: writer}) do
    flush_result =
      if writer && Process.alive?(writer) do
        try do
          Writer.flush_and_stop(writer)
        catch
          :exit, {:noproc, _} -> :ok
          :exit, {:normal, _} -> :ok
          :exit, {:shutdown, _} -> :ok
          :exit, {{:io_error, reason}, _} -> {:error, {:io_error, reason}}
        end
      else
        :ok
      end

    try do
      :ets.delete(table)
    rescue
      ArgumentError -> :ok
    end

    flush_result
  end

  # ===================================================================
  # Row lock (CAS)
  # ===================================================================

  # Serializes read-modify-write on one logical row. Winner: insert_new the lock row, run
  # the body, delete the lock in `after`. Loser: bounded retry; a lock older than
  # @lock_stale_ms is stolen atomically (select_delete on the stale stamp). Exhaustion is a
  # typed error - never a silent :taken.
  defp with_row_lock(wal, scope, fun, deadline \\ nil, tries \\ 0)

  defp with_row_lock(%__MODULE__{index_table: table} = wal, scope, fun, deadline, tries) do
    key = {:lock, scope}
    now = System.monotonic_time(:millisecond)
    deadline = deadline || now + Application.get_env(:ash_pplan, :wal_lock_wait_ms, @lock_wait_ms)

    ref = make_ref()

    if :ets.insert_new(table, {key, ref, now, self()}) do
      try do
        fun.()
      after
        # holder-aware release: only the owning ref deletes the row
        :ets.match_delete(table, {key, ref, :_, self()})
      end
    else
      if now >= deadline do
        {:error, :wal_contention}
      else
        dead_taken? =
          case :ets.lookup(table, key) do
            [{^key, holder_ref, _stamp, holder}] when is_pid(holder) ->
              # Holder-aware takeover: a LIVE holder is never robbed (no double execution
              # however long its body runs); a DEAD holder's row is removed atomically by
              # exact (ref, pid) match, so a re-acquired row is never deleted by a stale view.
              if node(holder) == node() and not Process.alive?(holder) do
                :ets.match_delete(table, {key, holder_ref, :_, holder})
                true
              else
                false
              end

            _ ->
              false
          end

        if not dead_taken? and tries >= 16 do
          # SLEEP-CLASS: POLL-STEP (bounded by @lock_wait_ms deadline; observable = {:lock, scope} row availability/holder liveness)
          receive do
          after
            1 -> :ok
          end
        end

        with_row_lock(wal, scope, fun, deadline, tries + 1)
      end
    end
  end

  # Shared monotonic seq counter (runs, checkpoints, signals). Atomic via update_counter;
  # the row is volatile and re-derived from the replayed max seq on open (hydrate_seq/1).
  defp next_seq(table) do
    :ets.update_counter(table, {:wal_seq}, {2, 1}, {{:wal_seq}, 0})
  end

  # ===================================================================
  # Store Behaviour Callbacks
  # ===================================================================

  @impl Store
  def start_run(%__MODULE__{index_table: table} = wal, attrs) do
    id = Map.fetch!(attrs, :id)

    with_row_lock(wal, {:run, id}, fn ->
      case :ets.lookup(table, {:run, id}) do
        [{_, _existing}] ->
          {:error, :exists}

        [] ->
          {parent_id, parent_signal} =
            case Map.get(attrs, :parent) do
              {pid, sig} -> {pid, sig}
              _ -> {nil, nil}
            end

          base =
            attrs
            |> Map.take(Map.keys(Map.from_struct(%Record{id: nil})))
            |> Map.drop([:id, :version, :seq])

          record =
            struct!(
              Record,
              Map.merge(base, %{
                id: id,
                seq: next_seq(table),
                version: 1,
                parent_id: parent_id,
                parent_signal: parent_signal
              })
            )

          with :ok <- append_frame(wal, {:start_run, record}) do
            :ets.insert(table, {{:run, id}, record})
            emit_wal_frame(wal, id, :start_run, status: record.status, seq: record.seq)
            {:ok, record}
          end
      end
    end)
  end

  # Durability-before-read law: any read forces the writer to drain its buffer first, so a
  # read can never observe less durable state than a prior write observed. Reads still
  # serve from the in-memory index (which is always ahead of-or-equal to the file).
  defp flush_before_read(%__MODULE__{writer: writer}) when is_pid(writer) do
    case Writer.flush(writer) do
      :ok -> :ok
      {:error, reason} -> raise "WAL flush_before_read failed: #{inspect(reason)}"
    end
  end

  defp flush_before_read(_wal), do: :ok

  @impl Store
  def get_run(%__MODULE__{index_table: table} = wal, id) do
    flush_before_read(wal)

    case :ets.lookup(table, {:run, id}) do
      [{_, record}] -> record
      [] -> nil
    end
  end

  @impl Store
  def list_runs(%__MODULE__{index_table: table} = wal) do
    flush_before_read(wal)
    match_spec = [{{{:run, :_}, :"$1"}, [], [:"$1"]}]
    table |> :ets.select(match_spec) |> Enum.sort_by(& &1.seq)
  end

  @impl Store
  def claim(%__MODULE__{}, _id, _claimer, lease_ms, _now)
      when not is_integer(lease_ms) or lease_ms <= 0,
      do: :taken

  def claim(%__MODULE__{index_table: table} = wal, id, claimer, lease_ms, now) do
    with_row_lock(wal, {:run, id}, fn ->
      case :ets.lookup(table, {:run, id}) do
        [{_, %Record{status: status}}] when status in [:completed, :failed, :cancelled] ->
          :taken

        [{_, rec}] ->
          if claimable?(rec, claimer, now) do
            until = DateTime.add(now, lease_ms, :millisecond)

            updated = %{
              rec
              | lease_until: until,
                lease_ms: lease_ms,
                claimed_by: claimer,
                claimed_at: now
            }

            with :ok <-
                   append_frame(
                     wal,
                     {:claim, id, claimer, DateTime.to_unix(until, :millisecond), now, lease_ms}
                   ) do
              :ets.insert(table, {{:run, id}, updated})

              emit_wal_frame(wal, id, :claim,
                status: updated.status,
                seq: updated.seq,
                meta: %{claimer: claimer, lease_ms: lease_ms}
              )

              {:ok, updated}
            end
          else
            :taken
          end

        [] ->
          :taken
      end
    end)
  end

  # The lease lives on the record: claimed + nil `lease_until` fails CLOSED (never claimable
  # by another claimer). Mirrors Ets.claimable?/3.
  defp claimable?(%Record{claimed_at: nil}, _claimer, _now), do: true

  defp claimable?(%Record{claimed_by: by}, claimer, _now)
       when not is_nil(claimer) and by == claimer,
       do: true

  defp claimable?(%Record{lease_until: nil}, _claimer, _now), do: false

  defp claimable?(%Record{lease_until: until}, _claimer, now),
    do: DateTime.compare(now, until) != :lt

  @impl Store
  def release_claim(%__MODULE__{}, _id, nil), do: :ok

  def release_claim(%__MODULE__{index_table: table} = wal, id, claimer) do
    with_row_lock(wal, {:run, id}, fn ->
      case :ets.lookup(table, {:run, id}) do
        [{_, %Record{claimed_by: ^claimer} = rec}] ->
          updated = %{rec | lease_until: nil, lease_ms: nil, claimed_by: nil, claimed_at: nil}

          with :ok <- append_frame(wal, {:release_claim, id}) do
            :ets.insert(table, {{:run, id}, updated})

            emit_wal_frame(wal, id, :release_claim,
              status: updated.status,
              seq: updated.seq,
              meta: %{claimer: claimer}
            )

            :ok
          end

        _ ->
          :ok
      end
    end)
  end

  @impl Store
  def renew_claim(%__MODULE__{}, _id, _claimer, lease_ms)
      when not is_integer(lease_ms) or lease_ms <= 0,
      do: :taken

  def renew_claim(%__MODULE__{index_table: table} = wal, id, claimer, lease_ms) do
    with_row_lock(wal, {:run, id}, fn ->
      now = Clock.now()
      until = DateTime.add(now, lease_ms, :millisecond)

      case :ets.lookup(table, {:run, id}) do
        [{_, %Record{claimed_by: ^claimer, claimed_at: at} = rec}]
        when not is_nil(claimer) and not is_nil(at) ->
          updated = %{rec | lease_until: until, lease_ms: lease_ms}

          with :ok <-
                 append_frame(
                   wal,
                   {:renew_claim, id, claimer, DateTime.to_unix(until, :millisecond), lease_ms}
                 ) do
            :ets.insert(table, {{:run, id}, updated})
            {:ok, updated}
          end

        _ ->
          :taken
      end
    end)
  end

  @impl Store
  def record(%__MODULE__{index_table: table} = wal, run_id, step_key, label, output, meta) do
    with_row_lock(wal, {:run, run_id}, fn ->
      case :ets.lookup(table, {:checkpoint, run_id, step_key}) do
        [{_, standing}] ->
          {:ok, standing}

        [] ->
          case :ets.lookup(table, {:run, run_id}) do
            [{_, %Record{status: status}}] when status in [:completed, :failed, :cancelled] ->
              {:error, :terminal}

            [{_, %Record{status: :cancelling}}] ->
              {:error, :cancelling}

            _ ->
              cp = %Checkpoint{
                run_id: run_id,
                step_key: step_key,
                label: label,
                name: Map.get(meta, :name),
                output: output,
                impl: Map.get(meta, :impl),
                args: Map.get(meta, :args),
                seq: next_seq(table)
              }

              with :ok <- append_frame(wal, {:checkpoint, cp}) do
                :ets.insert(table, {{:checkpoint, run_id, step_key}, cp})

                emit_wal_frame(wal, run_id, :record,
                  step_key: step_key,
                  seq: cp.seq,
                  meta: %{label: label}
                )

                {:ok, cp}
              end
          end
      end
    end)
  end

  @impl Store
  def checkpoints(%__MODULE__{index_table: table} = wal, run_id) do
    flush_before_read(wal)
    match_spec = [{{{:checkpoint, run_id, :"$1"}, :"$2"}, [], [{{:"$1", :"$2"}}]}]
    Map.new(:ets.select(table, match_spec))
  end

  @impl Store
  def standing(%__MODULE__{index_table: table} = wal, run_id) do
    flush_before_read(wal)

    match_spec = [
      {{{:checkpoint, run_id, :_}, :"$1"}, [{:==, {:map_get, :undone_at, :"$1"}, nil}], [:"$1"]}
    ]

    table |> :ets.select(match_spec) |> Enum.sort_by(& &1.seq)
  end

  @impl Store
  def claim_undo(%__MODULE__{index_table: table} = wal, run_id, step_key, now) do
    with_row_lock(wal, {:undo, run_id, step_key}, fn ->
      case :ets.lookup(table, {:checkpoint, run_id, step_key}) do
        [{_, %Checkpoint{undone_at: nil} = cp}] ->
          key = {:undo_claim, run_id, step_key}
          now_ms = DateTime.to_unix(now, :millisecond)

          case :ets.lookup(table, key) do
            [{_, expires}] when expires > now_ms ->
              :taken

            _ ->
              :ets.insert(table, {key, now_ms + @undo_claim_lease_ms})
              {:ok, cp}
          end

        _ ->
          :taken
      end
    end)
  end

  @impl Store
  def mark_undone(%__MODULE__{index_table: table} = wal, run_id, step_key, now) do
    with_row_lock(wal, {:undo, run_id, step_key}, fn ->
      case :ets.lookup(table, {:checkpoint, run_id, step_key}) do
        [{_, %Checkpoint{undone_at: nil} = cp}] ->
          updated = %{cp | undone_at: now}

          with :ok <- append_frame(wal, {:checkpoint_undone, run_id, step_key, now}) do
            :ets.insert(table, {{:checkpoint, run_id, step_key}, updated})
            :ets.delete(table, {:undo_claim, run_id, step_key})
            {:ok, updated}
          end

        [{_, cp}] ->
          :ets.delete(table, {:undo_claim, run_id, step_key})
          {:ok, cp}

        [] ->
          {:error, :not_found}
      end
    end)
  end

  @impl Store
  def release_undo(%__MODULE__{index_table: table} = wal, run_id, step_key) do
    with_row_lock(wal, {:undo, run_id, step_key}, fn ->
      :ets.delete(table, {:undo_claim, run_id, step_key})
      :ok
    end)
  end

  @impl Store
  def transition(%__MODULE__{index_table: table} = wal, run_id, from, to_status, attrs) do
    with_row_lock(wal, {:run, run_id}, fn ->
      case :ets.lookup(table, {:run, run_id}) do
        [{_, %Record{status: current_status} = rec}] ->
          cond do
            not from_ok?(from, current_status) ->
              {:error, :stale}

            not Status.can?(current_status, to_status) ->
              {:error, :illegal}

            true ->
              clean = Map.drop(attrs, [:id, :version, :seq, :status])

              updated =
                rec
                |> Map.put(:status, to_status)
                |> Map.merge(clean)
                |> Map.update!(:version, &(&1 + 1))

              with :ok <- append_frame(wal, {:transition, run_id, to_status, clean}) do
                :ets.insert(table, {{:run, run_id}, updated})

                emit_wal_frame(wal, run_id, :transition,
                  status: to_status,
                  seq: updated.seq,
                  meta: %{from: current_status, version: updated.version}
                )

                {:ok, updated}
              end
          end

        [] ->
          {:error, :not_found}
      end
    end)
  end

  defp from_ok?(:any, status), do: not Status.terminal?(status)
  defp from_ok?(from, status) when is_list(from), do: Enum.member?(from, status)

  # ===================================================================
  # Signals
  # ===================================================================

  @impl Store
  def deliver_signal(%__MODULE__{index_table: table} = wal, run_id, name, payload) do
    seq = next_seq(table)
    id = "sig-#{seq}"
    sig = %Signal{id: id, run_id: run_id, name: name, payload: payload, seq: seq}

    with :ok <- append_frame(wal, {:signal, sig}) do
      :ets.insert(table, {{:signal, run_id, id}, sig})

      emit_wal_frame(wal, run_id, :deliver_signal,
        step_key: name,
        seq: sig.seq,
        meta: %{signal_id: sig.id}
      )

      {:ok, sig}
    end
  end

  @impl Store
  def pending_signal(%__MODULE__{index_table: table} = wal, run_id, name) do
    flush_before_read(wal)

    table
    |> sigs(run_id)
    |> Enum.find(&(&1.name == name and is_nil(&1.consumed_at)))
  end

  @impl Store
  def consume_signal(%__MODULE__{index_table: table} = wal, signal_id, now) do
    # Return :"$2" only: a 2-tuple return like {:"$1", :"$2"} compiles as a keyword list and
    # :ets.select raises ArgumentError (V5 P1: any consumed-signal frame bricked Wal.open/1).
    match_spec = [{{{:signal, :_, signal_id}, :"$2"}, [], [:"$2"]}]
    scope = {:signal, signal_id}

    with_row_lock(wal, scope, fn ->
      case :ets.select(table, match_spec) do
        [%Signal{consumed_at: nil, run_id: run_id} = sig] ->
          updated = %{sig | consumed_at: now}

          with :ok <- append_frame(wal, {:consume_signal, signal_id, now}) do
            :ets.insert(table, {{:signal, run_id, signal_id}, updated})

            emit_wal_frame(wal, run_id, :consume_signal,
              step_key: sig.name,
              seq: sig.seq,
              meta: %{signal_id: signal_id}
            )

            {:ok, updated}
          end

        _ ->
          :taken
      end
    end)
  end

  @impl Store
  def signals(%__MODULE__{index_table: table} = wal, run_id) do
    flush_before_read(wal)
    sigs(table, run_id)
  end

  # Atomic consume-once take in one locked transition (row lock {:run, id} serialises it with
  # record/transition, so checkpoint-adopt vs insert has no interleaving window): FIFO-find the
  # pending signal; `:none` when absent. A pending signal with a standing checkpoint for
  # step_key is the replay adopt (crash after commit): consume frame, signal consumed in the
  # index, waiter released, cp returned unchanged. A pending signal without one is the fresh
  # take: checkpoint frame + consume frame + waiter-release frame commit together before the
  # reply. STRICT law: no pending signal means `:none` for every step key — the ADOPT-consume
  # transition is pending-signal-gated (never adopt-regardless); engine crash recovery replays
  # from the standing checkpoint set, not from take_signal. A kill between frames replays via
  # the adopt path (crash-after-commit: checkpoint durable, signal re-delivered).
  @impl Store
  def take_signal(%__MODULE__{index_table: table} = wal, run_id, name, step_key, label, meta, now) do
    with_row_lock(wal, {:run, run_id}, fn ->
      sig =
        Enum.find(
          sigs(table, run_id),
          :__missing__,
          &(&1.name == name and is_nil(&1.consumed_at))
        )

      case sig do
        :__missing__ ->
          :none

        sig ->
          with_row_lock(wal, {:signal, sig.id}, fn ->
            case :ets.lookup(table, {:signal, run_id, sig.id}) do
              [{_, %Signal{consumed_at: nil} = live_sig}] ->
                case :ets.lookup(table, {:checkpoint, run_id, step_key}) do
                  [{_, cp}] ->
                    with :ok <-
                           append_frames(wal, [
                             {:consume_signal, live_sig.id, now},
                             {:release_waiter, run_id, name}
                           ]) do
                      :ets.insert(
                        table,
                        {{:signal, run_id, live_sig.id}, %{live_sig | consumed_at: now}}
                      )

                      :ets.delete(table, {:waiter, run_id, name})

                      emit_wal_frame(wal, run_id, :take_signal,
                        step_key: step_key,
                        seq: cp.seq,
                        meta: %{signal_name: name, signal_id: live_sig.id, adopted: true}
                      )

                      {:ok, cp}
                    end

                  [] ->
                    case :ets.lookup(table, {:run, run_id}) do
                      [{_, %Record{status: s}}] when s != :cancelling ->
                        if Status.terminal?(s) do
                          :none
                        else
                          cp = %Checkpoint{
                            run_id: run_id,
                            step_key: step_key,
                            label: label,
                            name: Map.get(meta, :name),
                            output: live_sig.payload,
                            impl: Map.get(meta, :impl),
                            args: Map.get(meta, :args),
                            seq: next_seq(table)
                          }

                          with :ok <-
                                 append_frames(wal, [
                                   {:checkpoint, cp},
                                   {:consume_signal, live_sig.id, now},
                                   {:release_waiter, run_id, name}
                                 ]) do
                            :ets.insert(table, {{:checkpoint, run_id, step_key}, cp})

                            :ets.insert(
                              table,
                              {{:signal, run_id, live_sig.id}, %{live_sig | consumed_at: now}}
                            )

                            :ets.delete(table, {:waiter, run_id, name})

                            emit_wal_frame(wal, run_id, :take_signal,
                              step_key: step_key,
                              seq: cp.seq,
                              meta: %{signal_name: name, signal_id: live_sig.id, adopted: false}
                            )

                            {:ok, cp}
                          end
                        end

                      # Fail-closed: missing {:run, run_id} (or :cancelling) returns :none without
                      # inserting an orphan checkpoint, consuming the signal, or releasing the waiter.
                      _ ->
                        :none
                    end
                end

              _ ->
                :none
            end
          end)
      end
    end)
  end

  defp sigs(table, run_id) do
    match_spec = [{{{:signal, run_id, :_}, :"$1"}, [], [:"$1"]}]
    table |> :ets.select(match_spec) |> Enum.sort_by(& &1.seq)
  end

  # ===================================================================
  # Waiters
  # ===================================================================

  @impl Store
  def park(%__MODULE__{index_table: table} = wal, run_id, name, kind, deadline, opts) do
    # Callback contract: insert when absent; when present return the existing waiter
    # unchanged unless `overwrite: true`. Locked on {:run, run_id} so park/release/release_all/
    # take_signal serialize strictly together.
    with_row_lock(wal, {:run, run_id}, fn ->
      case :ets.lookup(table, {:waiter, run_id, name}) do
        [{_, %Waiter{} = w}] ->
          if Keyword.get(opts, :overwrite, false) do
            insert_waiter(wal, table, run_id, name, kind, deadline)
          else
            {:ok, w}
          end

        _ ->
          insert_waiter(wal, table, run_id, name, kind, deadline)
      end
    end)
  end

  defp insert_waiter(wal, table, run_id, name, kind, deadline) do
    waiter = %Waiter{run_id: run_id, name: name, kind: kind, deadline: deadline}

    with :ok <- append_frame(wal, {:waiter, waiter}) do
      :ets.insert(table, {{:waiter, run_id, name}, waiter})
      emit_wal_frame(wal, run_id, :park, step_key: name, meta: %{kind: kind})
      {:ok, waiter}
    end
  end

  defp emit_wal_frame(%__MODULE__{path: path}, run_id, op, opts) do
    Emit.emit(
      EmitEvent.wal_frame_committed(run_id, op, Keyword.put(opts, :wal_path, path)),
      topic: run_id
    )
  end

  @impl Store
  def get_waiter(%__MODULE__{index_table: table} = wal, run_id, name) do
    flush_before_read(wal)

    case :ets.lookup(table, {:waiter, run_id, name}) do
      [{_, waiter}] -> waiter
      [] -> nil
    end
  end

  @impl Store
  def waiters(%__MODULE__{index_table: table} = wal, run_id) do
    flush_before_read(wal)
    match_spec = [{{{:waiter, run_id, :_}, :"$1"}, [], [:"$1"]}]
    table |> :ets.select(match_spec) |> Enum.sort_by(& &1.name)
  end

  @impl Store
  def release(%__MODULE__{index_table: table} = wal, run_id, name) do
    with_row_lock(wal, {:run, run_id}, fn ->
      with :ok <- append_frame(wal, {:release_waiter, run_id, name}) do
        :ets.delete(table, {:waiter, run_id, name})
        :ok
      end
    end)
  end

  @impl Store
  def release_all(%__MODULE__{index_table: table} = wal, run_id) do
    with_row_lock(wal, {:run, run_id}, fn ->
      with :ok <- append_frame(wal, {:release_all_waiters, run_id}) do
        match_spec = [{{{:waiter, run_id, :_}, :_}, [], [true]}]
        :ets.select_delete(table, match_spec)
        :ok
      end
    end)
  end

  # ===================================================================
  # Internal Binary Framing & Hydration
  # ===================================================================

  # Ack-class append: the writer replies only after the frame's batch is written and
  # datasynced to the open device (crash window: none for this caller). A dead writer
  # (store killed) exits the caller - a loud failure, never a silent loss.
  defp append_frame(%__MODULE__{writer: writer}, term) do
    Writer.append_ack(writer, encode_frame(term))
  end

  defp append_frames(%__MODULE__{writer: writer}, terms) when is_list(terms) do
    frames = IO.iodata_to_binary(Enum.map(terms, &encode_frame/1))
    Writer.append_ack(writer, frames)
  end

  defp encode_frame(term) do
    payload = :erlang.term_to_binary(term, [:deterministic, minor_version: 2])
    len = byte_size(payload)
    crc = :erlang.crc32(payload)
    <<len::unsigned-integer-32, crc::unsigned-integer-32, payload::binary>>
  end

  # Returns :ok or {:error, {:wal_integrity, detail}}. A torn tail is truncated at the last
  # good frame boundary (crash recovery); a mid-stream CRC/decoding failure is a typed error.
  defp hydrate_index(%__MODULE__{path: path} = wal) do
    max = Application.get_env(:ash_pplan, :max_wal_bytes, @default_max_wal_bytes)

    case File.stat(path) do
      {:ok, %{size: size}} when size > max ->
        {:error, {:wal_too_large, size, max}}

      {:ok, _} ->
        case File.read(path) do
          {:ok, binary} -> parse_frames(binary, wal, 0)
          {:error, :enoent} -> :ok
          {:error, reason} -> {:error, {:io_error, reason}}
        end

      {:error, :enoent} ->
        :ok

      {:error, reason} ->
        {:error, {:io_error, reason}}
    end
  end

  defp parse_frames(<<>>, _wal, _offset), do: :ok

  defp parse_frames(tail, wal, offset) when byte_size(tail) < 8 do
    truncate_tail(wal, offset)
  end

  defp parse_frames(
         <<len::unsigned-integer-32, crc::unsigned-integer-32, rest::binary>>,
         wal,
         offset
       ) do
    if len > byte_size(rest) do
      # A flipped length field looks like a torn tail; if any intact frame follows, it is
      # mid-stream corruption and truncating would delete acked frames -> refuse.
      if valid_frame_in?(rest, 0) do
        {:error, {:wal_integrity, {:bad_length, offset}}}
      else
        truncate_tail(wal, offset)
      end
    else
      <<payload::binary-size(^len), tail::binary>> = rest

      if :erlang.crc32(payload) == crc do
        case decode_frame(payload) do
          {:ok, frame} ->
            case apply_frame_to_index(frame, wal.index_table) do
              {:error, _} = err -> err
              _ok -> parse_frames(tail, wal, offset + 8 + len)
            end

          {:error, _} = err ->
            err
        end
      else
        # J2-02: CRC failure with no valid frame anywhere after it is a torn tail (unsynced
        # page at crash) -> truncate it. CRC failure followed by an intact frame is
        # mid-stream corruption -> typed error, later frames are never dropped.
        if valid_frame_after?(tail) or valid_frame_in?(rest, 1) do
          {:error, {:wal_integrity, {:crc_mismatch, offset}}}
        else
          truncate_tail(wal, offset)
        end
      end
    end
  end

  # True when a CRC-valid, decodable frame starts at ANY byte offset of `bin` (a corrupt
  # length field can desynchronise frame boundaries, so scan byte-wise). Failure path only.
  defp valid_frame_after?(bin), do: valid_frame_in?(bin, 0)

  defp valid_frame_in?(bin, skip) when skip >= byte_size(bin), do: false

  defp valid_frame_in?(bin, skip) do
    <<_::binary-size(^skip), cand::binary>> = bin

    case cand do
      <<len::unsigned-integer-32, crc::unsigned-integer-32, rest::binary>>
      when len > 0 and len <= byte_size(rest) ->
        <<payload::binary-size(^len), _::binary>> = rest

        if :erlang.crc32(payload) == crc and match?({:ok, _}, decode_frame(payload)) do
          true
        else
          valid_frame_in?(bin, skip + 1)
        end

      _ ->
        valid_frame_in?(bin, skip + 1)
    end
  end

  defp decode_frame(payload) do
    try do
      {:ok, :erlang.binary_to_term(payload, [:safe])}
    rescue
      _ -> {:error, {:wal_integrity, :undecodable_frame}}
    end
  end

  defp truncate_tail(%__MODULE__{path: path}, offset) do
    # Rewrite the kept prefix to a temp file, then atomically rename over the WAL, so a
    # crash mid-truncate never leaves a half-written log.
    max = Application.get_env(:ash_pplan, :max_wal_bytes, @default_max_wal_bytes)
    tmp = "#{path}.truncate.#{System.pid()}.#{:erlang.unique_integer([:positive])}.tmp"

    if offset > max do
      {:error, {:wal_too_large, offset, max}}
    else
      with {:ok, keep} <- pread_prefix(path, offset),
           :ok <- write_synced(tmp, keep),
           :ok <- File.rename(tmp, path) do
        sync_dir(Path.dirname(path))
        :ok
      else
        {:error, {:io_error, _} = e} ->
          {:error, e}

        {:error, reason} ->
          _ = File.rm(tmp)
          {:error, {:io_error, reason}}
      end
    end
  end

  defp write_synced(path, data) do
    case :file.open(path, [:raw, :write, :binary]) do
      {:ok, fd} ->
        result =
          with :ok <- :file.write(fd, data), do: :file.sync(fd)

        _ = :file.close(fd)
        result

      {:error, _} = err ->
        err
    end
  end

  # Best-effort parent-directory fsync so the rename is durable; some platforms refuse.
  defp sync_dir(dir) do
    case :file.open(dir, [:read, :raw]) do
      {:ok, fd} ->
        _ = :file.sync(fd)
        _ = :file.close(fd)
        :ok

      _ ->
        :ok
    end
  end

  defp pread_prefix(_path, 0), do: {:ok, <<>>}

  defp pread_prefix(path, offset) do
    case :file.open(path, [:read, :raw, :binary]) do
      {:ok, fd} ->
        try do
          case :file.pread(fd, 0, offset) do
            {:ok, data} when byte_size(data) == offset -> {:ok, data}
            {:ok, _short} -> {:error, :short_read}
            :eof -> {:error, :short_read}
            {:error, reason} -> {:error, reason}
          end
        after
          :file.close(fd)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Re-derives the volatile {:wal_seq} counter row from the maximum seq present in the
  # replayed index, so ids/ordering stay monotonic across reopen.
  defp hydrate_seq(%__MODULE__{index_table: table}) do
    max =
      table
      |> :ets.tab2list()
      |> Enum.reduce(0, fn
        {_, %Record{seq: s}}, acc when is_integer(s) -> max(acc, s)
        {_, %Checkpoint{seq: s}}, acc when is_integer(s) -> max(acc, s)
        {_, %Signal{seq: s}}, acc when is_integer(s) -> max(acc, s)
        _, acc -> acc
      end)

    :ets.insert(table, {{:wal_seq}, max})
    :ok
  end

  defp apply_frame_to_index({:start_run, record}, table),
    do: :ets.insert(table, {{:run, record.id}, record})

  defp apply_frame_to_index({:claim, id, claimer, exp, now, lease_ms}, table) do
    case :ets.lookup(table, {:run, id}) do
      [{_, rec}] ->
        :ets.insert(
          table,
          {{:run, id},
           %{
             rec
             | lease_until: DateTime.from_unix!(exp, :millisecond),
               lease_ms: lease_ms,
               claimed_by: claimer,
               claimed_at: now
           }}
        )

      [] ->
        :ok
    end
  end

  defp apply_frame_to_index({:claim, id, claimer, exp, now}, table) do
    case :ets.lookup(table, {:run, id}) do
      [{_, rec}] ->
        :ets.insert(
          table,
          {{:run, id},
           %{
             rec
             | lease_until: DateTime.from_unix!(exp, :millisecond),
               claimed_by: claimer,
               claimed_at: now
           }}
        )

      [] ->
        :ok
    end
  end

  defp apply_frame_to_index({:release_claim, id}, table) do
    case :ets.lookup(table, {:run, id}) do
      [{_, rec}] ->
        :ets.insert(
          table,
          {{:run, id}, %{rec | lease_until: nil, lease_ms: nil, claimed_by: nil, claimed_at: nil}}
        )

      [] ->
        :ok
    end
  end

  defp apply_frame_to_index({:renew_claim, id, claimer, exp, lease_ms}, table) do
    case :ets.lookup(table, {:run, id}) do
      [{_, %Record{claimed_by: ^claimer} = rec}] ->
        :ets.insert(
          table,
          {{:run, id},
           %{rec | lease_until: DateTime.from_unix!(exp, :millisecond), lease_ms: lease_ms}}
        )

      _ ->
        :ok
    end
  end

  defp apply_frame_to_index({:renew_claim, id, claimer, exp}, table) do
    case :ets.lookup(table, {:run, id}) do
      [{_, %Record{claimed_by: ^claimer} = rec}] ->
        :ets.insert(
          table,
          {{:run, id}, %{rec | lease_until: DateTime.from_unix!(exp, :millisecond)}}
        )

      _ ->
        :ok
    end
  end

  defp apply_frame_to_index({:checkpoint, cp}, table),
    do: :ets.insert(table, {{:checkpoint, cp.run_id, cp.step_key}, cp})

  defp apply_frame_to_index({:checkpoint_undone, run_id, step_key, now}, table) do
    case :ets.lookup(table, {:checkpoint, run_id, step_key}) do
      [{_, cp}] ->
        :ets.insert(table, {{:checkpoint, run_id, step_key}, %{cp | undone_at: now}})

      [] ->
        :ok
    end
  end

  defp apply_frame_to_index({:transition, run_id, to_status, attrs}, table) do
    case :ets.lookup(table, {:run, run_id}) do
      [{_, rec}] ->
        updated =
          rec
          |> Map.put(:status, to_status)
          |> Map.merge(Map.drop(attrs, [:id, :version, :seq, :status]))
          |> Map.update!(:version, &(&1 + 1))

        :ets.insert(table, {{:run, run_id}, updated})

      [] ->
        :ok
    end
  end

  defp apply_frame_to_index({:signal, sig}, table),
    do: :ets.insert(table, {{:signal, sig.run_id, sig.id}, sig})

  defp apply_frame_to_index({:consume_signal, signal_id, now}, table) do
    match_spec = [{{{:signal, :_, signal_id}, :"$2"}, [], [:"$2"]}]

    case :ets.select(table, match_spec) do
      [%Signal{consumed_at: nil, run_id: run_id} = sig] ->
        :ets.insert(table, {{:signal, run_id, signal_id}, %{sig | consumed_at: now}})

      _ ->
        :ok
    end
  end

  defp apply_frame_to_index({:waiter, waiter}, table),
    do: :ets.insert(table, {{:waiter, waiter.run_id, waiter.name}, waiter})

  defp apply_frame_to_index({:release_waiter, run_id, name}, table),
    do: :ets.delete(table, {:waiter, run_id, name})

  defp apply_frame_to_index({:release_all_waiters, run_id}, table) do
    match_spec = [{{{:waiter, run_id, :_}, :_}, [], [true]}]
    :ets.select_delete(table, match_spec)
  end

  defp apply_frame_to_index(other, _table),
    do: {:error, {:wal_integrity, {:unknown_frame, other}}}

  # ===================================================================
  # Batched append writer (Z6)
  # ===================================================================

  defmodule Writer do
    use GenServer

    @moduledoc """
    Per-store append writer: one open file device, batched writes, caller-acked
    durability. See the parent module's "Batched append writer (Z6)" section.
    """

    @batch_frames 32
    @flush_ms 25

    defstruct [:fd, :buf, :buf_count, :pending, :timer, sync: true, linger_ms: 0, min_batch: 1]

    @type t :: %__MODULE__{
            fd: :file.io_device(),
            buf: [binary()],
            buf_count: non_neg_integer(),
            pending: [GenServer.from()],
            timer: reference() | nil,
            sync: boolean(),
            linger_ms: non_neg_integer(),
            min_batch: pos_integer()
          }

    # Bounded call contract (mirrors Dets): no client call may block on :infinity. A wedged
    # writer surfaces as a typed `{:timeout, {GenServer, :call, _}}` exit.
    @call_timeout_ms 60_000

    # -- API ---------------------------------------------------------

    @spec start_link(Path.t()) :: GenServer.on_start()
    def start_link(path) do
      GenServer.start_link(__MODULE__, path)
    end

    # Ack-class append: blocks the caller until its frame's batch hits the device.
    @spec append_ack(GenServer.server(), iodata()) :: :ok | {:error, {:io_error, term()}}
    def append_ack(pid, frame) do
      GenServer.call(pid, {:ack, frame}, @call_timeout_ms)
    end

    # Fire-and-forget append: buffered, flushed at @batch_frames / @flush_ms / read.
    # No store callback uses this path today (kept for future non-ack callers).
    @spec append_async(GenServer.server(), iodata()) :: :ok
    def append_async(pid, frame) do
      GenServer.cast(pid, {:nack, frame})
    end

    # Durability-before-read / close: drain the buffer now.
    @spec flush(GenServer.server()) :: :ok | {:error, {:io_error, term()}}
    def flush(pid) do
      GenServer.call(pid, :flush, @call_timeout_ms)
    end

    @spec flush_and_stop(GenServer.server()) :: :ok | {:error, {:io_error, term()}}
    def flush_and_stop(pid) do
      GenServer.call(pid, :flush_and_stop, @call_timeout_ms)
    end

    # -- Server ------------------------------------------------------

    @impl GenServer
    def init(path) do
      case File.open(path, [:raw, :binary, :append]) do
        {:ok, fd} ->
          # Test-only opt-out: `config :ash_pplan, :wal_datasync, false` skips fsync (default true).
          sync = Application.get_env(:ash_pplan, :wal_datasync, true) != false

          linger_ms =
            case Application.get_env(:ash_pplan, :wal_group_commit_linger_ms, 0) do
              ms when is_integer(ms) and ms > 0 -> ms
              _ -> 0
            end

          min_batch =
            case Application.get_env(:ash_pplan, :wal_group_commit_min_batch, 1) do
              n when is_integer(n) and n >= 1 -> min(n, @batch_frames)
              _ -> 1
            end

          {:ok,
           %__MODULE__{
             fd: fd,
             buf: [],
             buf_count: 0,
             pending: [],
             timer: nil,
             sync: sync,
             linger_ms: linger_ms,
             min_batch: min_batch
           }}

        {:error, reason} ->
          {:stop, {:io_error, reason}}
      end
    end

    @impl GenServer
    def handle_call({:ack, frame}, from, st) do
      st = st |> push(frame, from) |> drain_mailbox()

      if st.linger_ms > 0 and st.buf_count < st.min_batch do
        {:noreply, arm_linger_timer(st)}
      else
        # Ack-class law: flush before ANY pending ack replies (coalesced frames ride along).
        # flush_buffer/1 replies to all pending callers via GenServer.reply/2; returning
        # {:noreply, ...} prevents sending a duplicate reply to `from`.
        case flush_buffer(st) do
          {:ok, st} -> {:noreply, st}
          {:error, reason, st} -> {:stop, {:io_error, reason}, st}
        end
      end
    end

    def handle_call(:flush, _from, st) do
      case flush_buffer(st) do
        {:ok, st} -> {:reply, :ok, st}
        {:error, reason, st} -> {:stop, {:io_error, reason}, {:error, {:io_error, reason}}, st}
      end
    end

    def handle_call(:flush_and_stop, _from, st) do
      case flush_buffer(st) do
        {:ok, st} -> {:stop, :normal, :ok, st}
        {:error, reason, st} -> {:stop, {:io_error, reason}, {:error, {:io_error, reason}}, st}
      end
    end

    @impl GenServer
    def handle_cast({:nack, frame}, st) do
      st = push(st, frame, nil)

      if st.buf_count >= @batch_frames do
        case flush_buffer(st) do
          {:ok, st} -> {:noreply, st}
          {:error, reason, st} -> {:stop, {:io_error, reason}, st}
        end
      else
        {:noreply, arm_timer(st)}
      end
    end

    @impl GenServer
    def handle_info(:flush_deadline, st) do
      case flush_buffer(%{st | timer: nil}) do
        {:ok, st} -> {:noreply, st}
        {:error, reason, st} -> {:stop, {:io_error, reason}, st}
      end
    end

    def handle_info(_msg, st), do: {:noreply, st}

    # -- Internals ---------------------------------------------------

    defp push(st, frame, from) do
      %{
        st
        | buf: [frame | st.buf],
          buf_count: st.buf_count + 1,
          pending: if(from, do: [from | st.pending], else: st.pending)
      }
    end

    # Coalescing: frames already queued behind the current message join this batch,
    # capped at @batch_frames so sustained concurrent writes flush bounded batches
    # instead of spinning in drain_mailbox/1 and starving callers.
    # Raw protocol tuples (:"$gen_call"/:"$gen_cast") so drain sees both classes.
    defp drain_mailbox(%{buf_count: count} = st) when count >= @batch_frames, do: st

    defp drain_mailbox(st) do
      receive do
        {:"$gen_call", from2, {:ack, frame}} -> drain_mailbox(push(st, frame, from2))
        {:"$gen_cast", {:nack, frame}} -> drain_mailbox(push(st, frame, nil))
      after
        0 -> st
      end
    end

    # ONE open+append per batch: a single iodata write to the persistent device, then
    # reply every acked caller in the batch. An acked frame is post-write, always.
    # Returns {:ok, st} | {:error, reason, st}. On I/O error every pending caller gets
    # {:error, {:io_error, reason}} and the caller of flush_buffer stops the Writer.
    defp flush_buffer(%{buf_count: 0} = st), do: {:ok, %{st | timer: nil}}

    defp flush_buffer(st) do
      if st.timer, do: Process.cancel_timer(st.timer)
      iodata = Enum.reverse(st.buf)

      # J2-01: group commit - one datasync per batch, BEFORE any ack reply.
      with :ok <- :file.write(st.fd, iodata),
           :ok <- if(st.sync, do: :file.datasync(st.fd), else: :ok) do
        Enum.each(st.pending, &GenServer.reply(&1, :ok))
        {:ok, %{st | buf: [], buf_count: 0, pending: [], timer: nil}}
      else
        {:error, reason} ->
          Enum.each(st.pending, &GenServer.reply(&1, {:error, {:io_error, reason}}))
          {:error, reason, %{st | buf: [], buf_count: 0, pending: [], timer: nil}}
      end
    end

    defp arm_linger_timer(%{timer: nil, linger_ms: linger_ms} = st) do
      %{st | timer: Process.send_after(self(), :flush_deadline, linger_ms)}
    end

    defp arm_linger_timer(st), do: st

    defp arm_timer(%{timer: nil} = st) do
      %{st | timer: Process.send_after(self(), :flush_deadline, @flush_ms)}
    end

    defp arm_timer(st), do: st
  end
end
