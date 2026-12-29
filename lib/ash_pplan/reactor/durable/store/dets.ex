defmodule AshPPlan.Reactor.Durable.Store.Dets do
  @moduledoc """
  Persistent `AshPPlan.Reactor.Durable.Store` backed by one DETS file owned by one GenServer.

  The server's mailbox serialises every call exactly as `Store.Ets` does, so claim, transition,
  consume_signal, claim_undo and record (insert-or-adopt) stay linearizable compare-and-set
  operations. Every mutating call is followed by `:dets.sync/1`, so a stopped, crashed or killed
  store process loses nothing a caller was told succeeded: start a new store on the same `:path`
  and the runs, standing checkpoints, signals, waiters, claim leases and sequence counter are
  intact.

  ## Options

    * `:path` (required) - DETS file path (binary or charlist).
    * `:name` - optional registered name of the GenServer.

  A node-local path lock refuses a second concurrent open of the same file with
  `{:error, {:path_in_use, path}}` - DETS itself permits double opens (with repair churn), which
  would let two servers interleave writes. A dead owner's lock is taken over, so a killed store
  reopens cleanly.

  Conformance is proven by the generated `AshPPlan.Test.StoreConformance` suite. Design derived
  from mbuhot/magma (MIT per its mix.exs).
  """
  use GenServer

  require Logger

  @behaviour AshPPlan.Reactor.Durable.Store

  alias AshPPlan.Reactor.Durable.{Checkpoint, Clock, Record, Signal, Status, Waiter}

  @protected_keys [:id, :version, :seq]

  # Volatile undo claims expire on this lease (measured from claim_undo's `now`) and live only
  # in server state - deliberately NOT in DETS: a killed store loses them, so a rollback killed
  # mid-undo leaves the checkpoint standing again and the next rollback re-runs the undo.
  @undo_claim_lease_ms 30_000

  # -- client ---------------------------------------------------------------------------------

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    Keyword.fetch!(opts, :path)
    gen_opts = if n = opts[:name], do: [name: n], else: []
    GenServer.start_link(__MODULE__, opts, gen_opts)
  end

  @impl AshPPlan.Reactor.Durable.Store
  def start_run(s, attrs), do: call(s, {:start_run, attrs})
  @impl AshPPlan.Reactor.Durable.Store
  def get_run(s, id), do: call(s, {:get_run, id})
  @impl AshPPlan.Reactor.Durable.Store
  def list_runs(s), do: call(s, :list_runs)
  @impl AshPPlan.Reactor.Durable.Store
  def transition(s, id, from, to, attrs), do: call(s, {:transition, id, from, to, attrs})
  @impl AshPPlan.Reactor.Durable.Store
  def claim(s, id, claimer, lease_ms, now), do: call(s, {:claim, id, claimer, lease_ms, now})
  @impl AshPPlan.Reactor.Durable.Store
  def release_claim(s, id, claimer), do: call(s, {:release_claim, id, claimer})
  @impl AshPPlan.Reactor.Durable.Store
  def renew_claim(s, id, claimer, lease_ms), do: call(s, {:renew_claim, id, claimer, lease_ms})
  @impl AshPPlan.Reactor.Durable.Store
  def checkpoints(s, id) when not is_nil(s) and not is_nil(id),
    do: call(s, {:checkpoints, id})
  @impl AshPPlan.Reactor.Durable.Store
  def standing(s, id), do: call(s, {:standing, id})
  @impl AshPPlan.Reactor.Durable.Store
  def snapshot(s, id), do: call(s, {:snapshot, id})
  @impl AshPPlan.Reactor.Durable.Store
  def record(s, id, key, label, output, meta),
    do: call(s, {:record, id, key, label, output, meta})

  @impl AshPPlan.Reactor.Durable.Store
  def claim_undo(s, id, key, now), do: call(s, {:claim_undo, id, key, now})
  @impl AshPPlan.Reactor.Durable.Store
  def mark_undone(s, id, key, now), do: call(s, {:mark_undone, id, key, now})
  @impl AshPPlan.Reactor.Durable.Store
  def release_undo(s, id, key), do: call(s, {:release_undo, id, key})
  @impl AshPPlan.Reactor.Durable.Store
  def take_signal(s, id, name, step_key, label, meta, now),
    do: call(s, {:take_signal, id, name, step_key, label, meta, now})

  @impl AshPPlan.Reactor.Durable.Store
  def deliver_signal(s, id, name, payload), do: call(s, {:deliver_signal, id, name, payload})
  @impl AshPPlan.Reactor.Durable.Store
  def pending_signal(s, id, name), do: call(s, {:pending_signal, id, name})
  @impl AshPPlan.Reactor.Durable.Store
  def consume_signal(s, sid, now), do: call(s, {:consume_signal, sid, now})
  @impl AshPPlan.Reactor.Durable.Store
  def park(s, id, name, kind, deadline, opts \\ []),
    do: call(s, {:park, id, name, kind, deadline, opts})

  @impl AshPPlan.Reactor.Durable.Store
  def get_waiter(s, id, name), do: call(s, {:get_waiter, id, name})
  @impl AshPPlan.Reactor.Durable.Store
  def waiters(s, id), do: call(s, {:waiters, id})
  @impl AshPPlan.Reactor.Durable.Store
  def release(s, id, name), do: call(s, {:release, id, name})
  @impl AshPPlan.Reactor.Durable.Store
  def release_all(s, id), do: call(s, {:release_all, id})
  @impl AshPPlan.Reactor.Durable.Store
  def signals(s, id), do: call(s, {:signals, id})

  # Bounded call contract: no client call may block on :infinity. The bound is far above the
  # proven healthy per-op cost (EngineCancelStormTest @op_timeout_ms = 30s including a
  # serialised sync backlog), so it only fires on a genuinely wedged server, converting an
  # eternal wedge into a typed `{:timeout, {GenServer, :call, _}}` exit the caller can recover
  # from (the kill-storm courts already recover by kill+reopen). Together with sync-on-write
  # only, this is the wedge fix: a reopened store's reply backlog can no longer pin callers
  # forever, and reads no longer pay the full-table sync that built the backlog.
  @call_timeout_ms 60_000

  defp call(s, msg), do: GenServer.call(s, msg, @call_timeout_ms)

  # Read-only messages: their reply promises nothing about durability, so they must not pay
  # `:dets.sync`. Under a kill storm the sync-per-op cost was the dominant term of the queue
  # latency; a backlog of queued reads each flushing the whole table is what turned a healthy
  # but slow reopened store into an alive-but-unresponsive wedge.
  @read_msgs [
    :get_run,
    :list_runs,
    :checkpoints,
    :standing,
    :snapshot,
    :pending_signal,
    :get_waiter,
    :waiters,
    :signals
  ]

  # -- server ---------------------------------------------------------------------------------

  @lock_table AshPPlan.Reactor.Durable.Store.Dets.PathLock
  @lock_sup AshPPlan.Reactor.Durable.Store.Dets.PathLock.Supervisor
  @lock_primary AshPPlan.Reactor.Durable.Store.Dets.PathLock.Primary
  @lock_heir AshPPlan.Reactor.Durable.Store.Dets.PathLock.Heir
  @max_lock_retries 64

  @impl GenServer
  def init(opts) do
    path = opts |> Keyword.fetch!(:path) |> to_string() |> Path.expand() |> to_charlist()
    tab = {__MODULE__, self(), make_ref()}

    case claim_path_lock(path) do
      :ok ->
        case open_with_repair_wait(tab, path) do
          {:ok, ^tab} ->
            # trap_exit only after a successful open: with the flag set during init, a failed
            # start_link also delivers {:EXIT, pid, reason} to a non-trapping caller and kills it
            Process.flag(:trap_exit, true)
            seq = lookup(tab, :seq, 0)
            {:ok, %{tab: tab, seq: seq, path: path, undo_claims: %{}}}

          {:error, reason} ->
            release_path_lock(path)
            {:stop, {:dets_open_failed, reason}}
        end

      {:error, {:path_in_use, _} = reason} ->
        {:stop, reason}
    end
  end

  # A kill mid-sync leaves the file header mid-repair: an immediate reopen transiently fails
  # with `not_a_dets_file` while DETS repair is still in progress (witnessed in the checkpoint
  # burst-kill soak), and succeeds seconds later. Retry ONLY that error, ONLY when the path
  # exists and is non-empty (a real corrupt/garbage path fails fast), strictly bounded:
  # @repair_retries x @repair_backoff_ms <= 750ms, well inside the burn-in soak's 10s reopen
  # budget - init can never hang on this.
  @repair_retries 3
  @repair_backoff_ms 250

  defp open_with_repair_wait(tab, path, tries \\ 0) do
    case :dets.open_file(tab, file: path, type: :set, access: :read_write) do
      {:ok, ^tab} = ok ->
        ok

      {:error, {:not_a_dets_file, _}} when tries < @repair_retries ->
        if repairable?(path) do
          # SLEEP-CLASS: POLL-STEP (bounded: 3 tries x 250ms = 750ms max; observable = :dets.open_file result)
          receive do
          after
            @repair_backoff_ms -> :ok
          end

          open_with_repair_wait(tab, path, tries + 1)
        else
          {:error, {:not_a_dets_file, path}}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp repairable?(path) do
    case File.stat(path) do
      {:ok, %{size: size}} -> size > 0
      _ -> false
    end
  end

  @impl GenServer
  def terminate(_reason, %{tab: tab, path: path}) do
    guarded(fn -> :dets.sync(tab) end)
    guarded(fn -> :dets.close(tab) end)
    guarded(fn -> release_path_lock(path) end)
    :ok
  end

  defp guarded(fun) do
    fun.()
  rescue
    ArgumentError -> :ok
  end

  @impl GenServer
  def handle_call(msg, _from, st) do
    {reply, st} = do_call(msg, st)

    # durability is only promised for mutating replies; flushing on every read multiplied
    # queue latency by the sync cost and built the wedge backlog after a kill+reopen
    if read_msg?(msg) do
      {:reply, reply, st}
    else
      case :dets.sync(st.tab) do
        :ok -> {:reply, reply, st}
        {:error, reason} -> {:reply, {:error, {:dets_sync_failed, reason}}, st}
      end
    end
  end

  defp read_msg?(msg) when is_atom(msg), do: msg in @read_msgs
  defp read_msg?(msg) when is_tuple(msg) and tuple_size(msg) > 0, do: elem(msg, 0) in @read_msgs

  defp next(st) do
    seq = st.seq + 1
    :ok = :dets.insert(st.tab, {:seq, seq})
    {seq, %{st | seq: seq}}
  end

  defp do_call({:start_run, attrs}, st) do
    id = Map.fetch!(attrs, :id)

    case fetch_run(st, id) do
      %Record{} ->
        {{:error, :exists}, st}

      nil ->
        {seq, st} = next(st)
        {parent_id, parent_signal} = parent(Map.get(attrs, :parent))

        base =
          attrs
          |> Map.drop([:parent | @protected_keys])
          |> Map.take(Map.keys(Map.from_struct(%Record{id: nil})))

        rec =
          struct!(Record, Map.merge(base, %{id: id, seq: seq, version: 1}))
          |> Map.merge(%{parent_id: parent_id, parent_signal: parent_signal})

        :ok = :dets.insert(st.tab, {{:run, id}, rec})
        {{:ok, rec}, st}
    end
  end

  defp do_call({:get_run, id}, st), do: {fetch_run(st, id), st}

  defp do_call(:list_runs, st) do
    runs =
      st.tab
      |> :dets.select([{{{:run, :_}, :"$1"}, [], [:"$1"]}])
      |> Enum.sort_by(& &1.seq)

    {runs, st}
  end

  defp do_call({:transition, id, from, to, attrs}, st) do
    case fetch_run(st, id) do
      nil ->
        {{:error, :not_found}, st}

      rec ->
        cond do
          not from_ok?(from, rec.status) ->
            {{:error, :stale}, st}

          not Status.can?(rec.status, to) ->
            {{:error, :illegal}, st}

          true ->
            {{:ok, put_run(st, rec, Map.put(attrs, :status, to))}, st}
        end
    end
  end

  defp do_call({:claim, _id, _claimer, lease_ms, _now}, st)
       when not is_integer(lease_ms) or lease_ms <= 0 do
    {:taken, st}
  end

  defp do_call({:claim, id, claimer, lease_ms, now}, st) do
    case fetch_run(st, id) do
      nil ->
        {:taken, st}

      rec ->
        if not Status.terminal?(rec.status) and claimable?(rec, claimer, now) do
          new =
            put_run(st, rec, %{
              claimed_by: claimer,
              claimed_at: now,
              lease_ms: lease_ms,
              lease_until: Clock.add(now, lease_ms)
            })

          {{:ok, new}, st}
        else
          {:taken, st}
        end
    end
  end

  defp do_call({:renew_claim, id, claimer, lease_ms}, st) do
    case fetch_run(st, id) do
      %Record{claimed_by: ^claimer, claimed_at: at} = rec
      when not is_nil(claimer) and not is_nil(at) and is_integer(lease_ms) and lease_ms > 0 ->
        now = Clock.now()
        new = put_run(st, rec, %{lease_ms: lease_ms, lease_until: Clock.add(now, lease_ms)})
        {{:ok, new}, st}

      _ ->
        {:taken, st}
    end
  end

  defp do_call({:release_claim, id, claimer}, st) do
    case fetch_run(st, id) do
      %Record{claimed_by: ^claimer} = rec when not is_nil(claimer) ->
        put_run(st, rec, %{claimed_by: nil, claimed_at: nil, lease_ms: nil, lease_until: nil})
        {:ok, st}

      _ ->
        {:ok, st}
    end
  end

  defp do_call({:checkpoints, id}, st),
    do: {Map.new(cps(st, id), &{&1.step_key, &1}), st}

  defp do_call({:standing, id}, st),
    do: {Enum.filter(cps(st, id), &is_nil(&1.undone_at)), st}

  # one consistent read inside a single GenServer message: run plus standing in ascending
  # seq (seq-capped snapshot), so the consumer needs no per-call sort
  defp do_call({:snapshot, id}, st) do
    case fetch_run(st, id) do
      nil ->
        {nil, st}

      run ->
        standing =
          st
          |> cps(id)
          |> Enum.filter(&is_nil(&1.undone_at))
          |> Enum.sort_by(& &1.seq)

        {{run, standing}, st}
    end
  end

  defp do_call({:record, id, key, label, output, meta}, st) do
    case lookup(st.tab, {:cp, id, key}, nil) do
      %Checkpoint{} = cp ->
        {{:ok, cp}, %{st | undo_claims: Map.delete(st.undo_claims, {id, key})}}

      nil ->
        case fetch_run(st, id) do
          %Record{status: :cancelling} ->
            {{:error, :cancelling}, st}

          %Record{status: s} ->
            if Status.terminal?(s),
              do: {{:error, :terminal}, st},
              else: insert_cp(st, id, key, label, output, meta)

          nil ->
            insert_cp(st, id, key, label, output, meta)
        end
    end
  end

  # Volatile undo claim (server state): a live claim makes a re-claim :taken; an expired one is
  # taken over. `undone_at` is written only by mark_undone/4, after the undo effect succeeded.
  defp do_call({:claim_undo, id, key, now}, st) do
    case lookup(st.tab, {:cp, id, key}, nil) do
      %Checkpoint{undone_at: nil} = cp ->
        if undo_claim_live?(st, id, key, now) do
          {:taken, st}
        else
          expires = Clock.add(now, @undo_claim_lease_ms)
          {{:ok, cp}, %{st | undo_claims: Map.put(st.undo_claims, {id, key}, expires)}}
        end

      _ ->
        {:taken, st}
    end
  end

  # Guarded idempotent mark: first mark writes `undone_at` and clears the volatile claim;
  # a re-mark answers the already-marked checkpoint unchanged.
  defp do_call({:mark_undone, id, key, now}, st) do
    case lookup(st.tab, {:cp, id, key}, nil) do
      %Checkpoint{undone_at: nil} = cp ->
        cp = %{cp | undone_at: now}
        :ok = :dets.insert(st.tab, {{:cp, id, key}, cp})
        {{:ok, cp}, %{st | undo_claims: Map.delete(st.undo_claims, {id, key})}}

      %Checkpoint{} = cp ->
        {{:ok, cp}, %{st | undo_claims: Map.delete(st.undo_claims, {id, key})}}

      nil ->
        {{:error, :not_found}, st}
    end
  end

  defp do_call({:release_undo, id, key}, st) do
    {:ok, %{st | undo_claims: Map.delete(st.undo_claims, {id, key})}}
  end

  # Atomic consume-once take in one message (same law as Ets; the handle_call wrapper syncs
  # before the reply because :take_signal is not in @read_msgs): FIFO-find the pending signal;
  # `:none` when absent. A pending signal with a standing checkpoint for step_key is the replay
  # adopt (crash after commit): consume the re-delivered signal, release the waiter, return the
  # standing cp. Without one it is the fresh take: insert cp (output = payload), consume the
  # signal and release the waiter - committed together in one serialised transition. STRICT
  # law: no pending signal means `:none` for every step key — the ADOPT-consume transition is
  # pending-signal-gated (never adopt-regardless); engine crash recovery replays from the
  # standing checkpoint set, not from take_signal.
  defp do_call({:take_signal, id, name, key, label, meta, now}, st) do
    case Enum.find(sigs(st, id), :__missing__, &(&1.name == name and is_nil(&1.consumed_at))) do
      :__missing__ ->
        {:none, st}

      sig ->
        case lookup(st.tab, {:cp, id, key}, nil) do
          %Checkpoint{} = cp ->
            :ok = :dets.insert(st.tab, {{:sig, sig.id}, %{sig | consumed_at: now}})
            :ok = :dets.delete(st.tab, {:waiter, id, name})
            {{:ok, cp}, st}

          nil ->
            case fetch_run(st, id) do
              %Record{status: :cancelling} ->
                {:none, st}

              %Record{status: s} ->
                if Status.terminal?(s) do
                  {:none, st}
                else
                  {{:ok, cp}, st} = insert_cp(st, id, key, label, sig.payload, meta)
                  :ok = :dets.insert(st.tab, {{:sig, sig.id}, %{sig | consumed_at: now}})
                  :ok = :dets.delete(st.tab, {:waiter, id, name})
                  {{:ok, cp}, st}
                end

              nil ->
                {{:ok, cp}, st} = insert_cp(st, id, key, label, sig.payload, meta)
                :ok = :dets.insert(st.tab, {{:sig, sig.id}, %{sig | consumed_at: now}})
                :ok = :dets.delete(st.tab, {:waiter, id, name})
                {{:ok, cp}, st}
            end
        end
    end
  end

  defp do_call({:deliver_signal, id, name, payload}, st) do
    {seq, st} = next(st)
    sig = %Signal{id: seq, run_id: id, name: name, payload: payload, seq: seq}
    :ok = :dets.insert(st.tab, {{:sig, seq}, sig})
    {{:ok, sig}, st}
  end

  defp do_call({:pending_signal, id, name}, st) do
    {st |> sigs(id) |> Enum.find(&(&1.name == name and is_nil(&1.consumed_at))), st}
  end

  defp do_call({:consume_signal, sid, now}, st) do
    case lookup(st.tab, {:sig, sid}, nil) do
      %Signal{consumed_at: nil} = sig ->
        sig = %{sig | consumed_at: now}
        :ok = :dets.insert(st.tab, {{:sig, sid}, sig})
        {{:ok, sig}, st}

      _ ->
        {:taken, st}
    end
  end

  defp do_call({:park, id, name, kind, deadline, opts}, st) do
    case lookup(st.tab, {:waiter, id, name}, nil) do
      %Waiter{} = w ->
        if Keyword.get(opts, :overwrite, false),
          do: {{:ok, insert_waiter(st, id, name, kind, deadline)}, st},
          else: {{:ok, w}, st}

      nil ->
        {{:ok, insert_waiter(st, id, name, kind, deadline)}, st}
    end
  end

  defp do_call({:get_waiter, id, name}, st),
    do: {lookup(st.tab, {:waiter, id, name}, nil), st}

  defp do_call({:waiters, id}, st) do
    ws = :dets.select(st.tab, [{{{:waiter, id, :_}, :"$1"}, [], [:"$1"]}])
    {Enum.sort_by(ws, & &1.name), st}
  end

  defp do_call({:release, id, name}, st) do
    :ok = :dets.delete(st.tab, {:waiter, id, name})
    {:ok, st}
  end

  defp do_call({:release_all, id}, st) do
    :dets.match_delete(st.tab, {{:waiter, id, :_}, :_})
    {:ok, st}
  end

  defp do_call({:signals, id}, st), do: {sigs(st, id), st}

  # -- helpers --------------------------------------------------------------------------------

  defmodule PathLockKeeper do
    @moduledoc false
    use GenServer

    @spec start_link({atom(), atom(), atom()}) :: GenServer.on_start()
    def start_link({name, peer_name, tab}) do
      GenServer.start_link(__MODULE__, {peer_name, tab}, name: name)
    end

    @impl GenServer
    def init({peer_name, tab}) do
      Process.flag(:trap_exit, true)
      ensure_tab(tab, peer_name)
      {:ok, {peer_name, tab}}
    end

    @impl GenServer
    def handle_call({:bind_heir, pid}, _from, {_peer_name, tab} = st) do
      maybe_set_heir(tab, pid)
      {:reply, :ok, st}
    end

    def handle_call(:ensure_table, _from, {peer_name, tab} = st) do
      ensure_tab(tab, peer_name)
      {:reply, :ok, st}
    end

    @impl GenServer
    def handle_info({:"ETS-TRANSFER", _tab, _former_owner, _data}, {peer_name, tab} = st) do
      case Process.whereis(peer_name) do
        pid when is_pid(pid) and pid != self() ->
          maybe_set_heir(tab, pid)

        _ ->
          Process.send_after(self(), :rebind_heir, 10)
      end

      {:noreply, st}
    end

    def handle_info(:rebind_heir, {peer_name, tab} = st) do
      case Process.whereis(peer_name) do
        pid when is_pid(pid) and pid != self() ->
          maybe_set_heir(tab, pid)

        _ ->
          if :ets.whereis(tab) != :undefined and :ets.info(tab, :owner) == self() and
               :ets.info(tab, :heir) == :none do
            Process.send_after(self(), :rebind_heir, 10)
          end
      end

      {:noreply, st}
    end

    def handle_info(_msg, st), do: {:noreply, st}

    defp ensure_tab(tab, peer_name) do
      created? =
        if :ets.whereis(tab) == :undefined do
          try do
            :ets.new(tab, [:named_table, :public, :set, read_concurrency: true])
            true
          rescue
            ArgumentError -> false
          end
        else
          false
        end

      if created?, do: rehydrate_open_locks(tab)

      case Process.whereis(peer_name) do
        pid when is_pid(pid) ->
          maybe_set_heir(tab, pid)

          try do
            GenServer.call(pid, {:bind_heir, self()}, 1_000)
          catch
            :exit, _ -> :ok
          end

        nil ->
          Process.send_after(self(), :rebind_heir, 10)
      end
    end

    defp maybe_set_heir(tab, pid) do
      if is_pid(pid) and pid != self() and Process.alive?(pid) and
           :ets.info(tab, :owner) == self() do
        try do
          :ets.setopts(tab, {:heir, pid, :handoff})
        rescue
          ArgumentError -> :ok
        end
      end

      :ok
    end

    # If the lock table is ever destroyed outright (e.g. manual `:ets.delete/1` or supervisor
    # tree teardown), rebuild active path slots from live `{mod, owner_pid, ref}` DETS tables
    # before admitting any new open.
    defp rehydrate_open_locks(tab) do
      now = System.monotonic_time()

      Enum.each(:dets.all(), fn
        {mod, owner, ref} = dets_tab
        when is_atom(mod) and is_pid(owner) and is_reference(ref) ->
          if Process.alive?(owner) do
            case :dets.info(dets_tab, :filename) do
              open_path when is_list(open_path) ->
                try do
                  :ets.insert_new(tab, {open_path, owner, now})
                rescue
                  ArgumentError -> :ok
                end

              _ ->
                :ok
            end
          end

        _ ->
          :ok
      end)
    end
  end

  defp lock_table do
    if lock_daemon_healthy?() do
      @lock_table
    else
      ensure_lock_daemon()
      @lock_table
    end
  end

  defp lock_daemon_healthy? do
    :ets.whereis(@lock_table) != :undefined and is_pid(Process.whereis(@lock_sup))
  end

  # The named lock table must outlive every claimer and survive owner crashes without
  # leaking orphan processes under concurrent startup. `:global.trans/3` on `[node()]`
  # serialises cold-start / recovery on this node; a supervised primary + heir pair holds
  # `@lock_table` with mutual `:heir` handoff so killing the table owner transfers ownership
  # in the BEAM runtime without dropping held path locks.
  defp ensure_lock_daemon do
    :global.trans(
      {@lock_table, self()},
      fn ->
        case Process.whereis(@lock_sup) do
          sup when is_pid(sup) ->
            if :ets.whereis(@lock_table) == :undefined or
                 not is_pid(:ets.info(@lock_table, :heir)) do
              repair_existing_keepers()
            end

            :ok

          nil ->
            await_unregistered(@lock_primary, 50)
            await_unregistered(@lock_heir, 50)
            start_lock_supervisor()
        end
      end,
      [node()]
    )
  end

  defp repair_existing_keepers do
    Enum.each([@lock_primary, @lock_heir], fn name ->
      case Process.whereis(name) do
        pid when is_pid(pid) ->
          try do
            GenServer.call(pid, :ensure_table, 5_000)
          catch
            :exit, _ -> :ok
          end

        nil ->
          :ok
      end
    end)
  end

  defp start_lock_supervisor do
    ref = make_ref()
    me = self()

    {pid, mref} =
      spawn_monitor(fn ->
        children = [
          Supervisor.child_spec(
            {PathLockKeeper, {@lock_primary, @lock_heir, @lock_table}},
            id: :primary
          ),
          Supervisor.child_spec(
            {PathLockKeeper, {@lock_heir, @lock_primary, @lock_table}},
            id: :heir
          )
        ]

        result =
          case Supervisor.start_link(children,
                 strategy: :one_for_one,
                 name: @lock_sup,
                 max_restarts: 1_000,
                 max_seconds: 1
               ) do
            {:ok, sup} ->
              Process.unlink(sup)
              :ok

            {:error, {:already_started, _sup}} ->
              :ok

            {:error, reason} ->
              {:error, reason}
          end

        send(me, {:lock_table_ready, ref, result})
      end)

    receive do
      {:lock_table_ready, ^ref, :ok} ->
        Process.demonitor(mref, [:flush])
        :ok

      {:lock_table_ready, ^ref, {:error, reason}} ->
        Process.demonitor(mref, [:flush])

        Logger.warning("Store.Dets lock supervisor failed to start: #{inspect(reason)}")

        {:error, reason}

      {:DOWN, ^mref, :process, ^pid, reason} ->
        Logger.warning("Store.Dets lock supervisor bootstrap process crashed: #{inspect(reason)}")

        {:error, {:lock_supervisor_boot_crashed, reason}}
    after
      5_000 ->
        Process.demonitor(mref, [:flush])

        Logger.warning("Store.Dets lock supervisor bootstrap timed out after 5000ms")

        {:error, :lock_supervisor_boot_timeout}
    end
  end

  defp await_unregistered(_name, 0), do: :ok

  defp await_unregistered(name, tries) do
    case Process.whereis(name) do
      nil ->
        :ok

      pid when is_pid(pid) ->
        if tries == 1, do: Process.exit(pid, :kill)

        # SLEEP-CLASS: POLL-STEP (bounded: 50 tries x 10ms; observable = Process.whereis; last try kills)
        receive do
        after
          10 -> :ok
        end

        await_unregistered(name, tries - 1)
    end
  end

  defp claim_path_lock(path), do: claim_path_lock(path, @max_lock_retries)

  defp claim_path_lock(path, 0), do: {:error, {:path_in_use, path}}

  defp claim_path_lock(path, retries) do
    tab = lock_table()
    now = System.monotonic_time()

    try do
      case :ets.insert_new(tab, {path, self(), now}) do
        true ->
          :ok

        false ->
          case :ets.lookup(tab, path) do
            [{^path, pid, _} = entry] ->
              if is_pid(pid) and Process.alive?(pid) do
                {:error, {:path_in_use, path}}
              else
                # Compare-and-delete the exact dead-owner tuple via `:ets.delete_object/2`.
                # A key-only `:ets.delete(tab, path)` would let a late racer delete a live
                # winner's slot (ABA takeover double-open). Only one `insert_new` wins;
                # losers retry against the live winner or retry takeover.
                :ets.delete_object(tab, entry)

                case :ets.insert_new(tab, {path, self(), now}) do
                  true -> :ok
                  false -> claim_path_lock(path, retries - 1)
                end
              end

            [] ->
              claim_path_lock(path, retries - 1)
          end
      end
    rescue
      ArgumentError ->
        ensure_lock_daemon()
        claim_path_lock(path, retries - 1)
    end
  end

  defp release_path_lock(path) do
    # Only delete the slot if owned by `self()`, and guard against table disappearance
    # between `whereis` and `match_delete` so `terminate/2` can never crash.
    case :ets.whereis(@lock_table) do
      :undefined ->
        :ok

      _tab ->
        try do
          :ets.match_delete(@lock_table, {path, self(), :_})
          :ok
        rescue
          ArgumentError -> :ok
        end
    end
  end

  defp lookup(tab, key, default) do
    case :dets.lookup(tab, key) do
      [{_, v}] -> v
      [] -> default
    end
  end

  defp parent({pid, sig}), do: {pid, sig}
  defp parent(nil), do: {nil, nil}

  defp insert_cp(st, id, key, label, output, meta) do
    {seq, st} = next(st)

    cp = %Checkpoint{
      run_id: id,
      step_key: key,
      label: label,
      name: Map.get(meta, :name),
      output: output,
      impl: Map.get(meta, :impl),
      args: Map.get(meta, :args),
      seq: seq
    }

    :ok = :dets.insert(st.tab, {{:cp, id, key}, cp})
    {{:ok, cp}, st}
  end

  defp fetch_run(st, id), do: lookup(st.tab, {:run, id}, nil)

  defp put_run(st, rec, attrs) do
    new =
      rec
      |> Map.merge(Map.drop(attrs, @protected_keys))
      |> Map.update!(:version, &(&1 + 1))

    :ok = :dets.insert(st.tab, {{:run, rec.id}, new})
    new
  end

  defp from_ok?(:any, status), do: not Status.terminal?(status)
  defp from_ok?(from, status) when is_list(from), do: Enum.member?(from, status)

  # The lease lives on the record: claimed + nil `lease_until` fails CLOSED (never claimable by
  # another claimer), so a lost lease write can never be silently claimed over.
  defp claimable?(%Record{claimed_at: nil}, _claimer, _now), do: true

  defp claimable?(%Record{claimed_by: by}, claimer, _now)
       when not is_nil(claimer) and by == claimer,
       do: true

  defp claimable?(%Record{lease_until: nil}, _claimer, _now), do: false

  defp claimable?(%Record{lease_until: until}, _claimer, now),
    do: DateTime.compare(now, until) != :lt

  defp undo_claim_live?(st, id, key, now) do
    case Map.get(st.undo_claims, {id, key}) do
      nil -> false
      expires -> DateTime.compare(now, expires) == :lt
    end
  end

  defp cps(st, id) do
    st.tab
    |> :dets.select([{{{:cp, id, :_}, :"$1"}, [], [:"$1"]}])
    |> Enum.sort_by(& &1.seq)
  end

  defp sigs(st, id) do
    # filter by run_id inside DETS (match-spec map pattern) instead of post-filtering every
    # signal in the table: pending_signal/signals were O(total sigs) per call, which under
    # storm load grew linearly with acked writes and lengthened every read's queue stay
    ms = [{{{:sig, :_}, :"$1"}, [{:==, {:map_get, :run_id, :"$1"}, id}], [:"$1"]}]

    st.tab
    |> :dets.select(ms)
    |> Enum.sort_by(& &1.seq)
  end

  defp insert_waiter(st, id, name, kind, deadline) do
    w = %Waiter{run_id: id, name: name, kind: kind, deadline: deadline}
    :ok = :dets.insert(st.tab, {{:waiter, id, name}, w})
    w
  end
end
