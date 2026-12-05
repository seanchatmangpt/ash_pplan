defmodule AshPPlan.CompilerAuthorizeBypassTest do
  @moduledoc """
  Compile-time refusal of `{DomainAction, authorize?: <not true>}` handlers.

  Positive: `authorize?: true` and an absent key compile. Falsifier: `false`,
  `nil`, and an arbitrary atom are refused with reason `:authorize_bypass_refused`.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error
  alias AshPPlan.Reactor.Steps.DomainAction

  @iri "urn:step:a"
  @base [resource: AshPPlan.Test.DomainActionTenantFixtures.TenantNote, action: :create]

  defp plan,
    do: %{iri: "urn:plan:authz", steps: [%{iri: @iri, predecessors: [], inputs: [], outputs: []}]}

  test "authorize?: true compiles" do
    assert {:ok, _reactor} =
             Compiler.compile_spec(plan(), %{@iri => {DomainAction, @base ++ [authorize?: true]}})
  end

  test "absent authorize? compiles" do
    assert {:ok, _reactor} = Compiler.compile_spec(plan(), %{@iri => {DomainAction, @base}})
  end

  test "authorize? values other than true are refused with the typed reason" do
    for value <- [false, nil, :skip] do
      assert {:error,
              %Error{
                reason: :invalid_handlers,
                details: %{steps: [@iri], reason: :authorize_bypass_refused}
              }} =
               Compiler.compile_spec(plan(), %{
                 @iri => {DomainAction, @base ++ [authorize?: value]}
               })
    end
  end
end
