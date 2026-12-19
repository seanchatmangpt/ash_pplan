defmodule AshPPlan.FOND.PolicySupervisor.OffersFuzzTest do
  @moduledoc """
  Fuzz court for `AshPPlan.FOND.PolicySupervisor.Offers` under hostile offer
  shapes, kill storms, and starvation. Every admitted action/event carries
  `authority: :none`.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.FOND.PolicySupervisor.Offers

  defp domain do
    {:ok, d} =
      FOND.new(%{pending: %{attempt: [:pending, :done]}, other: %{}, done: %{}}, [:done])

    d
  end

  defp policy, do: %{pending: :attempt}

  defp offer(provider \\ :p1, extra \\ []) do
    Map.merge(%{provider: provider, policy: policy(), mode: :strong_cyclic}, Map.new(extra))
  end

  defp supervisor(offers \\ [offer()]) do
    {:ok, s} = Offers.new(domain(), :pending, offers)
    s
  end

  defp assert_typed_error({:error, reason}) do
    assert is_atom(reason) or
             (is_tuple(reason) and tuple_size(reason) >= 2 and is_atom(elem(reason, 0)))
  end

  describe "new/3 and select/3 under hostile offers" do
    test "malformed offer lists admit only valid :p1 or return typed error" do
      hostile = [
        [],
        [nil],
        [:atom],
        [42],
        ["str"],
        [%{}],
        [%{provider: nil, policy: %{pending: :attempt}}],
        [%{provider: :p1}],
        [%{provider: :p1, policy: :garbage}],
        [%{provider: :p1, policy: %{unknown_state: :attempt}}],
        [%{provider: :p1, policy: %{pending: :unknown_action}}],
        [%{provider: :p1, policy: %{pending: :attempt}, mode: :unknown_mode}],
        [%{provider: :p1, policy: %{pending: :attempt}, cost: "free"}],
        [%{provider: :p1, policy: %{pending: :attempt}, cost: nil}],
        [%{provider: :p1, policy: %{pending: :attempt}, authority: :root}],
        [offer(:p1), %{}],
        [offer(:p1), nil]
      ]

      for offers <- hostile do
        case Offers.new(domain(), :pending, offers) do
          {:ok, s} ->
            assert s.provider == :p1
            assert s.policy == policy()

          err ->
            assert_typed_error(err)
        end
      end

      assert {:error, {:unknown_state, :nope}} = Offers.new(domain(), :nope, [offer()])
      assert {:error, :no_admissible_policy} = Offers.new(domain(), :pending, [])

      bad_domain = %FOND{states: nil, goals: MapSet.new([:done]), transitions: %{}}

      assert {:error, %{reason: :invalid_domain, detail: :not_a_fond_domain}} =
               Offers.new(bad_domain, :pending, [offer()])
    end

    test "select/3 ignores garbage entries and refuses all-garbage lists" do
      garbage = [nil, :atom, 42, "x", [], %{subject: 1}, offer(:p1)]
      assert {:ok, chosen} = Offers.select(domain(), :pending, garbage)
      assert chosen == offer(:p1)

      assert {:error, :no_admissible_policy} =
               Offers.select(domain(), :pending, [nil, 42, :atom, %{}])
    end
  end

  describe "kill storm, reselect, and ranking" do
    test "provider_down preserves state on starvation, rotates by cost, and handles add/absent" do
      single = supervisor([offer(:p1)])
      assert {:error, :no_admissible_policy} = Offers.provider_down(single, :p1)
      assert single.epoch == 0 and single.provider == :p1

      assert {:error, :no_admissible_policy} = Offers.reselect(%{single | providers: %{}})

      s = supervisor([offer(:p1), offer(:p2, cost: 1), offer(:p3, cost: 2)])
      assert s.provider == :p1

      {:ok, s1} = Offers.provider_down(s, :p1)
      assert s1.provider == :p2 and s1.epoch == 1

      {:ok, s2} = Offers.provider_down(s1, :p2)
      assert s2.provider == :p3 and s2.epoch == 2

      {:ok, s2b} = Offers.provider_down(s2, :absent)
      assert s2b.provider == :p3 and s2b.epoch == 3

      assert {:error, :no_admissible_policy} = Offers.provider_down(s2, :p3)
      assert s2.provider == :p3

      {:ok, s3} = Offers.add_provider(s2, offer(:p4))
      assert Map.has_key?(s3.providers, :p4)

      {:ok, s4} = Offers.provider_down(s3, :p3)
      assert s4.provider == :p4 and s4.epoch == 3
    end

    test "strong mode outranks strong_cyclic even at higher cost" do
      {:ok, det} = FOND.new(%{a: %{go: [:b]}, b: %{}}, [:b])

      {:ok, s} =
        Offers.new(det, :a, [
          offer(:weak, cost: 0, mode: :strong_cyclic, policy: %{a: :go}),
          offer(:strong, cost: 99, mode: :strong, policy: %{a: :go})
        ])

      assert s.provider == :strong
    end
  end

  describe "observe, next_action, event, and add_provider" do
    test "observe enforces epoch/outcome/action legality and keeps authority :none" do
      s = supervisor()

      assert {:error, {:stale_epoch, 99, 0}} = Offers.observe(s, 99, :attempt, :pending)
      assert {:error, {:unknown_outcome, :nowhere}} = Offers.observe(s, 0, :attempt, :nowhere)
      assert {:error, {:stale_action, :nope, :pending}} = Offers.observe(s, 0, :nope, :pending)
      assert {:error, {:impossible_outcome, :other}} = Offers.observe(s, 0, :attempt, :other)

      assert {:ok, :continue, s1} = Offers.observe(s, 0, :attempt, :pending)
      assert {:ok, %{action: :attempt, authority: :none}} = Offers.next_action(s1)

      assert {:ok, :goal, s_goal} = Offers.observe(s1, 0, :attempt, :done)
      assert {:error, {:no_policy_action, :done}} = Offers.next_action(s_goal)
    end

    test "event keeps authority :none; add_provider rejects garbage and replaces duplicates" do
      s = supervisor()

      assert %{authority: :none, provider: :p1, state: :pending, epoch: 0} =
               Offers.event(s, :observe, %{any: :attrs})

      for bad <- [nil, :atom, 42, "x", [], %{}] do
        assert_typed_error(Offers.add_provider(s, bad))
      end

      {:ok, replaced} = Offers.add_provider(s, offer(:p1, cost: 99))
      assert replaced.providers[:p1][:cost] == 99
    end
  end
end

defmodule AshPPlan.Hardening.ReceiptsFuzzTest do
  @moduledoc """
  HARDEN fuzz court for `ExecutionReceipt` and `ReleaseReceipt`: deterministic
  digesting over hostile/cyclic terms, safe RDF/JSON projections, and head
  validation.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.{ExecutionReceipt, ReleaseReceipt}

  @now ~U[2026-10-03 00:00:00Z]

  defp observe(outcome) do
    ExecutionReceipt.observe("urn:ex:plan", :run_1, outcome, @now, System.monotonic_time())
  end

  describe "ExecutionReceipt.observe/5" do
    test "unmatched shapes observe as :unknown with stable distinguishing SHA-512 digests" do
      for garbage <- [
            nil,
            :ok,
            :error,
            {:ok},
            {:ok, :a, :b, :c},
            {"ok", 1},
            %{__struct__: Foo, status: :pending},
            3.14,
            [list: :outcome]
          ] do
        receipt = observe(garbage)
        assert receipt.status == :unknown
        assert byte_size(receipt.outcome_digest) == 128
      end

      assert observe(nil).outcome_digest == observe(nil).outcome_digest
      assert observe(nil).outcome_digest != observe({:ok}).outcome_digest

      struct_term = %{__struct__: Foo, status: :a}
      assert observe(struct_term).outcome_digest == observe(struct_term).outcome_digest
    end

    test "cyclic, huge, invalid-UTF8, unhashable, and mixed-key outcomes digest stably" do
      cyclic = %{}
      cyclic = Map.put(cyclic, :self, cyclic)
      cyclic = Map.put(cyclic, :list, [cyclic, cyclic])
      ok_cyclic = observe({:ok, cyclic})
      assert ok_cyclic.status == :succeeded and byte_size(ok_cyclic.outcome_digest) == 128
      assert ok_cyclic.outcome_digest == observe({:ok, cyclic}).outcome_digest

      reason = %{__struct__: RuntimeError, message: "boom", cyclic: nil}
      reason = Map.put(reason, :cyclic, reason)
      err_cyclic = observe({:error, reason})
      assert err_cyclic.status == :failed and byte_size(err_cyclic.outcome_digest) == 128

      blob_0 = observe({:ok, :binary.copy(<<0>>, 5 * 1024 * 1024)})
      blob_1 = observe({:ok, :binary.copy(<<1>>, 5 * 1024 * 1024)})
      assert blob_0.status == :succeeded and byte_size(blob_0.outcome_digest) == 128
      assert blob_0.outcome_digest != blob_1.outcome_digest

      bad_utf8 = {:ok, <<0xFF, 0xFE, 0x80, "partial">>}
      assert observe(bad_utf8).outcome_digest == observe(bad_utf8).outcome_digest

      unhashable = {:ok, %{fun: fn x -> x end, ref: make_ref(), pid: self()}}
      assert observe(unhashable).outcome_digest == observe(unhashable).outcome_digest

      mixed = observe({:ok, %{1 => :a, :a => 1, "s" => 2.5}})
      assert byte_size(mixed.outcome_digest) == 128
    end

    test "halted outcomes canonicalize intermediate_results order and survive garbage reactors" do
      r1 = %{state: :suspended, intermediate_results: %{"b" => 2, "a" => 1}}
      r2 = %{state: :suspended, intermediate_results: %{"a" => 1, "b" => 2}}
      r3 = %{state: :suspended, intermediate_results: %{"a" => 9, "b" => 2}}

      h1 = observe({:halted, r1})
      assert h1.status == :halted
      assert h1.outcome_digest == observe({:halted, r2}).outcome_digest
      assert h1.outcome_digest != observe({:halted, r3}).outcome_digest

      for garbage <- [nil, %{}, %{state: :suspended}, "not-a-reactor", 42] do
        receipt = observe({:halted, garbage})
        assert receipt.status == :halted and byte_size(receipt.outcome_digest) == 128
      end
    end
  end

  describe "run_identifier/1 and to_rdf/1" do
    test "run_identifier renders arbitrary terms as valid UTF-8" do
      for run_id <- [
            1,
            -2,
            3.5,
            :atom,
            "utf8 ✓",
            <<0xFF, 0xFE>>,
            {:tuple, 1},
            [1, 2, 3],
            %{map: true},
            self(),
            make_ref(),
            fn -> :ok end
          ] do
        id = ExecutionReceipt.run_identifier(run_id)
        assert is_binary(id) and String.valid?(id)
      end
    end

    test "to_rdf escapes hostile bytes and preserves one-triple-per-line N-Triples" do
      unknown = %ExecutionReceipt{
        plan_iri: "urn:ex:p",
        run_id: :r1,
        status: :whatever_unknown_atom,
        started_at: @now,
        finished_at: @now,
        duration_us: 0,
        outcome_digest: String.duplicate("ab", 32)
      }

      assert ExecutionReceipt.to_rdf(unknown) =~ ~s("whatever_unknown_atom")

      hostile = %ExecutionReceipt{
        plan_iri: "urn:ex:p\"<>{}|^`\\",
        run_id: "line1\nline2 \"quoted\"",
        status: :succeeded,
        started_at: @now,
        finished_at: @now,
        duration_us: 1,
        outcome_digest: String.duplicate("0", 64)
      }

      lines = hostile |> ExecutionReceipt.to_rdf() |> String.split("\n", trim: true)
      assert length(lines) == 12

      for line <- lines do
        assert String.ends_with?(line, " .")
        refute line =~ ~r/[\x00-\x08\x0B\x0C\x0E-\x1F]/
      end
    end
  end

  describe "ReleaseReceipt" do
    @head40 String.duplicate("a", 40)

    test "accepts 40/64-hex heads and rejects malformed heads with ArgumentError" do
      assert %ReleaseReceipt{} = ReleaseReceipt.observe(@head40)
      assert %ReleaseReceipt{} = ReleaseReceipt.observe(String.duplicate("b", 64))

      for bad <- [
            nil,
            42,
            :main,
            "",
            "HEAD",
            String.duplicate("a", 39),
            String.duplicate("a", 41),
            String.upcase(@head40),
            String.duplicate("g", 40),
            @head40 <> "\n",
            %{head: @head40}
          ] do
        assert_raise ArgumentError, fn -> ReleaseReceipt.observe(bad) end
      end

      assert_raise ArgumentError, fn ->
        ReleaseReceipt.digest("not-a-sha", "26.9.6", [{"a.ttl", "00"}])
      end
    end

    test "digest/3 is order-independent over sources and binds head/version; to_json is deterministic" do
      assert byte_size(ReleaseReceipt.digest(@head40, "26.9.6", [])) == 128

      d1 = ReleaseReceipt.digest(@head40, "v", [{"a", "1"}, {"b", "2"}])
      d2 = ReleaseReceipt.digest(@head40, "v", [{"b", "2"}, {"a", "1"}])
      assert d1 == d2
      assert d1 != ReleaseReceipt.digest(String.duplicate("c", 40), "v", [{"a", "1"}, {"b", "2"}])
      assert d1 != ReleaseReceipt.digest(@head40, "w", [{"a", "1"}, {"b", "2"}])

      receipt = ReleaseReceipt.observe(@head40)
      assert receipt.digest == ReleaseReceipt.observe(@head40).digest
      assert ReleaseReceipt.to_json(receipt) == ReleaseReceipt.to_json(receipt)
      assert ReleaseReceipt.to_json(receipt) =~ ~s("head": "#{@head40}")
    end
  end
