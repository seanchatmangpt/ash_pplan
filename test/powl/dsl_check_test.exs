# SPDX-License-Identifier: Apache-2.0
defmodule AshPPlan.POWL.Dsl.CheckTest do
  use ExUnit.Case, async: true

  doctest AshPPlan.POWL.Dsl.Check

  alias AshPPlan.POWL
  alias AshPPlan.POWL.Dsl.Check
  alias AshPPlan.POWL.Verifier

  @diamond [{:start, :a}, {:start, :b}, {:a, :halt}, {:b, :halt}]
  @malformed {:error, %{reason: :malformed, nodes: []}}

  test "positive controls accept valid graphs and reversible sagas" do
    for {kind, edges} <- [
          {:partial_order, [{:a, :b}, {:b, :c}, {:a, :c}]},
          {:partial_order, [{:a, :b}, {:a, :b}]},
          {:partial_order, [{:a, :b}, {:c, :d}]},
          {:choice_graph, @diamond},
          {:choice_graph, [{:start, :halt}, {:start, :halt}]},
          {:choice_graph, [{:start, :a}, {:a, :halt}]},
          {:loop, [{:do, :redo}]}
        ] do
      assert Check.separability(kind, edges) == :ok
    end

    assert Check.saga(true, [%{name: :pay, side_effecting?: true, inverse: :refund}]) == :ok
    assert Check.saga(false, [%{name: :pay, side_effecting?: true, inverse: nil}]) == :ok
  end

  test "separability falsifiers return exact reason and exact nodes" do
    for {kind, edges, reason, nodes} <- [
          {:partial_order, [{:b, :c}, {:a, :a}], :reflexive_edge, [:a]},
          {:partial_order, [{:a, :b}, {:b, :c}, {:c, :a}], :cyclic_partial_order, [:a, :b, :c]},
          {:partial_order, [{:a, :b}, {:c, :d}, {:d, :c}], :cyclic_partial_order, [:c, :d]},
          {:partial_order, [{:a, :b}, {:a, :b}, {:b, :a}], :cyclic_partial_order, [:a, :b]},
          {:choice_graph, [{:s, :a}, {:a, :halt}], :bad_start, [:s]},
          {:choice_graph, [{:start, :halt}, {:x, :y}], :bad_start, [:x]},
          {:choice_graph, [{:start, :a}, {:a, :halt}, {:a, :start}], :bad_start, [:start]},
          {:choice_graph, [{:start, :a}, {:a, :halt}, {:a, :z}], :bad_end, [:z]},
          {:choice_graph, [{:start, :a}, {:a, :halt}, {:halt, :a}], :bad_end, [:halt]},
          {:choice_graph, [{:start, :a}, {:a, :b}, {:b, :a}, {:b, :halt}], :cyclic_choice_graph,
           [:a, :b]},
          {:loop, [], :bad_loop, [:do, :redo]},
          {:loop, [{:redo, :do}], :bad_loop, [:do, :redo]},
          {:loop, [{:do, :redo}, {:redo, :x}], :bad_loop, [:redo, :x]},
          {:loop, [{:do, :redo}, {:do, :do}], :bad_loop, [:do]}
        ] do
      assert Check.separability(kind, edges) == {:error, %{reason: reason, nodes: nodes}}
    end
  end

  test "saga missing_undo sorts names, skips non-effecting steps, and deduplicates" do
    steps = [
      %{name: :z, side_effecting?: true, inverse: nil},
      %{name: :m, side_effecting?: false, inverse: nil},
      %{name: :b, side_effecting?: true, inverse: nil},
      %{name: :ok, side_effecting?: true, inverse: :undo_ok}
    ]

    assert Check.saga(true, steps) == {:error, %{reason: :missing_undo, nodes: [:b, :z]}}

    dup = [
      %{name: :pay, side_effecting?: true, inverse: nil},
      %{name: :pay, side_effecting?: true, inverse: nil}
    ]

    assert Check.saga(true, dup) == {:error, %{reason: :missing_undo, nodes: [:pay]}}
  end

  test "mutant sweeps reject rings of length 2..7 and reflexive edges" do
    for n <- 2..7 do
      names = Enum.map(1..n, &:"n#{&1}")
      edges = Enum.zip(names, tl(names) ++ [hd(names)])

      assert Check.separability(:partial_order, edges) ==
               {:error, %{reason: :cyclic_partial_order, nodes: Enum.sort(names)}}
    end

    for x <- [:a, :b, :c, :d] do
      assert Check.separability(:partial_order, [{:a, :b}, {x, x}]) ==
               {:error, %{reason: :reflexive_edge, nodes: [x]}}
    end
  end

  test "malformed separability and saga inputs return :malformed without raising" do
    for {kind, edges} <- [
          {:partial_order, :nope},
          {:partial_order, :atom},
          {:partial_order, %{}},
          {:partial_order, [{:a, :b, :c}]},
          {:partial_order, [{:a, :b} | :tail]},
          {:choice_graph, [:x]},
          {:choice_graph, [{:start, :halt} | {:start, :halt}]},
          {:loop, [[:a, :b]]},
          {:loop, [{:do, :redo} | :tail]},
          {:bogus_kind, [{:a, :b}]},
          {:bogus_kind, :nope}
        ] do
      assert Check.separability(kind, edges) == @malformed
    end

    improper = [%{name: :a, side_effecting?: false, inverse: nil} | :tail]

    for {rev, steps} <- [
          {true, :nope},
          {false, :nope},
          {:maybe, []},
          {true, [:not_a_map]},
          {true, [%{name: :a, side_effecting?: :yes, inverse: nil}]},
          {true, improper},
          {false, improper}
        ] do
      assert Check.saga(rev, steps) == @malformed
    end
  end

  test "differential vs Verifier agrees on acyclic and cyclic choice graphs" do
    acyclic =
      POWL.choice_graph("d1", [POWL.activity("a"), POWL.activity("b")], [
        {:start, {:child, 0}},
        {:start, {:child, 1}},
        {{:child, 0}, :end},
        {{:child, 1}, :end}
      ])

    assert Verifier.verify(acyclic) == :ok
    assert Check.separability(:choice_graph, @diamond) == :ok

    cyclic =
      POWL.choice_graph("d2", [POWL.activity("a"), POWL.activity("b")], [
        {:start, {:child, 0}},
        {{:child, 0}, {:child, 1}},
        {{:child, 1}, {:child, 0}},
        {{:child, 1}, :end}
      ])

    assert {:error, %{reason: :cyclic_choice_graph}} = Verifier.verify(cyclic)

    assert {:error, %{reason: :cyclic_choice_graph}} =
             Check.separability(:choice_graph, [
               {:start, :a},
               {:a, :b},
               {:b, :a},
               {:b, :halt}
             ])
  end
