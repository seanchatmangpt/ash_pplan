defmodule AshPPlan.MirrorSim.Ext06Test do
  @moduledoc """
  Real-socket courts for mirror-sim ext06 (`/ext06/*`): Workflow.Dsl.Info,
  GenerateModel Spark hooks, Evidence, Explain, Model, Subject and Authority.
  Each surface is compared with a direct call on the same inputs (JSON round trip)
  and each has a typed 422 refusal court. No sleeps, no doubles.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.MirrorSim.{Dsl, Ext06, Server}
  alias AshPPlan.MirrorSim.Durable.Host
  alias AshPPlan.Reactor.Durable.Clock
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.DurableFx
  alias AshPPlan.Workflow.{Authority, Evidence, Explain, Model, Subject}
  alias AshPPlan.Workflow.Dsl.Info
  alias AshPPlan.Workflow.Dsl.Transformers.GenerateModel

  @model %{
    "name" => "wf",
    "goal" => "g",
    "tasks" => [
      %{"id" => "observe", "capability" => "File.Read", "outcomes" => ["ok"]},
      %{"id" => "verify", "capability" => "Verification.Run", "after" => ["observe"]}
    ]
  }
  @other_model Map.put(@model, "goal", "different")
  @started "2026-01-01T00:00:00Z"

  setup do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid) <> "/ext06"}
  end

  # -- wire helpers -------------------------------------------------------------

  defp post(base, path, body) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> path), [], ~c"application/json", Jason.encode!(body)},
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

  defp norm(term), do: term |> Dsl.jsonable() |> Jason.encode!() |> Jason.decode!()

  defp model! do
    {:ok, model} = Ext06.model_from(@model)
    model
  end

  defp refused(base, path, body, term) do
    assert {422, %{"refused" => true, "broken_term" => ^term} = resp} = post(base, path, body)
    resp
  end

  # -- Workflow.Dsl.Info ----------------------------------------------------------

  test "Info readers over the wire equal direct calls for default and explicit names", %{
    base: base
  } do
    for {key, mod} <- [
          {"workflow", AshPPlan.MirrorSim.Dsl.FixtureWorkflow},
          {"named", AshPPlan.MirrorSim.Ext06.NamedWorkflow}
        ] do
      assert {200, wire} = post(base, "/info", %{module: key})
      override = AshPPlan.MirrorSim.Ext06.Override

      assert wire["tasks"] == norm(Info.tasks(mod))
      assert wire["methods"] == norm(Info.methods(mod))
      assert wire["goal"] == Info.goal(mod)
      assert wire["name"] == Info.name(mod)
      assert wire["name_with_module"] == Info.name(mod, override)
      assert wire["version"] == Info.version(mod)
      assert wire["build"] == norm(Info.build(mod))
      assert wire["build_with_module"] == norm(Info.build(mod, override))
    end

    assert {200, named} = post(base, "/info", %{module: "named"})
    assert named["name"] == "named_flow"
    assert named["name_with_module"] == "named_flow"
    assert named["version"] == 3
    assert length(named["methods"]) == 1

    assert {200, plain} = post(base, "/info", %{module: "workflow"})
    assert plain["name_with_module"] == "override"
    assert plain["version"] == 1
  end

  test "Info refuses an unknown module typed", %{base: base} do
    refused(base, "/info", %{module: "nope"}, "unknown_workflow_module")
    refused(base, "/info", %{}, "unknown_workflow_module")
  end

  # -- GenerateModel hooks ----------------------------------------------------------

  test "GenerateModel Spark hooks over the wire equal direct calls", %{base: base} do
    for {key, mod} <- [
          {"info", Info},
          {"generate_model", GenerateModel},
          {"authority", Authority},
          {"extension", AshPPlan.Workflow.Dsl}
        ] do
      assert {200, wire} = post(base, "/transformer_hooks", %{target: key})
      assert wire["after"] == GenerateModel.after?(mod)
      assert wire["before"] == GenerateModel.before?(mod)
      assert wire["after_compile"] == GenerateModel.after_compile?()
    end

    refused(base, "/transformer_hooks", %{target: "zzz"}, "unknown_hook_target")
  end

  # -- Evidence ---------------------------------------------------------------------

  test "Evidence.kinds/0 and telemetry_event/0 over the wire", %{base: base} do
    assert {200, wire} = get(base, "/evidence/kinds")
    assert wire["kinds"] == norm(Evidence.kinds())
    assert wire["telemetry_event"] == norm(Evidence.telemetry_event())
  end

  test "Evidence.plan_iri/1 parity and typed refusal", %{base: base} do
    id = "ni:///sha-512;abc123"
    assert {200, wire} = post(base, "/evidence/plan_iri", %{subject_id: id})
    assert wire["plan_iri"] == Evidence.plan_iri(id)

    refused(base, "/evidence/plan_iri", %{subject_id: "bogus:zz"}, "unbound_subject")
  end

  test "Evidence.profile/1 parity and typed refusal", %{base: base} do
    assert {200, wire} = post(base, "/evidence/profile", %{model: @model})
    assert wire["profile"] == norm(Evidence.profile(model!()))

    refused(base, "/evidence/profile", %{model: %{"goal" => "no name"}}, "missing_workflow_name")
  end

  test "Evidence.bind/1 parity (run-dependent fields excluded)", %{base: base} do
    assert {200, %{"evidence" => wire}} = post(base, "/evidence/bind", %{model: @model})
    {:ok, direct} = Evidence.bind(model!())
    expected = direct |> Ext06.summarize() |> norm()
    volatile = ["run_id", "ocel_id", "telemetry_metadata"]

    assert Map.drop(wire, volatile) == Map.drop(expected, volatile)
    assert wire["bound"] == true
    assert wire["subject_id"] == direct.subject_id
    assert "ni:///sha-512;" <> _ = wire["subject_id"]
  end

  test "Evidence.bind/2 parity with fixed run id and typed refusal", %{base: base} do
    body = %{model: @model, run_id: "run-ext06-a", started_at: @started}
    assert {200, %{"evidence" => wire}} = post(base, "/evidence/bind", body)

    {:ok, at, _} = DateTime.from_iso8601(@started)
    {:ok, direct} = Evidence.bind(model!(), run_id: "run-ext06-a", started_at: at)
    assert wire == direct |> Ext06.summarize() |> norm()
    assert wire["run_id"] == "run-ext06-a"

    refused(base, "/evidence/bind", %{model: %{"goal" => "x"}}, "missing_workflow_name")
  end

  test "Evidence.prov/2 and prov/3 parity", %{base: base} do
    body = %{model: @model, run_id: "run-p", started_at: @started}
    model = model!()
    subject = Subject.bind(model)
    receipt = Ext06.scenario_receipt(model, body |> Map.new(fn {k, v} -> {to_string(k), v} end))

    assert {200, %{"prov" => nt2}} = post(base, "/evidence/prov", body)
    assert {:ok, ^nt2} = Evidence.prov(receipt, subject.id)
    assert nt2 =~ Evidence.plan_iri(subject.id)

    steps = ["urn:step:a"]
    assert {200, %{"prov" => nt3}} = post(base, "/evidence/prov", Map.put(body, :steps, steps))
    assert {:ok, ^nt3} = Evidence.prov(receipt, subject.id, steps)
    assert nt3 =~ "urn:step:a"
    refute nt2 =~ "urn:step:a"
  end

  test "Evidence.prov refuses a nil literal slot typed, naming the slot", %{base: base} do
    for slot <- ["status", "plan_iri", "outcome_digest"] do
      body = %{model: @model, run_id: "run-p", started_at: @started, nil_slot: slot}
      resp = refused(base, "/evidence/prov", body, "invalid_literal")
      assert resp["details"]["field"] == slot
    end
  end

  test "Evidence.verify/2 parity across tampers", %{base: base} do
    model = model!()

    ok = %{model: @model, run_id: "run-v", started_at: @started}
    assert {200, %{"verified" => true}} = post(base, "/evidence/verify", ok)

    for tamper <- ["missing", "subject", "unbound", "wrong_expected"] do
      params = %{"run_id" => "run-v", "started_at" => @started, "tamper" => tamper}
      {:ok, evidence, expected} = Ext06.tampered_evidence(model, params)
      assert {:error, %{reason: reason} = detail} = Evidence.verify(evidence, expected)

      resp = refused(base, "/evidence/verify", Map.put(ok, :tamper, tamper), to_string(reason))
      assert resp["details"] |> Map.delete("reason") == detail |> Map.delete(:reason) |> norm()
    end
  end

  # -- Explain ----------------------------------------------------------------------

  test "Explain.run/1 parity over a plain run state and typed refusal", %{base: base} do
    obs = %{
      state: "failed",
      transition: "attempt",
      failed_task: "verify",
      sealed: "sealed-1"
    }

    body = %{model: @model, observation: obs, run_id: "r1", attempt: 2, generation: 4}
    assert {200, %{"explain" => wire}} = post(base, "/explain_run", body)

    {:ok, state} =
      Ext06.run_state(model!(), %{
        "observation" => Map.new(obs, fn {k, v} -> {to_string(k), v} end),
        "run_id" => "r1",
        "attempt" => 2,
        "generation" => 4
      })

    assert wire == norm(Explain.run(state))
    assert wire["failure"]["failed_task"] == "verify"
    assert wire["run"]["generation"] == 4

    refused(base, "/explain_run", %{model: @model}, "invalid_run_state")
  end

  test "Explain.counterfactual/2 and /3 refuse a non-durable state typed", %{base: base} do
    assert {:error, %{reason: :not_a_durable_run}} = Explain.counterfactual(%{}, %{})
    assert {:error, %{reason: :not_a_durable_run}} = Explain.counterfactual(%{}, %{}, [])

    refused(base, "/counterfactual", %{change: %{}}, "not_a_durable_run")
    refused(base, "/counterfactual", %{change: %{}, with_opts: true}, "not_a_durable_run")
    refused(base, "/counterfactual", %{change: %{"bogus" => 1}}, "invalid_change")
  end

  test "Explain.counterfactual over a real durable run equals the direct call", %{base: base} do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    DurableFx.install_adapter!()
    :ok = Host.reset()
    on_exit(fn -> if Process.whereis(Host), do: GenServer.stop(Host) end)

    id = "cf-ext06"
    assert {200, %{"run_id" => ^id}} = post(base, "/seed_durable", %{id: id})
    state = %{store: Host.store(), run_id: id}

    assert {200, %{"counterfactual" => wire3}} =
             post(base, "/counterfactual", %{run_id: id, change: %{}, with_opts: true})

    assert {:ok, direct3} = Explain.counterfactual(state, %{}, store_module: Ets)

    for key <- [
          :change,
          :original_outcome,
          :counterfactual_outcome,
          :tasks_reexecuted,
          :original_untouched
        ] do
      assert wire3[to_string(key)] == norm(Map.fetch!(direct3, key))
    end

    assert wire3["original_untouched"] == true

    {status2, _} = post(base, "/counterfactual", %{run_id: id, change: %{}})
    assert status2 == 200 == match?({:ok, _}, Explain.counterfactual(state, %{}))

    ghost = %{store: Host.store(), run_id: "ghost-ext06"}
    assert {:error, %{reason: reason}} = Explain.counterfactual(ghost, %{}, store_module: Ets)

    refused(
      base,
      "/counterfactual",
      %{run_id: "ghost-ext06", change: %{}, with_opts: true},
      to_string(reason)
    )
  end

  # -- Model ------------------------------------------------------------------------

  test "Model.authorities/0, canonical/1 and topological_order/1 parity", %{base: base} do
    model = model!()
    assert {200, wire} = post(base, "/model_view", %{model: @model})
    assert wire["authorities"] == norm(Model.authorities())
    assert wire["canonical"] == norm(Model.canonical(model))
    assert {:ok, order} = Model.topological_order(model)
    assert wire["topological_order"] == norm(order)
    assert wire["topological_order"] == ["observe", "verify"]
    refute "do" in wire["authorities"]

    refused(base, "/model_view", %{model: %{"goal" => "x"}}, "missing_workflow_name")
  end

  test "Model.topological_order/1 on raw tasks: order parity and cycle refusal", %{base: base} do
    tasks = [
      %{"id" => "b", "capability" => "File.Read", "after" => ["a"]},
      %{"id" => "a", "capability" => "File.Read"}
    ]

    assert {200, %{"order" => order}} = post(base, "/topological_order", %{tasks: tasks})

    direct = Enum.map(tasks, &Model.task(Dsl.decode_task(&1)))
    assert {:ok, direct_order} = Model.topological_order(direct)
    assert order == norm(direct_order)
    assert order == ["a", "b"]

    cyclic = [
      %{"id" => "a", "capability" => "File.Read", "after" => ["b"]},
      %{"id" => "b", "capability" => "File.Read", "after" => ["a"]}
    ]

    resp = refused(base, "/topological_order", %{tasks: cyclic}, "cyclic_dependencies")
    assert resp["details"]["tasks"] == ["a", "b"]

    refused(base, "/topological_order", %{tasks: "nope"}, "invalid_tasks")
  end

  # -- Subject ----------------------------------------------------------------------

  test "Subject.correspondence/2 parity and typed refusal", %{base: base} do
    assert {200, %{"correspondence" => wire}} =
             post(base, "/correspondence", %{workflow: "wf", task: "observe"})

    assert wire == norm(Subject.correspondence("wf", "observe"))
    assert wire["hddl"] == "t_observe"

    refused(base, "/correspondence", %{workflow: 5, task: "x"}, "invalid_correspondence_input")
  end

  test "Subject.same?/2 parity: identical models same, changed goal differs", %{base: base} do
    assert {200, %{"same" => true}} = post(base, "/same", %{a: @model, b: @model})
    assert {200, %{"same" => false}} = post(base, "/same", %{a: @model, b: @other_model})

    {:ok, a} = Ext06.model_from(@model)
    {:ok, b} = Ext06.model_from(@other_model)
    assert Subject.same?(Subject.bind(a), Subject.bind(a))
    refute Subject.same?(Subject.bind(a), Subject.bind(b))

    refused(base, "/same", %{a: @model, b: %{"goal" => "x"}}, "missing_workflow_name")
  end

  test "Subject.verify_correspondence/3 parity: ok, drift, unreadable, unknown kind", %{
    base: base
  } do
    model = model!()

    good = %{model: @model, kind: "fond", projection: %{ids: ["observe", "verify"]}}
    assert {200, %{"ok" => true}} = post(base, "/verify_correspondence", good)
    assert :ok = Subject.verify_correspondence(model, :fond, ["observe", "verify"])

    drift = put_in(good.projection, %{ids: ["observe", "bogus"]})
    resp = refused(base, "/verify_correspondence", drift, "correspondence_drift")

    assert {:error, detail} = Subject.verify_correspondence(model, :fond, ["observe", "bogus"])
    assert Map.delete(resp["details"], "reason") == norm(detail)
    assert detail.missing == ["verify"] and detail.extra == ["bogus"]

    unreadable = %{model: @model, kind: "reactor", projection: "not a projection"}
    resp = refused(base, "/verify_correspondence", unreadable, "correspondence_drift")
    assert {:error, detail} = Subject.verify_correspondence(model, :reactor, "not a projection")
    assert Map.delete(resp["details"], "reason") == norm(detail)

    refused(base, "/verify_correspondence", %{good | kind: "zzz"}, "unknown_projection")
  end

  # -- Authority --------------------------------------------------------------------

  test "Authority.check_metadata/1 parity: clean ok, authority-bearing and non-map refused", %{
    base: base
  } do
    assert {200, %{"ok" => true}} = post(base, "/check_metadata", %{metadata: %{"note" => "x"}})
    assert :ok = Authority.check_metadata(%{note: "x"})

    for key <- ["authority", "do", "actuate", "standing", "token", "credential"] do
      resp =
        refused(base, "/check_metadata", %{metadata: %{key => 1}}, "authority_bearing_policy")

      assert resp["details"]["key"] == key

      assert {:error, {:authority_bearing_policy, atom}} =
               Authority.check_metadata(%{String.to_existing_atom(key) => 1})

      assert Atom.to_string(atom) == key
    end

    refused(base, "/check_metadata", %{metadata: 5}, "invalid_metadata")
    assert {:error, :invalid_metadata} = Authority.check_metadata(5)
  end

  test "Authority.granted/1 parity: planning grants nothing; refusal on bad model", %{base: base} do
    assert {200, %{"granted" => []}} = post(base, "/granted", %{model: @model})
    assert Authority.granted(model!()) == []

    refused(base, "/granted", %{model: %{"goal" => "x"}}, "missing_workflow_name")
  end

  # -- surface inventory --------------------------------------------------------------

  test "surfaces/0 lists every assigned function at its highest arity" do
    listed = for s <- Ext06.surfaces(), do: {s.module, s.fun, s.arity}

    for {m, f, a} <- [
          {Info, :build, 2},
          {Info, :name, 2},
          {GenerateModel, :after_compile?, 0},
          {Evidence, :bind, 2},
          {Evidence, :prov, 3},
          {Evidence, :verify, 2},
          {Explain, :counterfactual, 3},
          {Explain, :run, 1},
          {Model, :topological_order, 1},
          {Subject, :verify_correspondence, 3},
          {Authority, :granted, 1}
        ] do
      assert {m, f, a} in listed
    end

    assert Enum.all?(Ext06.surfaces(), &String.starts_with?(&1.route, "/ext06/"))
  end
end

defmodule AshPPlan.MirrorSim.Ext07Test do
  @moduledoc """
  Real-socket courts for ext07: every surface answers over Bandit with parity against a
  direct call on the same inputs, plus typed 422 refusals (never 500).
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Airbus.Transpiler
  alias AshPPlan.Dsl.PPlan.Lift
  alias AshPPlan.FOND
  alias AshPPlan.ManufactureTargets
  alias AshPPlan.MirrorSim.{Ext07, Server}
  alias AshPPlan.Workflow.Model
  alias AshPPlan.Workflow.Project.FOND, as: ProjFOND
  alias AshPPlan.Workflow.Project.HDDL
  alias AshPPlan.Workflow.Project.PPlan, as: ProjPPlan
  alias AshPPlan.Workflow.Project.Reactor, as: ProjReactor

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid)}
  end

  @wire_model %{
    "name" => "wf",
    "goal" => "done",
    "tasks" => [
      %{
        "id" => "a",
        "capability" => "File.Read",
        "outcomes" => ["success", "retry"]
      },
      %{
        "id" => "b",
        "capability" => "Verification.Run",
        "after" => ["a"],
        "outcomes" => ["success"]
      }
    ],
    "methods" => [%{"id" => "mm", "task" => "top", "subtasks" => ["a", "b"]}]
  }

  defp model do
    {:ok, m} =
      Model.new(%{
        name: "wf",
        version: 1,
        goal: "done",
        tasks: [
          %{id: :a, capability: "File.Read", outcomes: ["success", "retry"]},
          %{id: :b, capability: "Verification.Run", after: [:a], outcomes: ["success"]}
        ],
        methods: [%{id: :mm, task: :top, subtasks: [:a, :b]}]
      })

    m
  end

  defp post(base, route, body) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(base <> "/ext07/" <> route), [], ~c"application/json",
         Jason.encode!(body)},
        [],
        body_format: :binary
      )

    {status, Jason.decode!(resp)}
  end

  defp post_model(base, route, extra \\ %{}),
    do: post(base, route, Map.put(extra, "model", @wire_model))

  # parity of a direct tagged result against the wire answer
  defp assert_parity({:ok, v}, {status, body}) do
    assert status == 200
    assert body == %{"ok" => Ext07.normalize(v)}
  end

  defp assert_parity({:value, v}, {status, body}) do
    assert status == 200
    assert body == %{"value" => Ext07.normalize(v)}
  end

  defp assert_parity({:error, %{reason: reason} = e}, {status, body}) do
    assert status == 422
    assert body["refused"] == true
    assert body["broken_term"] == Atom.to_string(reason)
    assert body["detail"] == Ext07.normalize(e)
  end

  defp assert_refused({status, body}, term) do
    assert status == 422
    assert %{"refused" => true, "broken_term" => ^term} = body
  end

  # ---- Project.FOND ----------------------------------------------------------

  test "Project.FOND.project/1 parity", %{base: base} do
    assert_parity(ProjFOND.project(model()), post_model(base, "fond_project"))
  end

  test "Project.FOND.project/2 parity with mode", %{base: base} do
    assert_parity(
      ProjFOND.project(model(), mode: :strong),
      post_model(base, "fond_project", %{"mode" => "strong"})
    )
  end

  test "Project.FOND.split_outcomes/1 parity", %{base: base} do
    assert_parity(
      {:value, ProjFOND.split_outcomes(model())},
      post_model(base, "fond_split_outcomes")
    )
  end

  test "Project.FOND.project refuses a cyclic model with a typed 422", %{base: base} do
    cyclic =
      put_in(@wire_model, ["tasks"], [
        %{"id" => "a", "capability" => "File.Read", "after" => ["b"]},
        %{"id" => "b", "capability" => "File.Read", "after" => ["a"]}
      ])

    {422, body} = post(base, "fond_project", %{"model" => cyclic})
    assert body["refused"] == true
    assert body["broken_term"] == "cyclic_dependencies"
  end

  # ---- Project.HDDL ----------------------------------------------------------

  test "Project.HDDL.render/1 parity", %{base: base} do
    assert_parity({:value, HDDL.render(model())}, post_model(base, "hddl_render"))
  end

  test "Project.HDDL.parse/1 parity on rendered text, typed refusal on garbage", %{base: base} do
    text = HDDL.render(model())
    assert_parity(HDDL.parse(text), post(base, "hddl_parse", %{"text" => text}))

    {422, body} = post(base, "hddl_parse", %{"text" => "(define (nonsense"})
    assert body["refused"] == true
    assert body["broken_term"] == "hddl_parse_error"
  end

  test "Project.HDDL.court/2 parity on exact text and on a mutated text", %{base: base} do
    m = model()
    text = HDDL.render(m)
    assert HDDL.court(m, text) == :ok
    assert {200, %{"ok" => "ok"}} = post_model(base, "hddl_court", %{"text" => text})

    mutated = String.replace(text, "(d-t_a)", "")
    {:error, %{reason: reason}} = direct = HDDL.court(m, mutated)
    wire = post_model(base, "hddl_court", %{"text" => mutated})
    assert_parity(direct, wire)
    assert elem(wire, 1)["broken_term"] == Atom.to_string(reason)
  end

  # ---- Project.PPlan ---------------------------------------------------------

  test "Project.PPlan plan_iri/1, step_iri/2, project/1 parity", %{base: base} do
    m = model()
    assert_parity({:value, ProjPPlan.plan_iri(m)}, post_model(base, "pplan_plan_iri"))

    assert_parity(
      {:value, ProjPPlan.step_iri(m, :a)},
      post_model(base, "pplan_step_iri", %{"task" => "a"})
    )

    assert_parity({:value, ProjPPlan.project(m)}, post_model(base, "pplan_project"))
  end

  # ---- Project.Reactor -------------------------------------------------------

  defp bindings do
    for id <- ["a", "b"], into: %{} do
      {id, %{"adapter" => "local", "op" => "state_observe"}}
    end
  end

  defp direct_bindings(m) do
    for t <- m.tasks, into: %{} do
      {t.id,
       %AshPPlan.Realization{
         capability: t.capability,
         provider: :mirror_sim,
         binding: %{adapter: :local, op: :state_observe}
       }}
    end
  end

  test "Project.Reactor plan/1, plan_iri/1, step_iri/2 parity", %{base: base} do
    m = model()
    assert_parity({:value, ProjReactor.plan(m)}, post_model(base, "reactor_plan"))
    assert_parity({:value, ProjReactor.plan_iri(m)}, post_model(base, "reactor_plan_iri"))

    assert_parity(
      {:value, ProjReactor.step_iri(m, :b)},
      post_model(base, "reactor_step_iri", %{"task" => "b"})
    )
  end

  test "Project.Reactor.project/2 and /3 parity (ok summary or the same typed refusal)",
       %{base: base} do
    m = model()

    for {direct, extra} <- [
          {ProjReactor.project(m, direct_bindings(m)), %{}},
          {ProjReactor.project(m, direct_bindings(m), []), %{"arity" => 3}}
        ] do
      expected =
        case direct do
          {:ok, reactor} -> {:ok, Ext07.reactor_summary(reactor)}
          {:error, _} = err -> err
        end

      assert_parity(
        expected,
        post_model(base, "reactor_project", Map.put(extra, "bindings", bindings()))
      )
    end
  end

  test "Project.Reactor.project refuses unbound tasks and unknown adapters", %{base: base} do
    unbound = Map.take(bindings(), ["a"])
    {422, body} = post_model(base, "reactor_project", %{"bindings" => unbound})
    assert body["broken_term"] == "unbound_tasks"
    assert body["detail"]["tasks"] == ["b"]

    bad = Map.new(bindings(), fn {k, v} -> {k, Map.put(v, "adapter", "no_such_adapter")} end)

    assert_refused(
      post_model(base, "reactor_project", %{"bindings" => bad}),
      "unsupported_realization"
    )

    assert_refused(
      post_model(base, "reactor_project", %{"bindings" => "garbage"}),
      "invalid_bindings"
    )
  end

  # ---- AshPPlan.Dsl.model/1 --------------------------------------------------

  test "Dsl.model/1 parity: fixture module, plain model, non-workflow refusal", %{base: base} do
    assert_parity(
      AshPPlan.Dsl.model(AshPPlan.MirrorSim.Dsl.FixturePPlan),
      post(base, "dsl_model", %{"module" => "fixture"})
    )

    assert_parity(AshPPlan.Dsl.model(model()), post_model(base, "dsl_model"))

    assert_parity(
      AshPPlan.Dsl.model(AshPPlan.MirrorSim.Dsl.NotAWorkflow),
      post(base, "dsl_model", %{"module" => "not_a_workflow"})
    )
  end

  # ---- Dsl.PPlan.Lift --------------------------------------------------------

  test "Lift.after?/1 and after_compile?/0 parity", %{base: base} do
    for {wire, mod} <- [
          {"generate_model", AshPPlan.Workflow.Dsl.Transformers.GenerateModel},
          {"lift", Lift},
          {"other", Ext07}
        ] do
      assert_parity(
        {:value, Lift.after?(mod)},
        post(base, "lift_after", %{"transformer" => wire})
      )
    end

    assert_parity({:value, Lift.after_compile?()}, post(base, "lift_after_compile", %{}))
    assert_refused(post(base, "lift_after", %{"transformer" => "bogus"}), "bad_input")
  end

  # ---- Airbus.Transpiler -----------------------------------------------------

  test "Transpiler.to_stnu/1 parity and typed refusal", %{base: base} do
    steps = [
      %{"id" => "s1", "min_duration" => 2, "max_duration" => 5},
      %{"id" => "s2", "min_duration" => 1, "is_contingent" => true}
    ]

    assert_parity({:value, Transpiler.to_stnu(steps)}, post(base, "stnu", %{"steps" => steps}))
    assert_refused(post(base, "stnu", %{"steps" => "nope"}), "bad_input")
  end

  test "Transpiler.verify_roundtrip!/3 parity and typed refusal", %{base: base} do
    transitions = %{"s0" => %{"go" => ["s1"]}}
    {:ok, d} = FOND.new(%{s0: %{go: [:s1]}}, [:s1])
    assert Transpiler.verify_roundtrip!(d, :s0, :strong) == :ok

    assert {200, %{"value" => "ok"}} =
             post(base, "roundtrip", %{
               "transitions" => transitions,
               "goals" => ["s1"],
               "initial" => "s0",
               "mode" => "strong"
             })

    assert_refused(
      post(base, "roundtrip", %{"transitions" => "garbage", "goals" => [], "initial" => "s0"}),
      "invalid_transition_relation"
    )
  end

  # ---- ManufactureTargets ----------------------------------------------------

  test "ManufactureTargets.root/0 parity", %{base: base} do
    assert_parity({:value, ManufactureTargets.root()}, post(base, "root", %{}))
  end

  # ---- shared refusal laws ---------------------------------------------------

  test "model routes refuse a missing or malformed model with 422, never 500", %{base: base} do
    for route <- ~w(fond_project fond_split_outcomes hddl_render hddl_court pplan_plan_iri
                    pplan_project reactor_plan reactor_plan_iri reactor_project) do
      assert_refused(post(base, route, %{}), "missing_model")
    end

    assert_refused(
      post(base, "pplan_project", %{"model" => Map.put(@wire_model, "name", 5)}),
      "missing_workflow_name"
    )

    # Model.new accepts a nil name (nil is an atom; fetch_name yields ""): real behavior pinned.
    {200, %{"value" => %{"label" => ""}}} =
      post(base, "pplan_project", %{"model" => Map.delete(@wire_model, "name")})

    bad_task = put_in(@wire_model, ["tasks"], [%{"id" => "a", "bogus_field" => 1}])

    assert_refused(
      post(base, "pplan_project", %{"model" => bad_task}),
      "unknown_task_fields"
    )
  end

  test "non-POST is a typed 405 and every declared surface route is mounted", %{base: base} do
    {:ok, {{_, 405, _}, _h, resp}} =
      :httpc.request(:get, {String.to_charlist(base <> "/ext07/root"), []}, [],
        body_format: :binary
      )

    assert %{"refused" => true, "broken_term" => "method_not_allowed"} = Jason.decode!(resp)

    for %{route: "/ext07/" <> route} <- Ext07.surfaces() do
      {status, body} = post(base, route, %{})
      refute status in [404, 500], "route #{route} answered #{status}: #{inspect(body)}"
    end
  end
