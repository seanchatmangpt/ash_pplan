defmodule AshPPlan.BreakerTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Breaker

  @t0 1_700_000_000

  defp breaker(opts \\ []) do
    # Keyword.merge lets the per-test opts win: `defaults ++ opts` leaves
    # duplicate keys in the list, and Keyword.get/3 keeps the FIRST
    # occurrence — the default — so per-test overrides (cool_down, policy,
    # r_max) were silently ignored.
    defaults = [
      breaker_id: "urn:uuid:breaker-test",
      policy: %{minor_units: 100, outbound_count: 10},
      r_max: 3,
      cool_down: 60
    ]

    start_supervised!({Breaker, Keyword.merge(defaults, opts)})
  end

  # Real collaborators for the probe MFA (no mocks): these run as actual
  # functions inside the breaker process.
  def probe_pass, do: :ok

  def probe_anomaly, do: {:error, %{reason: :remediation_not_effective}}

  def probe_raises, do: raise("probe found live fault")

  describe "closed state: admit flow" do
    test "admits costs within ceilings, advancing the cumulative window and resetting the refusal counter" do
      breaker = breaker()

      {:ok, r1} = Breaker.admit(breaker, %{minor_units: 60, outbound_count: 4}, now: @t0)
      assert r1.state == :closed
      assert r1.projected == %{minor_units: 60, outbound_count: 4}
      assert r1.admitted_at == @t0

      {:ok, r2} =
        Breaker.admit(breaker, %{minor_units: 39, outbound_count: 6}, now: @t0 + 1)

      assert r2.projected == %{minor_units: 99, outbound_count: 10}
      assert r2.admitted_at == @t0 + 1

      status = Breaker.status(breaker)
      assert status.state == :closed
      assert status.window == %{minor_units: 99, outbound_count: 10}

      # an admitted actuation resets the consecutive-refusal counter
      {:ok, _} = Breaker.report_refusal(breaker, now: @t0 + 2)
      {:ok, _} = Breaker.admit(breaker, %{minor_units: 1}, now: @t0 + 3)
      assert %{consecutive_refusals: 0, state: :closed} = Breaker.status(breaker)
    end

    test "admit at exactly the ceiling is lawful; the breach is strict" do
      breaker = breaker(policy: %{minor_units: 50})

      {:ok, r} = Breaker.admit(breaker, %{minor_units: 50}, now: @t0)
      assert r.projected == %{minor_units: 50}
      assert %{state: :closed} = Breaker.status(breaker)
    end
  end

  describe "ceiling-breach trip (HWC-E008)" do
    test "red witness: adversarial projected spend trips atomically with projected-vs-ceiling integers, and post-trip admits refuse" do
      breaker = breaker()

      {:ok, _} = Breaker.admit(breaker, %{minor_units: 60}, now: @t0)

      # the SAME public function, adversarial input: 60 + 60 = 120 > 100
      {:error, err} = Breaker.admit(breaker, %{minor_units: 60}, now: @t0 + 1)

      assert err.reason == :blast_radius_ceiling_breach
      assert err.refusal_code == "HWC-E008"
      assert err.dimension == :minor_units
      assert err.projected == 120
      assert err.ceiling == 100

      trip = err.trip
      assert trip.prior_state == :closed
      assert trip.new_state == :open_tripped
      assert trip.reason == :ceiling_breach
      assert trip.refusal_code == "HWC-E008"
      assert trip.actuations_halted == true
      assert trip.reset_requires_purpose_trust_cosig == true
      assert trip.tripped_at == @t0 + 1

      # atomic latch: the register moved with the refusal
      status = Breaker.status(breaker)
      assert status.state == :open_tripped
      assert status.trip_receipt.reason == :ceiling_breach
      assert status.tripped_at == @t0 + 1

      # every subsequent admit refuses while OPEN_TRIPPED (even compliant-sized)
      {:error, open} = Breaker.admit(breaker, %{minor_units: 1}, now: @t0 + 2)
      assert open.reason == :breaker_open_tripped
      assert open.refusal_code == "HWC-E008"
      assert open.trip.reason == :ceiling_breach
    end
  end

  describe "consecutive-refusal spike trip (HWC-E008)" do
    test "red witness: the r_max-th refusal trips with reason :refusal_spike and open-domain admits refuse" do
      breaker = breaker(r_max: 3)

      {:ok, r1} = Breaker.report_refusal(breaker, now: @t0)
      assert r1.state == :closed
      assert r1.consecutive_refusals == 1

      {:ok, r2} = Breaker.report_refusal(breaker, now: @t0 + 1)
      assert r2.consecutive_refusals == 2
      assert r2.state == :closed

      {:ok, r3} = Breaker.report_refusal(breaker, now: @t0 + 2)
      assert r3.state == :open_tripped
      assert r3.trip.reason == :refusal_spike
      assert r3.trip.refusal_code == "HWC-E008"
      assert r3.trip.tripped_at == @t0 + 2

      assert %{state: :open_tripped, consecutive_refusals: 0} = Breaker.status(breaker)

      {:error, open} = Breaker.admit(breaker, %{minor_units: 1}, now: @t0 + 3)
      assert open.reason == :breaker_open_tripped
      assert open.refusal_code == "HWC-E008"
    end
  end

  describe "caller-reported clearance breach (HWC-E015)" do
    test "red witness: clearance breach trips with reason :clearance_breach and halts the domain" do
      breaker = breaker()

      {:ok, report} =
        Breaker.report_clearance_breach(breaker, %{leaked_triple: "compartment-internal"},
          now: @t0
        )

      assert report.state == :open_tripped
      assert report.trip.reason == :clearance_breach
      assert report.trip.refusal_code == "HWC-E015"
      assert report.trip.actuations_halted == true
      assert report.trip.tripped_at == @t0

      {:error, open} = Breaker.admit(breaker, %{minor_units: 1}, now: @t0 + 1)
      assert open.reason == :breaker_open_tripped
    end
  end

  describe "unauthorized reset (HWC-E009)" do
    test "red witness: forcing OPEN_TRIPPED -> CLOSED without probe/cool-down is refused and the latch holds" do
      breaker = breaker()
      {:error, _} = Breaker.admit(breaker, %{minor_units: 1_000_000}, now: @t0)
      assert %{state: :open_tripped} = Breaker.status(breaker)

      {:error, err} = Breaker.force_reset(breaker)

      assert err.reason == :unauthorized_breaker_reset
      assert err.refusal_code == "HWC-E009"
      assert err.breaker_state == :open_tripped
      assert err.required == [:cool_down_elapsed, :remediation_proof, :probe_pass]

      # breaker stays OPEN_TRIPPED; zero actuations resumed
      assert %{state: :open_tripped} = Breaker.status(breaker)
      {:error, open} = Breaker.admit(breaker, %{minor_units: 1}, now: @t0 + 1)
      assert open.reason == :breaker_open_tripped
    end
  end

  describe "probe gate (OPEN_TRIPPED -> HALF_OPEN_PROBE -> CLOSED)" do
    test "red witness: probe before the injected cool-down elapses is refused HWC-E009 and the breaker stays open" do
      breaker = breaker(cool_down: 60)
      {:error, _} = Breaker.admit(breaker, %{minor_units: 101}, now: @t0)

      # 1 epoch second BEFORE cool-down expiry: elapsed 59 < 60
      {:error, err} =
        Breaker.request_probe(
          breaker,
          {__MODULE__, :probe_pass, []},
          "remediation-digest-1",
          now: @t0 + 59
        )

      assert err.reason == :cool_down_not_elapsed
      assert err.refusal_code == "HWC-E009"
      assert err.cool_down == 60
      assert err.elapsed == 59

      assert %{state: :open_tripped, tripped_at: @t0} = Breaker.status(breaker)

      {:error, open} = Breaker.admit(breaker, %{minor_units: 1}, now: @t0 + 60)
      assert open.reason == :breaker_open_tripped
    end

    test "red witness: malformed remediation digest is refused HWC-E009 before any probe runs" do
      breaker = breaker(cool_down: 10)
      {:error, _} = Breaker.admit(breaker, %{minor_units: 101}, now: @t0)

      for bad_digest <- [nil, "", 42] do
        {:error, err} =
          Breaker.request_probe(breaker, {__MODULE__, :probe_pass, []}, bad_digest, now: @t0 + 10)

        assert err.reason == :invalid_remediation_proof
        assert err.refusal_code == "HWC-E009"
      end

      # the passing probe was never run: the latch still holds
      assert %{state: :open_tripped} = Breaker.status(breaker)

      {:error, open} = Breaker.admit(breaker, %{minor_units: 1}, now: @t0 + 11)
      assert open.reason == :breaker_open_tripped
    end

    test "red witness: a failing probe re-latches OPEN_TRIPPED with a fresh trip receipt and restarts the cool-down" do
      breaker = breaker(cool_down: 10)
      {:error, _} = Breaker.admit(breaker, %{minor_units: 101}, now: @t0)

      {:error, err} =
        Breaker.request_probe(breaker, {__MODULE__, :probe_anomaly, []}, "digest-1",
          now: @t0 + 10
        )

      assert err.reason == :probe_failed
      assert err.refusal_code == "HWC-E008"
      assert err.probe_result == {:error, %{reason: :remediation_not_effective}}

      status = Breaker.status(breaker)
      assert status.state == :open_tripped
      assert status.trip_receipt.reason == :probe_failed
      assert status.trip_receipt.prior_state == :half_open_probe
      assert status.tripped_at == @t0 + 10

      # cool-down restarts from the re-latch: elapsed 5 < 10 is refused again
      {:error, again} =
        Breaker.request_probe(breaker, {__MODULE__, :probe_pass, []}, "digest-2", now: @t0 + 15)

      assert again.reason == :cool_down_not_elapsed
    end

    test "red witness: a raising probe is an anomaly and re-latches OPEN_TRIPPED" do
      breaker = breaker(cool_down: 0)
      {:error, _} = Breaker.admit(breaker, %{minor_units: 101}, now: @t0)

      {:error, err} =
        Breaker.request_probe(breaker, {__MODULE__, :probe_raises, []}, "digest-3", now: @t0)

      assert err.reason == :probe_failed
      assert err.refusal_code == "HWC-E008"

      assert %{state: :open_tripped, trip_receipt: %{reason: :probe_failed}} =
               Breaker.status(breaker)
    end

    test "probe pass restores CLOSED and resets the window counters to zero" do
      breaker = breaker(cool_down: 10)

      {:ok, _} = Breaker.admit(breaker, %{minor_units: 40, outbound_count: 5}, now: @t0)
      {:error, _} = Breaker.admit(breaker, %{minor_units: 101}, now: @t0 + 1)

      {:ok, receipt} =
        Breaker.request_probe(breaker, {__MODULE__, :probe_pass, []}, "digest-ok", now: @t0 + 11)

      assert receipt.prior_state == :half_open_probe
      assert receipt.state == :closed
      assert receipt.remediation_digest == "digest-ok"
      assert receipt.recovered_at == @t0 + 11

      # window counters reset: only the post-recovery spend is present
      {:ok, r} = Breaker.admit(breaker, %{minor_units: 30, outbound_count: 2}, now: @t0 + 12)
      assert r.projected == %{minor_units: 30, outbound_count: 2}

      assert %{state: :closed, window: %{minor_units: 30, outbound_count: 2}} =
               Breaker.status(breaker)
    end

    test "force_reset from CLOSED refuses :breaker_not_tripped" do
      breaker = breaker()

      {:error, err} = Breaker.force_reset(breaker)
      assert err.reason == :breaker_not_tripped
      assert err.refusal_code == "HWC-E009"
      assert %{state: :closed} = Breaker.status(breaker)
    end
  end

  describe "zero-float law (HWC-E011)" do
    test "red witness: a float cost refuses typed precision refusal with zero state delta" do
      breaker = breaker()

      {:error, err} = Breaker.admit(breaker, %{minor_units: 12.5}, now: @t0)
      assert err.reason == :float_precision_refused
      assert err.refusal_code == "HWC-E011"
      assert err.dimension == :minor_units
      assert err.value == 12.5

      # even a whole-number float literal is IEEE 754 and MUST be refused
      {:error, err2} = Breaker.admit(breaker, %{outbound_count: 1.0}, now: @t0)
      assert err2.reason == :float_precision_refused
      assert err2.refusal_code == "HWC-E011"

      # zero state delta: the breaker never moved
      assert %{state: :closed, window: %{minor_units: 0, outbound_count: 0}} =
               Breaker.status(breaker)
    end

    test "red witness: a float ceiling refuses at start with HWC-E011" do
      # Init refuses before the process accepts a single admit, so
      # GenServer.start_link returns {:error, refusal_map} directly (the
      # process never starts, no cleanup needed). ExUnit's start_supervised
      # is not used here because a supervisor surfaces a failed child start
      # as {:error, {reason, child_spec}}, which would bury the typed
      # refusal one level deeper than the pinned law.
      assert {:error, %{reason: :float_precision_refused, refusal_code: "HWC-E011"}} =
               Breaker.start_link(policy: %{minor_units: 5.0}, cool_down: 0, r_max: 1)
    end
  end

  describe "input admission" do
    test "red witness: a cost dimension with no declared ceiling refuses (fail-closed)" do
      breaker = breaker()

      {:error, err} = Breaker.admit(breaker, %{counterparty_count: 3}, now: @t0)
      assert err.reason == :undeclared_dimension
      assert err.dimension == :counterparty_count

      assert %{state: :closed} = Breaker.status(breaker)
    end

    test "red witness: negative and non-integer costs refuse" do
      breaker = breaker()

      {:error, err} = Breaker.admit(breaker, %{minor_units: -5}, now: @t0)
      assert err.reason == :invalid_cost
      assert err.dimension == :minor_units

      {:error, err2} = Breaker.admit(breaker, "spend 5", now: @t0)
      assert err2.reason == :invalid_cost_map

      assert %{state: :closed} = Breaker.status(breaker)
    end

    test "red witness: a missing injected now refuses every state-transitioning call" do
      breaker = breaker()

      assert {:error, %{reason: :missing_injected_now}} =
               Breaker.admit(breaker, %{minor_units: 1})

      assert {:error, %{reason: :missing_injected_now}} = Breaker.report_refusal(breaker)

      assert {:error, %{reason: :missing_injected_now}} =
               Breaker.report_clearance_breach(breaker, :x)

      assert {:error, %{reason: :missing_injected_now}} =
               Breaker.request_probe(breaker, {__MODULE__, :probe_pass, []}, "d")

      assert %{state: :closed} = Breaker.status(breaker)
    end
  end
end
