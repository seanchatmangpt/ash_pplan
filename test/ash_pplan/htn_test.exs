defmodule AshPPlan.HTNTest do
  use ExUnit.Case, async: true

  alias AshPPlan.HTN
  alias AshPPlan.HTN.{Action, Method}

  defp chain_domain(n) do
    tasks = Enum.map(1..n, &:"t#{&1}")

    actions =
      for {name, i} <- Enum.with_index(tasks, 1) do
        pre = if i == 1, do: [], else: [:"t#{i - 1}"]
        Action.new(name: name, preconditions: pre, add_list: [name])
      end

    method = Method.new(id: :m_chain, task: :chain, subtasks: tasks)
    {AshPPlan.htn_domain(actions, [method]), tasks}
  end

  test "HTN decomposes via precondition-admitted methods, backtracks on failure, and refuses missing preconditions" do
    actions = [
      Action.new(
        name: :ingest_wo,
        preconditions: [:tenant_bound],
        add_list: [:wo_ingested],
        cost: 1.0
      ),
      Action.new(
        name: :verify_nh3_serial,
        preconditions: [:wo_ingested, :nh3_serial_present],
        add_list: [:nh3_verified],
        cost: 2.0
      ),
      Action.new(
        name: :dispatch_vendor,
        preconditions: [:nh3_verified],
        add_list: [:dispatched],
        cost: 3.0
      ),
      Action.new(
        name: :request_nte_increase,
        preconditions: [:dispatched, :over_nte],
        add_list: [:nte_approved],
        delete_list: [:over_nte],
        cost: 5.0
      ),
      Action.new(
        name: :complete_repair,
        preconditions: [:dispatched],
        add_list: [:repair_completed],
        cost: 4.0
      ),
      Action.new(
        name: :settle_within_nte,
        preconditions: [:repair_completed, :within_nte],
        add_list: [:settled],
        cost: 1.0
      ),
      Action.new(
        name: :settle_with_change_order,
        preconditions: [:repair_completed, :nte_approved],
        add_list: [:settled],
        cost: 2.0
      )
    ]

    methods = [
      Method.new(
        id: :resolve_wo_standard,
        task: :resolve_work_order,
        preconditions: [:tenant_bound],
        priority: 10,
        subtasks: [
          :ingest_wo,
          :verify_nh3_serial,
          :dispatch_vendor,
          :complete_repair,
          :settle_within_nte
        ]
      ),
      Method.new(
        id: :resolve_wo_nte_escalation,
        task: :resolve_work_order,
        preconditions: [:tenant_bound, :over_nte],
        priority: 5,
        subtasks: [
          :ingest_wo,
          :verify_nh3_serial,
          :dispatch_vendor,
          :request_nte_increase,
          :complete_repair,
          :settle_with_change_order
        ]
      )
    ]

    domain = AshPPlan.htn_domain(actions, methods)

    {:ok, std} =
      AshPPlan.htn_plan(
        domain,
        [:resolve_work_order],
        [:tenant_bound, :nh3_serial_present, :within_nte],
        goal_state: [:settled]
      )

    assert std.status == :solved
    assert std.authority_ceiling == :none

    assert std.plan == [
             :ingest_wo,
             :verify_nh3_serial,
             :dispatch_vendor,
             :complete_repair,
             :settle_within_nte
           ]

    assert std.total_cost == 11.0
    assert MapSet.member?(std.final_state, :settled)

    # Backtracks from :resolve_wo_standard to :resolve_wo_nte_escalation.
    {:ok, esc} =
      AshPPlan.htn_plan(
        domain,
        [:resolve_work_order],
        [:tenant_bound, :nh3_serial_present, :over_nte],
        goal_state: [:settled]
      )

    assert esc.status == :solved

    assert esc.plan == [
             :ingest_wo,
             :verify_nh3_serial,
             :dispatch_vendor,
             :request_nte_increase,
             :complete_repair,
             :settle_with_change_order
           ]

    assert esc.total_cost == 17.0
    assert MapSet.member?(esc.final_state, :nte_approved)
    assert MapSet.member?(esc.final_state, :settled)

    assert {:error, %{reason: :preconditions_not_met, task: :verify_nh3_serial}} =
             AshPPlan.htn_plan(domain, [:resolve_work_order], [:tenant_bound, :within_nte],
               goal_state: [:settled]
             )
  end

  test "STRIPS planner finds shortest sequence and refuses unreachable goals" do
    actions = [
      Action.new(name: :authenticate, preconditions: [], add_list: [:authenticated], cost: 1.0),
      Action.new(
        name: :authorize,
        preconditions: [:authenticated],
        add_list: [:authorized],
        cost: 2.0
      ),
      Action.new(
        name: :capture_funds,
        preconditions: [:authorized],
        add_list: [:funds_captured],
        cost: 3.0
      )
    ]

    assert {:ok, res} = HTN.plan(MapSet.new(), MapSet.new([:funds_captured]), actions)
    assert res.planning_type == :strips
    assert res.plan == [:authenticate, :authorize, :capture_funds]
    assert res.total_cost == 6.0
    assert res.authority_ceiling == :none

    assert {:error, :no_plan_found} =
             HTN.plan(MapSet.new(), MapSet.new([:impossible_fact]), actions)
  end

  test "Workflow.Model projects to executable HTN, HDDL solve, and refuses cyclic methods" do
    assert {:ok, wf} =
             AshPPlan.Workflow.Model.new(
               name: "ServEngineDispatch",
               goal: "ServEngineDispatch",
               tasks: [
                 [id: :ingest, capability: "ServEngine.Ingest", depends_on: []],
                 [id: :match_vendor, capability: "ServEngine.Match", depends_on: [:ingest]],
                 [id: :dispatch, capability: "ServEngine.Dispatch", depends_on: [:match_vendor]]
               ],
               methods: [
                 [
                   id: :m_full_dispatch,
                   task: :execute_dispatch,
                   precondition: :tenant_active,
                   subtasks: [:ingest, :match_vendor, :dispatch]
                 ]
               ]
             )

    assert {:ok, htn, [:execute_dispatch] = roots} = AshPPlan.htn_from_workflow(wf)
    assert {:ok, solved} = AshPPlan.htn_plan(htn, roots, [:tenant_active])
    assert solved.plan == [:ingest, :match_vendor, :dispatch]
    assert MapSet.member?(solved.final_state, {:completed, :dispatch})

    assert {:error, %{reason: :no_applicable_method, task: :execute_dispatch}} =
             AshPPlan.htn_plan(htn, roots, [])

    assert {:ok, hddl_text} = AshPPlan.workflow_project(wf, :hddl)

    assert {:ok, %{status: :solved, authority_ceiling: :none}} =
             AshPPlan.hddl_solve(
               hddl_text,
               "(define (problem p) (:domain ServEngineDispatch))",
               nil,
               engine: :native,
               allow_stub_problem: true,
               initial_state: ["tenant_active"]
             )

    assert {:ok, cyclic_wf} =
             AshPPlan.Workflow.Model.new(
               name: "cyclic_wf",
               goal: "cyclic_wf",
               tasks: [
                 [id: :a, capability: "C", depends_on: []],
                 [id: :b, capability: "C", depends_on: []]
               ],
               methods: [
                 [id: :m_a, task: :a, subtasks: [:b]],
                 [id: :m_b, task: :b, subtasks: [:a]]
               ]
             )

    assert {:error, %{reason: :cyclic_methods, tasks: tasks}} =
             AshPPlan.htn_from_workflow(cyclic_wf)

    assert Enum.sort(tasks) == [:a, :b]
  end

  describe "HDDL problem files: parse, ground, native solve" do
    @domain_file Path.join(["planning", "archive", "ash_pplan_v26_9_6.hddl"])
    @problem_file Path.join(["planning", "archive", "ship_v26_9_6.hddl"])

    test "parses and natively solves archive ship_v26_9_6 problem" do
      assert {:ok, problem} =
               @problem_file |> File.read!() |> AshPPlan.Workflow.Project.HDDL.parse()

      assert problem.problem == "ship-ash-pplan-v26-9-6"
      assert problem.domain == "ash-pplan-v26-9-6"
      assert {"project-exists", "ash-pplan"} in problem.init
      assert {"deliver-release", "ash-pplan", "v26-9-6"} in problem.htn
      assert {"released", "ash-pplan", "v26-9-6"} in problem.goal

      assert {:ok, res} =
               AshPPlan.hddl_solve(File.read!(@domain_file), File.read!(@problem_file), nil,
                 engine: :native
               )

      assert res.status == :solved
      assert res.authority_ceiling == :none
      assert res.problem_file_used == true

      p = "ash-pplan"
      r = "v26-9-6"

      assert res.plan == [
               {"mark-discovered", p},
               {"mark-specified", p},
               {"mark-projected", p},
               {"mark-manufactured", p},
               {"mark-verified", p},
               {"mark-packaged", p, r},
               {"mark-released", p, r},
               {"mark-observed", p, r},
               {"mark-receipted", p, r}
             ]

      for goal <- [{"released", p, r}, {"observed", p, r}, {"receipted", p, r}] do
        assert MapSet.member?(res.final_state, goal)
      end
    end

    test "refuses stub/unparseable problems and unsupported preconditions; parses all fixture domains" do
      assert {:ok, stub_wf} =
               AshPPlan.Workflow.Model.new(
                 name: "stub_wf",
                 goal: "stub_wf",
                 tasks: [[id: :only_task, capability: "C", depends_on: []]],
                 methods: []
               )

      assert {:ok, hddl_text} = AshPPlan.workflow_project(stub_wf, :hddl)

      assert {:error, %{reason: :invalid_problem_file}} =
               AshPPlan.hddl_solve(hddl_text, "(define (problem p) (:domain wf-stub_wf))", nil,
                 engine: :native
               )

      assert {:ok, %{status: :solved, problem_file_used: false}} =
               AshPPlan.hddl_solve(hddl_text, "(define (problem p) (:domain wf-stub_wf))", nil,
                 engine: :native,
                 allow_stub_problem: true
               )

      assert {:error, %{reason: :invalid_problem_file}} =
               AshPPlan.hddl_solve("(define (domain d))", "(define (problem p) (:domain", nil,
                 engine: :native
               )

      bad_domain = """
      (define (domain bad-pre)
        (:action a :parameters () :precondition (not (foo)) :effect (and (d-a))))
      """

      assert {:error, %{reason: :hddl_parse_error, unsupported_precondition: {:list, ["not", _]}}} =
               AshPPlan.Workflow.Project.HDDL.parse(bad_domain)

      for file <- [
            "planning/ash_pplan_control_plane.hddl",
            "planning/fond_differential.hddl",
            "planning/archive/ash_pplan_v26_9_6.hddl",
            "planning/archive/ash_pplan_v26_9_7.hddl",
            "planning/examples/selfhost.hddl",
            "planning/examples/ontology_only.hddl",
            "planning/examples/qualified_fulfillment.hddl",
            "planning/examples/file_release.hddl",
            "planning/examples/ultracode.hddl"
          ] do
        assert {:ok, _parsed} = AshPPlan.Workflow.Project.HDDL.parse(File.read!(file)),
               "failed: #{file}"
      end
    end
  end

  test "decomposition bounds: depth counts method expansion, max_steps and cycles refuse typed" do
    {domain, tasks} = chain_domain(10)
    assert {:ok, %{plan: ^tasks}} = AshPPlan.htn_plan(domain, [:chain], [], max_depth: 1)

    assert {:error, %{reason: :max_steps_exceeded, steps: 5}} =
             AshPPlan.htn_plan(domain, [:chain], [], max_steps: 5)

    loop_domain =
      AshPPlan.htn_domain(
        [Action.new(name: :tick, preconditions: [], add_list: [:tocked])],
        [
          Method.new(id: :m_loop, task: :loop, subtasks: [:tock, :loop]),
          Method.new(id: :m_tock, task: :tock, subtasks: [:tick])
        ]
      )

    assert {:error, %{reason: :cyclic_decomposition, task: :loop}} =
             AshPPlan.htn_plan(loop_domain, [:loop], [])
  end

  describe "HDDL native ground-constant method heads and existential grounding" do
    test "grounds specialized ground-constant method heads" do
      domain_hddl = """
      (define (domain ground-const-specialization)
        (:predicates (ready ?t) (built ?t) (sealed ?t))
        (:task close-component :parameters (?comp ?target))
        (:method m-koala
          :parameters (?target)
          :task (close-component c1-koala ?target)
          :precondition (and (ready ?target))
          :ordered-subtasks (and
            (s1 (build-koala ?target))
            (s2 (seal-receipt ?target))))
        (:method m-powl
          :parameters (?target)
          :task (close-component c2-powl ?target)
          :precondition (and (ready ?target))
          :ordered-subtasks (and
            (s1 (seal-receipt ?target))))
        (:action build-koala
          :parameters (?target)
          :precondition (and (ready ?target))
          :effect (and (built ?target)))
        (:action seal-receipt
          :parameters (?target)
          :precondition (and (built ?target))
          :effect (and (sealed ?target))))
      """

      problem_hddl = """
      (define (problem p-koala)
        (:domain ground-const-specialization)
        (:objects c1-koala c2-powl wasm-core)
        (:init (ready wasm-core))
        (:htn :ordered-subtasks (and (t1 (close-component c1-koala wasm-core))))
        (:goal (and (sealed wasm-core))))
      """

      assert {:ok,
              %{
                status: :solved,
                plan: [{"build-koala", "wasm-core"}, {"seal-receipt", "wasm-core"}]
              }} =
               HTN.hddl_solve(domain_hddl, problem_hddl, nil, engine: :native)
    end

    test "grounds typed existential method parameters across subtype hierarchies and domain constants" do
      domain_hddl = """
      (define (domain typed-existential)
        (:requirements :typing :hierarchy)
        (:types rust_module - module module doc component - object)
        (:constants c1 - component)
        (:predicates (built ?c - component ?m - module) (documented ?c - component ?d - doc) (closed ?c - component))
        (:task close-comp :parameters (?c - component))
        (:method m-close
          :parameters (?m - module ?d - doc)
          :task (close-comp c1)
          :ordered-subtasks (and (s1 (build-mod c1 ?m)) (s2 (write-doc c1 ?d)) (s3 (finish-comp c1 ?m ?d))))
        (:action build-mod :parameters (?c - component ?m - module) :precondition (and) :effect (and (built ?c ?m)))
        (:action write-doc :parameters (?c - component ?d - doc) :precondition (and) :effect (and (documented ?c ?d)))
        (:action finish-comp :parameters (?c - component ?m - module ?d - doc)
          :precondition (and (built ?c ?m) (documented ?c ?d)) :effect (and (closed ?c))))
      """

      problem_hddl = """
      (define (problem p-existential)
        (:domain typed-existential)
        (:objects mod-alpha - rust_module doc-ref - doc)
        (:htn :ordered-subtasks (and (t1 (close-comp c1))))
        (:init)
        (:goal (and (closed c1))))
      """

      assert {:ok,
              %{
                status: :solved,
                plan: [
                  {"build-mod", "c1", "mod-alpha"},
                  {"write-doc", "c1", "doc-ref"},
                  {"finish-comp", "c1", "mod-alpha", "doc-ref"}
                ]
              }} = HTN.hddl_solve(domain_hddl, problem_hddl, nil, engine: :native)
    end

    test "refuses undeclared subtasks, unbound vars, and uninhabited existential types" do
      undeclared_subtask = """
      (define (domain undeclared-subtask)
        (:predicates (ready ?t) (done ?t))
        (:task wire-all :parameters (?t))
        (:method m-wire :parameters (?t) :task (wire-all ?t)
          :ordered-subtasks (and (s1 (run-sync-script ?t))))
        (:action noop :parameters (?t) :precondition (and (ready ?t)) :effect (and (done ?t))))
      """

      undeclared_prob = """
      (define (problem p-bad) (:domain undeclared-subtask) (:objects wasm-core)
        (:init (ready wasm-core)) (:htn :ordered-subtasks (and (t1 (wire-all wasm-core))))
        (:goal (and (done wasm-core))))
      """

      assert {:error, %{reason: :hddl_grounding_error, cause: :unknown_task}} =
               HTN.hddl_solve(undeclared_subtask, undeclared_prob, nil, engine: :native)

      unbound_domain = """
      (define (domain undeclared-existential-var)
        (:types component - object)
        (:predicates (done ?c - component))
        (:task close-comp :parameters (?c - component))
        (:method m-bad :parameters (?c - component) :task (close-comp ?c)
          :ordered-subtasks (and (s1 (do-step ?c ?undeclared_ghost))))
        (:action do-step :parameters (?c - component ?x - object) :precondition (and) :effect (and (done ?c))))
      """

      unbound_prob = """
      (define (problem p-undeclared) (:domain undeclared-existential-var) (:objects c1 - component)
        (:htn :ordered-subtasks (and (t1 (close-comp c1)))) (:init) (:goal (and (done c1))))
      """

      assert {:error, %{reason: :hddl_grounding_error, cause: {:unbound_var, "undeclared_ghost"}}} =
               HTN.hddl_solve(unbound_domain, unbound_prob, nil, engine: :native)

      uninhabited_domain = """
      (define (domain uninhabited-type-domain)
        (:types component ghost_type - object)
        (:predicates (done ?c - component))
        (:task close-comp :parameters (?c - component))
        (:method m-ghost :parameters (?g - ghost_type) :task (close-comp c1)
          :ordered-subtasks (and (s1 (do-step c1 ?g))))
        (:action do-step :parameters (?c - component ?g - ghost_type) :precondition (and) :effect (and (done ?c))))
      """

      uninhabited_prob = """
      (define (problem p-uninhabited) (:domain uninhabited-type-domain) (:objects c1 - component)
        (:htn :ordered-subtasks (and (t1 (close-comp c1)))) (:init) (:goal (and (done c1))))
      """

      assert {:error, %{reason: :no_applicable_method}} =
               HTN.hddl_solve(uninhabited_domain, uninhabited_prob, nil, engine: :native)
    end

    @beam4pm_domain_path Path.expand(
                           "../../../beam4pm/docs/jira/v26.9.10/hddl/wire-koala-ferroplan.domain.hddl",
                           __DIR__
                         )
    @beam4pm_problem_path Path.expand(
                            "../../../beam4pm/docs/jira/v26.9.10/hddl/wire-koala-ferroplan.problem.hddl",
                            __DIR__
                          )
    @beam4pm_present File.regular?(@beam4pm_domain_path) and File.regular?(@beam4pm_problem_path)

    unless @beam4pm_present do
      IO.puts(
        :stderr,
        "LOUD_SKIP: beam4pm wire-koala-ferroplan HDDL files absent at " <>
          "#{@beam4pm_domain_path} / #{@beam4pm_problem_path} (excluded via :external_oracle)"
      )

      @tag :external_oracle
    end

    test "solves real beam4pm wire-koala-ferroplan HDDL domain natively when present on disk" do
      assert {:ok, result} =
               HTN.hddl_solve(
                 File.read!(@beam4pm_domain_path),
                 File.read!(@beam4pm_problem_path),
                 nil,
                 engine: :native,
                 max_depth: 256
               )

      assert result.status == :solved
      assert length(result.plan) == 55

      assert Enum.any?(result.plan, &match?({"run-sync-script", "c7-network-routes", _}, &1))
    end
  end
