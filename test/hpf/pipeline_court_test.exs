defmodule AshPPlan.HPF.PipelineCourtTest do
  @moduledoc """
  Red-witness court for `AshPPlan.HPF.Pipeline` (RFC-HPF-26.12.11). Every refusal case is a
  one-property mutation of the well-formed `PQCDomains.rollout_spec/0`, which is itself the
  positive control. Assertions are on the returned typed refusal (integer code) or the final
  executed state, never on call counts.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.HPF.{LeaseLedger, Pipeline, PlanIR, PQCDomains, Refusal, StrongCyclic}

  defp spec, do: PQCDomains.rollout_spec()

  defp code({:error, %{code: c}}), do: c
  defp code(other), do: flunk("expected typed refusal, got: #{inspect(other)}")

  defp put_step(spec, step), do: %{spec | steps: spec.steps ++ [step]}

  defp replace_step(spec, id, fun) do
    %{spec | steps: Enum.map(spec.steps, fn s -> if s.id == id, do: fun.(s), else: s end)}
  end

  # Runs one real refusal per code; used by the coverage witness.
  defp witnessed_codes do
    [
      Pipeline.run(%{spec() | htn: %{domain: PQCDomains.methodless_htn(), root: :rollout}}),
      Pipeline.run(%{
        spec()
        | fond: %{
            domain: PQCDomains.retry_without_escape(),
            policy: PQCDomains.hybrid_rollout_policy(),
            provenance: :verified
          }
      }),
      Pipeline.run(%{spec() | choice_edges: [{"provision", "gate"}, {"gate", "provision"}]}),
      Pipeline.run(%{spec() | order_edges: [{"provision", "gate"}, {"gate", "provision"}]}),
      Pipeline.run(put_step(spec(), %{id: "x", effect: :write})),
      Pipeline.run(replace_step(spec(), "gate", &Map.put(&1, :effect, :write))),
      Pipeline.run(%{
        spec()
        | fond: %{domain: PQCDomains.hybrid_rollout(), policy: PQCDomains.hybrid_rollout_policy()}
      }),
      Pipeline.run(%{spec() | steps: []}),
      with({:ok, ir} <- Pipeline.run(spec()), do: Pipeline.execute(ir, release_leases: false))
    ]
    |> Enum.map(&code/1)
    |> MapSet.new()
  end

  describe "positive control" do
    test "rollout_spec admits and yields a SHA-512 addressed IR" do
      assert {:ok, ir} = Pipeline.run(spec())
      assert ir.schema == "hpf-plan/26.12.11"
      assert ir.profile == "urn:oid:1.3.6.1.4.1.0.20.1"
      assert ir.policy.provenance == :verified
      assert ir.policy.verified_digest == StrongCyclic.digest(PQCDomains.hybrid_rollout_policy())
      assert ir.policy.plan_digest == PlanIR.plan_digest(ir)
      assert ir.plan_id == "hpf-" <> binary_part(ir.policy.plan_digest, 0, 16)
      assert Enum.all?(ir.leases, & &1.released)
    end

    test "run/1 is deterministic" do
      assert Pipeline.run(spec()) == Pipeline.run(spec())
    end

    test "eu_nato_hybrid profile is admitted with its own URN" do
      assert {:ok, ir} = Pipeline.run(%{spec() | profile: :eu_nato_hybrid})
      assert ir.profile == "urn:oid:1.3.6.1.4.1.0.20.2"
    end

    test "unknown profile is refused as a typed error (E824 stays in sjira)" do
      assert {:error, {:unknown_profile, :bogus}} = Pipeline.run(%{spec() | profile: :bogus})
    end
  end

  describe "0xE812 anti-vacuity" do
    @tag rw: 812
    test "empty steps is refused, never a vacuous pass" do
      assert {:error, %{code: 0xE812, name: "0xE812_VACUOUS_PLAN"}} =
               Pipeline.run(%{spec() | steps: []})

      assert {:error, %{code: 0xE812}} = Pipeline.run(%{})
    end
  end

  describe "0xE830 HTN" do
    @tag rw: 830
    test "methodless root is refused" do
      assert 0xE830 ==
               code(
                 Pipeline.run(%{
                   spec()
                   | htn: %{domain: PQCDomains.methodless_htn(), root: :rollout}
                 })
               )
    end

    @tag rw: 830
    test "cyclic method table is refused" do
      assert 0xE830 ==
               code(
                 Pipeline.run(%{spec() | htn: %{domain: PQCDomains.cyclic_htn(), root: :rollout}})
               )
    end

    @tag rw: 830
    test "unreachable goal is refused; control with the reachable goal passes" do
      bad = %{PQCDomains.rollout_htn() | goal: [:never_reached]}
      assert 0xE830 == code(Pipeline.run(%{spec() | htn: %{domain: bad, root: :rollout}}))

      assert {:ok, _} =
               Pipeline.run(%{spec() | htn: %{domain: PQCDomains.rollout_htn(), root: :rollout}})
    end
  end

  describe "0xE52D FOND" do
    @tag rw: 831
    test "retry cycle without escape is refused; control with escape passes" do
      bad = %{
        domain: PQCDomains.retry_without_escape(),
        policy: PQCDomains.hybrid_rollout_policy(),
        provenance: :verified
      }

      assert 0xE52D == code(Pipeline.run(%{spec() | fond: bad}))

      good = %{
        domain: PQCDomains.hybrid_rollout(),
        policy: PQCDomains.hybrid_rollout_policy(),
        provenance: :verified
      }

      assert {:ok, _} = Pipeline.run(%{spec() | fond: good})
    end

    @tag rw: 831
    test "non-goal dead end is refused even for a :verified-labelled policy" do
      fond = %{
        domain: PQCDomains.dead_end_rollback(),
        policy: %{classical: :rotate_key},
        provenance: :verified
      }

      assert 0xE52D == code(Pipeline.run(%{spec() | fond: fond}))
    end

    test "with no policy the pipeline synthesizes, verifies and admits" do
      assert {:ok, ir} = Pipeline.run(%{spec() | fond: %{domain: PQCDomains.hybrid_rollout()}})
      assert ir.policy.verified_digest =~ ~r/\A[0-9a-f]{128}\z/
    end

    test "synthesis over an unwinnable domain is refused 0xE52D" do
      assert 0xE52D ==
               code(Pipeline.run(%{spec() | fond: %{domain: PQCDomains.retry_without_escape()}}))
    end
  end

  describe "0xE52E cyclic choice" do
    @tag rw: 832
    test "choice edge cycle is refused; acyclic control passes" do
      assert 0xE52E ==
               code(
                 Pipeline.run(%{
                   spec()
                   | choice_edges: [{"provision", "gate"}, {"gate", "provision"}]
                 })
               )

      assert {:ok, _} =
               Pipeline.run(%{spec() | choice_edges: [{"provision", "gate"}, {"gate", "rotate"}]})
    end
  end

  describe "0xE833 non-separable / unsound" do
    @tag rw: 833
    test "partial-order cycle is refused; acyclic control passes" do
      cyc = %{spec() | order_edges: spec().order_edges ++ [{"rotate", "provision"}]}
      assert 0xE833 == code(Pipeline.run(cyc))
      assert {:ok, _} = Pipeline.run(spec())
    end

    @tag rw: 833
    test "loop without a positive integer max_iterations is refused; bounded loop passes" do
      for bad <- [nil, 0, -1, "3"] do
        assert 0xE833 ==
                 code(
                   Pipeline.run(
                     replace_step(spec(), "rotate", &Map.put(&1, :max_iterations, bad))
                   )
                 )
      end

      assert {:ok, _} =
               Pipeline.run(replace_step(spec(), "rotate", &Map.put(&1, :max_iterations, 1)))
    end

    @tag rw: 833
    test "duplicate step ids and undeclared edge endpoints are refused" do
      assert 0xE833 == code(Pipeline.run(put_step(spec(), %{id: "gate", kind: :tau})))
      assert 0xE833 == code(Pipeline.run(%{spec() | order_edges: [{"provision", "ghost"}]}))
    end
  end

  describe "0xE834 saga compensator" do
    @tag rw: 834
    test "effectful step with no compensator is refused" do
      assert 0xE834 == code(Pipeline.run(put_step(spec(), %{id: "x", effect: :write})))
    end

    @tag rw: 834
    test "compensator neither declared nor in known_compensators is refused" do
      assert 0xE834 ==
               code(
                 Pipeline.run(put_step(spec(), %{id: "x", effect: :write, compensator: "ghost"}))
               )
    end

    @tag rw: 834
    test "self compensator is refused" do
      assert 0xE834 ==
               code(Pipeline.run(put_step(spec(), %{id: "x", effect: :write, compensator: "x"})))
    end

    @tag rw: 834
    test "known_compensators membership admits; emptying the list restores the refusal" do
      assert {:ok, _} = Pipeline.run(spec())
      assert 0xE834 == code(Pipeline.run(%{spec() | known_compensators: []}))
    end

    test "an effect-free step needs no compensator" do
      assert {:ok, _} = Pipeline.run(put_step(spec(), %{id: "peek", effect: :none}))
    end
  end

  describe "0xE835 tau state leak" do
    @tag rw: 835
    test "tau step with an effect is refused; pure tau control passes" do
      assert 0xE835 ==
               code(Pipeline.run(replace_step(spec(), "gate", &Map.put(&1, :effect, :write))))

      assert {:ok, _} = Pipeline.run(spec())
    end

    @tag rw: 835
    test "tau step holding a lease is refused" do
      assert 0xE835 ==
               code(Pipeline.run(replace_step(spec(), "gate", &Map.put(&1, :lease, "lease-1"))))
    end
  end

  describe "0xE836 heuristic plan unverified" do
    @tag rw: 836
    test "heuristic policy without a stamp is refused" do
      fond = %{domain: PQCDomains.hybrid_rollout(), policy: PQCDomains.hybrid_rollout_policy()}
      assert 0xE836 == code(Pipeline.run(%{spec() | fond: fond}))

      assert 0xE836 ==
               code(Pipeline.run(%{spec() | fond: Map.put(fond, :provenance, :heuristic)}))
    end

    @tag rw: 836
    test "verified stamp from stamp/2 admits; one flipped digest byte is refused" do
      domain = PQCDomains.hybrid_rollout()
      policy = PQCDomains.hybrid_rollout_policy()
      assert {:ok, stamp} = Pipeline.stamp(domain, policy)

      fond = %{domain: domain, policy: policy, provenance: :heuristic, stamp: stamp}
      assert {:ok, ir} = Pipeline.run(%{spec() | fond: fond})
      assert ir.policy.provenance == :verified

      flipped = flip_last_hex(stamp.digest)
      refute flipped == stamp.digest

      assert 0xE836 ==
               code(Pipeline.run(%{spec() | fond: %{fond | stamp: %{stamp | digest: flipped}}}))
    end

    @tag rw: 836
    test "stamp for a different policy is refused" do
      domain = PQCDomains.hybrid_rollout()
      policy = PQCDomains.hybrid_rollout_policy()
      other = %{classical: :provision_hybrid, hybrid_staged: :rotate_key, migrated: :noop}
      stamp = %{digest: StrongCyclic.digest(other)}

      assert 0xE836 ==
               code(
                 Pipeline.run(%{
                   spec()
                   | fond: %{domain: domain, policy: policy, provenance: :heuristic, stamp: stamp}
                 })
               )
    end

    defp flip_last_hex(hex) do
      {head, last} = String.split_at(hex, -1)
      head <> if(last == "0", do: "1", else: "0")
    end
  end

  describe "0xE813 lease release" do
    @tag rw: 813
    test "success path leaves zero active leases" do
      {:ok, ir} = Pipeline.run(spec())

      assert {:ok, %{outcome: :completed, active_leases: 0, ledger: ledger}} =
               Pipeline.execute(ir)

      assert LeaseLedger.active_leases(ledger) == 0
    end

    @tag rw: 813
    test "compensation path leaves zero active leases and compensates in reverse completion order" do
      {:ok, ir} = Pipeline.run(spec())

      assert {:ok, %{outcome: :compensated, active_leases: 0, trace: trace, ledger: ledger}} =
               Pipeline.execute(ir, fail_at: "rotate")

      assert LeaseLedger.active_leases(ledger) == 0

      assert trace == [
               {:run, "deprovision"},
               {:run, "provision"},
               {:run, "gate"},
               {:compensate, "provision", "deprovision"},
               {:compensate, "deprovision", "provision"}
             ]
    end

    @tag rw: 813
    test "unreleased lease is refused 0xE813 on both paths" do
      {:ok, ir} = Pipeline.run(spec())

      assert {:error, %{code: 0xE813, details: %{active_leases: 1}}} =
               Pipeline.execute(ir, release_leases: false)

      assert {:error, %{code: 0xE813}} =
               Pipeline.execute(ir, fail_at: "rotate", release_leases: false)
    end

    test "a plan with no leases executes with zero active leases" do
      {:ok, ir} = Pipeline.run(%{spec() | leases: []})
      assert {:ok, %{active_leases: 0}} = Pipeline.execute(ir)
    end
  end

  describe "toposort/2" do
    test "ties break by smallest id" do
      assert {:ok, ["a", "b", "c"]} = Pipeline.toposort(["c", "b", "a"], [])
      assert {:ok, ["a", "c", "b"]} = Pipeline.toposort(["a", "b", "c"], [{"c", "b"}])
    end

    test "cycle returns the remaining ids" do
      assert {:cycle, ["x", "y"]} = Pipeline.toposort(["x", "y", "z"], [{"x", "y"}, {"y", "x"}])
    end
  end

  describe "coverage witness" do
    test "every registry code except the sjira-owned 0xE814 is witnessed by a real refusal" do
      table_codes = MapSet.new(Refusal.table(), &elem(&1, 1))
      # 0xE814 (pin drift) is enforced by sjira's seal verifier; ash_pplan carries only the name.
      expected = MapSet.delete(table_codes, 0xE814)

      assert MapSet.subset?(expected, witnessed_codes()),
             "unwitnessed: #{inspect(MapSet.difference(expected, witnessed_codes()))}"
    end
  end
end
