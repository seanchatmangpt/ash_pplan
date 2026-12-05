# SPDX-License-Identifier: Apache-2.0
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
    log = start_supervised!({Agent, fn -> [] end})
    {:ok, log: log}
  end

  defp effects(log), do: log |> Agent.get(& &1) |> Enum.reverse()

  defp step(iri, preds, extra \\ %{}) do
    Map.merge(%{iri: iri, label: iri, predecessors: preds, inputs: [], outputs: []}, extra)
  end

  # The reactor error carries the step failure: Invalid{errors: [RunStepError{error: :boom}]}.
  defp assert_boom(result) do
    assert {:error, %Reactor.Error.Invalid{errors: errors}} = result

    assert Enum.any?(errors, &match?(%Reactor.Error.Invalid.RunStepError{error: :boom}, &1)),
           "expected RunStepError :boom, got: #{inspect(errors)}"
  end

  defp plan(steps), do: %{iri: "urn:plan:reversible", steps: steps}

  defp log_h(log, tag, extra \\ []), do: {LogStep, [log: log, tag: tag] ++ extra}

  defp run(reactor),
    do: AshPPlan.run(reactor, %{input: 1}, %{}, fully_reversible?: true)

  test "downstream failure runs the declared inverse after the failing forward", %{log: log} do
    handlers = %{
      @a => log_h(log, :forward1),
      @b => log_h(log, :forward2_fail, fail?: true),
      @inv => log_h(log, :inverse1)
    }

    steps = [step(@a, [], %{inverse: @inv}), step(@b, [@a])]
    assert {:ok, reactor} = Compiler.compile_spec(plan(steps), handlers)
    assert_boom(run(reactor))
    assert effects(log) == [:forward1, :forward2_fail, :inverse1]
  end

  test "control: all steps succeed, inverse never runs", %{log: log} do
    handlers = %{
      @a => log_h(log, :forward1),
      @b => log_h(log, :forward2),
      @inv => log_h(log, :inverse1)
    }

    steps = [step(@a, [], %{inverse: @inv}), step(@b, [@a])]
    assert {:ok, reactor} = Compiler.compile_spec(plan(steps), handlers)
    assert {:ok, :forward2, %Reactor{}} = run(reactor)
    assert effects(log) == [:forward1, :forward2]
  end

  test "missing inverse handler is refused with exact reason, nothing executed", %{log: log} do
    handlers = %{@a => log_h(log, :forward1), @b => log_h(log, :forward2)}
    steps = [step(@a, [], %{inverse: @inv}), step(@b, [@a])]

    assert {:error, %Error{reason: :missing_inverse_handler, details: details}} =
             Compiler.compile_spec(plan(steps), handlers)

    assert details == %{step: @a, inverse: @inv}
    assert effects(log) == []

    # control: supplying the inverse handler compiles
    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(plan(steps), Map.put(handlers, @inv, log_h(log, :inverse1)))
  end

  test "forward handler with native undo/4 needs no separate inverse handler", %{log: log} do
    handlers = %{
      @a => {NativeUndoStep, [log: log, tag: :forward1, undo_tag: :native_undo1]},
      @b => log_h(log, :forward2_fail, fail?: true)
    }

    steps = [step(@a, []), step(@b, [@a])]
    assert {:ok, reactor} = Compiler.compile_spec(plan(steps), handlers)
    assert_boom(run(reactor))
    assert effects(log) == [:forward1, :forward2_fail, :native_undo1]
  end

  test "a declared inverse is validated even when the forward handler has native undo/4",
       %{log: log} do
    handlers = %{@a => {NativeUndoStep, [log: log, tag: :forward1, undo_tag: :native_undo1]}}
    steps = [step(@a, [], %{inverse: @inv})]

    assert {:error, %AshPPlan.Compiler.Error{reason: :missing_inverse_handler}} =
             Compiler.compile_spec(plan(steps), handlers)
  end

  test "an inverse equal to the step's own iri is refused", %{log: log} do
    handlers = %{@a => log_h(log, :forward1)}
    steps = [step(@a, [], %{inverse: @a})]

    assert {:error, %AshPPlan.Compiler.Error{reason: :invalid_inverse}} =
             Compiler.compile_spec(plan(steps), handlers)
  end

  test "plan without inverses behaves as before: failure runs no inverse", %{log: log} do
    handlers = %{
      @a => log_h(log, :forward1),
      @b => log_h(log, :forward2_fail, fail?: true)
    }

    steps = [step(@a, []), step(@b, [@a])]
    assert {:ok, reactor} = Compiler.compile_spec(plan(steps), handlers)
    assert_boom(run(reactor))
    assert effects(log) == [:forward1, :forward2_fail]
  end

  test "reversible step compiles with async? false by default, honors opt", %{log: log} do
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
