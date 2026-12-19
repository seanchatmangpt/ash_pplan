defmodule StatutoryGateCourt.Counter do
  @moduledoc false
  @key {__MODULE__, :hits}

  def reset, do: :persistent_term.put(@key, 0)

  def hit(_arguments) do
    :persistent_term.put(@key, :persistent_term.get(@key, 0) + 1)
    {:ok, :hit}
  end

  def count, do: :persistent_term.get(@key, 0)
end

defmodule StatutoryGateCourt.GateEvents do
  @moduledoc false
  @events [
    [:ash_pplan, :statutory_gate, :admitted],
    [:ash_pplan, :statutory_gate, :refused],
    [:ash_pplan, :statutory_gate, :disabled]
  ]
  @key {__MODULE__, :counts}

  def events, do: @events
  def reset, do: :persistent_term.put(@key, Map.new(@events, &{&1, 0}))

  def handler(event, _measurements, _meta, _ref) do
    counts = :persistent_term.get(@key, %{})
    :persistent_term.put(@key, Map.put(counts, event, Map.get(counts, event, 0) + 1))
  end

  def count(event), do: Map.get(:persistent_term.get(@key, %{}), event, 0)
  def counts, do: :persistent_term.get(@key, %{})
end

defmodule StatutoryGateCourt.EnforcedReactor do
  use Reactor

  input :value

  step :gated,
       {AshPPlan.Reactor.Steps.Command,
        statutory_clocks: ["https://w3id.org/ash-pplan#Clock_PostIncidentReview24h"],
        handler: {StatutoryGateCourt.Counter, :hit},
        name: :court} do
    argument :value, input(:value)
  end

  return :gated
end

