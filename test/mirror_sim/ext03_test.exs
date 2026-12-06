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

    assert body["reason"]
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

      assert is_list(body["reason"])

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
