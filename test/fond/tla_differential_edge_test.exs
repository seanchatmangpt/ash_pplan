defmodule AshPPlan.FOND.TLADifferentialEdgeTest do
  @moduledoc """
  Edge extension of the durable TLA+ differential court. Probes real typed
  refusals (`:no_such_run`, `:path_in_use`, `unwind_blocked` self-transition,
  `{:horizon_exceeded, k, witness}`) against real `Engine`, `Store.Ets`,
  `Store.Dets`, and `PolicySupervisor`, asserting agreement with generated
  `priv/tla/durable/transitions.exs` and `DurableProtocol.cfg` guard mutants.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  Code.require_file("lane_b_fixture.exs", Path.expand("../durable", __DIR__))

  alias AshPPlan.Durable.LaneBFx
  alias AshPPlan.FOND
  alias AshPPlan.FOND.PolicySupervisor
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Status}
  alias AshPPlan.Reactor.Durable.Store.{Dets, Ets}
  alias AshPPlan.Test.{Effects, TLAReader}

  @dir Path.expand("../../priv/tla/durable", __DIR__)
  @model Code.eval_file(Path.join(@dir, "transitions.exs")) |> elem(0)

  @unwind_edge_pairs [
    unwind_blocked: :unwind_blocked,
    unwinding: :unwind_blocked,
    cancelling: :unwind_blocked,
    unwind_blocked: :unwinding,
    unwind_blocked: :cancelling,
    unwind_blocked: :failed,
    unwind_blocked: :cancelled
  ]

  @refused_pairs [
    completed: :waiting,
    failed: :pending,
    cancelled: :waiting,
    pending: :cancelled,
    unwinding: :completed
  ]

  describe "generated model == Status.can?/2 on the refusal-edge pairs" do
    test "all status pairs, edge pairs, refused pairs, and terminal sets agree" do
      for from <- Status.all(), to <- Status.all() do
        assert {from, to} in @model.transitions == Status.can?(from, to),
               "ontology drift on #{inspect(from)} -> #{inspect(to)}"
      end

      for {from, to} <- @unwind_edge_pairs do
        assert {from, to} in @model.transitions
        assert Status.can?(from, to)
      end

      for {from, to} <- @refused_pairs do
        refute {from, to} in @model.transitions
        refute Status.can?(from, to)
      end

      assert Enum.sort(@model.statuses) == Enum.sort(Status.all())

      assert Enum.sort(@model.terminal) ==
               Enum.sort(Enum.filter(Status.all(), &Status.terminal?/1))
    end
  end

  describe "real refusal probes agree with the generated model" do
    setup do
      LaneBFx.install_adapter!()
      Clock.use_test_clock()
      on_exit(&Clock.reset/0)
      name = :"tla_edge_fx_#{System.unique_integer([:positive])}"
      {:ok, _} = Effects.start_link(name: name)
      {:ok, ets} = Ets.start_link()
      %{store: ets, fx: name}
    end

    test "orphan signal returns :no_such_run without writes; parked counterpart succeeds", %{
      store: store,
      fx: fx
    } do
      assert {:error, :no_such_run} = Engine.signal(store, "missing-run", "go", :now)
      assert Engine.fetch(store, "missing-run") == nil

      assert {:waiting, :waiting} in @model.transitions and Status.can?(:waiting, :waiting)

      opts = [store_module: Ets]
      attrs = LaneBFx.attrs("edge-orphan-ctl", fx, kinds: %{integrate: :await})
      {:ok, _} = Engine.start(store, attrs, opts)
      assert {:parked, :waiting} = Engine.attempt(store, "edge-orphan-ctl", opts)
      assert {:ok, _signal} = Engine.signal(store, "edge-orphan-ctl", "go", :now, opts)
      assert Engine.fetch(store, "edge-orphan-ctl").status == :waiting
    end

    test "path_in_use refuses duplicate DETS open without creating rows" do
      Process.flag(:trap_exit, true)
      path = edge_dets_path()
      on_exit(fn -> File.rm(path) end)
      {:ok, s} = Dets.start_link(path: path)

      assert {:error, {:path_in_use, _}} = Dets.start_link(path: path)
      assert {:error, {:path_in_use, _}} = Dets.start_link(path: String.to_charlist(path))
      assert Engine.fetch(s, "never-started") == nil
      assert Status.can?(:pending, :waiting) and {:pending, :waiting} in @model.transitions
    end

    test "unwind_blocked self-transition witnessed by a second failed rollback" do
      log = :"tla_edge_unwind_#{System.unique_integer([:positive])}"
      {:ok, _} = Agent.start_link(fn -> %{order: [], fail?: true} end, name: log)
      {:ok, store} = Ets.start_link([])

      run_id = "edge-self-loop"
      ctx = %{AshPPlan.Reactor.context_key() => %{subject: "ni:///sha-512;edge", workflow: :edge}}
      {:ok, _} = Engine.start(store, %{id: run_id, context: ctx})

      {:ok, _cp} =
        Ets.record(store, run_id, AshPPlan.Reactor.Durable.Key.for_name(:a), "a", :out, %{
          impl: {EdgeUndoStep, [name: log]},
          args: %{}
        })

      assert {:ok, _} = Engine.cancel(store, run_id)
      assert {:failed, _} = Engine.attempt(store, run_id)
      assert Engine.fetch(store, run_id).status == :unwind_blocked

      assert {:failed, _} = Engine.attempt(store, run_id)
      assert Engine.fetch(store, run_id).status == :unwind_blocked

      assert {:unwind_blocked, :unwind_blocked} in @model.transitions
      assert Status.can?(:unwind_blocked, :unwind_blocked)
      refute Status.can?(:unwind_blocked, :waiting)
      refute {:unwind_blocked, :waiting} in @model.transitions

      assert {:ok, _} =
               Ets.transition(store, run_id, [:unwind_blocked], :unwind_blocked, %{error: :fresh})

      assert {:error, _} = Ets.transition(store, run_id, [:unwind_blocked], :waiting, %{})
    end

    test "horizon_exceeded is deterministic and leaves the status relation intact" do
      {:ok, domain} = FOND.new(%{a: %{go: [:b]}, b: %{}}, [:b])
      {:ok, sup0} = PolicySupervisor.start(domain, :a, :strong_cyclic, horizon: 1)
      refute PolicySupervisor.horizon_exceeded?(sup0)
      assert {:ok, %{kind: :fond_action, action: :go}} = PolicySupervisor.intent(sup0)

      assert {:ok, sup1} = PolicySupervisor.observe(sup0, sup0.epoch, :b)
      assert PolicySupervisor.horizon_exceeded?(sup1)

      assert {:error, {:horizon_exceeded, 1, witness}} =
               PolicySupervisor.observe(sup1, sup1.epoch, :b)

      assert {:error, {:horizon_exceeded, 1, ^witness}} =
               PolicySupervisor.observe(sup1, sup1.epoch, :b)

      assert Regex.match?(~r/\A[0-9a-f]{128}\z/, witness)

      for from <- Status.all(), to <- Status.all() do
        assert {from, to} in @model.transitions == Status.can?(from, to)
      end
    end
  end

  describe "FOND x TLA differential over the generated durable edge graph" do
    test "ontology edge graph validates as a FOND domain and renders; reader == elixir" do
      outgoing =
        Enum.group_by(@model.transitions, &elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {from, tos} -> {from, Map.new(tos, &{"to_#{&1}", [&1]})} end)

      transitions = Map.new(Status.all(), &{&1, Map.get(outgoing, &1, %{})})
      assert {:ok, domain} = FOND.new(transitions, [:cancelled])

      policy = %{
        pending: "to_cancelling",
        cancelling: "to_unwind_blocked",
        unwind_blocked: "to_cancelled"
      }

      assert {:ok, _report} = FOND.validate_policy(domain, policy, :pending, :strong)
      assert {:ok, rendered} = FOND.to_tla(domain, policy, :pending, :strong)
      assert TLAReader.check!(rendered).verdict == :admitted
      assert rendered.module =~ "B_"
      assert transitions[:unwind_blocked]["to_unwind_blocked"] == [:unwind_blocked]
    end
  end

  describe "DurableProtocol.cfg properties refuse the edge mutants" do
    case AshPPlan.Test.TLCCourt.availability() do
      :ok ->
        @describetag :tlc
        @protocol File.read!(Path.join(@dir, "DurableProtocol.tla"))
        @cfg File.read!(Path.join(@dir, "DurableProtocol.cfg"))

        defp mutate(guard_id) do
          re = ~r/^  \/\\ .* \\\* guard:#{guard_id}$/m
          assert Regex.match?(re, @protocol), "guard #{guard_id} absent"
          Regex.replace(re, @protocol, "  /\\ TRUE \\* guard:#{guard_id}")
        end

        for {guard, property} <- [
              {"cancel_from", "TerminalAbsorbing"},
              {"settle_from", "CancelNeverOverwritten"}
            ] do
          test "TLC: mutant dropping guard:#{guard} is refused via #{property}" do
            alias AshPPlan.Test.TLCCourt
            TLCCourt.verify_jar!()

            rendered = %{
              module_name: "DurableProtocol",
              module: mutate(unquote(guard)),
              cfg: @cfg
            }

            assert %{verdict: :refused} = TLCCourt.check!(rendered)
          end
        end

      {:unavailable, reason} ->
        IO.puts(
          :stderr,
          "LOUD_SKIP: TLC court unavailable: #{reason} (excluded via :external_oracle)"
        )

        if System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
          IO.puts(:stderr, "LOUD_SKIP: refusing under ASH_PPLAN_LOUD_SKIP_STRICT=1 (exit 3)")
          System.halt(3)
        end

        @tag :external_oracle
        test "TLC: guard-dropping mutants are refused (court unavailable)" do
          :ok
        end
    end
  end

  defp edge_dets_path do
    Path.join(
      System.tmp_dir!(),
      "ash_pplan_tla_edge_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
    )
  end
end

defmodule EdgeUndoStep do
  @moduledoc false
  use Reactor.Step

  @impl true
  def run(_args, _ctx, _opts), do: {:ok, :done}

  @impl true
  def undo(_value, _args, _ctx, opts) do
    if Agent.get(Keyword.fetch!(opts, :name), & &1.fail?), do: {:error, :refused}, else: :ok
  end
end
