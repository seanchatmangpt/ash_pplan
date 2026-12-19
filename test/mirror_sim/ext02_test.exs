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

defmodule AshPPlan.MirrorSim.Ext03Test do
  @moduledoc """
  Wire courts for the Ext03 mirror-sim area: a real Bandit listener (`Server.start_link(port: 0)`),
  real `:httpc` requests, real `PolicyDriver`, `Engine`, `Store.Ets`, `HealthGate`, the saga
  compensations and the durable adapter. Parity: every wire outcome is compared with the same call
  made directly (JSON round trip) on the same inputs, against a private store where the wire
  mutates state. Refusal courts assert HTTP 422 plus `broken_term`, never 500. No sleeps, no mocks.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.FOND
  alias AshPPlan.MirrorSim.Durable.Host
  alias AshPPlan.MirrorSim.Ext03.Gate
  alias AshPPlan.Reactor.Adapters.Durable, as: DurableAdapter
  alias AshPPlan.Reactor.Durable.{Clock, Engine, HealthGate, PolicyDriver}
  alias AshPPlan.Reactor.Durable.Compensations.{Dispatch, Poll}
  alias AshPPlan.Reactor.Durable.Steps.Dispatch, as: StepsDispatch
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.DurableFx
  alias AshPPlan.Workflow.Model

  @sm [store_module: Ets]
  @now ~U[2026-01-01 00:00:00Z]
  @trans %{"pending" => %{"attempt" => ["done", "pending"]}}
  @body %{"transitions" => @trans, "goals" => ["done"], "initial" => "pending"}

  setup do
    {:ok, _} = Application.ensure_all_started(:inets)
    Clock.use_test_clock(@now)
    on_exit(&Clock.reset/0)
    DurableFx.install_adapter!()
    :ok = Host.reset()
    on_exit(fn -> if Process.whereis(Host), do: GenServer.stop(Host) end)

    pid = start_supervised!({AshPPlan.MirrorSim.Server, port: 0})
    {:ok, base: AshPPlan.MirrorSim.Server.base_url(pid) <> "/ext03"}
  end

  # ---- wire helpers ---------------------------------------------------------------------

  defp post(base, path, body), do: request(:post, base <> path, Jason.encode!(body))
  defp get(base, path), do: request(:get, base <> path, nil)

  defp request(:get, url, _) do
    {:ok, {{_, status, _}, _, resp}} =
      :httpc.request(:get, {String.to_charlist(url), []}, [], body_format: :binary)

    {status, Jason.decode!(resp)}
  end

  defp request(:post, url, body) do
    {:ok, {{_, status, _}, _, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(url), [], ~c"application/json", body},
        [],
        body_format: :binary
      )

    {status, Jason.decode!(resp)}
  end

  defp rt(term), do: term |> Jason.encode!() |> Jason.decode!()

  defp refused!({status, body}, term) do
    assert status == 422
    assert body["refused"] == true
    assert body["broken_term"] == term
    body
  end

  defp domain! do
    {:ok, d} = FOND.new(@trans, ["done"])
    d
  end

  defp private_store do
    {:ok, store} = Ets.start_link(name: :"ext03_priv_#{System.unique_integer([:positive])}")
    store
  end

  defp start_direct(store, id),
    do: Engine.start(store, DurableFx.attrs(id, effects: Host.fx()), @sm)

  defp chain_model(n) do
    ids = Enum.take([:t1, :t2, :t3, :t4, :t5, :t6], n)

    tasks =
      ids
      |> Enum.with_index()
      |> Enum.map(fn {id, i} ->
        %{
          id: id,
          capability: "Order.Admit",
          depends_on: if(i == 0, do: [], else: [Enum.at(ids, i - 1)])
        }
      end)

    {:ok, m} = Model.new(name: :ext03_chain, goal: "ext03_chain", tasks: tasks)
    m
  end

  # ---- registry -------------------------------------------------------------------------

  test "surfaces/0 is mounted and lists every assigned function", %{base: base} do
    {200, body} = get(String.replace_suffix(base, "/ext03", ""), "/surfaces")
    area = Enum.find(body["mounted"], &(&1["area"] == "ext03"))
    assert area
    assert length(area["surfaces"]) == length(AshPPlan.MirrorSim.Ext03.surfaces())

    listed = MapSet.new(area["surfaces"], &{&1["module"], &1["fun"], &1["arity"]})

    for {m, f, a} <- [
          {PolicyDriver, :new, 3},
          {PolicyDriver, :from_model, 2},
          {Engine, :drive_policy, 3},
          {Engine, :runnable, 2},
          {HealthGate, :execute, 4},
          {Poll, :compensate, 4},
          {Dispatch, :compensate, 4},
          {StepsDispatch, :signal_name, 1},
          {DurableAdapter, :step_signal, 2}
        ] do
      assert {inspect(m), to_string(f), a} in listed
    end
  end

  # ---- PolicyDriver ---------------------------------------------------------------------

  test "policy new parity (arity 2 and 3) and typed inadmissible refusal", %{base: base} do
    {:ok, direct2} = PolicyDriver.new(domain!(), "pending")
    {200, w2} = post(base, "/policy/new", @body)
    assert w2["driver"]["fingerprint"] == PolicyDriver.fingerprint(direct2)
    assert w2["driver"]["policy"] == rt(direct2.policy)
    assert w2["driver"]["authority"] == "none"
    assert w2["driver"]["ceiling"] == "construct"

    policy = %{"pending" => "attempt"}
    {:ok, direct3} = PolicyDriver.new(domain!(), "pending", mode: :strong_cyclic, policy: policy)

    {200, w3} =
      post(
        base,
        "/policy/new",
        Map.merge(@body, %{"mode" => "strong_cyclic", "policy" => policy})
      )

    assert w3["driver"]["fingerprint"] == PolicyDriver.fingerprint(direct3)

    # strong mode on a cyclic retry domain is unsolvable: same refusal class wire and direct.
    assert {:error, {:inadmissible_policy, _}} =
             PolicyDriver.new(domain!(), "pending", mode: :strong)

    post(base, "/policy/new", Map.put(@body, "mode", "strong")) |> refused!("inadmissible_policy")
    post(base, "/policy/new", Map.put(@body, "mode", "weird")) |> refused!("invalid_domain")
    post(base, "/policy/new", %{"transitions" => "nope"}) |> refused!("invalid_domain")
  end

  test "policy from_model parity (arity 1 and 2) and refusals", %{base: base} do
    model = chain_model(2)
    {:ok, d1} = PolicyDriver.from_model(model)
    {200, w1} = post(base, "/policy/from_model", %{"scenario" => "chain", "n" => 2})
    assert w1["driver"]["fingerprint"] == PolicyDriver.fingerprint(d1)

    {:ok, d2} = PolicyDriver.from_model(model, mode: :strong)

    {200, w2} =
      post(base, "/policy/from_model", %{"scenario" => "chain", "n" => 2, "mode" => "strong"})

    assert w2["driver"]["fingerprint"] == PolicyDriver.fingerprint(d2)
    assert w2["driver"]["mode"] == "strong"
    refute w1["driver"]["fingerprint"] == w2["driver"]["fingerprint"]

    post(base, "/policy/from_model", %{"scenario" => "blocked"})
    |> refused!("inadmissible_policy")

    post(base, "/policy/from_model", %{"scenario" => "nope"}) |> refused!("bad_scenario")

    post(base, "/policy/from_model", %{"scenario" => "chain", "n" => 99})
    |> refused!("bad_scenario")
  end

  test "policy admit parity and typed refusal", %{base: base} do
    good = Map.put(@body, "policy", %{"pending" => "attempt"})
    {200, %{"admitted" => true}} = post(base, "/policy/admit", good)

    bad = Map.put(@body, "policy", %{"pending" => "nope"})

    assert {:error, {:inadmissible_policy, _}} =
             PolicyDriver.admit(%PolicyDriver{
               domain: domain!(),
               policy: %{"pending" => "nope"},
               initial: "pending",
               mode: :strong_cyclic
             })

    post(base, "/policy/admit", bad) |> refused!("inadmissible_policy")

    assert {:error, {:inadmissible_policy, {:not_a_driver, :bogus}}} = PolicyDriver.admit(:bogus)
    post(base, "/policy/admit", %{"not_a_driver" => true}) |> refused!("inadmissible_policy")
  end

  test "policy goal/decide/observe/fingerprint parity", %{base: base} do
    policy = %{"pending" => "attempt"}

    direct = %PolicyDriver{
      domain: domain!(),
      policy: policy,
      initial: "pending",
      mode: :strong_cyclic
    }

    with_policy = Map.put(@body, "policy", policy)

    {200, %{"fingerprint" => fp}} = post(base, "/policy/fingerprint", with_policy)
    assert fp == PolicyDriver.fingerprint(direct)

    {200, %{"goal" => g1}} = post(base, "/policy/goal", Map.put(with_policy, "state", "done"))
    {200, %{"goal" => g2}} = post(base, "/policy/goal", Map.put(with_policy, "state", "pending"))
    assert {g1, g2} == {PolicyDriver.goal?(direct, "done"), PolicyDriver.goal?(direct, "pending")}
    assert {g1, g2} == {true, false}

    {:ok, action} = PolicyDriver.decide(direct, "pending")
    {200, d1} = post(base, "/policy/decide", Map.put(with_policy, "state", "pending"))
    assert d1 == %{"decision" => "action", "action" => action}

    {:done, "done"} = PolicyDriver.decide(direct, "done")
    {200, d2} = post(base, "/policy/decide", Map.put(with_policy, "state", "done"))
    assert d2 == %{"decision" => "done", "state" => "done"}

    assert {:error, {:outcome_outside_policy_domain, _}} = PolicyDriver.decide(direct, "mystery")

    post(base, "/policy/decide", Map.put(with_policy, "state", "mystery"))
    |> refused!("outcome_outside_policy_domain")

    obs =
      Map.merge(with_policy, %{"state" => "pending", "action" => "attempt", "observed" => "done"})

    assert {:ok, "done"} = PolicyDriver.observe(direct, "pending", "attempt", "done")
    {200, %{"observed" => "done"}} = post(base, "/policy/observe", obs)

    assert {:error, {:outcome_outside_policy_domain, _}} =
             PolicyDriver.observe(direct, "pending", "attempt", "bogus")

    post(base, "/policy/observe", Map.put(obs, "observed", "bogus"))
    |> refused!("outcome_outside_policy_domain")
  end

  # ---- Engine ---------------------------------------------------------------------------

  test "lease_ms parity", %{base: base} do
    {200, %{"lease_ms" => ms}} = get(base, "/engine/lease_ms")
    assert ms == Engine.lease_ms()
  end

  test "runnable/2 and /3 parity on the live store; a held run leaves the set", %{base: base} do
    {200, %{"status" => "pending"}} = post(base, "/engine/start", %{"run_id" => "ext03-r1"})

    {200, before} = get(base, "/engine/runnable")
    assert before["runnable2"] == Engine.runnable(Host.store(), Clock.now())
    assert before["runnable3"] == Engine.runnable(Host.store(), Clock.now(), @sm)
    assert "ext03-r1" in before["runnable2"]
    assert before["runnable2"] == before["runnable3"]

    {:ok, _} = Ets.claim(Host.store(), "ext03-r1", "holder", Engine.lease_ms(), Clock.now())

    {200, held} = get(base, "/engine/runnable")
    refute "ext03-r1" in held["runnable2"]
    assert held["runnable3"] == Engine.runnable(Host.store(), Clock.now(), @sm)

    post(base, "/engine/start", %{"run_id" => 5}) |> refused!("bad_run_id")
  end

  test "drive_policy parity with a direct call on a private store", %{base: base} do
    store = private_store()
    {:ok, _} = start_direct(store, "ext03-direct")
    {:ok, driver} = PolicyDriver.new(domain!(), "pending")
    execute = fn _action, _ctx -> {:ok, "done"} end

    {:completed, result} =
      Engine.drive_policy(store, "ext03-direct", @sm ++ [policy: driver, execute: execute])

    {200, wire} = post(base, "/engine/drive_policy", Map.put(@body, "run_id", "ext03-wire"))
    assert wire["outcome"] == "completed"
    assert wire["result"] == rt(result)
    assert wire["result"]["goal"] == "done"

    assert Engine.fetch(Host.store(), "ext03-wire", @sm).status == :completed
    assert Engine.fetch(store, "ext03-direct", @sm).status == :completed

    # a terminal run is never driven again
    {200, again} = post(base, "/engine/drive_policy", Map.put(@body, "run_id", "ext03-wire"))
    assert again["outcome"] == "ended"
  end

  test "drive_policy typed refusals leave the run non-terminal", %{base: base} do
    outside =
      Map.merge(@body, %{"run_id" => "ext03-outside", "observed" => %{"attempt" => "bogus"}})

    body =
      post(base, "/engine/drive_policy", outside) |> refused!("outcome_outside_policy_domain")

    assert body["reason"] not in [nil, ""]
    assert Engine.fetch(Host.store(), "ext03-outside", @sm).status == :pending

    inadmissible =
      Map.merge(@body, %{"run_id" => "ext03-inadm", "policy" => %{"pending" => "nope"}})

    post(base, "/engine/drive_policy", inadmissible) |> refused!("inadmissible_policy")
    assert Engine.fetch(Host.store(), "ext03-inadm", @sm).status == :pending

    looping =
      Map.merge(@body, %{
        "run_id" => "ext03-loop",
        "observed" => %{"attempt" => "pending"},
        "max_steps" => 2
      })

    post(base, "/engine/drive_policy", looping) |> refused!("policy_step_limit")
    assert Engine.fetch(Host.store(), "ext03-loop", @sm).status == :pending

    {200, missing} =
      post(
        base,
        "/engine/drive_policy",
        Map.merge(@body, %{"run_id" => "ext03-none", "no_run" => true})
      )

    assert missing["outcome"] == "not_found"

    {200, failed} =
      post(
        base,
        "/engine/drive_policy",
        Map.merge(@body, %{"run_id" => "ext03-fail", "execute_fails" => true})
      )

    assert failed["outcome"] == "failed"
    assert Engine.fetch(Host.store(), "ext03-fail", @sm).status == :pending

    post(base, "/engine/drive_policy", %{"transitions" => 1}) |> refused!("invalid_domain")
  end

  # ---- compensations --------------------------------------------------------------------

  for {step, mod, undo} <- [
        {"poll", Poll, "ash_pplan.undo.poll"},
        {"dispatch", Dispatch, "ash_pplan.undo.dispatch"}
      ] do
    test "#{step} compensate parity: undo signal lands in the ledger", %{base: base} do
      store = private_store()
      {:ok, _} = start_direct(store, "ext03-comp-direct")
      ctx = %{durable: %{store: store, run_id: "ext03-comp-direct"}}
      assert :ok == unquote(mod).compensate("boom", %{"a" => 1}, ctx, [])
      direct_names = Enum.map(Ets.signals(store, "ext03-comp-direct"), & &1.name)
      assert direct_names == [unquote(undo)]

      {200, wire} =
        post(base, "/compensate", %{
          "step" => unquote(step),
          "context" => "ledger",
          "reason" => "boom",
          "arguments" => %{"a" => 1},
          "run_id" => "ext03-comp-wire-#{unquote(step)}"
        })

      assert wire["compensated"] == true
      assert Enum.map(wire["undo"], & &1["name"]) == direct_names
      assert [%{"type" => "saga_undo"}] = wire["undo"]

      stored = Ets.signals(Host.store(), wire["run_id"])
      assert Enum.map(stored, & &1.name) == direct_names

      assert {:error, {:saga_undo_refused, {:no_durable_ledger_context, _}}} =
               unquote(mod).compensate("boom", %{}, %{}, [])

      body =
        post(base, "/compensate", %{"step" => unquote(step), "context" => "none"})
        |> refused!("saga_undo_refused")

      assert hd(body["reason"]) == "no_durable_ledger_context"

      assert {:error, {:saga_undo_refused, {:bad_context, _}}} =
               unquote(mod).compensate("boom", %{}, "not-a-map", [])

      body =
        post(base, "/compensate", %{"step" => unquote(step), "context" => "bad"})
        |> refused!("saga_undo_refused")

      assert hd(body["reason"]) == "bad_context"
    end
  end

  test "compensate rejects unknown step and context", %{base: base} do
    post(base, "/compensate", %{"step" => "nope", "context" => "none"}) |> refused!("bad_step")
    post(base, "/compensate", %{"step" => "poll", "context" => "nope"}) |> refused!("bad_context")
  end

  # ---- Steps.Dispatch -------------------------------------------------------------------

  test "Steps.Dispatch.signal_name parity for binary and atom step names", %{base: base} do
    {200, %{"signal_name" => s}} =
      post(base, "/steps_dispatch/signal_name", %{"name" => "step-a"})

    assert s == StepsDispatch.signal_name("step-a")

    {200, %{"signal_name" => a}} =
      post(base, "/steps_dispatch/signal_name", %{"name" => "ok", "atom" => true})

    assert a == StepsDispatch.signal_name(:ok)
    assert String.starts_with?(a, "ash_pplan.child.")

    post(base, "/steps_dispatch/signal_name", %{"name" => 5}) |> refused!("bad_name")

    post(base, "/steps_dispatch/signal_name", %{"name" => "no_such_atom_ext03_zz", "atom" => true})
    |> refused!("unknown_atom")
  end

  # ---- HealthGate -----------------------------------------------------------------------

  test "HealthGate.execute parity and fail-closed refusals", %{base: base} do
    # HealthGate uses function_exported?/3, which never loads a module: load the real impl.
    {:module, Gate} = Code.ensure_loaded(Gate)

    run_fun = fn a, _ctx ->
      if a["fail"] == true, do: {:error, :actuation_failed}, else: {:ok, %{"actuated" => true}}
    end

    direct_ok = HealthGate.execute(%{impl: Gate}, %{"margin" => 50}, %{}, run_fun)

    {200, ok} =
      post(base, "/health_gate", %{"scenario" => "gated", "arguments" => %{"margin" => 50}})

    assert direct_ok == {:ok, %{"actuated" => true}}
    assert ok == %{"result" => "ok", "value" => %{"actuated" => true}}

    test_pid = self()

    probe = fn _a, _c ->
      send(test_pid, :actuated)
      {:ok, :x}
    end

    assert {:error, {:refused, {:health_gate_violation, {:margin_below_minimum, 10}}}} ==
             HealthGate.execute(%{impl: Gate}, %{"margin" => 10}, %{}, probe)

    refute_received :actuated

    body =
      post(base, "/health_gate", %{"scenario" => "gated", "arguments" => %{"margin" => 10}})
      |> refused!("health_gate_violation")

    refute Map.has_key?(body, "value")

    post(base, "/health_gate", %{"scenario" => "invalid_impl"})
    |> refused!("health_gate_invalid_impl")

    assert {:error, {:refused, {:health_gate_invalid_impl, "not-a-module"}}} =
             HealthGate.execute(%{impl: "not-a-module"}, %{}, %{}, run_fun)

    {200, nil_impl} = post(base, "/health_gate", %{"scenario" => "nil_impl"})
    assert nil_impl["result"] == "ok"

    {200, err} =
      post(base, "/health_gate", %{
        "scenario" => "gated",
        "arguments" => %{"margin" => 50, "fail" => true}
      })

    assert err == %{"result" => "error", "reason" => "actuation_failed"}

    post(base, "/health_gate", %{"scenario" => "nope"}) |> refused!("bad_scenario")
  end

  # ---- Adapters.Durable -----------------------------------------------------------------

  test "Adapters.Durable.step_signal parity", %{base: base} do
    {200, %{"signal" => s}} = post(base, "/adapter/step_signal", %{"name" => "approve"})
    assert s == DurableAdapter.step_signal(%{}, %{current_step: %{name: "approve"}})

    {200, %{"signal" => a}} =
      post(base, "/adapter/step_signal", %{"name" => "ok", "atom" => true})

    assert a == DurableAdapter.step_signal(%{}, %{current_step: %{name: :ok}})

    post(base, "/adapter/step_signal", %{}) |> refused!("bad_name")
  end

  test "Adapters.Durable.argument_until parity", %{base: base} do
    {:ok, 7} = DurableAdapter.argument_until(%{ready: 7}, %{}, :ready)

    {200, truthy} =
      post(base, "/adapter/argument_until", %{"key" => "ready", "arguments" => %{"ready" => 7}})

    assert truthy == %{"result" => "ok", "value" => 7}

    :not_yet = DurableAdapter.argument_until(%{ready: false}, %{}, :ready)

    {200, no} =
      post(base, "/adapter/argument_until", %{
        "key" => "ready",
        "arguments" => %{"ready" => false}
      })

    assert no == %{"result" => "not_yet"}

    {200, absent} = post(base, "/adapter/argument_until", %{"key" => "ready"})
    assert absent == %{"result" => "not_yet"}

    post(base, "/adapter/argument_until", %{"key" => "no_such_key_ext03_zz"})
    |> refused!("unknown_key")

    post(base, "/adapter/argument_until", %{"key" => "ready", "arguments" => 3})
    |> refused!("bad_arguments")
  end

  test "Adapters.Durable.clock_reached parity against the test clock", %{base: base} do
    future = DateTime.add(Clock.now(), 3600, :second)
    past = DateTime.add(Clock.now(), -3600, :second)

    :not_yet = DurableAdapter.clock_reached(%{not_before: future}, %{}, :not_before)

    {200, w_future} =
      post(base, "/adapter/clock_reached", %{
        "key" => "not_before",
        "arguments" => %{"not_before" => DateTime.to_iso8601(future)}
      })

    assert w_future == %{"result" => "not_yet"}

    {:ok, now} = DurableAdapter.clock_reached(%{not_before: past}, %{}, :not_before)

    {200, w_past} =
      post(base, "/adapter/clock_reached", %{
        "key" => "not_before",
        "arguments" => %{"not_before" => DateTime.to_iso8601(past)}
      })

    assert w_past == %{"result" => "ok", "at" => DateTime.to_iso8601(now)}

    {:ok, due} = DurableAdapter.clock_reached(%{}, %{}, :wake_at)
    {200, w_absent} = post(base, "/adapter/clock_reached", %{"key" => "wake_at"})
    assert w_absent == %{"result" => "ok", "at" => DateTime.to_iso8601(due)}

    # the clock is the observable: advancing it past the deadline flips the wire answer
    Clock.advance(7_200_000)

    {200, flipped} =
      post(base, "/adapter/clock_reached", %{
        "key" => "not_before",
        "arguments" => %{"not_before" => DateTime.to_iso8601(future)}
      })

    assert flipped["result"] == "ok"

    post(base, "/adapter/clock_reached", %{
      "key" => "not_before",
      "arguments" => %{"not_before" => "garbage"}
    })
    |> refused!("bad_datetime")
  end
end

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
    assert run != nil and wire["run_survived"] == true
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
      assert_refused(
        base,
        "/wal_writer/open_missing",
        %{"dir" => tmp_dir()},
        "writer_open_failed"
      )
    end)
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

defmodule AshPPlan.MirrorSim.Ext05Test do
  # Wire courts for ext lane 05 (KD-71): every AshPPlan.Workflow.Runtime function over a real
  # Bandit listener and a real :httpc client, with parity against direct calls on the same
  # inputs. Durable parity runs use their own real Durable.Store.Ets, never the server's.
  use ExUnit.Case, async: false

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.MirrorSim.{Ext05, Server, State}
  alias AshPPlan.Providers.{DurableGate, Registry}
  alias AshPPlan.Reactor.Durable.Clock
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Workflow.{Model, Runtime}

  @frontier [%{id: :a, status: :open, deps: []}, %{id: :b, status: :open, deps: [:a]}]
  @wire_inputs %{
    frontier: [
      %{id: "a", status: "open", deps: []},
      %{id: "b", status: "open", deps: ["a"]}
    ]
  }
  @release %{"released" => true}
  @flaky_s "Elixir.AshPPlan.Examples.UltraCode.Steps.Flaky"

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, pid} = Server.start_link(port: 0)

    on_exit(fn ->
      Ext05.reset()
      if Process.alive?(pid), do: Process.exit(pid, :normal)
    end)

    {:ok, base: Server.base_url(pid)}
  end

  setup do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    :ok
  end

  # ---- wire plumbing -------------------------------------------------------

  defp post(base, path, body) do
    req = {String.to_charlist(base <> path), [], ~c"application/json", Jason.encode!(body)}
    reply(:httpc.request(:post, req, [], body_format: :binary))
  end

  defp get(base, path) do
    reply(:httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary))
  end

  defp reply({:ok, {{_, status, _}, _h, body}}), do: {status, Jason.decode!(body)}

  defp ok!(base, path, body) do
    assert {200, %{"ok" => true, "result" => result}} = post(base, path, body)
    result
  end

  defp refused!(base, path, body, term) do
    assert {422, %{"refused" => true, "broken_term" => ^term} = resp} = post(base, path, body)
    resp
  end

  defp jv(term), do: term |> State.encode() |> Jason.encode!() |> Jason.decode!()
  defp vv(state), do: state |> Ext05.view() |> jv()
  defp nr(m), do: Map.delete(m, "run_id")

  # Parity of a wire response with a direct `{:ok, term} | {:error, %{reason: r}}`.
  defp same!(resp, {:ok, v}) do
    assert {200, %{"ok" => true, "result" => r}} = resp
    assert r == jv(v)
  end

  defp same!(resp, {:error, %{reason: reason}}) do
    assert {422, %{"refused" => true, "broken_term" => term}} = resp
    assert term == Atom.to_string(reason)
  end

  # Same for run-state producers, compared through the JSON-safe view.
  defp same_state!(resp, direct, drop_run_id? \\ false)

  defp same_state!(resp, {:ok, s}, drop?) do
    assert {200, %{"ok" => true, "result" => r}} = resp
    if drop?, do: assert(nr(r) == nr(vv(s))), else: assert(r == vv(s))
    r
  end

  defp same_state!(resp, {:error, %{reason: reason}}, _drop?) do
    assert {422, %{"refused" => true, "broken_term" => term}} = resp
    assert term == Atom.to_string(reason)
    nil
  end

  defp wf, do: Steps.workflow()

  # ---- surface inventory ---------------------------------------------------

  test "surfaces/0 covers exactly the 25 public Runtime functions" do
    funs = for s <- Ext05.surfaces(), s.module == Runtime, do: {s.fun, s.arity}
    assert length(funs) == 25
    assert Enum.sort(funs) == Enum.sort(Runtime.__info__(:functions))
    assert Enum.all?(Ext05.surfaces(), &String.starts_with?(&1.route, "/ext05/"))
  end

  # ---- pure projections ----------------------------------------------------

  test "model/1 parity for keyword, struct and module sources; typed refusals", %{base: base} do
    {:ok, direct} = Runtime.model(wf())
    assert ok!(base, "/ext05/model", %{}) == jv(direct)

    {:ok, struct} = Model.new(wf())
    assert {:ok, ^struct} = Runtime.model(struct)
    assert ok!(base, "/ext05/model", %{source: %{model_of: "ultracode"}}) == jv(struct)

    mod = :"Elixir.NoSuchWorkflowZzz"
    assert {:error, %{reason: :unknown_workflow}} = Runtime.model(mod)

    refused!(
      base,
      "/ext05/model",
      %{source: %{module: "Elixir.NoSuchWorkflowZzz"}},
      "unknown_workflow"
    )

    assert {:error, %{reason: :not_a_model}} = Runtime.model(5)
    refused!(base, "/ext05/model", %{source: %{value: 5}}, "not_a_model")
  end

  test "validate/1 parity and authority-ceiling refusal", %{base: base} do
    same!(post(base, "/ext05/validate", %{}), Runtime.validate(wf()))
    wire = ok!(base, "/ext05/validate", %{})
    assert wire["ceiling"] == "construct"
    assert wire["granted"] == []

    assert {:error, %{reason: :authority_above_ceiling}} = Runtime.validate(Ext05.bad_authority())
    refused!(base, "/ext05/validate", %{source: "bad_authority"}, "authority_above_ceiling")
  end

  test "plan/1 and plan/2 parity", %{base: base} do
    same!(post(base, "/ext05/plan", %{}), Runtime.plan(wf()))
    same!(post(base, "/ext05/plan", %{with_opts: true}), Runtime.plan(wf(), []))
    refused!(base, "/ext05/plan", %{source: "bad_authority"}, "authority_above_ceiling")
  end

  test "inspect/1 parity lists topological order", %{base: base} do
    same!(post(base, "/ext05/inspect", %{}), Runtime.inspect(wf()))
    wire = ok!(base, "/ext05/inspect", %{})
    assert wire["order"] == ["observe", "select", "execute", "integrate", "verify"]
    refused!(base, "/ext05/inspect", %{source: "bad_authority"}, "authority_above_ceiling")
  end

  test "capabilities/0, providers/0 and registry/1 parity", %{base: base} do
    assert {200, %{"ok" => true, "result" => caps}} = get(base, "/ext05/capabilities")
    assert caps == jv(Runtime.capabilities())

    assert {200, %{"ok" => true, "result" => provs}} = get(base, "/ext05/providers")
    assert provs == jv(Runtime.providers())

    assert ok!(base, "/ext05/registry", %{}) == jv(Runtime.registry([]))

    assert ok!(base, "/ext05/registry", %{providers: ["flaky", "local"]}) ==
             jv(Runtime.registry(providers: [Steps.Flaky, Steps.Local]))

    reg = ok!(base, "/ext05/registry", %{registry_of: ["local"]})
    assert reg == jv(Runtime.registry(registry: Registry.new([Steps.Local])))
    assert reg == jv(Registry.new([Steps.Local]))

    refused!(base, "/ext05/registry", %{providers: ["nope"]}, "unknown_provider")
  end

  test "resolve/1 and resolve/2 parity; no qualified provider is typed", %{base: base} do
    same!(post(base, "/ext05/resolve", %{}), Runtime.resolve(wf()))

    resp = post(base, "/ext05/resolve", %{providers: ["flaky", "local"]})
    same!(resp, Runtime.resolve(wf(), providers: [Steps.Flaky, Steps.Local]))
    assert {200, %{"result" => %{"bindings" => b}}} = resp
    assert b["execute"]["provider"] == "ultracode_flaky"
    assert b["observe"]["provider"] == "ultracode_local"

    same!(
      post(base, "/ext05/resolve", %{providers: ["local"], ceiling: "observe"}),
      Runtime.resolve(wf(), providers: [Steps.Local], ceiling: :observe)
    )

    detail = refused!(base, "/ext05/resolve", %{providers: ["flaky"]}, "no_qualified_provider")
    assert detail["detail"]["task"] == "observe"

    assert {:error, %{reason: :no_qualified_provider, task: :observe}} =
             Runtime.resolve(wf(), providers: [Steps.Flaky])

    refused!(base, "/ext05/resolve", %{ceiling: "zzz"}, "unknown_ceiling")
  end

  test "explain/1 and explain/2 parity on a workflow source", %{base: base} do
    same!(post(base, "/ext05/explain", %{}), Runtime.explain(wf()))

    same!(
      post(base, "/ext05/explain", %{providers: ["local", "flaky"]}),
      Runtime.explain(wf(), providers: [Steps.Local, Steps.Flaky])
    )

    refused!(base, "/ext05/explain", %{source: %{value: 5}}, "not_a_model")
  end

  test "project/2 and project/3 parity for every kind; unknown kind refused", %{base: base} do
    for kind <- [:pplan, :hddl, :fond] do
      direct =
        with {:ok, v} <- Runtime.project(wf(), kind), do: {:ok, Ext05.project_view(kind, v)}

      same!(post(base, "/ext05/project", %{kind: Atom.to_string(kind)}), direct)

      direct3 =
        with {:ok, v} <- Runtime.project(wf(), kind, []), do: {:ok, Ext05.project_view(kind, v)}

      same!(post(base, "/ext05/project", %{kind: Atom.to_string(kind), with_opts: true}), direct3)
    end

    {:ok, r} = Runtime.resolve(wf(), providers: [Steps.Local])
    {:ok, reactor} = Runtime.project(wf(), :reactor, bindings: r.bindings)
    direct_view = Ext05.project_view(:reactor, reactor)
    assert length(direct_view.steps) == 5

    assert ok!(base, "/ext05/project", %{kind: "reactor", providers: ["local"]}) ==
             jv(direct_view)

    assert {:error, %{reason: :unknown_projection}} = Runtime.project(wf(), "bogus")
    refused!(base, "/ext05/project", %{kind: "bogus"}, "unknown_projection")
    refused!(base, "/ext05/project", %{}, "kind_required")
  end

  # ---- non-durable runs ----------------------------------------------------

  test "run/3 succeeds with bound evidence and equals the direct run", %{base: base} do
    wire =
      ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-ok", inputs: @wire_inputs})

    {:ok, s} =
      Runtime.run(wf(), %{frontier: @frontier}, providers: [Steps.Local], run_id: "e05-ok")

    assert wire == vv(s)
    assert wire["state"] == "succeeded"
    assert wire["evidence_verified"] == true

    assert wire["outcome"]["result"] == %{
             "verified" => true,
             "closed" => "a",
             "open" => ["b"],
             "executor" => "steady"
           }

    assert wire["durable"] == false
  end

  test "run/1 and run/2 default-provider arities equal the direct calls", %{base: base} do
    same_state!(post(base, "/ext05/run", %{}), Runtime.run(wf()), true)

    same_state!(
      post(base, "/ext05/run", %{inputs: @wire_inputs}),
      Runtime.run(wf(), %{frontier: @frontier}),
      true
    )
  end

  test "run refusals are typed", %{base: base} do
    refused!(base, "/ext05/run", %{providers: ["flaky"]}, "no_qualified_provider")
    refused!(base, "/ext05/run", %{providers: ["nope"]}, "unknown_provider")
    refused!(base, "/ext05/run", %{source: "bad_authority"}, "authority_above_ceiling")
    refused!(base, "/ext05/run", %{source: "nope_wf"}, "unknown_workflow_name")
    refused!(base, "/ext05/run", %{ceiling: "zzz"}, "unknown_ceiling")
  end

  test "failed provider is sealed; resume fails over (and refuses when unlawful)", %{base: base} do
    opts = [providers: [Steps.Flaky, Steps.Local]]
    body = %{providers: ["flaky", "local"], inputs: @wire_inputs}

    # seal + failover
    w1 = ok!(base, "/ext05/run", Map.put(body, :run_id, "e05-f1"))
    {:ok, s1} = Runtime.run(wf(), %{frontier: @frontier}, [run_id: "e05-f1"] ++ opts)
    assert w1 == vv(s1)
    assert w1["state"] == "failed"
    assert w1["failed_task"] == "execute"
    assert w1["sealed"] == @flaky_s
    assert w1["sealed_providers"] == [@flaky_s]

    w2 =
      same_state!(post(base, "/ext05/run/resume", %{handle: "e05-f1"}), Runtime.resume(s1), true)

    assert w2["state"] == "succeeded"
    assert w2["attempt"] == 2
    assert w2["bindings"]["execute"] == "ultracode_local"

    # only provider sealed: typed refusal (registry swapped to the flaky provider alone)
    ok!(base, "/ext05/run", Map.put(body, :run_id, "e05-f2"))
    {:ok, s2} = Runtime.run(wf(), %{frontier: @frontier}, [run_id: "e05-f2"] ++ opts)
    only_flaky = %{s2 | registry: Registry.new([Steps.Flaky])}
    assert {:error, %{reason: :no_qualified_provider}} = Runtime.resume(only_flaky)

    refused!(
      base,
      "/ext05/run/resume",
      %{handle: "e05-f2", swap_registry: ["flaky"]},
      "no_qualified_provider"
    )

    # anti-vacuity: unsealed registry re-selects the failing provider
    ok!(base, "/ext05/run", Map.put(body, :run_id, "e05-f3"))
    {:ok, s3} = Runtime.run(wf(), %{frontier: @frontier}, [run_id: "e05-f3"] ++ opts)
    unsealed = %{s3 | registry: Registry.new([Steps.Flaky, Steps.Local])}

    w3 =
      same_state!(
        post(base, "/ext05/run/resume", %{handle: "e05-f3", swap_registry: ["flaky", "local"]}),
        Runtime.resume(unsealed),
        true
      )

    assert w3["state"] == "failed"
    assert w3["bindings"]["execute"] == "ultracode_flaky"
  end

  test "resume refusals: succeeded run, unknown handle, bad knobs", %{base: base} do
    ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-r1", inputs: @wire_inputs})
    {:ok, s} = Runtime.run(wf(), %{frontier: @frontier}, providers: [Steps.Local])
    assert {:error, %{reason: :not_resumable}} = Runtime.resume(s)

    refused!(base, "/ext05/run/resume", %{handle: "e05-r1"}, "not_resumable")
    refused!(base, "/ext05/run/resume", %{handle: "no-such-run"}, "unknown_handle")
    refused!(base, "/ext05/run/resume", %{}, "handle_required")
    refused!(base, "/ext05/run/resume", %{handle: "e05-r1", ceiling: "zzz"}, "unknown_ceiling")
    refused!(base, "/ext05/run/resume", %{handle: "e05-r1", signal: 5}, "bad_signal")

    refused!(
      base,
      "/ext05/run/resume",
      %{handle: "e05-r1", swap_registry: "x"},
      "swap_registry_must_be_list"
    )
  end

  # ---- observe -------------------------------------------------------------

  defp scenario(providers) do
    {:ok, r} = Runtime.resolve(wf(), providers: providers)
    {:ok, m} = Model.new(wf())
    {:ok, p} = Runtime.plan(m)

    {r,
     %{
       model: m,
       subject: p.subject,
       registry: r.registry,
       bindings: r.bindings,
       resolutions: r.resolutions,
       attempt: 1
     }}
  end

  test "observe/3 maps a failure to a transition and seals; observe/2 derives nothing", %{
    base: base
  } do
    {r, state} = scenario([Steps.Flaky, Steps.Local])

    wire =
      same_state!(
        post(base, "/ext05/run/observe", %{
          providers: ["flaky", "local"],
          outcome: "error_boom",
          failed_task: "execute"
        }),
        Runtime.observe(state, {:error, :boom}, failed_task: :execute)
      )

    assert wire["state"] == "failed"
    assert wire["transition"] == %{"from" => "running", "action" => "execute", "to" => "failed"}
    assert wire["sealed"] == @flaky_s
    assert wire["registry_generation"] == r.registry.generation + 1

    # /2: the error carries no step name, so no provider is sealed
    w2 =
      same_state!(
        post(base, "/ext05/run/observe", %{providers: ["flaky", "local"], outcome: "error_boom"}),
        Runtime.observe(state, {:error, :boom})
      )

    assert w2["sealed"] == nil
    assert w2["registry_generation"] == r.registry.generation

    # a successful outcome seals nothing
    same_state!(
      post(base, "/ext05/run/observe", %{providers: ["local"], outcome: "ok_result"}),
      Runtime.observe(
        elem(scenario([Steps.Local]), 1),
        {:ok, %{verified: true, closed: :a, open: [:b]}}
      )
    )

    refused!(
      base,
      "/ext05/run/observe",
      %{providers: ["local"], outcome: "zzz"},
      "unknown_outcome"
    )

    refused!(
      base,
      "/ext05/run/observe",
      %{providers: ["local"], outcome: "error_boom", failed_task: 5},
      "failed_task_must_be_string"
    )
  end

  test "observe acts on a stored run handle", %{base: base} do
    ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-o1", inputs: @wire_inputs})

    {:ok, s} =
      Runtime.run(wf(), %{frontier: @frontier}, providers: [Steps.Local], run_id: "e05-o1")

    same_state!(
      post(base, "/ext05/run/observe", %{
        handle: "e05-o1",
        outcome: "error_boom",
        failed_task: "execute"
      }),
      Runtime.observe(s, {:error, :boom}, failed_task: :execute)
    )

    refused!(
      base,
      "/ext05/run/observe",
      %{handle: "nope", outcome: "error_boom"},
      "unknown_handle"
    )
  end

  # ---- durable runs --------------------------------------------------------

  defp wire_durable(base, id, providers) do
    ok!(base, "/ext05/run", %{
      source: "gated",
      providers: providers,
      durable: true,
      run_id: id,
      inputs: @wire_inputs
    })
  end

  defp direct_durable(id, providers) do
    {:ok, store} = Ets.start_link()

    {:ok, s} =
      Runtime.run(Ext05.gated(), %{frontier: @frontier},
        providers: providers,
        store: store,
        run_id: id
      )

    s
  end

  defp wire_waiter(base, id) do
    e = ok!(base, "/ext05/run/explain", %{handle: id})
    assert [wait] = e["waiting_on"]
    assert is_binary(wait) and wait != ""
    {wait, e}
  end

  @gate_providers [Steps.Local, DurableGate]

  test "durable run parks on the gate; signal/3 then resume/1 completes", %{base: base} do
    w1 = wire_durable(base, "e05-d1", ["local", "durable_gate"])
    s1 = direct_durable("e05-d1", @gate_providers)

    assert w1 == vv(s1)
    assert w1["state"] == "halted"
    assert w1["durable"] == true

    {wait, e1} = wire_waiter(base, "e05-d1")
    {:ok, direct_e1} = Runtime.explain(s1)
    assert e1 == jv(Ext05.explain_run_view(direct_e1))
    assert e1["checkpoint_count"] == 2

    # anti-vacuity: resuming without a signal stays parked on the same waiter
    still = ok!(base, "/ext05/run/resume", %{handle: "e05-d1"})
    assert still["state"] == "halted"
    assert {^wait, _} = wire_waiter(base, "e05-d1")

    assert ok!(base, "/ext05/run/signal", %{handle: "e05-d1", name: wait, payload: @release}) ==
             %{"delivered" => true}

    assert {:ok, _} = Runtime.signal(s1, wait, @release)
    {:ok, s2} = Runtime.resume(s1)

    w2 = ok!(base, "/ext05/run/resume", %{handle: "e05-d1"})
    assert w2 == vv(s2)
    assert w2["state"] == "succeeded"
    assert w2["evidence_verified"] == true

    e2 = ok!(base, "/ext05/run/explain", %{handle: "e05-d1"})
    {:ok, direct_e2} = Runtime.explain(s2)
    assert e2 == jv(Ext05.explain_run_view(direct_e2))
    assert e2["waiting_on"] == []
    assert e2["checkpoint_count"] == 6
  end

  test "resume/2 delivers the signal and attempts again", %{base: base} do
    wire_durable(base, "e05-d2", ["local", "durable_gate"])
    s1 = direct_durable("e05-d2", @gate_providers)
    {wait, _} = wire_waiter(base, "e05-d2")

    w =
      ok!(base, "/ext05/run/resume", %{
        handle: "e05-d2",
        signal: %{name: wait, payload: @release}
      })

    {:ok, s2} = Runtime.resume(s1, signal: {wait, @release})
    assert w == vv(s2)
    assert w["state"] == "succeeded"
  end

  test "signal/4 with engine options delivers; non-durable and nameless are refused", %{
    base: base
  } do
    wire_durable(base, "e05-d3", ["local", "durable_gate"])
    {wait, _} = wire_waiter(base, "e05-d3")

    assert ok!(base, "/ext05/run/signal", %{
             handle: "e05-d3",
             name: wait,
             payload: @release,
             lease_ms: 5_000
           }) == %{"delivered" => true}

    assert ok!(base, "/ext05/run/resume", %{handle: "e05-d3"})["state"] == "succeeded"

    ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-nd", inputs: @wire_inputs})
    assert {:error, %{reason: :not_a_durable_run}} = Runtime.signal(%{}, "x", 1)
    refused!(base, "/ext05/run/signal", %{handle: "e05-nd", name: "x"}, "not_a_durable_run")
    refused!(base, "/ext05/run/signal", %{handle: "e05-d3"}, "name_required")
    refused!(base, "/ext05/run/signal", %{handle: "missing", name: "x"}, "unknown_handle")
  end

  test "cancel/1 and cancel/2 unwind a parked run and are terminal", %{base: base} do
    for {id, extra} <- [{"e05-c1", %{}}, {"e05-c2", %{lease_ms: 5_000}}] do
      wire_durable(base, id, ["local", "durable_gate"])
      s1 = direct_durable(id, @gate_providers)
      assert s1.observation.state == :halted

      direct =
        if extra == %{}, do: Runtime.cancel(s1), else: Runtime.cancel(s1, lease_ms: 5_000)

      w = same_state!(post(base, "/ext05/run/cancel", Map.put(extra, :handle, id)), direct)
      assert w["state"] == "failed"
      assert w["sealed"] == nil

      # terminal: second cancel refused, resume has no failed task to fail over
      {:ok, s2} = direct
      assert {:error, %{reason: :not_cancellable}} = Runtime.cancel(s2)
      refused!(base, "/ext05/run/cancel", %{handle: id}, "not_cancellable")
      refused!(base, "/ext05/run/resume", %{handle: id}, "not_resumable")
    end

    ok!(base, "/ext05/run", %{providers: ["local"], run_id: "e05-cnd", inputs: @wire_inputs})
    assert {:error, %{reason: :not_a_durable_run}} = Runtime.cancel(%{})
    refused!(base, "/ext05/run/cancel", %{handle: "e05-cnd"}, "not_a_durable_run")
  end

  test "durable failover re-resolves only the failed task", %{base: base} do
    providers = ["flaky", "local", "durable_gate"]
    mods = [Steps.Flaky, Steps.Local, DurableGate]

    wire_durable(base, "e05-d6", providers)
    s1 = direct_durable("e05-d6", mods)
    {wait, _} = wire_waiter(base, "e05-d6")

    w2 =
      ok!(base, "/ext05/run/resume", %{
        handle: "e05-d6",
        signal: %{name: wait, payload: @release}
      })

    {:ok, s2} = Runtime.resume(s1, signal: {wait, @release})
    assert w2 == vv(s2)
    assert w2["state"] == "failed"
    assert w2["failed_task"] == "execute"
    assert w2["sealed"] == @flaky_s

    assert ok!(base, "/ext05/run/explain", %{handle: "e05-d6"})["failure_sealed"] == @flaky_s

    w3 = ok!(base, "/ext05/run/resume", %{handle: "e05-d6"})
    {:ok, s3} = Runtime.resume(s2)
    assert w3 == vv(s3)
    assert w3["run_id"] == "e05-d6-a2"
    assert w3["attempt"] == 2
    assert w3["bindings"]["execute"] == "ultracode_local"
    assert w3["state"] == "halted"

    # the failover run is addressable by its new run id and completes after a signal
    {wait3, _} = wire_waiter(base, "e05-d6-a2")

    w4 =
      ok!(base, "/ext05/run/resume", %{
        handle: "e05-d6-a2",
        signal: %{name: wait3, payload: @release}
      })

    assert w4["state"] == "succeeded"
  end

  # ---- robustness ----------------------------------------------------------

  test "malformed bodies, unknown routes and wrong types never 500", %{base: base} do
    req =
      {String.to_charlist(base <> "/ext05/run"), [], ~c"application/json", "{not json"}

    assert {400, %{"refused" => true}} =
             reply(:httpc.request(:post, req, [], body_format: :binary))

    assert {404, %{"refused" => true}} = get(base, "/ext05/no_such_route")

    refused!(base, "/ext05/model", %{source: %{zzz: 1}}, "unknown_workflow_source")
    refused!(base, "/ext05/resolve", %{providers: "x"}, "providers_must_be_list")
    refused!(base, "/ext05/run/explain", %{}, "handle_required")
    refused!(base, "/ext05/run/explain", %{handle: "ghost"}, "unknown_handle")
    assert {422, %{"refused" => true}} = post(base, "/ext05/run", %{inputs: %{frontier: [5]}})
  end
end
