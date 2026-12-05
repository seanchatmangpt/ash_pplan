defmodule AshPPlan.MirrorSim.Ext04 do
  @moduledoc """
  Mirror-sim ext lane 04, mounted at `/ext04/*` (paths here are relative to the mount).

  Closes KD-29 (LeaseMonitor), KD-30 (LedgerOCEL.events), KD-31 (Migration), KD-33 (Portable
  check/decode), KD-38 (Store.Dets), KD-39 (Store.Ets), KD-40 (Store.Wal) and the Store.Wal.Writer
  row. Pids, funs, structs and file handles never cross the wire: each route is a named scenario
  that builds the real collaborators server-side (in a throwaway process that traps exits, so a
  refused `start_link` cannot kill the request process) and returns a JSON-able outcome.

  File-backed scenarios (`dets`, `wal`, `wal_writer`) take `"dir"`, which must be an existing
  directory under `System.tmp_dir!/0`; the caller owns and deletes it. Migration scenarios need
  the `:durable_fx` test adapter (`AshPPlan.Test.DurableFx.install_adapter!/0`). Typed refusals
  are HTTP 422 `{"refused":true,"broken_term":...,"reason":...}`.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.Reactor.Durable.{Engine, LeaseMonitor, LedgerOCEL, Migration, Portable}
  alias AshPPlan.Reactor.Durable.Store.{Dets, Ets, Wal}
  alias AshPPlan.Reactor.Durable.Store.Wal.Writer
  alias AshPPlan.Test.DurableFx

  plug(:match)
  plug(:dispatch)

  @scenario_timeout_ms 30_000
  @poll_budget_ms 5_000

  @doc "Surfaces mirrored by this area."
  def surfaces do
    [
      {Ets, :child_spec, 1, "/ext04/ets/scenario"},
      {Ets, :park, 5, "/ext04/ets/scenario"},
      {Ets, :park, 6, "/ext04/ets/scenario"},
      {Ets, :start_link, 0, "/ext04/ets/scenario"},
      {Ets, :start_link, 1, "/ext04/ets/scenario"},
      {Dets, :child_spec, 1, "/ext04/dets/restart"},
      {Dets, :park, 5, "/ext04/dets/restart"},
      {Dets, :park, 6, "/ext04/dets/restart"},
      {Dets, :start_link, 1, "/ext04/dets/restart"},
      {Wal, :open, 1, "/ext04/wal/restart"},
      {Wal, :close, 1, "/ext04/wal/restart"},
      {Writer, :append_ack, 2, "/ext04/wal_writer/scenario"},
      {Writer, :append_async, 2, "/ext04/wal_writer/scenario"},
      {Writer, :child_spec, 1, "/ext04/wal_writer/scenario"},
      {Writer, :flush, 1, "/ext04/wal_writer/scenario"},
      {Writer, :flush_and_stop, 1, "/ext04/wal_writer/scenario"},
      {Writer, :start_link, 1, "/ext04/wal_writer/scenario"},
      {Migration, :plan, 2, "/ext04/migration/plan"},
      {Migration, :plan, 3, "/ext04/migration/plan"},
      {Migration, :apply, 3, "/ext04/migration/apply"},
      {Migration, :apply, 4, "/ext04/migration/apply"},
      {Migration, :evidence, 1, "/ext04/migration/evidence"},
      {LeaseMonitor, :child_spec, 1, "/ext04/lease/scenario"},
      {LeaseMonitor, :start_link, 0, "/ext04/lease/scenario"},
      {LeaseMonitor, :start_link, 1, "/ext04/lease/scenario"},
      {LedgerOCEL, :events, 2, "/ext04/ocel/events"},
      {LedgerOCEL, :events, 3, "/ext04/ocel/events"},
      {Portable, :check, 1, "/ext04/portable/check"},
      {Portable, :decode, 1, "/ext04/portable/decode"}
    ]
    |> Enum.map(fn {m, f, a, r} -> %{module: m, fun: f, arity: a, route: r} end)
  end

  # ---- Store.Ets ------------------------------------------------------------------------

  post "/ets/scenario" do
    p = params(conn)

    result =
      isolated(fn ->
        name = :mirror_sim_ext04_ets
        {:ok, a} = Ets.start_link()
        {:ok, b} = Ets.start_link([])
        spec = Ets.child_spec(name: name)
        {:ok, c} = start_spec(spec)

        try do
          out = %{
            "start_link_0" => waiter_scenario(Ets, a, "e-a"),
            "start_link_1" => waiter_scenario(Ets, b, "e-b"),
            "child_spec" => waiter_scenario(Ets, c, "e-c"),
            "child_spec_start" => spec_start(spec)
          }

          if p["name_twice"] do
            case Ets.start_link(name: name) do
              {:error, {:already_started, _}} -> {:error, {"already_started", inspect(name)}}
              other -> {:error, {"name_twice_unexpected", inspect(other)}}
            end
          else
            {:ok, out}
          end
        after
          Enum.each([a, b, c], &stop/1)
        end
      end)

    respond(conn, result)
  end

  # ---- Store.Dets -----------------------------------------------------------------------

  post "/dets/restart" do
    with_dir(conn, params(conn), fn dir ->
      file = Path.join(dir, "store.dets")
      spec = Dets.child_spec(path: file)
      {:ok, s1} = start_spec(spec)

      try do
        {:ok, _} = Dets.start_run(s1, DurableFx.attrs("d1"))
        {:ok, _} = Dets.park(s1, "d1", "sig", :signal, nil)
        {:ok, _} = Dets.park(s1, "d1", "sig2", :poll, nil, [])
        busy = Dets.start_link(path: file)
        :ok = GenServer.stop(s1)
        {:ok, s2} = Dets.start_link(path: file)

        try do
          run = Dets.get_run(s2, "d1")

          {:ok,
           %{
             "busy" => busy_term(busy),
             "run_survived" => run != nil,
             "run_version" => run && run.version,
             "waiters" => s2 |> Dets.waiters("d1") |> Enum.map(& &1.name) |> Enum.sort(),
             "kinds" =>
               s2
               |> Dets.waiters("d1")
               |> Enum.map(&{&1.name, enc(&1.kind)})
               |> Enum.sort()
               |> Map.new(),
             "child_spec_start" => spec_start(spec)
           }}
        after
          stop(s2)
        end
      after
        stop(s1)
      end
    end)
  end

  post "/dets/busy" do
    with_dir(conn, params(conn), fn dir ->
      file = Path.join(dir, "busy.dets")
      {:ok, s1} = Dets.start_link(path: file)

      try do
        case Dets.start_link(path: file) do
          {:error, {:path_in_use, path}} -> {:error, {"path_in_use", to_string(path)}}
          other -> {:error, {"busy_unexpected", inspect(other)}}
        end
      after
        stop(s1)
      end
    end)
  end

  # ---- Store.Wal ------------------------------------------------------------------------

  post "/wal/restart" do
    with_dir(conn, params(conn), fn dir ->
      file = Path.join(dir, "wal.log")
      {:ok, w1} = Wal.open(file)
      {:ok, _} = Wal.start_run(w1, DurableFx.attrs("w1"))
      {:ok, _} = Wal.record(w1, "w1", "k1", "label1", %{"v" => 1}, %{})
      {:ok, _} = Wal.park(w1, "w1", "sig", :signal, nil, [])
      :ok = Wal.close(w1)
      {:ok, w2} = Wal.open(file)

      try do
        {:ok, wal_restart_summary(w2, file)}
      after
        Wal.close(w2)
      end
    end)
  end

  post "/wal/open" do
    p = params(conn)

    with_dir(conn, p, fn dir ->
      file = Path.join(dir, "open.log")
      if p["corrupt"], do: File.write!(file, corrupt_mid_stream_bytes(dir))

      case Wal.open(file) do
        {:ok, w} ->
          :ok = Wal.close(w)
          {:ok, %{"opened" => true}}

        {:error, {:wal_integrity, detail}} ->
          {:error, {"wal_integrity", inspect(detail)}}

        {:error, other} ->
          {:error, {"wal_open_refused", inspect(other)}}
      end
    end)
  end

  # ---- Store.Wal.Writer -----------------------------------------------------------------

  post "/wal_writer/scenario" do
    with_dir(conn, params(conn), fn dir ->
      {:ok, writer_summary(dir)}
    end)
  end

  post "/wal_writer/open_missing" do
    with_dir(conn, params(conn), fn dir ->
      case Writer.start_link(Path.join([dir, "no_such_subdir", "x.bin"])) do
        {:error, reason} ->
          {:error, {"writer_open_failed", inspect(reason, limit: 5)}}

        {:ok, pid} ->
          stop(pid)
          {:error, {"writer_open_unexpected", "opened"}}
      end
    end)
  end

  # ---- Migration ------------------------------------------------------------------------

  post "/migration/plan" do
    p = params(conn)
    old = DurableFx.model()
    new = DurableFx.model()

    res =
      if Map.has_key?(p, "renames") or Map.has_key?(p, "compensate") do
        Migration.plan(old, new,
          renames: resolve_renames(p["renames"], old, new),
          compensate: p["compensate"] == true
        )
      else
        Migration.plan(old, new)
      end

    case res do
      {:ok, plan} ->
        Json.send_json(conn, 200, %{"plan" => plan_summary(plan)})

      {:error, %{reason: reason} = detail} ->
        Json.refuse(conn, reason, inspect(detail, limit: 20))
    end
  end

  post "/migration/apply" do
    p = params(conn)

    result =
      isolated(fn ->
        {store, id} = migration_run("mig-run")
        {:ok, plan} = Migration.plan(DurableFx.model(), DurableFx.model())

        try do
          res =
            case p["scenario"] || "ok" do
              "no_such_run" ->
                Migration.apply(store, "ghost", plan, store_module: Ets)

              "terminal" ->
                _ = Engine.cancel(store, id, store_module: Ets)
                Migration.apply(store, id, plan, store_module: Ets)

              "default_store" ->
                Migration.apply(store, id, plan)

              "ok" ->
                Migration.apply(store, id, plan, store_module: Ets)

              other ->
                {:error, %{reason: :bad_scenario, value: other}}
            end

          case res do
            {:ok, applied} ->
              {:ok, %{"applied" => apply_summary(applied)}}

            {:error, %{reason: reason} = detail} ->
              {:error, {reason, inspect(detail, limit: 20)}}
          end
        after
          stop(store)
        end
      end)

    respond(conn, result)
  end

  post "/migration/evidence" do
    p = params(conn)
    run_id = Map.get(p, "run_id", "mig-run")

    if is_binary(run_id) and run_id != "" do
      result =
        isolated(fn ->
          {store, id} = migration_run(run_id)
          {:ok, plan} = Migration.plan(DurableFx.model(), DurableFx.model())

          try do
            if p["apply"] != false do
              {:ok, _} = Migration.apply(store, id, plan, store_module: Ets)
            end

            {:ok, %{"evidence" => evidence_summary(Ets.get_run(store, id))}}
          after
            stop(store)
          end
        end)

      respond(conn, result)
    else
      Json.refuse(conn, "bad_run_id", inspect(run_id))
    end
  end

  # ---- LeaseMonitor ---------------------------------------------------------------------

  post "/lease/scenario" do
    p = params(conn)

    result =
      isolated(fn ->
        name = :mirror_sim_ext04_lease_a

        {:ok, s} = LeaseMonitor.start_link(name: name)

        try do
          if p["dup"] do
            case LeaseMonitor.start_link(name: name) do
              {:error, {:already_started, _}} -> {:error, {"already_started", inspect(name)}}
              other -> {:error, {"dup_unexpected", inspect(other)}}
            end
          else
            {:ok, lease_summary(s)}
          end
        after
          stop(s)
        end
      end)

    respond(conn, result)
  end

  # ---- LedgerOCEL -----------------------------------------------------------------------

  post "/ocel/events" do
    p = params(conn)
    query = Map.get(p, "query", "ocel-1")

    if is_binary(query) do
      result =
        isolated(fn ->
          store = ocel_store()

          try do
            res =
              if p["with_opts"],
                do: LedgerOCEL.events(store, query, timestamps: :stored),
                else: LedgerOCEL.events(store, query)

            case res do
              {:ok, events} -> {:ok, %{"events" => events_summary(events)}}
              {:error, %{reason: reason} = d} -> {:error, {reason, inspect(d)}}
            end
          after
            stop(store)
          end
        end)

      respond(conn, result)
    else
      Json.refuse(conn, "bad_query", inspect(query))
    end
  end

  # ---- Portable -------------------------------------------------------------------------

  post "/portable/check" do
    p = params(conn)

    term =
      case p["probe"] do
        "pid" -> %{"runtime" => self()}
        "fun" -> %{"runtime" => fn -> :ok end}
        "ref" -> [make_ref()]
        _ -> p["term"]
      end

    case Portable.check(term) do
      :ok -> Json.send_json(conn, 200, %{"ok" => true})
      {:error, reason} -> Json.refuse(conn, reason, "term is not portable")
    end
  end

  post "/portable/decode" do
    p = params(conn)

    blob =
      case p["probe"] do
        "pid" -> :erlang.term_to_binary(%{"runtime" => self()})
        _ -> decode_b64(p["blob"])
      end

    case Portable.decode(blob) do
      {:ok, term} -> Json.send_json(conn, 200, %{"ok" => true, "term" => term})
      {:error, reason} -> Json.refuse(conn, reason, "blob refused")
    end
  end

  match _ do
    Json.refuse(conn, "unknown_route", conn.request_path, 404)
  end

  # ---- scenarios (public so a court can compare against direct calls) -------------------

  @doc "Waiter insert / adopt / overwrite on `store` through `mod.park/5` and `mod.park/6`."
  @spec waiter_scenario(module(), term(), String.t()) :: map()
  def waiter_scenario(mod, store, id) do
    {:ok, _} = mod.start_run(store, DurableFx.attrs(id))
    {:ok, w1} = mod.park(store, id, "sig", :signal, nil)
    {:ok, w2} = mod.park(store, id, "sig", :poll, nil)
    {:ok, w3} = mod.park(store, id, "sig", :poll, nil, overwrite: true)

    %{
      "first" => enc(w1.kind),
      "adopted" => enc(w2.kind),
      "overwritten" => enc(w3.kind),
      "waiters" => length(mod.waiters(store, id))
    }
  end

  @doc "Summary of a reopened Wal store (`wal` is the open store, `file` its path)."
  @spec wal_restart_summary(Wal.t(), String.t()) :: map()
  def wal_restart_summary(wal, file) do
    run = Wal.get_run(wal, "w1")
    cps = Wal.checkpoints(wal, "w1")

    %{
      "run_survived" => run != nil,
      "run_version" => run && run.version,
      "checkpoint_labels" => cps |> Map.values() |> Enum.map(& &1.label) |> Enum.sort(),
      "k1_output" => enc(cps["k1"] && cps["k1"].output),
      "waiters" => wal |> Wal.waiters("w1") |> Enum.map(& &1.name) |> Enum.sort(),
      "file_nonempty" => File.stat!(file).size > 0
    }
  end

  @doc "Writer append/flush/stop outcome rooted at `dir`."
  @spec writer_summary(String.t()) :: map()
  def writer_summary(dir) do
    file = Path.join(dir, "writer.bin")
    {:ok, w} = Writer.start_link(file)
    :ok = Writer.append_ack(w, "abc")
    :ok = Writer.append_async(w, "defg")
    :ok = Writer.flush(w)
    mid = File.read!(file)
    down = stop_and_await(w)

    file2 = Path.join(dir, "writer_spec.bin")
    spec = Writer.child_spec(file2)
    {:ok, w2} = start_spec(spec)
    :ok = Writer.append_ack(w2, "xyz")
    down2 = stop_and_await(w2)

    %{
      "flushed" => mid,
      "stop_reason" => enc(down),
      "spec_file" => File.read!(file2),
      "spec_stop_reason" => enc(down2),
      "spec_start" => spec_start(spec)
    }
  end

  defp stop_and_await(pid) do
    ref = Process.monitor(pid)
    :ok = Writer.flush_and_stop(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, reason} -> reason
    after
      @scenario_timeout_ms -> :stop_timeout
    end
  end

  @doc "LeaseMonitor claim/status/kill/release outcome on the already-started server `s`."
  @spec lease_summary(pid() | atom()) :: map()
  def lease_summary(s) do
    holder = spawn(fn -> receive(do: (:stop -> :ok)) end)
    {:ok, epoch} = LeaseMonitor.claim(s, "ext04-run", holder)
    held = LeaseMonitor.status(s, "ext04-run")
    Process.exit(holder, :kill)
    vacant = poll_until(fn -> LeaseMonitor.status(s, "ext04-run") == :vacant end)

    {:ok, c} = start_spec(LeaseMonitor.child_spec(name: :mirror_sim_ext04_lease_b))
    spec_status = LeaseMonitor.status(c, "ext04-run")
    stop(c)

    zero =
      case LeaseMonitor.start_link() do
        {:ok, pid} ->
          stop(pid)
          "started"

        {:error, {:already_started, _}} ->
          "already_started"
      end

    %{
      "epoch" => epoch,
      "held_epoch" => match?({:held, ^holder, ^epoch}, held),
      "vacant_after_kill" => vacant,
      "child_spec_status" => enc(spec_status),
      "start_link_0" => zero
    }
  end

  @doc "Run + one checkpoint in a fresh Ets store; returns the store pid."
  @spec ocel_store() :: pid()
  def ocel_store do
    {:ok, store} = Ets.start_link()
    {:ok, _} = Ets.start_run(store, DurableFx.attrs("ocel-1"))
    {:ok, _} = Ets.record(store, "ocel-1", "k1", "label1", %{"v" => 1}, %{})
    store
  end

  @doc "Timestamp-free summary of `LedgerOCEL` events."
  @spec events_summary([struct()]) :: [map()]
  def events_summary(events) do
    Enum.map(events, fn e ->
      %{"id" => e.id, "activity" => e.activity, "attributes" => enc(e.attributes)}
    end)
  end

  @doc "Fresh Ets store holding a pending run `id` of the durable-fx model."
  @spec migration_run(String.t()) :: {pid(), String.t()}
  def migration_run(id) do
    {:ok, store} = Ets.start_link()
    {:ok, _} = Engine.start(store, DurableFx.attrs(id), store_module: Ets)
    {store, id}
  end

  @doc "JSON-able projection of a `Migration.Plan`."
  @spec plan_summary(struct()) :: map()
  def plan_summary(plan) do
    %{
      "schema" => plan.schema,
      "old_subject" => enc(plan.old_subject),
      "new_subject" => enc(plan.new_subject),
      "mapping" => enc(plan.mapping),
      "renames" => enc(plan.renames),
      "removed" => enc(plan.removed),
      "added" => enc(plan.added),
      "capability_changed" => enc(plan.capability_changed),
      "dependencies_changed" => enc(plan.dependencies_changed),
      "compensate" => plan.compensate,
      "step_count" => length(plan.steps),
      "old_keys" => enc(Enum.map(plan.steps, & &1.old_key))
    }
  end

  @doc "JSON-able projection of a `Migration.apply` success (ledger entry without its clock)."
  @spec apply_summary(map()) :: map()
  def apply_summary(%{status: status, record: record, entry: entry}) do
    %{
      "status" => enc(status),
      "version" => record.version,
      "entry" =>
        enc(
          entry &&
            Map.take(entry, [
              :schema,
              :from,
              :to,
              :renames,
              :removed,
              :added,
              :rekeyed,
              :compensated
            ])
        )
    }
  end

  @doc "JSON-able projection of `Migration.evidence/1` for `record`."
  @spec evidence_summary(struct()) :: map()
  def evidence_summary(record) do
    events = Migration.evidence(record)

    %{"count" => length(events), "ids" => Enum.map(events, & &1.id)}
    |> Map.put(
      "activities",
      Enum.map(events, & &1.activity)
    )
  end

  # ---- helpers --------------------------------------------------------------------------

  defp resolve_renames(nil, _old, _new), do: %{}

  defp resolve_renames(renames, old, new) when is_map(renames) do
    Map.new(renames, fn {from, to} ->
      {task_atom(from, old.tasks), task_atom(to, new.tasks)}
    end)
  end

  defp resolve_renames(_other, _old, _new), do: %{}

  # Matches a wire string against real task ids; an unknown name stays a string so the plan's
  # own check refuses it (no atom minting from wire input).
  defp task_atom(name, tasks) do
    case Enum.find(tasks, &(Atom.to_string(&1.id) == to_string(name))) do
      nil -> name
      task -> task.id
    end
  end

  defp decode_b64(b64) when is_binary(b64) do
    case Base.decode64(b64) do
      {:ok, bin} -> bin
      :error -> :not_base64
    end
  end

  defp decode_b64(_), do: :not_base64

  defp start_spec(%{start: {m, f, a}}), do: apply(m, f, a)

  defp spec_start(%{start: {m, f, a}}),
    do: %{"module" => inspect(m), "fun" => to_string(f), "args" => length(a)}

  defp busy_term({:error, {:path_in_use, _}}), do: "path_in_use"
  defp busy_term(other), do: inspect(other)

  defp stop(pid) when is_pid(pid) do
    if Process.alive?(pid), do: GenServer.stop(pid)
    true
  catch
    :exit, _ -> true
  end

  defp stop(_), do: true

  defp poll_until(fun) do
    deadline = System.monotonic_time(:millisecond) + @poll_budget_ms
    do_poll(fun, deadline)
  end

  defp do_poll(fun, deadline) do
    cond do
      fun.() -> true
      System.monotonic_time(:millisecond) > deadline -> false
      true -> do_poll(fun, deadline)
    end
  end

  # Runs `fun` in a throwaway exit-trapping process and waits (bounded) for its result.
  defp isolated(fun) do
    parent = self()
    ref = make_ref()

    {pid, mref} =
      spawn_monitor(fn ->
        Process.flag(:trap_exit, true)
        send(parent, {ref, run_catching(fun)})
      end)

    receive do
      {^ref, result} ->
        Process.demonitor(mref, [:flush])
        result

      {:DOWN, ^mref, :process, ^pid, reason} ->
        {:error, {"scenario_down", inspect(reason, limit: 10)}}
    after
      @scenario_timeout_ms ->
        Process.exit(pid, :kill)
        {:error, {"scenario_timeout", "no result"}}
    end
  end

  defp run_catching(fun) do
    fun.()
  rescue
    e -> {:error, {"exception", Exception.message(e)}}
  catch
    kind, reason -> {:error, {"scenario_#{kind}", inspect(reason, limit: 10)}}
  end

  defp with_dir(conn, p, fun) do
    dir = p["dir"]
    tmp = Path.expand(System.tmp_dir!())

    if is_binary(dir) and String.starts_with?(Path.expand(dir), tmp <> "/") and File.dir?(dir) do
      respond(conn, isolated(fn -> fun.(dir) end))
    else
      Json.refuse(conn, "bad_dir", inspect(dir))
    end
  end

  defp respond(conn, {:ok, map}), do: Json.send_json(conn, 200, map)
  defp respond(conn, {:error, {term, reason}}), do: Json.refuse(conn, term, reason)
  defp respond(conn, {:error, reason}), do: Json.refuse(conn, "scenario_failed", reason)

  defp params(conn) do
    case conn.body_params do
      %{__struct__: _} -> %{}
      %{} = m -> m
      _ -> %{}
    end
  end

  @doc false
  def enc(nil), do: nil
  def enc(v) when is_boolean(v) or is_number(v), do: v
  def enc(v) when is_atom(v), do: Atom.to_string(v)

  def enc(v) when is_binary(v),
    do: if(String.valid?(v), do: v, else: Base.encode16(v, case: :lower))

  def enc(%DateTime{} = v), do: DateTime.to_iso8601(v)
  def enc(%_{} = v), do: inspect(v, limit: 50)
  def enc(v) when is_list(v), do: Enum.map(v, &enc/1)
  def enc(v) when is_tuple(v), do: v |> Tuple.to_list() |> Enum.map(&enc/1)
  def enc(v) when is_map(v), do: Map.new(v, fn {k, x} -> {key(k), enc(x)} end)
  def enc(v), do: inspect(v, limit: 50)

  defp key(k) when is_binary(k), do: k
  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k), do: inspect(k)

  @doc """
  Bytes of a WAL whose first frame is CRC-corrupt and is followed by an intact frame (mid-stream
  corruption: `Wal.open/1` must refuse it; a lone corrupt final frame is a torn tail and is
  truncated instead). The intact frame comes from a real `Wal.start_run/2` on a scratch log.
  """
  def corrupt_mid_stream_bytes(dir) do
    good = Path.join(dir, "good-frame-#{System.unique_integer([:positive])}.log")
    {:ok, w} = Wal.open(good)
    {:ok, _} = Wal.start_run(w, %{id: "ext04-good"})
    :ok = Wal.close(w)
    <<3::32, 0::32, "abc">> <> File.read!(good)
  end
end
