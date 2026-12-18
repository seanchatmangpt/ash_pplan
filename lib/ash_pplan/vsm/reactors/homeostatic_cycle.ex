defmodule AshPPlan.VSM.Reactors.HomeostaticCycle do
  @moduledoc """
  attenuate -> bargain -> execute_s1 -> audit_s3_star.

  Attenuate and Bargain define `undo/4` (destroy their record on downstream failure). The S1 step's `compensate/4` moves the system to `:quarantined_dark` (no interrupt created). The S1 work is data: `s1_mfa` is `{module, function, args}` returning
  `{:ok, term}` or `{:error, reason}` (never a closure).
  The MFA must be listed in `config :ash_pplan, :s1_allowed_mfas` (default `[]`); anything else
  returns `{:error, {:s1_not_allowed, m, f, arity}}` without being invoked.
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
  def hash(term),
    do: :crypto.hash(:sha512, :erlang.term_to_binary(term)) |> Base.encode16(case: :lower)

  @actor %{role: :s3}
  @doc false
  def actor, do: @actor

  defmodule Attenuate do
    @moduledoc false
    use Reactor.Step
    alias AshPPlan.VSM.Reactors.HomeostaticCycle

    @impl true
    def run(%{system_id: id}, _ctx, _opts) do
      VarietyChannel
      |> Ash.create(
        %{
          direction: :attenuate,
          source_layer: "environment",
          target_layer: "s1:" <> to_string(id),
          shacl_gate_ref: "urn:ash_pplan:shape:variety-gate",
          aimd_window: 8,
          structural_hash: HomeostaticCycle.hash(id)
        },
        actor: HomeostaticCycle.actor()
      )
    end

    @impl true
    def undo(channel, _args, _ctx, _opts) do
      case Ash.destroy(channel, actor: HomeostaticCycle.actor()) do
        :ok -> :ok
        {:ok, _} -> :ok
        {:error, e} -> {:error, e}
      end
    end
  end

  defmodule Bargain do
    @moduledoc false
    use Reactor.Step
    alias AshPPlan.VSM.Reactors.HomeostaticCycle

    @impl true
    def run(%{system_id: id}, _ctx, _opts) do
      actor = HomeostaticCycle.actor()

      with {:ok, open} <-
             Ash.create(
               ResourceBargain,
               %{
                 viable_system_id: id,
                 odrl_policy_uri: "urn:ash_pplan:policy:s3-default",
                 compute_ceiling: 100,
                 token_budget: 10_000,
                 expires_at_monotonic: System.monotonic_time(:millisecond) + 60_000
               },
               actor: actor
             ),
           {:ok, granted} <- Ash.update(open, %{}, action: :grant, actor: actor) do
        {:ok, granted}
      end
    end

    @impl true
    def undo(bargain, _args, _ctx, _opts) do
      case Ash.destroy(bargain, actor: HomeostaticCycle.actor()) do
        :ok -> :ok
        {:ok, _} -> :ok
        {:error, e} -> {:error, e}
      end
    end
  end

  defmodule ExecuteS1 do
    @moduledoc false
    use Reactor.Step
    alias AshPPlan.VSM.Reactors.HomeostaticCycle

    @impl true
    def run(%{s1_mfa: {m, f, a} = mfa, bargain: bargain}, _ctx, _opts)
        when is_atom(m) and is_atom(f) and is_list(a) do
      cond do
        bargain.status != :granted ->
          {:error, {:bargain_not_granted, bargain.status}}

        System.monotonic_time(:millisecond) >= bargain.expires_at_monotonic ->
          {:error, :bargain_expired}

        mfa in Application.get_env(:ash_pplan, :s1_allowed_mfas, []) ->
          apply(m, f, a)

        true ->
          {:error, {:s1_not_allowed, m, f, length(a)}}
      end
    end

    def run(%{s1_mfa: other}, _ctx, _opts), do: {:error, {:invalid_s1_mfa, other}}

    @impl true
    def compensate(reason, %{system_id: id}, _ctx, _opts) do
      # Dark Cockpit: faults never notify S5; quarantine silently.
      with {:ok, sys} <- Ash.get(ViableSystem, id, actor: HomeostaticCycle.actor()),
           {:ok, sys} <- ensure_attenuating(sys),
           {:ok, _} <- Ash.update(sys, %{}, action: :quarantine, actor: HomeostaticCycle.actor()) do
        :ok
      else
        _ -> {:error, {:quarantine_transition_failed, reason}}
      end
    end

    defp ensure_attenuating(%{state: :dark_nominal} = sys),
      do: Ash.update(sys, %{}, action: :attenuate, actor: HomeostaticCycle.actor())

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
          receipt_hash: AshPPlan.VSM.Reactors.HomeostaticCycle.hash({:audit, wafer})
        },
        actor: %{role: :s3_star, ceiling: :construct}
      )
    end
  end
end