end

defmodule AshPPlan.Workflow.Hardening.ProjectionTest do
  @moduledoc """
  Typed-refusal hardening for `AshPPlan.Workflow` models, cycle detection, and
  FOND/HDDL/P-PLAN/Reactor projections.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.Workflow.{Model, Task}
  alias AshPPlan.Workflow.Project.{FOND, HDDL, PPlan, Reactor}

  describe "Model.new/1 and validate/1 refusals" do
    test "malformed workflow attrs, tasks, and methods refuse with exact reasons" do
      task = %{id: :a, capability: "File.Write"}

      cases = [
        {:garbage, :invalid_workflow_attrs},
        {"nope", :invalid_workflow_attrs},
        {[tasks: []], :missing_workflow_name},
        {[name: 42, tasks: []], :missing_workflow_name},
        {[name: "w", tasks: :garbage], :invalid_tasks},
        {[name: "w", tasks: %{a: %{}}], :invalid_tasks},
        {[name: "w", tasks: [:atom]], :invalid_task},
        {[name: "w", tasks: [nil]], :invalid_task},
        {[name: "w", tasks: [42]], :invalid_task},
        {[name: "w", tasks: [%{capability: "File.Write"}]], :missing_task_id},
        {[name: "w", tasks: [%{id: nil, capability: "File.Write"}]], :missing_task_id},
        {[name: "w", tasks: [%{id: 42, capability: "File.Write"}]], :missing_task_id},
        {[name: "w", tasks: [%{id: :a, capability: "File.Write", bogus: 1}]],
         :unknown_task_fields},
        {[name: "w", tasks: [%{id: :a, capability: "File.Write", after: [], depends_on: []}]],
         :ambiguous_dependency_key},
        {[name: "w", tasks: [task], methods: :x], :invalid_methods},
        {[name: "w", tasks: [task], methods: [:x]], :invalid_method},
        {[name: "w", tasks: [task], methods: [%{}]], :missing_method_id},
        {[name: "w", tasks: [task], methods: [%{id: :m, bogus: 1}]], :unknown_method_fields},
        {[name: "w", tasks: [task, task]], :duplicate_tasks},
        {[name: "w", tasks: [%{id: :a, capability: "File.Write", depends_on: [:ghost]}]],
         :unknown_dependencies}
      ]

      for {attrs, reason} <- cases do
        assert {:error, %{reason: ^reason}} = Model.new(attrs)
      end

      assert {:error, %{reason: :duplicate_tasks, tasks: [:a]}} =
               Model.new(name: "w", tasks: [task, task])
    end

    test "invalid capabilities and authority above :construct fail validate/1" do
      {:ok, bad_cap} = Model.new(name: "w", tasks: [%{id: :a, capability: "not a capability"}])
      assert {:error, %{reason: :invalid_capability, tasks: [:a]}} = Model.validate(bad_cap)

      {:ok, bad_auth} =
        Model.new(name: "w", tasks: [%{id: :a, capability: "File.Write", authority: :do}])

      assert {:error, %{reason: :authority_above_ceiling, ceiling: :construct}} =
               Model.validate(bad_auth)

      assert {:ok, %Model{tasks: [], methods: []}} = Model.new(name: "empty", tasks: [])
    end
  end

  describe "cyclic dependency graphs" do
    test "refuses self-loop, 2-cycle, 3-cycle, and terminates on a 1000-node ring" do
      assert {:error, %{reason: :cyclic_dependencies, tasks: ["a"]}} =
               Model.topological_order([%Task{id: "a", depends_on: ["a"]}])

      two_cycle = [%Task{id: :a, depends_on: [:b]}, %Task{id: :b, depends_on: [:a]}]

      assert {:error, %{reason: :cyclic_dependencies, tasks: [:a, :b]}} =
               Model.topological_order(two_cycle)

      assert {:error, %{reason: :cyclic_dependencies}} =
               Model.validate(%Model{name: "cyc", tasks: two_cycle})

      three_cycle = [
        %{id: :a, capability: "File.Write", depends_on: [:b]},
        %{id: :b, capability: "File.Write", depends_on: [:c]},
        %{id: :c, capability: "File.Write", depends_on: [:a]}
      ]

      assert {:error, %{reason: :cyclic_dependencies, tasks: [:a, :b, :c]}} =
               Model.new(name: "w", tasks: three_cycle)

      ring = Enum.map(1..1000, &%Task{id: "t#{&1}", depends_on: ["t#{rem(&1, 1000) + 1}"]})
      {micros, result} = :timer.tc(fn -> Model.topological_order(ring) end)
      assert {:error, %{reason: :cyclic_dependencies}} = result
      assert micros < 2_000_000
    end
  end

  describe "FOND, HDDL, Reactor, and P-PLAN projections" do
    test "FOND projection handles non-models, empty models, cycles, and all-terminal tasks" do
      assert {:error, %{reason: :not_a_model}} = FOND.project(:garbage)
      assert {:error, %{reason: :not_a_model}} = FOND.project(%{tasks: []})

      {:ok, empty} = Model.new(name: "w", tasks: [])
      assert {:ok, %{policy: %{}}} = FOND.project(empty)

      cyclic =
        struct!(Model,
          name: "w",
          tasks: [
            %Task{id: :a, capability: "File.Write", depends_on: [:b]},
            %Task{id: :b, capability: "File.Write", depends_on: [:a]}
          ]
        )

      assert {:error, %{reason: :cyclic_dependencies}} = FOND.project(cyclic)

      {:ok, terminal_only} =
        Model.new(
          name: "w",
          tasks: [
            %{
              id: :blocked,
              capability: "File.Write",
              outcomes: [:blocked],
              terminal_outcomes: [:blocked]
            }
          ]
        )

      assert {:ok, %{policy: nil, refusal: {:unsolvable, :strong_cyclic, [[]]}}} =
               FOND.project(terminal_only)
    end

    test "HDDL parse refuses garbage inputs; render round-trips and courts :ok" do
      bad_inputs = [
        nil,
        42,
        :atom,
        "",
        "(",
        ")",
        "(((",
        "not an sexp at all",
        "(define (domain) (:method m1 :parameters ())",
        "(define (domain d) (:method m1 :task)",
        "(define (domain d) (:method m1 :task (t_a) :ordered-subtasks)",
        "(define (domain d) (:method m1 :task :parameters ())",
        "(define (domain d) (:action a :parameters () :effect (and (d-a)) :precondition"
      ]

      for input <- bad_inputs do
        assert {:error, %{reason: :hddl_parse_error}} = HDDL.parse(input)
      end

      {:ok, model} =
        Model.new(
          name: "hardening",
          tasks: [
            %{id: :observe, capability: "File.Read"},
            %{id: :write, capability: "File.Write", depends_on: [:observe]}
          ]
        )

      text = HDDL.render(model)
      assert {:ok, parsed} = HDDL.parse(text)
      assert :ok = HDDL.court(model, text)
      assert parsed.domain == "wf-hardening"
      assert Map.has_key?(parsed.actions, "t_observe")
    end

    test "Reactor projection refuses non-models, bad bindings, and unbound tasks" do
      assert {:error, %{reason: :not_a_model}} = Reactor.project(:garbage, %{})

      {:ok, m} = Model.new(name: "w", tasks: [%{id: :a, capability: "File.Write"}])
      assert {:error, %{reason: :invalid_bindings}} = Reactor.project(m, :not_bindings)
      assert {:error, %{reason: :unbound_tasks, tasks: [:a]}} = Reactor.project(m, %{})
    end

    test "P-PLAN projection preserves dependency edges" do
      {:ok, m} =
        Model.new(
          name: "w",
          tasks: [
            %{id: :b, capability: "File.Write", depends_on: [:a]},
            %{id: :a, capability: "File.Read"}
          ]
        )

      plan = PPlan.project(m)
      assert Enum.any?(plan.steps, &(&1.iri == "urn:ash-pplan:workflow:w#a"))
      assert Enum.any?(plan.steps, &(&1.iri =~ "#b" and hd(&1.predecessors) =~ ~r/#a$/))
    end
  end
end