end

defmodule AshPPlan.PlanlawTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Planlaw
  alias AshPPlan.Planlaw.Adapter
  alias AshPPlan.Planlaw.Codec
  alias AshPPlan.POWL
  alias AshPPlan.POWL.Verifiers.VerifySeparability

  describe "Green Witnesses (real zero-import zero-alloc planlaw_wasm.wasm)" do
    test "verify_artifact/0 and verify_ni_artifact/0 admit 179,864 B wafer with SHA-512 NI pin and 11 exports" do
      assert Planlaw.default_wasm_bytes() == 179_864
      assert Planlaw.max_wasm_bytes() == 524_288

      assert {:ok, meta} = Planlaw.verify_artifact()
      assert meta.ni_sha512 == Planlaw.default_ni_sha512()
      assert meta.byte_size == 179_864
      assert meta.byte_size <= Planlaw.max_wasm_bytes()
      assert meta.import_count == 0
      assert Planlaw.required_exports() -- meta.exports == []
      refute Map.has_key?(meta, :bytes)
      assert Planlaw.available?()

      assert {:ok, ni_meta} = Planlaw.verify_ni_artifact()
      assert ni_meta.ni_sha512 == Planlaw.default_ni_sha512()
      assert byte_size(ni_meta.bytes) == 179_864
    end

    test "abi_version/0 and execute(:planlaw_abi_version, <<>>) execute inside real Wasmex" do
      assert {:ok, abi_ver} = Planlaw.abi_version()
      assert is_integer(abi_ver) and abi_ver >= 1

      assert {:ok, result} = Planlaw.execute(:planlaw_abi_version, <<>>)
      assert result.engine == :planlaw
      assert result.standing == :alive
      assert result.value == %{abi_version: abi_ver}
      assert result.evidence.executed == true
      assert result.evidence.wasm_ni_sha512 == Planlaw.default_ni_sha512()
      assert result.evidence.import_count == 0
    end

    test "exec_slice/2 and exec_slice/3 execute real planlaw_exec binary slice-v1 on zero-import WASM" do
      sese_root = POWL.sequence("seq", [POWL.activity("a"), POWL.tau("t1"), POWL.activity("b")])
      {:ok, sese_payload} = VerifySeparability.encode_powl_sese_payload(sese_root, %{"a" => true})

      slice_frame = Codec.encode_request(0x0316, sese_payload)

      assert {:ok, out_bytes} = Planlaw.exec_slice(slice_frame)
      assert is_binary(out_bytes)
      assert byte_size(out_bytes) > 0

      assert {:ok, ^out_bytes} = Planlaw.exec_slice(0x0316, sese_payload, [])
    end

    test "Supervisor precompiles shared Wasmex.Module, disables hot-path recycle, and exposes memory_pages/1" do
      sup_name = :"PlanlawUnitSup_#{System.unique_integer([:positive])}"
      pool_name = :"PlanlawUnitPool_#{System.unique_integer([:positive])}"

      {:ok, sup} =
        AshPPlan.Planlaw.Supervisor.start_link(
          name: sup_name,
          pool_name: pool_name,
          pool_size: 2,
          max_calls: 4
        )

      Process.unlink(sup)

      on_exit(fn ->
        try do
          if Process.alive?(sup), do: Supervisor.stop(sup, :normal, 5_000)
        catch
          :exit, _ -> :ok
        end
      end)

      assert {:ok, stats_before} = Adapter.Wasmex.pool_stats(pool_name)
      assert stats_before.pool_size == 2
      assert stats_before.active_workers == 2
      assert stats_before.hot_path_worker_recycle == false
      assert stats_before.precompile_shared_wasm_module == true
      assert Enum.all?(stats_before.workers, &(&1.shared_module? == true))

      assert {:ok, pages_before} = Adapter.Wasmex.memory_pages(pool_name)
      assert pages_before == 2 * 169

      sese_root = POWL.sequence("seq", [POWL.activity("a"), POWL.tau("t1"), POWL.activity("b")])
      {:ok, sese_payload} = VerifySeparability.encode_powl_sese_payload(sese_root, %{"a" => true})

      for _ <- 1..20 do
        assert {:ok, resp} =
                 AshPPlan.Planlaw.Engine.call_slice(0x0316, sese_payload, pool: pool_name)

        assert byte_size(resp) > 0
      end

      assert {:ok, pages_after} = Adapter.Wasmex.memory_pages(pool_name)
      assert pages_after - pages_before == 0

      assert {:ok, stats_after} = Adapter.Wasmex.pool_stats(pool_name)
      assert stats_after.total_calls == 20
      assert stats_after.total_recycles == 0
    end
  end

  describe "Red Witnesses (fail-closed SHA-512 refusals)" do
    test "RW-1 (0xE882): refuses 1-char ni:///sha-512; digest mismatch and malformed URI" do
      valid_ni = Planlaw.default_ni_sha512()
      <<"ni:///sha-512;", first::binary-size(1), rest::binary>> = valid_ni
      flipped = if first == "A", do: "B", else: "A"
      bad_ni = "ni:///sha-512;" <> flipped <> rest

      assert {:error, %{code: :"0xE882", reason: :digest_mismatch, expected: ^bad_ni}} =
               Planlaw.verify_artifact(expected_ni_sha512: bad_ni)

      assert {:error, %{code: :"0xE882", reason: :digest_mismatch}} =
               Planlaw.abi_version(expected_ni_sha512: bad_ni)

      assert {:error, %{code: :"0xE882", reason: :invalid_ni_sha512}} =
               Planlaw.verify_artifact(expected_ni_sha512: "ni:///sha-512;too_short")
    end

    test "RW-2 (0xE501): refuses WASM binary with non-zero Section 2 imports" do
      # Minimal valid WASM header + Section 2 (Import section) with 1 import entry.
      # Payload: count=1, module="m", name="f", kind=0x00 (func), type_idx=0
      import_payload = <<1, 1, "m", 1, "f", 0x00, 0>>

      wasm_with_import =
        <<0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00, 2, byte_size(import_payload)>> <>
          import_payload

      ni = Planlaw.compute_ni_sha512(wasm_with_import)

      tmp_path =
        Path.join(
          System.tmp_dir!(),
          "ash_pplan_rw2_import_#{System.unique_integer([:positive])}.wasm"
        )

      File.write!(tmp_path, wasm_with_import)
      on_exit(fn -> File.rm(tmp_path) end)

      assert {:error, %{code: :"0xE501", reason: :forbidden_wasm_imports, import_count: 1}} =
               Planlaw.verify_artifact(wasm_path: tmp_path, expected_ni_sha512: ni)
    end

    test "RW-3 (0xE501): refuses minimal zero-import WASM binary missing required exports" do
      minimal_wasm = <<0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00>>
      minimal_ni = Planlaw.compute_ni_sha512(minimal_wasm)

      tmp_path =
        Path.join(
          System.tmp_dir!(),
          "ash_pplan_rw3_minimal_#{System.unique_integer([:positive])}.wasm"
        )

      File.write!(tmp_path, minimal_wasm)
      on_exit(fn -> File.rm(tmp_path) end)

      assert {:error, %{code: :"0xE501", reason: :missing_required_exports, missing: missing}} =
               Planlaw.verify_artifact(
                 wasm_path: tmp_path,
                 expected_ni_sha512: minimal_ni
               )

      assert Enum.sort(missing) == Enum.sort(Planlaw.required_exports())
    end

    test "RW-4 (0xE605): refuses execution cleanly when Planlaw engine is unavailable" do
      refute Planlaw.available?(available?: false)

      assert {:error,
              %{code: :"0xE605", reason: :unsupported, detail: :planlaw_engine_not_available}} =
               Planlaw.abi_version(available?: false)

      assert {:error,
              %{code: :"0xE605", reason: :unsupported, detail: :planlaw_engine_not_available}} =
               Planlaw.exec_slice(<<0, 1, 2, 3>>, available?: false)

      assert {:error,
              %{code: :"0xE605", reason: :unsupported, detail: :planlaw_engine_not_available}} =
               Planlaw.execute(:planlaw_abi_version, <<>>, available?: false)
    end
  end
