defmodule AshPPlan.POWL.VerifySagaCourtSteps do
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

  # Used by the {m,f,a} undo court; must never be reached at compile time.
  def undo_mfa(_value), do: :ok

  defmodule Record do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(%{log: log}, _ctx, opts) do
      Agent.update(log, &[{:run, opts[:tag]} | &1])
      {:ok, opts[:tag]}
    end

    @impl true
    def undo(_value, %{log: log}, _ctx, opts) do
      Agent.update(log, &[{:undo, opts[:tag]} | &1])
      :ok
    end
  end

  defmodule Fail do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(%{log: log}, _ctx, opts) do
      Agent.update(log, &[{:run, opts[:tag]} | &1])
      {:error, :boom}
    end

    @impl true
    def undo(_value, %{log: log}, _ctx, opts) do
      Agent.update(log, &[{:undo, opts[:tag]} | &1])
      :ok
    end
  end
end

defmodule AshPPlan.POWL.VerifySagaCourtDomain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    allow_unregistered? true
  end
end

defmodule AshPPlan.POWL.VerifySagaCourtResource do
  @moduledoc false
  use Ash.Resource,
    domain: AshPPlan.POWL.VerifySagaCourtDomain,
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

defmodule AshPPlan.POWL.VerifySagaCourtTest do
  @moduledoc """
  Court for `AshPPlan.POWL.Verifiers.VerifySagaCompleteness`, driven through the
  real Spark compile path: each case compiles a real `use Reactor` module with
  `AshPPlan.POWL.Extension` via `Code.compile_string/1` and asserts on the raised
  compile error (or the successful compile for controls).

  Every violation case is paired with a control differing only by the violated
  property, so a verifier that never fires (or always fires) fails the court.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.POWL.VerifySagaCourtSteps, as: S

  @res "AshPPlan.POWL.VerifySagaCourtResource"
  @handler "AshPPlan.Steps.ReversibleHandler"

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

  # Returns {:raised, message} | {:ok, module}.
  defp attempt(body) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      send(self(), {:result, do_attempt(body)})
    end)

    receive do
      {:result, result} -> result
    end
  end

  # Only verifier refusals (Spark DslError) count as a refusal; any other
  # exception (CompileError, KeyError, ...) propagates and fails the test.
  defp do_attempt(body) do
    {:ok, compile_reactor(body)}
  rescue
    e in Spark.Error.DslError -> {:raised, Exception.message(e)}
  end

  # Runs the real verifier over a real compiled reactor's dsl_state extended with
  # `[:workflow]` entities. The shipped `workflow` DSL task entity has no `name` or
  # `compensated_by` fields, so workflow-shaped entities are appended to the real
  # dsl_state via Spark's Transformer API. Returns the violation messages.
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

  defp child_reactor(steps_body, powl? \\ false) do
    mod = Module.concat(__MODULE__, "Child#{System.unique_integer([:positive])}")

    ext = if powl?, do: ", extensions: [AshPPlan.POWL.Extension]", else: ""

    Code.compile_string("""
    defmodule #{inspect(mod)} do
      use Reactor#{ext}
      input :n
      #{steps_body}
    end
    """)

    mod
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

  describe "reversible?: true step module undo/4" do
    test "module without undo/4 is refused naming the step and module" do
      refused!(
        """
        powl do
          reversible? true
        end

        step :charge, #{inspect(S.WithoutUndo)}
        """,
        ["`:charge`", inspect(S.WithoutUndo), "does not implement `Reactor.Step` `undo/4`"]
      )
    end

    test "control: module with undo/4 compiles" do
      compiles!("""
      powl do
        reversible? true
      end

      step :charge, #{inspect(S.WithUndo)}
      """)
    end

    test "control: same undo-less module compiles when reversible? is false" do
      compiles!("""
      step :charge, #{inspect(S.WithoutUndo)}
      """)
    end
  end

  describe "ReversibleHandler :inverse" do
    test "handler without :inverse is refused naming the step" do
      refused!(
        """
        powl do
          reversible? true
        end

        step :ship, {#{@handler}, forward: #{inspect(S.WithUndo)}}
        """,
        ["`#{@handler}`", "`:ship`", "missing a non-nil `:inverse`"]
      )
    end

    test "control: handler with :inverse compiles" do
      compiles!("""
      powl do
        reversible? true
      end

      step :ship, {#{@handler}, forward: #{inspect(S.WithUndo)}, inverse: #{inspect(S.WithUndo)}}
      """)
    end
  end

  describe "authorize?: false quarantine (always on)" do
    test "authorize?: false is refused even when reversible? is false" do
      refused!(
        """
        read :fetch, #{@res}, :read do
          authorize? false
        end
        """,
        ["`:fetch`", "sets `authorize?: false`", "authorization quarantine"]
      )
    end

    test "control: same step without authorize? false compiles" do
      compiles!("""
      read :fetch, #{@res}, :read
      """)
    end
  end

  describe "self compensated_by" do
    test "transition compensated by itself is refused naming the transition" do
      refused!(
        """
        powl do
          transition :pay, compensated_by: :pay
        end

        step :pay, #{inspect(S.WithUndo)}
        """,
        ["Transition `:pay`", "cannot declare itself as `compensated_by`"]
      )
    end

    test "control: transition compensated by a distinct name compiles and the verifier is silent" do
      mod =
        compiles!("""
        powl do
          transition :pay, compensated_by: :refund
        end

        step :pay, #{inspect(S.WithUndo)}
        step :refund, #{inspect(S.WithUndo)}
        """)

      assert [] ==
               AshPPlan.POWL.Verifiers.VerifySagaCompleteness.violations(mod.spark_dsl_config())
    end
  end

  describe "workflow compensation (check_workflow_saga_steps), reversible? true" do
    @rev "powl do\n  reversible? true\nend\n"

    test "mutating workflow step without compensated_by is refused" do
      msgs = workflow_violations(@rev, [wf(:pay, kind: :actuate)])
      assert has_violation?(msgs, "workflow step `:pay` must declare `compensated_by`")
    end

    test "control: compensated_by naming a mutating step with an IRI compensator is clean" do
      msgs =
        workflow_violations(@rev, [
          wf(:pay, kind: :actuate, compensated_by: :refund),
          wf(:refund, kind: :actuate, compensated_by: "urn:ap:compensation:refund")
        ])

      assert msgs == []
    end

    test "ghost compensator (unknown step) is refused, also when reversible? is false" do
      steps = [wf(:pay, kind: :actuate, compensated_by: :nowhere)]

      for body <- [@rev, "step :noop, #{inspect(S.WithoutUndo)}\n"] do
        msgs = workflow_violations(body, steps)
        assert has_violation?(msgs, "unknown `compensated_by` step `:nowhere`")
      end
    end

    test "empty IRI compensator is refused" do
      msgs = workflow_violations(@rev, [wf(:pay, kind: :actuate, compensated_by: "  ")])
      assert has_violation?(msgs, "empty `compensated_by` IRI")
    end

    test "self compensation is refused" do
      msgs = workflow_violations(@rev, [wf(:pay, kind: :actuate, compensated_by: :pay)])
      assert has_violation?(msgs, "cannot declare itself as `compensated_by`")
    end

    test "compensation cycle a -> b -> a is refused" do
      msgs =
        workflow_violations(@rev, [
          wf(:a, kind: :actuate, compensated_by: :b),
          wf(:b, kind: :actuate, compensated_by: :a)
        ])

      assert Enum.sort(msgs) == [
               "Workflow step `:a` is part of a `compensated_by` cycle; compensation would never terminate.",
               "Workflow step `:b` is part of a `compensated_by` cycle; compensation would never terminate."
             ]
    end

    test "control: chain a -> b with an IRI-compensated b has no cycle violation" do
      msgs =
        workflow_violations(@rev, [
          wf(:a, kind: :actuate, compensated_by: :b),
          wf(:b, kind: :actuate, compensated_by: "urn:ap:comp:b")
        ])

      assert msgs == []
    end

    test "silent (side_effect? false) compensator is refused; mutating compensator is not" do
      silent =
        workflow_violations(
          "powl do\n  reversible? true\n  transition :refund, label: :tau\nend\n",
          [
            wf(:pay, kind: :actuate, compensated_by: :refund),
            wf(:refund, kind: :actuate)
          ]
        )

      assert Enum.sort(silent) == [
               "0xE834_MISSING_SAGA_COMPENSATOR: Reversible POWL workflow step `:refund` must declare `compensated_by`.",
               "0xE835_TAU_STATE_LEAK: Workflow step `:pay` is compensated by `:refund`, which is a silent `:tau` step and cannot compensate."
             ]

      loud =
        workflow_violations("powl do\n  reversible? true\nend\n", [
          wf(:pay, kind: :actuate, compensated_by: :refund),
          wf(:refund, kind: :actuate, compensated_by: "urn:ap:comp:refund")
        ])

      assert loud == []
    end

    test "side_effect? false exempts a step from needing compensated_by; true requires it" do
      assert [] == workflow_violations(@rev, [wf(:peek, kind: :actuate, side_effect?: false)])

      msgs = workflow_violations(@rev, [wf(:peek, kind: :observe, side_effect?: true)])
      assert has_violation?(msgs, "workflow step `:peek` must declare `compensated_by`")
    end

    test "transition side_effect? false on a workflow step exempts it" do
      body = "powl do\n  reversible? true\n  transition :peek, side_effect?: false\nend\n"
      assert [] == workflow_violations(body, [wf(:peek, kind: :actuate)])
    end

    test "transition compensated_by satisfies a mutating workflow step" do
      body =
        "powl do\n  reversible? true\n  transition :pay, compensated_by: \"urn:ap:comp:pay\"\nend\n"

      assert [] == workflow_violations(body, [wf(:pay, kind: :actuate)])
    end
  end

  describe "inline undo shapes" do
    test "fn undo compiles; step with run fn and no undo is refused" do
      compiles!("""
      powl do
        reversible? true
      end

      step :a do
        run fn _args, _ctx -> {:ok, 1} end
        undo fn _value, _args, _ctx -> :ok end
      end
      """)

      refused!(
        """
        powl do
          reversible? true
        end

        step :a do
          run fn _args, _ctx -> {:ok, 1} end
        end
        """,
        ["Reversible POWL Saga step `:a` is missing an `undo` handler."]
      )
    end

    test "{m,f,a} undo is refused" do
      refused!(
        """
        powl do
          reversible? true
        end

        step :a do
          run fn _args, _ctx -> {:ok, 1} end
          undo {#{inspect(S)}, :undo_mfa, []}
        end
        """,
        [
          "Step `:a` has non-callable `undo`",
          "`{module, function, args}` is not accepted by Reactor"
        ]
      )
    end
  end

  describe "Ash step undo configuration" do
    defp ash_step(extra) do
      """
      powl do
        reversible? true
      end

      create :make, #{@res}, :create do
        #{extra}
      end
      """
    end

    test "control: undo :always with a destroy undo_action compiles" do
      compiles!(ash_step("undo :always\nundo_action :destroy"))
    end

    test "undo :never is refused naming the step and got value" do
      refused!(ash_step("undo :never\nundo_action :destroy"), ["`:make`", "got `:never`"])
    end

    test "missing undo_action is refused" do
      refused!(ash_step("undo :always"), ["`:make`", "requires a valid `undo_action`"])
    end

    test "unknown undo_action is refused naming the resource" do
      refused!(
        ash_step("undo :always\nundo_action :nope"),
        ["`:nope`", "is not an action of", @res]
      )
    end

    test "incompatible undo_action type (read undoing a create) is refused" do
      refused!(ash_step("undo :always\nundo_action :read"), [
        "`undo_action` `:read` (type `:read`) on step `:make` has an incompatible action type",
        "expected one of [:destroy, :update]"
      ])
    end

    test ":outside_transaction is accepted outside and refused inside a transaction" do
      compiles!(ash_step("undo :outside_transaction\nundo_action :destroy"))

      refused!(
        """
        powl do
          reversible? true
        end

        transaction :tx, [#{@res}] do
          create :make, #{@res}, :create do
            undo :outside_transaction
            undo_action :destroy
          end
        end
        """,
        ["`:make`", "outside_transaction", "inside a transaction"]
      )
    end
  end

  describe "nested constructs" do
    defp switch_body(a_mod, b_mod) do
      """
      powl do
        reversible? true
      end

      input :x

      switch :sw do
        on input(:x)
        allow_async? false

        matches? &(&1 == 1) do
          step :in_match, #{inspect(a_mod)}
        end

        default do
          step :in_default, #{inspect(b_mod)}
        end
      end
      """
    end

    test "switch: control compiles; undo-less step in match or default branch is refused" do
      compiles!(switch_body(S.WithUndo, S.WithUndo))
      refused!(switch_body(S.WithoutUndo, S.WithUndo), ["`:in_match`", "undo/4"])
      refused!(switch_body(S.WithUndo, S.WithoutUndo), ["`:in_default`", "undo/4"])
    end

    defp group_body(mod) do
      """
      powl do
        reversible? true
      end

      group :g do
        before_all fn _, _, _ -> {:ok, :ok} end
        after_all fn _ -> {:ok, :ok} end
        step :in_group, #{inspect(mod)}
      end
      """
    end

    test "group: control compiles; undo-less nested step is refused" do
      compiles!(group_body(S.WithUndo))
      refused!(group_body(S.WithoutUndo), ["`:in_group`", "undo/4"])
    end

    test "map: undo-capable step inside map is refused; silent (:tau) step is not" do
      map_body = fn mod, powl_extra ->
        """
        powl do
          reversible? true
          #{powl_extra}
        end

        input :xs

        map :m do
          source input(:xs)
          step :inner, #{inspect(mod)}
          return :inner
        end
        """
      end

      refused!(
        """
        powl do
          reversible? true
        end

        input :xs

        map :m do
          source input(:xs)

          create :inner, #{@res}, :create do
            undo :always
            undo_action :destroy
          end

          return :inner
        end
        """,
        [
          "Reactor `map` step `:m` contains mutating steps whose `undo` is not run by `Reactor.Step.Map`",
          "a `reversible?: true` Saga cannot nest mutating steps in `map`"
        ]
      )

      compiles!(map_body.(S.WithoutUndo, "transition :inner, label: :tau"))
    end

    defp recurse_body(child) do
      """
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
      """
    end

    @tag :slow
    test "recurse: reversible child compiles; irreversible child is refused" do
      good = child_reactor("step :inner, #{inspect(S.WithUndo)}")
      bad = child_reactor("step :inner, #{inspect(S.WithoutUndo)}")

      compiles!(recurse_body(good))
      refused!(recurse_body(bad), ["`:again`", "irreversible Reactor", inspect(bad)])
    end

    @tag :slow
    test "compose: irreversible child is refused; reversible child compiles" do
      bad = child_reactor("step :inner, #{inspect(S.WithoutUndo)}")
      good = child_reactor("step :inner, #{inspect(S.WithUndo)}")

      body = fn child ->
        """
        powl do
          reversible? true
        end

        input :n

        compose :sub, #{inspect(child)} do
          argument :n, input(:n)
        end
        """
      end

      compiles!(body.(good))
      refused!(body.(bad), ["`:sub`", "irreversible Reactor", inspect(bad), "1 violation(s)"])
    end

    @tag :slow
    test "compose: child with powl.reversible? false is refused; reversible? true child compiles" do
      body = fn child ->
        """
        powl do
          reversible? true
        end

        input :n

        compose :sub, #{inspect(child)} do
          argument :n, input(:n)
        end
        """
      end

      step = "step :inner, #{inspect(S.WithUndo)}"
      off = child_reactor("powl do\n reversible? false\nend\n" <> step, true)
      on = child_reactor("powl do\n reversible? true\nend\n" <> step, true)

      refused!(body.(off), ["`:sub`", inspect(off), "`powl.reversible?` is `false`"])
      compiles!(body.(on))
    end
  end

  describe "multiple violations" do
    test "are combined into one numbered error naming each" do
      msg =
        refused!(
          """
          powl do
            reversible? true
          end

          step :first, #{inspect(S.WithoutUndo)}
          step :second, #{inspect(S.WithoutUndo)}
          """,
          ["(2 violation(s))", "1. ", "2. ", "`:first`", "`:second`"]
        )

      refute msg =~ "3. "
    end
  end

  describe "round trip: undo is observed at runtime" do
    setup do
      {:ok, log} = start_supervised({Agent, fn -> [] end})
      %{log: log}
    end

    defp round_trip_module(fail?) do
      last = if fail?, do: "#{inspect(S.Fail)}", else: "#{inspect(S.Record)}"

      compiles!("""
      powl do
        reversible? true
      end

      input :log

      step :a, {#{inspect(S.Record)}, tag: :a} do
        argument :log, input(:log)
      end

      step :b, {#{inspect(S.Record)}, tag: :b} do
        argument :log, input(:log)
        wait_for :a
      end

      step :c, {#{last}, tag: :c} do
        argument :log, input(:log)
        wait_for :b
      end
      """)
    end

    test "failing third step rolls back oldest-first (a then b, Reactor executor.ex:281); failing step itself is not undone",
         %{log: log} do
      mod = round_trip_module(true)

      assert {:error, _} = Reactor.run(mod, %{log: log}, %{}, fully_reversible?: true)

      assert Enum.reverse(Agent.get(log, & &1)) ==
               [{:run, :a}, {:run, :b}, {:run, :c}, {:undo, :a}, {:undo, :b}]
    end

    test "control: all steps succeed, nothing is undone", %{log: log} do
      mod = round_trip_module(false)

      assert {:ok, :c, %Reactor{}} = Reactor.run(mod, %{log: log}, %{}, fully_reversible?: true)

      assert Enum.reverse(Agent.get(log, & &1)) == [{:run, :a}, {:run, :b}, {:run, :c}]
    end
  end

  describe "mutating Ash step marked :tau" do
    @mutating """
    create :make, #{@res}, :create do
      undo :always
      undo_action :destroy
    end
    """

    test "mutating step declared :tau under reversible? is refused naming the step" do
      refused!(
        """
        powl do
          reversible? true
          transition :make, label: :tau
        end

        #{@mutating}
        """,
        ["`:make`", "cannot be marked as a silent `:tau` step"]
      )
    end

    test "control: same mutating step without :tau compiles" do
      compiles!("""
      powl do
        reversible? true
      end

      #{@mutating}
      """)
    end
  end

  describe "compose with support_undo?: false" do
    defp child_reactor, do: child_reactor("step :inner, #{inspect(S.WithUndo)}")

    test "support_undo?: false inside a reversible saga is refused naming the compose" do
      child = child_reactor()

      refused!(
        """
        powl do
          reversible? true
        end

        compose :sub, #{inspect(child)} do
          support_undo? false
        end
        """,
        ["`:sub`", "cannot set `support_undo?: false`"]
      )
    end

    test "control: support_undo? true with a reversible child compiles" do
      child = child_reactor()

      compiles!("""
      powl do
        reversible? true
      end

      input :n

      compose :sub, #{inspect(child)} do
        argument :n, input(:n)
        support_undo? true
      end
      """)
    end
  end
end
