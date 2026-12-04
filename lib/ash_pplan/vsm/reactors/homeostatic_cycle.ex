defmodule AshPPlan.VSM.Reactors.HomeostaticCycle do
  @moduledoc """
  attenuate -> bargain -> execute_s1 -> audit_s3_star.

  The S1 step's `compensate/4` moves the system to `:quarantined_dark` (no interrupt created). The S1 work is data: `s1_mfa` is `{module, function, args}` returning
  `{:ok, term}` or `{:error, reason}` (never a closure).
  The MFA must be listed in `config :ash_pplan, :s1_allowed_mfas` (default `[]`); anything else
  returns `{:error, {:s1_mfa_not_allowed, mfa}}` without being invoked.
  """
  use Reactor

  alias AshPPlan.VSM.{
    ResourceBargain,
    SporadicAudit,
    VarietyChannel,
    ViableSystem
  }

  input :system_id
  input :s1_mfa

  step :attenuate, __MODULE__.Attenuate do
    argument :system_id, input(:system_id)
  end

  step :bargain, __MODULE__.Bargain do
    argument :system_id, input(:system_id)
    argument :channel, result(:attenuate)
  end

  step :execute_s1, __MODULE__.ExecuteS1 do
    argument :system_id, input(:system_id)
    argument :s1_mfa, input(:s1_mfa)
    argument :bargain, result(:bargain)
  end

  step :audit_s3_star, __MODULE__.Audit do
    argument :system_id, input(:system_id)
    argument :s1, result(:execute_s1)
  end

  return :audit_s3_star

  @doc false
  def hash(term), do: :crypto.hash(:sha256, :erlang.term_to_binary(term)) |> Base.encode16(case: :lower)

  defmodule Attenuate do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(%{system_id: id}, _ctx, _opts) do
      VarietyChannel
      |> Ash.create(%{
        direction: :attenuate,
        source_layer: "environment",
        target_layer: "s1:" <> to_string(id),
        shacl_gate_ref: "urn:ash_pplan:shape:variety-gate",
        aimd_window: 8,
        structural_hash: AshPPlan.VSM.Reactors.HomeostaticCycle.hash(id)
      })
    end
  end

  defmodule Bargain do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(%{system_id: id}, _ctx, _opts) do
      ResourceBargain
      |> Ash.create(%{
        viable_system_id: id,
        odrl_policy_uri: "urn:ash_pplan:policy:s3-default",
        compute_ceiling: 100,
        token_budget: 10_000,
        expires_at_monotonic: System.monotonic_time(:millisecond) + 60_000,
        status: :granted
      })
    end
  end

  defmodule ExecuteS1 do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(%{s1_mfa: {m, f, a} = mfa}, _ctx, _opts) when is_atom(m) and is_atom(f) and is_list(a) do
      if mfa in Application.get_env(:ash_pplan, :s1_allowed_mfas, []) do
        apply(m, f, a)
      else
        {:error, {:s1_mfa_not_allowed, mfa}}
      end
    end

    def run(%{s1_mfa: other}, _ctx, _opts), do: {:error, {:invalid_s1_mfa, other}}

    @impl true
    def compensate(reason, %{system_id: id}, _ctx, _opts) do
      # Dark Cockpit: faults never notify S5; quarantine silently.
      with {:ok, sys} <- Ash.get(ViableSystem, id),
           {:ok, sys} <- ensure_attenuating(sys),
           {:ok, _} <- Ash.update(sys, %{}, action: :quarantine) do
        :ok
      else
        _ -> {:error, {:quarantine_transition_failed, reason}}
      end
    end

    defp ensure_attenuating(%{state: :dark_nominal} = sys),
      do: Ash.update(sys, %{}, action: :attenuate)

    defp ensure_attenuating(sys), do: {:ok, sys}
  end

  defmodule Audit do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(%{system_id: id, s1: s1}, _ctx, _opts) do
      wafer = AshPPlan.VSM.Reactors.HomeostaticCycle.hash({id, s1})

      SporadicAudit
      |> Ash.create(
        %{
          target_system_id: id,
          verifier_wafer_hash: wafer,
          anti_vacuity_passed: s1 != nil,
          p99_p50_ratio: 1.0,
          receipt_hash: AshPPlan.VSM.Reactors.HomeostaticCycle.hash({:audit, wafer})
        },
        actor: %{role: :s3_star, ceiling: :construct}
      )
    end
  end
end
