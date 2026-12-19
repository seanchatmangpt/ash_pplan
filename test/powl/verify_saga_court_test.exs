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

  defmodule RaisingCan do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}

    @impl true
    def can?(_step, _capability), do: raise("can? exploded")
  end

  defmodule ReversibleCan do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}

    @impl true
    def can?(_step, :undo), do: true
    def can?(_step, _capability), do: false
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
  Court for `AshPPlan.POWL.Verifiers.VerifySagaCompleteness` (including X9a/X9b/X9c
  residuals), driven through the real Spark compile path and verified at runtime
  with a real Reactor rollback log. Every refusal is paired with a differing-by-one control.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.POWL.VerifySagaCourtSteps, as: S

  @res "AshPPlan.POWL.VerifySagaCourtResource"
  @handler "AshPPlan.Steps.ReversibleHandler"
  @rev "powl do\n  reversible? true\nend\n"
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

  # Only verifier refusals (Spark DslError) count; other exceptions fail loudly.
  defp do_attempt(body) do
    {:ok, compile_reactor(body)}
  rescue
    e in Spark.Error.DslError -> {:raised, Exception.message(e)}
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

  # Shipped `workflow` DSL entity lacks `name`/`compensated_by`; attach structs to real dsl_state.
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

  defp compose_body(child_source, extra \\ "") do
    """
    #{@rev}
    input :n

    compose :sub, #{child_source} do
      argument :n, input(:n)
      #{extra}
    end
    """
  end

  defp ash_step(extra) do
    """
    #{@rev}
    create :make, #{@res}, :create do
      #{extra}
    end
    """
  end

  describe "compile-time saga checks and controls" do
    test "controls compile across undo, handler, quarantine, transition, inline undo, and :tau" do
      controls = [
        "#{@rev}\nstep :charge, #{inspect(S.WithUndo)}",
        "step :charge, #{inspect(S.WithoutUndo)}",
        "#{@rev}\nstep :charge, #{inspect(S.ReversibleCan)}",
        "step :charge, #{inspect(S.RaisingCan)}",
        "#{@rev}\nstep :ship, {#{@handler}, forward: #{inspect(S.WithUndo)}, inverse: #{inspect(S.WithUndo)}}",
        "read :fetch, #{@res}, :read",
        "powl do\n  transition :pay, compensated_by: :refund\nend\nstep :pay, #{inspect(S.WithUndo)}\nstep :refund, #{inspect(S.WithUndo)}",
        "#{@rev}\nstep :a do\n  run fn _args, _ctx -> {:ok, 1} end\n  undo fn _value, _args, _ctx -> :ok end\nend",
        ash_step("undo :always\nundo_action :destroy"),
        ash_step("undo :outside_transaction\nundo_action :destroy"),
        "#{@rev}\n#{@mutating}"
      ]

      for body <- controls do
        mod = compiles!(body)

        assert [] ==
                 AshPPlan.POWL.Verifiers.VerifySagaCompleteness.violations(mod.spark_dsl_config())
      end
    end

    test "refusals fire with exact step and reason diagnostics" do
      cases = [
        {"#{@rev}\nstep :charge, #{inspect(S.WithoutUndo)}",
         ["`:charge`", inspect(S.WithoutUndo), "does not implement `Reactor.Step` `undo/4`"]},
        {"#{@rev}\nstep :charge, #{inspect(S.WithoutUndo)}",
         ["`:charge`", "(`can?(step, :undo)` is `false`)"]},
        {"#{@rev}\nstep :charge, #{inspect(S.RaisingCan)}", ["`:charge`", inspect(S.RaisingCan)]},
        {"#{@rev}\nstep :ship, {#{@handler}, forward: #{inspect(S.WithUndo)}}",
         ["`#{@handler}`", "`:ship`", "missing a non-nil `:inverse`"]},
        {"read :fetch, #{@res}, :read do\n  authorize? false\nend",
         ["`:fetch`", "sets `authorize?: false`", "authorization quarantine"]},
        {"powl do\n  transition :pay, compensated_by: :pay\nend\nstep :pay, #{inspect(S.WithUndo)}",
         ["Transition `:pay`", "cannot declare itself as `compensated_by`"]},
        {"#{@rev}\nstep :a do\n  run fn _args, _ctx -> {:ok, 1} end\nend",
         ["Reversible POWL Saga step `:a` is missing an `undo` handler."]},
        {"#{@rev}\nstep :a do\n  run fn _args, _ctx -> {:ok, 1} end\n  undo {#{inspect(S)}, :undo_mfa, []}\nend",
         [
           "Step `:a` has non-callable `undo`",
           "`{module, function, args}` is not accepted by Reactor"
         ]},
        {ash_step("undo :never\nundo_action :destroy"), ["`:make`", "got `:never`"]},
        {ash_step("undo :always"), ["`:make`", "requires a valid `undo_action`"]},
        {ash_step("undo :always\nundo_action :nope"), ["`:nope`", "is not an action of", @res]},
        {ash_step("undo :always\nundo_action :read"),
         [
           "`undo_action` `:read` (type `:read`) on step `:make` has an incompatible action type",
           "expected one of [:destroy, :update]"
         ]},
        {"#{@rev}\ntransaction :tx, [#{@res}] do\n  create :make, #{@res}, :create do\n    undo :outside_transaction\n    undo_action :destroy\n  end\nend",
         ["`:make`", "outside_transaction", "inside a transaction"]},
        {"powl do\n  reversible? true\n  transition :make, label: :tau\nend\n#{@mutating}",
         ["`:make`", "cannot be marked as a silent `:tau` step"]}
      ]

      for {body, fragments} <- cases, do: refused!(body, fragments)
    end

    test "multiple violations combine into one numbered error naming each" do
      msg =
        refused!(
          "#{@rev}\nstep :first, #{inspect(S.WithoutUndo)}\nstep :second, #{inspect(S.WithoutUndo)}",
          ["(2 violation(s))", "1. ", "2. ", "`:first`", "`:second`"]
        )

      refute msg =~ "3. "
    end
  end

  describe "workflow compensation (check_workflow_saga_steps)" do
    test "controls are clean" do
      clean_cases = [
        {@rev,
         [
           wf(:pay, kind: :actuate, compensated_by: :refund),
           wf(:refund, kind: :actuate, compensated_by: "urn:ap:compensation:refund")
         ]},
        {@rev,
         [
           wf(:a, kind: :actuate, compensated_by: :b),
           wf(:b, kind: :actuate, compensated_by: "urn:ap:comp:b")
         ]},
        {@rev, [wf(:peek, kind: :actuate, side_effect?: false)]},
        {"powl do\n  reversible? true\n  transition :peek, side_effect?: false\nend\n",
         [wf(:peek, kind: :actuate)]},
        {"powl do\n  reversible? true\n  transition :pay, compensated_by: \"urn:ap:comp:pay\"\nend\n",
         [wf(:pay, kind: :actuate)]}
      ]

      for {body, steps} <- clean_cases, do: assert(workflow_violations(body, steps) == [])
    end

    test "violations name the offending step and defect" do
      cases = [
        {@rev, [wf(:pay, kind: :actuate)], "workflow step `:pay` must declare `compensated_by`"},
        {@rev, [wf(:peek, kind: :observe, side_effect?: true)],
         "workflow step `:peek` must declare `compensated_by`"},
        {@rev, [wf(:pay, kind: :actuate, compensated_by: :nowhere)],
         "unknown `compensated_by` step `:nowhere`"},
        {"step :noop, #{inspect(S.WithoutUndo)}\n",
         [wf(:pay, kind: :actuate, compensated_by: :nowhere)],
         "unknown `compensated_by` step `:nowhere`"},
        {@rev, [wf(:pay, kind: :actuate, compensated_by: "  ")], "empty `compensated_by` IRI"},
        {@rev, [wf(:pay, kind: :actuate, compensated_by: :pay)],
         "cannot declare itself as `compensated_by`"}
      ]

      for {body, steps, fragment} <- cases do
        msgs = workflow_violations(body, steps)

        assert Enum.any?(msgs, &(&1 =~ fragment)),
               "expected #{inspect(fragment)} in #{inspect(msgs)}"
      end
    end

    test "compensation cycle and silent :tau compensator emit exact diagnostics" do
      cycle =
        workflow_violations(@rev, [
          wf(:a, kind: :actuate, compensated_by: :b),
          wf(:b, kind: :actuate, compensated_by: :a)
        ])

      assert Enum.sort(cycle) == [
               "Workflow step `:a` is part of a `compensated_by` cycle; compensation would never terminate.",
               "Workflow step `:b` is part of a `compensated_by` cycle; compensation would never terminate."
             ]

      silent =
        workflow_violations(
          "powl do\n  reversible? true\n  transition :refund, label: :tau\nend\n",
          [wf(:pay, kind: :actuate, compensated_by: :refund), wf(:refund, kind: :actuate)]
        )

      assert Enum.sort(silent) == [
               "0xE834_MISSING_SAGA_COMPENSATOR: Reversible POWL workflow step `:refund` must declare `compensated_by`.",
               "0xE835_TAU_STATE_LEAK: Workflow step `:pay` is compensated by `:refund`, which is a silent `:tau` step and cannot compensate."
             ]
    end
  end

  describe "nested constructs and X9a/X9c child reactors" do
    defp switch_body(a_mod, b_mod) do
      """
      #{@rev}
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

    defp group_body(mod) do
      """
      #{@rev}
      group :g do
        before_all fn _, _, _ -> {:ok, :ok} end
        after_all fn _ -> {:ok, :ok} end
        step :in_group, #{inspect(mod)}
      end
      """
    end

    test "switch and group enforce undo/4 inside nested branches" do
      compiles!(switch_body(S.WithUndo, S.WithUndo))
      refused!(switch_body(S.WithoutUndo, S.WithUndo), ["`:in_match`", "undo/4"])
      refused!(switch_body(S.WithUndo, S.WithoutUndo), ["`:in_default`", "undo/4"])

      compiles!(group_body(S.WithUndo))
      refused!(group_body(S.WithoutUndo), ["`:in_group`", "undo/4"])
    end

    test "map refuses mutating steps and allows silent :tau steps" do
      refused!(
        """
        #{@rev}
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

      compiles!("""
      powl do
        reversible? true
        transition :inner, label: :tau
      end

      input :xs

      map :m do
        source input(:xs)
        step :inner, #{inspect(S.WithoutUndo)}
        return :inner
      end
      """)
    end

    test "recurse, compose, and X9a/X9c child reactors" do
      good = child_reactor("step :inner, #{inspect(S.WithUndo)}")
      bad = child_reactor("step :inner, #{inspect(S.WithoutUndo)}")

      powl_off =
        child_reactor(
          "powl do\n  reversible? false\nend\nstep :inner, #{inspect(S.WithUndo)}",
          true
        )

      powl_on =
        child_reactor(
          "powl do\n  reversible? true\nend\nstep :inner, #{inspect(S.WithUndo)}",
          true
        )

      recurse_body = fn child ->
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

      compiles!(recurse_body.(good))
      refused!(recurse_body.(bad), ["`:again`", "irreversible Reactor", inspect(bad)])

      compiles!(compose_body(inspect(good)))
      compiles!(compose_body(inspect(good), "support_undo? true"))
      compiles!(compose_body(inspect(powl_on)))
      compiles!("input :n\n\ncompose :sub, #{inspect(bad)} do\n  argument :n, input(:n)\nend\n")

      refused!(compose_body(inspect(bad)), [
        "`:sub`",
        "embeds irreversible Reactor `#{inspect(bad)}`",
        "(1 violation(s))"
      ])

      refused!(compose_body(inspect(powl_off)), [
        "`:sub`",
        inspect(powl_off),
        "`powl.reversible?` is `false`"
      ])

      refused!(compose_body(inspect(S.WithUndo)), [
        "`:sub`",
        inspect(S.WithUndo),
        ":not_a_reactor"
      ])

      refused!(
        "#{@rev}\ncompose :sub, #{inspect(good)} do\n  support_undo? false\nend",
        ["`:sub`", "cannot set `support_undo?: false`"]
      )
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
      #{@rev}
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

    test "failing third step rolls back oldest-first; success performs no undo", %{log: log} do
      assert {:error, _} =
               Reactor.run(round_trip_module(true), %{log: log}, %{}, fully_reversible?: true)

      assert Enum.reverse(Agent.get(log, & &1)) ==
               [{:run, :a}, {:run, :b}, {:run, :c}, {:undo, :a}, {:undo, :b}]

      Agent.update(log, fn _ -> [] end)

      assert {:ok, :c, %Reactor{}} =
               Reactor.run(round_trip_module(false), %{log: log}, %{}, fully_reversible?: true)

      assert Enum.reverse(Agent.get(log, & &1)) == [{:run, :a}, {:run, :b}, {:run, :c}]
    end
  end