end

defmodule AshPPlan.POWL.RoundTripCourt.Log do
  @moduledoc false
  def record(agent, event), do: Agent.update(agent, &[event | &1])
  def events(agent), do: agent |> Agent.get(& &1) |> Enum.reverse()
end

defmodule AshPPlan.POWL.RoundTripCourt.Steps do
  @moduledoc false
  alias AshPPlan.POWL.RoundTripCourt.Log

  defmodule Reversible do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :run_a)
      {:ok, :a_done}
    end

    @impl true
    def undo(_value, _args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :undo_a)
      :ok
    end
  end

  defmodule Irreversible do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :run_a)
      {:ok, :a_done}
    end

    @impl true
    def async?(_step), do: false

    @impl true
    def can?(_step, _capability), do: false
  end

  defmodule Forward do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :run_b)
      {:ok, :b_done}
    end

    @impl true
    def async?(_step), do: false

    @impl true
    def can?(_step, _capability), do: false
  end

  defmodule Inverse do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :inverse_b)
      :ok
    end

    @impl true
    def async?(_step), do: false

    @impl true
    def can?(_step, _capability), do: false
  end

  defmodule Failing do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :run_c)
      {:error, :boom}
    end

    @impl true
    def undo(_value, _args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :undo_c)
      :ok
    end
  end
