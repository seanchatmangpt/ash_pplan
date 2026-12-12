defmodule StatutoryGateCourt.Counter do
  @moduledoc """
  Real assertion harness for the court: counts invocations of the REAL step
  body (AshPPlan.Reactor.Steps.Command handler), proving before/after the
  gate. No test double stands in for the step.
  """
  @key {__MODULE__, :hits}

  def reset, do: :persistent_term.put(@key, 0)

  def hit(_arguments) do
    :persistent_term.put(@key, :persistent_term.get(@key, 0) + 1)
    {:ok, :hit}
  end

  def count, do: :persistent_term.get(@key, 0)
end

defmodule StatutoryGateCourt.GateEvents do
  @moduledoc """
  Exact-event telemetry counter for the statutory gate. `:telemetry.attach/4`
  and `:telemetry.attach_many/4` match exact event names only (a handler
  attached on a prefix can never fire), so the court attaches one handler per
  event id the gate module can actually emit
  (lib/ash_pplan/reactor/durable/statutory_gate.ex): `[:ash_pplan,
  :statutory_gate, :admitted]` (line 324), `[:ash_pplan, :statutory_gate,
  :disabled]` (line 555), `[:ash_pplan, :statutory_gate, :refused]` (line
  572) - and counts each event separately.
  """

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
  @moduledoc "Reactor.run-level case: one gated step via the real DSL step/impl tuple."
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
  Court for step-entry statutory clock enforcement (operator ruling 4,
  ALEPH OMNIBUS 27.1: `ontology/shapes.ttl` clock validation invoked at
  step entry so `Reactor.run` enforces statutory clocks at runtime).

  Anti-vacuity: every case names the mutation that flips it. A gate that
  still passes under a mutated graph, an expired clock, or an unreachable
  engine would be theater; each refusal case asserts the body never ran
  (`Counter.count() == 0`).
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  import ExUnit.CaptureLog

  alias AshPPlan.Reactor.Durable.{Clock, StatutoryGate}
  alias AshPPlan.Reactor.Steps.Command
  alias StatutoryGateCourt.Counter
  alias StatutoryGateCourt.GateEvents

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

  # ------------------------------------------------------------------
  # Case 1 - conformant graph passes, body runs exactly once.
  # Mutation that flips it: any refusal case below (the gate must tell a
  # lawful graph from an unlawful one; case 2 proves the negative).
  # ------------------------------------------------------------------
  @tag :slow
  test "conformant graph admits and the step body runs exactly once" do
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

  # ------------------------------------------------------------------
  # Case 2 - mutated clock (P31D instead of P30D) refuses BEFORE the body.
  # Mutation: every "P30D"^^xsd:duration in ontology.ttl + shapes.ttl pins
  # rewritten to P31D in a scratch copy; the pinned hasValue shape must
  # refuse. Flip proof: body count stays 0.
  # ------------------------------------------------------------------
  test "mutated clock (P31D for P30D) is refused before the body runs" do
    scratch = mutated_scratch("P31D")
    set(posture: :enforce, ontology_dir: scratch)

    assert {:error, {:refused, {:statutory_gate_violation, detail}}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: Clock.now()},
               opts("Clock_Transition30Days")
             )

    assert detail.code =~ "REFUSED(STATUTORY_GRAPH_NONCONFORMANT)"
    assert Counter.count() == 0
  end

  # ------------------------------------------------------------------
  # Case 3 - expired deadline refuses with the typed shape naming the
  # clock and the elapsed value. Mutation: the test clock crosses the
  # pinned PT24H horizon (25 h elapsed); flip proof is count == 0 plus the
  # exact clock IRI, bound and elapsed in the detail.
  # ------------------------------------------------------------------
  test "expired deadline refuses naming the clock and elapsed value" do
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

  # ------------------------------------------------------------------
  # Case 3b - minDuration not yet due refuses. Mutation: started_at is now,
  # so the pinned P30D retrieval-window minimum is unmet.
  # ------------------------------------------------------------------
  test "minimum duration not yet reached refuses" do
    set(posture: :enforce, ontology_dir: @repo)

    assert {:error, {:refused, {:statutory_gate_violation, detail}}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: Clock.now()},
               opts("Clock_RetrievalWindow30Days")
             )

    assert detail.code =~ "REFUSED(STATUTORY_CLOCK_NOT_YET_DUE)"
    assert detail.bound == "P30D"
    assert Counter.count() == 0
  end

  # ------------------------------------------------------------------
  # Case 4 - unreachable engine under :enforce refuses typed.
  # Mutation: ontology_dir points at an absent directory, so neither the
  # graph nor its digests exist; no silent pass is possible.
  # ------------------------------------------------------------------
  test "unreachable engine under :enforce refuses typed" do
    set(posture: :enforce, ontology_dir: @missing_dir)

    assert {:error, {:refused, {:statutory_gate_violation, detail}}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: Clock.now()},
               opts("Clock_PostIncidentReview24h")
             )

    assert detail.code =~ "REFUSED(STATUTORY_ENGINE_UNREACHABLE)"
    assert Counter.count() == 0
  end

  # ------------------------------------------------------------------
  # Case 5 - :disabled passes and emits the loud event + warning once.
  # Mutation: set posture :enforce with the same absent engine dir; the
  # same call must refuse (the disabled state is a real state, not a mask).
  # ------------------------------------------------------------------
  test ":disabled passes with a loud telemetry event and one warning" do
    :persistent_term.put({StatutoryGate, :disabled_warned}, false)

    ref = make_ref()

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

    :telemetry.detach("statutory-gate-court-disabled")

    assert log =~ "NOT enforced"
    assert_received {:disabled_event, %{clocks: [@ns <> "Clock_PostIncidentReview24h"]}}
    assert Counter.count() == 1
  end

  # ------------------------------------------------------------------
  # Case 6 - a working-days clock refuses UNSUPPORTED under :enforce (no
  # business calendar exists; no approximation is lawful). Mutation: the
  # declared clock's pinned durationWorkingDays=14 has no runtime proof.
  # ------------------------------------------------------------------
  test "working-days clock refuses UNSUPPORTED" do
    set(posture: :enforce, ontology_dir: @repo)

    assert {:error, {:refused, {:statutory_gate_violation, detail}}} =
             Command.run(
               %{value: 1},
               %{ash_pplan_statutory_started_at: Clock.now()},
               opts("Clock_UnfeasibilityNotice14Workdays")
             )

    assert detail.code =~ "REFUSED(STATUTORY_WORKING_DAYS_UNSUPPORTED)"
    assert detail.working_days == 14
    assert Counter.count() == 0
  end

  # ------------------------------------------------------------------
  # Case 7 - no proven start time under :enforce refuses; the gate never
  # invents elapsed time. Mutation: the context carries no
  # :ash_pplan_statutory_started_at at all.
  # ------------------------------------------------------------------
  test "missing time authority refuses typed" do
    set(posture: :enforce, ontology_dir: @repo)

    assert {:error, {:refused, {:statutory_gate_violation, detail}}} =
             Command.run(%{value: 1}, %{}, opts("Clock_PostIncidentReview24h"))

    assert detail.code =~ "REFUSED(STATUTORY_NO_TIME_AUTHORITY)"
    assert Counter.count() == 0
  end

  # ------------------------------------------------------------------
  # Case 8 - Reactor.run enforces at runtime: end-to-end pass and
  # end-to-end refusal through the public Reactor.run surface.
  # ------------------------------------------------------------------
  test "Reactor.run admits a lawful run and refuses through the same gate" do
    set(posture: :enforce, ontology_dir: @repo)

    assert {:ok, %{result: :hit}} =
             Reactor.run(StatutoryGateCourt.EnforcedReactor, %{value: 1}, %{
               ash_pplan_statutory_started_at: Clock.now()
             })

    assert Counter.count() == 1

    set(posture: :enforce, ontology_dir: @missing_dir)
    Counter.reset()

    assert {:error, %Reactor.Error.Invalid{errors: errors}} =
             Reactor.run(StatutoryGateCourt.EnforcedReactor, %{value: 1}, %{
               ash_pplan_statutory_started_at: Clock.now()
             })

    # The public Reactor.run surface wraps a step's returned {:error, reason}
    # in Invalid/RunStepError; the gate's typed refusal rides inside it.
    assert [
             %Reactor.Error.Invalid.RunStepError{
               error: {:refused, {:statutory_gate_violation, detail}}
             }
           ] = errors

    assert detail.code =~ "REFUSED(STATUTORY_ENGINE_UNREACHABLE)"
    assert Counter.count() == 0
  end

  # ------------------------------------------------------------------
  # Case 9 (A2) - an enforced step that declares NO clocks is a true
  # no-op: the body runs with an ontology_dir that does not exist (the
  # engine is never consulted) and zero statutory_gate telemetry fires.
  # The handler is attached per EXACT event id via `:telemetry.attach_many/4`
  # (`:telemetry` matches exact event names only; a handler attached on the
  # prefix `[:ash_pplan, :statutory_gate]` can never fire, which made the
  # original guard vacuous - CR2b finding P2). One handler per event the
  # gate module can emit: statutory_gate.ex:324 :admitted, :555 :disabled,
  # :572 :refused, so a zero count here is load-bearing. Positive control
  # proving the handlers are live: case 12.
  # Mutation that flips it: a gate that emits telemetry for clock-less
  # steps under :enforce (CR2b mutant M4) trips the named assertion; and
  # declaring a clock on the same step with the same absent dir refuses
  # (case 4), proving the no-op is the declared clocks' absence, not a
  # masked failure.
  # ------------------------------------------------------------------
  test "enforced step with no declared clocks is a true no-op (A2)" do
    set(posture: :enforce, ontology_dir: @missing_dir)
    GateEvents.reset()

    try do
      assert :ok =
               :telemetry.attach_many(
                 "statutory-gate-court-noop",
                 GateEvents.events(),
                 &GateEvents.handler/4,
                 make_ref()
               )

      assert {:ok, %{result: :hit}} =
               Command.run(%{value: 1}, %{ash_pplan_statutory_started_at: Clock.now()},
                 handler: {Counter, :hit},
                 name: :court
               )

      assert Counter.count() == 1

      Enum.each(GateEvents.counts(), fn {event, n} ->
        assert n == 0,
               "clock-less step under :enforce must emit zero statutory_gate " <>
                 "telemetry, but #{inspect(event)} fired #{n} time(s); " <>
                 "all counts: #{inspect(GateEvents.counts())}"
      end)
    after
      :telemetry.detach("statutory-gate-court-noop")
    end
  end

  # ------------------------------------------------------------------
  # Case 12 (A2 positive control) - the exact-event handlers of case 9
  # are LIVE: a clocked step under :disabled fires :disabled exactly
  # once, and a clocked step admitted under :enforce against the real
  # repo graph fires :admitted exactly once. This proves a zero count in
  # case 9 means the gate was silent, not that the handlers were deaf.
  # ------------------------------------------------------------------
  @tag :slow
  test "positive control: the exact-event handlers witness :disabled and :admitted" do
    try do
      assert :ok =
               :telemetry.attach_many(
                 "statutory-gate-court-noop",
                 GateEvents.events(),
                 &GateEvents.handler/4,
                 make_ref()
               )

      # :disabled fires exactly once for a clocked step.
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

      # :admitted fires exactly once for a clocked step under :enforce.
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

  # ------------------------------------------------------------------
  # Case 10 (A1) - profile resolution never depends on the caller cwd:
  # the resolver answers identically with the node's cwd moved into a
  # scratch directory, and a profile_not_found refusal names only
  # config/priv-root-derived paths, never a cwd-derived one.
  # ------------------------------------------------------------------
  test "profile resolution is cwd-independent (A1)" do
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
  end

  # ------------------------------------------------------------------
  # Case 11 (A1) - posture :enforce with NO explicit ontology_dir and no
  # priv-root profile (the build tree does not carry the repo-root
  # ontology.ttl + ontology/shapes.ttl pair) refuses profile_not_found,
  # never a pass.
  # ------------------------------------------------------------------
  test "missing profile under :enforce refuses profile_not_found (A1)" do
    Application.put_env(:ash_pplan, StatutoryGate, posture: :enforce)
    on_exit(fn -> set(posture: :disabled, ontology_dir: @repo) end)

    assert {:error, {:refused, {:statutory_gate_violation, detail}}} =
             StatutoryGate.admit(%{}, %{ash_pplan_statutory_started_at: Clock.now()},
               statutory_clocks: [@ns <> "Clock_PostIncidentReview24h"]
             )

    assert detail.code =~ "REFUSED(STATUTORY_ENGINE_UNREACHABLE)"
    assert detail.reason == :profile_not_found
    assert detail.paths_tried != []
  end

  # ---- helpers ----

  defp opts(clock) do
    [
      statutory_clocks: [@ns <> clock],
      handler: {Counter, :hit},
      name: :court
    ]
  end

  defp set(opts) do
    Application.put_env(:ash_pplan, StatutoryGate, opts)
  end

  # Scratch copy of ontology.ttl + ontology/shapes.ttl with a duration mutation.
  defp mutated_scratch(new_duration) do
    root = Path.join(System.tmp_dir!(), "aleph-omnibus-27.1-r4a-court-mutation")
    File.rm_rf!(root)
    File.mkdir_p!(Path.join(root, "ontology"))

    ontology = File.read!(Path.join(@repo, "ontology.ttl"))
    shapes = File.read!(Path.join([@repo, "ontology", "shapes.ttl"]))

    assert String.contains?(ontology, "\"P30D\"^^xsd:duration"),
           "mutation precondition: the pinned P30D literal exists"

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
end
