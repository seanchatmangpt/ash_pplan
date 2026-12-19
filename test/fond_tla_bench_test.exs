defmodule AshPPlan.FONDTLABenchTest do
  @moduledoc """
  Regression bound for the FOND -> TLA+ projection, measured with
  `AshPPlan.Test.FONDTLABench` (real renders, real reader, real validator).

  The bound is on BEAM reductions, not wall-clock: reductions are deterministic
  for a given OTP release and input, so the gate does not flake under host load
  (the v26.9.26 bench ran at load average ~190, where wall-clock medians moved
  by 10x between identical runs). Recorded on OTP 28 (bench receipt
  `bench-ash_pplan-6-*.json`): render ~1190 and reader ~1060 reductions per
  state on the 1000-state retry chain, both doubling within 1% when the domain
  doubles. Bounds: <= 3000 reductions per state and a doubling ratio <= 2.5,
  which admits OTP drift but refuses any quadratic regression (ratio ~4).
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Test.FONDTLABench

  @per_state 3_000
  @doubling 2.5

  for family <- [:retry_chain, :fanout], mode <- [:strong, :strong_cyclic] do
    @tag :slow
    test "render and reader stay linear: #{family} #{mode}" do
      small = FONDTLABench.measure(unquote(family), 500, unquote(mode), 1)
      large = FONDTLABench.measure(unquote(family), 1_000, unquote(mode), 1)

      for row <- [small, large] do
        assert row.verdict == row.reader_verdict, inspect(row)
        assert row.render_reductions <= @per_state * row.states, inspect(row)
        assert row.reader_reductions <= @per_state * row.states, inspect(row)
      end

      assert large.render_reductions / small.render_reductions <= @doubling,
             "render grew superlinearly: #{inspect({small, large})}"

      assert large.reader_reductions / small.reader_reductions <= @doubling,
             "reader grew superlinearly: #{inspect({small, large})}"
    end
  end

  test "known verdicts of the bench families" do
    assert %{verdict: :refused} = FONDTLABench.measure(:retry_chain, 50, :strong, 1)
    assert %{verdict: :admitted} = FONDTLABench.measure(:retry_chain, 50, :strong_cyclic, 1)
    assert %{verdict: :admitted} = FONDTLABench.measure(:fanout, 50, :strong, 1)
    assert %{verdict: :admitted} = FONDTLABench.measure(:fanout, 50, :strong_cyclic, 1)
  end

  @tag :slow
  test "terminal_chain projection stays linear and admits strong" do
    small = FONDTLABench.measure_projection(:terminal_chain, 250)
    large = FONDTLABench.measure_projection(:terminal_chain, 500)

    for row <- [small, large] do
      assert row.verdict == :admitted, inspect(row)
      assert row.refusal == nil, inspect(row)
      assert row.project_reductions <= @per_state * row.states, inspect(row)
    end

    assert large.project_reductions / small.project_reductions <= @doubling,
           "projection grew superlinearly: #{inspect({small, large})}"
  end

  test "terminal_chain :strong admits at n=50" do
    row = FONDTLABench.measure_projection(:terminal_chain, 50)
    assert %{verdict: :admitted, refusal: nil} = row
    assert row.states == 51
  end

  test "the shared bench matrix pins the small-cell verdicts of the bench script" do
    matrix = FONDTLABench.matrix()

    assert length(matrix) == 12
    assert FONDTLABench.projection_sizes() == [100, 1_000, 5_000]

    for {family, 100, mode} <- matrix do
      expected =
        if family == :retry_chain and mode == :strong, do: :refused, else: :admitted

      assert %{verdict: ^expected} = FONDTLABench.measure(family, 100, mode, 1),
             inspect({family, mode})
    end
  end
end

defmodule AshPPlan.Reactor.Durable.CheckpointsTest do
  use ExUnit.Case, async: true
  alias AshPPlan.Reactor.Durable.{Checkpoints, Store.Ets}

  setup do
    {:ok, s} = Ets.start_link([])
    :ok = Checkpoints.ensure_run(Ets, s, "run-1")
    {:ok, s: s}
  end

  test "miss then put then get; second put adopts the standing value", %{s: s} do
    assert :miss = Checkpoints.get_checkpoint(Ets, s, "run-1", "k")
    assert {:ok, %{a: 1}} = Checkpoints.put_checkpoint(Ets, s, "run-1", "k", %{a: 1})
    assert {:ok, %{a: 1}} = Checkpoints.get_checkpoint(Ets, s, "run-1", "k")
    assert {:ok, %{a: 1}} = Checkpoints.put_checkpoint(Ets, s, "run-1", "k", %{a: 2})
  end

  test "ensure_run is idempotent and keys are isolated per run", %{s: s} do
    assert :ok = Checkpoints.ensure_run(Ets, s, "run-1")
    :ok = Checkpoints.ensure_run(Ets, s, "run-2")
    {:ok, _} = Checkpoints.put_checkpoint(Ets, s, "run-1", "k", 1)
    assert :miss = Checkpoints.get_checkpoint(Ets, s, "run-2", "k")
  end
end

defmodule AshPPlan.FOND.SynthesisTest do
  @moduledoc """
  Chicago court for `AshPPlan.FOND.Synthesis`: checks every synthesized policy
  against `AshPPlan.FOND.validate_policy/4` and completeness against a
  brute-force policy enumerator over fixtures and 400 random small domains.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.FOND.Synthesis

  @modes [:strong, :strong_cyclic]

  defp domain!(transitions, goals) do
    {:ok, domain} = FOND.new(transitions, goals)
    domain
  end

  defp retry_loop, do: domain!(%{pending: %{try: [:pending, :done]}, done: %{}}, [:done])

  defp dead_end_branch,
    do: domain!(%{start: %{go: [:dead, :done]}, dead: %{}, done: %{}}, [:done])

  defp spin_trap, do: domain!(%{trap: %{spin: [:trap]}, done: %{}}, [:done])

  defp delayed_prune,
    do:
      domain!(
        %{
          s0: %{a: [:s1, :done], retry: [:s0, :done]},
          s1: %{b: [:dead, :done]},
          dead: %{},
          done: %{}
        },
        [:done]
      )

  defp delayed_prune_no_escape,
    do:
      domain!(%{s0: %{a: [:s1, :done]}, s1: %{b: [:dead, :done]}, dead: %{}, done: %{}}, [:done])

  defp layered_strong do
    domain!(
      %{
        a: %{loop: [:a, :b], step: [:b, :c]},
        b: %{finish: [:done, :alt_done]},
        c: %{finish: [:done]},
        done: %{},
        alt_done: %{}
      },
      [:done, :alt_done]
    )
  end

  test "core fixtures: retry loop, dead-end branch, spin trap, delayed prune, and layered attractor" do
    retry = retry_loop()
    assert {:ok, %{pending: :try} = p} = Synthesis.synthesize(retry, :pending, :strong_cyclic)

    assert {:ok, %{semantics: :strong_cyclic}} =
             FOND.validate_policy(retry, p, :pending, :strong_cyclic)

    assert {:error, {:unsolvable, :strong, [:pending]}} =
             Synthesis.synthesize(retry, :pending, :strong)

    refute oracle_solvable?(retry, :pending, :strong)
    assert oracle_solvable?(retry, :pending, :strong_cyclic)

    for mode <- @modes do
      assert {:error, {:unsolvable, ^mode, [:dead, :start]}} =
               Synthesis.synthesize(dead_end_branch(), :start, mode)
    end

    assert {:error, {:unsolvable, :strong_cyclic, [:trap]}} =
             Synthesis.synthesize(spin_trap(), :trap, :strong_cyclic)

    assert {:ok, %{s0: :retry} = dp} = Synthesis.synthesize(delayed_prune(), :s0, :strong_cyclic)
    assert {:ok, _} = FOND.validate_policy(delayed_prune(), dp, :s0, :strong_cyclic)

    assert {:error, {:unsolvable, :strong_cyclic, [:dead, :s0, :s1]}} =
             Synthesis.synthesize(delayed_prune_no_escape(), :s0, :strong_cyclic)

    layered = layered_strong()

    assert {:ok, %{a: :step, b: :finish, c: :finish} = sp} =
             Synthesis.synthesize(layered, :a, :strong)

    assert {:ok, %{semantics: :strong}} = FOND.validate_policy(layered, sp, :a, :strong)
    assert {:ok, cp} = Synthesis.synthesize(layered, :a, :strong_cyclic)
    assert {:ok, _} = FOND.validate_policy(layered, cp, :a, :strong_cyclic)
  end

  test "boundaries, typed refusals, default mode, facade, and determinism" do
    orphan = domain!(%{start: %{go: [:done]}, orphan: %{go: [:done]}, done: %{}}, [:done])
    assert {:ok, %{start: :go} = policy} = Synthesis.synthesize(orphan, :start, :strong)
    refute Map.has_key?(policy, :orphan)
    assert {:ok, [:done, :orphan, :start]} = Synthesis.solvable_states(orphan, :strong)

    retry = retry_loop()

    for mode <- @modes do
      assert {:ok, %{}} = Synthesis.synthesize(retry, :done, mode)
      assert {:ok, _} = FOND.validate_policy(retry, %{}, :done, mode)

      assert {:error, {:unsolvable, ^mode, [:stuck]}} =
               Synthesis.synthesize(domain!(%{stuck: %{}, done: %{}}, [:done]), :stuck, mode)
    end

    no_goals = domain!(%{a: %{go: [:a]}}, [])
    assert {:ok, []} = Synthesis.solvable_states(no_goals, :strong_cyclic)
    assert {:error, {:unsolvable, :strong_cyclic, [:a]}} = Synthesis.synthesize(no_goals, :a)

    assert {:error, {:unknown_initial_state, :nowhere}} =
             Synthesis.synthesize(retry, :nowhere, :strong)

    assert {:error, {:invalid_mode, :unknown_mode}} =
             Synthesis.synthesize(retry, :pending, :unknown_mode)

    assert {:error, {:invalid_mode, :unknown_mode}} =
             Synthesis.solvable_states(retry, :unknown_mode)

    assert {:error, {:invalid_domain, %{}}} = Synthesis.synthesize(%{}, :pending, :strong)

    assert {:ok, %{pending: :try}} = Synthesis.synthesize(retry, :pending, :weak)
    assert {:ok, [:done, :pending]} = Synthesis.solvable_states(retry, :weak)
    assert {:ok, %{pending: :try}} = Synthesis.synthesize(retry, :pending)
    assert {:ok, %{pending: :try}} = AshPPlan.synthesize_policy(retry, :pending)

    assert {:error, {:unsolvable, :strong, [:pending]}} =
             AshPPlan.synthesize_policy(retry, :pending, :strong)

    layered = layered_strong()

    assert for(_ <- 1..5, do: Synthesis.synthesize(layered, :a, :strong_cyclic))
           |> Enum.uniq()
           |> length() == 1
  end

  test "fixtures and 400 random small domains agree with brute-force policy enumeration" do
    for domain <- [
          retry_loop(),
          dead_end_branch(),
          spin_trap(),
          delayed_prune(),
          delayed_prune_no_escape(),
          layered_strong()
        ] do
      assert_agrees_with_oracle(domain)
    end

    :rand.seed(:exsss, {26, 9, 26})
    for _ <- 1..400, do: assert_agrees_with_oracle(random_domain())
  end

  defp assert_agrees_with_oracle(domain) do
    for initial <- Enum.sort(MapSet.to_list(domain.states)), mode <- @modes do
      oracle = oracle_solvable?(domain, initial, mode)

      case Synthesis.synthesize(domain, initial, mode) do
        {:ok, policy} ->
          assert {:ok, _} = FOND.validate_policy(domain, policy, initial, mode)
          assert oracle, "oracle found no policy: #{inspect({domain, initial, mode})}"

        {:error, {:unsolvable, ^mode, witness}} ->
          refute oracle,
                 "synthesis refused a solvable domain: #{inspect({domain, initial, mode})}"

          assert initial in witness and witness == Enum.sort(witness)
          assert Enum.all?(witness, &(not MapSet.member?(domain.goals, &1)))
      end

      {:ok, solvable} = Synthesis.solvable_states(domain, mode)
      assert initial in solvable == oracle
    end
  end

  defp oracle_solvable?(domain, initial, mode) do
    domain
    |> all_policies()
    |> Enum.any?(&match?({:ok, _}, FOND.validate_policy(domain, &1, initial, mode)))
  end

  defp all_policies(domain) do
    domain.states
    |> MapSet.difference(domain.goals)
    |> MapSet.to_list()
    |> Enum.sort()
    |> Enum.reject(&(FOND.actions(domain, &1) == []))
    |> Enum.reduce([%{}], fn state, policies ->
      for policy <- policies,
          action <- FOND.actions(domain, state),
          do: Map.put(policy, state, action)
    end)
  end

  defp random_domain do
    states = Enum.to_list(0..(Enum.random(1..4) - 1))
    goals = Enum.filter(states, fn _ -> :rand.uniform(3) == 1 end)

    transitions =
      Map.new(states, fn state ->
        actions =
          [:a, :b]
          |> Enum.take(Enum.random(0..2))
          |> Map.new(fn action ->
            {action, for(_ <- 1..Enum.random(1..3), do: Enum.random(states))}
          end)

        {state, actions}
      end)

    domain!(transitions, goals)
  end
