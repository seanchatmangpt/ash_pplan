defmodule AshPPlan.Catalog.ExtraPlans do
  @moduledoc """
  Empty shim for ServEngine plans formerly hand-authored here.

  Manufacture of `lib/ash_pplan/catalog/plan_catalog.ex` from `ontology.ttl`
  (L9 ServEngine plans) now emits EntityProvisioning, UnifiedAlignmentAndDispatch,
  PreventiveSweepAndProject, FieldVisitAndCloseOut, and ProvOInvoiceAndSettlement
  into the generated catalog. `AshPPlan.Catalog.Plan.all/0` no longer concatenates
  this module. Kept as an empty `all/0` so any residual callers degrade cleanly.
  """

  @doc "No extra plans; generated catalog is complete for ServEngine L9."
  @spec all() :: [map()]
  def all, do: []
end
