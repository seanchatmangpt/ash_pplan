defmodule AshPPlan.Courts.SemanticCompilerCourtTest do
  @moduledoc """
  Court for v26.10.1 contract items 4-6:
  topology validation precedes Reactor build, steps bind by IRI to real
  `Reactor.Step` modules, and P-PLAN precedence becomes real Reactor result
  dependencies.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Compiler

  defmodule RecordingStep do
    use Reactor.Step

    @impl true
    def run(arguments, context, _options) do
      Agent.update(arguments.input.recorder, &[context.ash_pplan.step_iri | &1])
      {:ok, context.ash_pplan.step_iri}
    end
  end

  defmodule ArithmeticStep do
    use Reactor.Step

    @impl true
    def run(arguments, context, options) do
      n = Keyword.get(options, :n, Map.get(arguments.input, :n, 0))
      %{predecessor_arguments: pred_args} = context.ash_pplan

      incoming =
        pred_args
        |> Map.values()
        |> Enum.map(&Map.fetch!(arguments, &1))
        |> Enum.sum()

      {:ok, n + incoming}
    end
  end

  setup do
    {:ok, recorder} = Agent.start_link(fn -> [] end)
    on_exit(fn -> if Process.alive?(recorder), do: Agent.stop(recorder) end)
    %{recorder: recorder}
  end

  describe "item 4: topology is validated before a Reactor is built" do
    test "cyclic, self-loop, dangling, duplicate, invalid, missing, and empty plans are refused" do
      cases = [
        {
          %{
            iri: "urn:plan:cycle",
            steps: [
              step("urn:step:a", ["urn:step:c"]),
              step("urn:step:b", ["urn:step:a"]),
              step("urn:step:c", ["urn:step:b"])
            ]
          },
          :all,
          :cyclic_plan,
          %{steps: ["urn:step:a", "urn:step:b", "urn:step:c"]},
          "urn:step:a"
        },
        {
          %{iri: "urn:plan:self", steps: [step("urn:step:a", ["urn:step:a"])]},
          :all,
          :cyclic_plan,
          %{steps: ["urn:step:a"]},
          "urn:step:a"
        },
        {
          %{iri: "urn:plan:dangling", steps: [step("urn:step:a", ["urn:step:ghost"])]},
          :all,
          :dangling_predecessors,
          %{edges: [{"urn:step:a", "urn:step:ghost"}]},
          "urn:step:ghost"
        },
        {
          %{iri: "urn:plan:duplicate", steps: [step("urn:step:a"), step("urn:step:a")]},
          :all,
          :duplicate_steps,
          %{steps: ["urn:step:a"]},
          "urn:step:a"
        },
        {
          %{iri: "urn:plan:bad-handler", steps: [step("urn:step:a")]},
          %{"urn:step:a" => NotAModule},
          :invalid_handlers,
          %{steps: ["urn:step:a"]},
          "urn:step:a"
        },
        {
          %{iri: "urn:plan:no-handler", steps: [step("urn:step:a"), step("urn:step:b")]},
          %{"urn:step:a" => RecordingStep},
          :missing_handlers,
          %{steps: ["urn:step:b"]},
          "urn:step:b"
        },
        {
          %{iri: "urn:plan:empty", steps: []},
          %{},
          :empty_plan,
          :any,
          nil
        }
      ]

      for {plan, handler_spec, reason, expected_details, expected_in_msg} <- cases do
        handler_map = if handler_spec == :all, do: handlers(plan), else: handler_spec

        assert {:error, %AshPPlan.Compiler.Error{reason: ^reason} = error} =
                 Compiler.compile_spec(plan, handler_map)

        if expected_details != :any do
          assert error.details == expected_details
        end

        if expected_in_msg do
          assert Exception.message(error) =~ expected_in_msg
        end
      end
    end
  end

  describe "items 5+6: valid plans compile into a Reactor that really runs" do
    test "linear chain executes in precedence order", %{recorder: recorder} do
      plan = %{
        iri: "urn:plan:chain",
        steps: [
          step("urn:step:first"),
          step("urn:step:second", ["urn:step:first"]),
          step("urn:step:third", ["urn:step:second"])
        ]
      }

      assert {:ok, reactor} = Compiler.compile_spec(plan, handlers(plan))
      assert {:ok, "urn:step:third"} = Reactor.run(reactor, %{input: %{recorder: recorder}})
      assert recorded(recorder) == ["urn:step:first", "urn:step:second", "urn:step:third"]
    end

    test "diamond topology honours every precedence edge", %{recorder: recorder} do
      plan = %{
        iri: "urn:plan:diamond",
        steps: [
          step("urn:step:root"),
          step("urn:step:left", ["urn:step:root"]),
          step("urn:step:right", ["urn:step:root"]),
          step("urn:step:sink", ["urn:step:left", "urn:step:right"])
        ]
      }

      assert {:ok, reactor} = Compiler.compile_spec(plan, handlers(plan))
      assert {:ok, "urn:step:sink"} = Reactor.run(reactor, %{input: %{recorder: recorder}})

      order = recorded(recorder)
      assert length(order) == 4
      assert before?(order, "urn:step:root", "urn:step:left")
      assert before?(order, "urn:step:root", "urn:step:right")
      assert before?(order, "urn:step:left", "urn:step:sink")
      assert before?(order, "urn:step:right", "urn:step:sink")
    end

    test "precedence is a real data dependency: sink sums predecessor results" do
      plan = %{
        iri: "urn:plan:sum",
        steps: [
          step("urn:step:a"),
          step("urn:step:b"),
          step("urn:step:c", ["urn:step:a", "urn:step:b"])
        ]
      }

      handlers = %{
        "urn:step:a" => {ArithmeticStep, n: 1},
        "urn:step:b" => {ArithmeticStep, n: 10},
        "urn:step:c" => {ArithmeticStep, n: 100}
      }

      assert {:ok, reactor} = Compiler.compile_spec(plan, handlers)
      assert {:ok, 111} = Reactor.run(reactor, %{input: %{n: 0}})
    end

    test "compiled step is bound by IRI to the real module" do
      plan = %{iri: "urn:plan:inspect", steps: [step("urn:step:only")]}
      assert {:ok, reactor} = Compiler.compile_spec(plan, %{"urn:step:only" => RecordingStep})

      assert %Reactor.Step{
               impl: RecordingStep,
               context: %{ash_pplan: %{step_iri: "urn:step:only"}}
             } =
               Enum.find(reactor.steps, &(&1.name == "urn:step:only"))
    end

    test "independent terminals are collected through the return collector", %{recorder: recorder} do
      plan = %{
        iri: "urn:plan:fan-out",
        steps: [
          step("urn:step:root"),
          step("urn:step:left", ["urn:step:root"]),
          step("urn:step:right", ["urn:step:root"])
        ]
      }

      assert {:ok, reactor} = Compiler.compile_spec(plan, handlers(plan))

      assert {:ok, %{"urn:step:left" => "urn:step:left", "urn:step:right" => "urn:step:right"}} =
               Reactor.run(reactor, %{input: %{recorder: recorder}})
    end
  end

  defp recorded(recorder), do: recorder |> Agent.get(& &1) |> Enum.reverse()

  defp before?(order, a, b),
    do: Enum.find_index(order, &(&1 == a)) < Enum.find_index(order, &(&1 == b))

  defp handlers(%{steps: steps}), do: Map.new(steps, &{&1.iri, RecordingStep})

  defp step(iri, predecessors \\ []) do
    %{iri: iri, label: iri, predecessors: predecessors, inputs: [], outputs: []}
  end
end
