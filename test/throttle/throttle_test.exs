defmodule AshPPlan.ThrottleCompileTest do
  # Runtime Reactor/Spark compiles are ~0.2s each; slow tier only. Each fixture
  # is compiled exactly once in setup_all and shared.
  use ExUnit.Case, async: true

  @moduletag :slow

  defmodule Noop do
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:ok, :done}
  end

  defp compile(body) do
    mod = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      result =
        try do
          Code.compile_string("""
          defmodule #{inspect(mod)} do
            use Reactor, extensions: [AshPPlan.Throttle.Extension]
            #{body}
          end
          """)

          :ok
        rescue
          e -> {:raised, e}
        end

      send(self(), {:r, result})
    end)

    receive do
      {:r, r} -> r
    end
  end

  defp steps, do: "step :a, #{inspect(Noop)}\nstep :b, #{inspect(Noop)}"

  defp graph(extra) do
    """
    powl do
      kind :choice_graph
      edge :start, :a
      edge :a, :b
      edge :b, :end
      #{extra}
    end
    #{steps()}
    """
  end

  setup_all do
    %{
      acyclic: compile(graph("")),
      back_edge: compile(graph("edge :b, :a")),
      retry:
        compile("""
        powl do
          kind :choice_graph
          edge :start, :a
          edge :a, :b
          edge :b, :a
          edge :b, :end
        end
        #{steps()}
        """)
    }
  end

  test "acyclic choice graph compiles; the same graph plus a back edge is refused", ctx do
    assert :ok = ctx.acyclic

    # Falsifier: proves the extension is active, so the :ok above is not vacuous.
    assert {:raised, %Spark.Error.DslError{message: msg}} = ctx.back_edge
    assert msg =~ "POWL throttle: cyclic choice-graph retry"
  end

  test "cyclic choice-graph retry fails compile with the exact error", ctx do
    assert {:raised, %Spark.Error.DslError{message: msg}} = ctx.retry

    assert msg =~
             "POWL throttle: cyclic choice-graph retry :a -> :b -> :a; " <>
               "model retries with `kind :loop`"
  end
end

defmodule AshPPlan.ThrottleTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Throttle.{Cooldown, Gate, Verdict}
  alias AshPPlan.Verifiers.VerifyThrottleLoop

  test "cycle/1 finds nothing in a DAG and a self-loop in a self-loop" do
    assert VerifyThrottleLoop.cycle([{:a, :b}, {:b, :c}, {:a, :c}]) == nil
    assert VerifyThrottleLoop.cycle([{:a, :a}]) == [:a, :a]
  end

  test "cycle/1 terminates on a dense layered DAG and still finds a back edge" do
    nodes = for i <- 1..24, do: i
    dag = for i <- nodes, j <- nodes, j > i, do: {i, j}
    assert VerifyThrottleLoop.cycle(dag) == nil
    path = VerifyThrottleLoop.cycle(dag ++ [{24, 1}])
    assert [first | _] = path
    assert List.last(path) == first
    assert 24 in path
  end

  test "gate: typed error on out-of-domain inputs" do
    {:ok, v} = Verdict.new(w: 2, cooldown_until_ms: 0, reason: :severe)
    {:ok, cd} = Cooldown.new(1000, 8000)
    base = %{in_flight: 1, redo_count: 0, max_redo: 3, now_ms: 0}
    assert Gate.decide(v, cd, :t, %{base | now_ms: -1}) == {:error, {:invalid, :now_ms}}
    assert Gate.decide(v, cd, :t, %{base | redo_count: -1}) == {:error, {:invalid, :redo_count}}
    assert Gate.decide(v, cd, :t, %{base | max_redo: 0}) == {:error, {:invalid, :max_redo}}
    assert Gate.decide(%{v | w: 0}, cd, :t, base) == {:error, {:invalid, :w}}
  end

  test "verdict refuses missing and out-of-range fields" do
    assert {:error, {:missing, :w}} = Verdict.new(cooldown_until_ms: 0, reason: :increase)
    assert {:error, {:out_of_range, :w}} = Verdict.new(w: 0, cooldown_until_ms: 0, reason: :soft)

    assert {:error, {:out_of_range, :reason}} =
             Verdict.new(w: 1, cooldown_until_ms: 0, reason: :bogus)

    assert {:ok, %Verdict{w: 4}} = Verdict.new(w: 4, cooldown_until_ms: 0, reason: :increase)
  end

  test "cooldown doubles per failure, caps, honors retry_after, clears on success" do
    {:ok, cd} = Cooldown.new(1000, 5000)
    cd = Cooldown.record_failure(cd, :t, 0)
    assert Cooldown.status(cd, :t, 999) == {:cooling, 1000}
    assert Cooldown.status(cd, :t, 1000) == :ready
    cd = Cooldown.record_failure(cd, :t, 1000)
    assert Cooldown.status(cd, :t, 2999) == {:cooling, 3000}
    cd = Cooldown.record_failure(cd, :t, 3000)
    cd = Cooldown.record_failure(cd, :t, 7000)
    assert Cooldown.status(cd, :t, 11_999) == {:cooling, 12_000}
    cd = Cooldown.record_failure(cd, :t, 12_000, 9000)
    assert Cooldown.status(cd, :t, 20_999) == {:cooling, 21_000}
    assert Cooldown.status(cd, :other, 0) == :ready
    assert Cooldown.status(Cooldown.record_success(cd, :t), :t, 0) == :ready
    assert {:error, :invalid_bounds} = Cooldown.new(10, 5)
  end

  test "gate: cap, cooldown, bound" do
    {:ok, v} = Verdict.new(w: 2, cooldown_until_ms: 100, reason: :severe)
    {:ok, cd} = Cooldown.new(1000, 8000)
    base = %{in_flight: 1, redo_count: 0, max_redo: 3, now_ms: 100}
    assert Gate.decide(v, cd, :t, base) == :proceed
    assert Gate.decide(v, cd, :t, %{base | now_ms: 99}) == {:hold, :cooldown, 100}

    assert Gate.decide(v, cd, :t, %{base | in_flight: 2}) ==
             {:hold, :wip_cap, %{in_flight: 2, w: 2}}

    assert Gate.decide(v, cd, :t, %{base | redo_count: 3}) == {:refuse, :redo_bound_exhausted}
    cd = Cooldown.record_failure(cd, :t, 100)
    assert Gate.decide(v, cd, :t, base) == {:hold, :cooldown, 1100}
    assert Gate.decide(v, cd, :t, %{base | now_ms: 1100}) == :proceed
  end
end
