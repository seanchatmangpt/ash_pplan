defmodule AshPPlan.MirrorSim.Ext13Test do
  @moduledoc """
  Real-socket parity and refusal courts for ext lane 13 (KD-02, KD-14, KD-15, KD-20,
  KD-21, KD-47, KD-48). Each court compares the wire answer with a direct call on the same
  inputs; collaborators are the real AshPPlan modules (no doubles).
  """
  use ExUnit.Case, async: false

  alias AshPPlan.Chicago.Collaborators.MockScan
  alias AshPPlan.MirrorSim.{Ext13, Json, Server}
  alias AshPPlan.MirrorSim.Powl, as: PowlArea
  alias AshPPlan.POWL
  alias AshPPlan.POWL.Reachability
  alias AshPPlan.Providers.{Qualify, Registry}
  alias AshPPlan.SA2A.{Capability, PolicyCandidate}

  @plan "https://w3id.org/ash-pplan#SubscriptionRenewal"

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid)}
  end

  defp post(base, path, map) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> path), [], ~c"application/json", Jason.encode!(map)},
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

  defp rt(term), do: term |> Json.encode!() |> Jason.decode!()

  defp refused?({422, %{"refused" => true, "broken_term" => term}}, term), do: true
  defp refused?(_, _), do: false

  defp act(id), do: %{"op" => "activity", "id" => id, "label" => id}

  # -- surfaces

  test "surfaces/0 declares every assigned Mod.fun/arity under /ext13" do
    declared = MapSet.new(Ext13.surfaces(), &{&1.module, &1.fun, &1.arity})

    expected = [
      {POWL, :activity, 1},
      {POWL, :activity, 2},
      {POWL, :sequence, 2},
      {POWL, :choice, 2},
      {POWL, :loop, 3},
      {POWL, :partial_order, 3},
      {POWL, :choice_graph, 3},
      {Reachability, :simulate!, 1},
      {Reachability, :simulate!, 2},
      {Capability, :descriptor, 1},
      {Capability, :supports?, 1},
      {PolicyCandidate, :fond, 1},
      {PolicyCandidate, :fond, 2},
      {PolicyCandidate, :powl, 1},
      {PolicyCandidate, :powl, 2},
      {Qualify, :authorities, 0},
      {Registry, :default, 0},
      {MockScan, :scan, 0},
      {MockScan, :scan, 1},
      {MockScan, :scan_source, 2}
    ]

    assert MapSet.new(expected) == declared
    assert Enum.all?(Ext13.surfaces(), &String.starts_with?(&1.route, "/ext13/"))
  end

  test "router lists ext13 as mounted", %{base: base} do
    {200, body} = get(base, "/surfaces")
    assert Enum.any?(body["mounted"], &(&1["area"] == "ext13"))
  end

  # -- POWL constructors (KD-14)

  test "activity/1 and activity/2 parity", %{base: base} do
    {200, %{"node" => n1}} = post(base, "/ext13/powl/activity", %{"id" => "a"})
    assert n1 == rt(PowlArea.encode_node(POWL.activity("a")))

    {200, %{"node" => n2}} = post(base, "/ext13/powl/activity", %{"id" => 7, "label" => "seven"})
    assert n2 == rt(PowlArea.encode_node(POWL.activity(7, "seven")))
    assert n2["id"] == "7"
  end

  test "sequence/2 and choice/2 parity", %{base: base} do
    kids = [POWL.activity("a", "a"), POWL.activity("b", "b")]
    spec = %{"id" => "s", "children" => [act("a"), act("b")]}

    {200, %{"node" => seq}} = post(base, "/ext13/powl/sequence", spec)
    assert seq == rt(PowlArea.encode_node(POWL.sequence("s", kids)))

    {200, %{"node" => ch}} = post(base, "/ext13/powl/choice", spec)
    assert ch == rt(PowlArea.encode_node(POWL.choice("s", kids)))
    assert seq["operator"] == "sequence" and ch["operator"] == "choice"
  end

  test "loop/3 parity", %{base: base} do
    spec = %{"id" => "l", "body" => act("a"), "redo" => act("b")}
    {200, %{"node" => n}} = post(base, "/ext13/powl/loop", spec)

    direct = POWL.loop("l", POWL.activity("a", "a"), POWL.activity("b", "b"))
    assert n == rt(PowlArea.encode_node(direct))
  end

  test "partial_order/3 parity", %{base: base} do
    spec = %{"id" => "p", "children" => [act("a"), act("b")], "edges" => [["a", "b"]]}
    {200, %{"node" => n}} = post(base, "/ext13/powl/partial_order", spec)

    direct =
      POWL.partial_order("p", [POWL.activity("a", "a"), POWL.activity("b", "b")], [{"a", "b"}])

    assert n == rt(PowlArea.encode_node(direct))
    assert n["order_edges"] == [["a", "b"]]
  end

  test "choice_graph/3 parity", %{base: base} do
    spec = %{
      "id" => "g",
      "children" => [act("a")],
      "edges" => [["start", %{"child" => 0}], [0, "end"]]
    }

    {200, %{"node" => n}} = post(base, "/ext13/powl/choice_graph", spec)

    direct =
      POWL.choice_graph("g", [POWL.activity("a", "a")], [
        {:start, {:child, 0}},
        {{:child, 0}, :end}
      ])

    assert n == rt(PowlArea.encode_node(direct))
  end

  test "constructor refusals are typed 422, never 500", %{base: base} do
    assert refused?(
             post(base, "/ext13/powl/loop", %{"id" => "l", "body" => act("a")}),
             "powl_builder_refused"
           )

    assert refused?(post(base, "/ext13/powl/nonsense", %{"id" => "x"}), "powl_builder_refused")
    assert refused?(post(base, "/ext13/powl/activity", %{}), "powl_builder_refused")

    assert refused?(
             post(base, "/ext13/powl/choice_graph", %{
               "id" => "g",
               "children" => [act("a")],
               "edges" => [["start", -3]]
             }),
             "powl_builder_refused"
           )
  end

  # -- Reachability.simulate! (KD-15)

  defp verdict_fields(v) do
    %{
      "outcome" => Atom.to_string(v.outcome),
      "deadlock_count" => length(v.deadlocks),
      "orphan_count" => length(v.orphans),
      "final_reachable" => v.final_reachable,
      "budget_exhausted" => v.budget_exhausted,
      "markings_explored" => v.markings_explored
    }
  end

  test "simulate!/1 parity on a sound sequence", %{base: base} do
    node = POWL.sequence("s", [POWL.activity("a", "a"), POWL.activity("b", "b")])

    {200, wire} =
      post(base, "/ext13/reachability/simulate_bang", %{"model" => PowlArea.encode_node(node)})

    assert wire == verdict_fields(Reachability.simulate!(node))
    assert wire["outcome"] == "sound"
  end

  test "simulate!/1 parity on the known-unsound loop(choice) class", %{base: base} do
    node =
      POWL.loop(
        "l",
        POWL.choice("c", [POWL.activity("a", "a"), POWL.activity("b", "b")]),
        POWL.activity("r", "r")
      )

    {200, wire} =
      post(base, "/ext13/reachability/simulate_bang", %{"model" => PowlArea.encode_node(node)})

    assert wire == verdict_fields(Reachability.simulate!(node))
    assert wire["outcome"] == "deadlock"
    assert wire["deadlock_count"] > 0
  end

  test "simulate!/2 parity with an explicit marking budget", %{base: base} do
    node = POWL.sequence("s", [POWL.activity("a", "a"), POWL.activity("b", "b")])

    {200, wire} =
      post(base, "/ext13/reachability/simulate_bang", %{
        "model" => PowlArea.encode_node(node),
        "max_markings" => 1
      })

    # the budget trips as soon as the seen set exceeds max 1 (MapSet.size, not map_size).
    assert wire == verdict_fields(Reachability.simulate!(node, max_markings: 1))
    assert wire["budget_exhausted"] == true
    assert wire["markings_explored"] == 2
  end

  test "simulate! catalog steps parity", %{base: base} do
    steps = [
      %{"iri" => "urn:s:a", "label" => "a", "predecessors" => []},
      %{"iri" => "urn:s:b", "label" => "b", "predecessors" => ["urn:s:a"]}
    ]

    direct =
      Reachability.simulate!(%{
        steps: [
          %{iri: "urn:s:a", label: "a", predecessors: []},
          %{iri: "urn:s:b", label: "b", predecessors: ["urn:s:a"]}
        ]
      })

    assert {200, verdict_fields(direct)} ==
             post(base, "/ext13/reachability/simulate_bang", %{"steps" => steps})
  end

  test "simulate! refuses unusable models with a typed 422", %{base: base} do
    assert_raise ArgumentError, fn -> Reachability.simulate!(5) end

    assert refused?(
             post(base, "/ext13/reachability/simulate_bang", %{"raw" => 5}),
             "unusable_powl_model"
           )

    assert refused?(post(base, "/ext13/reachability/simulate_bang", %{}), "unusable_powl_model")
  end

  # -- Capability (KD-47)

  test "descriptor/1 and supports?/1 parity", %{base: base} do
    for {name, atom} <- [{"fond", :fond}, {"powl", :powl}] do
      {200, wire} = post(base, "/ext13/capability/descriptor", %{"formalism" => name})
      assert wire == rt(Ext13.jsonable(Capability.descriptor(atom)))
      assert wire["authority"] == "none" and wire["do"] == false

      assert {200, %{"supported" => true}} ==
               post(base, "/ext13/capability/supports", %{"formalism" => name})
    end

    assert {200, %{"supported" => false}} ==
             post(base, "/ext13/capability/supports", %{"formalism" => "bpmn"})

    assert Capability.supports?("bpmn") == false
  end

  test "descriptor/1 refuses unsupported formalisms", %{base: base} do
    assert refused?(
             post(base, "/ext13/capability/descriptor", %{"formalism" => "bpmn"}),
             "unsupported_formalism"
           )

    assert refused?(post(base, "/ext13/capability/descriptor", %{}), "unsupported_formalism")
  end

  # -- Providers (KD-20, KD-21)

  test "Qualify.authorities/0 parity", %{base: base} do
    {200, wire} = get(base, "/ext13/qualify/authorities")
    assert wire == rt(%{"authorities" => Enum.map(Qualify.authorities(), &Atom.to_string/1)})
    assert List.last(wire["authorities"]) == "construct"
  end

  test "Registry.default/0 parity", %{base: base} do
    reg = Registry.default()
    {200, wire} = get(base, "/ext13/registry/default")

    assert wire == %{
             "providers" => Enum.map(reg.providers, &inspect/1),
             "sealed" => %{},
             "generation" => reg.generation
           }
  end

  # -- PolicyCandidate (KD-48)

  defp direct_fond_request(subject) do
    {:ok, domain} =
      AshPPlan.fond_domain(%{pending: %{attempt: [:pending, :succeeded]}, succeeded: %{}}, [
        :succeeded
      ])

    %{subject: subject, domain: domain, initial: :pending}
  end

  test "fond/1 parity", %{base: base} do
    {:ok, direct} = PolicyCandidate.fond(direct_fond_request("subj-1"))
    {200, wire} = post(base, "/ext13/policy/fond", %{"subject" => "subj-1"})

    assert wire["candidate"] == inspect(direct, limit: :infinity, printable_limit: :infinity)
    assert wire["formalism"] == "fond" and wire["authority"] == "none"
    assert wire["standing"] == "candidate" and wire["subject"] == "subj-1"
  end

  test "fond/2 parity with restricted modes refuses like the direct call", %{base: base} do
    request = direct_fond_request("subj-2")

    assert {:error, %{code: code}} =
             PolicyCandidate.fond(request, policy_opts: [modes: [:strong]])

    assert {422, %{"refused" => true, "broken_term" => term}} =
             post(base, "/ext13/policy/fond", %{"subject" => "subj-2", "modes" => ["strong"]})

    assert term == Atom.to_string(code)

    {:ok, direct} =
      PolicyCandidate.fond(request, policy_opts: [modes: [:strong_cyclic]])

    {200, wire} =
      post(base, "/ext13/policy/fond", %{"subject" => "subj-2", "modes" => ["strong_cyclic"]})

    assert wire["candidate"] == inspect(direct, limit: :infinity, printable_limit: :infinity)
  end

  test "fond refusals are typed 422 and match the direct code", %{base: base} do
    for {omit, code} <- [
          {"subject", :missing_subject},
          {"domain", :missing_domain},
          {"initial", :missing_initial}
        ] do
      request = Map.delete(direct_fond_request("s"), String.to_existing_atom(omit))
      assert {:error, %{code: ^code}} = PolicyCandidate.fond(request)

      assert refused?(
               post(base, "/ext13/policy/fond", %{"subject" => "s", "omit" => [omit]}),
               Atom.to_string(code)
             )
    end
  end

  test "powl/1 and powl/2 parity over a real catalog plan", %{base: base} do
    request = %{subject: "subj-p", plan_iri: @plan}
    {:ok, direct} = PolicyCandidate.powl(request)
    {:ok, direct2} = PolicyCandidate.powl(request, [])
    assert direct == direct2

    {200, wire} = post(base, "/ext13/policy/powl", %{"subject" => "subj-p", "plan_iri" => @plan})
    assert wire["candidate"] == inspect(direct, limit: :infinity, printable_limit: :infinity)
    assert wire["formalism"] == "powl" and wire["standing"] == "candidate"
  end

  test "powl refusals are typed 422", %{base: base} do
    assert {:error, %{code: :plan_not_found}} =
             PolicyCandidate.powl(%{subject: "s", plan_iri: "urn:plan:absent"})

    assert refused?(
             post(base, "/ext13/policy/powl", %{"subject" => "s", "plan_iri" => "urn:plan:absent"}),
             "plan_not_found"
           )

    assert refused?(post(base, "/ext13/policy/powl", %{"plan_iri" => @plan}), "missing_subject")
    assert refused?(post(base, "/ext13/policy/powl", %{"subject" => "s"}), "missing_plan_iri")
  end

  # -- MockScan (KD-02)

  @mirror_dirs ["test/support/mirror_sim", "test/mirror_sim"]

  test "scan/1 parity and the mirror-sim files themselves are mock-free", %{base: base} do
    direct = MockScan.scan(dirs: @mirror_dirs)
    {200, wire} = post(base, "/ext13/mockscan/scan", %{"dirs" => @mirror_dirs})

    assert wire == rt(Ext13.jsonable(direct))
    assert direct.files > 0
    assert wire["outcome"] == "clean"
    assert wire["violations"] == []
    assert wire["unparseable"] == []
  end

  test "scan/0 parity over the default tree", %{base: base} do
    direct = MockScan.scan()
    {200, wire} = post(base, "/ext13/mockscan/scan", %{})
    assert wire == rt(Ext13.jsonable(direct))
    assert wire["files"] == direct.files
  end

  test "scan_source/2 parity and the court can flip", %{base: base} do
    mock_src =
      "defmodule T do\n  def t, do: " <> "Mo" <> "x.expect(Foo, :bar, fn -> :ok end)\nend\n"

    {:ok, direct} = MockScan.scan_source(mock_src, "t.ex")
    assert direct != []

    {200, wire} =
      post(base, "/ext13/mockscan/scan_source", %{"source" => mock_src, "file" => "t.ex"})

    assert wire == %{"ok" => true, "violations" => rt(Ext13.jsonable(direct))}
    assert [%{"file" => "t.ex", "line" => 2}] = wire["violations"]

    clean_src = "defmodule T do\n  def t, do: 1\nend\n"
    assert {:ok, []} = MockScan.scan_source(clean_src, "c.ex")

    assert {200, %{"ok" => true, "violations" => []}} ==
             post(base, "/ext13/mockscan/scan_source", %{"source" => clean_src, "file" => "c.ex"})

    {:error, bad} = MockScan.scan_source("def (", "bad.ex")

    assert {200, %{"ok" => false, "unparseable" => rt(Ext13.jsonable(bad))}} ==
             post(base, "/ext13/mockscan/scan_source", %{"source" => "def (", "file" => "bad.ex"})
  end

  test "mockscan refusals are typed 422", %{base: base} do
    assert refused?(
             post(base, "/ext13/mockscan/scan", %{"dirs" => ["../etc"]}),
             "mockscan_refused"
           )

    assert refused?(post(base, "/ext13/mockscan/scan", %{"dirs" => ["/etc"]}), "mockscan_refused")

    assert refused?(
             post(base, "/ext13/mockscan/scan_source", %{"source" => nil}),
             "mockscan_refused"
           )
  end
end
