defmodule AshPPlan.HPF.PipelineCourtTest do
  @moduledoc """
  Red-witness court for `AshPPlan.HPF.Pipeline` (RFC-HPF-26.12.11). Each refusal is a
  one-property mutation of `PQCDomains.rollout_spec/0` (the positive control).
  """

  use ExUnit.Case, async: true

  alias AshPPlan.HPF.{LeaseLedger, Pipeline, PlanIR, PQCDomains, Refusal, StrongCyclic}

  defp spec, do: PQCDomains.rollout_spec()
  defp code({:error, %{code: c}}), do: c
  defp code(other), do: flunk("expected typed refusal, got: #{inspect(other)}")
  defp put_step(s, step), do: %{s | steps: s.steps ++ [step]}

  defp replace_step(s, id, fun) do
    %{s | steps: Enum.map(s.steps, fn step -> if step.id == id, do: fun.(step), else: step end)}
  end

  defp flip_last_hex(hex) do
    {head, last} = String.split_at(hex, -1)
    head <> if(last == "0", do: "1", else: "0")
  end

  describe "positive control" do
    test "rollout_spec admits deterministically with SHA-512 IR and profiles; unknown profile refused" do
      assert {:ok, ir} = Pipeline.run(spec())
      assert Pipeline.run(spec()) == {:ok, ir}
      assert ir.schema == "hpf-plan/26.12.11"
      assert ir.profile == "urn:oid:1.3.6.1.4.1.0.20.1"
      assert ir.policy.provenance == :verified
      assert ir.policy.verified_digest == StrongCyclic.digest(PQCDomains.hybrid_rollout_policy())
      assert ir.policy.plan_digest == PlanIR.plan_digest(ir)
      assert ir.plan_id == "hpf-" <> binary_part(ir.policy.plan_digest, 0, 16)
      assert Enum.all?(ir.leases, & &1.released)

      assert {:ok, %{profile: "urn:oid:1.3.6.1.4.1.0.20.2"}} =
               Pipeline.run(%{spec() | profile: :eu_nato_hybrid})

      assert {:error, {:unknown_profile, :bogus}} = Pipeline.run(%{spec() | profile: :bogus})
    end
  end

  describe "typed refusal courts" do
    @tag rw: 812
    test "0xE812 anti-vacuity refuses empty steps and empty spec" do
      assert {:error, %{code: 0xE812, name: "0xE812_VACUOUS_PLAN"}} =
               Pipeline.run(%{spec() | steps: []})

      assert {:error, %{code: 0xE812}} = Pipeline.run(%{})
    end

    @tag rw: 830
    test "0xE830 HTN refuses methodless root, cycle, and unreachable goal; valid HTN passes" do
      for mutated <- [
            %{spec() | htn: %{domain: PQCDomains.methodless_htn(), root: :rollout}},
            %{spec() | htn: %{domain: PQCDomains.cyclic_htn(), root: :rollout}},
            %{
              spec()
              | htn: %{
                  domain: %{PQCDomains.rollout_htn() | goal: [:never_reached]},
                  root: :rollout
                }
            }
          ] do
        assert 0xE830 == code(Pipeline.run(mutated))
      end

      assert {:ok, _} =
               Pipeline.run(%{spec() | htn: %{domain: PQCDomains.rollout_htn(), root: :rollout}})
    end

    @tag rw: 831
    test "0xE52D FOND refuses unescaped cycle, dead end, and unwinnable synthesis; valid domain admits" do
      for fond <- [
            %{
              domain: PQCDomains.retry_without_escape(),
              policy: PQCDomains.hybrid_rollout_policy(),
              provenance: :verified
            },
            %{
              domain: PQCDomains.dead_end_rollback(),
              policy: %{classical: :rotate_key},
              provenance: :verified
            },
            %{domain: PQCDomains.retry_without_escape()}
          ] do
        assert 0xE52D == code(Pipeline.run(%{spec() | fond: fond}))
      end

      assert {:ok, _} =
               Pipeline.run(%{
                 spec()
                 | fond: %{
                     domain: PQCDomains.hybrid_rollout(),
                     policy: PQCDomains.hybrid_rollout_policy(),
                     provenance: :verified
                   }
               })

      assert {:ok, ir} = Pipeline.run(%{spec() | fond: %{domain: PQCDomains.hybrid_rollout()}})
      assert ir.policy.verified_digest =~ ~r/\A[0-9a-f]{128}\z/
    end

    @tag rw: 832
    test "0xE52E cyclic choice refuses cycle and admits acyclic control" do
      assert 0xE52E ==
               code(
                 Pipeline.run(%{
                   spec()
                   | choice_edges: [{"provision", "gate"}, {"gate", "provision"}]
                 })
               )

      assert {:ok, _} =
               Pipeline.run(%{spec() | choice_edges: [{"provision", "gate"}, {"gate", "rotate"}]})
    end

    @tag rw: 833
    test "0xE833 refuses partial-order cycle, non-positive max_iterations, duplicates, and ghost edges" do
      invalid = [
        %{spec() | order_edges: spec().order_edges ++ [{"rotate", "provision"}]},
        put_step(spec(), %{id: "gate", kind: :tau}),
        %{spec() | order_edges: [{"provision", "ghost"}]}
      ]

      for mutated <- invalid, do: assert(0xE833 == code(Pipeline.run(mutated)))

      for bad <- [nil, 0, -1, "3"] do
        assert 0xE833 ==
                 code(
                   Pipeline.run(
                     replace_step(spec(), "rotate", &Map.put(&1, :max_iterations, bad))
                   )
                 )
      end

      assert {:ok, _} =
               Pipeline.run(replace_step(spec(), "rotate", &Map.put(&1, :max_iterations, 1)))
    end

    @tag rw: 834
    test "0xE834 saga refuses uncompensated, ghost, self-compensated, or unlisted compensators" do
      for mutated <- [
            put_step(spec(), %{id: "x", effect: :write}),
            put_step(spec(), %{id: "x", effect: :write, compensator: "ghost"}),
            put_step(spec(), %{id: "x", effect: :write, compensator: "x"}),
            %{spec() | known_compensators: []}
          ] do
        assert 0xE834 == code(Pipeline.run(mutated))
      end

      assert {:ok, _} = Pipeline.run(spec())
      assert {:ok, _} = Pipeline.run(put_step(spec(), %{id: "peek", effect: :none}))
    end

    @tag rw: 835
    test "0xE835 tau state leak refuses effectful or lease-holding tau step" do
      assert 0xE835 ==
               code(Pipeline.run(replace_step(spec(), "gate", &Map.put(&1, :effect, :write))))

      assert 0xE835 ==
               code(Pipeline.run(replace_step(spec(), "gate", &Map.put(&1, :lease, "lease-1"))))

      assert {:ok, _} = Pipeline.run(spec())
    end

    @tag rw: 836
    test "0xE836 refuses unstamped, tampered, or mismatched heuristic policy; valid stamp admits" do
      domain = PQCDomains.hybrid_rollout()
      policy = PQCDomains.hybrid_rollout_policy()
      base_fond = %{domain: domain, policy: policy}

      assert 0xE836 == code(Pipeline.run(%{spec() | fond: base_fond}))

      assert 0xE836 ==
               code(Pipeline.run(%{spec() | fond: Map.put(base_fond, :provenance, :heuristic)}))

      assert {:ok, stamp} = Pipeline.stamp(domain, policy)
      stamped = Map.merge(base_fond, %{provenance: :heuristic, stamp: stamp})
      assert {:ok, ir} = Pipeline.run(%{spec() | fond: stamped})
      assert ir.policy.provenance == :verified

      flipped = flip_last_hex(stamp.digest)
      refute flipped == stamp.digest

      assert 0xE836 ==
               code(
                 Pipeline.run(%{spec() | fond: %{stamped | stamp: %{stamp | digest: flipped}}})
               )

      other = %{classical: :provision_hybrid, hybrid_staged: :rotate_key, migrated: :noop}

      assert 0xE836 ==
               code(
                 Pipeline.run(%{
                   spec()
                   | fond: %{stamped | stamp: %{digest: StrongCyclic.digest(other)}}
                 })
               )
    end
  end

  describe "0xE813 lease release" do
    @tag rw: 813
    test "success and reverse-order compensation leave zero active leases; unreleased refuses" do
      {:ok, ir} = Pipeline.run(spec())

      assert {:ok, %{outcome: :completed, active_leases: 0, ledger: ok_ledger}} =
               Pipeline.execute(ir)

      assert LeaseLedger.active_leases(ok_ledger) == 0

      assert {:ok, %{outcome: :compensated, active_leases: 0, trace: trace, ledger: comp_ledger}} =
               Pipeline.execute(ir, fail_at: "rotate")

      assert LeaseLedger.active_leases(comp_ledger) == 0

      assert trace == [
               {:run, "deprovision"},
               {:run, "provision"},
               {:run, "gate"},
               {:compensate, "provision", "deprovision"},
               {:compensate, "deprovision", "provision"}
             ]

      assert {:error, %{code: 0xE813, details: %{active_leases: 1}}} =
               Pipeline.execute(ir, release_leases: false)

      assert {:error, %{code: 0xE813}} =
               Pipeline.execute(ir, fail_at: "rotate", release_leases: false)

      {:ok, no_lease_ir} = Pipeline.run(%{spec() | leases: []})
      assert {:ok, %{active_leases: 0}} = Pipeline.execute(no_lease_ir)
    end
  end

  test "toposort/2 breaks ties lexicographically and returns remaining ids on cycle" do
    assert {:ok, ["a", "b", "c"]} = Pipeline.toposort(["c", "b", "a"], [])
    assert {:ok, ["a", "c", "b"]} = Pipeline.toposort(["a", "b", "c"], [{"c", "b"}])
    assert {:cycle, ["x", "y"]} = Pipeline.toposort(["x", "y", "z"], [{"x", "y"}, {"y", "x"}])
  end

  test "coverage witness: every registry code except sjira-owned 0xE814 is witnessed" do
    witnessed =
      [
        Pipeline.run(%{spec() | htn: %{domain: PQCDomains.methodless_htn(), root: :rollout}}),
        Pipeline.run(%{
          spec()
          | fond: %{
              domain: PQCDomains.retry_without_escape(),
              policy: PQCDomains.hybrid_rollout_policy(),
              provenance: :verified
            }
        }),
        Pipeline.run(%{spec() | choice_edges: [{"provision", "gate"}, {"gate", "provision"}]}),
        Pipeline.run(%{spec() | order_edges: [{"provision", "gate"}, {"gate", "provision"}]}),
        Pipeline.run(put_step(spec(), %{id: "x", effect: :write})),
        Pipeline.run(replace_step(spec(), "gate", &Map.put(&1, :effect, :write))),
        Pipeline.run(%{
          spec()
          | fond: %{
              domain: PQCDomains.hybrid_rollout(),
              policy: PQCDomains.hybrid_rollout_policy()
            }
        }),
        Pipeline.run(%{spec() | steps: []}),
        with({:ok, ir} <- Pipeline.run(spec()), do: Pipeline.execute(ir, release_leases: false))
      ]
      |> Enum.map(&code/1)
      |> MapSet.new()

    expected = Refusal.table() |> MapSet.new(&elem(&1, 1)) |> MapSet.delete(0xE814)

    assert MapSet.subset?(expected, witnessed),
           "unwitnessed: #{inspect(MapSet.difference(expected, witnessed))}"
  end