end

defmodule AshPPlan.FONDTLAHardeningTest do
  @moduledoc """
  Boundary, adversarial, mutation, and replay falsifiers for `AshPPlan.FOND.to_tla/4`.
  The rendered module is re-read by `AshPPlan.Test.TLAReader` and, when the pinned
  TLC jar is present, by `AshPPlan.Test.TLCCourt`.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.FOND
  alias AshPPlan.FOND.TLA.Mutation
  alias AshPPlan.Test.{FONDCorpus, TLAReader, TLCCourt}

  @modes [:strong, :strong_cyclic]
  @random_count 400

  defp domain!(transitions, goals) do
    {:ok, domain} = FOND.new(transitions, goals)
    domain
  end

  defp elixir_verdict(domain, policy, initial, mode) do
    case FOND.validate_policy(domain, policy, initial, mode) do
      {:ok, _} -> :admitted
      {:error, _} -> :refused
    end
  end

  defp render!(domain, policy, initial, mode) do
    {:ok, rendered} = FOND.to_tla(domain, policy, initial, mode)
    rendered
  end

  describe "independent reader court (no JVM needed)" do
    test "reader verdict == validate_policy on corpus, 400 random domains, and replays stably" do
      for {name, {transitions, goals, policy, initial, expected}} <- FONDCorpus.cases(),
          mode <- @modes do
        domain = domain!(transitions, goals)
        elixir = elixir_verdict(domain, policy, initial, mode)
        reader = TLAReader.check!(render!(domain, policy, initial, mode))
        assert elixir == expected[mode], "#{name} #{mode}"
        assert reader.verdict == elixir, "#{name} #{mode}: reader=#{inspect(reader)}"
      end

      results =
        for {transitions, goals, policy, initial} <- FONDCorpus.random(@random_count),
            mode <- @modes do
          domain = domain!(transitions, goals)
          elixir = elixir_verdict(domain, policy, initial, mode)
          reader = TLAReader.check!(render!(domain, policy, initial, mode))
          assert reader.verdict == elixir, "disagreement #{mode}: #{inspect(reader)}"
          {mode, elixir, reader.kind}
        end

      for mode <- @modes do
        kinds = for {^mode, _v, kind} <- results, uniq: true, do: kind
        assert Enum.sort(kinds) == [:deadlock, :liveness, :no_error], "#{mode}: #{inspect(kinds)}"
      end

      assert FONDCorpus.random(50) == FONDCorpus.random(50)
      refute FONDCorpus.random(50) == FONDCorpus.random(50, {9, 9, 9})
    end
  end

  describe "anti-vacuity and Mutation.suite/1" do
    setup do
      %{
        retry:
          domain!(%{pending: %{attempt: [:pending, :succeeded]}, succeeded: %{}}, [:succeeded]),
        two: domain!(%{s0: %{try: [:s0, :s1]}, s1: %{try: [:s0, :done]}, done: %{}}, [:done])
      }
    end

    test "fairness removal, SF->WF weakening, and tick stuttering flip reader verdicts", %{
      retry: retry,
      two: two
    } do
      rendered = render!(retry, %{pending: :attempt}, :pending, :strong_cyclic)
      assert %{verdict: :admitted} = TLAReader.check!(rendered)

      mutated =
        Regex.replace(
          ~r/Fairness ==\n(  \/\\ SF_vars\([A-Z0-9_]+\)\n)+/,
          rendered.module,
          "Fairness == TRUE\n"
        )

      refute mutated == rendered.module
      assert %{verdict: :refused, kind: :liveness} = TLAReader.check!(mutated)

      two_r = render!(two, %{s0: :try, s1: :try}, :s0, :strong_cyclic)

      assert %{verdict: :refused, kind: :liveness} =
               TLAReader.check!(String.replace(two_r.module, "SF_vars(", "WF_vars("))

      assert %{verdict: :admitted} =
               TLAReader.check!(String.replace(rendered.module, "SF_vars(", "WF_vars("))

      strong_r = render!(retry, %{pending: :attempt}, :pending, :strong)
      assert %{verdict: :refused, kind: :liveness} = TLAReader.check!(strong_r)

      assert %{verdict: :admitted} =
               TLAReader.check!(
                 String.replace(strong_r.module, "tick' = 1 - tick", "tick' = tick")
               )
    end

    test "dropping or retargeting dead-end branches, fragment violations, and Mutation.suite/1",
         %{retry: retry} do
      dead =
        domain!(%{pending: %{attempt: [:pending, :broken]}, broken: %{}, succeeded: %{}}, [
          :succeeded
        ])

      dead_r = render!(dead, %{pending: :attempt}, :pending, :strong_cyclic)
      assert %{verdict: :refused} = TLAReader.check!(dead_r)
      assert dead_r.module =~ "A_1 ==\n  \\/ B_1_1\n  \\/ B_1_2\n"

      assert %{verdict: :refused, kind: :liveness} =
               TLAReader.check!(
                 String.replace(dead_r.module, "A_1 ==\n  \\/ B_1_1\n", "A_1 ==\n")
               )

      assert %{verdict: :admitted} =
               TLAReader.check!(
                 String.replace(dead_r.module, ~s(state' = "s0"), ~s(state' = "s2"))
               )

      strong_r = render!(retry, %{pending: :attempt}, :pending, :strong)

      for broken <- [
            String.replace(strong_r.module, "Init ==", "Init ==="),
            String.replace(strong_r.module, "Next ==\n", "Next == \n"),
            strong_r.module <> "Extra == TRUE\n",
            String.replace(strong_r.module, ~s(Goals == {"s1"}), ~s(Goals == {"s9"})),
            String.replace(strong_r.module, "  \\/ Done\n", "")
          ] do
        refute broken == strong_r.module
        assert_raise RuntimeError, fn -> TLAReader.check!(broken) end
      end

      mutants = Mutation.suite(render!(retry, %{pending: :attempt}, :pending, :strong_cyclic))

      for k <- [
            :drop_goal_property,
            :weaken_strong_fairness,
            :stutter_first_tick,
            :drop_first_branch,
            :undefined_next_action
          ] do
        assert Keyword.has_key?(mutants, k)
      end

      assert_raise RuntimeError, fn ->
        TLAReader.check!(Keyword.fetch!(mutants, :drop_first_branch))
      end
    end
  end

  describe "adversarial inputs and byte-identical replay" do
    @pins %{
      strong:
        "95e90e46e17076738d24adc3227946720c335e70b9e87ce21abd6f3f52f2f97404ad2bc3f06d82d7c00c2d065761811065fa520d03a55a13b1716a8a794efe6c",
      strong_cyclic:
        "354a78c4f16c78715f97a1c7da2df55906761151b98e0fd7b0192f1b8e4b57381d69caeee35f1f5fbaece114ee87f39b38cbb3a6fe7de945cf2e51a543aba36c"
    }

    test "module names, hostile state terms, numeric distinctness, inert entries, and opts" do
      domain = domain!(%{pending: %{attempt: [:succeeded]}, succeeded: %{}}, [:succeeded])

      for name <-
            ~w(MODULE EXTENDS TRUE UNCHANGED Naturals TLC FiniteSets Spec Next Init Done Fairness state vars WF_x SF_retry A_0 B_1_2) do
        assert {:error, %{reason: :invalid_tla_module_name, module_name: ^name}} =
                 FOND.to_tla(domain, %{pending: :attempt}, :pending, :strong, module_name: name)
      end

      for name <- ~w(A_x Bx_1 NextStep FONDPolicy Retry2) do
        assert {:ok, %{module_name: ^name}} =
                 FOND.to_tla(domain, %{pending: :attempt}, :pending, :strong, module_name: name)
      end

      for bad <- ["", "has space", "1lead", "\u00DCmlaut", :atom, nil, 42] do
        assert {:error, %{reason: :invalid_tla_module_name}} =
                 FOND.to_tla(domain, %{pending: :attempt}, :pending, :strong, module_name: bad)
      end

      assert {:ok, %{module_name: "FONDPolicy"}} =
               FOND.to_tla(domain, %{pending: :attempt}, :pending, :strong, unknown: 1)

      assert {:error, %{reason: :invalid_policy_request}} =
               FOND.to_tla(domain, %{pending: :attempt}, :pending, :strong, %{module_name: "X"})

      assert {:error, %{reason: :invalid_policy_request}} =
               FOND.to_tla(%{not: :a_domain}, %{pending: :attempt}, :pending, :strong)

      hostile = [
        "line\u2028sep",
        "para\u2029sep",
        "tab\tand\u0000nul",
        "caf\u00E9",
        "(* open",
        "close *)",
        "---- MODULE Evil ----",
        String.duplicate("=", 80),
        <<255, 0, 1>>,
        {:tuple, "\r\n", [1, 2, 3]}
      ]

      h_domain =
        domain!(Map.new(hostile, &{&1, %{step: [:done]}}) |> Map.put(:done, %{}), [:done])

      h_policy = Map.new(hostile, &{&1, :step})

      for initial <- hostile, mode <- @modes do
        {:ok, rendered} = FOND.to_tla(h_domain, h_policy, initial, mode)
        assert rendered.module =~ ~r/\A[\x20-\x7E\n]*\z/

        refute rendered.module
               |> String.split("\n")
               |> Enum.filter(&String.starts_with?(&1, "\\*"))
               |> Enum.any?(&(&1 =~ "(*" or &1 =~ "*)"))

        assert %{verdict: :admitted} = TLAReader.check!(rendered)
      end

      num_domain = domain!(%{1 => %{go: [1.0]}, 1.0 => %{go: [:g]}, :g => %{}}, [:g])
      {:ok, num_r} = FOND.to_tla(num_domain, %{1 => :go, 1.0 => :go}, 1, :strong)
      assert num_r.state_names |> Map.values() |> Enum.uniq() |> length() == 3

      assert TLAReader.check!(num_r).verdict ==
               elixir_verdict(num_domain, %{1 => :go, 1.0 => :go}, 1, :strong)

      inert = domain!(%{pending: %{attempt: [:done]}, done: %{redo: [:pending]}}, [:done])
      base = render!(inert, %{pending: :attempt}, :pending, :strong)
      noisy = render!(inert, %{pending: :attempt, done: :redo, ghost: :haunt}, :pending, :strong)
      strip = fn m -> m |> String.split("\n") |> Enum.reject(&String.starts_with?(&1, "\\*")) end
      assert strip.(base.module) == strip.(noisy.module) and base.branches == noisy.branches
    end

    test "rendered module + cfg digests are pinned and stable across repeated renders" do
      domain =
        domain!(%{pending: %{attempt: [:pending, :succeeded]}, succeeded: %{}}, [:succeeded])

      for mode <- @modes do
        digests =
          for _ <- 1..3, uniq: true do
            r = render!(domain, %{pending: :attempt}, :pending, mode)

            :crypto.hash(:sha512, r.module <> "\n--cfg--\n" <> r.cfg)
            |> Base.encode16(case: :lower)
          end

        assert [digest] = digests
        assert digest == @pins[mode], "#{mode} digest drifted: #{digest}"
      end
    end
  end

  describe "TLC court classification and mandatory availability" do
    @tag :tmp_dir
    test "classify!/2 requires matching exit code + standalone line; verify_jar! refuses forged jar; require flag enforces",
         %{tmp_dir: dir} do
      ok = "TLC2 Version 2.19\nModel checking completed. No error has been found.\n"
      dead = "Error: Deadlock reached.\nThe behavior up to this point is:\n"
      live = "@!@!@STARTMSG 2116:1 @!@!@\nTemporal properties were violated.\n"

      assert %{verdict: :admitted, kind: :no_error} = TLCCourt.classify!(ok, 0)
      assert %{verdict: :refused, kind: :deadlock} = TLCCourt.classify!(dead, 11)
      assert %{verdict: :refused, kind: :liveness} = TLCCourt.classify!(live, 13)

      for {out, code} <- [
            {ok, 12},
            {dead, 13},
            {live, 11},
            {dead, 0},
            {"", 0},
            {"Parse error: \\* s0 = \"Deadlock reached.\" quoted", 11},
            {"Invariant TypeOK is violated.\nDeadlock reached. was in a comment", 12},
            {"Temporal properties were violated. (echoed inside a trace line)", 13}
          ] do
        assert_raise RuntimeError, ~r/no classifiable verdict/, fn ->
          TLCCourt.classify!(out, code)
        end
      end

      forged = Path.join(dir, "tla2tools.jar")
      File.write!(forged, "not the pinned tla2tools jar")

      assert_raise RuntimeError, ~r/tla2tools digest mismatch/, fn ->
        TLCCourt.verify_jar!(forged)
      end

      absent = {:unavailable, "tla2tools 1.7.4 jar absent at /nonexistent/tla2tools.jar"}

      assert_raise RuntimeError, ~r/ASH_PPLAN_REQUIRE_TLC=1/, fn ->
        TLCCourt.decide_availability(absent, "1")
      end

      for req <- [nil, "0", "true"],
          do: assert(TLCCourt.decide_availability(absent, req) == absent)

      for req <- [nil, "0", "1"], do: assert(TLCCourt.decide_availability(:ok, req) == :ok)

      observed = TLCCourt.observe_availability()

      case {observed, System.get_env("ASH_PPLAN_REQUIRE_TLC")} do
        {{:unavailable, _}, "1"} -> assert_raise RuntimeError, &TLCCourt.availability/0
        _ -> assert TLCCourt.availability() == observed
      end
    end
  end

  @tlc_random_count 40
  @tlc_random_seed {7, 11, 13}

  describe "TLC differential court on the seeded random corpus" do
    case TLCCourt.availability() do
      :ok ->
        @describetag :tlc

      {:unavailable, reason} ->
        IO.puts(
          :stderr,
          "LOUD_SKIP: TLC court unavailable: #{reason} (excluded via :external_oracle)"
        )

        if System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
          IO.puts(:stderr, "LOUD_SKIP: refusing under ASH_PPLAN_LOUD_SKIP_STRICT=1 (exit 3)")
          System.halt(3)
        end

        @describetag :external_oracle
    end

    test "the TLC random corpus has exactly #{@tlc_random_count} replayable domains" do
      corpus = FONDCorpus.random(@tlc_random_count, @tlc_random_seed)
      assert length(corpus) == @tlc_random_count
      assert corpus == FONDCorpus.random(@tlc_random_count, @tlc_random_seed)
    end

    for index <- 0..(@tlc_random_count - 1) do
      @tag timeout: 180_000
      test "TLC verdict == reader verdict == validate_policy on random domain #{index}, both modes" do
        {transitions, goals, policy, initial} =
          @tlc_random_count |> FONDCorpus.random(@tlc_random_seed) |> Enum.at(unquote(index))

        for mode <- @modes do
          domain = domain!(transitions, goals)
          rendered = render!(domain, policy, initial, mode)
          elixir = elixir_verdict(domain, policy, initial, mode)
          reader = TLAReader.check!(rendered)
          tlc = TLCCourt.check!(rendered)

          assert {tlc.verdict, reader.verdict} == {elixir, elixir},
                 "#{mode}: #{inspect({elixir, reader, tlc})}"
        end
      end
    end
  end
end
