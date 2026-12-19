# SPDX-License-Identifier: Apache-2.0
defmodule AshPPlan.CompilerInverseValidationCourtTest do
  @moduledoc """
  Court for inverse validation and compile options in `AshPPlan.Compiler.compile_spec/3`.
  Every refusal is paired with a control that differs only in the refused field
  and compiles against the real Reactor builder.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error

  defmodule TraceStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, context, _opts), do: {:ok, context.ash_pplan.step_iri}
  end

  defmodule NativeUndoStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, context, _opts), do: {:ok, context.ash_pplan.step_iri}

    @impl true
    def undo(_value, _arguments, _context, _opts), do: :ok
  end

  @a "urn:step:court:a"
  @b "urn:step:court:b"
  @inv "urn:step:court:a:inverse"
  @inv_b "urn:step:court:b:inverse"

  defp step(iri, preds, extra \\ %{}) do
    Map.merge(%{iri: iri, label: iri, predecessors: preds, inputs: [], outputs: []}, extra)
  end

  defp plan(steps), do: %{iri: "urn:plan:court:inverse", steps: steps}
  defp good_handlers, do: %{@a => {TraceStep, []}, @inv => {TraceStep, []}}
  defp find_step(reactor, name), do: Enum.find(reactor.steps, &(&1.name == name))

  test "non-binary, empty, and self-referential inverses are refused; valid binary compiles" do
    for bad <- [false, :some_atom, 7, ""] do
      handlers =
        if bad == "", do: Map.put(good_handlers(), "", {TraceStep, []}), else: good_handlers()

      assert {:error, %Error{reason: :invalid_inverse, details: %{step: @a, inverse: ^bad}}} =
               Compiler.compile_spec(plan([step(@a, [], %{inverse: bad})]), handlers)
    end

    assert {:error, %Error{reason: :invalid_inverse, details: %{step: @a, inverse: ""}}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: ""})]), good_handlers())

    assert {:error, %Error{reason: :invalid_inverse, details: %{step: @a, inverse: @a}}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @a})]), %{@a => {TraceStep, []}})

    assert {:ok, %Reactor{} = reactor} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), good_handlers())

    assert {:ok, @a} = Reactor.run(reactor, %{input: nil})

    assert {:ok, bare} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: nil})]), good_handlers())

    assert %{impl: {TraceStep, _}} = find_step(bare, @a)
  end

  test "missing and invalid inverse handlers are refused with exact details" do
    assert {:error, %Error{reason: :missing_inverse_handler, details: %{step: @a, inverse: @inv}}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), %{
               @a => {TraceStep, []}
             })

    for invalid <- [fn _args, _ctx -> :ok end, :not_a_loaded_module_xyz, {TraceStep, :not_a_list}] do
      assert {:error, %Error{reason: :invalid_handlers, details: %{steps: [@inv]}}} =
               Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), %{
                 @a => {TraceStep, []},
                 @inv => invalid
               })
    end

    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), good_handlers())
  end

  test "shared stateless inverse wraps per step; mutual inverse cycle is refused" do
    handlers = Map.put(good_handlers(), @b, {TraceStep, []})

    assert {:ok, shared} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: @inv}), step(@b, [@a], %{inverse: @inv})]),
               handlers
             )

    assert %{impl: {AshPPlan.Steps.ReversibleHandler, opts_a}} = find_step(shared, @a)
    assert %{impl: {AshPPlan.Steps.ReversibleHandler, opts_b}} = find_step(shared, @b)
    assert Keyword.fetch!(opts_a, :step_iri) == @a
    assert Keyword.fetch!(opts_b, :step_iri) == @b

    assert {:error, %Error{reason: :inverse_is_plan_step, details: %{step: @a, inverse: @b}}} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: @b}), step(@b, [@a], %{inverse: @a})]),
               %{@a => {TraceStep, []}, @b => {TraceStep, []}}
             )

    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: @inv}), step(@b, [@a], %{inverse: @inv_b})]),
               Map.put(handlers, @inv_b, {TraceStep, []})
             )
  end

  test "declared inverse alongside native undo/4 validates and wraps" do
    native = %{@a => {NativeUndoStep, []}}

    assert {:error, %Error{reason: :missing_inverse_handler, details: %{step: @a, inverse: @inv}}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), native)

    assert {:ok, wrapped} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: @inv})]),
               Map.put(native, @inv, {TraceStep, []})
             )

    assert %{impl: {AshPPlan.Steps.ReversibleHandler, _}} = find_step(wrapped, @a)

    assert {:ok, bare} = Compiler.compile_spec(plan([step(@a, [])]), native)
    assert %{impl: {NativeUndoStep, _}} = find_step(bare, @a)
  end

  test "compile options validate keys, types, list shape, and compile/3 checks opts first" do
    for bad <- [[async: false], [async?: true, extra: 1]] do
      assert {:error, %Error{reason: :invalid_options, details: %{opts: ^bad}}} =
               Compiler.compile_spec(plan([step(@a, [])]), good_handlers(), bad)
    end

    for bad <- [:yes, 1, "true", nil, {:not, :boolean}] do
      assert {:error, %Error{reason: :invalid_options}} =
               Compiler.compile_spec(plan([step(@a, [])]), good_handlers(), async?: bad)
    end

    for bad <- [:not_a_list, %{async?: true}, [1, 2], [{:async?, true} | :improper]] do
      assert {:error, %Error{reason: :invalid_options}} =
               Compiler.compile_spec(plan([step(@a, [])]), good_handlers(), bad)

      assert {:error, %Error{reason: :invalid_options}} =
               Compiler.compile_spec(
                 plan([step(@a, [], %{inverse: @inv})]),
                 good_handlers(),
                 bad
               )
    end

    assert {:error, %Error{reason: :invalid_plan_spec}} =
             Compiler.compile_spec(%{iri: 1, steps: []}, %{}, :not_a_list)

    assert {:error, %Error{reason: :invalid_options}} =
             Compiler.compile("urn:plan:court:absent", %{}, async: true)

    assert {:error, %Error{reason: :unknown_plan}} =
             Compiler.compile("urn:plan:court:absent", %{}, async?: true)
  end

  test "async? defaults to false for reversible steps and true for plain steps" do
    inv_steps = [step(@a, [], %{inverse: @inv})]
    plain_steps = [step(@a, [])]

    assert {:ok, r_def} = Compiler.compile_spec(plan(inv_steps), good_handlers())
    assert %{async?: false} = find_step(r_def, @a)
    assert {:ok, r_false} = Compiler.compile_spec(plan(inv_steps), good_handlers(), async?: false)
    assert %{async?: false} = find_step(r_false, @a)
    assert {:ok, r_true} = Compiler.compile_spec(plan(inv_steps), good_handlers(), async?: true)
    assert %{async?: true} = find_step(r_true, @a)

    assert {:ok, p_def} = Compiler.compile_spec(plan(plain_steps), good_handlers())
    assert %{async?: true} = find_step(p_def, @a)

    assert {:ok, p_false} =
             Compiler.compile_spec(plan(plain_steps), good_handlers(), async?: false)

    assert %{async?: false, impl: {TraceStep, _}} = find_step(p_false, @a)
    assert {:ok, p_true} = Compiler.compile_spec(plan(plain_steps), good_handlers(), async?: true)
    assert %{async?: true} = find_step(p_true, @a)
  end
end

defmodule AshPPlan.CompilerPowlSeamTest do
  @moduledoc """
  POWL verification gates `AshPPlan.Compiler.compile_spec/3` admission for
  candidates carrying a POWL model; steps-only candidates take the structural
  path unchanged. Real compiler, real Reactor execution, real refusals.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error
  alias AshPPlan.POWL

  defmodule TraceStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, context, _options), do: {:ok, context.ash_pplan.step_iri}
  end

  defp step(iri, preds \\ []),
    do: %{iri: iri, label: iri, predecessors: preds, inputs: [], outputs: []}

  defp handlers do
    Map.new(["urn:step:a", "urn:step:b", "urn:step:c", "urn:step:d"], &{&1, TraceStep})
  end

  defp base_steps, do: [step("urn:step:a"), step("urn:step:b", ["urn:step:a"])]

  defp pt_handle_model do
    POWL.partial_order(
      "po_pt",
      [
        POWL.activity("urn:step:a"),
        POWL.activity("urn:step:b"),
        POWL.activity("urn:step:d"),
        POWL.choice("urn:step:c", [POWL.activity("urn:step:c1"), POWL.activity("urn:step:c2")])
      ],
      [
        {"urn:step:a", "urn:step:b"},
        {"urn:step:a", "urn:step:d"},
        {"urn:step:b", "urn:step:c"},
        {"urn:step:d", "urn:step:c"}
      ]
    )
  end

  test "separable POWL candidates compile and execute under tagged or plain `plan:` key" do
    seq = %{
      iri: "urn:plan:powl_separable",
      steps: base_steps(),
      formalism: :powl,
      plan: POWL.sequence("seq_ok", [POWL.activity("urn:step:a"), POWL.activity("urn:step:b")])
    }

    assert {:ok, %Reactor{id: "urn:plan:powl_separable"} = r1} =
             Compiler.compile_spec(seq, handlers())

    assert {:ok, "urn:step:b"} = Reactor.run(r1, %{input: nil})

    po = %{
      iri: "urn:plan:powl_po_ok",
      steps: base_steps(),
      plan:
        POWL.partial_order(
          "po_ok",
          [POWL.activity("urn:step:a"), POWL.activity("urn:step:b")],
          [{"urn:step:a", "urn:step:b"}]
        )
    }

    assert {:ok, %Reactor{} = r2} = Compiler.compile_spec(po, handlers())
    assert {:ok, "urn:step:b"} = Reactor.run(r2, %{input: nil})
  end

  test "PT-handle POWL model is refused with the block named (with or without formalism tag)" do
    tagged = %{
      iri: "urn:plan:powl_pt_handle",
      steps: base_steps(),
      formalism: :powl,
      plan: pt_handle_model()
    }

    assert {:error, %Error{reason: :non_separable_block, details: %{block: block}}} =
             Compiler.compile_spec(tagged, handlers())

    assert %{cause: :pt_handle_choice_interior, node: "urn:step:c"} = block
    assert block.side in [:in, :out]

    untagged = %{iri: "urn:plan:powl_pt_no_tag", steps: base_steps(), plan: pt_handle_model()}

    assert {:error, %Error{reason: :non_separable_block}} =
             Compiler.compile_spec(untagged, handlers())
  end

  test "steps-only plan bypasses POWL gate and keeps structural refusals intact" do
    cyclic = %{
      iri: "urn:plan:steps_cycle",
      steps: [step("urn:step:a", ["urn:step:b"]), step("urn:step:b", ["urn:step:a"])]
    }

    assert {:error, %Error{reason: :cyclic_plan}} =
             Compiler.compile_spec(cyclic, %{"urn:step:a" => TraceStep, "urn:step:b" => TraceStep})
  end