end

defmodule AshPPlan.POWL.VerifySeparabilityCourtSteps do
  @moduledoc false

  defmodule TaskStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts), do: {:ok, Keyword.get(opts, :value, :executed)}

    @impl true
    def undo(_value, _args, _ctx, _opts), do: :ok
  end

  defmodule Child do
    @moduledoc false
    use Reactor
    step :inner, AshPPlan.POWL.VerifySeparabilityCourtSteps.TaskStep
  end

  defmodule PowlChild do
    @moduledoc false
    use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]

    powl do
      kind :partial_order
    end

    step :inner, AshPPlan.POWL.VerifySeparabilityCourtSteps.TaskStep
  end
end

defmodule AshPPlan.POWL.VerifySeparabilityCourtTest do
  @moduledoc """
  Court for `AshPPlan.POWL.Verifiers.VerifySeparability`, driven through the real
  Spark compile path (`Code.compile_string/1`). Every kind (`:partial_order`,
  `:choice_graph`, `:loop`) pairs compiling controls with exact falsifiers.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.POWL.VerifySeparabilityCourtSteps, as: S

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
      if String.starts_with?(inspect(e.module), inspect(__MODULE__)),
        do: {:raised, Exception.message(e)},
        else: reraise(e, __STACKTRACE__)

    e in CompileError ->
      if Exception.message(e) =~ "POWL 2.0 separability verification failed",
        do: {:raised, Exception.message(e)},
        else: reraise(e, __STACKTRACE__)
  end

  defp compiles!(label, body) do
    assert {:ok, mod} = attempt(body), "control #{label} should compile:\n#{body}"
    mod
  end

  defp refused!(label, body, fragments, opts \\ []) do
    assert {:raised, msg} = attempt(body), "expected compile refusal for #{label}:\n#{body}"

    for fragment <- List.wrap(fragments) do
      assert msg =~ fragment, "#{label}: message #{inspect(msg)} lacks #{inspect(fragment)}"
    end

    case Keyword.fetch(opts, :count) do
      {:ok, n} ->
        assert violation_count(msg) == n, "#{label}: violation count in #{inspect(msg)}"

      :error ->
        :ok
    end

    msg
  end

  defp violation_count(msg) do
    case Regex.run(~r/failed \((\d+) violation\(s\)\)/, msg) do
      [_, n] -> String.to_integer(n)
      nil -> 1
    end
  end

  defp steps(names) do
    Enum.map_join(names, "\n", fn n -> "step :#{n}, #{inspect(S.TaskStep)}" end)
  end

  describe ":partial_order" do
    @po_steps [:fetch_invoice, :approve_invoice, :archive_invoice]

    defp po(edges, step_names \\ @po_steps) do
      "powl do\n  kind :partial_order\n  #{edges}\nend\n\n#{steps(step_names)}\n"
    end

    defp po_with_args(fetch_arg, approve_arg) do
      """
      powl do
        kind :partial_order
      end

      step :fetch_invoice, #{inspect(S.TaskStep)} do
        #{fetch_arg}
      end

      step :approve_invoice, #{inspect(S.TaskStep)} do
        #{approve_arg}
      end
      """
    end

    defp po_async(allow_async_line, step_opts) do
      """
      powl do
        kind :partial_order
        #{allow_async_line}
      end

      step :fetch_invoice, #{inspect(S.TaskStep)}#{step_opts}
      step :approve_invoice, #{inspect(S.TaskStep)}#{step_opts}
      """
    end

    test "controls compile" do
      for {label, body} <- [
            {"acyclic chain",
             po("edge :fetch_invoice, :approve_invoice\nedge :approve_invoice, :archive_invoice")},
            {"data dep via result",
             po_with_args("", "argument :upstream, result(:fetch_invoice)")},
            {"transition over declared step", po("transition :fetch_invoice, label: :tau")},
            {"allow_async? false with sync steps",
             po_async("allow_async? false", ", async?: false")},
            {"allow_async? true with default async", po_async("allow_async? true", "")},
            {"composing valid POWL child",
             "powl do\n  kind :partial_order\nend\ncompose :sub_flow, #{inspect(S.PowlChild)}"}
          ] do
        compiles!(label, body)
      end
    end

    test "falsifiers refuse with exact diagnostics and counts" do
      cases = [
        {"cycle",
         po(
           "edge :fetch_invoice, :approve_invoice\nedge :approve_invoice, :archive_invoice\nedge :archive_invoice, :fetch_invoice"
         ),
         [
           "must be strictly acyclic",
           "cycle detected: :approve_invoice -> :archive_invoice -> :fetch_invoice -> :approve_invoice"
         ], []},
        {"self-loop",
         po("edge :fetch_invoice, :approve_invoice\nedge :approve_invoice, :approve_invoice"),
         "Partial Order self-loop `:approve_invoice -> :approve_invoice` violates irreflexivity",
         []},
        {"duplicate edge",
         po("edge :fetch_invoice, :approve_invoice\nedge :fetch_invoice, :approve_invoice"),
         "Duplicate Partial Order edge `:fetch_invoice -> :approve_invoice`", []},
        {"ghost edge", po("edge :fetch_invoice, :ghost_step"),
         "Partial Order edge `:fetch_invoice -> :ghost_step` references an undeclared step", []},
        {"start sentinel edge", po("edge :start, :fetch_invoice"),
         [
           "sentinels `:start` / `:end` are forbidden in `:partial_order` edges",
           "`:start -> :fetch_invoice`"
         ], []},
        {"direct start -> end", po("edge :start, :end"),
         "forbidden in `:partial_order` edges (`:start -> :end`)", []},
        {"multi-fault (3)",
         po(
           "edge :fetch_invoice, :fetch_invoice\nedge :fetch_invoice, :approve_invoice\nedge :fetch_invoice, :approve_invoice\nedge :approve_invoice, :ghost_step"
         ),
         [
           "separability verification failed",
           "self-loop `:fetch_invoice -> :fetch_invoice`",
           "Duplicate Partial Order edge `:fetch_invoice -> :approve_invoice`",
           "`:approve_invoice -> :ghost_step` references an undeclared step"
         ], [count: 3]},
        {"data-dep cycle",
         po_with_args(
           "argument :upstream, result(:approve_invoice)",
           "argument :upstream, result(:fetch_invoice)"
         ), "cycle detected: :approve_invoice -> :fetch_invoice -> :approve_invoice", [count: 1]},
        {"self data-dep", po_with_args("argument :me, result(:fetch_invoice)", ""),
         "Step `:fetch_invoice` depends on itself, violating Partial Order irreflexivity",
         [count: 1]},
        {"undeclared data-dep", po_with_args("argument :up, result(:ghost_step)", ""),
         "Step `:fetch_invoice` references undeclared upstream step `:ghost_step`", [count: 1]},
        {"undeclared transition", po("transition :ghost_step, label: :tau"),
         "POWL transition `:ghost_step` does not match any declared step", [count: 1]},
        {"allow_async? false with async steps", po_async("allow_async? false", ""),
         [
           "separability verification failed",
           "Step `:fetch_invoice` must set `async?: false` when `powl.allow_async?` is `false`",
           "Step `:approve_invoice` must set `async?: false` when `powl.allow_async?` is `false`"
         ], [count: 2]},
        {"violating POWL child refused at own compile",
         "powl do\n  kind :choice_graph\nend\n#{steps([:only_step])}",
         "requires explicit `edge` declarations connecting `:start` to `:end`", [count: 1]}
      ]

      for {label, body, fragments, opts} <- cases, do: refused!(label, body, fragments, opts)
    end
  end

  describe ":choice_graph" do
    @cg_steps [:screen_order, :price_order]

    defp cg(edges, step_names \\ @cg_steps) do
      "powl do\n  kind :choice_graph\n  #{edges}\nend\n\n#{steps(step_names)}\n"
    end

    defp nested_switch(extra_powl, extra_steps) do
      """
      powl do
        kind :choice_graph
        edge :start, :route
        edge :route, :end
        #{extra_powl}
      end

      input :flag

      switch :route do
        on input(:flag)

        matches? &is_nil/1 do
          step :on_match, #{inspect(S.TaskStep)}
        end

        default do
          step :on_default, #{inspect(S.TaskStep)}
        end

        allow_async? false
      end

      #{extra_steps}
      """
    end

    defp route_switch(opts) do
      default =
        if opts[:default?],
          do: "default do\n  step :on_default, #{inspect(S.TaskStep)}\nend",
          else: ""

      allow = if opts[:sync?], do: "allow_async? false", else: ""

      """
      powl do
        kind :choice_graph
        edge :start, :route
        edge :route, :end
      end

      input :flag

      switch :route do
        on input(:flag)

        matches? &is_nil/1 do
          step :on_match, #{inspect(S.TaskStep)}
        end

        #{default}
        #{allow}
      end
      """
    end

    test "controls compile" do
      for {label, body} <- [
            {"linear start -> end",
             cg(
               "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :price_order, :end"
             )},
            {"two guarded branches to end",
             cg(
               "edge :start, :screen_order\nedge :screen_order, :price_order, guard: :ok\nedge :screen_order, :end, guard: :reject\nedge :price_order, :end"
             )},
            {"transition over nested switch step [needs verifier lane]",
             nested_switch("transition :on_match, label: :tau", "")},
            {"sync switch with default branch", route_switch(default?: true, sync?: true)}
          ] do
        compiles!(label, body)
      end
    end

    test "falsifiers refuse with exact diagnostics and counts" do
      cases = [
        {"cycle",
         cg(
           "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :price_order, :screen_order\nedge :price_order, :ship_order\nedge :ship_order, :end",
           @cg_steps ++ [:ship_order]
         ),
         [
           "must be strictly acyclic",
           "cycle detected: :price_order -> :screen_order -> :price_order",
           "kind :loop"
         ], []},
        {"self-loop",
         cg(
           "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :price_order, :price_order\nedge :price_order, :end"
         ), "Choice Graph self-loop `:price_order -> :price_order`", []},
        {"duplicate edge",
         cg(
           "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :screen_order, :price_order\nedge :price_order, :end"
         ), "Duplicate Choice Graph edge `:screen_order -> :price_order`", []},
        {"undeclared node",
         cg(
           "edge :start, :screen_order\nedge :screen_order, :vanished_node\nedge :screen_order, :price_order\nedge :price_order, :end"
         ), "Choice Graph edge `:screen_order -> :vanished_node` references an undeclared node",
         []},
        {"incoming to start",
         cg(
           "edge :start, :screen_order\nedge :price_order, :start\nedge :screen_order, :price_order\nedge :price_order, :end"
         ), "start sentinel `:start` cannot have incoming edges (`:price_order -> :start`)", []},
        {"outgoing from end",
         cg(
           "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :price_order, :end\nedge :end, :price_order"
         ), "end sentinel `:end` cannot have outgoing edges (`:end -> :price_order`)", []},
        {"direct start -> end",
         cg(
           "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :price_order, :end\nedge :start, :end"
         ), "Direct edge `:start -> :end` is forbidden in POWL 2.0 Choice Graphs", []},
        {"step named like sentinel",
         cg("edge :start, :screen_order\nedge :screen_order, :end", [:screen_order, :start]),
         "Step name `:start` collides with `:choice_graph` sentinel node", []},
        {"no edges", cg(""),
         "requires explicit `edge` declarations connecting `:start` to `:end`", []},
        {"unreachable node",
         cg("edge :start, :screen_order\nedge :screen_order, :end\nedge :orphan_step, :end", [
           :screen_order,
           :orphan_step
         ]), "unreachable from `:start`: [:orphan_step]", []},
        {"deadlock sink node",
         cg(
           "edge :start, :screen_order\nedge :screen_order, :end\nedge :screen_order, :dead_end_step",
           [
             :screen_order,
             :dead_end_step
           ]
         ), "deadlock/sink node(s) with no path to `:end`: [:dead_end_step]", []},
        {"multi-fault (6)",
         cg(
           "edge :start, :screen_order\nedge :screen_order, :price_order\nedge :start, :end\nedge :price_order, :price_order\nedge :screen_order, :vanished_node"
         ),
         [
           "separability verification failed",
           "Direct edge `:start -> :end`",
           "self-loop `:price_order -> :price_order`",
           "`:screen_order -> :vanished_node` references an undeclared node",
           "end sentinel `:end` has no incoming edge; no branch can complete.",
           "unreachable from `:start`: [:end]",
           "no path to `:end`: [:start, :screen_order, :price_order]"
         ], [count: 6]},
        {"start_node == end_node (2)",
         "powl do\n  kind :choice_graph\n  start_node :hub\n  end_node :hub\nend\n#{steps(@cg_steps)}",
         [
           "`start_node` and `end_node` must be distinct in `:choice_graph`",
           "requires explicit `edge` declarations connecting `:hub` to `:hub`"
         ], [count: 2]},
        {"parallel differently-guarded edges [needs verifier lane]",
         cg(
           "edge :start, :screen_order\nedge :screen_order, :price_order, guard: :ok\nedge :screen_order, :price_order, guard: :reject\nedge :price_order, :end"
         ), "Duplicate Choice Graph edge `:screen_order -> :price_order`", [count: 1]},
        {"undeclared transition beside nested switch",
         nested_switch("transition :ghost_step, label: :tau", ""),
         "POWL transition `:ghost_step` does not match any declared step", [count: 1]},
        {"top-level step duplicates nested step [needs verifier lane]",
         nested_switch("", "step :on_match, #{inspect(S.TaskStep)}"),
         ["`:on_match`", "declared 2 times"], []},
        {"switch missing default", route_switch(default?: false, sync?: true),
         "Choice Graph switch `:route` must declare a non-empty `default` branch", []},
        {"switch missing allow_async? false", route_switch(default?: true, sync?: false),
         "exclusive routing requires `allow_async? false` on switch `:route`", []}
      ]

      for {label, body, fragments, opts} <- cases, do: refused!(label, body, fragments, opts)
    end
  end

  describe ":loop" do
    @loop_steps [:try_charge, :repair_charge]

    defp loop(powl_body, step_names \\ @loop_steps) do
      "powl do\n  kind :loop\n  #{powl_body}\nend\n\n#{steps(step_names)}\n"
    end

    defp recurse_loop(recurse_body) do
      """
      powl do
        kind :loop
      end

      recurse :poll_status, #{inspect(S.Child)} do
        #{recurse_body}
      end
      """
    end

    test "controls compile" do
      for {label, body} <- [
            {"do/redo with forward and back edges",
             loop(
               "do_branch :try_charge\nredo_branch :repair_charge\nedge :try_charge, :repair_charge\nedge :repair_charge, :try_charge"
             )},
            {"do_branch with tau redo",
             loop("do_branch :try_charge\nredo_branch :tau", [:try_charge])},
            {"recurse with exit_condition and max_iterations",
             recurse_loop("exit_condition &is_nil/1\nmax_iterations 5")}
          ] do
        compiles!(label, body)
      end
    end

    test "falsifiers refuse with exact diagnostics and counts" do
      cases = [
        {"missing do_branch and recurse", loop(""),
         "`:loop` must declare `do_branch` or include a Reactor `recurse` step", []},
        {"undeclared do_branch", loop("do_branch :missing_body", [:try_charge]),
         "`do_branch` `:missing_body` does not match any declared step", []},
        {"redo_branch == do_branch", loop("do_branch :try_charge\nredo_branch :try_charge"),
         "`redo_branch` (`:try_charge`) must be distinct from `do_branch`", []},
        {"undeclared redo_branch",
         loop(
           "do_branch :try_charge\nredo_branch :missing_redo\nedge :try_charge, :missing_redo\nedge :missing_redo, :try_charge",
           [:try_charge]
         ), "`redo_branch` `:missing_redo` does not match any declared step", []},
        {"missing both edges", loop("do_branch :try_charge\nredo_branch :repair_charge"),
         [
           "forward edge `:try_charge -> :repair_charge`",
           "back edge `:repair_charge -> :try_charge`"
         ], []},
        {"self-loop",
         loop(
           "do_branch :try_charge\nredo_branch :repair_charge\nedge :try_charge, :repair_charge\nedge :repair_charge, :try_charge\nedge :repair_charge, :repair_charge"
         ),
         "Unstructured self-loop `:repair_charge -> :repair_charge` is forbidden inside `:loop`",
         []},
        {"undeclared edge target",
         loop(
           "do_branch :try_charge\nredo_branch :repair_charge\nedge :try_charge, :repair_charge\nedge :repair_charge, :try_charge\nedge :try_charge, :ghost_step"
         ), "Loop edge `:try_charge -> :ghost_step` references an undeclared step", []},
        {"unstructured cycle outside back edge",
         loop(
           "do_branch :try_charge\nredo_branch :repair_charge\nedge :try_charge, :repair_charge\nedge :repair_charge, :try_charge\nedge :try_charge, :audit_charge\nedge :audit_charge, :try_charge",
           @loop_steps ++ [:audit_charge]
         ),
         [
           "unstructured cycle outside `(redo_branch -> do_branch)`",
           ":audit_charge -> :try_charge -> :audit_charge"
         ], []},
        {"multi-fault (4)",
         loop(
           "do_branch :missing_body\nredo_branch :missing_redo\nedge :try_charge, :try_charge\nedge :try_charge, :ghost_step",
           [:try_charge]
         ),
         [
           "separability verification failed",
           "`do_branch` `:missing_body` does not match any declared step",
           "`redo_branch` `:missing_redo` does not match any declared step",
           "Unstructured self-loop `:try_charge -> :try_charge`",
           "Loop edge `:try_charge -> :ghost_step` references an undeclared step"
         ], [count: 4]},
        {"missing forward edge [needs verifier lane]",
         loop(
           "do_branch :try_charge\nredo_branch :repair_charge\nedge :repair_charge, :try_charge"
         ),
         "forward edge `:try_charge -> :repair_charge` and a back edge `:repair_charge -> :try_charge` (missing: forward).",
         [count: 1]},
        {"missing back edge [needs verifier lane]",
         loop(
           "do_branch :try_charge\nredo_branch :repair_charge\nedge :try_charge, :repair_charge"
         ),
         "forward edge `:try_charge -> :repair_charge` and a back edge `:repair_charge -> :try_charge` (missing: back).",
         [count: 1]},
        {"stray step [needs verifier lane]",
         loop(
           "do_branch :try_charge\nredo_branch :repair_charge\nedge :try_charge, :repair_charge\nedge :repair_charge, :try_charge",
           @loop_steps ++ [:stray_step]
         ),
         "Loop stray step `:stray_step` lies outside the do/redo subtrees (`:try_charge` / `:repair_charge`)",
         [count: 1]},
        {"recurse missing max_iterations", recurse_loop("exit_condition &is_nil/1"),
         "Loop `recurse` step `:poll_status` must define a positive integer `max_iterations` bound",
         [count: 1]},
        {"recurse missing exit_condition", recurse_loop("max_iterations 5"),
         "Loop `recurse` step `:poll_status` must define an `exit_condition`", [count: 1]},
        {"recurse missing both", recurse_loop(""),
         [
           "Loop `recurse` step `:poll_status` must define an `exit_condition`",
           "Loop `recurse` step `:poll_status` must define a positive integer `max_iterations` bound"
         ], [count: 2]}
      ]

      for {label, body, fragments, opts} <- cases, do: refused!(label, body, fragments, opts)
    end
  end

  describe "cross-kind" do
    test "top-level recurse refused outside :loop and duplicate step names refused" do
      for kind <- [:partial_order, :choice_graph] do
        refused!(
          "recurse in #{kind}",
          "powl do\n  kind #{inspect(kind)}\nend\nrecurse :poll_status, #{inspect(S.Child)} do\n  exit_condition &is_nil/1\n  max_iterations 5\nend",
          "Top-level `recurse` step `:poll_status` cannot appear directly in `#{inspect(kind)}`"
        )
      end

      refused!(
        "duplicate step names",
        "powl do\n  kind :partial_order\nend\n#{steps([:fetch_invoice, :fetch_invoice])}",
        "Step name `:fetch_invoice` is declared 2 times"
      )
    end
  end
end
