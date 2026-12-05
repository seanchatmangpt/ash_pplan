defmodule AshPPlan.VSM do
  @moduledoc """
  Viable System Model control-plane domain (L0). ETS data layer only; lifecycle legality is
  owned by AshStateMachine; orchestration by Reactor (`AshPPlan.VSM.Reactors.HomeostaticCycle`).
  Authority ceiling for audit/interrupt resources is `:construct`.
  """
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshPPlan.VSM.ViableSystem
    resource AshPPlan.VSM.VarietyChannel
    resource AshPPlan.VSM.ResourceBargain
    resource AshPPlan.VSM.SporadicAudit
    resource AshPPlan.VSM.AlgedonicInterrupt
  end
end
