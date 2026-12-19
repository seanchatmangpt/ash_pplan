defmodule AshPPlan.VSM.DarkCockpitTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.VSM.{AlgedonicInterrupt, ViableSystem}

  @hex String.duplicate("ab", 32)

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
      acceptance_receipt_hex: String.duplicate("ab", 32),
      crcb_receipt_hex: String.duplicate("cd", 32)
    }

    assert {:error, %Ash.Error.Forbidden{}} =
             AlgedonicInterrupt |> Ash.Changeset.for_create(:admit, params) |> Ash.create()
  end

  test "forged mac is forbidden" do
    params = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: String.duplicate("ab", 32),
      crcb_receipt_hex: String.duplicate("cd", 32)
    }

    assert {:error, %Ash.Error.Forbidden{}} = create(params, :crypto.strong_rand_bytes(32))
    assert {:error, %Ash.Error.Forbidden{}} = create(params, "short")
  end

  test "mac sealed over a different payload is forbidden" do
    sealed = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: String.duplicate("ab", 32),
      crcb_receipt_hex: String.duplicate("cd", 32)
    }

    assert {:ok, _} = AlgedonicInterrupt.admit(sealed, {:open, :test})

    # A MAC is bound to the payload: a MAC of another payload size/value is refused.
    assert {:error, %Ash.Error.Forbidden{}} =
             create(
               %{sealed | settled_amount_usd: Decimal.new("6.0")},
               :crypto.hash(:sha512, "other")
             )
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

  test "hex64 refuses a trailing newline" do
    nl = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: hex() <> "\n",
      crcb_receipt_hex: hex()
    }

    assert {:error, _} = AlgedonicInterrupt.admit(nl, {:open, :test})
  end

  defp system! do
    Ash.create!(
      ViableSystem,
      %{uri: "urn:test:sys:" <> Integer.to_string(System.unique_integer([:positive]))},
      actor: @s3
    )
  end

  defp hex, do: String.duplicate("a", 64)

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
end
