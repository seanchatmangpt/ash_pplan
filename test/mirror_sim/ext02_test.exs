defmodule AshPPlan.MirrorSim.Ext02Test do
  @moduledoc """
  Real-socket parity and refusal courts for the ext02 area: `Durable.Testing`, `Durable.Clock`
  and `Durable.RingBuffer`. Every court drives the real modules over a Bandit listener (port 0)
  via `:httpc` and compares with a direct call on the same inputs. The test clock is
  process-global, so the module is `async: false` and resets it in `on_exit`.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.MirrorSim.{Ext02, Server}
  alias AshPPlan.MirrorSim.Ext02.Host
  alias AshPPlan.Reactor.Durable.{Clock, Engine, RingBuffer, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  @sm [store_module: Ets]
  @start "2026-01-01T00:00:00Z"

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid)}
  end

  setup do
    DurableFx.install_adapter!()
    Clock.reset()
    Host.reset()

    on_exit(fn ->
      Clock.reset()
      if Process.whereis(Host), do: GenServer.stop(Host)
    end)

    n = System.unique_integer([:positive])
    {:ok, store} = Ets.start_link(name: :"ext02_direct_store_#{n}")
    {:ok, fx} = Effects.start_link(name: :"ext02_direct_fx_#{n}")
    %{store: store, fx: fx}
  end

  # ---- http helpers ---------------------------------------------------------------------

  defp get(base, path), do: req(:get, base, path, nil)
  defp post(base, path, map \\ %{}), do: req(:post, base, path, Jason.encode!(map))

  defp req(:get, base, path, _) do
    {:ok, {{_, status, _}, _h, body}} =
      :httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary)

    {status, Jason.decode!(body)}
  end

  defp req(:post, base, path, json) do
    {:ok, {{_, status, _}, _h, body}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> path), [], ~c"application/json", json},
        [],
        body_format: :binary
      )

    {status, Jason.decode!(body)}
  end

  defp assert_refused({status, body}, term) do
    assert status == 422
    assert %{"refused" => true, "broken_term" => ^term} = body
  end

  defp rt(term), do: term |> Jason.encode!() |> Jason.decode!()

  defp direct_start(store, fx, id) do
    {:ok, _} = Engine.start(store, DurableFx.attrs(id, effects: fx), @sm)
  end

  defp safe_atom(label) when is_binary(label) do
    String.to_existing_atom(label)
  rescue
    ArgumentError -> nil
  end

  defp safe_atom(_), do: nil

  defp items(list) do
    Enum.map(list, fn {id, outcome} -> %{"run_id" => id, "tag" => Ext02.tag(outcome)} end)
  end

  defp wire_items(%{"outcomes" => outs}) do
    Enum.map(outs, &Map.take(&1, ["run_id", "tag"]))
  end

  # ---- surfaces -------------------------------------------------------------------------

  test "surfaces/0 declares 25 distinct Mod.fun/arity cells under /ext02" do
    s = Ext02.surfaces()
    assert length(s) == 25
    assert length(Enum.uniq_by(s, &{&1.module, &1.fun, &1.arity})) == 25
    assert Enum.all?(s, &String.starts_with?(&1.route, "/ext02/"))
  end

  # ---- Testing --------------------------------------------------------------------------

  test "Testing drain/tape/status/waiting_on/signal/recorded parity over the wire",
       %{base: base, store: store, fx: fx} do
    id = "ext02-par"
    direct_start(store, fx, id)
    assert {200, %{"id" => ^id}} = post(base, "/ext02/testing/start", %{"id" => id})

    # drain/1
    {200, wire_drain} = post(base, "/ext02/testing/drain")
    assert wire_items(wire_drain) == rt(items(Testing.drain(store)))

    {200, %{"tape" => wire_tape}} = get(base, "/ext02/testing/tape?run_id=#{id}")
    assert wire_tape == Testing.tape(store, id)
    assert wire_tape != []

    {200, %{"status" => wire_status}} = get(base, "/ext02/testing/status?run_id=#{id}")
    assert wire_status == Ext02.enc(Testing.status(store, id))

    {200, %{"waiting_on" => wire_wait}} = get(base, "/ext02/testing/waiting_on?run_id=#{id}")
    assert wire_wait == Testing.waiting_on(store, id)
    assert wire_wait != []

    {200, %{"waiting_on" => wire_wait2}} =
      get(base, "/ext02/testing/waiting_on?run_id=#{id}&explicit_opts=true")

    assert wire_wait2 == Testing.waiting_on(store, id, @sm)

    {200, %{"output" => wire_out}} =
      get(base, "/ext02/testing/recorded?run_id=#{id}&name=admit_order")

    assert wire_out == Ext02.enc(Testing.recorded(store, id, :admit_order))

    # parity for every tape label that names an existing atom (the real recorded value, if any)
    for label <- wire_tape, atom = safe_atom(label), atom != nil do
      {200, %{"output" => w}} =
        get(base, "/ext02/testing/recorded?run_id=#{id}&name=#{URI.encode_www_form(label)}")

      assert w == Ext02.enc(Testing.recorded(store, id, atom))
    end

    # signal/3 on both sides, then drain/2 with max_rounds
    assert {:ok, _} = Testing.signal(store, id, DurableFx.signal_name())
    assert {200, %{"delivered" => true}} = post(base, "/ext02/testing/signal", %{"run_id" => id})

    {200, wire_drain2} = post(base, "/ext02/testing/drain", %{"max_rounds" => 10})
    assert wire_items(wire_drain2) == rt(items(Testing.drain(store, max_rounds: 10)))

    {200, %{"tape" => wire_tape2}} = get(base, "/ext02/testing/tape?run_id=#{id}")
    assert wire_tape2 == Testing.tape(store, id)
    assert length(wire_tape2) > length(wire_tape)

    {200, %{"status" => wire_status2}} = get(base, "/ext02/testing/status?run_id=#{id}")
    assert wire_status2 == Ext02.enc(Testing.status(store, id))
    assert wire_status2 != wire_status
  end

  test "Testing signal/4 with an explicit payload matches a direct call",
       %{base: base, store: store, fx: fx} do
    id = "ext02-sig4"
    direct_start(store, fx, id)
    {200, _} = post(base, "/ext02/testing/start", %{"id" => id})
    Testing.drain(store)
    {200, _} = post(base, "/ext02/testing/drain")

    assert {:ok, _} = Testing.signal(store, id, DurableFx.signal_name(), "go")

    assert {200, %{"delivered" => true}} =
             post(base, "/ext02/testing/signal", %{
               "run_id" => id,
               "name" => DurableFx.signal_name(),
               "payload" => "go"
             })

    Testing.drain(store)
    post(base, "/ext02/testing/drain")

    {200, %{"tape" => wire_tape}} = get(base, "/ext02/testing/tape?run_id=#{id}")
    assert wire_tape == Testing.tape(store, id)
  end

  test "Testing drain advance: :next_deadline matches a direct call",
       %{base: base, store: store, fx: fx} do
    id = "ext02-adv"
    direct_start(store, fx, id)
    {200, _} = post(base, "/ext02/testing/start", %{"id" => id})

    {:ok, start, _} = DateTime.from_iso8601(@start)
    _ = Clock.use_test_clock(start)

    {200, wire} = post(base, "/ext02/testing/drain", %{"advance" => "next_deadline"})
    direct = Testing.drain(store, advance: :next_deadline)
    assert wire_items(wire) == rt(items(direct))
    assert length(wire["outcomes"]) > 0
    # the Await has no deadline, so the clock is never advanced by the drain
    assert Clock.now() == start
  end

  test "Testing age_deadline: no deadline waiter is a typed refusal matching a direct raise",
       %{base: base, store: store, fx: fx} do
    id = "ext02-age"
    direct_start(store, fx, id)
    {200, _} = post(base, "/ext02/testing/start", %{"id" => id})
    Testing.drain(store)
    {200, _} = post(base, "/ext02/testing/drain")

    [waiter | _] = Testing.waiting_on(store, id)
    assert_raise ArgumentError, fn -> Testing.age_deadline(store, id, waiter, 1000) end
    assert_raise ArgumentError, fn -> Testing.age_deadline(store, id, waiter, 1000, @sm) end

    body = %{"run_id" => id, "name" => waiter, "ms" => 1000}
    assert_refused(post(base, "/ext02/testing/age_deadline", body), "no_deadline_waiter")

    assert_refused(
      post(base, "/ext02/testing/age_deadline", Map.put(body, "explicit_opts", true)),
      "no_deadline_waiter"
    )
  end

  test "Testing refusals are typed 422, never 500", %{base: base} do
    assert_refused(get(base, "/ext02/testing/tape"), "bad_run_id")
    assert_refused(get(base, "/ext02/testing/status"), "bad_run_id")
    assert_refused(get(base, "/ext02/testing/recorded?run_id=x"), "bad_name")

    assert_refused(
      get(base, "/ext02/testing/recorded?run_id=x&name=ext02_no_such_atom_zz9"),
      "exception"
    )

    assert_refused(post(base, "/ext02/testing/start", %{"id" => ""}), "bad_id")
    assert_refused(post(base, "/ext02/testing/drain", %{"max_rounds" => -1}), "bad_max_rounds")
    assert_refused(post(base, "/ext02/testing/drain", %{"advance" => "sideways"}), "bad_advance")
    assert_refused(post(base, "/ext02/testing/signal", %{}), "bad_run_id")
    assert_refused(post(base, "/ext02/testing/age_deadline", %{"run_id" => "x"}), "bad_age_args")
    assert_refused(get(base, "/ext02/testing/waiting_on"), "bad_run_id")
  end

  # ---- Clock ----------------------------------------------------------------------------

  test "Clock use_test_clock/1, now/0, add/2 and reset/0 parity", %{base: base} do
    {:ok, start, _} = DateTime.from_iso8601(@start)

    assert {200, %{"installed" => true, "now" => wire_now}} =
             post(base, "/ext02/clock/use_test_clock", %{"start" => @start})

    _ = Clock.use_test_clock(start)
    assert wire_now == DateTime.to_iso8601(Clock.now())
    assert {200, %{"now" => ^wire_now}} = get(base, "/ext02/clock/now")

    assert {200, %{"result" => wire_add}} =
             post(base, "/ext02/clock/add", %{"t" => @start, "ms" => 90_061_000})

    assert wire_add == DateTime.to_iso8601(Clock.add(start, 90_061_000))
    {:ok, added, _} = DateTime.from_iso8601(wire_add)
    assert DateTime.compare(added, ~U[2026-01-02 01:01:01Z]) == :eq

    assert {200, %{"reset" => true}} = post(base, "/ext02/clock/reset")
    {200, %{"now" => after_reset}} = get(base, "/ext02/clock/now")
    {:ok, after_dt, _} = DateTime.from_iso8601(after_reset)
    assert abs(DateTime.diff(DateTime.utc_now(), after_dt)) < 60
    assert Clock.reset() == :ok
    assert abs(DateTime.diff(DateTime.utc_now(), Clock.now())) < 60
    refute after_reset == @start
  end

  test "Clock use_test_clock/0 installs a controllable clock near now", %{base: base} do
    assert {200, %{"installed" => true, "now" => wire_now}} =
             post(base, "/ext02/clock/use_test_clock")

    {:ok, wire_dt, _} = DateTime.from_iso8601(wire_now)
    assert abs(DateTime.diff(DateTime.utc_now(), wire_dt)) < 60

    # the wire-installed clock is the live one: a direct advance moves what the wire reads
    advanced = Clock.advance(5_000)
    assert DateTime.diff(advanced, wire_dt, :millisecond) == 5_000
    assert {200, %{"now" => now2}} = get(base, "/ext02/clock/now")
    assert now2 == DateTime.to_iso8601(advanced)

    direct = Clock.use_test_clock()
    assert is_pid(direct)
    assert abs(DateTime.diff(DateTime.utc_now(), Clock.now())) < 60
  end

  test "Clock refusals are typed 422", %{base: base} do
    assert_refused(
      post(base, "/ext02/clock/use_test_clock", %{"start" => "not-a-date"}),
      "bad_start"
    )

    assert_refused(post(base, "/ext02/clock/use_test_clock", %{"start" => 5}), "bad_start")
    assert_refused(post(base, "/ext02/clock/add", %{"t" => @start, "ms" => -1}), "bad_add_args")
    assert_refused(post(base, "/ext02/clock/add", %{"t" => "x", "ms" => 1}), "bad_add_args")
    assert_refused(post(base, "/ext02/clock/add", %{}), "bad_add_args")
  end

  # ---- RingBuffer -----------------------------------------------------------------------

  test "RingBuffer init/capacity/head_seq/push/read_batch parity", %{base: base} do
    assert {200, %{"init" => true}} = post(base, "/ext02/ring/init")
    assert RingBuffer.init() == :ok

    assert {200, %{"capacity" => cap}} = get(base, "/ext02/ring/capacity")
    assert cap == RingBuffer.capacity()

    {200, %{"head_seq" => h0}} = get(base, "/ext02/ring/head_seq")
    assert h0 == RingBuffer.head_seq()

    # push/3 on the wire, push/4 on the wire, then push/3 and push/4 directly
    assert {200, %{"seq" => s1}} =
             post(base, "/ext02/ring/push", %{
               "run_id" => "ext02-ring",
               "step_name" => "a",
               "output" => %{"k" => 1}
             })

    assert s1 == h0 + 1

    assert {200, %{"seq" => s2}} =
             post(base, "/ext02/ring/push", %{
               "run_id" => "ext02-ring",
               "step_name" => "b",
               "output" => [1, 2],
               "meta" => %{"m" => "x"}
             })

    assert s2 == s1 + 1
    assert {:ok, s3} = RingBuffer.push("ext02-ring", "c", "out")
    assert s3 == s2 + 1
    assert {:ok, s4} = RingBuffer.push("ext02-ring", "d", 4, %{"m" => "y"})
    assert s4 == s3 + 1

    {200, %{"head_seq" => h1}} = get(base, "/ext02/ring/head_seq")
    assert h1 == s4 and h1 == RingBuffer.head_seq()

    # read_batch/2
    {200, %{"entries" => wire2}} = get(base, "/ext02/ring/read_batch?from_seq=#{s1}&limit=4")
    assert wire2 == rt(Enum.map(RingBuffer.read_batch(s1, 4), &Ext02.entry/1))
    assert length(wire2) == 4
    assert Enum.map(wire2, &hd/1) == [s1, s2, s3, s4]

    # read_batch/1 (default limit)
    {200, %{"entries" => wire1}} = get(base, "/ext02/ring/read_batch?from_seq=#{s1}")
    assert wire1 == rt(Enum.map(RingBuffer.read_batch(s1), &Ext02.entry/1))
    assert Enum.take(wire1, 4) == wire2

    # beyond the head: empty on both sides
    {200, %{"entries" => none}} = get(base, "/ext02/ring/read_batch?from_seq=#{s4 + 1000}")
    assert none == [] and RingBuffer.read_batch(s4 + 1000) == []
  end

  test "RingBuffer evict_now/0 and prune/1 parity", %{base: base} do
    {:ok, a} = RingBuffer.push("ext02-prune", "a", 1)
    {:ok, b} = RingBuffer.push("ext02-prune", "b", 2)
    {:ok, c} = RingBuffer.push("ext02-prune", "c", 3)
    assert [a, b, c] == Enum.map(RingBuffer.read_batch(a, 3), &elem(&1, 0))

    assert {200, %{"evicted" => true}} = post(base, "/ext02/ring/evict_now")
    assert RingBuffer.evict_now() == :ok
    # eviction never touches the live window
    assert length(RingBuffer.read_batch(a, 3)) == 3

    assert {200, %{"pruned" => true}} = post(base, "/ext02/ring/prune", %{"ack_seq" => b})
    {200, %{"entries" => wire}} = get(base, "/ext02/ring/read_batch?from_seq=#{a}&limit=3")
    assert wire == rt(Enum.map(RingBuffer.read_batch(a, 3), &Ext02.entry/1))
    assert Enum.map(wire, &hd/1) == [c]

    assert RingBuffer.prune(c) == :ok
    {200, %{"entries" => wire_after}} = get(base, "/ext02/ring/read_batch?from_seq=#{a}&limit=3")
    assert wire_after == [] and RingBuffer.read_batch(a, 3) == []
  end

  test "RingBuffer refusals are typed 422, never 500", %{base: base} do
    assert_refused(post(base, "/ext02/ring/push", %{"step_name" => "a"}), "bad_run_id")
    assert_refused(post(base, "/ext02/ring/push", %{"run_id" => ""}), "bad_run_id")

    assert_refused(
      post(base, "/ext02/ring/push", %{"run_id" => "r", "meta" => [1]}),
      "bad_meta"
    )

    assert_refused(get(base, "/ext02/ring/read_batch?limit=0"), "bad_read_args")
    assert_refused(get(base, "/ext02/ring/read_batch?limit=abc"), "bad_read_args")
    assert_refused(get(base, "/ext02/ring/read_batch?from_seq=-3"), "bad_read_args")
    assert_refused(post(base, "/ext02/ring/prune", %{"ack_seq" => -1}), "bad_ack_seq")
    assert_refused(post(base, "/ext02/ring/prune", %{}), "bad_ack_seq")
  end

  test "unknown ext02 route is a typed 404", %{base: base} do
    {404, body} = get(base, "/ext02/nope")
    assert %{"refused" => true, "broken_term" => "unknown_route"} = body
  end
end