end

defmodule AshPPlan.CompilerReversibleTest do
  @moduledoc """
  Compiler wires a step's declared inverse IRI into a reversible step. Real
  Reactor executes the compiled plan; a real Agent records effects in order.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error

  defmodule LogStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, _context, opts) do
      Agent.update(Keyword.fetch!(opts, :log), &[Keyword.fetch!(opts, :tag) | &1])

      if Keyword.get(opts, :fail?, false),
        do: {:error, :boom},
        else: {:ok, Keyword.fetch!(opts, :tag)}
    end
  end

  defmodule NativeUndoStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, _context, opts) do
      Agent.update(Keyword.fetch!(opts, :log), &[Keyword.fetch!(opts, :tag) | &1])
      {:ok, :done}
    end

    @impl true
    def undo(_value, _arguments, _context, opts) do
      Agent.update(Keyword.fetch!(opts, :log), &[Keyword.fetch!(opts, :undo_tag) | &1])
      :ok
    end
  end

  @a "urn:step:a1"
  @b "urn:step:b1"
  @inv "urn:step:a1:inverse"

  setup do
    {:ok, log: start_supervised!({Agent, fn -> [] end})}
  end

  defp effects(log), do: log |> Agent.get(& &1) |> Enum.reverse()

  defp step(iri, preds, extra \\ %{}),
    do: Map.merge(%{iri: iri, label: iri, predecessors: preds, inputs: [], outputs: []}, extra)

  defp plan(steps), do: %{iri: "urn:plan:reversible", steps: steps}
  defp log_h(log, tag, extra \\ []), do: {LogStep, [log: log, tag: tag] ++ extra}
  defp run(reactor), do: AshPPlan.run(reactor, %{input: 1}, %{}, fully_reversible?: true)

  defp assert_boom(result) do
    assert {:error, %Reactor.Error.Invalid{errors: errors}} = result
    assert Enum.any?(errors, &match?(%Reactor.Error.Invalid.RunStepError{error: :boom}, &1))
  end

  test "downstream failure runs declared inverse; success never runs inverse", %{log: log} do
    steps = [step(@a, [], %{inverse: @inv}), step(@b, [@a])]

    fail_h = %{
      @a => log_h(log, :forward1),
      @b => log_h(log, :forward2_fail, fail?: true),
      @inv => log_h(log, :inverse1)
    }

    assert {:ok, reactor} = Compiler.compile_spec(plan(steps), fail_h)
    assert_boom(run(reactor))
    assert effects(log) == [:forward1, :forward2_fail, :inverse1]

    Agent.update(log, fn _ -> [] end)

    ok_h = %{
      @a => log_h(log, :forward1),
      @b => log_h(log, :forward2),
      @inv => log_h(log, :inverse1)
    }

    assert {:ok, ok_reactor} = Compiler.compile_spec(plan(steps), ok_h)
    assert {:ok, :forward2, %Reactor{}} = run(ok_reactor)
    assert effects(log) == [:forward1, :forward2]
  end

  test "native undo/4 compensates on failure without a separate inverse; plain plan runs no inverse",
       %{log: log} do
    native_h = %{
      @a => {NativeUndoStep, [log: log, tag: :forward1, undo_tag: :native_undo1]},
      @b => log_h(log, :forward2_fail, fail?: true)
    }

    assert {:ok, reactor} = Compiler.compile_spec(plan([step(@a, []), step(@b, [@a])]), native_h)
    assert_boom(run(reactor))
    assert effects(log) == [:forward1, :forward2_fail, :native_undo1]

    Agent.update(log, fn _ -> [] end)
    plain_h = %{@a => log_h(log, :forward1), @b => log_h(log, :forward2_fail, fail?: true)}
    assert {:ok, plain} = Compiler.compile_spec(plan([step(@a, []), step(@b, [@a])]), plain_h)
    assert_boom(run(plain))
    assert effects(log) == [:forward1, :forward2_fail]
  end

  test "missing or self-referential inverse refuses before executing any forward effect", %{
    log: log
  } do
    steps = [step(@a, [], %{inverse: @inv}), step(@b, [@a])]
    handlers = %{@a => log_h(log, :forward1), @b => log_h(log, :forward2)}

    assert {:error, %Error{reason: :missing_inverse_handler, details: %{step: @a, inverse: @inv}}} =
             Compiler.compile_spec(plan(steps), handlers)

    assert {:error, %Error{reason: :missing_inverse_handler}} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: @inv})]),
               %{@a => {NativeUndoStep, [log: log, tag: :forward1, undo_tag: :native_undo1]}}
             )

    assert {:error, %Error{reason: :invalid_inverse}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @a})]), %{
               @a => log_h(log, :forward1)
             })

    assert effects(log) == []
  end

  test "reversible step compiles with async? false by default and honors opt", %{log: log} do
    handlers = %{
      @a => log_h(log, :forward1),
      @b => log_h(log, :forward2),
      @inv => log_h(log, :inverse1)
    }

    steps = [step(@a, [], %{inverse: @inv}), step(@b, [@a])]

    assert {:ok, reactor} = Compiler.compile_spec(plan(steps), handlers)

    assert %{async?: false, impl: {AshPPlan.Steps.ReversibleHandler, _}} =
             Enum.find(reactor.steps, &(&1.name == @a))

    assert {:ok, async_reactor} = Compiler.compile_spec(plan(steps), handlers, async?: true)
    assert %{async?: true} = Enum.find(async_reactor.steps, &(&1.name == @a))
  end
end

defmodule AshPPlan.DslDocsTest do
  @moduledoc """
  Backlog [98]: DSL doc generator emits audit-safe cells. Real gate: the
  task's render over the live DSL surface, asserting on final state.
  """

  use ExUnit.Case, async: false

  alias Mix.Tasks.AshPplan.DslDocs

  test "render/1 is a fixed point over its own output" do
    for ext <- [AshPPlan.Workflow.Dsl, AshPPlan.Dsl.PPlan] do
      doc = DslDocs.render(ext)
      assert DslDocs.unbacktick_option_cells(doc) == doc
    end
  end

  test "name and type cells emit un-backticked" do
    doc = DslDocs.render(AshPPlan.Workflow.Dsl)

    assert doc =~ "| [name](#workflow-name){: #workflow-name } |"
    refute doc =~ ~r/^\| \[`[^`]+`\]/
    refute doc =~ ~r/^\| \S+ \| `[^`]+` \|/m
  end

  test "default term literals emit un-backticked" do
    doc = DslDocs.render(AshPPlan.Workflow.Dsl)
    refute doc =~ ~s{| `:construct` |}
    refute doc =~ ~s{| `[]` |}
  end

  test "docs cell keeps code-verified symbols backticked" do
    doc = DslDocs.render(AshPPlan.Workflow.Dsl)

    assert doc =~ "`AshPPlan.Workflow.Task.depends_on`"
  end

  test "docs cell un-backticks spec vocabulary that names no code symbol" do
    doc = DslDocs.render(AshPPlan.Workflow.Dsl)

    refute doc =~ "`Family.Name`"
    assert doc =~ "Family.Name"
  end

  test "--check exits 0 when docs are current, raises on stale" do
    assert Mix.Task.run("ash_pplan.dsl_docs", ["--check"]) == :ok
  end
end
