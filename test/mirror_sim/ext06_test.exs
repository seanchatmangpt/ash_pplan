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
