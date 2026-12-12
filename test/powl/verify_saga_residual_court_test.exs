defmodule AshPPlan.POWL.VerifySagaResidualSteps do
  @moduledoc false

  defmodule WithUndo do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}

    @impl true
    def undo(_value, _args, _ctx, _opts), do: :ok
  end

  defmodule WithoutUndo do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}
  end

  defmodule RaisingCan do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}

    @impl true
    def can?(_step, _capability), do: raise("can? exploded")
  end

  defmodule ReversibleCan do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, _opts), do: {:ok, :done}

    @impl true
    def can?(_step, :undo), do: true
    def can?(_step, _capability), do: false
  end
end

defmodule AshPPlan.POWL.VerifySagaResidualCourtTest do
  @moduledoc """
  Court for the X9 residual Saga verifier cases, driven through the real Spark
  compile path (`Code.compile_string/1`). Only `Spark.Error.DslError` counts as a
  verifier refusal; any other exception propagates and fails the test, which is
  exactly the unguarded-crash defect the X9 rows close.

  X9a: a `%Reactor{}` struct child must not be reported as `:not_a_module`.
  X9b: a user step module whose `can?/2` raises is refused as a typed DslError.
  X9c: a non-POWL child reactor in a reversible parent is judged by its steps.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.POWL.VerifySagaResidualSteps, as: S

  @rev "powl do\n  reversible? true\nend\n"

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
    e in Spark.Error.DslError -> {:raised, Exception.message(e)}
  end

  defp compiles!(body) do
    assert {:ok, mod} = attempt(body), "control should compile: #{body}"
    mod
  end

  defp refused!(body, fragments) do
    assert {:raised, msg} = attempt(body), "expected compile refusal for: #{body}"

    for fragment <- List.wrap(fragments) do
      assert msg =~ fragment, "message #{inspect(msg)} lacks #{inspect(fragment)}"
    end

    msg
  end

  defp plain_child(steps_body) do
    mod = Module.concat(__MODULE__, "Child#{System.unique_integer([:positive])}")

    Code.compile_string("""
    defmodule #{inspect(mod)} do
      use Reactor
      input :n
      #{steps_body}
    end
    """)

    mod
  end

  defp compose_body(child_source) do
    @rev <>
      """

      input :n

      compose :sub, #{child_source} do
        argument :n, input(:n)
      end
      """
  end

  describe "X9a: compose child kinds" do
    # Reactor.Builder.Compose.compose/5 itself has no clause for an empty %Reactor{} struct
    # child, so a struct child never reaches the verifier through the DSL; only module
    # children do.
    @tag :slow
    test "module child control compiles" do
      good = plain_child("step :inner, #{inspect(S.WithUndo)}")
      compiles!(compose_body(inspect(good)))
    end

    @tag :slow
    test "falsifier: a module child that is not a Reactor still reports :not_a_reactor" do
      refused!(compose_body(inspect(S.WithUndo)), [
        "`:sub`",
        inspect(S.WithUndo),
        ":not_a_reactor"
      ])
    end
  end

  describe "X9b: can?/2 that raises" do
    @tag :slow
    test "raising can?/2 yields a DslError naming the step and module" do
      refused!(
        @rev <> "\nstep :charge, #{inspect(S.RaisingCan)}\n",
        ["`:charge`", inspect(S.RaisingCan)]
      )
    end

    @tag :slow
    test "control: can?/2 answering true for :undo compiles" do
      compiles!(@rev <> "\nstep :charge, #{inspect(S.ReversibleCan)}\n")
    end

    @tag :slow
    test "falsifier: can?/2 answering false is refused with the can? reason, not a crash" do
      refused!(
        @rev <> "\nstep :charge, #{inspect(S.WithoutUndo)}\n",
        ["`:charge`", "(`can?(step, :undo)` is `false`)"]
      )
    end

    @tag :slow
    test "control: raising can?/2 is not consulted when reversible? is false" do
      compiles!("step :charge, #{inspect(S.RaisingCan)}\n")
    end
  end

  describe "X9c: non-POWL child reactor in a reversible parent" do
    @tag :slow
    test "reversible plain child compiles" do
      good = plain_child("step :inner, #{inspect(S.WithUndo)}")
      compiles!(compose_body(inspect(good)))
    end

    @tag :slow
    test "irreversible plain child is refused with the exact violation count" do
      bad = plain_child("step :inner, #{inspect(S.WithoutUndo)}")

      refused!(compose_body(inspect(bad)), [
        "`:sub`",
        "embeds irreversible Reactor `#{inspect(bad)}`",
        "(1 violation(s))"
      ])
    end

    @tag :slow
    test "control: the same irreversible plain child compiles under a non-reversible parent" do
      bad = plain_child("step :inner, #{inspect(S.WithoutUndo)}")

      compiles!("input :n\n\ncompose :sub, #{inspect(bad)} do\n  argument :n, input(:n)\nend\n")
    end
  end
end
