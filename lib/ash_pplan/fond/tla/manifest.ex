defmodule AshPPlan.FOND.TLA.Manifest do
  @moduledoc """
  Content-addressed manifest for a rendered TLA+ policy model.
  """

  @spec from_rendered(map()) :: map()
  def from_rendered(%{module_name: name, module: module, cfg: cfg, mode: mode} = rendered) do
    module_digest = sha512(module)
    cfg_digest = sha512(cfg)

    %{
      schema: "ash_pplan/fond-tla-manifest/v1",
      module_name: name,
      mode: mode,
      module_sha512: module_digest,
      cfg_sha512: cfg_digest,
      subject_sha512: sha512(module_digest <> ":" <> cfg_digest),
      module_bytes: byte_size(module),
      cfg_bytes: byte_size(cfg),
      branches: Map.get(rendered, :branches, []),
      initial: Map.get(rendered, :initial)
    }
  end

  @spec matches?(map(), map()) :: boolean()
  def matches?(manifest, rendered) do
    candidate = from_rendered(rendered)

    manifest[:module_sha512] == candidate.module_sha512 and
      manifest[:cfg_sha512] == candidate.cfg_sha512 and
      manifest[:subject_sha512] == candidate.subject_sha512
  end

  defp sha512(bytes) do
    :crypto.hash(:sha512, bytes)
    |> Base.encode16(case: :lower)
  end
end