end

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

    for {ops, term} <- [
          {[pending, seal], "chain_unpaired_pending"},
          {[outcome], "chain_outcome_without_pending"},
          {[pending, outcome, seal, pending], "chain_sealed"},
          {[pending, seal, seal], "chain_unpaired_pending"},
          {[pending, %{outcome | "standing" => "NOPE"}], "chain_bad_phase_or_standing"},
          {[%{"op" => "zap"}], "chain_malformed"}
        ] do
      refused(base, "/ext08/chain/ops", %{"ops" => ops}, term)
    end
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
    assert r["bytes"] == 64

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

    for {attrs, term} <- [
          {do_ceiling, "R_missing_authority"},
          {Map.delete(m, "identity"), "R_missing_identity"},
          {put_in(m, ["replay", "commands"], []), "R_missing_replay"},
          {put_in(m, ["standing", "value"], "GOLDEN"), "R_missing_standing"}
        ] do
      refused(base, "/ext08/receipt/new", %{"attrs" => attrs, "strict" => true}, term)
    end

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

    for {s, expect_ok?} <- [
          {%{"run_id" => "x"}, true},
          {%{"run_id" => "x", "selection" => "swapped"}, false}
        ] do
      run = run!(s)
      direct = Standing.plan_correct(run.events, %{model: run.model, selection: run.selection})
      {200, r} = post(base, "/ext08/standing/plan_correct", %{"scenario" => s})
      assert r["verdict"] == verdict.(direct)
      assert r["verdict"] == "ok" == expect_ok?
    end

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

