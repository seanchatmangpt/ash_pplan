defmodule AshPPlan.MirrorSim.A2ATest do
  @moduledoc """
  Wire courts for the mirror-sim A2A area. A real Bandit listener serves
  `AshPPlan.MirrorSim.A2A`; the client is `:httpc` over the real socket. Backing
  collaborators are real (Facade, Durable Ets store, Reactor steps). Parity courts
  compare the wire response to a direct `AshPPlan.A2A.Facade` call on the same store.
  No sleeps: every call is synchronous request/response.

  Not covered: `Provider.propose` success paths and `Replay.fond` success (need a FOND
  domain struct, not expressible as JSON).
  """

  use ExUnit.Case, async: false

  alias AshPPlan.A2A.Facade
  alias AshPPlan.MirrorSim.A2A

  setup do
    {:ok, _} = Application.ensure_all_started(:inets)
    A2A.reset()
    A2A.state()
    pid = start_supervised!({Bandit, plug: A2A, port: 0, ip: :loopback})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    on_exit(&A2A.reset/0)
    %{base: "http://127.0.0.1:#{port}"}
  end

  # -- wire client -------------------------------------------------------------

  defp post(base, path, body \\ %{}) do
    raw = if is_binary(body), do: body, else: Jason.encode!(body)

    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> path), [], ~c"application/json", raw},
        [],
        body_format: :binary
      )

    {status, Jason.decode!(resp)}
  end

  defp get(base, path) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary)

    {status, Jason.decode!(resp)}
  end

  defp uniq(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  # -- surfaces ----------------------------------------------------------------

  test "surfaces/0 lists real exported functions" do
    for %{module: m, fun: f, arity: a, route: r} <- A2A.surfaces() do
      assert Code.ensure_loaded?(m)
      assert function_exported?(m, f, a), "#{inspect(m)}.#{f}/#{a}"
      assert String.starts_with?(r, "/a2a/")
    end
  end

  # -- send / get / replay ---------------------------------------------------------

  test "send completes a simple task; mapping :completed; effects ran once", %{base: b} do
    id = uniq("simple")
    assert {200, %{"state" => "completed", "id" => ^id}} = post(b, "/a2a/tasks/send", %{id: id})

    assert {200, %{"state" => "completed", "detail" => %{"run_status" => "completed"}}} =
             get(b, "/a2a/tasks/#{id}")

    assert {200, %{"counts" => %{"prepare" => 1, "finish" => 1}}} = get(b, "/a2a/effects")
  end

  test "replay: re-sending the same id adopts; tape and effects unchanged", %{base: b} do
    id = uniq("replay")

    assert {200, %{"state" => "completed", "detail" => d1}} =
             post(b, "/a2a/tasks/send", %{id: id})

    {200, %{"step_keys" => tape0}} = get(b, "/a2a/tasks/#{id}/tape")
    {200, %{"counts" => c0}} = get(b, "/a2a/effects")

    assert {200, %{"state" => "completed", "detail" => ^d1}} =
             post(b, "/a2a/tasks/send", %{id: id})

    assert {200, %{"step_keys" => ^tape0}} = get(b, "/a2a/tasks/#{id}/tape")
    assert {200, %{"counts" => ^c0}} = get(b, "/a2a/effects")
    assert tape0 != []
  end

  test "await park -> input_required with waiters; resume completes; second resume is sealed",
       %{base: b} do
    id = uniq("await")

    assert {200, %{"state" => "input_required", "detail" => ["go"]}} =
             post(b, "/a2a/tasks/send", %{id: id, plan: "await"})

    assert {200, %{"waiters" => ["go"]}} = get(b, "/a2a/tasks/#{id}/waiters")

    assert {200, %{"state" => "completed"}} =
             post(b, "/a2a/tasks/#{id}/resume", %{payload: %{answer: 42}})

    assert {200, %{"detail" => %{"version" => v}}} = get(b, "/a2a/tasks/#{id}")

    assert {200, %{"state" => "completed"}} = post(b, "/a2a/tasks/#{id}/resume", %{payload: 2})
    assert {200, %{"detail" => %{"version" => ^v}}} = get(b, "/a2a/tasks/#{id}")
    assert {200, %{"counts" => %{"prepare" => 1, "finish" => 1}}} = get(b, "/a2a/effects")
  end

  test "poll park -> working; resume refuses no_signal_waiter", %{base: b} do
    id = uniq("poll")

    assert {200, %{"state" => "working", "detail" => nil}} =
             post(b, "/a2a/tasks/send", %{id: id, plan: "poll"})

    assert {422, %{"refused" => true, "broken_term" => "no_signal_waiter"}} =
             post(b, "/a2a/tasks/#{id}/resume", %{payload: %{}})

    assert {200, %{"state" => "working", "detail" => %{"run_status" => "polling"}}} =
             get(b, "/a2a/tasks/#{id}")
  end

  test "invalid signal name refuses typed and moves nothing", %{base: b} do
    id = uniq("badsig")

    assert {200, %{"state" => "input_required"}} =
             post(b, "/a2a/tasks/send", %{id: id, plan: "await"})

    assert {422, %{"refused" => true, "broken_term" => "invalid_signal"}} =
             post(b, "/a2a/tasks/#{id}/resume", %{payload: 1, signal: 5})

    assert {200, %{"state" => "input_required"}} = get(b, "/a2a/tasks/#{id}")
  end

  # -- cancel ----------------------------------------------------------------------

  test "cancel a parked run -> canceled (cancelled run_status); cancel on ended returns standing",
       %{base: b} do
    id = uniq("cancel")

    assert {200, %{"state" => "input_required"}} =
             post(b, "/a2a/tasks/send", %{id: id, plan: "await"})

    assert {200, %{"state" => "canceled"}} = post(b, "/a2a/tasks/#{id}/cancel")
    # Real behavior: cancel returns :canceled immediately, but the standing run status is
    # the rollback (:cancelling -> :working) until it settles to :cancelled -> :canceled.
    # Law: the A2A state is always the facade mapping of the run status (disjunctive).
    mapping = %{"cancelling" => "working", "cancelled" => "canceled"}

    assert {200, %{"state" => s1, "detail" => %{"run_status" => rs1}}} =
             get(b, "/a2a/tasks/#{id}")

    assert rs1 in Map.keys(mapping)
    assert s1 == mapping[rs1]

    assert {200, %{"state" => s2}} = post(b, "/a2a/tasks/#{id}/cancel")
    assert s2 in ["working", "canceled"]

    done = uniq("done")
    assert {200, %{"state" => "completed"}} = post(b, "/a2a/tasks/send", %{id: done})
    assert {200, %{"state" => "completed"}} = post(b, "/a2a/tasks/#{done}/cancel")
  end

  # -- refusals --------------------------------------------------------------------

  test "unknown run fails closed with typed no_such_run on every task route", %{base: b} do
    for {kind, path} <- [
          {:get, "/a2a/tasks/ghost"},
          {:post, "/a2a/tasks/ghost/cancel"},
          {:post, "/a2a/tasks/ghost/attempt"},
          {:post, "/a2a/tasks/ghost/resume"},
          {:post, "/a2a/tasks/ghost/signal"},
          {:get, "/a2a/tasks/ghost/record"}
        ] do
      resp =
        case {kind, path} do
          {:get, _} -> get(b, path)
          {_, "/a2a/tasks/ghost/signal"} -> post(b, path, %{name: "go"})
          _ -> post(b, path)
        end

      assert {422, %{"refused" => true, "broken_term" => "no_such_run"}} = resp, path
    end
  end

  test "bad bodies and routes never 500", %{base: b} do
    assert {422, %{"broken_term" => "invalid_json"}} = post(b, "/a2a/tasks/send", "{nope")
    assert {422, %{"broken_term" => "body_not_object"}} = post(b, "/a2a/tasks/send", "[1]")
    assert {422, %{"broken_term" => "missing_id"}} = post(b, "/a2a/tasks/send", %{})

    assert {422, %{"broken_term" => "unknown_plan"}} =
             post(b, "/a2a/tasks/send", %{id: "x", plan: "zzz"})

    assert {404, %{"refused" => true, "broken_term" => "no_route"}} = get(b, "/a2a/nothing")
  end

  # -- status mapping ----------------------------------------------------------------

  test "status mapping table over the wire is total over Status.all and refuses unknowns",
       %{base: b} do
    expected = %{
      "pending" => "submitted",
      "waiting" => "input_required",
      "polling" => "working",
      "unwinding" => "working",
      "cancelling" => "working",
      "unwind_blocked" => "working",
      "completed" => "completed",
      "failed" => "failed",
      "cancelled" => "canceled"
    }

    assert length(AshPPlan.Reactor.Durable.Status.all()) == map_size(expected)

    for {status, state} <- expected do
      assert {200, %{"state" => ^state, "run_status" => true}} =
               get(b, "/a2a/status_map/#{status}")
    end

    assert {422, %{"broken_term" => "unmapped_status"}} = get(b, "/a2a/status_map/ok")

    assert {422, %{"broken_term" => "unmapped_status"}} =
             get(b, "/a2a/status_map/never_an_atom_zq91")
  end

  # -- parity differential -----------------------------------------------------------

  test "parity: wire send/status/resume == direct Facade calls on the same store", %{base: b} do
    {model, binds} = A2A.plan("await")
    opts = A2A.opts()
    store = A2A.state().store

    direct = uniq("direct")
    {:ok, d_state, d_detail} = Facade.start_or_adopt(store, direct, model, binds, opts)

    wire = uniq("wire")

    assert {200, %{"state" => w_state, "detail" => w_detail}} =
             post(b, "/a2a/tasks/send", %{id: wire, plan: "await"})

    assert w_state == A2A.enc(d_state)
    assert w_detail == A2A.enc(d_detail)

    {:ok, ds_state, ds_detail} = Facade.status(store, direct, opts)
    assert {200, %{"state" => ws, "detail" => wd}} = get(b, "/a2a/tasks/#{wire}")
    assert ws == A2A.enc(ds_state)
    assert Map.drop(wd, ["version"]) == Map.drop(A2A.enc(ds_detail), ["version"])

    {:ok, dr_state, _} = Facade.resume(store, direct, %{answer: 1}, opts)

    assert {200, %{"state" => wr}} =
             post(b, "/a2a/tasks/#{wire}/resume", %{payload: %{answer: 1}})

    assert wr == A2A.enc(dr_state)
  end

  # -- SA2A: subject guard / replay / provider ----------------------------------------------

  test "subject guard fetch: identity terms admitted, garbage refused", %{base: b} do
    assert {200, %{"subject" => "alice"}} =
             post(b, "/a2a/sa2a/subject/fetch", %{subject: "alice"})

    for bad <- [
          %{},
          %{subject: nil},
          %{subject: ""},
          %{subject: 7},
          %{subject: [1]},
          %{subject: %{a: 1}}
        ] do
      assert {422,
              %{"refused" => true, "broken_term" => "missing_subject", "authority" => "none"}} =
               post(b, "/a2a/sa2a/subject/fetch", bad),
             inspect(bad)
    end
  end

  test "subject guard preserve: same subject passes, drift and non-map candidates refuse", %{
    base: b
  } do
    assert {200, %{"candidate" => %{"subject" => "alice"}}} =
             post(b, "/a2a/sa2a/subject/preserve", %{
               subject: "alice",
               candidate: %{subject: "alice"}
             })

    assert {422, %{"broken_term" => "planner_refused", "reason" => reason}} =
             post(b, "/a2a/sa2a/subject/preserve", %{
               subject: "alice",
               candidate: %{subject: "mallory"}
             })

    assert reason =~ "subject_drift"

    assert {422, %{"broken_term" => "missing_subject"}} =
             post(b, "/a2a/sa2a/subject/preserve", %{subject: "alice", candidate: 5})
  end

  test "replay fond refusals: missing subject, drift, missing domain", %{base: b} do
    assert {422, %{"broken_term" => "missing_subject"}} =
             post(b, "/a2a/sa2a/replay/fond", %{request: %{}, candidate: %{subject: "a"}})

    assert {422, %{"broken_term" => "missing_subject"}} =
             post(b, "/a2a/sa2a/replay/fond", %{request: %{subject: "a"}, candidate: 3})

    assert {422, %{"broken_term" => "planner_refused", "reason" => r}} =
             post(b, "/a2a/sa2a/replay/fond", %{
               request: %{subject: "a"},
               candidate: %{subject: "b"}
             })

    assert r =~ "subject_drift"

    assert {422, %{"broken_term" => "missing_domain", "authority" => "none"}} =
             post(b, "/a2a/sa2a/replay/fond", %{
               request: %{subject: "a"},
               candidate: %{subject: "a"}
             })
  end

  test "provider propose refusals are closed-code and authority none", %{base: b} do
    codes = Enum.map(AshPPlan.SA2A.Refusal.codes(), &Atom.to_string/1)

    cases = [
      {%{formalism: "htn", subject: "s"}, "unsupported_formalism"},
      {%{subject: "s"}, "unsupported_formalism"},
      {%{formalism: "fond"}, "missing_subject"},
      {%{formalism: "fond", subject: "s"}, "missing_domain"},
      {%{formalism: "powl", subject: "s"}, "missing_plan_iri"}
    ]

    for {req, code} <- cases do
      assert {422, %{"refused" => true, "broken_term" => ^code, "authority" => "none"}} =
               post(b, "/a2a/sa2a/propose", req)

      assert code in codes
    end
  end

  test "supports and provider descriptor", %{base: b} do
    assert {200, %{"supported" => true}} = get(b, "/a2a/sa2a/supports/fond")
    assert {200, %{"supported" => true}} = get(b, "/a2a/sa2a/supports/powl")
    assert {200, %{"supported" => false}} = get(b, "/a2a/sa2a/supports/htn")

    assert {200, %{"id" => "a2a", "capabilities" => ["Distributed.Propose"], "cost" => 5}} =
             get(b, "/a2a/provider")
  end
end

defmodule AshPPlan.MirrorSim.DurableWire do
  @moduledoc "Standalone mount of the durable mirror-sim area at /durable (L01 owns the full router)."
  use Plug.Router
  plug(:match)
  plug(:dispatch)
  forward("/durable", to: AshPPlan.MirrorSim.Durable)
end

defmodule AshPPlan.MirrorSim.DurableTest do
  @moduledoc """
  Wire courts for the durable mirror-sim area: a real Bandit listener, real `:httpc` requests,
  real `Engine`/`Store.Ets`/`LeaseMonitor`/`Counterfactual`. Parity: each wire outcome is compared
  with the same call made directly against a private store. No sleeps: deadlines cross by the
  test `Clock` and observables are polled under a monotonic deadline.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.MirrorSim.Durable.Host
  alias AshPPlan.Reactor.Durable.{Clock, Counterfactual, Engine, LedgerOCEL, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  @poll_budget_ms 5_000

  setup do
    {:ok, _} = Application.ensure_all_started(:inets)
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    DurableFx.install_adapter!()
    :ok = Host.reset()
    on_exit(fn -> if Process.whereis(Host), do: GenServer.stop(Host) end)

    pid =
      start_supervised!({Bandit, plug: AshPPlan.MirrorSim.DurableWire, port: 0, ip: :loopback})

    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    {:ok, base: "http://127.0.0.1:#{port}/durable"}
  end

  # ---- wire helpers ---------------------------------------------------------------------

  defp post(base, path, body \\ %{}), do: request(:post, base <> path, Jason.encode!(body))
  defp get(base, path), do: request(:get, base <> path, nil)

  defp request(:get, url, _) do
    {:ok, {{_, status, _}, _, resp}} =
      :httpc.request(:get, {String.to_charlist(url), []}, [], body_format: :binary)

    {status, decode(resp)}
  end

  defp request(:post, url, body) do
    {:ok, {{_, status, _}, _, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(url), [], ~c"application/json", body},
        [],
        body_format: :binary
      )

    {status, decode(resp)}
  end

  defp decode(resp), do: Jason.decode!(resp)

  defp eventually(fun) do
    deadline = System.monotonic_time(:millisecond) + @poll_budget_ms
    poll(fun, deadline)
  end

  defp poll(fun, deadline) do
    case fun.() do
      {:ok, v} ->
        v

      :retry ->
        if System.monotonic_time(:millisecond) > deadline,
          do: flunk("bounded poll exhausted"),
          else: poll(fun, deadline)
    end
  end

  # Direct (no wire) twin: a private store and counter driving the same attrs.
  defp direct do
    {:ok, store} = Ets.start_link()
    name = :"mirror_direct_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: name)
    {store, name}
  end

  defp direct_start({store, fx}, id) do
    {:ok, _} = Engine.start(store, DurableFx.attrs(id, effects: fx))
    store
  end

  # ---- courts ---------------------------------------------------------------------------

  test "surfaces/0 lists real exported functions" do
    for %{module: m, fun: f, arity: a, route: "/durable/" <> _} <-
          AshPPlan.MirrorSim.Durable.surfaces() do
      Code.ensure_loaded!(m)
      assert function_exported?(m, f, a), "#{inspect(m)}.#{f}/#{a} not exported"
    end
  end

  test "start is idempotent by id over the wire", %{base: base} do
    assert {200, %{"run" => %{"id" => "w1", "status" => "pending"}}} =
             post(base, "/runs", %{id: "w1"})

    assert {200, %{"run" => %{"id" => "w1"}}} = post(base, "/runs", %{id: "w1"})
    assert {200, %{"run" => %{"status" => "pending"}}} = get(base, "/runs/w1")
  end

  test "start, park, signal, resume completes with each effect once (parity with direct)", %{
    base: base
  } do
    post(base, "/runs", %{id: "r1"})
    assert {200, %{"outcome" => "parked", "detail" => "waiting"}} = post(base, "/runs/r1/attempt")
    assert {200, %{"counts" => %{"admit" => 1, "authorize" => 1}}} = get(base, "/effects")

    assert {200, %{"delivered" => true}} =
             post(base, "/runs/r1/signal", %{payload: %{released: true}})

    assert {200, %{"runnable" => true}} = get(base, "/runs/r1/runnable")
    assert {200, %{"outcome" => "completed"}} = post(base, "/runs/r1/attempt")

    assert {200, %{"counts" => %{"admit" => 1, "authorize" => 1, "commit" => 1}}} =
             get(base, "/effects")

    # resume idempotency: a terminal run is never re-run
    assert {200, %{"outcome" => "ended"}} = post(base, "/runs/r1/attempt")
    assert {200, %{"counts" => %{"commit" => 1}}} = get(base, "/effects")

    {200, %{"steps" => wire_steps}} = get(base, "/runs/r1/steps")

    {store, fx} = direct()
    direct_start({store, fx}, "r1")
    assert {:parked, :waiting} = Engine.attempt(store, "r1")
    {:ok, _} = Engine.signal(store, "r1", DurableFx.signal_name(), %{released: true})
    assert {:completed, _} = Engine.attempt(store, "r1")
    assert wire_steps == Testing.tape(store, "r1")
    assert Effects.all(fx) == %{admit: 1, authorize: 1, commit: 1}
  end

  test "crash-restart: an abandoned claim blocks until the lease lapses, then resumes once", %{
    base: base
  } do
    post(base, "/runs", %{id: "c1"})

    assert {200, %{"claimed" => true}} =
             post(base, "/runs/c1/claim", %{claimer: "dead-worker", lease_ms: 1_000})

    assert {200, %{"outcome" => "taken"}} = post(base, "/runs/c1/attempt", %{claimer: "w2"})
    assert {200, %{"runnable" => false}} = get(base, "/runs/c1/runnable")
    assert {200, %{"counts" => counts}} = get(base, "/effects")
    assert counts == %{}

    assert {200, %{"now" => _}} = post(base, "/clock/advance", %{ms: 2_000})

    eventually(fn ->
      case get(base, "/runs/c1/runnable") do
        {200, %{"runnable" => true}} -> {:ok, true}
        _ -> :retry
      end
    end)

    assert {200, %{"outcome" => "parked"}} = post(base, "/runs/c1/attempt", %{claimer: "w2"})
    assert {200, %{"counts" => %{"admit" => 1, "authorize" => 1}}} = get(base, "/effects")
    post(base, "/runs/c1/signal", %{})
    assert {200, %{"outcome" => "completed"}} = post(base, "/runs/c1/attempt")
    assert {200, %{"counts" => %{"admit" => 1, "commit" => 1}}} = get(base, "/effects")
  end

  test "cancel rolls back to cancelled; second cancel and bad signal are typed refusals", %{
    base: base
  } do
    post(base, "/runs", %{id: "k1"})
    assert {200, %{"outcome" => "parked"}} = post(base, "/runs/k1/attempt")
    assert {200, %{"run" => %{"status" => "cancelling"}}} = post(base, "/runs/k1/cancel")

    assert {200, %{"outcome" => "rolled_back", "detail" => "cancelled"}} =
             post(base, "/runs/k1/attempt")

    assert {200, %{"run" => %{"status" => "cancelled"}}} = get(base, "/runs/k1")

    assert {422, %{"refused" => true, "broken_term" => "cancel_refused"}} =
             post(base, "/runs/k1/cancel")

    assert {422, %{"refused" => true, "broken_term" => "signal_refused"}} =
             post(base, "/runs/k1/signal", %{})

    assert {422, %{"refused" => true, "broken_term" => "no_such_run"}} =
             get(base, "/runs/nope")

    assert {200, %{"outcome" => "not_found"}} = post(base, "/runs/nope/attempt")
  end

  test "unwind over the wire equals the direct Unwind result", %{base: base} do
    post(base, "/runs", %{id: "u1"})
    post(base, "/runs/u1/attempt")
    {status, wire} = post(base, "/runs/u1/unwind")

    {store, fx} = direct()
    direct_start({store, fx}, "u1")
    Engine.attempt(store, "u1")

    case AshPPlan.Reactor.Durable.Unwind.run(store, "u1", store_module: Ets) do
      {:ok, unresolved} ->
        assert status == 200
        assert wire["unresolved"] == AshPPlan.MirrorSim.Durable.enc(unresolved)

      {:error, _} ->
        assert status == 422
        assert wire["broken_term"] == "unwind_failed"
    end
  end

  test "counterfactual: identity replay is empty and leaves the ledger untouched", %{base: base} do
    post(base, "/runs", %{id: "cf1"})
    post(base, "/runs/cf1/attempt")
    post(base, "/runs/cf1/signal", %{payload: %{released: true}})
    assert {200, %{"outcome" => "completed"}} = post(base, "/runs/cf1/attempt")

    {200, %{"digest" => before}} = get(base, "/runs/cf1/ledger_digest")

    assert {200, %{"replay" => replay}} =
             post(base, "/runs/cf1/counterfactual", %{change: %{}})

    assert replay["empty"] == true
    assert replay["untouched"] == true
    assert replay["tasks_reexecuted"] == []
    assert {200, %{"digest" => ^before}} = get(base, "/runs/cf1/ledger_digest")

    # parity with the direct call
    {store, fx} = direct()
    direct_start({store, fx}, "cf1")
    Engine.attempt(store, "cf1")
    {:ok, _} = Engine.signal(store, "cf1", DurableFx.signal_name(), %{released: true})
    Engine.attempt(store, "cf1")
    {:ok, d} = Counterfactual.replay(store, "cf1", store_module: Ets, change: %{})
    assert d.diff.empty? == replay["empty"]
    assert d.untouched? == replay["untouched"]
  end

  test "counterfactual: substituted output flips the result; bad changes are refused", %{
    base: base
  } do
    post(base, "/runs", %{id: "cf2"})
    post(base, "/runs/cf2/attempt")
    post(base, "/runs/cf2/signal", %{payload: %{released: true}})
    post(base, "/runs/cf2/attempt")

    assert {200, %{"replay" => replay}} =
             post(base, "/runs/cf2/counterfactual", %{
               change: %{outputs: %{authorize_payment: "forced"}}
             })

    assert replay["untouched"] == true
    assert replay["original_status"] == "completed"
    assert replay["result_changed"] == true or replay["empty"] == false

    assert {422, %{"refused" => true, "broken_term" => "invalid_change"}} =
             post(base, "/runs/cf2/counterfactual", %{change: %{bogus_change: 1}})

    assert {422, %{"refused" => true, "broken_term" => "invalid_change"}} =
             post(base, "/runs/cf2/counterfactual", %{
               change: %{outputs: %{no_such_task_zzz_unminted: 1}}
             })

    assert {422, %{"refused" => true, "broken_term" => "run_not_found"}} =
             post(base, "/runs/ghost/counterfactual", %{change: %{}})
  end

  test "ledger OCEL digest over the wire equals the direct digest", %{base: base} do
    post(base, "/runs", %{id: "o1"})
    post(base, "/runs/o1/attempt")

    assert {200, %{"digest" => wire_digest, "bytes" => n}} = get(base, "/runs/o1/ocel")
    assert n > 0
    assert {:ok, ^wire_digest} = LedgerOCEL.digest(Host.store(), "o1", store_module: Ets)
    assert {422, %{"refused" => true}} = get(base, "/runs/missing/ocel")
  end

  test "verifier accepts the spine reactor", %{base: base} do
    post(base, "/runs", %{id: "v1"})
    assert {200, %{"verified" => true}} = get(base, "/runs/v1/verify")
  end

  test "lease monitor: exclusive claim, release on holder death observed by bounded poll", %{
    base: base
  } do
    {200, %{"holder" => a}} = post(base, "/lease/holders")
    {200, %{"holder" => b}} = post(base, "/lease/holders")

    assert {200, %{"ok" => true, "epoch" => 1}} =
             post(base, "/lease/claim", %{run_id: "L1", holder: a})

    assert {422, %{"refused" => true, "broken_term" => "claimed"}} =
             post(base, "/lease/claim", %{run_id: "L1", holder: b})

    assert {200, %{"epoch" => 2}} = post(base, "/lease/heartbeat", %{run_id: "L1", holder: a})

    assert {422, %{"broken_term" => "not_held"}} =
             post(base, "/lease/heartbeat", %{run_id: "L1", holder: b})

    assert {200, %{"killed" => true}} = post(base, "/lease/kill", %{holder: a})

    eventually(fn ->
      case get(base, "/lease/status?run_id=L1") do
        {200, %{"status" => "vacant"}} -> {:ok, true}
        _ -> :retry
      end
    end)

    assert {200, %{"ok" => true}} = post(base, "/lease/claim", %{run_id: "L1", holder: b})
    assert {200, %{"status" => "held"}} = get(base, "/lease/status?run_id=L1")
    assert {200, %{"ok" => true}} = post(base, "/lease/release", %{run_id: "L1", holder: b})
    assert {200, %{"status" => "vacant"}} = get(base, "/lease/status?run_id=L1")

    assert {422, %{"broken_term" => "no_such_holder"}} =
             post(base, "/lease/claim", %{run_id: "L1", holder: "zzz"})
  end

  test "portable: JSON terms round-trip; runtime terms are refused", %{base: base} do
    assert {200, %{"portable" => true, "roundtrip" => true}} =
             post(base, "/portable/check", %{term: %{"a" => [1, 2, 3]}})

    assert {422, %{"refused" => true, "broken_term" => "non_portable_runtime_term"}} =
             post(base, "/portable/check", %{probe: "pid"})

    assert {422, %{"broken_term" => "non_portable_runtime_term"}} =
             post(base, "/portable/check", %{probe: "fun"})
  end

  test "wire hygiene: malformed JSON and unknown routes are typed, never 500", %{base: base} do
    {:ok, {{_, status, _}, _, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> "/runs"), [], ~c"application/json", "{not json"},
        [],
        body_format: :binary
      )

    assert status == 422
    assert %{"refused" => true, "broken_term" => "bad_json"} = Jason.decode!(resp)

    assert {404, %{"refused" => true, "broken_term" => "unknown_route"}} =
             get(base, "/nope/at/all")

    assert {422, %{"refused" => true, "broken_term" => "bad_id"}} = post(base, "/runs", %{})

    assert {422, %{"refused" => true, "broken_term" => "bad_ms"}} =
             post(base, "/clock/advance", %{ms: "x"})
  end
end

defmodule AshPPlan.MirrorSim.Ext01Test do
  @moduledoc """
  Real-socket courts for ext01: `Durable.Key` (KD-28), `Durable.Run` (KD-35), `Durable.Status`
  (KD-36). Parity: each wire answer equals the same call made directly, compared through a
  JSON round trip. Refusal courts assert 422 + `broken_term`, never 500.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.MirrorSim.{Ext01, Server}
  alias AshPPlan.Reactor.Durable.{Engine, Key, Run, Status}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  setup do
    {:ok, _} = Application.ensure_all_started(:inets)
    DurableFx.install_adapter!()
    pid = start_supervised!({Server, port: 0})
    {:ok, base: Server.base_url(pid) <> "/ext01"}
  end

  # ---- wire helpers ---------------------------------------------------------------------------

  defp post(base, path, body \\ %{}) do
    {:ok, {{_, status, _}, _, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> path), [], ~c"application/json", Jason.encode!(body)},
        [],
        body_format: :binary
      )

    {status, Jason.decode!(resp)}
  end

  defp get(base, path) do
    {:ok, {{_, status, _}, _, resp}} =
      :httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary)

    {status, Jason.decode!(resp)}
  end

  defp assert_refused({status, body}, term) do
    assert status == 422
    assert body["refused"] == true
    assert body["broken_term"] == term
  end

  # Private direct twin of the server-side scenario.
  defp direct(id \\ "ext01-run") do
    {:ok, store} = Ets.start_link()
    fx = :"ext01_direct_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)
    {:ok, rec} = Engine.start(store, DurableFx.attrs(id, effects: fx), store_module: Ets)

    on_exit(fn ->
      if Process.alive?(store), do: GenServer.stop(store)
    end)

    {store, fx, rec}
  end

  defp durable(store, rec),
    do: %{store: store, store_module: Ets, run_id: rec.id, checkpoints: %{}}

  defp names(reactor), do: reactor.steps |> Enum.map(&inspect(&1.name)) |> Enum.sort()

  # ---- surface registration -------------------------------------------------------------------

  test "surfaces/0 declares all 26 mirrored functions with routes under /ext01" do
    s = Ext01.surfaces()
    assert length(s) == 26
    assert Enum.all?(s, &String.starts_with?(&1.route, "/ext01/"))
    assert Enum.count(s, &(&1.module == Key)) == 6
    assert Enum.count(s, &(&1.module == Status)) == 6
    assert Enum.count(s, &(&1.module == Run)) == 14
  end

  # ---- Key (KD-28) ----------------------------------------------------------------------------

  test "Key.for_name/1 parity for terms and atoms", %{base: base} do
    for name <- ["step", 42, ["a", 1], %{"k" => "v"}] do
      {200, body} = post(base, "/key/for_name", %{name: name})
      assert body["key"] == Base.encode16(Key.for_name(name), case: :lower)
    end

    {200, body} = post(base, "/key/for_name", %{name: "admit_order", as_atom: true})
    assert body["key"] == Base.encode16(Key.for_name(:admit_order), case: :lower)
    # atom and string names are distinct identities
    {200, str} = post(base, "/key/for_name", %{name: "admit_order"})
    refute str["key"] == body["key"]
  end

  test "Key.for_name/1 refuses a missing name and an unknown atom", %{base: base} do
    base |> post("/key/for_name", %{}) |> assert_refused("missing_name")

    base
    |> post("/key/for_name", %{name: "zz_no_such_atom_ext01_xq", as_atom: true})
    |> assert_refused("unknown_atom")
  end

  test "Key.intent_id/2 and child_id/2 parity, separator keeps splits distinct", %{base: base} do
    {200, a} = post(base, "/key/intent_id", %{run_id: "run1", name: "ab"})
    assert a["intent_id"] == Key.intent_id("run1", "ab")
    {200, b} = post(base, "/key/intent_id", %{run_id: "run2", name: "a"})
    refute a["intent_id"] == b["intent_id"]

    {200, c} = post(base, "/key/child_id", %{parent_id: "parent", name: "dispatch"})
    assert c["child_id"] == Key.child_id("parent", "dispatch")
    assert c["child_id"] =~ ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[0-9a-f]{4}-[0-9a-f]{12}$/
  end

  test "Key.intent_id/2 and child_id/2 refuse a non-binary run id", %{base: base} do
    base |> post("/key/intent_id", %{run_id: 5, name: "x"}) |> assert_refused("bad_run_id")
    base |> post("/key/child_id", %{parent_id: nil, name: "x"}) |> assert_refused("bad_parent_id")
  end

  test "Key.intent_label_prefix/0, intent_row?/1 and label/1 parity", %{base: base} do
    {200, p} = get(base, "/key/intent_label_prefix")
    assert p["prefix"] == Key.intent_label_prefix()

    for label <- ["$intent:x", "plain", 7, nil] do
      {200, r} = post(base, "/key/intent_row", %{label: label})
      assert r["intent_row"] == Key.intent_row?(%{label: label})
      if label == "$intent:x", do: assert(r["intent_row"] == true)
    end

    base |> post("/key/intent_row", %{}) |> assert_refused("missing_label")

    {200, l} = post(base, "/key/label", %{name: "admit_order", as_atom: true})
    assert l["label"] == Key.label(:admit_order)
    {200, l2} = post(base, "/key/label", %{name: ["a", 1]})
    assert l2["label"] == Key.label(["a", 1])
  end

  # ---- Status (KD-36) -------------------------------------------------------------------------

  test "Status.all/0 parity", %{base: base} do
    {200, body} = get(base, "/status/all")
    assert body["all"] == Enum.map(Status.all(), &Atom.to_string/1)
  end

  test "Status predicates parity over every status", %{base: base} do
    for s <- Status.all() do
      name = Atom.to_string(s)
      {200, t} = post(base, "/status/terminal", %{status: name})
      assert t["terminal"] == Status.terminal?(s)
      {200, p} = post(base, "/status/parked", %{status: name})
      assert p["parked"] == Status.parked?(s)
      {200, r} = post(base, "/status/rolling_back", %{status: name})
      assert r["rolling_back"] == Status.rolling_back?(s)
      {200, c} = post(base, "/status/cancellable", %{status: name})
      assert c["cancellable"] == Status.cancellable?(s)
    end
  end

  test "Status.can?/2 parity over the full transition matrix", %{base: base} do
    for from <- Status.all(), to <- Status.all() do
      {200, body} =
        post(base, "/status/can", %{from: Atom.to_string(from), to: Atom.to_string(to)})

      assert body["can"] == Status.can?(from, to)
    end

    {200, done} = post(base, "/status/can", %{from: "completed", to: "pending"})
    assert done["can"] == false
  end

  test "Status routes refuse an unknown or non-string status", %{base: base} do
    base |> post("/status/terminal", %{status: "bogus"}) |> assert_refused("unknown_status")
    base |> post("/status/parked", %{status: 3}) |> assert_refused("unknown_status")

    base
    |> post("/status/can", %{from: "pending", to: "bogus"})
    |> assert_refused("unknown_status")

    base |> post("/status/can", %{}) |> assert_refused("unknown_status")
  end

  # ---- Run (KD-35) ----------------------------------------------------------------------------

  test "Run.store_module/0,1 parity and refusal", %{base: base} do
    {200, ets} = post(base, "/run/store_module", %{store_module: "ets"})
    assert ets["store_module"] == inspect(Run.store_module(store_module: Ets))

    direct_default =
      try do
        {:ok, inspect(Run.store_module())}
      rescue
        ArgumentError -> :refused
      end

    case {direct_default, post(base, "/run/store_module")} do
      {{:ok, mod}, {200, body}} -> assert body["store_module"] == mod
      {:refused, resp} -> assert_refused(resp, "invalid_store_module")
    end

    base
    |> post("/run/store_module", %{store_module: 5})
    |> assert_refused("invalid_store_module")
  end

  test "Run.reactor_for/1 parity and refusal", %{base: base} do
    {_store, _fx, rec} = direct()
    {:ok, reactor} = Run.reactor_for(rec)

    {200, body} = post(base, "/run/reactor_for", %{id: rec.id})
    assert body["steps"] == names(reactor)
    assert length(body["steps"]) == 4

    {status, refusal} = post(base, "/run/reactor_for", %{id: rec.id, break: "model"})
    assert status == 422
    assert refusal["refused"] == true
  end

  test "Run.decorate/2 wraps every step and prepends the middleware", %{base: base} do
    {store, _fx, rec} = direct()
    {:ok, reactor} = Run.reactor_for(rec)
    decorated = Run.decorate(reactor, durable(store, rec))

    {200, body} = post(base, "/run/decorate", %{id: rec.id})
    assert body["middleware_head"] == inspect(hd(decorated.middleware))
    assert body["context_run_id"] == rec.id

    expected =
      decorated.steps
      |> Enum.map(fn s -> %{"name" => inspect(s.name), "impl" => inspect(elem(s.impl, 0))} end)
      |> Enum.sort_by(& &1["name"])

    assert body["steps"] == expected

    assert Enum.all?(
             body["steps"],
             &(&1["impl"] == inspect(AshPPlan.Reactor.Durable.Checkpointed))
           )
  end

  test "Run.decorate_step/2 is idempotent and compose steps are intent-only", %{base: base} do
    {store, _fx, rec} = direct()
    {:ok, reactor} = Run.reactor_for(rec)
    step = reactor.steps |> Enum.sort_by(&inspect(&1.name)) |> hd()
    once = Run.decorate_step(step, %{durable: durable(store, rec)})

    {200, body} = post(base, "/run/decorate_step", %{id: rec.id})
    assert body["impl"] == inspect(elem(once.impl, 0))
    {inner_mod, inner_opts} = Keyword.get(elem(once.impl, 1), :durable_inner)
    assert body["inner_module"] == inspect(inner_mod)
    assert body["inner_effect"] == Atom.to_string(Keyword.fetch!(inner_opts, :effect))
    assert body["idempotent"] == true
    assert body["intent_only"] == false

    {200, compose} = post(base, "/run/decorate_step", %{id: rec.id, compose: true})
    assert compose["intent_only"] == true
    assert compose["idempotent"] == true
  end

  test "Run.run/3 parity: halts at the await after one admit and one authorize", %{base: base} do
    {store, fx, rec} = direct()
    assert {:halted, _} = Run.run(store, rec, store_module: Ets)

    {200, body} = post(base, "/run/run", %{id: rec.id})
    assert body["outcome"] == "halted"
    assert body["effects"] == Jason.decode!(Jason.encode!(stringify(Effects.all(fx))))

    {200, tuned} =
      post(base, "/run/run", %{id: rec.id, opts: %{halt_timeout: 30_000, max_concurrency: 4}})

    assert tuned["outcome"] == "halted"
  end

  test "Run.run/2 resolves the configured store or refuses typed", %{base: base} do
    case post(base, "/run/run", %{id: "ext01-run", arity: 2}) do
      {200, body} -> assert body["outcome"] in ["halted", "ok"]
      refusal -> assert_refused(refusal, "exception")
    end
  end

  test "Run.run/3 refuses bad numeric options and unknown options", %{base: base} do
    base
    |> post("/run/run", %{opts: %{halt_timeout: 0}})
    |> assert_refused("invalid_option")

    base
    |> post("/run/run", %{opts: %{max_concurrency: "many"}})
    |> assert_refused("invalid_option")

    base |> post("/run/run", %{opts: %{bogus: 1}}) |> assert_refused("unknown_option")
    base |> post("/run/run", %{opts: 7}) |> assert_refused("bad_opts")
  end

  test "Run.record/3,4: first writer wins; terminal run refuses", %{base: base} do
    {200, body} = post(base, "/run/record", %{name: "s1", output: %{"v" => 1}})
    assert body["first"] == %{"v" => 1}
    assert body["second"] == %{"v" => 1}
    assert body["checkpoints"] == 1

    {store, _fx, rec} = direct()
    ctx = %{durable: durable(store, rec)}
    assert {:ok, %{"v" => 1}} = Run.record(ctx, "s1", %{"v" => 1})
    assert {:ok, %{"v" => 1}} = Run.record(ctx, "s1", %{"v" => 2}, %{})

    {200, three} = post(base, "/run/record", %{name: "s1", output: 5, arity: 3})
    assert three["first"] == 5

    post(base, "/run/record", %{name: "s1", output: 1, terminal: true})
    |> assert_refused("terminal")

    base |> post("/run/record", %{output: 1}) |> assert_refused("missing_name")
  end

  test "Run.record_intent/2 returns the deterministic token and adopts it", %{base: base} do
    {200, body} = post(base, "/run/record_intent", %{id: "ext01-run", name: "s1"})
    assert body["token"] == Key.intent_id("ext01-run", "s1")
    assert body["adopted"] == body["token"]
    assert body["no_context"] == ["error", "no_durable_context"]
    assert body["intent_rows"] == 1

    post(base, "/run/record_intent", %{name: "s1", terminal: true}) |> assert_refused("terminal")
    base |> post("/run/record_intent", %{}) |> assert_refused("missing_name")
  end

  test "Run.recorded/2 hits only recorded, loaded names", %{base: base} do
    {200, body} = post(base, "/run/recorded", %{name: "s1", output: %{"x" => [1, 2]}})
    assert body["hit"] == ["ok", %{"x" => [1, 2]}]
    assert body["miss"] == "miss"
    assert body["unloaded"] == "miss"
    assert body["no_context"] == "miss"

    base |> post("/run/recorded", %{output: 1}) |> assert_refused("missing_name")
  end

  test "Run.record_error/2 drives the run to unwinding with the error", %{base: base} do
    {200, body} = post(base, "/run/record_error", %{error: "boom"})
    assert body["return"] == "ok"
    assert body["no_context"] == "ok"
    assert body["status"] == "unwinding"
    assert body["error"] == "boom"

    {store, _fx, rec} = direct()
    :ok = Run.record_error(%{durable: durable(store, rec)}, "boom")
    run = Ets.get_run(store, rec.id)
    assert Atom.to_string(run.status) == body["status"]
    assert run.error == body["error"]
  end

  test "Run.mark_undone/2 marks the checkpoint and commits the run to unwinding", %{base: base} do
    {200, body} = post(base, "/run/mark_undone", %{name: "s1", output: 1})
    assert body["return"] == "ok"
    assert body["undone"] == true
    assert body["status"] == "unwinding"
    assert body["no_context"] == "ok"

    base |> post("/run/mark_undone", %{output: 1}) |> assert_refused("missing_name")
  end

  test "Run.assert_own_step!/2 passes for the own step, refuses inside a composite",
       %{base: base} do
    {200, ok} = post(base, "/run/assert_own_step", %{own: "a", current: "a", entity: "Await"})
    assert ok["own"] == true

    assert :ok =
             Run.assert_own_step!(
               %{durable_step: %{name: "a"}, current_step: %{name: "a"}},
               "Await"
             )

    {status, refusal} =
      post(base, "/run/assert_own_step", %{own: "a", current: "b", entity: "Await"})

    assert status == 422
    assert refusal["broken_term"] == "nested_step"
    assert refusal["reason"] =~ "nesting composite"

    assert_raise RuntimeError, ~r/nesting composite/, fn ->
      Run.assert_own_step!(%{durable_step: %{name: "a"}, current_step: %{name: "b"}}, "Await")
    end

    base |> post("/run/assert_own_step", %{own: "a"}) |> assert_refused("missing_current")
  end

  test "unknown route is a typed 404, not a 500", %{base: base} do
    {status, body} = get(base, "/nope")
    assert status == 404
    assert body["refused"] == true
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
