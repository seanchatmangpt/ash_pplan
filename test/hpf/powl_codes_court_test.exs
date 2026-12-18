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
  Red-witness court for the 0xE52E and 0xE833..0xE835 prefixes that the POWL Spark verifiers now carry
  (lane A of RFC-HPF-26.12.11). Every case compiles a real `use Reactor` module with
  `AshPPlan.POWL.Extension` (or runs the real saga verifier over a real compiled reactor's
  dsl_state), and each refusal is paired with a control differing by one property.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.HPF.PowlCodesCourtSteps, as: S

  @res "AshPPlan.HPF.PowlCodesCourtResource"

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
      if Exception.message(e) =~ "POWL 2.0 separability verification failed" do
        {:raised, Exception.message(e)}
      else
        reraise e, __STACKTRACE__
      end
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

    dsl =
      Enum.reduce(wf_steps, mod.spark_dsl_config(), fn step, acc ->
        Spark.Dsl.Transformer.add_entity(acc, [:workflow], step)
      end)

    dsl
    |> AshPPlan.POWL.Verifiers.VerifySagaCompleteness.violations()
    |> Enum.map(& &1.message)
  end

  defp wf(name, opts), do: struct!(S.WfStep, [name: name] ++ opts)

  defp has_violation?(msgs, fragment), do: Enum.any?(msgs, &(&1 =~ fragment))

  defp steps(names) do
    Enum.map_join(names, "\n", fn n -> "step :#{n}, #{inspect(S.WithUndo)}" end)
  end

  defp cg(edges, names) do
    """
    powl do
      kind :choice_graph
      #{edges}
    end

    #{steps(names)}
    """
  end

  defp po(edges, names) do
    """
    powl do
      kind :partial_order
      #{edges}
    end

    #{steps(names)}
    """
  end

  @rev "powl do\n  reversible? true\nend\n"

  describe "0xE52E cyclic choice (choice_graph)" do
    @tag rw: 832
    test "choice_graph cycle is refused with the E52E prefix and the cycle path" do
      msg =
        refused!(
          cg(
            """
            edge :start, :screen_order
            edge :screen_order, :price_order
            edge :price_order, :screen_order
            edge :price_order, :ship_order
            edge :ship_order, :end
            """,
            [:screen_order, :price_order, :ship_order]
          ),
          ["0xE52E_CYCLIC_CHOICE: ", "must be strictly acyclic", "cycle detected"]
        )

      assert msg =~ "kind :loop"
    end

    @tag rw: 832
    test "choice_graph self-loop is refused with the E52E prefix" do
      refused!(
        cg(
          """
          edge :start, :screen_order
          edge :screen_order, :price_order
          edge :price_order, :price_order
          edge :price_order, :end
          """,
          [:screen_order, :price_order]
        ),
        ["0xE52E_CYCLIC_CHOICE: ", "Choice Graph self-loop `:price_order -> :price_order`"]
      )
    end

    test "control: acyclic choice_graph compiles" do
      compiles!(
        cg(
          """
          edge :start, :screen_order
          edge :screen_order, :price_order
          edge :price_order, :end
          """,
          [:screen_order, :price_order]
        )
      )
    end

    test "control: kind :loop with max_iterations compiles" do
      child = Module.concat(__MODULE__, "LoopChild#{System.unique_integer([:positive])}")

      Code.compile_string("""
      defmodule #{inspect(child)} do
        use Reactor
        input :n
        step :inner, #{inspect(S.WithUndo)}
      end
      """)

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
    @po_steps [:fetch_invoice, :approve_invoice, :archive_invoice]

    @tag rw: 833
    test "partial_order cycle is refused with E833, not E52E" do
      msg =
        refused!(
          po(
            """
            edge :fetch_invoice, :approve_invoice
            edge :approve_invoice, :archive_invoice
            edge :archive_invoice, :fetch_invoice
            """,
            @po_steps
          ),
          ["0xE833_NON_SEPARABLE_UNSOUND: ", "must be strictly acyclic"]
        )

      refute msg =~ "0xE52E_CYCLIC_CHOICE"
    end

    @tag rw: 833
    test "edge to an undeclared step is refused with E833" do
      refused!(
        po("edge :fetch_invoice, :ghost_step", @po_steps),
        ["0xE833_NON_SEPARABLE_UNSOUND: ", "references an undeclared step"]
      )
    end

    @tag rw: 833
    test "choice_graph without edges is refused with E833" do
      refused!(
        cg("", [:screen_order, :price_order]),
        ["0xE833_NON_SEPARABLE_UNSOUND: ", "requires explicit `edge` declarations"]
      )
    end

    test "control: acyclic partial_order compiles" do
      compiles!(
        po(
          """
          edge :fetch_invoice, :approve_invoice
          edge :approve_invoice, :archive_invoice
          """,
          @po_steps
        )
      )
    end
  end

  describe "0xE834 saga compensator" do
    @tag rw: 834
    test "transition compensated by itself is refused with E834" do
      refused!(
        """
        powl do
          transition :pay, compensated_by: :pay
        end

        step :pay, #{inspect(S.WithUndo)}
        """,
        ["0xE834_MISSING_SAGA_COMPENSATOR: ", "cannot declare itself as `compensated_by`"]
      )
    end

    @tag rw: 834
    test "reversible step module without undo/4 is refused with E834; control with undo compiles" do
      refused!(
        """
        powl do
          reversible? true
        end

        step :charge, #{inspect(S.WithoutUndo)}
        """,
        ["0xE834_MISSING_SAGA_COMPENSATOR: ", "does not implement `Reactor.Step` `undo/4`"]
      )

      compiles!("""
      powl do
        reversible? true
      end

      step :charge, #{inspect(S.WithUndo)}
      """)
    end

    @tag rw: 834
    test "effectful workflow step with no compensated_by is refused with E834" do
      msgs = workflow_violations(@rev, [wf(:pay, kind: :actuate)])
      assert has_violation?(msgs, "0xE834_MISSING_SAGA_COMPENSATOR: ")
      assert has_violation?(msgs, "workflow step `:pay` must declare `compensated_by`")
    end

    @tag rw: 834
    test "compensated_by outside the declared steps is refused when known_compensators is empty" do
      msgs = workflow_violations(@rev, [wf(:pay, kind: :actuate, compensated_by: :vault_release)])
      assert has_violation?(msgs, "0xE834_MISSING_SAGA_COMPENSATOR: ")
      assert has_violation?(msgs, ":vault_release")
    end

    @tag rw: 834
    test "control: the same compensator listed in known_compensators is clean" do
      body = "powl do\n  reversible? true\n  known_compensators [:vault_release]\nend\n"

      assert [] ==
               workflow_violations(body, [
                 wf(:pay, kind: :actuate, compensated_by: :vault_release)
               ])
    end

    @tag rw: 834
    test "with known_compensators declared, a compensator in neither set is refused" do
      body = "powl do\n  reversible? true\n  known_compensators [:vault_release]\nend\n"

      msgs =
        workflow_violations(body, [wf(:pay, kind: :actuate, compensated_by: "urn:ap:comp:ghost")])

      assert has_violation?(msgs, "0xE834_MISSING_SAGA_COMPENSATOR: ")
      assert has_violation?(msgs, "neither a declared step nor a member of `known_compensators`")

      atom_msgs = workflow_violations(body, [wf(:pay, kind: :actuate, compensated_by: :ghost)])
      assert has_violation?(atom_msgs, "0xE834_MISSING_SAGA_COMPENSATOR: ")
    end

    test "empty known_compensators keeps the legacy behavior: IRI compensators stay clean" do
      assert [] ==
               workflow_violations(@rev, [
                 wf(:pay, kind: :actuate, compensated_by: "urn:ap:comp:pay")
               ])
    end
  end

  describe "0xE835 tau state leak" do
    @mutating """
    create :make, #{@res}, :create do
      undo :always
      undo_action :destroy
    end
    """

    @tag rw: 835
    test "mutating Ash step marked :tau is refused with E835" do
      refused!(
        """
        powl do
          reversible? true
          transition :make, label: :tau
        end

        #{@mutating}
        """,
        ["0xE835_TAU_STATE_LEAK: ", "`:make`", "cannot be marked as a silent `:tau` step"]
      )
    end

    @tag rw: 835
    test "control: the same mutating step without :tau compiles" do
      compiles!("""
      powl do
        reversible? true
      end

      #{@mutating}
      """)
    end

    @tag rw: 835
    test "control: pure (non-Ash) step marked :tau compiles" do
      compiles!("""
      powl do
        reversible? true
        transition :noop, label: :tau
      end

      step :noop, #{inspect(S.WithUndo)}
      """)
    end

    @tag rw: 835
    test "compensating through a silent :tau step is refused with E835" do
      msgs =
        workflow_violations(
          "powl do\n  reversible? true\n  transition :refund, label: :tau\nend\n",
          [
            wf(:pay, kind: :actuate, compensated_by: :refund),
            wf(:refund, kind: :actuate)
          ]
        )

      assert has_violation?(msgs, "0xE835_TAU_STATE_LEAK: ")
      assert has_violation?(msgs, "silent `:tau` step and cannot compensate")
    end
  end
end
