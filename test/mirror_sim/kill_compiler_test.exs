defmodule AshPPlan.MirrorSim.KillCompilerTest do
  @moduledoc """
  Kills mirror-sim mutants that survived their mapped court:
  CMP-03, CMP-19, CMP-20 against lib/ash_pplan/compiler.ex.
  Real compiler, final-state / typed-refusal assertions.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error

  defmodule Passthrough do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, _context, _options), do: {:ok, :passthrough}
  end

  defp step(iri, preds \\ []) do
    %{iri: iri, label: iri, predecessors: preds, inputs: [], outputs: []}
  end

  defp handlers do
    %{
      "urn:kc:a" => Passthrough,
      "urn:kc:b" => Passthrough,
      "" => Passthrough
    }
  end

  # CMP-03: `not MapSet.member?(known, predecessor)` -> `false`
  test "CMP-03 dangling predecessor is refused with the dangling edge named" do
    plan = %{
      iri: "urn:kc:plan_dangling",
      steps: [step("urn:kc:a"), step("urn:kc:b", ["urn:kc:ghost"])]
    }

    assert {:error, %Error{reason: :dangling_predecessors, details: %{edges: edges}}} =
             Compiler.compile_spec(plan, handlers())

    assert edges == [{"urn:kc:b", "urn:kc:ghost"}]
  end

  # CMP-03 alt: dropping Enum.uniq at the predecessor comprehension
  test "CMP-03 same dangling predecessor repeated yields one edge; distinct ones all listed" do
    plan = %{
      iri: "urn:kc:plan_dangling_twice",
      steps: [
        step("urn:kc:a"),
        step("urn:kc:b", ["urn:kc:ghost", "urn:kc:ghost", "urn:kc:ghost2"])
      ]
    }

    assert {:error, %Error{reason: :dangling_predecessors, details: %{edges: edges}}} =
             Compiler.compile_spec(plan, handlers())

    assert edges == [{"urn:kc:b", "urn:kc:ghost"}, {"urn:kc:b", "urn:kc:ghost2"}]
  end

  # CMP-19 alt: admit_powl error clause turned into :ok. Negative control: a
  # genuinely unsound POWL model must be refused with its typed reason.
  test "CMP-19 negative control: loop with choice body is refused with typed reason" do
    alias AshPPlan.POWL

    node =
      POWL.loop(
        "urn:kc:loop",
        POWL.choice("urn:kc:choice", [POWL.activity("urn:kc:a"), POWL.activity("urn:kc:b")]),
        POWL.activity("urn:kc:redo")
      )

    plan = %{
      iri: "urn:kc:plan_bad_powl",
      steps: [step("urn:kc:a"), step("urn:kc:b", ["urn:kc:a"])],
      formalism: :powl,
      plan: node
    }

    assert {:error, %Error{reason: :loop_choice_body, details: details}} =
             Compiler.compile_spec(plan, handlers())

    assert details == %{block: %{block_id: "urn:kc:loop", body_id: "urn:kc:choice"}}

    # Same steps without the unsound model compile.
    assert {:ok, %Reactor{}} =
             Compiler.compile_spec(Map.drop(plan, [:formalism, :plan]), handlers())
  end

  # CMP-19: strict (`formalism: :powl`) unsupported POWL shape is refused fail-closed;
  # non-strict map `plan:` without `formalism: :powl` falls through to structural compilation.
  test "CMP-19 strict unsupported POWL shape is refused; non-strict path compiles" do
    strict_plan = %{
      iri: "urn:kc:plan_unsupported_shape",
      steps: [step("urn:kc:a"), step("urn:kc:b", ["urn:kc:a"])],
      formalism: :powl,
      plan: :not_a_powl_model
    }

    assert {:error, %Error{reason: :unsupported_powl_shape, details: %{}}} =
             Compiler.compile_spec(strict_plan, handlers())

    nonstrict_plan = %{
      iri: "urn:kc:plan_unsupported_shape",
      steps: [step("urn:kc:a"), step("urn:kc:b", ["urn:kc:a"])],
      plan: %{}
    }

    assert {:ok, %Reactor{id: "urn:kc:plan_unsupported_shape"}} =
             Compiler.compile_spec(nonstrict_plan, handlers())
  end

  # CMP-20 alt: guard `byte_size(iri) > 1` — one-character IRI must be accepted
  test "CMP-20 one-character step IRI is accepted" do
    plan = %{
      iri: "urn:kc:plan_one_char",
      steps: [step("x"), step("urn:kc:b", ["x"])]
    }

    handlers = Map.put(handlers(), "x", Passthrough)

    assert {:ok, %Reactor{id: "urn:kc:plan_one_char"}} = Compiler.compile_spec(plan, handlers)
  end

  # CMP-20: `byte_size(iri) > 0` guard dropped
  test "CMP-20 empty step IRI is refused as invalid_step_spec" do
    plan = %{
      iri: "urn:kc:plan_empty_iri",
      steps: [step("urn:kc:a"), step("")]
    }

    assert {:error, %Error{reason: :invalid_step_spec, details: %{steps: bad}}} =
             Compiler.compile_spec(plan, handlers())

    assert [%{iri: ""}] = bad
  end
end