defmodule AshPPlan.StatutoryGateCourtTest do
  @moduledoc """
  Court for step-entry statutory clock enforcement (`StatutoryGate` + `Command` + `Reactor.run`).
  Every refusal case proves the step body never executed (`Counter.count() == 0`).
  """

  use ExUnit.Case, async: false
  @moduletag :slow

  import ExUnit.CaptureLog

  alias AshPPlan.Reactor.Durable.{Clock, StatutoryGate}
  alias AshPPlan.Reactor.Steps.Command
  alias StatutoryGateCourt.{Counter, GateEvents}

  @ns "https://w3id.org/ash-pplan#"
  @repo File.cwd!()
  @missing_dir "/tmp/aleph-omnibus-27.1-r4a-court-absent"
  @hour_ms 3_600_000

  setup do
    File.rm_rf!(@missing_dir)

    on_exit(fn ->
      Application.delete_env(:ash_pplan, StatutoryGate)
      :persistent_term.put({StatutoryGate, :disabled_warned}, false)
      Clock.reset()
    end)

    Counter.reset()
    set(posture: :disabled, ontology_dir: @repo)
    :ok
  end

  defp opts(clock),
    do: [statutory_clocks: [@ns <> clock], handler: {Counter, :hit}, name: :court]

  defp set(opts), do: Application.put_env(:ash_pplan, StatutoryGate, opts)

  defp mutated_scratch(new_duration) do
    root = Path.join(System.tmp_dir!(), "aleph-omnibus-27.1-r4a-court-mutation")
    File.rm_rf!(root)
    File.mkdir_p!(Path.join(root, "ontology"))

    ontology = File.read!(Path.join(@repo, "ontology.ttl"))
    shapes = File.read!(Path.join([@repo, "ontology", "shapes.ttl"]))
    assert String.contains?(ontology, "\"P30D\"^^xsd:duration")

    File.write!(
      Path.join(root, "ontology.ttl"),
      String.replace(ontology, "\"P30D\"^^xsd:duration", "\"#{new_duration}\"^^xsd:duration")
    )

    File.write!(
      Path.join([root, "ontology", "shapes.ttl"]),
      String.replace(shapes, "\"P30D\"^^xsd:duration", "\"#{new_duration}\"^^xsd:duration")
    )

    root
  end

  test "conformant graph admits and step body runs once" do
    set(posture: :enforce, ontology_dir: @repo)

    assert :ok ==
             StatutoryGate.admit(%{}, %{ash_pplan_statutory_started_at: Clock.now()},
               statutory_clocks: [@ns <> "Clock_PostIncidentReview24h"]
             )

    assert {:ok, %{result: :hit}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: Clock.now()},
               opts("Clock_PostIncidentReview24h")
             )

    assert Counter.count() == 1
  end

  test "mutated graph, not-yet-due clock, unreachable engine, working-days, and missing time authority refuse before body" do
    set(posture: :enforce, ontology_dir: mutated_scratch("P31D"))

    assert {:error, {:refused, {:statutory_gate_violation, d1}}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: Clock.now()},
               opts("Clock_Transition30Days")
             )

    assert d1.code =~ "REFUSED(STATUTORY_GRAPH_NONCONFORMANT)"

    set(posture: :enforce, ontology_dir: @repo)

    assert {:error, {:refused, {:statutory_gate_violation, d2}}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: Clock.now()},
               opts("Clock_RetrievalWindow30Days")
             )

    assert d2.code =~ "REFUSED(STATUTORY_CLOCK_NOT_YET_DUE)" and d2.bound == "P30D"

    assert {:error, {:refused, {:statutory_gate_violation, d3}}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: Clock.now()},
               opts("Clock_UnfeasibilityNotice14Workdays")
             )

    assert d3.code =~ "REFUSED(STATUTORY_WORKING_DAYS_UNSUPPORTED)" and d3.working_days == 14

    assert {:error, {:refused, {:statutory_gate_violation, d4}}} =
             Command.run(%{value: 1}, %{}, opts("Clock_PostIncidentReview24h"))

    assert d4.code =~ "REFUSED(STATUTORY_NO_TIME_AUTHORITY)"

    set(posture: :enforce, ontology_dir: @missing_dir)

    assert {:error, {:refused, {:statutory_gate_violation, d5}}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: Clock.now()},
               opts("Clock_PostIncidentReview24h")
             )

    assert d5.code =~ "REFUSED(STATUTORY_ENGINE_UNREACHABLE)"

    assert Counter.count() == 0
  end

  test "expired deadline refuses naming the clock, bound, and elapsed value" do
    set(posture: :enforce, ontology_dir: @repo)
    Clock.use_test_clock(DateTime.add(DateTime.utc_now(), -25 * @hour_ms))
    started_at = Clock.now()
    Clock.advance(25 * @hour_ms)

    assert {:error, {:refused, {:statutory_gate_violation, detail}}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: started_at},
               opts("Clock_PostIncidentReview24h")
             )

    assert detail.code =~ "REFUSED(STATUTORY_CLOCK_EXPIRED)"
    assert detail.clock == @ns <> "Clock_PostIncidentReview24h"
    assert detail.bound == "PT24H"
    assert detail.elapsed_ms >= 24 * @hour_ms
    assert Counter.count() == 0
  end

  test ":disabled passes with a loud telemetry event and warning" do
    :persistent_term.put({StatutoryGate, :disabled_warned}, false)
    ref = make_ref()

    try do
      :telemetry.attach(
        "statutory-gate-court-disabled",
        [:ash_pplan, :statutory_gate, :disabled],
        fn _event, _measurements, meta, ^ref -> send(self(), {:disabled_event, meta}) end,
        ref
      )

      log =
        capture_log(fn ->
          assert {:ok, %{result: :hit}} =
                   Command.run(%{value: 1}, %{}, opts("Clock_PostIncidentReview24h"))
        end)

      assert log =~ "NOT enforced"
      assert_received {:disabled_event, %{clocks: [@ns <> "Clock_PostIncidentReview24h"]}}
      assert Counter.count() == 1
    after
      :telemetry.detach("statutory-gate-court-disabled")
    end
  end

  test "Reactor.run admits a lawful run and refuses through the same gate" do
    set(posture: :enforce, ontology_dir: @repo)

    assert {:ok, %{result: :hit}} =
             Reactor.run(StatutoryGateCourt.EnforcedReactor, %{value: 1}, %{
               ash_pplan_statutory_started_at: Clock.now()
             })

    assert Counter.count() == 1

    set(posture: :enforce, ontology_dir: @missing_dir)
    Counter.reset()

    assert {:error,
            %Reactor.Error.Invalid{
              errors: [
                %Reactor.Error.Invalid.RunStepError{
                  error: {:refused, {:statutory_gate_violation, detail}}
                }
              ]
            }} =
             Reactor.run(StatutoryGateCourt.EnforcedReactor, %{value: 1}, %{
               ash_pplan_statutory_started_at: Clock.now()
             })

    assert detail.code =~ "REFUSED(STATUTORY_ENGINE_UNREACHABLE)"
    assert Counter.count() == 0
  end

  test "clock-less enforced step emits zero telemetry while positive controls witness :disabled and :admitted" do
    try do
      assert :ok =
               :telemetry.attach_many(
                 "statutory-gate-court-noop",
                 GateEvents.events(),
                 &GateEvents.handler/4,
                 make_ref()
               )

      # Clock-less step under :enforce with missing dir: true no-op.
      set(posture: :enforce, ontology_dir: @missing_dir)
      GateEvents.reset()

      assert {:ok, %{result: :hit}} =
               Command.run(%{value: 1}, %{ash_pplan_statutory_started_at: Clock.now()},
                 handler: {Counter, :hit},
                 name: :court
               )

      assert Counter.count() == 1
      for {event, n} <- GateEvents.counts(), do: assert(n == 0, "#{inspect(event)} fired #{n}")

      # Positive control: handlers are live for :disabled and :admitted.
      set(posture: :disabled, ontology_dir: @repo)
      :persistent_term.put({StatutoryGate, :disabled_warned}, false)
      GateEvents.reset()

      log =
        capture_log(fn ->
          assert {:ok, %{result: :hit}} =
                   Command.run(%{value: 1}, %{}, opts("Clock_PostIncidentReview24h"))
        end)

      assert log =~ "NOT enforced"
      assert GateEvents.count([:ash_pplan, :statutory_gate, :disabled]) == 1
      assert GateEvents.count([:ash_pplan, :statutory_gate, :admitted]) == 0
      assert GateEvents.count([:ash_pplan, :statutory_gate, :refused]) == 0

      set(posture: :enforce, ontology_dir: @repo)
      GateEvents.reset()

      assert :ok ==
               StatutoryGate.admit(%{}, %{ash_pplan_statutory_started_at: Clock.now()},
                 statutory_clocks: [@ns <> "Clock_PostIncidentReview24h"]
               )

      assert GateEvents.count([:ash_pplan, :statutory_gate, :admitted]) == 1
      assert GateEvents.count([:ash_pplan, :statutory_gate, :refused]) == 0
      assert GateEvents.count([:ash_pplan, :statutory_gate, :disabled]) == 0
    after
      :telemetry.detach("statutory-gate-court-noop")
    end
  end

  test "profile resolution is cwd-independent and missing profile under :enforce refuses profile_not_found" do
    Application.delete_env(:ash_pplan, StatutoryGate)
    on_exit(fn -> set(posture: :disabled, ontology_dir: @repo) end)

    scratch = Path.join(System.tmp_dir!(), "aleph-r4b-court-cwd")
    File.rm_rf!(scratch)
    File.mkdir_p!(scratch)
    original = File.cwd!()

    try do
      outside = StatutoryGate.resolve_ontology_dir()
      File.cd!(scratch)
      inside = StatutoryGate.resolve_ontology_dir()
      assert inside == outside
      assert {:error, {:profile_not_found, tried}} = inside
      assert match?([_ | _], tried)
      refute Enum.any?(tried, &String.contains?(&1, "aleph-r4b-court-cwd"))
    after
      File.cd!(original)
      File.rm_rf!(scratch)
    end

    Application.put_env(:ash_pplan, StatutoryGate, posture: :enforce)

    assert {:error, {:refused, {:statutory_gate_violation, detail}}} =
             StatutoryGate.admit(%{}, %{ash_pplan_statutory_started_at: Clock.now()},
               statutory_clocks: [@ns <> "Clock_PostIncidentReview24h"]
             )

    assert detail.code =~ "REFUSED(STATUTORY_ENGINE_UNREACHABLE)"
    assert detail.reason == :profile_not_found
    assert detail.paths_tried != []
  end
end
