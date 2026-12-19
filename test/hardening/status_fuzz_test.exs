defmodule AshPPlan.Reactor.Durable.StatusFuzzTest do
  @moduledoc """
  Fuzz and TLA-differential court for `AshPPlan.Reactor.Durable.Status`:
  garbage terms return `false` (never raise), terminal statuses absorb all
  transitions, guards partition cleanly, and `can?/2` matches
  `priv/tla/durable/transitions.exs` on the full `terms x terms` product.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Status

  @all_statuses ~w(pending waiting polling unwinding cancelling unwind_blocked completed failed cancelled)a
  @terminals ~w(completed failed cancelled)a

  @model Code.eval_file(Path.expand("../../priv/tla/durable/transitions.exs", __DIR__))
         |> elem(0)

  @model_pairs MapSet.new(@model.transitions)

  @unknown_atoms ~w(pendng WAITING completedx nil POLLING unwind blocked)a ++
                   [:Pending, :"pending ", :pending__1, :completed0]

  defp garbage do
    [
      nil,
      "",
      "pending",
      "completed",
      <<0::8>>,
      "pending\0",
      {:pending, :waiting},
      {:pending},
      {},
      {1, 2, 3},
      [],
      [:pending],
      [pending: :waiting],
      %{},
      %{status: :pending},
      %{__struct__: Foo, status: :pending},
      0,
      1,
      -1,
      3.14,
      :infinity,
      self(),
      make_ref(),
      fn -> :ok end
    ]
  end

  defp non_statuses, do: @unknown_atoms ++ garbage()
  defp terms, do: Status.all() ++ non_statuses()

  test "all/0 has no duplicates and matches documented status set and TLA model" do
    all = Status.all()
    assert length(all) == length(Enum.uniq(all))
    assert Enum.sort(all) == Enum.sort(@all_statuses)
    assert Enum.sort(@model.statuses) == Enum.sort(all)
    assert length(@model.transitions) == length(Enum.uniq(@model.transitions))
    assert Enum.sort(@model.terminal) == Enum.sort(Enum.filter(all, &Status.terminal?/1))
  end

  test "unary predicates return false on every non-status term" do
    for term <- non_statuses() do
      refute Status.terminal?(term)
      refute Status.parked?(term)
      refute Status.rolling_back?(term)
      refute Status.cancellable?(term)
    end
  end

  test "terminal absorption and guard partition coherence over all statuses" do
    for s <- Status.all() do
      assert Status.terminal?(s) == s in @terminals

      if Status.terminal?(s) do
        for to <- Status.all() do
          refute Status.can?(s, to), "terminal #{inspect(s)} transitioned to #{inspect(to)}"
        end
      end

      buckets = [
        Status.terminal?(s),
        Status.parked?(s),
        Status.rolling_back?(s),
        s == :pending,
        s == :unwind_blocked
      ]

      assert Enum.count(buckets, & &1) == 1, "#{inspect(s)} matched #{Enum.count(buckets, & &1)}"
    end

    assert Status.parked?(:waiting) and Status.parked?(:polling)
    assert Status.rolling_back?(:unwinding) and Status.rolling_back?(:cancelling)

    assert Status.cancellable?(:pending) and Status.cancellable?(:waiting) and
             Status.cancellable?(:polling)

    refute Enum.any?(Status.all(), &(Status.cancellable?(&1) and Status.terminal?(&1)))
  end

  test "can?/2 matches transitions.exs identically across full terms x terms product" do
    ts = terms()

    mismatches =
      for from <- ts,
          to <- ts,
          Status.can?(from, to) != MapSet.member?(@model_pairs, {from, to}) do
        {from, to}
      end

    assert mismatches == []
  end
end
