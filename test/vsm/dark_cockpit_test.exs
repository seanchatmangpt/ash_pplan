defmodule AshPPlan.VSM.DarkCockpitTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.VSM.{AlgedonicInterrupt, ViableSystem}

  @hex "sha512:" <> String.duplicate("ab", 64)

  defp system! do
    Ash.create!(
      ViableSystem,
      %{uri: "urn:test:dark:" <> Integer.to_string(System.unique_integer([:positive]))},
      actor: s3()
    )
  end

  defp admit(overrides) do
    params =
      Map.merge(
        %{
          settlement_rail: "wawf_dfas_eft",
          settled_amount_usd: Decimal.new("1.0"),
          acceptance_receipt_hex: @hex,
          crcb_receipt_hex: @hex
        },
        overrides
      )

    AlgedonicInterrupt.admit(params, {:open, :test})
  end

  defp create(params, mac) do
    AlgedonicInterrupt
    |> Ash.Changeset.for_create(:admit, params, context: %{shared: %{t0_mac: mac}})
    |> Ash.create()
  end

  defp s5, do: %{role: :s5}
  defp s3, do: %{role: :s3}

  test "ViableSystem initial state is :dark_nominal" do
    assert system!().state == :dark_nominal
  end

  test "quarantined_dark is reachable and recoverable; illegal repeat refused" do
    sys = system!()
    {:ok, a} = Ash.update(sys, %{}, action: :attenuate, actor: s3())
    assert a.state == :attenuating
    {:ok, q} = Ash.update(a, %{}, action: :quarantine, actor: s3())
    assert q.state == :quarantined_dark
    {:ok, d} = Ash.update(q, %{}, action: :recover, actor: s3())
    assert d.state == :dark_nominal
    assert {:error, _} = Ash.update(d, %{}, action: :recover, actor: s3())
  end

  test "t0_lit reachable from dark_nominal" do
    {:ok, lit} = Ash.update(system!(), %{}, action: :light_t0, actor: s3())
    assert lit.state == :t0_lit
  end

  test "AlgedonicInterrupt admits valid rail, amount >= 1.0, 64-hex receipt" do
    assert {:ok, i} = admit(%{})
    assert i.state == :t0_settled
    assert {:error, %Ash.Error.Forbidden{}} = Ash.update(i, %{}, action: :acknowledge)
    {:ok, i} = Ash.update(i, %{}, action: :acknowledge, actor: s5())
    assert i.state == :acknowledged
    assert {:error, %Ash.Error.Forbidden{}} = Ash.read(AlgedonicInterrupt)
    assert {:ok, [_ | _]} = Ash.read(AlgedonicInterrupt, actor: s5())
  end

  test "AlgedonicInterrupt refuses amount 0, bad rail, bad hex" do
    assert {:error, _} = admit(%{settled_amount_usd: Decimal.new("0")})
    assert {:error, _} = admit(%{settlement_rail: "bogus_rail"})
    assert {:error, _} = admit(%{acceptance_receipt_hex: "xyz"})
    assert {:error, _} = admit(%{acceptance_receipt_hex: String.upcase(@hex)})
  end

  test "AlgedonicInterrupt refuses omitted or malformed crcb_receipt_hex" do
    params = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("1.0"),
      acceptance_receipt_hex: @hex
    }

    assert {:error, _} = AlgedonicInterrupt.admit(params, {:open, :test})

    assert {:error, _} = admit(%{crcb_receipt_hex: "xyz"})
    assert {:error, _} = admit(%{crcb_receipt_hex: nil})
  end

  test "direct :admit without the turnstile token is forbidden" do
    params = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: "sha512:" <> String.duplicate("ab", 64),
      crcb_receipt_hex: "sha512:" <> String.duplicate("cd", 64)
    }

    assert {:error, %Ash.Error.Forbidden{}} =
             AlgedonicInterrupt |> Ash.Changeset.for_create(:admit, params) |> Ash.create()
  end

  test "forged mac is forbidden" do
    params = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: "sha512:" <> String.duplicate("ab", 64),
      crcb_receipt_hex: "sha512:" <> String.duplicate("cd", 64)
    }

    assert {:error, %Ash.Error.Forbidden{}} = create(params, :crypto.strong_rand_bytes(32))
    assert {:error, %Ash.Error.Forbidden{}} = create(params, "short")
  end

  test "mac sealed over a different payload is forbidden" do
    sealed = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: "sha512:" <> String.duplicate("ab", 64),
      crcb_receipt_hex: "sha512:" <> String.duplicate("cd", 64)
    }

    assert {:ok, real_mac} =
             AlgedonicInterrupt.Mint.seal_for_admit(
               AlgedonicInterrupt.Mint.admit_token(sealed, {:open, :test})
             )

    assert {:ok, _} = AlgedonicInterrupt.admit(sealed, {:open, :test})

    # Replay the real MAC sealed for $5.0 against a tampered $6.0 payload.
    assert {:error, %Ash.Error.Forbidden{}} =
             create(
               %{sealed | settled_amount_usd: Decimal.new("6.0")},
               real_mac
             )
  end

  test "ViableSystem refuses negative recursion_level" do
    assert {:error, _} =
             Ash.create(
               ViableSystem,
               %{uri: "urn:test:neg-level", recursion_level: -1},
               actor: s3()
             )
  end

  test "Mint.Owner.canonical_admit refuses oversized hex and invalid rail" do
    assert {:error, :invalid_admit_attrs} =
             AlgedonicInterrupt.Mint.Owner.canonical_admit(%{
               settlement_rail: "wawf_dfas_eft",
               settled_amount_usd: Decimal.new("1.0"),
               acceptance_receipt_hex: String.duplicate("a", 128),
               crcb_receipt_hex: @hex
             })

    assert {:error, :invalid_admit_attrs} =
             AlgedonicInterrupt.Mint.Owner.canonical_admit(%{
               settlement_rail: "unknown_rail",
               settled_amount_usd: Decimal.new("1.0"),
               acceptance_receipt_hex: @hex,
               crcb_receipt_hex: @hex
             })
  end

  test "Supervisor.ensure_started recovers after Mint.Owner restart" do
    assert :ok = AshPPlan.VSM.Supervisor.ensure_started()
    pid1 = Process.whereis(AlgedonicInterrupt.Mint.Owner)
    assert is_pid(pid1)
    ref = Process.monitor(pid1)
    Process.exit(pid1, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid1, :killed}, 1_000
    assert :ok = AshPPlan.VSM.Supervisor.ensure_started()
    pid2 = Process.whereis(AlgedonicInterrupt.Mint.Owner)
    assert is_pid(pid2)
    assert pid2 != pid1
  end

  test "admit refuses non-open gate verdicts before sealing" do
    params = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: @hex,
      crcb_receipt_hex: @hex
    }

    assert {:error, :gate_not_open} = AlgedonicInterrupt.admit(params, {:dark, :x})
    assert {:error, :gate_not_open} = AlgedonicInterrupt.admit(params, :nope)
  end
