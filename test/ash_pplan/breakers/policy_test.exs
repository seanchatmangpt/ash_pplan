defmodule AshPPlan.Breakers.PolicyTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Breakers.Policy

  @bonded_actor %{
    actor_uri: "did:web:fiduciary.example:bond-001",
    enrolled: true,
    bonded_fiduciary: true,
    role: :bonded_fiduciary,
    membrane: :v27_membrane
  }

  describe "breaker inventory" do
    test "enumerates all 8 operational circuit breakers partitioned 4/4" do
      auto = Policy.auto_heal_breakers()
      fiduciary = Policy.fiduciary_gate_breakers()
      all = Policy.all_breakers()

      assert length(auto) == 4
      assert length(fiduciary) == 4
      assert length(all) == 8
      assert MapSet.disjoint?(MapSet.new(auto), MapSet.new(fiduciary))
      assert MapSet.new(all) == MapSet.union(MapSet.new(auto), MapSet.new(fiduciary))
      assert Policy.crowd_worker_refusal_code() == :"0xE84A"
      assert Policy.membrane_route() == :v27_membrane
    end
  end

  describe "auto-healable Saga compensators (positive)" do
    test "routes all 4 auto-heal breakers without waking a human operator" do
      expected = %{
        clock_divergence_resync: :resync_logical_clock,
        single_provider_reroute: :reroute_to_alternate_provider,
        stale_lease_unwind: :unwind_stale_lease,
        spec_mismatch_reject: :reject_spec_mismatch
      }

      for {breaker, action} <- expected do
        assert Policy.classify(breaker) == :auto_heal
        assert Policy.route(breaker) == {:auto_heal, action}
        assert Policy.route(breaker, %{}) == {:auto_heal, action}
        refute Policy.founder_routine_queue_allowed?(breaker)
      end
    end
  end

  describe "terminal bonded-fiduciary A2A input-required gates (positive)" do
    test "routes all 4 fiduciary breakers via v27_membrane for an enrolled bonded fiduciary" do
      for breaker <- [
            :acord25_renewal_proof,
            :gross_margin_floor_waiver,
            :settlement_ceiling_breach,
            :legal_jurisdiction_override
          ] do
        assert Policy.classify(breaker) == :fiduciary_gate
        refute Policy.founder_routine_queue_allowed?(breaker)

        assert Policy.route(breaker, @bonded_actor) ==
                 {:fiduciary_gate, :"0xE84A", :input_required,
                  "did:web:fiduciary.example:bond-001"}
      end
    end
  end

  describe "late-payment Algedonic interrupt (positive)" do
    test "emits pure saga escalation event" do
      assert Policy.classify(:late_payment) == :algedonic_interrupt
      assert Policy.late_payment_event() == {:algedonic_event, :late_payment, :saga_escalate}
      assert Policy.route(:late_payment) == {:algedonic_event, :late_payment, :saga_escalate}
      assert Policy.route(:late_payment, @bonded_actor) ==
               {:algedonic_event, :late_payment, :saga_escalate}
    end
  end

  describe "Red Witness: crowd-worker and fail-closed refusals (0xE84A)" do
    test "refuses unenrolled actors on every fiduciary gate" do
      unenrolled = %{@bonded_actor | enrolled: false}

      for breaker <- Policy.fiduciary_gate_breakers() do
        assert Policy.route(breaker, unenrolled) == {:error, :"0xE84A"}
      end
    end

    test "refuses unbonded actors on every fiduciary gate" do
      unbonded = %{@bonded_actor | bonded_fiduciary: false}

      for breaker <- Policy.fiduciary_gate_breakers() do
        assert Policy.route(breaker, unbonded) == {:error, :"0xE84A"}
      end
    end

    test "refuses crowd workers even when enrolled and bonded flags are set" do
      for role <- [:crowd_worker, "crowd_worker"] do
        crowd_actor = Map.put(@bonded_actor, :role, role)

        for breaker <- Policy.fiduciary_gate_breakers() do
          assert Policy.route(breaker, crowd_actor) == {:error, :"0xE84A"}
        end
      end
    end

    test "refuses routing fiduciary gates to the founder routine queue" do
      for queue <- [:founder_routine, "founder_routine"] do
        founder_queue_ctx = Map.put(@bonded_actor, :queue, queue)

        for breaker <- Policy.fiduciary_gate_breakers() do
          assert Policy.route(breaker, founder_queue_ctx) == {:error, :"0xE84A"}
        end
      end
    end

    test "refuses non-v27_membrane routing targets on fiduciary gates" do
      bypass_ctx = Map.put(@bonded_actor, :membrane, :legacy_queue)

      for breaker <- Policy.fiduciary_gate_breakers() do
        assert Policy.route(breaker, bypass_ctx) == {:error, :"0xE84A"}
      end
    end

    test "refuses missing, nil, empty, or whitespace-only actor URIs" do
      bad_contexts = [
        %{},
        nil,
        %{@bonded_actor | actor_uri: ""},
        %{@bonded_actor | actor_uri: "   "},
        %{@bonded_actor | actor_uri: nil},
        Map.delete(@bonded_actor, :actor_uri),
        %{actor_uri: "did:web:fiduciary.example:bond-002"}
      ]

      for breaker <- Policy.fiduciary_gate_breakers(), ctx <- bad_contexts do
        assert Policy.route(breaker, ctx) == {:error, :"0xE84A"}
      end
    end

    test "refuses unknown breakers fail-closed" do
      assert Policy.classify(:nonexistent_breaker) == :unknown
      assert Policy.route(:nonexistent_breaker, @bonded_actor) == {:error, :unknown_breaker}
      assert Policy.route("clock_divergence_resync", @bonded_actor) == {:error, :unknown_breaker}
    end
  end
end
