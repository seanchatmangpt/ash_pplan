defmodule AshPPlan.Reactor.Durable.UnwindUndoableRaiseTest do
  @moduledoc """
  An `undoable?` check that raises leaves the checkpoint unresolved and logged, not silently skipped.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  import ExUnit.CaptureLog

  alias AshPPlan.Reactor.Durable.{Key, Unwind}
  alias AshPPlan.Reactor.Durable.Store.Ets

  defmodule BadCan do
    @moduledoc false
    def can?(_step, _capability), do: raise(ArgumentError, "boom")
  end

  test "raising can?/2 reports the checkpoint unresolved and logs the class" do
    {:ok, store} = Ets.start_link()

    {:ok, _} =
      Ets.start_run(store, %{
        id: "ur1",
        context: %{
          AshPPlan.Reactor.context_key() => %{subject: "ni:///sha-512;court", workflow: :court}
        }
      })

    {:ok, _} =
      Ets.record(store, "ur1", Key.for_name(:a), Key.label(:a), :out, %{
        impl: {BadCan, []},
        args: %{},
        name: :a
      })

    log =
      capture_log(fn ->
        assert {:ok, [label]} = Unwind.run(store, "ur1", store_module: Ets)
        assert label == Key.label(:a)
      end)

    assert log =~ "ArgumentError"
  end
end
