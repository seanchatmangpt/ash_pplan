defmodule AshPPlan.CompilerRefusalTest do
  @moduledoc """
  Every refusal `AshPPlan.Compiler` claims is proven to actually refuse.
  Real compiler, real Reactor execution on positive controls.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error

  defmodule TraceStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, context, _options), do: {:ok, context.ash_pplan.step_iri}
  end

  @terminal_limit 16

  defp step(iri, predecessors \\ []),
    do: %{iri: iri, label: iri, predecessors: predecessors, inputs: [], outputs: []}

  defp plan_with_terminals(count),
    do: %{iri: "urn:plan:fanout-#{count}", steps: Enum.map(1..count, &step("urn:step:#{&1}"))}

  defp handlers(%{steps: steps}), do: Map.new(steps, &{&1.iri, TraceStep})

  test "refuses unknown plan IRI with a readable message and invalid compile args" do
    assert {:error, %Error{reason: :unknown_plan, details: %{plan_iri: "urn:plan:absent"}} = err} =
             AshPPlan.compile_plan("urn:plan:absent", %{})

    assert Exception.message(err) =~ "ash_pplan compiler refused unknown_plan"
    assert {:error, %Error{reason: :invalid_compile_arguments}} = AshPPlan.compile_plan(nil, %{})
    assert {:error, %Error{reason: :invalid_compile_arguments}} = Compiler.compile("urn:p", [])
  end

  test "refuses malformed plan specs, empty plans, duplicate steps, and improper lists" do
    assert {:error, %Error{reason: :invalid_plan_spec}} = Compiler.compile_spec(%{}, %{})

    assert {:error, %Error{reason: :invalid_plan_spec}} =
             Compiler.compile_spec(%{iri: :not_a_binary, steps: []}, %{})

    assert {:error, %Error{reason: :empty_plan}} =
             Compiler.compile_spec(%{iri: "urn:plan:empty", steps: []}, %{})

    assert {:error, %Error{reason: :duplicate_steps, details: %{steps: ["urn:step:a"]}}} =
             Compiler.compile_spec(
               %{iri: "urn:plan:dup", steps: [step("urn:step:a"), step("urn:step:a")]},
               %{"urn:step:a" => TraceStep}
             )

    assert {:error, %Error{reason: :invalid_plan_spec, details: %{reason: :improper_step_list}}} =
             Compiler.compile_spec(
               %{iri: "urn:plan:improper", steps: [step("urn:step:a") | :tail]},
               %{"urn:step:a" => TraceStep}
             )

    for bad <- [
          %{step("urn:step:a") | predecessors: ["urn:step:b" | :tail]},
          %{step("urn:step:a") | inputs: [:not_binary]},
          %{step("urn:step:a") | outputs: :not_a_list}
        ] do
      assert {:error, %Error{reason: :invalid_step_spec}} =
               Compiler.compile_spec(
                 %{iri: "urn:plan:bad-step", steps: [bad]},
                 %{"urn:step:a" => TraceStep}
               )
    end
  end

  test "refuses invalid handlers and non-keyword handler options; valid options compile" do
    plan = %{iri: "urn:plan:bad-handler", steps: [step("urn:step:a")]}

    assert {:error, %Error{reason: :invalid_handlers, details: %{steps: ["urn:step:a"]}}} =
             Compiler.compile_spec(plan, %{"urn:step:a" => String})

    assert {:error, %Error{reason: :invalid_handlers}} =
             Compiler.compile_spec(plan, %{"urn:step:a" => "not even a module"})

    for options <- [[1, 2], [{"string", 1}], [{:ok, 1} | :tail]] do
      assert {:error, %Error{reason: :invalid_handlers, details: %{steps: ["urn:step:a"]}}} =
               Compiler.compile_spec(plan, %{"urn:step:a" => {TraceStep, options}})
    end

    assert {:ok, _reactor} =
             Compiler.compile_spec(plan, %{"urn:step:a" => {TraceStep, value: 1}})
  end

  test "admits bounded terminal fan-out (16) and refuses the first one beyond it (17)" do
    admitted = plan_with_terminals(@terminal_limit)
    assert {:ok, _reactor} = Compiler.compile_spec(admitted, handlers(admitted))

    refused = plan_with_terminals(@terminal_limit + 1)

    assert {:error,
            %Error{
              reason: :too_many_terminal_steps,
              details: %{count: 17, maximum: @terminal_limit}
            }} = Compiler.compile_spec(refused, handlers(refused))
  end

  test "duplicated predecessor binds once and compiled step refs are deterministic and portable" do
    plan = %{
      iri: "urn:plan:dup-predecessor",
      steps: [step("urn:step:a"), step("urn:step:b", ["urn:step:a", "urn:step:a"])]
    }

    assert {:ok, reactor} = Compiler.compile_spec(plan, handlers(plan))
    assert {:ok, "urn:step:b"} = Reactor.run(reactor, %{input: nil})

    refs_plan = %{iri: "urn:plan:refs", steps: [step("urn:step:a"), step("urn:step:b")]}
    assert {:ok, refs_reactor} = Compiler.compile_spec(refs_plan, handlers(refs_plan))
    assert Enum.all?(refs_reactor.steps, &(&1.ref == &1.name))
    assert AshPPlan.Reactor.Durable.Portable.portable?(refs_reactor)
  end

  test "execute refuses invalid argument shapes instead of raising" do
    for args <- [
          [nil, %{}, :input, %{}, []],
          ["urn:plan:absent", [], :input, %{}, []],
          ["urn:plan:absent", %{}, :input, nil, []],
          ["urn:plan:absent", %{}, :input, %{}, :not_a_list],
          ["urn:plan:absent", %{}, :input, %{}, [:not_keyword]],
          ["urn:plan:absent", %{}, :input, %{}, [{:run_id, "r"} | :tail]]
        ] do
      assert {:error, %Error{reason: :invalid_execute_arguments}} =
               apply(AshPPlan, :execute, args)
    end
  end
end
