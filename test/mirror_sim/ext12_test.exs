defmodule AshPPlan.MirrorSim.Ext12Test do
  @moduledoc """
  Wire courts for mirror-sim lane Ext12 (HTN, FOND strict_sort, Differential.compare,
  PolicySupervisor.Offers). Every court talks to the real listening socket (`:httpc`)
  and compares the response with a direct call into the real library on the same inputs.
  No doubles; no sleeps.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.FOND.{Differential, Subject}
  alias AshPPlan.FOND.PolicySupervisor.Offers
  alias AshPPlan.HTN
  alias AshPPlan.MirrorSim.{Ext12, Fond, Server}
  alias AshPPlan.Workflow.Model

  setup_all do
    {:ok, _} = Application.ensure_all_started(:inets)
    pid = start_supervised!({Server, port: 0})
    %{base: Server.base_url(pid)}
  end

  setup %{base: base} do
    Process.put(:mirror_base, base)
    :ok
  end

  # -- wire helpers -------------------------------------------------------------

  defp post_raw(path, raw) do
    {:ok, {{_, status, _}, _h, resp}} =
      :httpc.request(
        :post,
        {String.to_charlist(Process.get(:mirror_base) <> path), [], ~c"application/json", raw},
        [],
        body_format: :binary
      )

    {status, resp}
  end

  defp post(path, map) do
    {status, resp} = post_raw("/ext12" <> path, Jason.encode!(map))
    {status, Jason.decode!(resp)}
  end

  defp norm(term), do: Fond.normalize(term)

  # Parity against a direct {:ok, v} | {:error, e} result.
  defp parity(path, body, direct) do
    {status, resp} = post(path, body)

    case direct do
      {:ok, v} ->
        assert {path, status, resp["ok"]} == {path, 200, norm(v)}

      {:error, e} ->
        assert {path, status} == {path, 422}
        assert resp["detail"] == norm(e)
    end

    resp
  end

  defp refused(path, body, term) do
    {status, resp} = post(path, body)
    assert {path, status} == {path, 422}
    assert resp["refused"] == true
    assert resp["broken_term"] == term
    resp
  end

  # -- fixtures -----------------------------------------------------------------

  @transitions %{
    pending: %{attempt: [:pending, :succeeded], fast: [:succeeded]},
    succeeded: %{}
  }

  defp fond_wire do
    %{"transitions" => Fond.enc(@transitions), "goals" => ["succeeded"]}
  end

  defp fond_domain do
    {:ok, d} = FOND.new(@transitions, [:succeeded])
    d
  end

  defp o1,
    do: %{
      provider: "p1",
      policy: %{pending: :attempt},
      mode: :strong_cyclic,
      cost: 1,
      authority: :none
    }

  defp o2,
    do: %{provider: "p2", policy: %{pending: :fast}, mode: :strong, cost: 5, authority: :none}

  defp o3,
    do: %{provider: "p3", policy: %{pending: :fast}, mode: :strong, cost: 0, authority: :select}

  defp stub_hddl do
    {:ok, model} =
      Model.new(
        name: "stub_wf",
        goal: "stub_wf",
        tasks: [[id: :only_task, capability: "C", depends_on: []]],
        methods: []
      )

    {:ok, text} = AshPPlan.workflow_project(model, :hddl)
    text
  end

  @stub_problem "(define (problem p) (:domain wf-stub_wf))"

  defp wf_tasks_wire do
    [
      %{"id" => "a", "capability" => "C", "depends_on" => []},
      %{"id" => "b", "capability" => "C", "depends_on" => ["a"]}
    ]
  end

  defp wf_direct(name, tasks, methods, opts) do
    with {:ok, model} <- Model.new(name: name, goal: name, tasks: tasks, methods: methods) do
      case HTN.from_workflow(model, opts) do
        {:ok, d, roots} -> {:ok, %{domain: d, roots: roots}}
        {:error, _} = err -> err
      end
    end
  end

  defp plan_problem do
    %{
      "actions" => [
        %{"name" => "a", "preconditions" => ["p"], "add_list" => ["q"]},
        %{"name" => "b", "preconditions" => ["q"], "add_list" => ["r"]}
      ],
      "methods" => [%{"id" => "m", "task" => "t", "subtasks" => ["a", "b"]}],
      "tasks" => ["t"],
      "initial_state" => ["p"]
    }
  end

  # -- surfaces -------------------------------------------------------------------

  describe "surfaces" do
    test "every declared surface is an exported function of its module" do
      for %{module: mod, fun: fun, arity: arity} <- Ext12.surfaces() do
        assert Code.ensure_loaded?(mod), "#{inspect(mod)} not loaded"
        assert function_exported?(mod, fun, arity), "#{inspect(mod)}.#{fun}/#{arity} missing"
      end
    end

    test "declares the 21 KD surfaces" do
      assert length(Ext12.surfaces()) == 21
    end

    test "every route answers 200/422 on an empty body and never 5xx on garbage" do
      routes = Ext12.surfaces() |> Enum.map(& &1.route) |> Enum.uniq()

      for route <- routes do
        {status, resp} = post_raw(route, "{}")
        assert status in [200, 422], "#{route} -> #{status}"
        refute Jason.decode!(resp)["broken_term"] == "unknown_route", route

        for raw <- [~s({"x":5}), "[1,2]", ~s("str"), "null", "{bad"] do
          {st, _} = post_raw(route, raw)
          assert st in 200..499, "#{route} #{raw} -> #{st}"
        end
      end
    end

    test "unknown ext12 route is a typed 404" do
      {404, resp} = post_raw("/ext12/no_such", "{}")
      assert Jason.decode!(resp)["broken_term"] == "unknown_route"
    end
  end

  # -- HTN.Action / HTN.Method -------------------------------------------------

  describe "Action.new/1 and Method.new/1" do
    test "Action.new parity" do
      attrs = %{"name" => "a", "preconditions" => ["p"], "add_list" => ["q"], "cost" => 2}
      resp = parity("/htn/action_new", %{"action" => attrs}, {:ok, HTN.Action.new(attrs)})
      assert resp["ok"]["cost"] == 2.0
      assert resp["ok"]["add_list"] == ["q"]
    end

    test "Action.new without a name is a typed refusal" do
      refused("/htn/action_new", %{"action" => %{}}, "bad_input")
    end

    test "Method.new parity" do
      attrs = %{"id" => "m", "task" => "t", "subtasks" => ["a"], "preconditions" => ["p"]}
      resp = parity("/htn/method_new", %{"method" => attrs}, {:ok, HTN.Method.new(attrs)})
      assert resp["ok"]["subtasks"] == ["a"]
      assert resp["ok"]["preconditions"] == ["p"]
    end

    test "Method.new without an id is a typed refusal" do
      refused("/htn/method_new", %{"method" => %{"task" => "t"}}, "bad_input")
    end
  end

  # -- HTN.from_workflow --------------------------------------------------------

  describe "from_workflow/1,2" do
    test "arity 1 parity" do
      body = %{
        "workflow" => %{
          "name" => "wf12",
          "goal" => "wf12",
          "tasks" => wf_tasks_wire(),
          "methods" => []
        }
      }

      direct =
        wf_direct(
          "wf12",
          [
            [id: "a", capability: "C", depends_on: []],
            [id: "b", capability: "C", depends_on: ["a"]]
          ],
          [],
          []
        )

      resp = parity("/htn/from_workflow", body, direct)
      assert Map.keys(resp["ok"]["domain"]["actions"]) |> Enum.sort() == ["a", "b"]
    end

    test "arity 2 (task_effects) parity and the effect is visible" do
      opts = %{"task_effects" => %{"a" => ["x"]}}

      body = %{
        "workflow" => %{
          "name" => "wf12",
          "goal" => "wf12",
          "tasks" => wf_tasks_wire(),
          "methods" => []
        },
        "opts" => opts
      }

      direct =
        wf_direct(
          "wf12",
          [
            [id: "a", capability: "C", depends_on: []],
            [id: "b", capability: "C", depends_on: ["a"]]
          ],
          [],
          task_effects: %{"a" => ["x"]}
        )

      resp = parity("/htn/from_workflow", body, direct)
      assert "x" in resp["ok"]["domain"]["actions"]["a"]["add_list"]
    end

    test "cyclic methods are a typed refusal with parity" do
      body = %{
        "workflow" => %{
          "name" => "cyc",
          "goal" => "cyc",
          "tasks" => [],
          "methods" => [
            %{"id" => "m1", "task" => "r", "subtasks" => ["s"]},
            %{"id" => "m2", "task" => "s", "subtasks" => ["r"]}
          ]
        }
      }

      direct =
        wf_direct(
          "cyc",
          [],
          [[id: "m1", task: "r", subtasks: ["s"]], [id: "m2", task: "s", subtasks: ["r"]]],
          []
        )

      parity("/htn/from_workflow", body, direct)
      refused("/htn/from_workflow", body, "cyclic_methods")
    end

    test "garbage workflow is a typed refusal" do
      refused("/htn/from_workflow", %{"workflow" => 5}, "invalid_workflow_attrs")
    end
  end

  # -- HTN.hddl_solve -----------------------------------------------------------

  describe "hddl_solve/2,3,4" do
    test "arity 4: native stub problem refused, allow_stub admitted, both with parity" do
      text = stub_hddl()

      refusal =
        parity(
          "/htn/hddl_solve",
          %{
            "domain" => text,
            "problem" => @stub_problem,
            "limits" => nil,
            "opts" => %{"engine" => "native"}
          },
          HTN.hddl_solve(text, @stub_problem, nil, engine: :native)
        )

      assert refusal["broken_term"] == "invalid_problem_file"

      ok =
        parity(
          "/htn/hddl_solve",
          %{
            "domain" => text,
            "problem" => @stub_problem,
            "limits" => nil,
            "opts" => %{"engine" => "native", "allow_stub_problem" => true}
          },
          HTN.hddl_solve(text, @stub_problem, nil, engine: :native, allow_stub_problem: true)
        )

      assert ok["ok"]["status"] == "solved"
      assert ok["ok"]["problem_file_used"] == false
    end

    @tag :slow
    test "arity 3 parity" do
      text = stub_hddl()

      parity(
        "/htn/hddl_solve",
        %{"domain" => text, "problem" => @stub_problem, "limits" => nil},
        HTN.hddl_solve(text, @stub_problem, nil)
      )
    end

    @tag :slow
    test "arity 2 parity" do
      text = stub_hddl()

      parity(
        "/htn/hddl_solve",
        %{"domain" => text, "problem" => @stub_problem},
        HTN.hddl_solve(text, @stub_problem)
      )
    end

    test "unparseable problem is a typed refusal with parity" do
      body = %{
        "domain" => "(define (domain d))",
        "problem" => "(define (problem p) (:domain",
        "limits" => nil,
        "opts" => %{"engine" => "native"}
      }

      parity(
        "/htn/hddl_solve",
        body,
        HTN.hddl_solve("(define (domain d))", "(define (problem p) (:domain", nil,
          engine: :native
        )
      )

      refused("/htn/hddl_solve", body, "invalid_problem_file")
    end

    test "non-string domain and unsupported opts are typed bad_input" do
      refused("/htn/hddl_solve", %{"domain" => 5, "problem" => "x"}, "bad_input")

      refused(
        "/htn/hddl_solve",
        %{"domain" => "a", "problem" => "b", "opts" => %{"bogus" => 1}},
        "bad_input"
      )
    end
  end

  # -- HTN.hierarchical_plan ----------------------------------------------------

  describe "hierarchical_plan/1,2,3" do
    test "arity 3 (native backend) parity and plan content" do
      problem = plan_problem()

      resp =
        parity(
          "/htn/hierarchical_plan",
          %{"problem" => problem, "limits" => nil, "opts" => %{"backend" => "native"}},
          HTN.hierarchical_plan(problem, nil, backend: :native)
        )

      assert resp["ok"]["plan"] == ["a", "b"]
    end

    test "arity 2 parity" do
      problem = plan_problem()

      parity(
        "/htn/hierarchical_plan",
        %{"problem" => problem, "limits" => nil},
        HTN.hierarchical_plan(problem, nil)
      )
    end

    @tag :slow
    test "arity 1 parity" do
      problem = plan_problem()

      parity(
        "/htn/hierarchical_plan",
        %{"problem" => problem},
        HTN.hierarchical_plan(problem)
      )
    end

    test "unmet precondition is a typed refusal with parity" do
      problem = Map.put(plan_problem(), "initial_state", [])

      parity(
        "/htn/hierarchical_plan",
        %{"problem" => problem, "limits" => nil, "opts" => %{"backend" => "native"}},
        HTN.hierarchical_plan(problem, nil, backend: :native)
      )

      refused(
        "/htn/hierarchical_plan",
        %{"problem" => problem, "limits" => nil, "opts" => %{"backend" => "native"}},
        "preconditions_not_met"
      )
    end

    test "non-map problem is typed bad_input" do
      refused("/htn/hierarchical_plan", %{"problem" => 5}, "bad_input")
    end
  end

  # -- FOND.strict_sort ---------------------------------------------------------

  describe "FOND.strict_sort/1" do
    test "parity and canonical spelling" do
      terms = [3, 1.0, 1, "b", "a", 2.5, 1]
      {200, resp} = post("/fond/strict_sort", %{"terms" => terms})
      decoded = terms |> Jason.encode!() |> Jason.decode!()
      assert resp["value"] == norm(FOND.strict_sort(decoded))
      assert resp["value"] == [1, 2.5, 3, "a", "b"]
    end

    test "non-list terms are typed bad_input" do
      refused("/fond/strict_sort", %{"terms" => 5}, "bad_input")
    end
  end

  # -- Differential.compare/3 ---------------------------------------------------

  describe "Differential.compare/3" do
    defp subject_wire do
      %{
        "transitions" => %{"pending" => %{"attempt" => ["pending", "succeeded"]}},
        "goals" => ["succeeded"],
        "policy" => %{"pending" => "attempt"},
        "initial" => "pending",
        "mode" => "strong_cyclic"
      }
    end

    defp subject_direct do
      {:ok, d} = FOND.new(%{pending: %{attempt: [:pending, :succeeded]}}, [:succeeded])
      Subject.bind(d, %{pending: :attempt}, :pending, :strong_cyclic)
    end

    test "admitted/admitted agrees" do
      resp =
        parity(
          "/fond/differential_compare",
          %{
            "subject" => subject_wire(),
            "validator" => %{"ok" => %{}},
            "checker" => %{"verdict" => "admitted"}
          },
          Differential.compare(subject_direct(), {:ok, %{}}, %{verdict: :admitted})
        )

      assert resp["ok"]["agreement"] == true
      assert resp["ok"]["verdict"] == "admitted"
    end

    test "refused/refused with the same class agrees and carries counterexamples" do
      resp =
        parity(
          "/fond/differential_compare",
          %{
            "subject" => subject_wire(),
            "validator" => %{"error" => %{"reason" => "not_strong_cyclic"}},
            "checker" => %{"verdict" => "refused", "kind" => "liveness"}
          },
          Differential.compare(
            subject_direct(),
            {:error, %{reason: :not_strong_cyclic}},
            %{verdict: :refused, kind: :liveness}
          )
        )

      assert resp["ok"]["verdict"] == "refused"
      assert length(resp["ok"]["counterexamples"]) == 2
    end

    test "verdict disagreement is a typed differential_mismatch" do
      body = %{
        "subject" => subject_wire(),
        "validator" => %{"ok" => %{}},
        "checker" => %{"verdict" => "refused", "kind" => "liveness"}
      }

      parity(
        "/fond/differential_compare",
        body,
        Differential.compare(subject_direct(), {:ok, %{}}, %{verdict: :refused, kind: :liveness})
      )

      refused("/fond/differential_compare", body, "differential_mismatch")
    end

    test "garbage subject is a typed refusal" do
      refused("/fond/differential_compare", %{"subject" => 5}, "invalid_subject")
    end
  end

  # -- PolicySupervisor.Offers --------------------------------------------------

  describe "Offers.select/3" do
    test "parity: strong offer outranks cheaper strong_cyclic" do
      body = Map.merge(fond_wire(), %{"initial" => "pending", "offers" => Fond.enc([o1(), o2()])})
      resp = parity("/offers/select", body, Offers.select(fond_domain(), :pending, [o1(), o2()]))
      assert resp["ok"]["provider"] == "p2"
    end

    test "only an authority-bearing offer is a typed no_admissible_policy" do
      body = Map.merge(fond_wire(), %{"initial" => "pending", "offers" => Fond.enc([o3()])})
      parity("/offers/select", body, Offers.select(fond_domain(), :pending, [o3()]))
      refused("/offers/select", body, "no_admissible_policy")
    end
  end

  describe "Offers scenario (new/next_action/observe/provider_down/add_provider/reselect/event)" do
    defp wire_ops do
      [
        %{"op" => "next_action"},
        %{"op" => "event", "activity" => "started"},
        %{"op" => "event", "activity" => "noted", "attrs" => %{"k" => 1}},
        %{"op" => "add_provider", "offer" => Fond.enc(o3())},
        %{"op" => "observe", "epoch" => 5, "action" => "fast", "outcome" => "succeeded"},
        %{"op" => "provider_down", "provider" => "p2"},
        %{"op" => "next_action"},
        %{"op" => "observe", "action" => "attempt", "outcome" => "pending"},
        %{"op" => "reselect"}
      ]
    end

    defp direct_ops do
      [
        :next_action,
        {:event, :started},
        {:event, :noted, %{"k" => 1}},
        {:add_provider, o3()},
        {:observe, 5, :fast, :succeeded},
        {:provider_down, "p2"},
        :next_action,
        {:observe, nil, :attempt, :pending},
        :reselect
      ]
    end

    defp direct_op(s, :next_action), do: Offers.next_action(s)
    defp direct_op(s, :reselect), do: Offers.reselect(s)
    defp direct_op(s, {:event, a}), do: Offers.event(s, a)
    defp direct_op(s, {:event, a, attrs}), do: Offers.event(s, a, attrs)
    defp direct_op(s, {:add_provider, o}), do: Offers.add_provider(s, o)
    defp direct_op(s, {:provider_down, p}), do: Offers.provider_down(s, p)
    defp direct_op(s, {:observe, e, a, o}), do: Offers.observe(s, e || s.epoch, a, o)

    defp direct_run(initial, offers, ops) do
      {:ok, s} = Offers.new(fond_domain(), initial, offers)

      {results, final} =
        Enum.map_reduce(ops, s, fn op, s ->
          r = direct_op(s, op)

          next =
            case r do
              {:ok, %Offers{} = n} -> n
              {:ok, _, %Offers{} = n} -> n
              _ -> s
            end

          {r, next}
        end)

      %{results: results, final: final}
    end

    test "full op sequence has wire/direct parity on every result and the final struct" do
      body =
        Map.merge(fond_wire(), %{
          "initial" => "pending",
          "offers" => Fond.enc([o1(), o2()]),
          "ops" => wire_ops()
        })

      resp = parity("/offers/run", body, {:ok, direct_run(:pending, [o1(), o2()], direct_ops())})
      results = resp["ok"]["results"]

      assert Enum.at(results, 4) == ["error", ["stale_epoch", 5, 0]]
      assert resp["ok"]["final"]["epoch"] == 2
      assert resp["ok"]["final"]["provider"] == "p1"
      assert [_ | _] = resp["ok"]["final"]["history"]
    end

    test "initial selection installs the strong provider and next_action reports it" do
      body =
        Map.merge(fond_wire(), %{
          "initial" => "pending",
          "offers" => Fond.enc([o1(), o2()]),
          "ops" => [%{"op" => "next_action"}]
        })

      resp =
        parity("/offers/run", body, {:ok, direct_run(:pending, [o1(), o2()], [:next_action])})

      assert [["ok", %{"action" => "fast", "provider" => "p2", "epoch" => 0}]] =
               resp["ok"]["results"]
    end

    test "unknown initial state and empty offers are typed refusals with parity" do
      ghost = Map.merge(fond_wire(), %{"initial" => "ghost", "offers" => Fond.enc([o1()])})

      parity(
        "/offers/run",
        ghost,
        Offers.new(fond_domain(), :ghost, [o1()])
      )

      refused("/offers/run", ghost, "unknown_state")

      none = Map.merge(fond_wire(), %{"initial" => "pending", "offers" => []})
      refused("/offers/run", none, "no_admissible_policy")
    end

    test "invalid add_provider and unknown op are typed results, not 5xx" do
      body =
        Map.merge(fond_wire(), %{
          "initial" => "pending",
          "offers" => Fond.enc([o1()]),
          "ops" => [%{"op" => "add_provider", "offer" => %{"cost" => 1}}, %{"op" => "nope"}]
        })

      {200, resp} = post("/offers/run", body)

      assert [["error", ["invalid_offer", _]], ["error", ["unknown_op", _]]] =
               resp["ok"]["results"]
    end
  end
end
