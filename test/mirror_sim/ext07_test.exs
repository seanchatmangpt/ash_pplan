defmodule AshPPlan.MirrorSim.Ext07Test do
  @moduledoc """
  Real-socket courts for ext07: every surface answers over Bandit with parity against a
  direct call on the same inputs, plus typed 422 refusals (never 500).
  """
  use ExUnit.Case, async: false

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