end

defmodule AshPPlan.HPF.PowlCodesCourtSteps do
  @moduledoc false

  defmodule WithUndo do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}

    @impl true
    def undo(_value, _args, _ctx, _opts), do: :ok
  end

  defmodule WithoutUndo do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}
  end

  defmodule WfStep do
    @moduledoc false
    defstruct [:name, :compensated_by, :side_effect?, :kind]
  end
end

defmodule AshPPlan.HPF.PowlCodesCourtDomain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    allow_unregistered? true
  end
end

defmodule AshPPlan.HPF.PowlCodesCourtResource do
  @moduledoc false
  use Ash.Resource,
    domain: AshPPlan.HPF.PowlCodesCourtDomain,
    data_layer: Ash.DataLayer.Ets

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
  end

  actions do
    defaults [:read, :create, :destroy]
  end
end

defmodule AshPPlan.HPF.PowlCodesCourtTest do
  @moduledoc """
  Red-witness court for the `0xE52E` and `0xE833..0xE835` prefixes emitted by the
  POWL Spark verifiers (RFC-HPF-26.12.11), paired with differing-by-one controls.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.HPF.PowlCodesCourtSteps, as: S

  @res "AshPPlan.HPF.PowlCodesCourtResource"
  @rev "powl do\n  reversible? true\nend\n"
  @po_steps [:fetch_invoice, :approve_invoice, :archive_invoice]
  @mutating """
  create :make, #{@res}, :create do
    undo :always
    undo_action :destroy
  end
  """

  defp compile_reactor(body) do
    mod = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    Code.compile_string("""
    defmodule #{inspect(mod)} do
      use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]
      #{body}
    end
    """)

    mod
  end

  defp attempt(body) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      send(self(), {:result, do_attempt(body)})
    end)

    receive do
      {:result, result} -> result
    end
  end

  defp do_attempt(body) do
    {:ok, compile_reactor(body)}
  rescue
    e in Spark.Error.DslError ->
      {:raised, Exception.message(e)}

    e in CompileError ->
      if Exception.message(e) =~ "POWL 2.0 separability verification failed",
        do: {:raised, Exception.message(e)},
        else: reraise(e, __STACKTRACE__)
  end

  defp compiles!(body) do
    assert {:ok, mod} = attempt(body), "control should compile: #{body}"
    mod
  end

  defp refused!(body, fragments) do
    assert {:raised, msg} = attempt(body), "expected compile refusal for: #{body}"

    for fragment <- List.wrap(fragments) do
      assert msg =~ fragment, "message #{inspect(msg)} lacks #{inspect(fragment)}"
    end

    msg
  end

  defp workflow_violations(powl_body, wf_steps) do
    anchors =
      Enum.map_join([:wf_anchor | Enum.map(wf_steps, & &1.name)], "", fn n ->
        "step #{inspect(n)}, #{inspect(S.WithUndo)}\n"
      end)

    mod = compiles!(powl_body <> anchors)

    Enum.reduce(wf_steps, mod.spark_dsl_config(), fn step, acc ->
      Spark.Dsl.Transformer.add_entity(acc, [:workflow], step)
    end)
    |> AshPPlan.POWL.Verifiers.VerifySagaCompleteness.violations()
    |> Enum.map(& &1.message)
  end

  defp wf(name, opts), do: struct!(S.WfStep, [name: name] ++ opts)
  defp has_violation?(msgs, fragment), do: Enum.any?(msgs, &(&1 =~ fragment))

  defp steps(names),
    do: Enum.map_join(names, "\n", fn n -> "step :#{n}, #{inspect(S.WithUndo)}" end)

  defp cg(edges, names), do: "powl do\n  kind :choice_graph\n  #{edges}\nend\n\n#{steps(names)}\n"

  defp po(edges, names),
    do: "powl do\n  kind :partial_order\n  #{edges}\nend\n\n#{steps(names)}\n"

  describe "0xE52E cyclic choice" do
    @tag rw: 832
    test "choice_graph cycle and self-loop emit 0xE52E; acyclic and bounded loop compile" do
      msg =
        refused!(
          cg(
            "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :price_order, :screen_order\nedge :price_order, :ship_order\nedge :ship_order, :end",
            [:screen_order, :price_order, :ship_order]
          ),
          ["0xE52E_CYCLIC_CHOICE: ", "must be strictly acyclic", "cycle detected"]
        )

      assert msg =~ "kind :loop"

      refused!(
        cg(
          "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :price_order, :price_order\nedge :price_order, :end",
          [:screen_order, :price_order]
        ),
        ["0xE52E_CYCLIC_CHOICE: ", "Choice Graph self-loop `:price_order -> :price_order`"]
      )

      compiles!(
        cg(
          "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :price_order, :end",
          [:screen_order, :price_order]
        )
      )

      child = Module.concat(__MODULE__, "LoopChild#{System.unique_integer([:positive])}")

      Code.compile_string(
        "defmodule #{inspect(child)} do\n  use Reactor\n  input :n\n  step :inner, #{inspect(S.WithUndo)}\nend"
      )

      compiles!("""
      powl do
        reversible? true
        kind :loop
        do_branch :again
        redo_branch :tau
      end
      input :n
      recurse :again, #{inspect(child)} do
        argument :n, input(:n)
        exit_condition fn _ -> true end
        max_iterations 3
      end
      """)
    end
  end

  describe "0xE833 non-separable / unsound" do
    @tag rw: 833
    test "partial_order cycle (not E52E), ghost edge, and edgeless choice_graph emit 0xE833; acyclic compiles" do
      msg =
        refused!(
          po(
            "edge :fetch_invoice, :approve_invoice\nedge :approve_invoice, :archive_invoice\nedge :archive_invoice, :fetch_invoice",
            @po_steps
          ),
          ["0xE833_NON_SEPARABLE_UNSOUND: ", "must be strictly acyclic"]
        )

      refute msg =~ "0xE52E_CYCLIC_CHOICE"

      refused!(
        po("edge :fetch_invoice, :ghost_step", @po_steps),
        ["0xE833_NON_SEPARABLE_UNSOUND: ", "references an undeclared step"]
      )

      refused!(
        cg("", [:screen_order, :price_order]),
        ["0xE833_NON_SEPARABLE_UNSOUND: ", "requires explicit `edge` declarations"]
      )

      compiles!(
        po(
          "edge :fetch_invoice, :approve_invoice\nedge :approve_invoice, :archive_invoice",
          @po_steps
        )
      )
    end
  end

  describe "0xE834 saga compensator and known_compensators" do
    @tag rw: 834
    test "compile-time self-compensation and missing undo/4 emit 0xE834; controls compile" do
      refused!(
        "powl do\n  transition :pay, compensated_by: :pay\nend\nstep :pay, #{inspect(S.WithUndo)}",
        ["0xE834_MISSING_SAGA_COMPENSATOR: ", "cannot declare itself as `compensated_by`"]
      )

      refused!(
        "#{@rev}\nstep :charge, #{inspect(S.WithoutUndo)}",
        ["0xE834_MISSING_SAGA_COMPENSATOR: ", "does not implement `Reactor.Step` `undo/4`"]
      )

      compiles!("#{@rev}\nstep :charge, #{inspect(S.WithUndo)}")
    end

    @tag rw: 834
    test "workflow compensators honor known_compensators membership and legacy IRI behavior" do
      known = "powl do\n  reversible? true\n  known_compensators [:vault_release]\nend\n"

      for {body, steps, expected} <- [
            {@rev, [wf(:pay, kind: :actuate)],
             "workflow step `:pay` must declare `compensated_by`"},
            {@rev, [wf(:pay, kind: :actuate, compensated_by: :vault_release)], ":vault_release"},
            {known, [wf(:pay, kind: :actuate, compensated_by: "urn:ap:comp:ghost")],
             "neither a declared step nor a member of `known_compensators`"},
            {known, [wf(:pay, kind: :actuate, compensated_by: :ghost)],
             "0xE834_MISSING_SAGA_COMPENSATOR: "}
          ] do
        msgs = workflow_violations(body, steps)
        assert has_violation?(msgs, "0xE834_MISSING_SAGA_COMPENSATOR: ")
        assert has_violation?(msgs, expected)
      end

      assert [] ==
               workflow_violations(known, [
                 wf(:pay, kind: :actuate, compensated_by: :vault_release)
               ])

      assert [] ==
               workflow_violations(@rev, [
                 wf(:pay, kind: :actuate, compensated_by: "urn:ap:comp:pay")
               ])
    end
  end

  describe "0xE835 tau state leak" do
    @tag rw: 835
    test "mutating Ash step or compensator marked :tau emits 0xE835; controls compile" do
      refused!(
        "powl do\n  reversible? true\n  transition :make, label: :tau\nend\n#{@mutating}",
        ["0xE835_TAU_STATE_LEAK: ", "`:make`", "cannot be marked as a silent `:tau` step"]
      )

      compiles!("#{@rev}\n#{@mutating}")

      compiles!(
        "powl do\n  reversible? true\n  transition :noop, label: :tau\nend\nstep :noop, #{inspect(S.WithUndo)}"
      )

      msgs =
        workflow_violations(
          "powl do\n  reversible? true\n  transition :refund, label: :tau\nend\n",
          [wf(:pay, kind: :actuate, compensated_by: :refund), wf(:refund, kind: :actuate)]
        )

      assert has_violation?(msgs, "0xE835_TAU_STATE_LEAK: ")
      assert has_violation?(msgs, "silent `:tau` step and cannot compensate")
    end
  end
end

defmodule AshPPlan.HPF.RefusalTest do
  @moduledoc """
  Court for `AshPPlan.HPF.Refusal` (RFC-HPF-26.12.11): registry band
  0xE830 + 0xE52D..0xE52E + 0xE833..0xE836 plus reused 0xE812/0xE813/0xE814.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.HPF.Refusal

  doctest AshPPlan.HPF.Refusal

  @rows [
    {:htn_unsatisfiable, 0xE830, "0xE830_HTN_UNSATISFIABLE"},
    {:fond_not_strong_cyclic, 0xE52D, "0xE52D_FOND_NOT_STRONG_CYCLIC"},
    {:cyclic_choice, 0xE52E, "0xE52E_CYCLIC_CHOICE"},
    {:non_separable_unsound, 0xE833, "0xE833_NON_SEPARABLE_UNSOUND"},
    {:missing_saga_compensator, 0xE834, "0xE834_MISSING_SAGA_COMPENSATOR"},
    {:tau_state_leak, 0xE835, "0xE835_TAU_STATE_LEAK"},
    {:heuristic_plan_unverified, 0xE836, "0xE836_HEURISTIC_PLAN_UNVERIFIED"},
    {:vacuous, 0xE812, "0xE812_VACUOUS_PLAN"},
    {:lease_not_released, 0xE813, "0xE813_LEASE_NOT_RELEASED"},
    {:pin_drift, 0xE814, "0xE814_PIN_DRIFT"}
  ]

  test "table invariants: pinned rows, hex prefixes, unique codes/names, and lookup agreement" do
    table = Refusal.table()
    assert Enum.sort(table) == Enum.sort(@rows)
    assert length(Enum.uniq_by(table, &elem(&1, 1))) == length(table)
    assert length(Enum.uniq_by(table, &elem(&1, 2))) == length(table)

    for {reason, code, name} <- table do
      assert String.starts_with?(name, "0x" <> Integer.to_string(code, 16) <> "_")
      assert Refusal.code(reason) == code
      assert Refusal.name(reason) == name
    end
  end

  test "format/2 and error/2 produce typed payloads" do
    assert Refusal.format(:cyclic_choice, "a -> b -> a") == "0xE52E_CYCLIC_CHOICE: a -> b -> a"

    assert Refusal.format(:tau_state_leak, %{step: "gate"}) ==
             "0xE835_TAU_STATE_LEAK: " <> inspect(%{step: "gate"})

    assert {:error,
            %{
              code: 0xE834,
              name: "0xE834_MISSING_SAGA_COMPENSATOR",
              reason: :missing_saga_compensator,
              details: %{steps: ["x"]}
            }} = Refusal.error(:missing_saga_compensator, %{steps: ["x"]})

    assert {:error, %{details: nil, code: 0xE812}} = Refusal.error(:vacuous)
  end

  test "classify/1 maps structural atoms to registered reasons and rejects unknowns" do
    for {atom, reason} <- %{
          cyclic_choice_graph: :cyclic_choice,
          non_separable_block: :non_separable_unsound,
          loop_choice_body: :non_separable_unsound,
          dangling_choice_endpoint: :non_separable_unsound,
          unreachable_choice_child: :non_separable_unsound,
          not_strong_cyclic: :fond_not_strong_cyclic,
          cyclic_decomposition: :htn_unsatisfiable,
          cyclic_methods: :htn_unsatisfiable
        } do
      assert Refusal.classify(atom) == reason
      assert Enum.any?(Refusal.table(), &(elem(&1, 0) == reason))
    end

    assert Refusal.classify(:definitely_not_a_finding) == :unclassified
    assert Refusal.classify(:vacuous) == :unclassified
  end
end
