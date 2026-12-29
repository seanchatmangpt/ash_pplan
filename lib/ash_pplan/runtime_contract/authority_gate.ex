# GENERATED-PROVENANCE: EEx projection of
#   packs/ash-runtime-integration-contract-pack/templates/authority_gate.ex.tmpl (Tera) at marketplace pin
#   29c579082aefe57eda5695d13cd4edb76cb82b31, applied by
#   priv/ggen/ash-pplan-runtime-overlay driver bin/manufacture-runtime-contract
#   and priv/ggen/vendor/sync.sh. Editing this file by hand is a refused
#   transition: edit the pack template upstream (and the consumer rows in
#   the overlay ontology) and re-vendor + re-sync.
defmodule AshPPlan.RuntimeContract.AuthorityGate do
  @moduledoc false
  @allowed_action "CONSTRUCT"

  def authorize(%{action: @allowed_action, policy: policy})
      when (is_binary(policy) and byte_size(policy) > 0) or
             (is_atom(policy) and not is_boolean(policy) and not is_nil(policy)) or
             (is_map(policy) and map_size(policy) > 0) do
    if is_binary(policy) and String.trim(policy) == "" do
      {:error, {:refused, :authority, @allowed_action}}
    else
      :ok
    end
  end

  def authorize(%{action: action}), do: {:error, {:refused, :authority, action}}
  def authorize(_), do: {:error, {:refused, :authority, :missing_action}}
end