end

defmodule AshPPlan.POWL.ExtensionRoundtripCourtTest do
  @moduledoc """
  Round-trip court for `AshPPlan.POWL.Extension`: compiles a real Reactor via Spark,
  reads back its persisted POWL model, runs it with a failing downstream step so real
  Saga rollback hits the Agent effect log, and pairs it with an irreversible falsifier.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.POWL.Dsl.Model
  alias AshPPlan.POWL.RoundTripCourt.{Log, Steps}

  defp fresh(step_a_impl) do
    n = System.unique_integer([:positive])
    mod = Module.concat(__MODULE__, "R#{n}")
    agent = :"powl_roundtrip_log_#{n}"
    start_supervised!(%{id: agent, start: {Agent, :start_link, [fn -> [] end, [name: agent]]}})

    on_exit(fn ->
      :code.purge(mod)
      :code.delete(mod)
    end)

    code = """
    defmodule #{inspect(mod)} do
      use Reactor, extensions: [AshPPlan.POWL.Extension]

      powl do
        kind :choice_graph
        reversible? true

        edge :start, :a
        edge :a, :b
        edge :b, :c
        edge :c, :end
      end

      input :seed

      step :a, {#{inspect(step_a_impl)}, agent: #{inspect(agent)}} do
        argument :seed, input(:seed)
      end

      step :b,
           {AshPPlan.Steps.ReversibleHandler,
            forward: {#{inspect(Steps.Forward)}, agent: #{inspect(agent)}},
            inverse: {#{inspect(Steps.Inverse)}, agent: #{inspect(agent)}}} do
        argument :prev, result(:a)
      end

      step :c, {#{inspect(Steps.Failing)}, agent: #{inspect(agent)}} do
        argument :prev, result(:b)
      end
    end
    """

    {mod, agent, code}
  end

  defp attempt(code) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      result =
        try do
          Code.compile_quoted(Code.string_to_quoted!(code))
          :compiled
        rescue
          e -> {:raised, Exception.message(e)}
        end

      send(self(), {:result, result})
    end)

    receive do
      {:result, result} -> result
    end
  end

  test "compiled model round-trips and Saga rollback runs the inverse on downstream failure" do
    {mod, agent, code} = fresh(Steps.Reversible)

    assert :compiled = attempt(code)
    assert Code.ensure_loaded?(mod)

    assert {:ok, %Model{kind: :choice_graph, reversible?: true, step_names: [:a, :b, :c]} = model} =
             AshPPlan.POWL.Info.model(mod)

    assert Enum.map(model.edges, &{&1.from, &1.to}) == [start: :a, a: :b, b: :c, c: :end]

    assert {:error, _} = Reactor.run(mod, %{seed: 1}, %{}, fully_reversible?: true)

    events = Log.events(agent)
    assert [:run_a, :run_b, :run_c] == Enum.filter(events, &(&1 in [:run_a, :run_b, :run_c]))
    assert length(events) == 5
    assert :inverse_b in events
    assert :undo_a in events
    refute :undo_c in events
  end

  test "falsifier: irreversible step is refused naming the step and the module is not defined" do
    {mod, _agent, code} = fresh(Steps.Irreversible)

    assert {:raised, message} = attempt(code)
    assert message =~ "`:a`"
    assert message =~ inspect(Steps.Irreversible)
    refute Code.ensure_loaded?(mod)
  end
end

defmodule AshPPlan.POWL.SegmentTauReactorTest do
  @moduledoc """
  Compile-time and runtime courts for `AshPPlan.POWL.Transformers.SegmentTauReactor`:
  splits `:tau`/`INPUT_REQUIRED` steps into segments (`seg_0`, `seg_1`, ...), injects
  pre-`:tau` `FORWARD` receipt persistence (`0xE897`), and wires compensators into
  unwind (`0xE891`) with zero duplicate commits under virtual-clock advance.
  """

  use ExUnit.Case, async: false

  alias AshPPlan.POWL.Info
  alias AshPPlan.POWL.Transformers.SegmentTauReactor
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Store.Ets}

  defmodule SegStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      if log = Keyword.get(opts, :log), do: Agent.update(log, &[{:run, opts[:tag]} | &1])
      {:ok, Keyword.get(opts, :result, :ok)}
    end

    @impl true
    def undo(_val, _args, _ctx, opts) do
      if log = Keyword.get(opts, :log),
        do: Agent.update(log, &[{:undo, opts[:tag], Clock.now()} | &1])

      :ok
    end
  end

  defmodule TauWaitStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      if log = Keyword.get(opts, :log), do: Agent.update(log, &[:run_tau | &1])
      {:ok, :tau_resumed}
    end
  end

  setup do
    t0 = ~U[2026-12-18 12:00:00Z]
    clock_pid = Clock.use_test_clock(t0)
    {:ok, log} = Agent.start_link(fn -> [] end)

    on_exit(fn ->
      Clock.reset()
      if Process.alive?(clock_pid), do: Agent.stop(clock_pid)
      if Process.alive?(log), do: Agent.stop(log)
    end)

    %{t0: t0, log: log}
  end

  defp compile_unique(prefix, body) do
    n = System.unique_integer([:positive])
    mod = Module.concat(__MODULE__, "#{prefix}_#{n}")

    on_exit(fn ->
      :code.purge(mod)
      :code.delete(mod)
    end)

    Code.compile_string("defmodule #{inspect(mod)} do\n#{body}\nend")
    {mod, n}
  end

  test "splits :tau and INPUT_REQUIRED into seg_0..seg_2, persists FORWARD receipts, and unwinds reverse-causally",
       %{log: log} do
    {mod, n} =
      compile_unique("SegmentedReactor", """
      use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]

      powl do
        kind :partial_order
        reversible? true
        allow_async? false
        silent_steps [:tau_wait]
      end

      step :charge_card, {#{inspect(SegStep)}, tag: :a, result: :a_ok} do
        async? false
      end

      step :tau_wait, {#{inspect(TauWaitStep)}, []} do
        async? false
        wait_for :charge_card
      end

      step :reserve_stock, {#{inspect(SegStep)}, tag: :b, result: :b_ok} do
        async? false
        wait_for :tau_wait
      end

      step :human_approval, {#{inspect(SegStep)}, tag: :gate, result: :human_approved, input_required?: true} do
        async? false
        wait_for :reserve_stock
      end

      step :finalize, {#{inspect(SegStep)}, tag: :c, result: :b_ok} do
        async? false
        wait_for :human_approval
      end
      """)

    assert {:ok, plan} = Info.tau_segments(mod)
    assert plan.segmented? == true
    assert plan.tau_steps == [:tau_wait]
    assert plan.input_required_steps == [:human_approval]
    assert plan.segment_names == [:seg_0, :seg_1, :seg_2]

    [seg0, seg1, seg2] = plan.segments

    assert %{
             steps: [:charge_card],
             boundary_step: :tau_wait,
             boundary_kind: :tau,
             forward_receipt_required?: true,
             forward_receipt_refusal: :"0xE897",
             forward_receipt_step: :__powl_forward_receipt_seg_0,
             known_compensator: :compensate_seg_0
           } = seg0

    assert %{
             steps: [:reserve_stock],
             boundary_step: :human_approval,
             boundary_kind: :input_required,
             forward_receipt_required?: true,
             forward_receipt_step: :__powl_forward_receipt_seg_1,
             known_compensator: :compensate_seg_1
           } = seg1

    assert %{steps: [:finalize], boundary_step: nil, forward_receipt_required?: false} = seg2

    compiled_names = mod |> Reactor.Info.to_struct!() |> Map.fetch!(:steps) |> Enum.map(& &1.name)
    assert :__powl_forward_receipt_seg_0 in compiled_names
    assert :__powl_forward_receipt_seg_1 in compiled_names

    {:ok, store} = Ets.start_link()

    {:ok, run} =
      Engine.start(store, %{
        id: "seg-run-#{n}",
        model: %AshPPlan.Workflow.Model{name: "segmented_tau_test"}
      })

    assert {:ok, :b_ok} =
             Reactor.run(mod, %{}, %{durable: %{store: store, store_module: Ets, run_id: run.id}})

    checkpoints = Ets.checkpoints(store, run.id)
    rcpt0 = checkpoints["forward-receipt:seg_0"].output.forward_receipt
    rcpt1 = checkpoints["forward-receipt:seg_1"].output.forward_receipt
    assert rcpt0.receipt_kind == "FORWARD"
    assert rcpt1.receipt_kind == "FORWARD"

    _ = Clock.advance(3_600_000)

    step_comps = %{
      charge_card: fn _args ->
        Agent.update(log, &[{:undo_a, Clock.now()} | &1])
        :ok
      end,
      reserve_stock: fn _args ->
        Agent.update(log, &[{:undo_b, Clock.now()} | &1])
        :ok
      end
    }

    assert {:ok, unwind_res} =
             SegmentTauReactor.unwind_segments(mod, :"0xE891",
               forward_receipts: %{seg_0: rcpt0, seg_1: rcpt1},
               step_compensators: step_comps
             )

    assert unwind_res.duplicate_commits == 0
    assert length(unwind_res.unwound_segments) == 2
    assert length(unwind_res.compensation_receipts) == 2
    assert Enum.map(Agent.get(log, &Enum.reverse(&1)), &elem(&1, 0)) == [:undo_b, :undo_a]
  end

  test "choice_graph with :tau splices FORWARD receipt edges and satisfies VerifySeparability" do
    {mod, _n} =
      compile_unique("ChoiceTauReactor", """
      use Reactor, extensions: [AshPPlan.POWL.Extension]

      powl do
        kind :choice_graph
        reversible? true
        allow_async? false
        silent_steps [:tau_pause]

        edge :start, :prepare
        edge :prepare, :tau_pause
        edge :tau_pause, :finish
        edge :finish, :end
      end

      step :prepare, {#{inspect(SegStep)}, tag: :prepare} do
        async? false
      end

      step :tau_pause, {#{inspect(TauWaitStep)}, []} do
        async? false
        wait_for :prepare
      end

      step :finish, {#{inspect(SegStep)}, tag: :finish} do
        async? false
        wait_for :tau_pause
      end
      """)

    assert {:ok, %{segmented?: true, segment_names: [:seg_0, :seg_1]}} =
             SegmentTauReactor.segment_plan(mod)
  end

  test "red witnesses: missing/tampered pre-:tau FORWARD receipt refuses 0xE897 and missing compensator refuses 0xE891" do
    steps = [
      %{name: :debit, side_effect?: true, known_compensator: :refund_debit},
      %{name: :wait_tau, kind: :tau},
      %{name: :settle, kind: :retriable}
    ]

    plan = SegmentTauReactor.segment_steps(steps, reversible?: true)
    assert plan.segmented? == true
    assert plan.segment_names == [:seg_0, :seg_1]

    bad_rcpt = %{
      receipt_kind: "COMPENSATED",
      envelope_digest_ni: "ni:///sha-512;" <> String.duplicate("A", 86)
    }

    assert {:error, :"0xE897"} =
             SegmentTauReactor.unwind_segments(plan, :"0xE891", forward_receipts: %{})

    assert {:error, :"0xE897"} =
             SegmentTauReactor.unwind_segments(plan, :"0xE891",
               forward_receipts: %{seg_0: bad_rcpt}
             )

    {:ok, fwd_rcpt} = SegmentTauReactor.persist_forward_receipt(hd(plan.segments))

    stripped_plan = %{
      plan
      | known_compensators: %{},
        segments: Enum.map(plan.segments, &Map.put(&1, :known_compensators, %{}))
    }

    assert {:error, :"0xE891"} =
             SegmentTauReactor.unwind_segments(stripped_plan, :"0xE891",
               forward_receipts: %{seg_0: fwd_rcpt}
             )
  end
end