defmodule AshPPlan.MirrorSim.Ext09Test do
  use ExUnit.Case, async: false

  alias AshPPlan.MirrorSim.Ext09
  alias AshPPlan.MirrorSim.Server
  alias AshPPlan.Reactor.Middleware.Telemetry, as: Mw
  alias AshPPlan.Telemetry.Broadcaster
  alias AshPPlan.Telemetry.Emit.BufferingEmitter
  alias AshPPlan.Telemetry.Emit.Event, as: E
  alias AshPPlan.Telemetry.Event, as: Ev

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid)}
  end

  defp get(base, path) do
    {:ok, {{_, status, _}, _h, body}} =
      :httpc.request(:get, {String.to_charlist(base <> path), []}, [], body_format: :binary)

    {status, Jason.decode!(body)}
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

  defp roundtrip(term), do: term |> Jason.encode!() |> Jason.decode!()

  defp events_json do
    [
      %{"type" => "run_status_changed", "run_id" => "r1", "from" => "queued", "to" => "running"},
      %{"type" => "hazard_tripped", "run_id" => "r1", "hazard" => "overspend", "detail" => "x"},
      %{"type" => "lease_expired", "lease_id" => "l1", "owner" => "w1"}
    ]
  end

  defp build!(raw) do
    {:ok, ev} = Ext09.event_from(raw)
    ev
  end

  defp strip(env), do: Ext09.strip_clock(env)

  defp unique_name, do: {:global, {__MODULE__, make_ref()}}

  describe "middleware" do
    test "events/0 and prefixes/0 parity", %{base: base} do
      {200, body} = get(base, "/ext09/middleware")
      assert body == roundtrip(Ext09.middleware_json())
      assert body["events"] == roundtrip(Ext09.jsonable(Mw.events()))
      assert body["prefixes"] == roundtrip(Ext09.jsonable(Mw.prefixes()))
      assert ["ash_pplan", "reactor", "run", "start"] in body["events"]
    end
  end

  describe "child_spec" do
    test "broadcaster and emitter specs match the direct call", %{base: base} do
      {200, b} = get(base, "/ext09/child_spec/broadcaster")
      assert b == roundtrip(Ext09.spec_json(Broadcaster.child_spec([])))
      {200, e} = get(base, "/ext09/child_spec/emitter")
      assert e == roundtrip(Ext09.spec_json(BufferingEmitter.child_spec([])))
      assert e["start"]["module"] =~ "BufferingEmitter"
    end

    test "unknown child spec is a typed refusal", %{base: base} do
      assert {422, %{"refused" => true, "broken_term" => "unknown_child_spec"}} =
               get(base, "/ext09/child_spec/nope")
    end
  end

  describe "event inspect" do
    @emit_cases [
      %{"type" => "checkpoint_committed", "run_id" => "r", "store" => "s"},
      %{"type" => "run_status_changed", "run_id" => "r", "from" => "a", "to" => "b"},
      %{"type" => "hazard_tripped", "run_id" => "r", "hazard" => "h"},
      %{"type" => "lease_expired", "lease_id" => "l"},
      %{"type" => "receipt_observed", "run_id" => "r", "receipt_id" => "x"},
      %{"type" => "lease_granted", "lease_id" => "l"},
      %{"type" => "lease_released", "lease_id" => "l"},
      %{"type" => "invariant_refused", "run_id" => "r", "invariant" => "i"},
      %{"type" => "wal_integrity", "store" => "s", "run_id" => "r"}
    ]

    test "Emit.Event.type_of/1 and run_id_of/1 parity over both vocabularies", %{base: base} do
      for c <- @emit_cases do
        {200, body} = post(base, "/ext09/event/inspect", Map.put(c, "vocab", "emit"))
        ev = build!(c)
        assert body["type_of"] == roundtrip(Ext09.jsonable(E.type_of(ev)))
        assert body["run_id_of"] == roundtrip(Ext09.jsonable(E.run_id_of(ev)))
      end
    end

    test "Event.type_of/1, run_id_of/1, to_event/3 parity", %{base: base} do
      for c <- Enum.take(@emit_cases, 5) do
        req = Map.merge(c, %{"vocab" => "event", "topic" => "t1", "seq" => 7})
        {200, body} = post(base, "/ext09/event/inspect", req)
        ev = build!(c)
        assert body["type_of"] == roundtrip(Ext09.jsonable(Ev.type_of(ev)))
        assert body["run_id_of"] == roundtrip(Ext09.jsonable(Ev.run_id_of(ev)))

        direct = ev |> Ev.to_event("t1", 7) |> Map.delete(:emitted_at) |> Ext09.jsonable()
        assert body["to_event"] == roundtrip(direct)
        assert body["to_event"]["seq"] == 7
      end
    end

    test "typed refusals, never 500", %{base: base} do
      assert {422, %{"broken_term" => "not_in_vocabulary"}} =
               post(base, "/ext09/event/inspect", %{
                 "vocab" => "event",
                 "type" => "lease_granted",
                 "lease_id" => "l"
               })

      assert {422, %{"broken_term" => "invalid_seq"}} =
               post(base, "/ext09/event/inspect", %{
                 "vocab" => "event",
                 "type" => "lease_expired",
                 "lease_id" => "l",
                 "topic" => "t",
                 "seq" => 0
               })

      assert {422, %{"broken_term" => "unknown_event_type"}} =
               post(base, "/ext09/event/inspect", %{"vocab" => "emit", "type" => "zzz"})

      assert {422, %{"broken_term" => "unknown_vocab"}} =
               post(base, "/ext09/event/inspect", %{
                 "vocab" => "zzz",
                 "type" => "lease_expired",
                 "lease_id" => "l"
               })

      assert {422, %{"broken_term" => "missing_field"}} =
               post(base, "/ext09/event/inspect", %{"type" => "lease_expired"})

      assert {422, %{"broken_term" => "missing_field"}} =
               post(base, "/ext09/event/inspect", %{
                 "vocab" => "emit",
                 "type" => "run_status_changed",
                 "run_id" => "r"
               })
    end
  end

  describe "broadcaster scenario" do
    defp direct_broadcast(topic, raw_events) do
      name = unique_name()
      {:ok, srv} = Broadcaster.start_link(name: name)

      try do
        :ok = Broadcaster.subscribe(name, topic)
        Enum.each(raw_events, fn raw -> :ok = Broadcaster.broadcast(name, topic, build!(raw)) end)
        collect([])
      after
        GenServer.stop(srv)
      end
    end

    defp collect(acc) do
      receive do
        {:ash_pplan_telemetry, env} -> collect([env | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    test "named and default variants: sim envelopes == direct envelopes (minus emitted_at)", %{
      base: base
    } do
      for {topic, variant} <- [{"run-1", "named"}, {"run-2", "default"}] do
        {200, body} =
          post(base, "/ext09/broadcaster/scenario", %{
            "topic" => topic,
            "events" => events_json(),
            "variant" => variant
          })

        direct = topic |> direct_broadcast(events_json()) |> Enum.map(&Ext09.stable_envelope/1)
        assert Enum.map(body["received"], &strip/1) == roundtrip(direct)
        assert Enum.map(body["received"], & &1["seq"]) == [1, 2, 3]
        assert body["dropped"] == 0
        assert body["variant"] == variant
      end
    end

    test "unsubscribe_first yields no deliveries", %{base: base} do
      for variant <- ["named", "default"] do
        {200, body} =
          post(base, "/ext09/broadcaster/scenario", %{
            "topic" => "run-3",
            "events" => events_json(),
            "variant" => variant,
            "unsubscribe_first" => true
          })

        assert body["received"] == []
      end
    end

    test "a dead subscriber is counted as dropped", %{base: base} do
      {200, body} =
        post(base, "/ext09/broadcaster/scenario", %{
          "topic" => "run-4",
          "events" => events_json(),
          "variant" => "named",
          "drop_dead" => true
        })

      assert body["dropped"] >= 1
    end

    test "typed refusals, never 500", %{base: base} do
      path = "/ext09/broadcaster/scenario"

      assert {422, %{"broken_term" => "not_in_vocabulary"}} =
               post(base, path, %{
                 "topic" => "t",
                 "events" => [%{"type" => "lease_granted", "lease_id" => "l"}]
               })

      assert {422, %{"broken_term" => "missing_field"}} = post(base, path, %{"events" => []})

      assert {422, %{"broken_term" => "bad_events"}} =
               post(base, path, %{"topic" => "t", "events" => "x"})

      assert {422, %{"broken_term" => "unknown_variant"}} =
               post(base, path, %{"topic" => "t", "events" => [], "variant" => "zzz"})

      assert {422, %{"broken_term" => "bad_field"}} =
               post(base, path, %{"topic" => 5, "events" => []})
    end
  end

  describe "emitter scenario" do
    defp direct_emit(topic, raw_events, max \\ nil) do
      opts = [name: unique_name()]
      opts = if max, do: Keyword.put(opts, :max, max), else: opts
      {:ok, srv} = BufferingEmitter.start_link(opts)

      try do
        Enum.each(raw_events, fn raw ->
          :ok = BufferingEmitter.emit(build!(raw), topic: topic, server: srv)
        end)

        counts = BufferingEmitter.counts(srv)
        {counts, BufferingEmitter.drain(srv)}
      after
        GenServer.stop(srv)
      end
    end

    defp all_events do
      events_json() ++
        [
          %{"type" => "lease_granted", "lease_id" => "l2", "owner" => "o"},
          %{"type" => "wal_integrity", "store" => "s", "run_id" => "r9"}
        ]
    end

    test "behaviour mode parity (counts + envelopes)", %{base: base} do
      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t-emit",
          "events" => all_events(),
          "mode" => "behaviour",
          "variant" => "named"
        })

      {counts, drained} = direct_emit("t-emit", all_events())
      assert body["counts"]["buffered"] == counts.buffered
      assert body["counts"]["evicted"] == counts.evicted
      assert body["counts"]["by_type"] == roundtrip(Ext09.jsonable(counts.by_type))

      assert Enum.map(body["envelopes"], &strip/1) ==
               roundtrip(Enum.map(drained, &Ext09.stable_envelope/1))

      assert body["returns"] == List.duplicate("ok", 5)
      assert body["after_drain"] == %{"buffered" => 0, "evicted" => 0}
    end

    test "dispatch mode routes Emit.emit/2 through the configured impl", %{base: base} do
      before_env = Application.fetch_env(:ash_pplan, :emit_impl)

      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t-disp",
          "events" => all_events(),
          "mode" => "dispatch"
        })

      assert body["counts"]["buffered"] == 5
      assert Enum.map(body["envelopes"], & &1["seq"]) == [1, 2, 3, 4, 5]
      assert body["returns"] == List.duplicate("ok", 5)
      assert Application.fetch_env(:ash_pplan, :emit_impl) == before_env
    end

    test "Emit.emit/2 never raises: missing topic buffers nothing and returns ok", %{base: base} do
      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t",
          "events" => events_json(),
          "mode" => "dispatch",
          "omit_topic" => true
        })

      assert body["returns"] == ["ok", "ok", "ok"]
      assert body["counts"]["buffered"] == 0
      assert body["envelopes"] == []
    end

    test "noop impl buffers nothing", %{base: base} do
      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t",
          "events" => events_json(),
          "mode" => "noop"
        })

      assert body["returns"] == ["ok", "ok", "ok"]
      assert body["counts"]["buffered"] == 0
    end

    test "max bound evicts the oldest and matches the direct run", %{base: base} do
      {200, body} =
        post(base, "/ext09/emit/scenario", %{
          "topic" => "t-max",
          "events" => all_events(),
          "mode" => "behaviour",
          "max" => 2
        })

      {counts, drained} = direct_emit("t-max", all_events(), 2)
      assert body["counts"]["buffered"] == 2
      assert body["counts"]["evicted"] == 3
      assert counts.evicted == 3

      assert Enum.map(body["envelopes"], &strip/1) ==
               roundtrip(Enum.map(drained, &Ext09.stable_envelope/1))

      assert hd(body["envelopes"])["seq"] == 4
    end

    test "default-name start_link/0 variant", %{base: base} do
      case Process.whereis(BufferingEmitter) do
        nil ->
          {200, body} =
            post(base, "/ext09/emit/scenario", %{
              "topic" => "t-def",
              "events" => events_json(),
              "variant" => "default"
            })

          assert body["counts"]["buffered"] == 3
          assert Process.whereis(BufferingEmitter) == nil

        _pid ->
          assert {422, %{"broken_term" => "default_name_taken"}} =
                   post(base, "/ext09/emit/scenario", %{
                     "topic" => "t-def",
                     "events" => events_json(),
                     "variant" => "default"
                   })
      end
    end

    test "typed refusals, never 500", %{base: base} do
      path = "/ext09/emit/scenario"

      assert {422, %{"broken_term" => "unknown_event_type"}} =
               post(base, path, %{"topic" => "t", "events" => [%{"type" => "zzz"}]})

      assert {422, %{"broken_term" => "bad_event"}} =
               post(base, path, %{"topic" => "t", "events" => [%{"x" => 1}]})

      assert {422, %{"broken_term" => "unknown_variant"}} =
               post(base, path, %{"topic" => "t", "events" => [], "variant" => "zzz"})

      assert {422, %{"broken_term" => "missing_field"}} = post(base, path, %{"events" => []})
    end
  end

  test "surfaces/0 lists every assigned function" do
    listed = for %{module: m, fun: f, arity: a} <- Ext09.surfaces(), do: {m, f, a}
    assert length(listed) == 22

    assert Enum.all?(listed, fn {m, f, a} ->
             Code.ensure_loaded!(m)
             function_exported?(m, f, a)
           end)
  end
end
