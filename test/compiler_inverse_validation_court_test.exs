# SPDX-License-Identifier: Apache-2.0
defmodule AshPPlan.CompilerInverseValidationCourtTest do
  @moduledoc """
  Court for inverse validation in `AshPPlan.Compiler.compile_spec/3`. Every
  refusal is paired with a control that differs only in the refused field and
  compiles against the real Reactor builder.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error

  defmodule NoopStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, _context, _opts), do: {:ok, :noop}
  end

  defmodule NativeUndoStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, _context, _opts), do: {:ok, :done}

    @impl true
    def undo(_value, _arguments, _context, _opts), do: :ok
  end

  @a "urn:step:court:a"
  @inv "urn:step:court:a:inverse"

  defp step(iri, preds, extra \\ %{}) do
    Map.merge(%{iri: iri, label: iri, predecessors: preds, inputs: [], outputs: []}, extra)
  end

  defp plan(steps), do: %{iri: "urn:plan:court:inverse", steps: steps}

  defp good_handlers, do: %{@a => {NoopStep, []}, @inv => {NoopStep, []}}

  defp find_step(reactor, name), do: Enum.find(reactor.steps, &(&1.name == name))

  for {label, bad} <- [{"false", false}, {"an atom", :some_atom}, {"an integer", 7}] do
    test "non-binary inverse (#{label}) is refused with step and inverse details" do
      bad = unquote(Macro.escape(bad))

      assert {:error, %Error{reason: :invalid_inverse, details: details}} =
               Compiler.compile_spec(plan([step(@a, [], %{inverse: bad})]), good_handlers())

      assert details == %{step: @a, inverse: bad}

      # control: a binary inverse present in handlers compiles
      assert {:ok, %Reactor{}} =
               Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), good_handlers())
    end
  end

  test "empty-string inverse is refused even when a handler is registered under \"\"" do
    assert {:error, %Error{reason: :invalid_inverse, details: details}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: ""})]), good_handlers())

    assert details == %{step: @a, inverse: ""}

    assert {:error, %Error{reason: :invalid_inverse, details: ^details}} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: ""})]),
               Map.put(good_handlers(), "", {NoopStep, []})
             )

    # control: a non-empty inverse compiles
    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), good_handlers())
  end

  test "unknown option keys are refused with :invalid_options, known key compiles" do
    for bad <- [[async: false], [async?: true, extra: 1]] do
      assert {:error, %Error{reason: :invalid_options, details: %{opts: ^bad}}} =
               Compiler.compile_spec(plan([step(@a, [])]), good_handlers(), bad)
    end

    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(plan([step(@a, [])]), good_handlers(), async?: false)
  end

  test "compile/3 refuses bad options before plan lookup" do
    assert {:error, %Error{reason: :invalid_options}} =
             Compiler.compile("urn:plan:court:absent", %{}, async: true)

    assert {:error, %Error{reason: :unknown_plan}} =
             Compiler.compile("urn:plan:court:absent", %{}, async?: true)
  end

  test "two steps sharing one stateless inverse iri compile with per-step wrappers" do
    b = "urn:step:court:b"
    handlers = Map.put(good_handlers(), b, {NoopStep, []})

    assert {:ok, reactor} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: @inv}), step(b, [@a], %{inverse: @inv})]),
               handlers
             )

    assert %{impl: {AshPPlan.Steps.ReversibleHandler, opts_a}} = find_step(reactor, @a)
    assert %{impl: {AshPPlan.Steps.ReversibleHandler, opts_b}} = find_step(reactor, b)
    assert Keyword.fetch!(opts_a, :step_iri) == @a
    assert Keyword.fetch!(opts_b, :step_iri) == b

    # control: distinct inverses compile
    inv_b = "urn:step:court:b:inverse"

    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: @inv}), step(b, [@a], %{inverse: inv_b})]),
               Map.put(handlers, inv_b, {NoopStep, []})
             )
  end

  test "mutual inverse cycle (a.inverse=b, b.inverse=a) is refused" do
    b = "urn:step:court:b"
    handlers = %{@a => {NoopStep, []}, b => {NoopStep, []}}

    assert {:error, %Error{reason: :inverse_is_plan_step, details: details}} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: b}), step(b, [@a], %{inverse: @a})]),
               handlers
             )

    assert details == %{step: @a, inverse: b}

    # control: dedicated inverse handlers compile
    inv_b = "urn:step:court:b:inverse"

    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: @inv}), step(b, [@a], %{inverse: inv_b})]),
               Map.merge(handlers, %{@inv => {NoopStep, []}, inv_b => {NoopStep, []}})
             )
  end

  test "compile/2 with an unknown plan iri forwards opts without raising" do
    assert {:error, %Error{reason: :unknown_plan}} =
             Compiler.compile("urn:plan:court:absent", %{}, async?: true)
  end

  test "nil inverse is treated as no inverse and compiles unwrapped" do
    assert {:ok, reactor} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: nil})]), good_handlers())

    assert %{impl: {NoopStep, _}} = find_step(reactor, @a)
  end

  test "inverse equal to the step's own iri is refused even when that iri is a valid handler" do
    handlers = %{@a => {NoopStep, []}}

    assert {:error, %Error{reason: :invalid_inverse, details: details}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @a})]), handlers)

    assert details == %{step: @a, inverse: @a}

    # control: a distinct inverse iri compiles
    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), good_handlers())
  end

  test "inverse key absent from handlers is refused with step and inverse details" do
    handlers = %{@a => {NoopStep, []}}

    assert {:error, %Error{reason: :missing_inverse_handler, details: details}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), handlers)

    assert details == %{step: @a, inverse: @inv}

    # control: adding the key compiles
    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(
               plan([step(@a, [], %{inverse: @inv})]),
               Map.put(handlers, @inv, {NoopStep, []})
             )
  end

  test "inverse present but not a valid handler is refused as invalid_handlers" do
    for invalid <- [fn _args, _ctx -> :ok end, :not_a_loaded_module_xyz, {NoopStep, :not_a_list}] do
      handlers = %{@a => {NoopStep, []}, @inv => invalid}

      assert {:error, %Error{reason: :invalid_handlers, details: details}} =
               Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), handlers)

      assert details == %{steps: [@inv]}
    end

    # control: the same shape with a valid inverse handler compiles
    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), good_handlers())
  end

  test "async? option reaches the built step struct; default is false" do
    steps = [step(@a, [], %{inverse: @inv})]

    assert {:ok, default_reactor} = Compiler.compile_spec(plan(steps), good_handlers())
    assert %{async?: false} = find_step(default_reactor, @a)

    assert {:ok, explicit_false} =
             Compiler.compile_spec(plan(steps), good_handlers(), async?: false)

    assert %{async?: false} = find_step(explicit_false, @a)

    assert {:ok, async_reactor} =
             Compiler.compile_spec(plan(steps), good_handlers(), async?: true)

    assert %{async?: true} = find_step(async_reactor, @a)
  end

  test "async? option applies to plain steps; plain default is true, explicit overrides" do
    steps = [step(@a, [])]

    assert {:ok, plain} = Compiler.compile_spec(plan(steps), good_handlers())
    assert %{async?: true} = find_step(plain, @a)

    assert {:ok, off} = Compiler.compile_spec(plan(steps), good_handlers(), async?: false)
    assert %{async?: false, impl: {NoopStep, _}} = find_step(off, @a)

    assert {:ok, on} = Compiler.compile_spec(plan(steps), good_handlers(), async?: true)
    assert %{async?: true} = find_step(on, @a)
  end

  test "non-boolean async? is refused with :invalid_options" do
    for bad <- [:yes, 1, "true", nil, {:not, :boolean}] do
      assert {:error, %Error{reason: :invalid_options}} =
               Compiler.compile_spec(plan([step(@a, [])]), good_handlers(), async?: bad)
    end

    # control: boolean compiles
    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(plan([step(@a, [])]), good_handlers(), async?: false)
  end

  test "non-list opts: invalid plan spec still hits the catch-all clause" do
    assert {:error, %Error{reason: :invalid_plan_spec}} =
             Compiler.compile_spec(%{iri: 1, steps: []}, %{}, :not_a_list)
  end

  test "non-list or non-keyword opts are refused with :invalid_options, not raised" do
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

    # control: keyword opts compile
    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(plan([step(@a, [])]), good_handlers(), [])
  end

  test "declared inverse alongside native undo/4 forward is validated and wraps" do
    native = %{@a => {NativeUndoStep, []}}

    assert {:error, %Error{reason: :missing_inverse_handler, details: details}} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), native)

    assert details == %{step: @a, inverse: @inv}

    # control: with the inverse supplied the forward is wrapped by ReversibleHandler
    handlers = Map.put(native, @inv, {NoopStep, []})

    assert {:ok, reactor} =
             Compiler.compile_spec(plan([step(@a, [], %{inverse: @inv})]), handlers)

    assert %{impl: {AshPPlan.Steps.ReversibleHandler, _}} = find_step(reactor, @a)

    # control: without a declared inverse the native-undo forward stays unwrapped
    assert {:ok, bare} = Compiler.compile_spec(plan([step(@a, [])]), native)
    assert %{impl: {NativeUndoStep, _}} = find_step(bare, @a)
  end
end
