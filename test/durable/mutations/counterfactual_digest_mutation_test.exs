defmodule AshPPlan.Reactor.Durable.Mutations.CounterfactualDigestMutationTest do
  @moduledoc """
  Anti-vacuity mutation for the counterfactual digest-untouched court
  (`test/durable/counterfactual_test.exs`).

  Production property under test: `Counterfactual.replay/3` never mutates the original ledger —
  the `ledger_digest/3` of the original run is equal before and after every replay and the result
  reports `untouched?: true`.

  Mutation: compile a copy of the production `Counterfactual` source with `do_replay/5` bound to
  the ORIGINAL store instead of a scratch store (the replay then records checkpoints into and
  attempts against the original ledger), under the module name `Mutation.Counterfactual`. The
  digest-untouched property is run against BOTH modules: production reports `untouched?: true`,
  the mutated copy reports `untouched?: false` — so the court's untouched assertion is
  non-vacuous.

  No mocks: real `Store.Ets`, real `Engine`, real Reactor, real counting effects; the mutated
  module is the production source with one mechanical break.
  """
  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.Reactor.Durable.{Clock, Counterfactual, Engine}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  @source_path "lib/ash_pplan/reactor/durable/counterfactual.ex"

  setup do
    DurableFx.install_adapter!()
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)

    effects = :"cfmut_effects_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: effects)
    {:ok, store} = Ets.start_link()
    {:ok, store: store, effects: effects}
  end

  defp compile_mutated! do
    source = File.read!(Path.join(File.cwd!(), @source_path))

    mod_name =
      "AshPPlan.Reactor.Durable.Mutation.Counterfactual#{System.unique_integer([:positive])}"

    # Mechanical break: replay uses the original store as its own scratch, mutating the ledger.
    mutated =
      source
      |> String.replace("AshPPlan.Reactor.Durable.Counterfactual", mod_name)
      |> String.replace(
        "{scratch, owned?, scratch_mod} = scratch_store(opts, mod)",
        "{scratch, owned?, scratch_mod} = {store, false, mod}"
      )

    assert mutated != source, "the mutation needle no longer matches the production source"
    assert mutated =~ "{scratch, owned?, scratch_mod} = {store, false, mod}"

    [{mod, _}] = Code.compile_string(mutated)
    mod
  end

  # Run one real durable run to completion (park on the human-release await, release, finish).
  defp completed_run(store, effects) do
    id = "cfmut_#{System.unique_integer([:positive])}"

    {:ok, _} = Engine.start(store, DurableFx.attrs(id, effects: effects))
    assert {:parked, _} = Engine.attempt(store, id)
    {:ok, _} = Engine.signal(store, id, DurableFx.signal_name(), %{released: true})
    result = Engine.attempt(store, id)
    assert match?({:completed, _}, result), "expected completion, got: #{inspect(result)}"

    id
  end

  test "control: production replay leaves the original ledger untouched", %{
    store: store,
    effects: effects
  } do
    id = completed_run(store, effects)

    assert {:ok, %{untouched?: true}} = Counterfactual.replay(store, id, change: %{})
  end

  test "MUTATION (replay against the original store): the original ledger is mutated", %{
    store: store,
    effects: effects
  } do
    mod = compile_mutated!()
    id = completed_run(store, effects)

    assert {:ok, %{untouched?: untouched}} = mod.replay(store, id, change: %{})
    refute untouched, "the mutated replay must touch the original ledger"
  end
end

defmodule AshPPlan.Reactor.Durable.Mutations.MigrationOrphanMutationTest do
  @moduledoc """
  Anti-vacuity mutation for the `Migration` orphan-refusal court
  (`test/durable/migration_court_test.exs`).

  Production property under test: `Migration.apply/4` refuses a migration that would orphan a
  standing checkpoint on a live parked run, with
  `{:error, %{reason: :orphaned_checkpoints, ...}}`, leaving the run content untouched.

  Mutation: compile a copy of the production `Migration` source with `classify/3`'s final guard
  removed, so orphaned checkpoints are admitted even when `compensate` is false, under the module
  name `Mutation.Migration`. The same property is run against BOTH modules: production refuses,
  the mutated copy admits — so the court's `{:error, :orphaned_checkpoints}` assertion is
  non-vacuous.

  No mocks: the real `Store.Ets`, real `Engine`, real lane-B fixture, and the mutated module is
  the production source itself with one mechanical break.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  Code.require_file("lane_b_fixture.exs", Path.expand("..", __DIR__))

  alias AshPPlan.Durable.LaneBFx
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Migration}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.Effects
  alias AshPPlan.Workflow.Model

  @source_path "lib/ash_pplan/reactor/durable/migration.ex"

  setup do
    LaneBFx.install_adapter!()
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)
    fx = :"mut_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)
    {:ok, store} = Ets.start_link()
    {:ok, store: store, fx: fx}
  end

  defp compile_mutated! do
    source = File.read!(Path.join(File.cwd!(), @source_path))
    mod_name = "AshPPlan.Reactor.Durable.Mutation.Migration#{System.unique_integer([:positive])}"

    # Compile only the main module with a unique name so `Migration.Plan` is never redefined
    # (no global compiler conflict override needed), and `apply/4` still matches
    # the production `%AshPPlan.Reactor.Durable.Migration.Plan{}` struct.
    [_plan_src, migration_src] =
      String.split(source, "defmodule AshPPlan.Reactor.Durable.Migration do", parts: 2)

    mutated =
      ("defmodule #{mod_name} do" <> migration_src)
      # Mechanical break: the orphan refusal branch can never fire.
      |> String.replace("and not compensate,", "and false,")

    assert mutated =~ "and false,"
    [{mod, _}] = Code.compile_string(mutated)
    mod
  end

  # The exact property the migration court asserts on a live parked run.
  defp property(mod, store, fx) do
    id = "mut_#{Integer.to_string(System.unique_integer([:positive]))}"

    {:ok, _} = Engine.start(store, LaneBFx.attrs(id, fx, kinds: %{integrate: :await}))
    assert {:parked, :waiting} = Engine.attempt(store, id)

    old = LaneBFx.model(:linear)

    without_select =
      old.tasks
      |> Enum.map(&Map.from_struct/1)
      |> Enum.map(fn
        %{id: :select} -> nil
        %{id: :execute} = t -> %{t | depends_on: [:observe]}
        t -> t
      end)
      |> Enum.reject(&is_nil/1)

    {:ok, new} = Model.new(name: old.name, goal: old.goal, tasks: without_select)
    {:ok, plan} = Migration.plan(LaneBFx.model(:linear), new)

    mod.apply(store, id, plan)
  end

  test "control: production Migration refuses the orphaning migration", %{store: store, fx: fx} do
    result = property(Migration, store, fx)

    assert {:error, %{reason: :orphaned_checkpoints, orphaned: orphans}} = result
    assert [:select, :execute] = Enum.map(orphans, & &1.task)
  end

  @tag :slow
  test "MUTATION (orphan refusal removed): the same migration is admitted and the court assertion is violated",
       %{
         store: store,
         fx: fx
       } do
    mod = compile_mutated!()
    result = property(mod, store, fx)

    assert {:ok, _} = result,
           "the mutated classify/3 must no longer refuse: #{inspect(result)}"
  end
end
