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
    end

    {200, yes} = post(base, "/key/intent_row", %{label: "$intent:x"})
    assert yes["intent_row"] == true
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
