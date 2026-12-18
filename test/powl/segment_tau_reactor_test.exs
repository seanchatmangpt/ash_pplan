defmodule AshPPlan.POWL.SegmentTauReactorTest do
  @moduledoc """
  Compile-time and runtime courts for `AshPPlan.POWL.Transformers.SegmentTauReactor`:
  - Splits `Ash.Reactor` / `Reactor` modules containing `:tau` or `INPUT_REQUIRED`
    steps into discrete segment plans (`seg_0`, `seg_1`, ...).
  - Injects mandatory pre-`:tau` `FORWARD` receipt persistence (`0xE897`).
  - Wires segment compensator payloads directly into `AshPPlan.Reactor.Durable.Unwind`
    (`known_compensators`, `0xE891`) with zero duplicate commits under virtual-clock chaos.
  """

  use ExUnit.Case, async: false

  alias AshPPlan.POWL.Info
  alias AshPPlan.POWL.Transformers.SegmentTauReactor
  alias AshPPlan.Reactor.Durable.{Clock, Engine, Store.Ets}

  defmodule SegStepA do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      if log = Keyword.get(opts, :log), do: Agent.update(log, &[:run_a | &1])
      {:ok, :a_ok}
    end

    @impl true
    def undo(_val, _args, _ctx, opts) do
      if log = Keyword.get(opts, :log), do: Agent.update(log, &[{:undo_a, Clock.now()} | &1])
      :ok
    end
  end

  defmodule SegStepB do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      if log = Keyword.get(opts, :log), do: Agent.update(log, &[:run_b | &1])
      {:ok, :b_ok}
    end

    @impl true
    def undo(_val, _args, _ctx, opts) do
      if log = Keyword.get(opts, :log), do: Agent.update(log, &[{:undo_b, Clock.now()} | &1])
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

  defmodule InputRequiredGateStep do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      if log = Keyword.get(opts, :log), do: Agent.update(log, &[:run_input_required | &1])
      {:ok, :human_approved}
    end

    @impl true
    def undo(_val, _args, _ctx, _opts), do: :ok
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

  test "compile-time transformer splits :tau and INPUT_REQUIRED steps into seg_0..seg_2 and injects FORWARD receipt steps",
       %{log: log} do
    n = System.unique_integer([:positive])
    mod = Module.concat(__MODULE__, "SegmentedReactor_#{n}")

    on_exit(fn ->
      :code.purge(mod)
      :code.delete(mod)
    end)

    Code.compile_string("""
    defmodule #{inspect(mod)} do
      use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]

      powl do
        kind :partial_order
        reversible? true
        allow_async? false
        silent_steps [:tau_wait]
      end

      step :charge_card, {#{inspect(SegStepA)}, []} do
        async? false
      end

      step :tau_wait, {#{inspect(TauWaitStep)}, []} do
        async? false
        wait_for :charge_card
      end

      step :reserve_stock, {#{inspect(SegStepB)}, []} do
        async? false
        wait_for :tau_wait
      end

      step :human_approval, {#{inspect(InputRequiredGateStep)}, input_required?: true} do
        async? false
        wait_for :reserve_stock
      end

      step :finalize, {#{inspect(SegStepB)}, []} do
        async? false
        wait_for :human_approval
      end
    end
    """)

    assert {:ok, plan} = Info.tau_segments(mod)
    assert plan.segmented? == true
    assert plan.tau_steps == [:tau_wait]
    assert plan.input_required_steps == [:human_approval]
    assert plan.segment_names == [:seg_0, :seg_1, :seg_2]

    [seg0, seg1, seg2] = plan.segments
    assert seg0.steps == [:charge_card]
    assert seg0.boundary_step == :tau_wait
    assert seg0.boundary_kind == :tau
    assert seg0.forward_receipt_required? == true
    assert seg0.forward_receipt_refusal == :"0xE897"
    assert seg0.forward_receipt_step == :__powl_forward_receipt_seg_0
    assert seg0.known_compensator == :compensate_seg_0

    assert seg1.steps == [:reserve_stock]
    assert seg1.boundary_step == :human_approval
    assert seg1.boundary_kind == :input_required
    assert seg1.forward_receipt_required? == true
    assert seg1.forward_receipt_step == :__powl_forward_receipt_seg_1
    assert seg1.known_compensator == :compensate_seg_1

    assert seg2.steps == [:finalize]
    assert seg2.boundary_step == nil
    assert seg2.forward_receipt_required? == false

    # Verify compiled %Reactor{} struct physically includes injected FORWARD receipt steps
    reactor = Reactor.Info.to_struct!(mod)
    compiled_names = Enum.map(reactor.steps, & &1.name)
    assert :__powl_forward_receipt_seg_0 in compiled_names
    assert :__powl_forward_receipt_seg_1 in compiled_names

    # Verify executing the compiled Reactor persists FORWARD receipts into Durable Store
    {:ok, store} = Ets.start_link()

    {:ok, run} =
      Engine.start(store, %{
        id: "seg-run-#{n}",
        model: %AshPPlan.Workflow.Model{name: "segmented_tau_test"}
      })

    assert {:ok, :b_ok} =
             Reactor.run(mod, %{}, %{
               durable: %{store: store, store_module: Ets, run_id: run.id}
             })

    checkpoints = Ets.checkpoints(store, run.id)
    assert Map.has_key?(checkpoints, "forward-receipt:seg_0")
    assert Map.has_key?(checkpoints, "forward-receipt:seg_1")

    rcpt0 = checkpoints["forward-receipt:seg_0"].output.forward_receipt
    rcpt1 = checkpoints["forward-receipt:seg_1"].output.forward_receipt
    assert rcpt0.receipt_kind == "FORWARD"
    assert rcpt1.receipt_kind == "FORWARD"

    # Virtual-clock chaos + reverse-causal Unwind via SegmentTauReactor.unwind_segments/3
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

    events = Agent.get(log, &Enum.reverse(&1))
    assert Enum.map(events, &elem(&1, 0)) == [:undo_b, :undo_a]
  end

  test "choice_graph with :tau step splices FORWARD receipt edges and satisfies VerifySeparability" do
    n = System.unique_integer([:positive])
    mod = Module.concat(__MODULE__, "ChoiceTauReactor_#{n}")

    on_exit(fn ->
      :code.purge(mod)
      :code.delete(mod)
    end)

    Code.compile_string("""
    defmodule #{inspect(mod)} do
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

      step :prepare, {#{inspect(SegStepA)}, []} do
        async? false
      end

      step :tau_pause, {#{inspect(TauWaitStep)}, []} do
        async? false
        wait_for :prepare
      end

      step :finish, {#{inspect(SegStepB)}, []} do
        async? false
        wait_for :tau_pause
      end
    end
    """)

    assert {:ok, plan} = SegmentTauReactor.segment_plan(mod)
    assert plan.segmented? == true
    assert plan.segment_names == [:seg_0, :seg_1]
  end

  test "red witnesses: missing pre-:tau FORWARD receipt refuses 0xE897 and missing known_compensator refuses 0xE891" do
    steps = [
      %{name: :debit, side_effect?: true, known_compensator: :refund_debit},
      %{name: :wait_tau, kind: :tau},
      %{name: :settle, kind: :retriable}
    ]

    plan = SegmentTauReactor.segment_steps(steps, reversible?: true)
    assert plan.segmented? == true
    assert plan.segment_names == [:seg_0, :seg_1]

    # Missing FORWARD receipt -> 0xE897
    assert {:error, :"0xE897"} =
             SegmentTauReactor.unwind_segments(plan, :"0xE891", forward_receipts: %{})

    # Tampered / non-FORWARD receipt -> 0xE897
    bad_rcpt = %{
      receipt_kind: "COMPENSATED",
      envelope_digest_ni: "ni:///sha-512;" <> String.duplicate("A", 86)
    }

    assert {:error, :"0xE897"} =
             SegmentTauReactor.unwind_segments(plan, :"0xE891",
               forward_receipts: %{seg_0: bad_rcpt}
             )

    # Valid FORWARD receipt, but missing known_compensator -> 0xE891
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
