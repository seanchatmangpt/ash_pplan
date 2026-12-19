defmodule AshPPlan.Test.TokyoDepeg.Affidavit do
  @moduledoc """
  Guarded seam to the real affidavit wasm host (`AshAffidavit.Host/Pool`,
  ops commit/verify). ash_affidavit is NOT a mix dep of ash_pplan, so the
  commit court is honest: when `AshAffidavit` is loadable the real wasm host
  is used; otherwise the court records `UNSUPPORTED(no-dep)` — never a fake
  commit.
  """

  # optional runtime-only dep; presence is probed with Code.ensure_loaded?/1
  @compile {:no_warn_undefined, AshAffidavit}

  @doc """
  Commit `payload_bytes` to the real affidavit host when available.

  Returns `{:ok, receipt}` on a real commit, or
  `{:unsupported, reason, message}` when ash_affidavit is not loadable.
  """
  @spec commit(binary(), keyword()) :: {:ok, term()} | {:unsupported, atom(), String.t()}
  def commit(payload, _opts \\ []) do
    if Code.ensure_loaded?(AshAffidavit) do
      cond do
        function_exported?(AshAffidavit, :commit, 1) ->
          AshAffidavit.commit(payload)

        function_exported?(AshAffidavit, :commit, 2) ->
          AshAffidavit.commit(payload, [])

        true ->
          {:unsupported, :no_commit_op, "AshAffidavit loaded but exports no commit/1,2 op"}
      end
    else
      {:unsupported, :no_dep,
       "ash_affidavit is not a mix dep of ash_pplan; SHA-512 identity stays a " <>
         "documented :blake2b stand-in"}
    end
  end
end

# SPDX-License-Identifier: MIT
#
# Local Petri-net trace alignment for the Van der Aalst conformance court
# (test/tokyo_depeg/conformance_alignment_test.exs).
#
# NOTE (ex4pm parity): ash_pplan depends on ex4pm (~> 26.10, Hex). The
# installed ex4pm provides token-based replay only -
# `Ex4pm.Engine.Conformance.TokenReplay.replay/2` over a
# `Ex4pm.Engine.Discovery.InductiveMiner.ProcessTree` - and no A*/uniform-cost
# alignment. Per the work order this module mirrors alignment semantics
# locally: classic Van der Aalst alignment via uniform-cost (Dijkstra) search
# over the synchronous product of the lifecycle Petri net and the trace.
# Costs: synchronous move 0; log move 1; model move 1.
#
# The court asserts this aligner refuses the empty model and the permissive
# model (anti-vacuity).

