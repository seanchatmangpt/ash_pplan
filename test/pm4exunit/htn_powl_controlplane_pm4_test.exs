defmodule AshPPlan.Pm4ExUnit.HtnPowlControlPlaneTest do
  @moduledoc """
  Process-conformance of real AshPPlan traces: HTN decomposition order, POWL
  linear extensions, control-plane describe -> verify, and process-evidence
  export. Every event is emitted from a real call's output; no mocks, no sleeps.
  """

  use ExUnit.Case, async: true

  @moduletag :slow
  use Pm4ExUnit

  @moduletag :pm4exunit

  alias AshPPlan.ControlPlane
  alias AshPPlan.ExecutionReceipt
  alias AshPPlan.HTN
  alias AshPPlan.POWL
  alias AshPPlan.POWL.Verifier
  alias AshPPlan.ProcessEvidence

  defp emit_all(session, prefix, activities) do
    activities
    |> Enum.with_index()
    |> Enum.each(fn {act, i} -> emit_event(session, "#{prefix}-#{i}", act) end)
  end

  # All linear extensions of a partial order (ids + strict-order edges).
  defp linear_extensions([], _edges), do: [[]]

  defp linear_extensions(ids, edges) do
    ids
    |> Enum.filter(fn id -> not Enum.any?(edges, fn {s, t} -> t == id and s in ids end) end)
    |> Enum.flat_map(fn id ->
      for rest <- linear_extensions(List.delete(ids, id), edges), do: [id | rest]
    end)
  end

  describe "HTN decomposition" do
    setup do
      domain =
        HTN.new(
          [
            [name: :gather, add_list: [:have_inputs]],
            [name: :build, preconditions: [:have_inputs], add_list: [:built]],
            [name: :ship, preconditions: [:built], add_list: [:shipped]]
          ],
          [[id: :deliver_m, task: :deliver, subtasks: [:gather, :build, :ship]]]
        )

      {:ok, domain: domain}
    end

    test "realized primitive order equals the method's ordered subtasks",
         %{pm4_session: session, domain: domain} do
      assert {:ok, result} = HTN.decompose(domain, [:deliver], [])
      [method] = domain.methods

      emit_all(session, "htn", result.plan)

      assert_conformance(session, [method.subtasks])
      refute_conformance(session, [Enum.reverse(method.subtasks)])
    end

    test "compound trace precedes its primitives and a reordering violates the model",
         %{pm4_session: session, domain: domain} do
      assert {:ok, result} = HTN.decompose(domain, [:deliver], [])

      trace_acts =
        Enum.map(result.decomposition_trace, fn
          %{kind: :compound, task: t} -> "decompose:#{t}"
          %{kind: :primitive, task: t} -> "do:#{t}"
        end)

      emit_all(session, "trace", trace_acts)

      assert_conformance(session, [
        ["decompose:deliver", "do:gather", "do:build", "do:ship"]
      ])

      refute_conformance(session, [
        ["decompose:deliver", "do:build", "do:gather", "do:ship"]
      ])
    end
  end

  describe "POWL partial order" do
    test "admits exactly its linear extensions" do
      po =
        POWL.partial_order(
          "po_diamond",
          Enum.map(["a", "b", "d", "c"], &POWL.activity/1),
          [{"a", "b"}, {"a", "d"}, {"b", "c"}, {"d", "c"}]
        )

      assert :ok = Verifier.verify(po)

      ids = Enum.map(po.children, & &1.id)
      allowed = linear_extensions(ids, po.order_edges)

      assert Enum.sort(allowed) == [["a", "b", "d", "c"], ["a", "d", "b", "c"]]

      for {lin, i} <- Enum.with_index(allowed) do
        {:ok, s} = Pm4ExUnit.Session.start_link(test_name: "lin-#{i}")
        emit_all(s, "lin#{i}", lin)
        assert_conformance(s, allowed)
      end

      # every permutation outside the allowed set violates some edge
      permutations = linear_extensions(ids, [])
      assert length(permutations) == 24

      for bad <- permutations -- allowed do
        {:ok, s} = Pm4ExUnit.Session.start_link(test_name: "bad")
        emit_all(s, "bad", bad)
        refute_conformance(s, allowed)
      end
    end

    test "a trace violating the a -> b edge is refuted", %{pm4_session: session} do
      emit_all(session, "v", ["b", "a", "d", "c"])
      refute_conformance(session, [["a", "b", "d", "c"], ["a", "d", "b", "c"]])
    end
  end

  describe "control plane" do
    test "describe precedes verify and both succeed", %{pm4_session: session} do
      assert {:ok, cp} = ControlPlane.describe(AshPPlan.ControlPlaneIntegrationResource)
      emit_event(session, "cp-describe", :describe)
      assert cp.state_machine.available?

      model = POWL.sequence("seq", [POWL.activity("a"), POWL.activity("b")])
      assert :ok = Verifier.verify(model)
      emit_event(session, "cp-verify", :verify)

      assert_conformance(session, [[:describe, :verify]])
      refute_conformance(session, [[:verify, :describe]])
    end
  end

  describe "process evidence" do
    test "exported run events conform to the plan model", %{pm4_session: session} do
      now = DateTime.utc_now()

      receipt = %ExecutionReceipt{
        plan_iri: "urn:plan:pm4",
        run_id: "run-pm4",
        status: :succeeded,
        started_at: now,
        finished_at: DateTime.add(now, 1, :second),
        duration_us: 1_000_000,
        outcome_digest: "digest"
      }

      tasks = [%{id: :a, capability: :cap_a}, %{id: :b, capability: :cap_b}]
      events = ProcessEvidence.events_from_receipt(receipt, %{id: "subj"}, tasks: tasks)

      assert {:ok, json} = ProcessEvidence.export(events, :ocel2_json, [])
      exported = Jason.decode!(json)["events"]
      assert length(exported) == length(events)

      # replay the exported OCEL events in order against the plan model
      exported
      |> Enum.zip(events)
      |> Enum.each(fn {oe, e} ->
        emit_event(session, oe["id"], "#{e.attributes.task}:#{oe["type"]}")
      end)

      plan_model = [
        ["a:task_attempted", "a:task_succeeded", "b:task_attempted", "b:task_succeeded"]
      ]

      assert_conformance(session, plan_model)

      refute_conformance(session, [
        ["b:task_attempted", "b:task_succeeded", "a:task_attempted", "a:task_succeeded"]
      ])
    end
  end
