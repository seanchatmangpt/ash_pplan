defmodule AshPPlan.MirrorSim.Ext08Test do
  @moduledoc """
  Wire courts for `AshPPlan.MirrorSim.Ext08` (KD-05, KD-49..KD-54): real Bandit listener, real
  :httpc client, real AshPPlan modules. Parity = response equals the direct call on the same
  inputs (Jason round trip); tamper courts = tampered chain/receipt refused with a typed term.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.MirrorSim.{Ext08, Server}
  alias AshPPlan.Standing
  alias AshPPlan.Standing.{Cached, Chain, PortableProjection, SjBridge}
  alias AshPPlan.Standing.Receipt

  @commands [%{"cmd" => "mix test", "cwd" => ".", "exit" => 0}]

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    {:ok, base: Server.base_url(pid)}
  end

  defp call(method, base, path, body \\ nil) do
    url = String.to_charlist(base <> path)

    req =
      case method do
        :get -> {url, []}
        :post -> {url, [], ~c"application/json", Jason.encode!(body || %{})}
      end

    {:ok, {{_, status, _}, _h, resp}} = :httpc.request(method, req, [], body_format: :binary)
    {status, Jason.decode!(resp)}
  end

  defp get(base, path), do: call(:get, base, path)
  defp post(base, path, body), do: call(:post, base, path, body)

  defp roundtrip(term), do: term |> Jason.encode!() |> Jason.decode!()

  defp run!(scenario) do
    {:ok, run} = Ext08.scenario_run(scenario)
    run
  end

  defp refused(base, path, body, term) do
    {422, resp} = post(base, path, body)
    assert %{"refused" => true, "broken_term" => ^term} = resp
    resp
  end

  # ---- chain ----

  test "chain constants parity", %{base: base} do
    {200, r} = get(base, "/ext08/chain/constants")
    assert r == %{"algorithm" => Chain.algorithm(), "genesis" => Chain.genesis()}
  end

  test "chain digest parity and typed refusal", %{base: base} do
    {200, r} = post(base, "/ext08/chain/digest", %{"text" => "abc"})
    assert r["digest"] == Chain.digest("abc")
    refused(base, "/ext08/chain/digest", %{"text" => 5}, "chain_malformed")
  end

  test "chain canonical parity, LF and missing-field refusals", %{base: base} do
    entry = %{
      "entry_id" => "p:e1",
      "parent_hash" => Chain.genesis(),
      "phase" => "pending",
      "standing" => "UNKNOWN",
      "subject" => "s",
      "action" => "a",
      "pending_ref" => "",
      "seal" => false
    }

    direct = Map.new(entry, fn {k, v} -> {String.to_atom(k), v} end)
    {200, r} = post(base, "/ext08/chain/canonical", %{"entry" => entry})
    assert r["canonical"] == Chain.canonical(direct)
    assert r["hash"] == Chain.digest(Chain.canonical(direct))

    refused(
      base,
      "/ext08/chain/canonical",
      %{"entry" => %{entry | "action" => "a\nb"}},
      "chain_malformed_entry"
    )

    refused(
      base,
      "/ext08/chain/canonical",
      %{"entry" => Map.delete(entry, "subject")},
      "chain_malformed_entry"
    )
  end

  defp ops_full do
    [
      %{"op" => "pending", "id" => "p1", "subject" => "s", "action" => "build"},
      %{
        "op" => "outcome",
        "id" => "o1",
        "standing" => "ALIVE",
        "subject" => "s",
        "action" => "build"
      },
      %{"op" => "seal", "id" => "seal", "standing" => "ALIVE", "subject" => "s"}
    ]
  end

  test "chain ops parity with direct append_pending/append_outcome/seal", %{base: base} do
    {:ok, c1} = Chain.append_pending([], "p1", "s", "build")
    {:ok, c2} = Chain.append_outcome(c1, "o1", "ALIVE", "s", "build")
    {:ok, c3} = Chain.seal(c2, "seal", "ALIVE", "s")

    {200, r} = post(base, "/ext08/chain/ops", %{"ops" => ops_full()})
    assert r["entries"] == roundtrip(c3)
    assert r["sealed"] == Chain.sealed?(c3) and r["sealed"] == true
    assert r["unpaired"] == [] and r["head"] == Chain.head(c3) and r["verified"] == true

    {200, open} = post(base, "/ext08/chain/ops", %{"ops" => Enum.take(ops_full(), 1)})
    assert open["unpaired"] == Chain.unpaired(c1) and open["unpaired"] == ["p1"]
    assert open["sealed"] == false
  end

  test "chain ops refusals are typed and mirror the lib error atoms", %{base: base} do
    [pending, outcome, seal] = ops_full()

    refused(base, "/ext08/chain/ops", %{"ops" => [pending, seal]}, "chain_unpaired_pending")
    refused(base, "/ext08/chain/ops", %{"ops" => [outcome]}, "chain_outcome_without_pending")

    refused(
      base,
      "/ext08/chain/ops",
      %{"ops" => [pending, outcome, seal, pending]},
      "chain_sealed"
    )

    refused(
      base,
      "/ext08/chain/ops",
      %{"ops" => [pending, seal, seal]},
      "chain_unpaired_pending"
    )

    refused(
      base,
      "/ext08/chain/ops",
      %{"ops" => [pending, %{outcome | "standing" => "NOPE"}]},
      "chain_bad_phase_or_standing"
    )

    refused(base, "/ext08/chain/ops", %{"ops" => [%{"op" => "zap"}]}, "chain_malformed")
  end

  test "tampered chain is refused chain_broken; untampered control verifies", %{base: base} do
    {200, %{"verified" => true}} = post(base, "/ext08/chain/ops", %{"ops" => ops_full()})

    for {i, field, value} <- [
          {1, "standing", "REFUSED"},
          {0, "subject", "evil"},
          {2, "action", "other"},
          {1, "pending_ref", "deadbeef"},
          {0, "parent_hash", "ff"}
        ] do
      refused(
        base,
        "/ext08/chain/ops",
        %{"ops" => ops_full(), "tamper" => %{"index" => i, "field" => field, "value" => value}},
        "chain_broken"
      )
    end

    refused(
      base,
      "/ext08/chain/ops",
      %{"ops" => ops_full(), "tamper" => %{"index" => 99, "field" => "subject", "value" => "x"}},
      "chain_malformed"
    )
  end

  # ---- cached ----

  test "cached max_entries parity", %{base: base} do
    {200, r} = get(base, "/ext08/cached/max_entries")
    assert r["max_entries"] == Cached.max_entries()
  end

  test "cached identity parity, sensitivity, refusal", %{base: base} do
    opts = %{"replay_commands" => @commands}
    direct_opts = [replay_commands: [%{cmd: "mix test", cwd: ".", exit: 0}]]
    s = %{"run_id" => "ext08-id-1"}

    {200, r} = post(base, "/ext08/cached/identity", %{"scenario" => s, "opts" => opts})
    assert r["identity"] == Base.encode16(Cached.identity(run!(s), direct_opts), case: :lower)
    assert r["bytes"] == 32

    {200, other} =
      post(base, "/ext08/cached/identity", %{
        "scenario" => %{"run_id" => "ext08-id-2"},
        "opts" => opts
      })

    assert other["identity"] != r["identity"]

    {200, swapped} =
      post(base, "/ext08/cached/identity", %{
        "scenario" => %{"run_id" => "ext08-id-1", "selection" => "swapped"},
        "opts" => opts
      })

    assert swapped["identity"] != r["identity"]

    refused(base, "/ext08/cached/identity", %{"scenario" => "nope"}, "malformed_scenario")
  end

  test "cached get_or_compute computes once then hits", %{base: base} do
    s = %{"run_id" => "ext08-goc-#{System.unique_integer([:positive])}"}
    {200, r} = post(base, "/ext08/cached/get_or_compute", %{"scenario" => s, "value" => "v1"})
    assert r["first_computed"] == true
    assert r["second_computed"] == false
    assert r["first"] == r["second"]
    assert r["first"] == %{"echo" => "v1"} or r["first"] == ["ok", %{"echo" => "v1"}]

    # hit survives a different echo value: the cached result of the first call is returned
    {200, again} = post(base, "/ext08/cached/get_or_compute", %{"scenario" => s, "value" => "v2"})
    assert again["first_computed"] == false
    assert again["first"] == r["first"]
    assert Cached.size() >= 1

    refused(base, "/ext08/cached/get_or_compute", %{"scenario" => 3}, "malformed_scenario")
  end

  # ---- projection ----

  test "projection constants parity", %{base: base} do
    {200, r} = get(base, "/ext08/projection/constants")
    assert r["direct_standings"] == PortableProjection.direct_standings()
    assert r["ggen_schema"] == PortableProjection.ggen_schema()
    assert r["no_counterpart_standings"] == PortableProjection.no_counterpart_standings()
  end

  # ---- receipt ----

  test "receipt safe_ceilings and layer_term parity", %{base: base} do
    {200, r} = get(base, "/ext08/receipt/safe_ceilings")
    assert r["safe_ceilings"] == Receipt.safe_ceilings()

    for layer <- Enum.map(Standing.layers(), &Atom.to_string/1) do
      {200, t} = post(base, "/ext08/receipt/layer_term", %{"layer" => layer})
      assert t["broken_term"] == Receipt.layer_term(layer)
    end

    refused(base, "/ext08/receipt/layer_term", %{"layer" => "bogus"}, "R_unknown_layer")
  end

  defp real_receipt_map do
    {:ok, r} =
      Standing.receipt(run!(%{"run_id" => "ext08-rcpt"}),
        replay_commands: [%{cmd: "mix test", cwd: ".", exit: 0}]
      )

    r |> Receipt.to_map() |> roundtrip()
  end

  test "receipt new parity with direct Receipt.new/to_map", %{base: base} do
    m = real_receipt_map()
    {200, r} = post(base, "/ext08/receipt/new", %{"attrs" => m, "strict" => true})
    assert r["valid"] == true
    assert r["receipt"] == roundtrip(Receipt.to_map(Receipt.new(m)))
    assert r["receipt"] == m
  end

  test "tampered receipts are refused with their R_* broken term", %{base: base} do
    m = real_receipt_map()

    do_ceiling = put_in(m, ["authority", "ceiling"], "DO")

    refused(
      base,
      "/ext08/receipt/new",
      %{"attrs" => do_ceiling, "strict" => true},
      "R_missing_authority"
    )

    no_identity = Map.delete(m, "identity")

    refused(
      base,
      "/ext08/receipt/new",
      %{"attrs" => no_identity, "strict" => true},
      "R_missing_identity"
    )

    no_replay = put_in(m, ["replay", "commands"], [])

    refused(
      base,
      "/ext08/receipt/new",
      %{"attrs" => no_replay, "strict" => true},
      "R_missing_replay"
    )

    bad_standing = put_in(m, ["standing", "value"], "GOLDEN")

    refused(
      base,
      "/ext08/receipt/new",
      %{"attrs" => bad_standing, "strict" => true},
      "R_missing_standing"
    )

    # non-strict reports the same defect as data, not a refusal
    {200, lax} = post(base, "/ext08/receipt/new", %{"attrs" => do_ceiling})
    assert lax["valid"] == false

    refused(base, "/ext08/receipt/new", %{"attrs" => "nope"}, "malformed_receipt")
  end

  # ---- sj bridge ----

  test "sj constants and terminal? parity", %{base: base} do
    {200, r} = get(base, "/ext08/sj/constants")
    assert r["statuses"] == SjBridge.statuses()
    assert r["terminal_outcomes"] == SjBridge.terminal_outcomes()

    for s <- SjBridge.statuses() do
      {200, t} = post(base, "/ext08/sj/terminal", %{"status" => s})
      assert t["terminal"] == SjBridge.terminal?(s)
    end

    {200, %{"terminal" => true}} = post(base, "/ext08/sj/terminal", %{"status" => "BLOCKED"})
  end

  test "sj map/2 parity and typed refusals", %{base: base} do
    for v <- [
          "ALIVE",
          "BLOCKED",
          "UNKNOWN",
          "REFUSED(plan_correct)",
          "REFUSED(plan_correct, execution_correct)"
        ] do
      {:ok, direct} = SjBridge.map(v, [])
      {200, r} = post(base, "/ext08/sj/map", %{"value" => v})
      assert r == roundtrip(direct)
    end

    refused(base, "/ext08/sj/map", %{"value" => "NOPE"}, "sj_unknown_status")
    refused(base, "/ext08/sj/map", %{"value" => "REFUSED"}, "sj_refused_requires_layers")
    refused(base, "/ext08/sj/map", %{"value" => "REFUSED(bogus)"}, "sj_unknown_layer")
    refused(base, "/ext08/sj/map", %{"value" => 7}, "sj_bad_value")
    refused(base, "/ext08/sj/map", %{"value" => "ALIVE", "scenario" => "x"}, "malformed_scenario")
  end

  test "sj map/3 mirrors the direct ladder-derived outcome", %{base: base} do
    s = %{"run_id" => "ext08-sj3"}
    direct_opts = [replay_commands: [%{cmd: "mix test", cwd: ".", exit: 0}]]
    direct = SjBridge.map("ALIVE", run!(s), direct_opts)

    {status, r} =
      post(base, "/ext08/sj/map", %{
        "value" => "ALIVE",
        "scenario" => s,
        "opts" => %{"replay_commands" => @commands}
      })

    case direct do
      {:ok, m} ->
        assert status == 200
        assert r["rung"] == Atom.to_string(m.rung)
        assert r["index"] == m.index
        assert r["status"] == "ALIVE"
        assert r["standing"]["derived_from"] == m.standing.derived_from

      {:error, _} ->
        assert status == 422
        assert r["refused"] == true
    end
  end

  # ---- standing.plan_correct/2 ----

  test "plan_correct/2 parity for lawful and swapped selections", %{base: base} do
    verdict = fn v ->
      if v == :ok, do: "ok", else: %{"error" => inspect(elem(v, 1), limit: 20)}
    end

    for s <- [%{"run_id" => "x"}, %{"run_id" => "x", "selection" => "swapped"}] do
      run = run!(s)
      direct = Standing.plan_correct(run.events, %{model: run.model, selection: run.selection})
      {200, r} = post(base, "/ext08/standing/plan_correct", %{"scenario" => s})
      assert r["verdict"] == verdict.(direct)
    end

    {200, good} = post(base, "/ext08/standing/plan_correct", %{"scenario" => %{"run_id" => "x"}})
    assert good["verdict"] == "ok"

    {200, bad} =
      post(base, "/ext08/standing/plan_correct", %{"scenario" => %{"selection" => "swapped"}})

    assert bad["verdict"] != "ok"

    refused(
      base,
      "/ext08/standing/plan_correct",
      %{"scenario" => %{"run_id" => 5}},
      "malformed_scenario"
    )
  end

  # ---- execution receipt run_identifier/1 ----

  test "run_identifier/1 parity across value kinds and typed refusal", %{base: base} do
    for v <- ["abc", 5, true, nil, %{"a" => 1}, [1, 2], 1.5] do
      {200, r} = post(base, "/ext08/execution_receipt/run_identifier", %{"run_id" => v})
      assert r["run_identifier"] == ExecutionReceipt.run_identifier(v)
    end

    refused(base, "/ext08/execution_receipt/run_identifier", %{}, "missing_run_id")
  end

  # ---- surface declaration ----

  test "surfaces/0 declares all 25 KD functions and each is a real export" do
    s = Ext08.surfaces()
    assert length(s) == 25
    assert length(Enum.uniq_by(s, &{&1.module, &1.fun, &1.arity})) == 25

    for %{module: m, fun: f, arity: a, route: "/ext08/" <> _} <- s do
      assert Code.ensure_loaded?(m)
      assert function_exported?(m, f, a), "#{inspect(m)}.#{f}/#{a} not exported"
    end
  end

  test "unknown ext08 route is a typed 404", %{base: base} do
    {404, r} = get(base, "/ext08/nope")
    assert %{"refused" => true, "broken_term" => "unknown_route"} = r
  end
end
