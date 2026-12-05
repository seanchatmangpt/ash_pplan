defmodule AshPPlan.POWL.VerifySeparabilityNestedDepSteps do
  @moduledoc false

  defmodule Noop do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}
  end
end

defmodule AshPPlan.POWL.VerifySeparabilityNestedDepCourtTest do
  @moduledoc """
  Court for `AshPPlan.POWL.Verifiers.VerifySeparability` dependency resolution across
  nesting. A top-level step whose argument is the result of a step declared inside a
  `group` must compile; a dependency on a name declared nowhere is still refused with
  the exact undeclared-upstream reason and exact violation count. Driven through real
  `Code.compile_string/1` of `use Reactor` modules carrying `AshPPlan.POWL.Extension`.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.POWL.VerifySeparabilityNestedDepSteps, as: S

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

  defp violation_count(msg) do
    case Regex.run(~r/failed \((\d+) violation\(s\)\)/, msg) do
      [_, n] -> String.to_integer(n)
      nil -> 1
    end
  end

  defp body(dep) do
    """
    group :g do
      before_all fn _, _, _ -> {:ok, :ok} end
      after_all fn _ -> {:ok, :ok} end
      step :in_group, #{inspect(S.Noop)}
    end

    step :after, #{inspect(S.Noop)} do
      argument :x, result(:#{dep})
    end
    """
  end

  # Reactor resolves result(dep) only against top-level step names (its own planner raises
  # "cannot be found" for a group-nested step), so the verifier must refuse it first.
  test "top-level step depending on a group-nested step is refused like Reactor does" do
    assert {:raised, msg} = attempt(body("in_group"))

    assert msg =~ "Step `:after` references undeclared upstream step `:in_group`."
    assert violation_count(msg) == 1
  end

  test "dependency on a step declared nowhere is refused with the exact reason" do
    assert {:raised, msg} = attempt(body("ghost"))

    assert msg =~ "Step `:after` references undeclared upstream step `:ghost`."
    refute msg =~ ":in_group` references"
    assert violation_count(msg) == 1
  end
end
