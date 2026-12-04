defmodule AshPPlan.VSM.HomeostaticCycleTest do
  use ExUnit.Case, async: false

  alias AshPPlan.VSM.{AlgedonicInterrupt, SporadicAudit, ViableSystem}
  alias AshPPlan.VSM.Reactors.HomeostaticCycle

  @s3 %{role: :s3}

  def s1_ok, do: {:ok, :done}
  def s1_boom, do: {:error, :s1_failed}

  defmodule Sentinel do
    @moduledoc false
    def start(name), do: Agent.start_link(fn -> [] end, name: name)
    def record(name, what), do: Agent.update(name, &[what | &1]) && {:ok, :ran}
    def calls(name), do: Agent.get(name, & &1)
  end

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
    {:ok, _} = Sentinel.start(name)
    sys = system!()

    assert {:error, _} =
             Reactor.run(HomeostaticCycle, %{
               system_id: sys.id,
               s1_mfa: {Sentinel, :record, [name, :invoked]}
             })

    assert Sentinel.calls(name) == []
    assert Ash.get!(ViableSystem, sys.id, actor: @s3).state == :quarantined_dark
  end

  test "default allowlist is empty: even s1_ok is refused" do
    Application.delete_env(:ash_pplan, :s1_allowed_mfas)
    sys = system!()

    assert {:error, _} =
             Reactor.run(HomeostaticCycle, %{system_id: sys.id, s1_mfa: {__MODULE__, :s1_ok, []}})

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
             Reactor.run(HomeostaticCycle, %{system_id: sys.id, s1_mfa: {__MODULE__, :s1_boom, []}})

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

    assert {:error, _} = Ash.create(AlgedonicInterrupt, nl, action: :admit, context: ctx(nl))
  end

  defp system! do
    Ash.create!(
      ViableSystem,
      %{uri: "urn:test:sys:" <> Integer.to_string(System.unique_integer([:positive]))},
      actor: @s3
    )
  end

  defp hex, do: String.duplicate("a", 64)

  test "initial state is dark_nominal; ViableSystem ceiling is :do, audit and interrupt are :construct" do
    assert system!().state == :dark_nominal
    assert ViableSystem.authority_ceiling() == :do
    assert SporadicAudit.authority_ceiling() == :construct
    assert AlgedonicInterrupt.authority_ceiling() == :construct
  end

  test "illegal transition is refused by the state machine" do
    sys = system!()
    assert {:error, _} = Ash.update(sys, %{}, action: :quarantine, actor: @s3)
    assert {:error, _} = Ash.update(sys, %{}, action: :recover, actor: @s3)

    {:ok, a} = Ash.update(sys, %{}, action: :attenuate, actor: @s3)
    assert a.state == :attenuating
    {:ok, q} = Ash.update(a, %{}, action: :quarantine, actor: @s3)
    assert q.state == :quarantined_dark
    {:ok, d} = Ash.update(q, %{}, action: :recover, actor: @s3)
    assert d.state == :dark_nominal
    assert {:error, _} = Ash.update(d, %{}, action: :recover, actor: @s3)
  end

  test "successful cycle writes a SporadicAudit and leaves no interrupt" do
    sys = system!()
    before_ids = interrupt_ids()

    assert {:ok, %SporadicAudit{target_system_id: id}} =
             Reactor.run(HomeostaticCycle, %{system_id: sys.id, s1_mfa: {__MODULE__, :s1_ok, []}})

    assert id == sys.id
    assert interrupt_ids() == before_ids
  end

  test "failing S1 step quarantines dark and creates no AlgedonicInterrupt; T0 settlement is admitted then acknowledged" do
    sys = system!()
    before_ids = interrupt_ids()

    assert {:error, _} =
             Reactor.run(HomeostaticCycle, %{
               system_id: sys.id,
               s1_mfa: {__MODULE__, :s1_boom, []}
             })

    assert Ash.get!(ViableSystem, sys.id, actor: @s3).state == :quarantined_dark
    assert interrupt_ids() == before_ids

    good = %{
      settlement_rail: "wawf_dfas_eft",
      settled_amount_usd: Decimal.new("5.0"),
      acceptance_receipt_hex: hex(),
      crcb_receipt_hex: hex()
    }

    {:ok, i} = Ash.create(AlgedonicInterrupt, good, action: :admit, context: ctx(good))

    assert i.state == :t0_settled

    bad = %{good | settlement_rail: "bogus"}
    assert {:error, _} = Ash.create(AlgedonicInterrupt, bad, action: :admit, context: ctx(bad))

    {:ok, i} = Ash.update(i, %{}, action: :acknowledge, actor: %{role: :s5})
    assert i.state == :acknowledged
  end

  defp ctx(params), do: %{shared: %{t0_mac: AlgedonicInterrupt.Mint.seal(params)}}

  defp interrupt_ids do
    AlgedonicInterrupt |> Ash.read!(actor: %{role: :s5}) |> Enum.map(& &1.id) |> Enum.sort()
  end
end