defmodule AshPplan.TokyoDepeg.Alignment do
  @moduledoc false

  defmodule Model do
    @moduledoc false
    defstruct [:places, :transitions, :initial, :final]
  end

  defmodule Result do
    @moduledoc false
    defstruct [:cost, :moves]
  end

  @type refusal_class ::
          :empty_model
          | :lifecycle_sanctions_omitted
          | :lifecycle_order_violation
          | :lifecycle_unmodelled_activity
          | :permissive_model

  @doc """
  Canonical Tokyo depeg lifecycle Petri net:

      (p0) -RiskPreflight-> (p1) -CollateralCheck-> (p2)
           -SanctionsScreen-> (p3) -Execution-> (p4)

  Initial marking {p0}, final marking {p4}.
  """
  @spec lifecycle() :: {:ok, Model.t()} | {:refused, :empty_model}
  def lifecycle do
    build(
      initial: :p0,
      final: :p4,
      places: [:p0, :p1, :p2, :p3, :p4],
      transitions: [
        {:t_preflight, "RiskPreflight", {:p0, :p1}},
        {:t_collateral, "CollateralCheck", {:p1, :p2}},
        {:t_sanctions, "SanctionsScreen", {:p2, :p3}},
        {:t_execution, "Execution", {:p3, :p4}}
      ]
    )
  end

  @doc """
  Build a model. Refuses the empty model: no transitions, no places,
  dangling initial/final, or transitions referencing unknown places.
  """
  @spec build(keyword()) :: {:ok, Model.t()} | {:refused, :empty_model}
  def build(opts) do
    transitions = Keyword.get(opts, :transitions, [])
    places = opts |> Keyword.get(:places, []) |> MapSet.new()
    initial = Keyword.get(opts, :initial)
    final = Keyword.get(opts, :final)

    cond do
      transitions == [] or places == MapSet.new() ->
        {:refused, :empty_model}

      initial not in places or final not in places ->
        {:refused, :empty_model}

      Enum.any?(transitions, fn {_id, _label, {pin, pout}} ->
        pin not in places or pout not in places
      end) ->
        {:refused, :empty_model}

      true ->
        ts =
          Map.new(transitions, fn {id, label, {pin, pout}} ->
            {id, %{label: label, in: pin, out: pout}}
          end)

        {:ok, %Model{places: places, transitions: ts, initial: initial, final: final}}
    end
  end

  @doc """
  Permissive model: one recycle place (initial and final) with every
  lifecycle activity looping it. Any trace over the lifecycle alphabet
  aligns at cost 0 - the vacuous conformance trap. The court asserts the
  aligner refuses this model outright.
  """
  @spec permissive() :: Model.t()
  def permissive do
    ts =
      Map.new(
        [
          {:t_preflight, "RiskPreflight"},
          {:t_collateral, "CollateralCheck"},
          {:t_sanctions, "SanctionsScreen"},
          {:t_execution, "Execution"}
        ],
        fn {id, label} -> {id, %{label: label, in: :p_loop, out: :p_loop}} end
      )

    %Model{places: MapSet.new([:p_loop]), transitions: ts, initial: :p_loop, final: :p_loop}
  end

  @doc """
  Align `trace` (list of activity-name strings) against `model`.

  `{:ok, %Result{}}` with `cost == 0` means a perfect fit (all synchronous
  moves); `cost > 0` is the Van der Aalst alignment cost. Refuses the empty
  model.
  """
  @spec align(Model.t() | nil, [String.t()]) ::
          {:ok, Result.t()} | {:refused, :empty_model}
  def align(nil, _trace), do: {:refused, :empty_model}

  def align(%Model{transitions: ts} = model, trace) when is_list(trace) do
    if ts == %{} do
      {:refused, :empty_model}
    else
      {:ok, ucs(model, trace)}
    end
  end

  @doc """
  Court verdict: `{:conformant, result}` at cost 0, otherwise map the
  alignment deviation to a typed refusal class:

    * model-move skipping SanctionsScreen -> :lifecycle_sanctions_omitted
    * log-move on Execution -> :lifecycle_unmodelled_activity
    * any other log/model move -> :lifecycle_order_violation
    * permissive model -> :permissive_model
  """
  @spec judge(Model.t(), [String.t()]) ::
          {:conformant, Result.t()} | {:refused, refusal_class()}
  def judge(%Model{} = model, trace) when is_list(trace) do
    if permissive?(model) do
      {:refused, :permissive_model}
    else
      case align(model, trace) do
        {:refused, class} ->
          {:refused, class}

        {:ok, %Result{cost: 0} = result} ->
          {:conformant, result}

        {:ok, %Result{}} ->
          {:refused, classify(trace)}
      end
    end
  end

  # ------------------------------------------------------------
  # Uniform-cost search over the synchronous product
  # ------------------------------------------------------------

  # Entry: {marking map place => token count, trace index}.
  # Frontier: :gb_sets ordered {cost, seq}; parents: state => {cost, parent, move}.
  defp ucs(model, trace) do
    start = {%{model.initial => 1}, 0}
    ucs_loop(model, trace, :gb_sets.singleton({0, 0, start}), %{start => {0, nil, nil}}, 1)
  end

  defp ucs_loop(model, trace, frontier, best, seq) do
    case :gb_sets.take_smallest(frontier) do
      {{cost, _s, state}, rest} ->
        if elem(state, 1) == length(trace) and elem(state, 0) == %{model.final => 1} do
          %Result{cost: cost, moves: path(state, best, %{})}
        else
          successors =
            sync_moves(model, trace, state) ++
              log_moves(trace, state) ++
              model_moves(model, state)

          {f2, b2, s2} =
            Enum.reduce(successors, {rest, best, seq}, fn {next, sc, move}, {f, b, s} ->
              nc = cost + sc
              known = Map.get(b, next)

              if known == nil or nc < elem(known, 0) do
                {:gb_sets.add_element({nc, s, next}, f), Map.put(b, next, {nc, state, move}),
                 s + 1}
              else
                {f, b, s}
              end
            end)

          ucs_loop(model, trace, f2, b2, s2)
        end
    end
  end

  defp sync_moves(model, trace, {marking, index}) when index < length(trace) do
    activity = Enum.at(trace, index)

    for {id, t} <- model.transitions,
        Map.get(marking, t.in, 0) > 0,
        t.label == activity do
      {{advance(marking, t), index + 1}, 0, {:sync, id, activity}}
    end
  end

  defp sync_moves(_model, _trace, _state), do: []

  defp log_moves(trace, {marking, index}) when index < length(trace) do
    [{{marking, index + 1}, 1, {:log_move, Enum.at(trace, index)}}]
  end

  defp log_moves(_trace, _state), do: []

  defp model_moves(model, {marking, index}) do
    for {id, t} <- model.transitions, Map.get(marking, t.in, 0) > 0 do
      {{advance(marking, t), index}, 1, {:model_move, id}}
    end
  end

  defp advance(marking, t) do
    marking
    |> Map.update!(t.in, &(&1 - 1))
    |> Map.update(t.out, 1, &(&1 + 1))
    |> Enum.reject(fn {_p, n} -> n == 0 end)
    |> Map.new()
  end

  defp path(state, best, memo) do
    case Map.get(memo, state) do
      moves when is_list(moves) ->
        moves

      nil ->
        case Map.get(best, state) do
          {_cost, nil, nil} ->
            []

          {_cost, parent, move} ->
            upstream = path(parent, best, Map.put(memo, state, []))
            upstream ++ [move]
        end
    end
  end

  # ------------------------------------------------------------
  # Refusal classification
  # ------------------------------------------------------------

  # Court rule, in precedence order, decided on the trace itself so the
  # verdict is independent of tie-breaks among equal-cost alignments:
  #   1. SanctionsScreen absent from the trace -> sanctions omitted
  #      (the mandatory control stage was skipped).
  #   2. Execution observed more than once (the model admits exactly one
  #      Execution) -> unmodelled activity.
  #   3. Otherwise (all stages present, once each, wrong order) -> order
  #      violation. Cost > 0 is a precondition: a reordered trace can never
  #      align at cost 0 against this sequential net.
  defp classify(trace) do
    cond do
      "SanctionsScreen" not in trace -> :lifecycle_sanctions_omitted
      Enum.count(trace, &(&1 == "Execution")) > 1 -> :lifecycle_unmodelled_activity
      true -> :lifecycle_order_violation
    end
  end

  defp permissive?(%Model{transitions: ts, initial: i, final: f, places: places}) do
    places == MapSet.new([:p_loop]) and i == :p_loop and f == :p_loop and
      Enum.all?(ts, fn {_id, t} -> t.in == :p_loop and t.out == :p_loop end)
  end
