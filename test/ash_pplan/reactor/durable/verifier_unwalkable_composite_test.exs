defmodule AshPPlan.Reactor.Durable.VerifierUnwalkableCompositeTest do
  @moduledoc """
  A step whose impl is neither a module nor a `{module, opts}` tuple cannot be walked; the
  verifier refuses it with a typed `:unverifiable_nesting` instead of raising.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Verifier

  test "non-atom non-tuple impl yields a typed refusal, not a crash" do
    step = %Reactor.Step{name: :weird, impl: "not-an-impl", arguments: [], async?: false}
    reactor = %{Reactor.Builder.new() | steps: [step]}

    assert {:error,
            %{reason: :unverifiable_nesting, step: :weird, exception: %FunctionClauseError{}}} =
             Verifier.verify(reactor)
  end

  test "checkpointed wrapper carrying an unwalkable inner impl is refused the same way" do
    step = %Reactor.Step{
      name: :wrapped,
      impl: {AshPPlan.Reactor.Durable.Checkpointed, [durable_inner: 42]},
      arguments: [],
      async?: false
    }

    reactor = %{Reactor.Builder.new() | steps: [step]}

    assert {:error, %{reason: :unverifiable_nesting, step: :wrapped}} = Verifier.verify(reactor)
  end
end
