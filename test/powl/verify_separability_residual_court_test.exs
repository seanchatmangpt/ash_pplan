defmodule AshPPlan.POWL.VerifySeparabilityResidualSteps do
  @moduledoc false

  defmodule Noop do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}
  end
end

defmodule AshPPlan.POWL.VerifySeparabilityResidualCourtTest do
  @moduledoc """
  Residual-gap court for `AshPPlan.POWL.Verifiers.VerifySeparability`, driven through
  real `Code.compile_string/1` of `use Reactor` modules carrying
  `AshPPlan.POWL.Extension`. Each falsifier is paired with a compiling control that
  differs by exactly one property, and asserts the verifier's exact reason string and
  the exact violation count.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.POWL.VerifySeparabilityResidualSteps, as: S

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
      if String.starts_with?(inspect(e.module), inspect(__MODULE__)) do
        {:raised, Exception.message(e)}
      else
        reraise e, __STACKTRACE__
      end

    e in CompileError ->
      if Exception.message(e) =~ "POWL 2.0 separability verification failed" do
        {:raised, Exception.message(e)}
      else
        reraise e, __STACKTRACE__
      end
  end

  defp compiles!(body) do
    assert {:ok, mod} = attempt(body), "control should compile: #{body}"
    mod
  end

  defp refused!(body, fragments, count) do
    assert {:raised, msg} = attempt(body), "expected compile refusal for: #{body}"

    for fragment <- List.wrap(fragments) do
      assert msg =~ fragment, "message #{inspect(msg)} lacks #{inspect(fragment)}"
    end

    assert violation_count(msg) == count, "violation count in #{inspect(msg)}"
    msg
  end

  defp violation_count(msg) do
    case Regex.run(~r/failed \((\d+) violation\(s\)\)/, msg) do
      [_, n] -> String.to_integer(n)
      nil -> 1
    end
  end

  defp steps(names) do
    Enum.map_join(names, "\n", fn n -> "step :#{n}, #{inspect(S.Noop)}" end)
  end

  defp loop(powl_body, step_names) do
    """
    powl do
      kind :loop
      #{powl_body}
    end

    #{steps(step_names)}
    """
  end

  defp cg(edges, step_names) do
    """
    powl do
      kind :choice_graph
      #{edges}
    end

    #{steps(step_names)}
    """
  end

  describe ":loop residual edge and step discipline" do
    @do_redo """
    do_branch :try_charge
    redo_branch :repair_charge
    edge :try_charge, :repair_charge
    edge :repair_charge, :try_charge
    """

    test "control: exact forward and back edges over do/redo compile" do
      compiles!(loop(@do_redo, [:try_charge, :repair_charge]))
    end

    test "missing both edges names both directions in the missing clause" do
      refused!(
        loop(
          """
          do_branch :try_charge
          redo_branch :repair_charge
          """,
          [:try_charge, :repair_charge]
        ),
        "(missing: forward and back)",
        1
      )
    end

    test "missing only the back edge names exactly back" do
      refused!(
        loop(
          """
          do_branch :try_charge
          redo_branch :repair_charge
          edge :try_charge, :repair_charge
          """,
          [:try_charge, :repair_charge]
        ),
        "(missing: back)",
        1
      )
    end

    test "missing only the forward edge names exactly forward" do
      refused!(
        loop(
          """
          do_branch :try_charge
          redo_branch :repair_charge
          edge :repair_charge, :try_charge
          """,
          [:try_charge, :repair_charge]
        ),
        "(missing: forward)",
        1
      )
    end

    test "stray step is refused with the do/redo pair in the message" do
      refused!(
        loop(@do_redo, [:try_charge, :repair_charge, :stray_step]),
        "Loop stray step `:stray_step` lies outside the do/redo subtrees " <>
          "(`:try_charge` / `:repair_charge`)",
        1
      )
    end

    test "unrelated edge between declared steps is refused beside the stray step" do
      refused!(
        loop(
          @do_redo <> "edge :try_charge, :audit_charge\n",
          [:try_charge, :repair_charge, :audit_charge]
        ),
        [
          "Unrelated loop edge `:try_charge -> :audit_charge` is neither the forward edge " <>
            "`:try_charge -> :repair_charge` nor the back edge `:repair_charge -> :try_charge`",
          "Loop stray step `:audit_charge`"
        ],
        2
      )
    end
  end

  describe ":choice_graph residual parallel edges" do
    test "control: one edge per pair compiles" do
      compiles!(
        cg(
          """
          edge :start, :screen_order
          edge :screen_order, :price_order, guard: :ok
          edge :screen_order, :end, guard: :reject
          edge :price_order, :end
          """,
          [:screen_order, :price_order]
        )
      )
    end

    test "two guards on one pair are refused with the collapse explanation" do
      refused!(
        cg(
          """
          edge :start, :screen_order
          edge :screen_order, :price_order, guard: :ok
          edge :screen_order, :price_order, guard: :reject
          edge :price_order, :end
          """,
          [:screen_order, :price_order]
        ),
        "Duplicate Choice Graph edge `:screen_order -> :price_order` " <>
          "(parallel edges with different guards also collapse in the adjacency; " <>
          "one edge per {from, to} pair).",
        1
      )
    end
  end
end