end

defmodule AshPPlan.StandingMalformedEventsTest do
  @moduledoc """
  Receipt evidence over an unexportable event list still yields a status for ex4pm and never
  crashes; the ex4pm status stays in its closed vocabulary.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Standing

  @cmds [%{cmd: "mix test", cwd: "/tmp", exit: 0}]
  @vocab ["valid", "invalid", "unsupported", "error"]

  defp run_fixture(id, event) do
    %{
      run_id: id,
      repo: "ash_pplan",
      head: String.duplicate("a", 40),
      base: String.duplicate("b", 40),
      events: [event],
      model: %{tasks: [%{id: :admit, depends_on: []}]},
      selection: %{admit: :p1},
      fond_gates: [],
      execution: {%{}, %{}},
      consequence: [],
      observation: %{}
    }
  end

  test "malformed event timestamp yields no ocel2 digest and a vocabulary ex4pm status" do
    bad = %Event{
      id: "run:r1/admit",
      activity: "task_succeeded",
      timestamp: "not-a-datetime",
      objects: [{"WorkflowRun", "run:r1", "run"}],
      attributes: %{task: "admit", seq: 1, provider: "p1", outcome: nil},
      subject_id: "subject-1"
    }

    assert {:error, %{reason: :invalid_timestamp}} =
             AshPPlan.ProcessEvidence.export([bad], :ocel2_json)

    assert {:ok, receipt} = Standing.receipt(run_fixture("r1", bad), replay_commands: @cmds)
    evidence = receipt.replay.evidence
    assert Map.keys(evidence) == [:ex4pm]
    assert evidence.ex4pm in @vocab
  end

  test "event whose export raises records ocel2_error instead of crashing" do
    bad = %Event{
      id: "run:r2/admit",
      activity: "task_succeeded",
      timestamp: ~U[2026-11-26 00:00:00Z],
      objects: [:not_an_object_tuple],
      attributes: %{task: "admit", seq: 1, provider: "p1", outcome: nil},
      subject_id: "subject-2"
    }

    assert {:ok, receipt} = Standing.receipt(run_fixture("r2", bad), replay_commands: @cmds)
    evidence = receipt.replay.evidence
    refute Map.has_key?(evidence, :ocel2_sha512)
    assert is_binary(evidence.ocel2_error) and evidence.ocel2_error != ""
    assert evidence.ex4pm in @vocab
  end
end

defmodule AshPPlan.StateMirrorTest do
  use ExUnit.Case, async: true

  alias AshPPlan.StateMirror

  defp start_mirror!(opts) do
    {:ok, pid} = StateMirror.start_link(opts)
    on_exit(fn -> if Process.alive?(pid), do: StateMirror.stop(pid) end)
    pid
  end

  defp start_mirror_sup!(children) do
    {:ok, sup} = Supervisor.start_link(children, strategy: :one_for_one)

    on_exit(fn ->
      try do
        if Process.alive?(sup), do: Supervisor.stop(sup)
      catch
        :exit, _ -> :ok
      end
    end)

    sup
  end

  defp await_until(fun, timeout_ms \\ 1_000) do
    do_await_until(fun, System.monotonic_time(:millisecond) + timeout_ms)
  end

  defp do_await_until(fun, deadline) do
    case fun.() do
      {:ok, value} ->
        {:ok, value}

      :retry ->
        if System.monotonic_time(:millisecond) >= deadline do
          {:error, :timeout}
        else
          :erlang.yield()
          do_await_until(fun, deadline)
        end
    end
  end

  test "starts real :gen_statem with 4-tuple (O*, T, Δ, π(Δ)) and refuses invalid participant_id" do
    pid =
      start_mirror!(
        participant_id: "participant-alpha",
        initial_o_star: %{role: "planner", step: 0}
      )

    assert {:active, _data} = :sys.get_state(pid)
    assert {%{role: "planner", step: 0}, [], %{}, %{}} = StateMirror.state_tuple(pid)

    status = StateMirror.status(pid)
    assert %{participant_id: "participant-alpha", state: :active, seq: 0} = status
    assert is_binary(status.head_digest)

    Process.flag(:trap_exit, true)
    assert {:error, {:invalid_participant_id, ""}} = StateMirror.start_link(participant_id: "")
    assert {:error, {:invalid_participant_id, nil}} = StateMirror.start_link([])
  end

  describe "atomic delta projection and policy enforcement" do
    test "updates O*, hash-chains T, records Δ and π(Δ), and rolls back on projector error" do
      projector = fn delta, o_star, id ->
        {:ok, %{who: id, keys: delta |> Map.keys() |> Enum.sort(), total_keys: map_size(o_star)}}
      end

      pid = start_mirror!(participant_id: "participant-beta", projector: projector)

      assert {:ok, %{seq: 1, tuple: {%{a: 1, b: 2}, [_], %{a: 1, b: 2}, pi1}}} =
               StateMirror.apply_delta(pid, %{a: 1, b: 2})

      assert pi1 == %{who: "participant-beta", keys: [:a, :b], total_keys: 2}

      assert {:ok,
              %{
                seq: 2,
                digest: digest2,
                tuple: {%{a: 1, b: 20, c: 30}, [e1, e2], %{b: 20, c: 30}, pi2}
              }} =
               StateMirror.apply_delta(pid, %{b: 20, c: 30})

      assert pi2 == %{who: "participant-beta", keys: [:b, :c], total_keys: 3}
      assert e2.prev_digest == e1.digest
      assert e2.digest == digest2

      failing = fn
        %{trigger_fail: true}, _o -> {:error, :projection_rejected}
        delta, _o -> {:ok, %{ok_keys: Map.keys(delta)}}
      end

      atomic_pid =
        start_mirror!(
          participant_id: "participant-atomic",
          initial_o_star: %{safe: true},
          projector: failing
        )

      before_tuple = StateMirror.state_tuple(atomic_pid)

      assert {:error, :projection_rejected} =
               StateMirror.apply_delta(atomic_pid, %{trigger_fail: true, leaked: "nope"})

      assert StateMirror.state_tuple(atomic_pid) == before_tuple
      assert StateMirror.status(atomic_pid).seq == 0
    end

    test "enforces deny_keys, redact_keys, allow_keys, and custom policy functions" do
      policy_pid =
        start_mirror!(
          participant_id: "participant-policy",
          policy: %{
            deny_keys: [:raw_secret, :admin_override],
            redact_keys: [:api_token],
            redacted_value: "[REDACTED]"
          }
        )

      assert {:error, {:policy_denied_keys, [:raw_secret]}} =
               StateMirror.apply_delta(policy_pid, %{raw_secret: "xyz", ok: 1})

      assert {%{}, [], %{}, %{}} = StateMirror.state_tuple(policy_pid)

      assert {:ok, %{tuple: {o_star, _t, delta, _pi}}} =
               StateMirror.apply_delta(policy_pid, %{api_token: "tok_live_123", status: "ready"})

      assert o_star == %{api_token: "[REDACTED]", status: "ready"}
      assert delta == %{api_token: "[REDACTED]", status: "ready"}

      allow_pid =
        start_mirror!(
          participant_id: "participant-allow",
          policy: %{allow_keys: [:step, :status]}
        )

      assert {:error, {:policy_disallowed_keys, [:extra, :forbidden]}} =
               StateMirror.apply_delta(allow_pid, %{step: 1, extra: true, forbidden: "no"})

      assert {%{}, [], %{}, %{}} = StateMirror.state_tuple(allow_pid)

      assert {:ok, %{seq: 1, tuple: {%{step: 1, status: "ok"}, _, _, _}}} =
               StateMirror.apply_delta(allow_pid, %{step: 1, status: "ok"})

      custom_pid =
        start_mirror!(
          participant_id: "participant-fn",
          policy: fn _o, delta, _id ->
            if Map.get(delta, :score, 0) < 0,
              do: {:error, :negative_score_refused},
              else: {:ok, Map.drop(delta, [:transient_debug])}
          end
        )

      assert {:error, :negative_score_refused} = StateMirror.apply_delta(custom_pid, %{score: -5})

      assert {:ok, %{tuple: {%{score: 42}, _, _, _}}} =
               StateMirror.apply_delta(custom_pid, %{score: 42, transient_debug: "drop-me"})
    end

    test "refuses non-map deltas and malformed policy/projector return values atomically" do
      pid =
        start_mirror!(participant_id: "participant-invalid", initial_o_star: %{baseline: true})

      before_tuple = StateMirror.state_tuple(pid)
      before_status = StateMirror.status(pid)

      for bad <- [nil, [:a, 1], "not-a-map", 42, :atom_delta] do
        assert {:error, {:invalid_delta, :expected_map}} = StateMirror.apply_delta(pid, bad)
      end

      assert StateMirror.state_tuple(pid) == before_tuple
      assert StateMirror.status(pid).seq == before_status.seq
      assert StateMirror.status(pid).head_digest == before_status.head_digest
      assert {:ok, %{seq: 1}} = StateMirror.apply_delta(pid, %{valid: :ok})

      bad_policy =
        start_mirror!(
          participant_id: "participant-bad-pol",
          policy: fn
            _o, delta, _id when map_size(delta) == 0 -> {:ok, delta}
            _o, _delta, _id -> :unexpected_return
          end
        )

      assert {:error, {:invalid_policy_return, :unexpected_return}} =
               StateMirror.apply_delta(bad_policy, %{a: 1})

      assert {%{}, [], %{}, %{}} = StateMirror.state_tuple(bad_policy)

      bad_proj =
        start_mirror!(
          participant_id: "participant-bad-proj",
          projector: fn _d, _o -> :not_a_tuple end
        )

      assert {:error, {:invalid_projector_return, :not_a_tuple}} =
               StateMirror.apply_delta(bad_proj, %{a: 1})

      assert {%{}, [], %{}, %{}} = StateMirror.state_tuple(bad_proj)
    end
  end

  test "park, resume, seal lifecycle and deterministic snapshot export" do
    pid = start_mirror!(participant_id: "participant-life")
    assert {:ok, %{state: :parked, parked_on: "step_up"}} = StateMirror.park(pid, "step_up")
    assert {:error, {:invalid_state, :parked}} = StateMirror.apply_delta(pid, %{x: 1})

    assert {:error, {:unexpected_signal, expected: "step_up", got: "wrong"}} =
             StateMirror.resume(pid, "wrong", %{})

    assert {:ok, %{state: :active, resumed_by: "step_up"}} =
             StateMirror.resume(pid, "step_up", %{approved: true})

    assert {:ok, _} = StateMirror.apply_delta(pid, %{x: 1})
    assert {:ok, %{state: :sealed}} = StateMirror.seal(pid)
    assert {:error, {:invalid_state, :sealed}} = StateMirror.apply_delta(pid, %{x: 2})
    assert {:error, {:invalid_state, :sealed}} = StateMirror.park(pid, "again")
    assert {:error, {:invalid_state, :sealed}} = StateMirror.seal(pid)

    p1 = start_mirror!(participant_id: "participant-det")
    p2 = start_mirror!(participant_id: "participant-det")
    {:ok, _} = StateMirror.apply_delta(p1, %{z: 3, a: 1, m: %{y: 2, x: 1}})
    {:ok, _} = StateMirror.apply_delta(p2, %{a: 1, m: %{x: 1, y: 2}, z: 3})
    {:ok, exp1} = StateMirror.export_snapshot(p1)
    {:ok, exp2} = StateMirror.export_snapshot(p2)
    assert exp1.json == exp2.json
    assert exp1.digest == exp2.digest
    assert exp1.snapshot.schema == "ash_pplan.state_mirror.snapshot.v1"
    assert exp1.snapshot.seq == 1
  end

  describe "crash recovery and B = 1 isolation" do
    test "supervisor restarts crashed mirror, keeps clean stop stopped, and recovers O* from snapshot" do
      crash_name = :"state_mirror_crash_#{System.unique_integer([:positive])}"

      start_mirror_sup!([
        {StateMirror,
         participant_id: "participant-crash-sup",
         name: {:local, crash_name},
         initial_o_star: %{boot: :clean}}
      ])

      pid1 = Process.whereis(crash_name)
      assert {:ok, %{seq: 1}} = StateMirror.apply_delta(crash_name, %{step: 1})
      ref = Process.monitor(pid1)
      Process.exit(pid1, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid1, :killed}, 1_000

      assert {:ok, pid2} =
               await_until(fn ->
                 case Process.whereis(crash_name) do
                   pid when is_pid(pid) and pid != pid1 -> {:ok, pid}
                   _ -> :retry
                 end
               end)

      assert pid2 != pid1
      assert %{state: :active, seq: 0} = StateMirror.status(crash_name)
      assert {%{boot: :clean}, [], %{}, %{}} = StateMirror.state_tuple(crash_name)

      assert {:ok, %{seq: 1, tuple: {%{boot: :clean, recovered: true}, [_], _, _}}} =
               StateMirror.apply_delta(crash_name, %{recovered: true})

      stop_name = :"state_mirror_stop_#{System.unique_integer([:positive])}"

      stop_sup =
        start_mirror_sup!([{StateMirror, participant_id: "clean", name: {:local, stop_name}}])

      spid = Process.whereis(stop_name)
      sref = Process.monitor(spid)
      assert :ok = StateMirror.stop(spid)
      assert_receive {:DOWN, ^sref, :process, ^spid, :normal}, 1_000

      assert {:ok, :undefined} =
               await_until(fn ->
                 case Supervisor.which_children(stop_sup) do
                   [{_, ^spid, :worker, [StateMirror]}] -> :retry
                   [{_, child_pid, :worker, [StateMirror]}] -> {:ok, child_pid}
                 end
               end)

      assert Process.whereis(stop_name) == nil

      # Snapshot O* recovery after kill
      {:ok, old_pid} =
        StateMirror.start_link(participant_id: "snap-rec", initial_o_star: %{phase: "init"})

      assert {:ok, _} = StateMirror.apply_delta(old_pid, %{phase: "running", count: 3})
      {:ok, exported} = StateMirror.export_snapshot(old_pid)

      Process.flag(:trap_exit, true)
      old_ref = Process.monitor(old_pid)
      Process.exit(old_pid, :kill)
      assert_receive {:DOWN, ^old_ref, :process, ^old_pid, :killed}, 1_000
      assert_receive {:EXIT, ^old_pid, :killed}, 1_000

      new_pid =
        start_mirror!(
          participant_id: exported.snapshot.participant_id,
          initial_o_star: exported.snapshot.o_star
        )

      assert {%{phase: "running", count: 3}, [], %{}, %{}} = StateMirror.state_tuple(new_pid)

      assert {:ok, %{seq: 1, tuple: {%{phase: "recovered", count: 3}, [entry], _, _}}} =
               StateMirror.apply_delta(new_pid, %{phase: "recovered"})

      assert is_binary(entry.digest) and is_binary(entry.prev_digest)
    end

    test "crashing or sealing one participant mirror preserves siblings (B = 1)" do
      suffix = System.unique_integer([:positive])
      [na, nb, nc] = Enum.map([:a, :b, :c], &:"sm_b1_#{&1}_#{suffix}")

      start_mirror_sup!([
        {StateMirror, participant_id: "b1-a", name: {:local, na}, initial_o_star: %{owner: "a"}},
        {StateMirror, participant_id: "b1-b", name: {:local, nb}, initial_o_star: %{owner: "b"}},
        {StateMirror, participant_id: "b1-c", name: {:local, nc}, initial_o_star: %{owner: "c"}}
      ])

      pa = Process.whereis(na)
      pb = Process.whereis(nb)
      pc = Process.whereis(nc)

      assert {:ok, _} = StateMirror.apply_delta(na, %{step: 1})
      assert {:ok, _} = StateMirror.apply_delta(nb, %{step: 2, token: "b-intact"})
      assert {:ok, _} = StateMirror.apply_delta(nc, %{step: 3})
      assert {:ok, %{state: :parked}} = StateMirror.park(nc, "await_approval")

      b_before = {StateMirror.state_tuple(nb), StateMirror.status(nb)}
      c_before = {StateMirror.state_tuple(nc), StateMirror.status(nc)}

      ref_a = Process.monitor(pa)
      Process.exit(pa, :kill)
      assert_receive {:DOWN, ^ref_a, :process, ^pa, :killed}, 1_000

      assert {:ok, _pa2} =
               await_until(fn ->
                 case Process.whereis(na) do
                   pid when is_pid(pid) and pid != pa -> {:ok, pid}
                   _ -> :retry
                 end
               end)

      assert Process.whereis(nb) == pb
      assert Process.whereis(nc) == pc
      assert {StateMirror.state_tuple(nb), StateMirror.status(nb)} == b_before
      assert {StateMirror.state_tuple(nc), StateMirror.status(nc)} == c_before
      assert {:ok, %{seq: 2}} = StateMirror.apply_delta(nb, %{after_crash: true})
      assert {:ok, %{state: :active}} = StateMirror.resume(nc, "await_approval", %{})

      iso_a =
        start_mirror!(
          participant_id: "iso-a",
          initial_o_star: %{tenant: "alpha"},
          policy: %{deny_keys: [:forbidden]}
        )

      iso_b = start_mirror!(participant_id: "iso-b", initial_o_star: %{tenant: "beta"})
      b_init = {StateMirror.state_tuple(iso_b), StateMirror.status(iso_b)}

      assert {:ok, _} = StateMirror.apply_delta(iso_a, %{secret: "a-only"})

      assert {:error, {:policy_denied_keys, [:forbidden]}} =
               StateMirror.apply_delta(iso_a, %{forbidden: true})

      assert {:ok, %{state: :parked}} = StateMirror.park(iso_a, "gate")
      assert {:ok, %{state: :sealed}} = StateMirror.seal(iso_a)

      assert {StateMirror.state_tuple(iso_b), StateMirror.status(iso_b)} == b_init

      assert {:ok, %{seq: 1, tuple: {%{tenant: "beta", ok: true}, [_], _, _}}} =
               StateMirror.apply_delta(iso_b, %{ok: true})
    end
  end
end