end

defmodule AshPPlan.VSM.HomeostaticCycleTest do
  use ExUnit.Case, async: false

  alias AshPPlan.VSM.{AlgedonicInterrupt, SporadicAudit, ViableSystem}
  alias AshPPlan.VSM.Reactors.HomeostaticCycle

  @s3 %{role: :s3}
  @s3_star %{role: :s3_star, ceiling: :construct}
  @actor_ctx %{s3_actor: @s3, s3_star_actor: @s3_star}

  def s1_ok, do: {:ok, :done}
  def s1_boom, do: {:error, :s1_failed}

  def record_sentinel(name, what), do: Agent.update(name, &[what | &1]) && {:ok, :ran}

  setup do
    prev = Application.get_env(:ash_pplan, :s1_allowed_mfas)

    Application.put_env(:ash_pplan, :s1_allowed_mfas, [
      {__MODULE__, :s1_ok, []},
      {__MODULE__, :s1_boom, []}
    ])

    on_exit(fn ->
      if prev,
        do: Application.put_env(:ash_pplan, :s1_allowed_mfas, prev),
        else: Application.delete_env(:ash_pplan, :s1_allowed_mfas)
    end)

    :ok
  end

  test "non-allowlisted MFA is never invoked and quarantines dark" do
    name = :"s1_sentinel_#{System.unique_integer([:positive])}"
    {:ok, _} = Agent.start_link(fn -> [] end, name: name)
    sys = system!()

    assert {:error, _} =
             Reactor.run(
               HomeostaticCycle,
               %{
                 system_id: sys.id,
                 s1_mfa: {__MODULE__, :record_sentinel, [name, :invoked]}
               },
               @actor_ctx
             )

    assert Agent.get(name, & &1) == []
    assert Ash.get!(ViableSystem, sys.id, actor: @s3).state == :quarantined_dark
  end

  test "default allowlist is empty: even s1_ok is refused" do
    Application.delete_env(:ash_pplan, :s1_allowed_mfas)
    sys = system!()

    assert {:error, _} =
             Reactor.run(
               HomeostaticCycle,
               %{system_id: sys.id, s1_mfa: {__MODULE__, :s1_ok, []}},
               @actor_ctx
             )

    assert Ash.get!(ViableSystem, sys.id, actor: @s3).state == :quarantined_dark
  end

  test "SporadicAudit create is forbidden without s3_star authority" do
    params = %{target_system_id: Ash.UUID.generate()}
    assert {:error, %Ash.Error.Forbidden{}} = Ash.create(SporadicAudit, params)

    assert {:error, %Ash.Error.Forbidden{}} =
             Ash.create(SporadicAudit, params, actor: %{role: :s5})

    assert {:ok, %SporadicAudit{}} = Ash.create(SporadicAudit, params, actor: %{role: :s3_star})
  end

  test "SporadicAudit refuses an actor whose ceiling is not :construct" do
    assert {:error, _} =
             Ash.create(SporadicAudit, %{target_system_id: Ash.UUID.generate()},
               actor: %{role: :s3_star, ceiling: :do}
             )
  end

  test "ViableSystem, ResourceBargain, VarietyChannel refuse actorless and wrong-role mutation" do
    assert {:error, %Ash.Error.Forbidden{}} = Ash.create(ViableSystem, %{uri: "urn:x"})

    assert {:error, %Ash.Error.Forbidden{}} =
             Ash.create(ViableSystem, %{uri: "urn:x"}, actor: %{role: :s5})

    assert {:error, %Ash.Error.Forbidden{}} =
             Ash.create(AshPPlan.VSM.ResourceBargain, %{
               viable_system_id: Ash.UUID.generate(),
               expires_at_monotonic: System.monotonic_time(:millisecond) + 60_000
             })

    assert {:error, %Ash.Error.Forbidden{}} =
             Ash.create(AshPPlan.VSM.VarietyChannel, %{direction: :attenuate})
  end

  test "failing S1 leaves no orphan channel or bargain" do
    sys = system!()
    count = fn r -> r |> Ash.read!(actor: @s3) |> length() end
    c0 = count.(AshPPlan.VSM.VarietyChannel)
    b0 = count.(AshPPlan.VSM.ResourceBargain)

    assert {:error, _} =
             Reactor.run(
               HomeostaticCycle,
               %{
                 system_id: sys.id,
                 s1_mfa: {__MODULE__, :s1_boom, []}
               },
               @actor_ctx
             )

    assert count.(AshPPlan.VSM.VarietyChannel) == c0
    assert count.(AshPPlan.VSM.ResourceBargain) == b0
  end

  test "sha512 digest refuses trailing newline and legacy unprefixed 64-hex" do
    nl = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: hex() <> "\n",
      crcb_receipt_hex: hex()
    }

    assert {:error, _} = AlgedonicInterrupt.admit(nl, {:open, :test})

    legacy64 = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: String.duplicate("a", 64),
      crcb_receipt_hex: hex()
    }

    assert {:error, :invalid_admit_attrs} = AlgedonicInterrupt.admit(legacy64, {:open, :test})
  end

  defp system! do
    Ash.create!(
      ViableSystem,
      %{uri: "urn:test:sys:" <> Integer.to_string(System.unique_integer([:positive]))},
      actor: @s3
    )
  end

  defp hex, do: "sha512:" <> String.duplicate("a", 128)

  test "ViableSystem ceiling is :do; SporadicAudit and AlgedonicInterrupt are :construct" do
    assert ViableSystem.authority_ceiling() == :do
    assert SporadicAudit.authority_ceiling() == :construct
    assert AlgedonicInterrupt.authority_ceiling() == :construct
  end

  test "illegal direct :quarantine and :recover from :dark_nominal are refused" do
    sys = system!()
    assert {:error, _} = Ash.update(sys, %{}, action: :quarantine, actor: @s3)
    assert {:error, _} = Ash.update(sys, %{}, action: :recover, actor: @s3)
  end

  test "successful cycle writes a SporadicAudit and leaves no interrupt" do
    sys = system!()
    before_ids = interrupt_ids()

    assert {:ok, %SporadicAudit{target_system_id: id}} =
             Reactor.run(
               HomeostaticCycle,
               %{system_id: sys.id, s1_mfa: {__MODULE__, :s1_ok, []}},
               @actor_ctx
             )

    assert id == sys.id
    assert interrupt_ids() == before_ids
  end

  test "failing S1 step quarantines dark and creates no AlgedonicInterrupt" do
    sys = system!()
    before_ids = interrupt_ids()

    assert {:error, _} =
             Reactor.run(
               HomeostaticCycle,
               %{
                 system_id: sys.id,
                 s1_mfa: {__MODULE__, :s1_boom, []}
               },
               @actor_ctx
             )

    assert Ash.get!(ViableSystem, sys.id, actor: @s3).state == :quarantined_dark
    assert interrupt_ids() == before_ids
  end

  test "actorless cycle refuses with :missing_actor and mutates nothing" do
    sys = system!()
    count = fn r, actor -> r |> Ash.read!(actor: actor) |> length() end
    c0 = count.(AshPPlan.VSM.VarietyChannel, @s3)
    b0 = count.(AshPPlan.VSM.ResourceBargain, @s3)
    a0 = count.(SporadicAudit, @s3_star)

    assert {:error, %Reactor.Error.Invalid{errors: errors}} =
             Reactor.run(HomeostaticCycle, %{
               system_id: sys.id,
               s1_mfa: {__MODULE__, :s1_ok, []}
             })

    assert Enum.any?(
             errors,
             &match?(%Reactor.Error.Invalid.RunStepError{error: :missing_actor}, &1)
           )

    assert count.(AshPPlan.VSM.VarietyChannel, @s3) == c0
    assert count.(AshPPlan.VSM.ResourceBargain, @s3) == b0
    assert count.(SporadicAudit, @s3_star) == a0
    assert Ash.get!(ViableSystem, sys.id, actor: @s3).state == :dark_nominal
  end

  test "missing s3_actor or s3_star_actor fails closed before invoking s1_mfa" do
    name = :"s1_missing_actor_#{System.unique_integer([:positive])}"
    {:ok, _} = Agent.start_link(fn -> [] end, name: name)
    mfa = {__MODULE__, :record_sentinel, [name, :invoked]}
    Application.put_env(:ash_pplan, :s1_allowed_mfas, [mfa])
    sys = system!()

    for ctx <- [
          %{s3_actor: @s3},
          %{s3_star_actor: @s3_star},
          %{s3_actor: nil, s3_star_actor: @s3_star}
        ] do
      assert {:error, %Reactor.Error.Invalid{errors: errors}} =
               Reactor.run(HomeostaticCycle, %{system_id: sys.id, s1_mfa: mfa}, ctx)

      assert Enum.any?(
               errors,
               &match?(%Reactor.Error.Invalid.RunStepError{error: :missing_actor}, &1)
             )
    end

    assert Agent.get(name, & &1) == []
    assert Ash.get!(ViableSystem, sys.id, actor: @s3).state == :dark_nominal
  end

  test "steps directly refuse missing actors with {:error, :missing_actor}" do
    id = Ash.UUID.generate()

    assert {:error, :missing_actor} = HomeostaticCycle.VerifyActors.run(%{}, %{}, [])
    assert {:error, :missing_actor} = HomeostaticCycle.Attenuate.run(%{system_id: id}, %{}, [])
    assert {:error, :missing_actor} = HomeostaticCycle.Bargain.run(%{system_id: id}, %{}, [])

    assert {:error, :missing_actor} =
             HomeostaticCycle.ExecuteS1.compensate(:boom, %{system_id: id}, %{}, [])

    assert {:error, :missing_actor} =
             HomeostaticCycle.Audit.run(%{system_id: id, s1: :ok}, %{}, [])
  end

  test "swapping S3 and S3* actors is refused" do
    sys = system!()
    swapped = %{s3_actor: @s3_star, s3_star_actor: @s3}

    assert {:error, _} =
             Reactor.run(
               HomeostaticCycle,
               %{system_id: sys.id, s1_mfa: {__MODULE__, :s1_ok, []}},
               swapped
             )

    assert Ash.get!(ViableSystem, sys.id, actor: @s3).state == :dark_nominal
  end

  test "SporadicAudit.CeilingValidation refuses non-map and wrong-ceiling actors while deferring nil to policy" do
    cs =
      Ash.Changeset.for_create(SporadicAudit, :create, %{target_system_id: Ash.UUID.generate()})

    assert :ok = SporadicAudit.CeilingValidation.validate(cs, [], %{actor: nil})
    assert {:error, _} = SporadicAudit.CeilingValidation.validate(cs, [], %{actor: :not_a_map})

    assert {:error, _} =
             SporadicAudit.CeilingValidation.validate(cs, [], %{
               actor: %{role: :s3_star, ceiling: :do}
             })

    assert :ok =
             SporadicAudit.CeilingValidation.validate(cs, [], %{
               actor: %{role: :s3_star, ceiling: :construct}
             })
  end

  test "VerifyActors fails closed on wrong role and invalid s3_star ceiling before S1 runs" do
    name = :"s1_bad_actor_#{System.unique_integer([:positive])}"
    {:ok, _} = Agent.start_link(fn -> [] end, name: name)
    mfa = {__MODULE__, :record_sentinel, [name, :invoked]}
    Application.put_env(:ash_pplan, :s1_allowed_mfas, [mfa])
    sys = system!()

    assert {:error, {:invalid_actor_role, :s3_actor, :s3_star}} =
             HomeostaticCycle.VerifyActors.run(
               %{},
               %{s3_actor: @s3_star, s3_star_actor: @s3_star},
               []
             )

    assert {:error, {:invalid_actor_ceiling, :s3_star_actor, :do}} =
             HomeostaticCycle.VerifyActors.run(
               %{},
               %{s3_actor: @s3, s3_star_actor: %{role: :s3_star, ceiling: :do}},
               []
             )

    assert {:error, %Reactor.Error.Invalid{errors: errors}} =
             Reactor.run(
               HomeostaticCycle,
               %{system_id: sys.id, s1_mfa: mfa},
               %{s3_actor: @s3, s3_star_actor: %{role: :s3_star, ceiling: :do}}
             )

    assert Enum.any?(
             errors,
             &match?(
               %Reactor.Error.Invalid.RunStepError{
                 error: {:invalid_actor_ceiling, :s3_star_actor, :do}
               },
               &1
             )
           )

    assert Agent.get(name, & &1) == []
    assert Ash.get!(ViableSystem, sys.id, actor: @s3).state == :dark_nominal
  end

  test "Attenuate refuses non-existent and non-dark_nominal systems without invoking S1" do
    name = :"s1_bad_sys_#{System.unique_integer([:positive])}"
    {:ok, _} = Agent.start_link(fn -> [] end, name: name)
    mfa = {__MODULE__, :record_sentinel, [name, :invoked]}
    Application.put_env(:ash_pplan, :s1_allowed_mfas, [mfa])

    assert {:error, _} =
             HomeostaticCycle.Attenuate.run(%{system_id: Ash.UUID.generate()}, @actor_ctx, [])

    assert {:error, :invalid_system_id} =
             HomeostaticCycle.Attenuate.run(%{system_id: nil}, @actor_ctx, [])

    sys = system!()
    {:ok, att} = Ash.update(sys, %{}, action: :attenuate, actor: @s3)
    {:ok, q} = Ash.update(att, %{}, action: :quarantine, actor: @s3)

    assert {:error, {:system_not_dark_nominal, :quarantined_dark}} =
             HomeostaticCycle.Attenuate.run(%{system_id: q.id}, @actor_ctx, [])

    assert {:error, _} =
             Reactor.run(HomeostaticCycle, %{system_id: q.id, s1_mfa: mfa}, @actor_ctx)

    assert Agent.get(name, & &1) == []
  end

  test "Bargain refuses missing or invalid channel" do
    sys = system!()

    assert {:error, :invalid_channel} =
             HomeostaticCycle.Bargain.run(%{system_id: sys.id}, @actor_ctx, [])

    assert {:error, :invalid_channel} =
             HomeostaticCycle.Bargain.run(
               %{system_id: sys.id, channel: %AshPPlan.VSM.VarietyChannel{direction: :amplify}},
               @actor_ctx,
               []
             )
  end

  test "ExecuteS1 refuses invalid bargain, system mismatch, nil expiry, and expired bargain" do
    sys = system!()
    sys_id = sys.id
    other_id = Ash.UUID.generate()
    mfa = {__MODULE__, :s1_ok, []}

    assert {:error, :invalid_bargain} =
             HomeostaticCycle.ExecuteS1.run(
               %{system_id: sys_id, s1_mfa: mfa, bargain: nil},
               @actor_ctx,
               []
             )

    valid_bargain = %AshPPlan.VSM.ResourceBargain{
      viable_system_id: sys_id,
      status: :granted,
      expires_at_monotonic: System.monotonic_time(:millisecond) + 60_000
    }

    assert {:error, :missing_system_id} =
             HomeostaticCycle.ExecuteS1.run(
               %{s1_mfa: mfa, bargain: valid_bargain},
               @actor_ctx,
               []
             )

    assert {:error, :invalid_system_id} =
             HomeostaticCycle.ExecuteS1.run(
               %{system_id: nil, s1_mfa: mfa, bargain: valid_bargain},
               @actor_ctx,
               []
             )

    mismatch = %AshPPlan.VSM.ResourceBargain{
      viable_system_id: other_id,
      status: :granted,
      expires_at_monotonic: System.monotonic_time(:millisecond) + 60_000
    }

    assert {:error, {:bargain_system_mismatch, ^other_id, ^sys_id}} =
             HomeostaticCycle.ExecuteS1.run(
               %{system_id: sys_id, s1_mfa: mfa, bargain: mismatch},
               @actor_ctx,
               []
             )

    nil_expiry = %AshPPlan.VSM.ResourceBargain{
      viable_system_id: sys_id,
      status: :granted,
      expires_at_monotonic: nil
    }

    assert {:error, :invalid_bargain_expiry} =
             HomeostaticCycle.ExecuteS1.run(
               %{system_id: sys_id, s1_mfa: mfa, bargain: nil_expiry},
               @actor_ctx,
               []
             )

    expired = %AshPPlan.VSM.ResourceBargain{
      viable_system_id: sys_id,
      status: :granted,
      expires_at_monotonic: System.monotonic_time(:millisecond) - 1
    }

    assert {:error, :bargain_expired} =
             HomeostaticCycle.ExecuteS1.run(
               %{system_id: sys_id, s1_mfa: mfa, bargain: expired},
               @actor_ctx,
               []
             )
  end

  test "ExecuteS1.compensate is idempotent on quarantined_dark and refuses t0_lit" do
    sys = system!()
    {:ok, att} = Ash.update(sys, %{}, action: :attenuate, actor: @s3)
    {:ok, q} = Ash.update(att, %{}, action: :quarantine, actor: @s3)
    assert :ok = HomeostaticCycle.ExecuteS1.compensate(:boom, %{system_id: q.id}, @actor_ctx, [])

    lit_sys = system!()
    {:ok, lit} = Ash.update(lit_sys, %{}, action: :light_t0, actor: @s3)

    assert {:error,
            {:quarantine_transition_failed, :boom, {:cannot_quarantine_from_state, :t0_lit}}} =
             HomeostaticCycle.ExecuteS1.compensate(:boom, %{system_id: lit.id}, @actor_ctx, [])
  end

  defp interrupt_ids do
    AlgedonicInterrupt |> Ash.read!(actor: %{role: :s5}) |> Enum.map(& &1.id) |> Enum.sort()
  end
