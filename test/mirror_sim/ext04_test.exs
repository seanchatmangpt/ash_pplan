defmodule AshPPlan.MirrorSim.Ext04Test do
  @moduledoc """
  Real-socket courts for ext lane 04 (durable stores, migration, lease monitor, OCEL, portable).
  Every wire answer is compared with a direct call on the same inputs through a JSON round trip;
  every refusal court asserts 422 + broken_term. DETS/WAL courts use a real temp dir deleted in
  `on_exit` and a real stop + reopen of the store.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AshPPlan.MirrorSim.{Ext04, Server}
  alias AshPPlan.Reactor.Durable.{Engine, LeaseMonitor, LedgerOCEL, Migration, Portable}
  alias AshPPlan.Reactor.Durable.Store.{Dets, Ets, Wal}
  alias AshPPlan.Reactor.Durable.Store.Wal.Writer
  alias AshPPlan.Test.DurableFx

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    DurableFx.install_adapter!()
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid)}
  end

  # ---- wire helpers ---------------------------------------------------------------------

  defp post(base, path, body \\ %{}) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> "/ext04" <> path), [], ~c"application/json",
         Jason.encode!(body)},
        [],
        body_format: :binary
      )

    {status, Jason.decode!(resp)}
  end

  # Runs `fun` in an exit-trapping throwaway process so a refused start_link cannot kill the test.
  defp trapped(fun) do
    parent = self()
    ref = make_ref()

    {pid, mref} =
      spawn_monitor(fn ->
        Process.flag(:trap_exit, true)
        send(parent, {ref, fun.()})
      end)

    receive do
      {^ref, result} ->
        Process.demonitor(mref, [:flush])
        result

      {:DOWN, ^mref, :process, ^pid, reason} ->
        flunk("trapped scenario died: #{inspect(reason)}")
    after
      30_000 -> flunk("trapped scenario timed out")
    end
  end

  defp rt(term), do: term |> Jason.encode!() |> Jason.decode!()

  defp tmp_dir do
    dir = Path.join(System.tmp_dir!(), "ext04-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end

  defp assert_refused(base, path, body, term) do
    {422, resp} = post(base, path, body)
    assert %{"refused" => true, "broken_term" => ^term} = resp
    resp
  end

  # ---- surfaces -------------------------------------------------------------------------

  test "surfaces/0 lists every assigned KD function under /ext04" do
    declared = for s <- Ext04.surfaces(), into: MapSet.new(), do: {s.module, s.fun, s.arity}
    assert Enum.all?(Ext04.surfaces(), &String.starts_with?(&1.route, "/ext04/"))

    required = [
      {Ets, :child_spec, 1},
      {Ets, :park, 5},
      {Ets, :start_link, 0},
      {Ets, :start_link, 1},
      {Dets, :child_spec, 1},
      {Dets, :park, 5},
      {Dets, :start_link, 1},
      {Wal, :close, 1},
      {Wal, :open, 1},
      {Writer, :append_ack, 2},
      {Writer, :append_async, 2},
      {Writer, :child_spec, 1},
      {Writer, :flush, 1},
      {Writer, :flush_and_stop, 1},
      {Writer, :start_link, 1},
      {Migration, :apply, 3},
      {Migration, :apply, 4},
      {Migration, :evidence, 1},
      {Migration, :plan, 2},
      {Migration, :plan, 3},
      {LeaseMonitor, :child_spec, 1},
      {LeaseMonitor, :start_link, 0},
      {LeaseMonitor, :start_link, 1},
      {LedgerOCEL, :events, 2},
      {LedgerOCEL, :events, 3},
      {Portable, :check, 1},
      {Portable, :decode, 1}
    ]

    for r <- required, do: assert(MapSet.member?(declared, r), "missing #{inspect(r)}")

    for {m, f, a} <- required do
      assert Code.ensure_loaded?(m) and function_exported?(m, f, a),
             "#{inspect(m)}.#{f}/#{a} not exported"
    end
  end

  # ---- Store.Ets ------------------------------------------------------------------------

  test "Ets start_link/0, /1 and child_spec/1 over the wire match direct calls", %{base: base} do
    {200, wire} = post(base, "/ets/scenario")

    {:ok, direct} = Ets.start_link()
    expected = rt(Ext04.waiter_scenario(Ets, direct, "e-direct"))
    GenServer.stop(direct)

    assert wire["start_link_0"] == expected
    assert wire["start_link_1"] == expected
    assert wire["child_spec"] == expected

    assert expected == %{
             "first" => "signal",
             "adopted" => "signal",
             "overwritten" => "poll",
             "waiters" => 1
           }

    assert wire["child_spec_start"] ==
             %{"module" => inspect(Ets), "fun" => "start_link", "args" => 1}

    assert Ets.child_spec(name: :x).start == {Ets, :start_link, [[name: :x]]}
  end

  test "Ets duplicate registered name is a typed 422", %{base: base} do
    resp = assert_refused(base, "/ets/scenario", %{"name_twice" => true}, "already_started")
    assert resp["reason"] =~ "mirror_sim_ext04_ets"
  end

  # ---- Store.Dets -----------------------------------------------------------------------

  test "Dets stop + reopen over the wire matches a direct restart", %{base: base} do
    dir = tmp_dir()
    {200, wire} = post(base, "/dets/restart", %{"dir" => dir})

    file = Path.join(tmp_dir(), "direct.dets")

    {busy, run, waiters} =
      trapped(fn ->
        {:ok, s1} = Dets.start_link(path: file)
        {:ok, _} = Dets.start_run(s1, DurableFx.attrs("d1"))
        {:ok, _} = Dets.park(s1, "d1", "sig", :signal, nil)
        {:ok, _} = Dets.park(s1, "d1", "sig2", :poll, nil, [])
        busy = Dets.start_link(path: file)
        :ok = GenServer.stop(s1)
        {:ok, s2} = Dets.start_link(path: file)
        out = {busy, Dets.get_run(s2, "d1"), Dets.waiters(s2, "d1")}
        GenServer.stop(s2)
        out
      end)

    assert {:error, {:path_in_use, _}} = busy

    assert wire["busy"] == "path_in_use"
    assert wire["run_survived"] == (run != nil) and wire["run_survived"] == true
    assert wire["run_version"] == run.version
    assert wire["waiters"] == waiters |> Enum.map(& &1.name) |> Enum.sort()
    assert wire["kinds"] == %{"sig" => "signal", "sig2" => "poll"}

    assert wire["child_spec_start"] ==
             %{"module" => inspect(Dets), "fun" => "start_link", "args" => 1}
  end

  test "Dets second open of a live path is a typed 422", %{base: base} do
    resp = assert_refused(base, "/dets/busy", %{"dir" => tmp_dir()}, "path_in_use")
    assert resp["reason"] =~ "busy.dets"
  end

  test "Dets rejects a dir outside tmp as bad_dir", %{base: base} do
    assert_refused(base, "/dets/restart", %{"dir" => "/etc"}, "bad_dir")
    assert_refused(base, "/dets/restart", %{}, "bad_dir")
  end

  # ---- Store.Wal ------------------------------------------------------------------------

  test "Wal close + reopen over the wire matches a direct restart", %{base: base} do
    dir = tmp_dir()
    {200, wire} = post(base, "/wal/restart", %{"dir" => dir})

    file = Path.join(dir, "direct.log")
    {:ok, w1} = Wal.open(file)
    {:ok, _} = Wal.start_run(w1, DurableFx.attrs("w1"))
    {:ok, _} = Wal.record(w1, "w1", "k1", "label1", %{"v" => 1}, %{})
    {:ok, _} = Wal.park(w1, "w1", "sig", :signal, nil, [])
    :ok = Wal.close(w1)
    {:ok, w2} = Wal.open(file)
    direct = rt(Ext04.wal_restart_summary(w2, file))
    :ok = Wal.close(w2)

    assert wire == direct

    assert direct["run_survived"] and direct["checkpoint_labels"] == ["label1"] and
             direct["waiters"] == ["sig"] and direct["k1_output"] == %{"v" => 1}
  end

  test "Wal open of a CRC-corrupt log is a typed wal_integrity 422", %{base: base} do
    dir = tmp_dir()
    resp = assert_refused(base, "/wal/open", %{"dir" => dir, "corrupt" => true}, "wal_integrity")
    assert resp["reason"] =~ "crc_mismatch"

    bad = Path.join(dir, "direct_bad.log")
    File.write!(bad, AshPPlan.MirrorSim.Ext04.corrupt_mid_stream_bytes(dir))
    assert {:error, {:wal_integrity, {:crc_mismatch, 0}}} = Wal.open(bad)

    {200, ok} = post(base, "/wal/open", %{"dir" => tmp_dir()})
    assert ok == %{"opened" => true}
  end

  # ---- Store.Wal.Writer -----------------------------------------------------------------

  test "Writer ack/async/flush/flush_and_stop/child_spec match a direct run", %{base: base} do
    {200, wire} = post(base, "/wal_writer/scenario", %{"dir" => tmp_dir()})
    direct = rt(Ext04.writer_summary(tmp_dir()))

    assert wire == direct
    assert direct["flushed"] == "abcdefg"
    assert direct["spec_file"] == "xyz"
    assert direct["stop_reason"] == "normal" and direct["spec_stop_reason"] == "normal"

    dir = tmp_dir()
    file = Path.join(dir, "raw.bin")
    {:ok, w} = Writer.start_link(file)
    :ok = Writer.append_ack(w, "abc")
    :ok = Writer.append_async(w, "defg")
    :ok = Writer.flush(w)
    assert File.read!(file) == direct["flushed"]
    ref = Process.monitor(w)
    :ok = Writer.flush_and_stop(w)
    assert_receive {:DOWN, ^ref, :process, ^w, :normal}, 5_000
  end

  test "Writer on an unopenable path is a typed 422", %{base: base} do
    capture_log(fn ->
      resp =
        assert_refused(
          base,
          "/wal_writer/open_missing",
          %{"dir" => tmp_dir()},
          "writer_open_failed"
        )

      send(self(), {:resp, resp})
    end)

    assert_received {:resp, %{"refused" => true}}
  end

  # ---- Migration ------------------------------------------------------------------------

  test "Migration.plan/2 and plan/3 match direct calls", %{base: base} do
    m = DurableFx.model()

    {:ok, p2} = Migration.plan(m, m)
    {200, w2} = post(base, "/migration/plan")
    assert w2["plan"] == rt(Ext04.plan_summary(p2))
    assert w2["plan"]["mapping"] |> map_size() == 4
    assert w2["plan"]["removed"] == [] and w2["plan"]["added"] == []

    {:ok, p3} = Migration.plan(m, m, compensate: true)
    {200, w3} = post(base, "/migration/plan", %{"compensate" => true, "renames" => %{}})
    assert w3["plan"] == rt(Ext04.plan_summary(p3))
    assert w3["plan"]["compensate"] == true
  end

  test "Migration.plan unknown rename is a typed 422", %{base: base} do
    {:error, %{reason: :unknown_rename_source}} =
      Migration.plan(DurableFx.model(), DurableFx.model(), renames: %{"nope" => :admit_order})

    assert_refused(
      base,
      "/migration/plan",
      %{"renames" => %{"nope" => "admit_order"}},
      "unknown_rename_source"
    )
  end

  test "Migration.apply/4 and apply/3 match direct calls", %{base: base} do
    {:ok, plan} = Migration.plan(DurableFx.model(), DurableFx.model())

    {store, id} = Ext04.migration_run("mig-run")
    {:ok, applied} = Migration.apply(store, id, plan, store_module: Ets)
    GenServer.stop(store)

    {200, wire4} = post(base, "/migration/apply")
    assert wire4["applied"] == rt(Ext04.apply_summary(applied))
    assert wire4["applied"]["status"] == "migrated"

    {store3, id3} = Ext04.migration_run("mig-run")
    {:ok, applied3} = Migration.apply(store3, id3, plan)
    GenServer.stop(store3)

    {200, wire3} = post(base, "/migration/apply", %{"scenario" => "default_store"})
    assert wire3["applied"] == rt(Ext04.apply_summary(applied3))
  end

  test "Migration.apply refusals are typed 422", %{base: base} do
    {:ok, plan} = Migration.plan(DurableFx.model(), DurableFx.model())
    {store, id} = Ext04.migration_run("mig-run")

    assert {:error, %{reason: :no_such_run}} =
             Migration.apply(store, "ghost", plan, store_module: Ets)

    _ = Engine.cancel(store, id, store_module: Ets)
    {:error, %{reason: direct_reason}} = Migration.apply(store, id, plan, store_module: Ets)
    GenServer.stop(store)

    assert_refused(base, "/migration/apply", %{"scenario" => "no_such_run"}, "no_such_run")

    {422, resp} = post(base, "/migration/apply", %{"scenario" => "terminal"})
    assert resp["broken_term"] == Atom.to_string(direct_reason)
    assert direct_reason in [:run_terminal, :run_not_migratable]

    assert_refused(base, "/migration/apply", %{"scenario" => "bogus"}, "bad_scenario")
  end

  test "Migration.evidence/1 matches a direct call", %{base: base} do
    {:ok, plan} = Migration.plan(DurableFx.model(), DurableFx.model())
    {store, id} = Ext04.migration_run("mig-ev")
    {:ok, _} = Migration.apply(store, id, plan, store_module: Ets)
    direct = rt(Ext04.evidence_summary(Ets.get_run(store, id)))
    GenServer.stop(store)

    {200, wire} = post(base, "/migration/evidence", %{"run_id" => "mig-ev"})
    assert wire["evidence"] == direct
    assert direct["activities"] == ["workflow_migrated"]

    {200, none} = post(base, "/migration/evidence", %{"run_id" => "mig-ev", "apply" => false})
    assert none["evidence"]["count"] == 0

    assert_refused(base, "/migration/evidence", %{"run_id" => 7}, "bad_run_id")
  end

  # ---- LeaseMonitor ---------------------------------------------------------------------

  test "LeaseMonitor start_link/0,/1 and child_spec/1 match a direct run", %{base: base} do
    {200, wire} = post(base, "/lease/scenario")

    {:ok, s} = LeaseMonitor.start_link(name: :ext04_direct_lease)
    direct = rt(Ext04.lease_summary(s))
    GenServer.stop(s)

    assert wire == direct
    assert direct["epoch"] == 1 and direct["held_epoch"] and direct["vacant_after_kill"]
    assert direct["child_spec_status"] == "vacant"

    assert LeaseMonitor.child_spec(name: :x).start == {LeaseMonitor, :start_link, [[name: :x]]}
  end

  test "LeaseMonitor duplicate name is a typed 422", %{base: base} do
    assert_refused(base, "/lease/scenario", %{"dup" => true}, "already_started")
  end

  # ---- LedgerOCEL -----------------------------------------------------------------------

  test "LedgerOCEL.events/2 and events/3 match direct calls", %{base: base} do
    store = Ext04.ocel_store()
    {:ok, e2} = LedgerOCEL.events(store, "ocel-1")
    {:ok, e3} = LedgerOCEL.events(store, "ocel-1", timestamps: :stored)
    GenServer.stop(store)

    {200, w2} = post(base, "/ocel/events")
    {200, w3} = post(base, "/ocel/events", %{"with_opts" => true})

    assert w2["events"] == rt(Ext04.events_summary(e2))
    assert w3["events"] == rt(Ext04.events_summary(e3))
    assert Enum.map(w2["events"], & &1["activity"]) == ["run_started", "task_succeeded"]
  end

  test "LedgerOCEL.events on an unknown run is a typed 422", %{base: base} do
    store = Ext04.ocel_store()
    assert {:error, %{reason: :no_such_run}} = LedgerOCEL.events(store, "ghost")
    GenServer.stop(store)

    assert_refused(base, "/ocel/events", %{"query" => "ghost"}, "no_such_run")
    assert_refused(base, "/ocel/events", %{"query" => 5}, "bad_query")
  end

  # ---- Portable -------------------------------------------------------------------------

  test "Portable.check/1 over the wire matches direct calls", %{base: base} do
    term = %{"a" => [1, 2, %{"b" => "c"}]}
    assert Portable.check(term) == :ok
    {200, resp} = post(base, "/portable/check", %{"term" => term})
    assert resp == %{"ok" => true}

    assert Portable.check(%{"runtime" => self()}) == {:error, :non_portable_runtime_term}
    assert_refused(base, "/portable/check", %{"probe" => "pid"}, "non_portable_runtime_term")
    assert_refused(base, "/portable/check", %{"probe" => "fun"}, "non_portable_runtime_term")
    assert_refused(base, "/portable/check", %{"probe" => "ref"}, "non_portable_runtime_term")
  end

  test "Portable.decode/1 over the wire matches direct calls", %{base: base} do
    term = %{"k" => [1, "two", %{"three" => 3.5}]}
    {:ok, blob} = Portable.encode(term)
    assert {:ok, ^term} = Portable.decode(blob)

    {200, resp} = post(base, "/portable/decode", %{"blob" => Base.encode64(blob)})
    assert resp == %{"ok" => true, "term" => rt(term)}

    assert Portable.decode("garbage") == {:error, :invalid_payload}

    assert_refused(
      base,
      "/portable/decode",
      %{"blob" => Base.encode64("garbage")},
      "invalid_payload"
    )

    assert_refused(base, "/portable/decode", %{"blob" => "%%%"}, "invalid_payload")
    assert_refused(base, "/portable/decode", %{"probe" => "pid"}, "non_portable_runtime_term")
  end
end