end

defmodule AshPPlan.Test.TokyoDepeg.BrokenFence do
  @moduledoc """
  The fencing mutant: a REAL broken implementation (Chicago, no mocks) of the
  duplicate-order fence — a naive check-then-act ETS dedup with NO compare-and-swap.
  The check-then-act window is deliberately widened by a sleep so the 200-task
  barrage interleaves deterministically and several "executors" get through.
  It implements the same behaviour contract as the production Engine-based
  fencing subject in the court: `run_barrage/2` -> `:pass` iff the duplicate
  order executed exactly once across the barrage.
  """

  @doc """
  Barrage of `n` concurrent duplicate orders for `order_id` against a naive
  non-atomic dedup table. Returns `{:fail, executed}` (executed > 1 expected)
  or, in the astronomically unlikely event the race does not interleave,
  `:pass` — which itself fails the anti-vacuity assertion.
  """
  def run_barrage(n, order_id, table \\ :broken_fence_dedup, mode \\ :check_then_act)

  def run_barrage(n, order_id, table, :check_then_act) do
    if :ets.whereis(table) == :undefined do
      :ets.new(table, [:named_table, :public, :set])
    else
      :ets.delete_all_objects(table)
    end

    tasks =
      Enum.map(1..n, fn i ->
        Task.async(fn ->
          # naive check-then-act: read, sleep, write — no atomic claim. The
          # sleep guarantees the barrage interleaves inside the window.
          if :ets.lookup(table, order_id) == [] do
            Process.sleep(:rand.uniform(10))
            :ets.insert(table, {order_id, self(), System.system_time()})
            execute_once(order_id, i)
            {:ok, :executor}
          else
            {:ok, :replay}
          end
        end)
      end)

    results = Task.await_many(tasks, 30_000)
    executed = Enum.count(results, &match?({:ok, :executor}, &1))

    if executed == 1, do: :pass, else: {:fail, executed}
  end

  # SECOND sabotage form — a different defect class, not a race: claim the
  # order FIRST (unconditional insert), then "execute". Every task executes,
  # so `executed == n` deterministically; no timing luck involved. This kills
  # the vacuous outcome where the check-then-act mutant happens to pass on a
  # quiet machine (`:pass` from the race window not interleaving).
  def run_barrage(n, order_id, table, :write_before_check) do
    if :ets.whereis(table) == :undefined do
      :ets.new(table, [:named_table, :public, :set])
    else
      :ets.delete_all_objects(table)
    end

    tasks =
      Enum.map(1..n, fn i ->
        Task.async(fn ->
          # inverted defect: act before check — the claim never fences anything.
          :ets.insert(table, {order_id, self(), System.system_time()})
          execute_once(order_id, i)
          {:ok, :executor}
        end)
      end)

    results = Task.await_many(tasks, 30_000)
    executed = Enum.count(results, &match?({:ok, :executor}, &1))

    if executed == 1, do: :pass, else: {:fail, executed}
  end

  defp execute_once(_order_id, _i), do: :ok
end