end

defmodule AshPPlan.VSM.ResourceBargainTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.VSM.ResourceBargain

  defp s3, do: %{role: :s3}

  defp params(overrides \\ %{}) do
    Map.merge(
      %{
        viable_system_id: Ash.UUID.generate(),
        odrl_policy_uri: "urn:test:policy",
        compute_ceiling: 10,
        token_budget: 100,
        expires_at_monotonic: System.monotonic_time(:millisecond) + 60_000
      },
      overrides
    )
  end

  test "create yields :open and refuses a caller-supplied status" do
    b = Ash.create!(ResourceBargain, params(), actor: s3())
    assert b.status == :open
    assert {:error, _} = Ash.create(ResourceBargain, params(%{status: :granted}), actor: s3())
  end

  test "create refuses a missing or non-integer expires_at_monotonic" do
    for bad <- [nil, "soon", 1.5] do
      assert {:error, _} =
               Ash.create(ResourceBargain, params(%{expires_at_monotonic: bad}), actor: s3())
    end
  end

  test ":grant moves :open to :granted for s3" do
    b = Ash.create!(ResourceBargain, params(), actor: s3())
    g = b |> Ash.Changeset.for_update(:grant, %{}, actor: s3()) |> Ash.update!()
    assert g.status == :granted
  end

  test ":grant refuses a non-s3 actor and actorless calls" do
    b = Ash.create!(ResourceBargain, params(), actor: s3())

    for actor <- [nil, %{role: :s5}, %{role: :s3_star}] do
      assert {:error, _} =
               b |> Ash.Changeset.for_update(:grant, %{}, actor: actor) |> Ash.update()
    end
  end

  test ":grant refuses an already granted bargain" do
    b = Ash.create!(ResourceBargain, params(), actor: s3())
    g = b |> Ash.Changeset.for_update(:grant, %{}, actor: s3()) |> Ash.update!()
    assert {:error, _} = g |> Ash.Changeset.for_update(:grant, %{}, actor: s3()) |> Ash.update()
  end

  test ":expire transitions :open and :granted to :expired and refuses non-s3 actors" do
    b_open = Ash.create!(ResourceBargain, params(), actor: s3())

    for actor <- [nil, %{role: :s5}, %{role: :s3_star}] do
      assert {:error, _} =
               b_open |> Ash.Changeset.for_update(:expire, %{}, actor: actor) |> Ash.update()
    end

    e_open = b_open |> Ash.Changeset.for_update(:expire, %{}, actor: s3()) |> Ash.update!()
    assert e_open.status == :expired

    assert {:error, _} =
             e_open |> Ash.Changeset.for_update(:grant, %{}, actor: s3()) |> Ash.update()

    b_granted =
      Ash.create!(ResourceBargain, params(), actor: s3())
      |> Ash.Changeset.for_update(:grant, %{}, actor: s3())
      |> Ash.update!()

    e_granted = b_granted |> Ash.Changeset.for_update(:expire, %{}, actor: s3()) |> Ash.update!()
    assert e_granted.status == :expired
  end

  test ":refuse transitions :open to :refused and refuses :granted or non-s3 actors" do
    b_open = Ash.create!(ResourceBargain, params(), actor: s3())

    for actor <- [nil, %{role: :s5}, %{role: :s3_star}] do
      assert {:error, _} =
               b_open |> Ash.Changeset.for_update(:refuse, %{}, actor: actor) |> Ash.update()
    end

    refused = b_open |> Ash.Changeset.for_update(:refuse, %{}, actor: s3()) |> Ash.update!()
    assert refused.status == :refused

    assert {:error, _} =
             refused |> Ash.Changeset.for_update(:grant, %{}, actor: s3()) |> Ash.update()

    b_granted =
      Ash.create!(ResourceBargain, params(), actor: s3())
      |> Ash.Changeset.for_update(:grant, %{}, actor: s3())
      |> Ash.update!()

    assert {:error, _} =
             b_granted |> Ash.Changeset.for_update(:refuse, %{}, actor: s3()) |> Ash.update()
  end
end
