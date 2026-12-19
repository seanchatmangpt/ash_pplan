defmodule AshPPlan.MirrorSim.ServerTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.MirrorSim.Server

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid), pid: pid}
  end

  defp get(base, path, headers \\ []) do
    {:ok, {{_, status, _}, _h, body}} =
      :httpc.request(:get, {String.to_charlist(base <> path), headers}, [], body_format: :binary)

    {status, body}
  end

  defp post(base, path, body) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> path), [], ~c"application/json", body},
        [],
        body_format: :binary
      )

    {status, resp}
  end

  test "boots on an ephemeral real port", %{pid: pid} do
    assert Server.port(pid) > 0
    assert Server.base_url(pid) =~ ~r{^http://127\.0\.0\.1:\d+$}
  end

  test "health 200", %{base: base} do
    {200, body} = get(base, "/health")
    assert %{"status" => "ok"} = Jason.decode!(body)
  end

  test "two-probe identity: unauth /api/health is 401 with bearer message", %{base: base} do
    {401, body} = get(base, "/api/health")
    assert body =~ "missing or invalid Bearer token"
  end

  test "surfaces lists mounted and unmounted areas", %{base: base} do
    {200, body} = get(base, "/surfaces")
    decoded = Jason.decode!(body)
    areas = Enum.map(decoded["mounted"] ++ decoded["unmounted"], & &1["area"])
    assert length(areas) == map_size(AshPPlan.MirrorSim.Router.areas())
    assert "dsl" in areas and "coverage" in areas
  end

  test "unknown route is typed 404", %{base: base} do
    {404, body} = get(base, "/nope/at/all")
    assert %{"refused" => true, "broken_term" => "unknown_route"} = Jason.decode!(body)
  end

  test "known but unmounted area is typed 404 refusal or mounted area answers", %{base: base} do
    {status, body} = get(base, "/capability/__no_such_route__")
    assert status in [404, 422]
    assert %{"refused" => true} = Jason.decode!(body)
  end

  test "malformed JSON never 500, typed 400", %{base: base} do
    {status, body} = post(base, "/dsl/anything", "{not json")
    assert status == 400
    assert %{"refused" => true, "broken_term" => "malformed_json"} = Jason.decode!(body)
  end

  test "non-map JSON body on unknown area is typed, not 500", %{base: base} do
    {status, body} = post(base, "/zzz/x", "[1,2,3]")
    assert status == 404
    assert %{"refused" => true} = Jason.decode!(body)
  end

  test "typed 422 helper shape" do
    r = AshPPlan.MirrorSim.Json.refusal(:x, "why")
    assert r == %{"refused" => true, "broken_term" => "x", "reason" => "why"}
  end
end

defmodule AshPPlan.MirrorSim.TLATest do
  @moduledoc """
  Wire courts for the `/tla/*` mirror-sim area. Every request goes over the real listening
  socket (`:httpc` against Bandit); every response is compared with the direct call of the
  real module. No doubles.

  External checkers (tla-rs, TLC) are optional: the `/native` and `/tlc` routes must answer
  either 503 `unavailable` (checker absent) or a real verdict (present); the flip courts that
  need a real checker are tagged with a loud `[SKIP]` reason (never a fake pass) and become
  mandatory under `ASH_PPLAN_REQUIRE_TLA=1` / `ASH_PPLAN_REQUIRE_TLC=1`.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.FOND
  alias AshPPlan.FOND.TLA.{JSON, Manifest}
  alias AshPPlan.MirrorSim.Server
  alias AshPPlan.MirrorSim.TLA, as: Sim
  alias AshPPlan.Test.{FONDCorpus, FONDTLABench, NativeTLA, TLAReader, TLCCourt}

  @modes [:strong, :strong_cyclic]

  @native_skip (case NativeTLA.availability() do
                  :ok -> false
                  {:unavailable, why} -> "[SKIP] native tla-rs court unavailable: " <> why
                end)
  @tlc_skip (case TLCCourt.availability() do
               :ok -> false
               {:unavailable, why} -> "[SKIP] TLC court unavailable: " <> why
             end)

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, pid} = Server.start_link(port: 0)
    %{base: Server.base_url(pid)}
  end

  # -- wire helpers -----------------------------------------------------------

  defp post_raw(base, path, body) do
    url = String.to_charlist(String.trim_trailing(base, "/") <> path)

    {:ok, {{_, status, _}, _headers, resp}} =
      :httpc.request(:post, {url, [], ~c"application/json", body}, [], body_format: :binary)

    {status, resp}
  end

  defp post(base, path, map) do
    {status, resp} = post_raw(base, path, Jason.encode!(map))
    {status, Jason.decode!(resp)}
  end

  defp req(transitions, goals, policy, initial, mode, extra \\ %{}) do
    Map.merge(
      %{
        "transitions" => Sim.jsonable(transitions),
        "goals" => Sim.jsonable(goals),
        "policy" => Sim.jsonable(policy),
        "initial" => Sim.jsonable(initial),
        "mode" => Atom.to_string(mode)
      },
      extra
    )
  end

  defp direct(transitions, goals, policy, initial, mode) do
    {:ok, domain} = FOND.new(transitions, goals)
    {:ok, rendered} = FOND.to_tla(domain, policy, initial, mode)
    {domain, rendered}
  end

  defp elixir_verdict(domain, policy, initial, mode) do
    case FOND.validate_policy(domain, policy, initial, mode) do
      {:ok, _} -> "admitted"
      {:error, _} -> "refused"
    end
  end

  @retry {%{pending: %{attempt: [:pending, :succeeded]}, succeeded: %{}}, [:succeeded],
          %{pending: :attempt}, :pending}

  defp retry_req(mode, extra \\ %{}) do
    {t, g, p, i} = @retry
    req(t, g, p, i, mode, extra)
  end

  # -- surfaces ---------------------------------------------------------------

  test "surfaces/0 lists exported functions under /tla" do
    for %{module: mod, fun: fun, arity: arity, route: route} <- Sim.surfaces() do
      assert String.starts_with?(route, "/tla/"), route
      assert Code.ensure_loaded?(mod), inspect(mod)
      assert function_exported?(mod, fun, arity), "#{inspect(mod)}.#{fun}/#{arity}"
    end
  end

  # -- parity -----------------------------------------------------------------

  test "render/validate/read over the wire equal the direct calls on the whole corpus", %{
    base: base
  } do
    for {name, {t, g, p, i, expected}} <- FONDCorpus.cases(), mode <- @modes do
      {domain, rendered} = direct(t, g, p, i, mode)
      body = req(t, g, p, i, mode)

      assert {200, wire} = post(base, "/tla/render", body)
      assert wire["module"] == rendered.module, "#{name} #{mode}"
      assert wire["cfg"] == rendered.cfg
      assert wire["branches"] == rendered.branches
      assert wire["mode"] == Atom.to_string(mode)

      want = elixir_verdict(domain, p, i, mode)
      assert want == Atom.to_string(expected[mode]), "#{name} #{mode}"

      case post(base, "/tla/validate", body) do
        {200, v} ->
          assert v["verdict"] == "admitted"
          assert want == "admitted"

        {422, v} ->
          assert v["verdict"] == "refused"
          assert v["refused"] == true
          assert want == "refused"
      end

      assert {200, read} = post(base, "/tla/read", body)
      direct_read = TLAReader.check!(rendered)
      assert read["verdict"] == Atom.to_string(direct_read.verdict), "#{name} #{mode}"
      assert read["kind"] == Atom.to_string(direct_read.kind)
      assert read["verdict"] == want
    end
  end

  test "envelope round-trips over the wire and a tampered module is refused", %{base: base} do
    {_d, rendered} = direct(elem(@retry, 0), elem(@retry, 1), elem(@retry, 2), :pending, :strong)

    assert {200, env} = post(base, "/tla/envelope", retry_req(:strong))
    assert env == JSON.encode_map(rendered)

    assert {200, %{"decoded" => dec}} = post(base, "/tla/decode", %{"envelope" => env})
    assert dec["module"] == rendered.module
    assert dec["cfg"] == rendered.cfg
    assert dec["mode"] == "strong"

    tampered = Map.update!(env, "module", &(&1 <> "\n\\* tampered"))

    assert {422, ref} = post(base, "/tla/decode", %{"envelope" => tampered})
    assert ref["refused"] == true
    assert ref["broken_term"] == "manifest_mismatch"

    assert {422, ref} = post(base, "/tla/decode", %{"envelope" => %{"schema" => "nope"}})
    assert ref["broken_term"] == "invalid_tla_json"
    assert {422, ref} = post(base, "/tla/decode", %{})
    assert ref["broken_term"] == "invalid_tla_json"
  end

  test "manifest over the wire equals Manifest.from_rendered; suffix breaks matches?", %{
    base: base
  } do
    {_d, rendered} =
      direct(elem(@retry, 0), elem(@retry, 1), elem(@retry, 2), :pending, :strong_cyclic)

    assert {200, m} = post(base, "/tla/manifest", retry_req(:strong_cyclic))
    assert m == Sim.jsonable(Manifest.from_rendered(rendered))
    assert m["subject_sha512"] =~ ~r/\A[0-9a-f]{128}\z/

    assert {200, %{"matches" => true}} =
             post(base, "/tla/manifest/matches", retry_req(:strong_cyclic))

    assert {200, %{"matches" => false}} =
             post(
               base,
               "/tla/manifest/matches",
               retry_req(:strong_cyclic, %{"module_suffix" => "\n\\* drift"})
             )
  end

  # -- hardening --------------------------------------------------------------

  test "hardening: malformed and adversarial requests are typed refusals, never 500", %{
    base: base
  } do
    for name <- ["Next", "WF_x", "A_1", "B_1_2", "9bad", "has space", "EXTENDS", "Naturals"] do
      assert {422, r} = post(base, "/tla/render", retry_req(:strong, %{"module_name" => name}))
      assert r["broken_term"] == "invalid_tla_module_name", name
    end

    assert {200, ok} = post(base, "/tla/render", retry_req(:strong, %{"module_name" => "Okay_1"}))
    assert ok["module"] =~ "---- MODULE Okay_1 ----"

    assert {422, r} = post(base, "/tla/render", Map.put(retry_req(:strong), "initial", "ghost"))
    assert r["broken_term"] == "unknown_initial_state"

    assert {422, r} = post(base, "/tla/render", Map.put(retry_req(:strong), "mode", "weak"))
    assert r["broken_term"] == "invalid_mode"

    assert {422, r} = post(base, "/tla/render", %{"transitions" => 7, "initial" => "a"})
    assert r["broken_term"] == "invalid_transition_relation"

    assert {422, r} = post(base, "/tla/render", Map.put(retry_req(:strong), "initial", 5))
    assert r["broken_term"] == "invalid_name"

    # The router's body parser may refuse first (400 malformed_json) or the area handler (422).
    {status, raw} = post_raw(base, "/tla/render", "{not json")
    r = Jason.decode!(raw)
    assert status in [400, 422]
    assert r["refused"] == true
    assert r["broken_term"] in ["malformed_json", "invalid_json"]

    assert {422, r} =
             post_raw(base, "/tla/read", ~s({"module": "garbage line"}))
             |> then(fn {s, b} -> {s, Jason.decode!(b)} end)

    assert r["broken_term"] == "checker_exception"

    assert {404, r} = post(base, "/tla/nope", %{})
    assert r["broken_term"] == "unknown_tla_route"
  end

  test "hardening: state terms with comment delimiters and line breaks still render and check",
       %{base: base} do
    weird_a = :"a(*b"
    weird_b = :"c*)\nd\u2028e"

    t = %{weird_a => %{go: [weird_b]}, weird_b => %{}}
    {domain, rendered} = direct(t, [weird_b], %{weird_a => :go}, weird_a, :strong)

    body = req(t, [weird_b], %{weird_a => :go}, weird_a, :strong)
    assert {200, wire} = post(base, "/tla/render", body)
    assert wire["module"] == rendered.module

    assert {200, read} = post(base, "/tla/read", body)
    assert read["verdict"] == elixir_verdict(domain, %{weird_a => :go}, weird_a, :strong)
    assert read["verdict"] == "admitted"
  end

  # -- mutation: a court that cannot flip is FAIL -----------------------------

  test "mutation suite flips verdicts over the wire (both baselines)", %{base: base} do
    # Refused baseline (strong, retry cycle): dropping the property admits.
    assert {200, refused} = post(base, "/tla/mutate", retry_req(:strong))
    assert refused["baseline"] == %{"verdict" => "refused", "kind" => "liveness"}
    by_name = Map.new(refused["mutants"], &{&1["name"], &1})
    assert by_name["drop_goal_property"]["flipped"] == true
    assert by_name["drop_goal_property"]["result"]["verdict"] == "admitted"

    # Admitted baseline (strong_cyclic): structural mutants must be rejected by the reader.
    assert {200, admitted} = post(base, "/tla/mutate", retry_req(:strong_cyclic))
    assert admitted["baseline"] == %{"verdict" => "admitted", "kind" => "no_error"}
    by_name = Map.new(admitted["mutants"], &{&1["name"], &1})

    for name <- ["drop_first_branch", "undefined_next_action"] do
      assert by_name[name]["flipped"] == true, name
      assert by_name[name]["result"]["verdict"] == "error", name
    end

    assert length(admitted["mutants"]) == 5
    assert Enum.any?(admitted["mutants"] ++ refused["mutants"], & &1["flipped"])
  end

  test "spec-text mutation (fairness stripped) flips admitted -> refused liveness via /read",
       %{base: base} do
    assert {200, %{"module" => module, "cfg" => cfg}} =
             post(base, "/tla/render", retry_req(:strong_cyclic))

    assert {200, %{"verdict" => "admitted"}} =
             post(base, "/tla/read", %{"module" => module, "cfg" => cfg})

    mutated = strip_fairness(module)
    refute mutated == module

    assert {200, %{"verdict" => "refused", "kind" => "liveness"}} =
             post(base, "/tla/read", %{"module" => mutated, "cfg" => cfg})
  end

  if @native_skip do
    IO.puts(:stderr, "LOUD_SKIP: " <> @native_skip <> " (excluded via :external_oracle)")

    if System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
      IO.puts(:stderr, "LOUD_SKIP: refusing under ASH_PPLAN_LOUD_SKIP_STRICT=1 (exit 3)")
      System.halt(3)
    end

    @tag :external_oracle
  end

  test "spec-text mutation flips the real tla-rs verdict over the wire", %{base: base} do
    assert {200, %{"module" => module, "cfg" => cfg}} =
             post(base, "/tla/render", retry_req(:strong_cyclic))

    assert {200, %{"verdict" => "admitted"}} =
             post(base, "/tla/native", %{"module" => module, "cfg" => cfg})

    assert {200, %{"verdict" => "refused"}} =
             post(base, "/tla/native", %{"module" => strip_fairness(module), "cfg" => cfg})
  end

  if @tlc_skip do
    IO.puts(:stderr, "LOUD_SKIP: " <> @tlc_skip <> " (excluded via :external_oracle)")

    if System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
      IO.puts(:stderr, "LOUD_SKIP: refusing under ASH_PPLAN_LOUD_SKIP_STRICT=1 (exit 3)")
      System.halt(3)
    end

    @tag :external_oracle
  end

  test "spec-text mutation flips the real TLC verdict over the wire", %{base: base} do
    assert {200, %{"module" => module, "cfg" => cfg}} =
             post(base, "/tla/render", retry_req(:strong_cyclic))

    assert {200, %{"verdict" => "admitted"}} =
             post(base, "/tla/tlc", %{"module" => module, "cfg" => cfg})

    assert {200, %{"verdict" => "refused", "kind" => "liveness"}} =
             post(base, "/tla/tlc", %{"module" => strip_fairness(module), "cfg" => cfg})
  end

  test "checker routes report unavailable (503) or a real verdict, disjunctively", %{base: base} do
    body = retry_req(:strong_cyclic)

    for {route, avail} <- [
          {"/tla/native", NativeTLA.observe_availability()},
          {"/tla/tlc", TLCCourt.observe_availability()}
        ] do
      {status, resp} = post(base, route, body)

      case avail do
        :ok ->
          assert status == 200
          assert resp["verdict"] in ["admitted", "refused"]

        {:unavailable, reason} ->
          IO.puts("[SKIP-OBSERVED] #{route}: #{reason}")
          assert status == 503
          assert resp["unavailable"] == true
      end
    end
  end

  # -- bench ------------------------------------------------------------------

  test "bench route equals FONDTLABench on deterministic fields; size cap refuses", %{base: base} do
    for {family, mode} <- [
          {:retry_chain, :strong},
          {:retry_chain, :strong_cyclic},
          {:fanout, :strong}
        ] do
      direct = FONDTLABench.measure(family, 20, mode, 1)

      assert {200, wire} =
               post(base, "/tla/bench", %{
                 "family" => Atom.to_string(family),
                 "n" => 20,
                 "mode" => Atom.to_string(mode)
               })

      assert wire["states"] == direct.states
      assert wire["module_bytes"] == direct.module_bytes
      assert wire["verdict"] == Atom.to_string(direct.verdict)
      assert wire["reader_verdict"] == Atom.to_string(direct.reader_verdict)
    end

    direct = FONDTLABench.measure_projection(:terminal_chain, 5)
    assert {200, wire} = post(base, "/tla/bench", %{"family" => "terminal_chain", "n" => 5})
    assert wire["states"] == direct.states
    assert wire["verdict"] == Atom.to_string(direct.verdict)

    assert {422, r} = post(base, "/tla/bench", %{"family" => "retry_chain", "n" => 100_000})
    assert r["broken_term"] == "bench_size_out_of_range"
    assert {422, r} = post(base, "/tla/bench", %{"family" => "bogus", "n" => 5})
    assert r["broken_term"] == "unknown_bench_family"
  end

  defp strip_fairness(module) do
    Regex.replace(~r/^Fairness ==\n(?:  \/\\ SF_vars\(\w+\)\n)+/m, module, "Fairness == TRUE\n")
  end
end

defmodule AshPPlan.MirrorSim.WireTest do
  use ExUnit.Case, async: false

  alias AshPPlan.MirrorSim.{Server, Wire}
  alias AshPPlan.RuntimeContract.ExactSubject

  setup do
    {:ok, _} = Application.ensure_all_started(:inets)
    start_supervised!({Wire.Ledger, []})

    pid =
      start_supervised!(%{
        id: :wire_sim_server,
        start: {Server, :start_link, [[port: 0]]}
      })

    {:ok, base: String.trim_trailing(Server.base_url(pid), "/")}
  end

  defp request(:get, url, _body),
    do: :httpc.request(:get, {to_charlist(url), []}, [], body_format: :binary)

  defp request(:post, url, body),
    do:
      :httpc.request(:post, {to_charlist(url), [], ~c"application/json", body}, [],
        body_format: :binary
      )

  defp call(method, base, path, body \\ "") do
    {:ok, {{_, status, _}, _h, resp}} = request(method, base <> path, body)
    {status, Jason.decode(resp)}
  end

  defp post(base, path, term) when is_binary(term), do: call(:post, base, path, term)
  defp post(base, path, term), do: call(:post, base, path, Jason.encode!(term))

  defp state(base) do
    {200, {:ok, s}} = call(:get, base, "/wire/state")
    s
  end

  defp subject,
    do: %{
      "repo" => ExactSubject.identity().repo,
      "base" => ExactSubject.identity().base,
      "head" => ExactSubject.identity().head
    }

  defp valid(key),
    do: %{
      "subject" => subject(),
      "authority" => %{"action" => "CONSTRUCT", "policy" => "p"},
      "replay_key" => key,
      "action" => "CONSTRUCT",
      "result" => "ok"
    }

  defp assert_refused(res, term) do
    assert {422, {:ok, %{"refused" => true, "broken_term" => bt, "reason" => r}}} = res
    assert is_binary(r) and r != ""
    if term, do: assert(bt == term, "expected #{term}, got #{bt}")
    bt
  end

  test "valid commit is admitted and readable back", %{base: base} do
    assert {201, {:ok, %{"replay_key" => "k1", "digest" => d}}} =
             post(base, "/wire/commit", valid("k1"))

    assert is_binary(d) and d != ""
    assert state(base)["keys"] == ["k1"]
  end

  test "malformed, non-object, and oversized payloads refuse without state change", %{base: base} do
    before = state(base)
    post(base, "/wire/commit", Jason.encode!(valid("keep")))
    kept = state(base)
    assert kept["count"] == before["count"] + 1

    # Unparseable JSON is refused by the router's parser stage with its own 400.
    assert {400, {:ok, %{"refused" => true, "broken_term" => "malformed_json"}}} =
             post(base, "/wire/commit", "{not json")

    # Empty body parses to %{} and is refused by the handler for lacking a replay key.
    assert_refused(post(base, "/wire/commit", ""), "missing_replay_key")

    for body <- ["[]", "42", "null", "\"s\""],
        do: assert_refused(post(base, "/wire/commit", body), "not_object")

    huge = Jason.encode!(Map.put(valid("big"), "result", String.duplicate("x", 200_000)))
    assert_refused(post(base, "/wire/commit", huge), "payload_too_large")

    assert state(base) == kept
  end

  test "duplicate and replayed commits refuse; first receipt unchanged", %{base: base} do
    assert {201, {:ok, first}} = post(base, "/wire/commit", valid("dup"))
    changed = Map.put(valid("dup"), "result", "other")
    assert_refused(post(base, "/wire/commit", changed), "duplicate_replay_key")
    assert_refused(post(base, "/wire/commit", valid("dup")), "duplicate_replay_key")
    assert {200, {:ok, again}} = post(base, "/wire/replay", %{"replay_key" => "dup"})
    assert again == first
    assert state(base)["count"] == 1
  end

  test "reordered: replay before commit refuses, then succeeds after commit", %{base: base} do
    assert_refused(post(base, "/wire/replay", %{"replay_key" => "late"}), "unknown_replay_key")
    assert state(base)["count"] == 0
    assert {201, _} = post(base, "/wire/commit", valid("late"))

    assert {200, {:ok, %{"replay_key" => "late"}}} =
             post(base, "/wire/replay", %{"replay_key" => "late"})
  end

  test "replay without key refuses typed", %{base: base} do
    assert_refused(post(base, "/wire/replay", %{}), "missing_replay_key")
    assert_refused(post(base, "/wire/replay", %{"replay_key" => nil}), "missing_replay_key")
  end

  test "forged subjects refuse; ledger empty", %{base: base} do
    id = subject()

    forged = [
      Map.put(id, "head", String.duplicate("0", 40)),
      Map.put(id, "base", "deadbeef"),
      Map.put(id, "repo", "other_repo"),
      Map.delete(id, "head"),
      Map.put(id, "head", 7),
      "ash_pplan",
      nil,
      []
    ]

    for {s, i} <- Enum.with_index(forged) do
      body = Map.put(valid("f#{i}"), "subject", s)
      assert_refused(post(base, "/wire/commit", body), "subject_not_exact")
    end

    assert_refused(
      post(base, "/wire/commit", Map.delete(valid("nosub"), "subject")),
      "subject_not_exact"
    )

    assert state(base)["count"] == 0
  end

  test "missing or wrong authority refuses; ledger empty", %{base: base} do
    cases = [
      Map.delete(valid("a0"), "authority"),
      Map.put(valid("a1"), "authority", %{}),
      Map.put(valid("a2"), "authority", %{"action" => "CONSTRUCT"}),
      Map.put(valid("a3"), "authority", %{"action" => "CONSTRUCT", "policy" => nil}),
      Map.put(valid("a4"), "authority", %{"action" => "DO", "policy" => "p"}),
      Map.put(valid("a5"), "authority", %{"action" => "construct", "policy" => "p"}),
      Map.put(valid("a6"), "authority", "CONSTRUCT"),
      Map.put(valid("a7"), "authority", %{"action" => nil, "policy" => "p"})
    ]

    for c <- cases, do: assert_refused(post(base, "/wire/commit", c), "authority")
    assert state(base)["count"] == 0
  end

  test "missing replay_key refuses", %{base: base} do
    assert_refused(
      post(base, "/wire/commit", Map.delete(valid("x"), "replay_key")),
      "missing_replay_key"
    )

    assert_refused(
      post(base, "/wire/commit", Map.put(valid("x"), "replay_key", "")),
      "missing_replay_key"
    )

    assert_refused(
      post(base, "/wire/commit", Map.put(valid("x"), "replay_key", 5)),
      "missing_replay_key"
    )

    assert state(base)["count"] == 0
  end

  test "tampered receipts refuse verification; untampered verifies", %{base: base} do
    assert {201, {:ok, receipt}} = post(base, "/wire/commit", valid("t1"))

    assert {200, {:ok, %{"verified" => true}}} =
             post(base, "/wire/verify", %{"receipt" => receipt})

    tampers = [
      Map.put(receipt, "result", "forged"),
      Map.put(receipt, "action", "DO"),
      put_in(receipt, ["subject", "head"], String.duplicate("f", 40)),
      Map.put(receipt, "digest", String.duplicate("0", 64))
    ]

    for t <- tampers,
        do: assert_refused(post(base, "/wire/verify", %{"receipt" => t}), "tampered_receipt")

    assert_refused(
      post(base, "/wire/verify", %{"receipt" => %{"replay_key" => "ghost"}}),
      "unknown_replay_key"
    )

    assert_refused(post(base, "/wire/verify", %{"receipt" => "x"}), "not_object")
    assert_refused(post(base, "/wire/verify", %{}), "not_object")

    assert {200, {:ok, stored}} = post(base, "/wire/replay", %{"replay_key" => "t1"})
    assert stored == receipt
    assert state(base)["count"] == 1
  end

  test "duplicated JSON keys: parser picks one deterministically; only valid subject admitted",
       %{base: base} do
    # Which duplicate wins is decided by the router's Jason decode (not asserted here);
    # the court pins the consequence: sending both orders, exactly one order can be
    # admitted, it records the valid subject, and the forged-winning order is refused.
    good = Jason.encode!(subject())
    bad = Jason.encode!(Map.put(subject(), "head", "forged"))
    tail = ~s("authority":{"action":"CONSTRUCT","policy":"p"},"action":"CONSTRUCT","result":"ok"})

    good_first = ~s({"subject":#{good},"subject":#{bad},"replay_key":"dk1",) <> tail
    good_last = ~s({"subject":#{bad},"subject":#{good},"replay_key":"dk2",) <> tail

    r1 = post(base, "/wire/commit", good_first)
    r2 = post(base, "/wire/commit", good_last)

    statuses = Enum.sort([elem(r1, 0), elem(r2, 0)])
    assert statuses == [201, 422]

    {admitted_key, refused} =
      case {r1, r2} do
        {{201, _}, refused} -> {"dk1", refused}
        {refused, {201, _}} -> {"dk2", refused}
      end

    assert_refused(refused, "subject_not_exact")
    assert state(base)["keys"] == [admitted_key]

    assert {200, {:ok, %{"subject" => stored}}} =
             post(base, "/wire/replay", %{"replay_key" => admitted_key})

    assert stored == subject()
  end

  test "unknown route is typed, not 500", %{base: base} do
    assert {404, {:ok, %{"refused" => true, "broken_term" => "no_route"}}} =
             post(base, "/wire/nope", %{})
  end

  test "seeded fuzz: every mutated payload refuses typed, ledger unchanged", %{base: base} do
    assert {201, _} = post(base, "/wire/commit", valid("anchor"))
    before = state(base)

    {cases, _} =
      Enum.map_reduce(1..60, :rand.seed_s(:exsss, {18, 18, 18}), fn i, st ->
        {pick, st} = :rand.uniform_s(5, st)
        {n, st} = :rand.uniform_s(64, st)

        case pick do
          1 ->
            {junk, st} = :rand.bytes_s(n, st)
            {<<0xFF>> <> junk, st}

          2 ->
            {h, st} = :rand.bytes_s(20, st)
            s = Map.put(subject(), "head", Base.encode16(h, case: :lower))
            {Jason.encode!(Map.put(valid("z#{i}"), "subject", s)), st}

          3 ->
            {a, st} = :rand.bytes_s(n, st)
            act = Base.encode16(a)

            {Jason.encode!(
               Map.put(valid("z#{i}"), "authority", %{"action" => act, "policy" => "p"})
             ), st}

          4 ->
            {Jason.encode!(valid("anchor")), st}

          5 ->
            {Jason.encode!(Map.put(valid("z#{i}"), "replay_key", nil)), st}
        end
      end)

    for body <- cases do
      assert {status, {:ok, %{"refused" => true, "broken_term" => bt}}} =
               post(base, "/wire/commit", body)

      assert status in [400, 422]
      assert is_binary(bt) and bt != ""
    end

    assert state(base) == before
  end
end