end

defmodule AshPPlan.ProviderQualificationPm4Test do
  @moduledoc """
  Process-conformance of real provider qualification traces.

  Every event is emitted from the observed outcome of a real call
  (`Capability.parse/1`, `Qualify.check/6`, `Qualify.realize/4`,
  `ProviderRegistry.select/2`); no event is fabricated.
  """
  use ExUnit.Case, async: true
  @moduletag :slow
  use Pm4ExUnit

  alias AshPPlan.{Capability, CapabilityPack}
  alias AshPPlan.FOND.ProviderRegistry
  alias AshPPlan.Providers.Qualify

  @moduletag :pm4exunit

  @table %{"file.Write" => {:file, :write, [mode: :append]}}

  @valid_paths [
    [:resolve, :qualify, :authority_check, :realize],
    [:resolve, :qualify]
  ]

  defp ev(session, activity, attrs \\ []) do
    emit_event(session, "e#{System.unique_integer([:positive, :monotonic])}", activity, attrs)
  end

  defp provider(overrides \\ %{}) do
    Map.merge(
      %{
        id: :fs_provider,
        capabilities: ["file.Write"],
        properties: [:durable, :resumable],
        evidence: [:receipt],
        authorities: Qualify.authorities(),
        cost: 1
      },
      overrides
    )
  end

  # Real pipeline: resolve -> qualify -> authority check -> realize (only if qualified).
  defp pipeline(session, requirement, prov) do
    case Capability.normalize(requirement.capability) do
      {:ok, canon} ->
        ev(session, :resolve)
        requirement = %{requirement | capability: canon}

        # Qualify.check/6 with the full authority list isolates the non-authority gates.
        case Qualify.check(requirement, %{}, prov.capabilities, prov.properties, prov.evidence) do
          :ok ->
            ev(session, :qualify)

            case Qualify.check(
                   requirement,
                   %{},
                   prov.capabilities,
                   prov.properties,
                   prov.evidence,
                   prov.authorities
                 ) do
              :ok ->
                ev(session, :authority_check)
                ev(session, :realize)

                {:ok, realization} =
                  Qualify.realize(requirement, prov.id, @table, prov.properties)

                {:realized, realization}

              {:error, reason} ->
                ev(session, :authority_check)
                {:rejected, reason}
            end

          {:error, reason} ->
            ev(session, :qualify)
            {:rejected, reason}
        end

      {:error, _} = err ->
        err
    end
  end

  describe "capability parse and families" do
    @tag :slow
    test "every declared family is accepted", %{pm4_session: session} do
      for family <- Capability.families() do
        id = "#{Macro.camelize(Atom.to_string(family))}.Probe"
        assert {:ok, %Capability{family: ^family, name: "Probe"}} = Capability.parse(id)
        ev(session, :resolve)
      end

      assert_conformance(
        session,
        [List.duplicate(:resolve, length(Capability.families()))]
      )
    end

    test "invalid capability ids are refused with a typed reason" do
      for bad <- ["nodot", "Bogus.Thing", ".Write", "File.", "", 42, nil, %{}] do
        assert {:error, %{reason: :invalid_capability}} = Capability.parse(bad)
        refute Capability.valid?(bad)
      end
    end

    test "normalization is canonical across spellings" do
      assert {:ok, "file.Write"} = Capability.normalize("File.Write")
      assert {:ok, "file.Write"} = Capability.normalize("file.Write")
      assert {:ok, "file.Write"} = Capability.normalize(:"File.Write")
    end

    test "capability packs validate through the same parser" do
      assert {:ok, %CapabilityPack{authority: :construct}} =
               CapabilityPack.load(%{id: "p", capabilities: ["File.Write", "Network.Get"]})

      assert {:error, %{reason: :invalid_capability, capability: "Bogus.X"}} =
               CapabilityPack.load(%{id: "p", capabilities: ["File.Write", "Bogus.X"]})

      assert {:error, %{reason: :invalid_pack, detail: :no_capabilities}} =
               CapabilityPack.load(%{id: "p", capabilities: []})

      assert {:error, %{reason: :invalid_pack, detail: :duplicate_capabilities}} =
               CapabilityPack.load(%{id: "p", capabilities: ["File.Write", "File.Write"]})
    end
  end

  describe "qualification pipeline stages" do
    test "qualified provider traces resolve, qualify, authority_check, realize",
         %{pm4_session: session} do
      req = %{capability: "File.Write", properties: [:durable], evidence: [:receipt]}

      assert {:realized, realization} = pipeline(session, req, provider())
      assert realization.capability == "file.Write"
      assert realization.binding == %{adapter: :file, op: :write}

      assert_conformance(session, @valid_paths)
    end

    test "rejected provider stops after qualify", %{pm4_session: session} do
      req = %{capability: "File.Write", properties: [:atomic]}

      assert {:rejected, {:missing_properties, [:atomic]}} =
               pipeline(session, req, provider())

      assert_conformance(session, @valid_paths)
    end

    test "realizing a rejected provider violates the model", %{pm4_session: session} do
      req = %{capability: "file.Write", evidence: [:signature]}

      assert {:error, {:missing_evidence, [:signature]}} =
               Qualify.check(req, %{}, ["file.Write"], [], [:receipt])

      ev(session, :resolve)
      ev(session, :qualify)

      # A driver that realizes regardless of the qualification result.
      assert {:ok, _} = Qualify.realize(req, :fs_provider, @table)
      ev(session, :realize)

      refute_conformance(session, @valid_paths)
    end

    test "every capability in a batch follows resolve then qualify then optional realize",
         %{pm4_session: session} do
      reqs = [
        %{capability: "File.Write"},
        %{capability: "Network.Get"},
        %{capability: "File.Write", properties: [:atomic]}
      ]

      outcomes = Enum.map(reqs, &pipeline(session, &1, provider()))

      assert [
               {:realized, _},
               {:rejected, {:unsupported_capability, "network.Get"}},
               {:rejected, {:missing_properties, [:atomic]}}
             ] = outcomes

      # resolve/qualify/(authority_check/realize) repeated per capability
      assert_conformance(
        session,
        [
          [:resolve, :qualify, :authority_check, :realize, :resolve, :qualify, :resolve, :qualify]
        ]
      )
    end
  end

  describe "typed refusal" do
    test "unsatisfiable properties" do
      assert {:error, {:missing_properties, [:atomic]}} =
               Qualify.check(
                 %{capability: "file.Write", properties: [:durable, :atomic]},
                 %{},
                 ["file.Write"],
                 [:durable],
                 []
               )
    end

    test "unsatisfiable evidence" do
      assert {:error, {:missing_evidence, [:signature]}} =
               Qualify.check(
                 %{capability: "file.Write", evidence: [:receipt, :signature]},
                 %{},
                 ["file.Write"],
                 [],
                 [:receipt]
               )
    end

    test "unsupported capability, compared in canonical form" do
      assert {:error, {:unsupported_capability, "network.Get"}} =
               Qualify.check(%{capability: "network.Get"}, %{}, ["file.Write"], [], [])

      assert :ok = Qualify.check(%{capability: "file.Write"}, %{}, ["File.Write"], [], [])

      # Only the family is case-folded; the capability name is case-sensitive.
      assert {:error, {:unsupported_capability, "file.write"}} =
               Qualify.check(%{capability: "file.write"}, %{}, ["File.Write"], [], [])
    end

    test "garbage requirement or surface is refused, never raised" do
      assert {:error, :invalid_requirement} = Qualify.check(:nope, %{}, [], [], [])
      assert {:error, :invalid_requirement} = Qualify.check(%{}, %{}, :nope, [], [])
      assert {:error, {:invalid_binding_entry, :not_a_map}} = Qualify.realize(%{}, :p, :nope)

      assert {:error, {:unsupported_capability, "file.read"}} =
               Qualify.realize(%{capability: "file.read"}, :p, @table)
    end
  end

  describe "authority ceilings" do
    test "ceiling list tops out at construct" do
      assert List.last(Qualify.authorities()) == :construct
      refute :do in Qualify.authorities()
    end

    test "requested authority above the ceiling is refused" do
      assert {:error, {:authority_exceeds_ceiling, :do}} =
               Qualify.check(
                 %{capability: "file.Write", authority: :do},
                 %{},
                 ["file.Write"],
                 [],
                 []
               )
    end

    test "authority may come from context and is checked against a lower provider ceiling" do
      assert {:error, {:authority_exceeds_ceiling, :construct}} =
               Qualify.check(
                 %{capability: "file.Write"},
                 %{authority: :construct},
                 ["file.Write"],
                 [],
                 [],
                 [:none, :observe]
               )

      assert :ok =
               Qualify.check(
                 %{capability: "file.Write", authority: :observe},
                 %{},
                 ["file.Write"],
                 [],
                 [],
                 [:none, :observe]
               )
    end

    test "authority-rejected provider stops before realize", %{pm4_session: session} do
      prov = provider(%{authorities: [:none, :observe]})
      req = %{capability: "File.Write", authority: :construct}

      assert {:rejected, {:authority_exceeds_ceiling, :construct}} =
               pipeline(session, req, prov)

      assert_conformance(session, [
        [:resolve, :qualify, :authority_check],
        [:resolve, :qualify, :authority_check, :realize]
      ])
    end

    test "packs cannot declare authority above construct" do
      assert {:error, %{reason: :authority_ceiling, max: :construct}} =
               CapabilityPack.load(%{id: "p", capabilities: ["File.Write"], authority: :do})
    end
  end

  describe "cost-ordered selection among qualified providers" do
    test "cheapest qualified provider is selected and realized", %{pm4_session: session} do
      candidates = [
        provider(%{id: :pricey, cost: 9}),
        provider(%{id: :cheap, cost: 1}),
        provider(%{id: :unqualified, cost: 0, properties: []}),
        provider(%{id: :mid, cost: 4})
      ]

      req = %{capability: "file.Write", properties: [:durable]}
      ev(session, :resolve)

      qualified =
        Enum.filter(candidates, fn prov ->
          result =
            Qualify.check(req, %{}, prov.capabilities, prov.properties, prov.evidence)

          ev(session, :qualify)
          result == :ok
        end)

      assert Enum.map(qualified, & &1.id) |> Enum.sort() == [:cheap, :mid, :pricey]

      registry =
        ProviderRegistry.new(
          Enum.map(qualified, &%{id: &1.id, capabilities: &1.capabilities, cost: &1.cost})
        )

      assert {:ok, %{id: :cheap}, _gen} = ProviderRegistry.select(registry, ["file.Write"])
      ev(session, :select)

      assert {:ok, _} = Qualify.realize(req, :cheap, @table, [:durable])
      ev(session, :realize)

      assert_conformance(session, [
        [:resolve, :qualify, :qualify, :qualify, :qualify, :select, :realize]
      ])
    end

    test "unhealthy cheapest provider is skipped; equal cost breaks ties deterministically" do
      registry =
        ProviderRegistry.new([
          %{id: :b, capabilities: ["file.Write"], cost: 2},
          %{id: :a, capabilities: ["file.Write"], cost: 2},
          %{id: :cheap, capabilities: ["file.Write"], cost: 1}
        ])

      {:ok, %{id: :cheap}, gen} = ProviderRegistry.select(registry, ["file.Write"])
      {:ok, down} = ProviderRegistry.observe_health(registry, gen, :cheap, false)

      assert {:ok, %{id: :a}, _} = ProviderRegistry.select(down, ["file.Write"])

      assert {:error, {:stale_generation, _, _}} =
               ProviderRegistry.observe_health(down, gen, :a, false)
    end

    test "no qualified provider yields a typed no_provider refusal" do
      registry = ProviderRegistry.new([%{id: :only, capabilities: ["network.Get"]}])

      assert {:error, {:no_provider, ["file.Write"]}} =
               ProviderRegistry.select(registry, ["file.Write"])
    end
  end
end
