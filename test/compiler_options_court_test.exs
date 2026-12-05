# SPDX-License-Identifier: Apache-2.0
defmodule AshPPlan.CompilerOptionsCourtTest do
  @moduledoc """
  Court for option-key validation in `AshPPlan.Compiler`. Unknown option keys
  (including the typo `async:` for `async?:`) are refused with
  `:invalid_options`; the valid `async?` key is accepted; and the validation
  order is pinned: `compile/3` resolves the plan before options
  (`:unknown_plan` wins), while `compile_spec/3` validates options before the
  plan structure (`:invalid_options` wins over a structurally bad plan).
  """

  use ExUnit.Case, async: false

  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error

  defmodule NoopStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, _context, _opts), do: {:ok, :noop}
  end

  @a "urn:step:options-court:a"

  defp plan do
    %{
      iri: "urn:plan:options-court",
      steps: [%{iri: @a, label: @a, predecessors: [], inputs: [], outputs: []}]
    }
  end

  defp handlers, do: %{@a => {NoopStep, []}}

  test "unknown option key is refused with :invalid_options carrying the opts" do
    opts = [bogus: true]

    assert {:error, %Error{reason: :invalid_options, details: %{opts: ^opts}}} =
             Compiler.compile_spec(plan(), handlers(), opts)

    # control: same plan and handlers with no options compiles
    assert {:ok, %Reactor{}} = Compiler.compile_spec(plan(), handlers(), [])
  end

  test "async: (typo for async?:) is refused, async?: compiles with the same value" do
    typo = [async: false]

    assert {:error, %Error{reason: :invalid_options, details: %{opts: ^typo}}} =
             Compiler.compile_spec(plan(), handlers(), typo)

    assert {:ok, %Reactor{steps: [%{async?: false}]}} =
             Compiler.compile_spec(plan(), handlers(), async?: false)
  end

  test "an unknown key beside a valid async? is still refused" do
    opts = [async?: true, extra: 1]

    assert {:error, %Error{reason: :invalid_options, details: %{opts: ^opts}}} =
             Compiler.compile_spec(plan(), handlers(), opts)

    assert {:ok, %Reactor{steps: [%{async?: true}]}} =
             Compiler.compile_spec(plan(), handlers(), async?: true)
  end

  test "valid async? true and false are both accepted and reach the step" do
    assert {:ok, %Reactor{steps: [%{async?: true}]}} =
             Compiler.compile_spec(plan(), handlers(), async?: true)

    assert {:ok, %Reactor{steps: [%{async?: false}]}} =
             Compiler.compile_spec(plan(), handlers(), async?: false)
  end

  test "compile/3 validates options before resolving the plan" do
    assert {:error, %Error{reason: :invalid_options, details: %{opts: [bogus: true]}}} =
             Compiler.compile("urn:plan:options-court:absent", %{}, bogus: true)

    assert {:error, %Error{reason: :invalid_options}} =
             Compiler.compile("urn:plan:options-court:absent", %{}, async: true)

    # control: valid options on the same unknown plan reach plan lookup
    assert {:error,
            %Error{reason: :unknown_plan, details: %{plan_iri: "urn:plan:options-court:absent"}}} =
             Compiler.compile("urn:plan:options-court:absent", %{}, async?: true)
  end

  test "compile_spec/3 validates options before plan structure" do
    bad_plan = %{iri: "urn:plan:options-court:bad", steps: [:not_a_step]}

    assert {:error, %Error{reason: :invalid_options}} =
             Compiler.compile_spec(bad_plan, handlers(), bogus: true)

    # control: valid options on the same bad plan reach structural validation
    assert {:error, %Error{reason: reason}} =
             Compiler.compile_spec(bad_plan, handlers(), async?: true)

    refute reason == :invalid_options
  end

  test "options are validated before handlers: unknown key wins over missing handlers" do
    assert {:error, %Error{reason: :invalid_options}} =
             Compiler.compile_spec(plan(), %{}, bogus: true)

    assert {:error, %Error{reason: :missing_handlers}} =
             Compiler.compile_spec(plan(), %{}, async?: true)
  end
end
