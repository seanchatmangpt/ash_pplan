defmodule AshPPlan.HPF.PlanIR do
  @moduledoc """
  JSON plan IR `hpf-plan/26.12.11` (pure).

  Fields: `schema`, `profile` (URN, IR field only; 0xE820-E824 enforcement lives in sjira),
  `plan_id`, `nodes`, `edges`, `steps` (`id, effect, label|nil for tau, compensator|nil, bound`),
  `leases`, `policy` (`provenance, verified_digest, plan_digest`), `known_compensators`,
  `refusals`. All digests are SHA-512 (lowercase hex); no other hash is used.
  """

  alias AshPPlan.HPF.StrongCyclic

  @schema "hpf-plan/26.12.11"
  @profiles %{
    cnsa2_nss: "urn:oid:1.3.6.1.4.1.0.20.1",
    eu_nato_hybrid: "urn:oid:1.3.6.1.4.1.0.20.2"
  }

  @doc "Schema identifier."
  @spec schema() :: String.t()
  def schema, do: @schema

  @doc "Profile URN for an atom (`:cnsa2_nss` default, `:eu_nato_hybrid`)."
  @spec profile_urn(atom()) :: {:ok, String.t()} | :error
  def profile_urn(profile), do: Map.fetch(@profiles, profile)

  @doc "Lowercase hex SHA-512 of the canonical policy term."
  @spec policy_digest(map()) :: String.t()
  defdelegate policy_digest(policy), to: StrongCyclic, as: :digest

  @doc """
  Builds the IR map. Required attrs: `:steps` (normalized step maps). Optional: `:order_edges`,
  `:choice_edges` (`{from, to}` tuples), `:leases`, `:known_compensators`, `:profile`,
  `:verified_digest`, `:provenance`.
  """
  @spec build(map()) :: map()
  def build(attrs) do
    profile = Map.get(attrs, :profile, :cnsa2_nss)
    urn = Map.fetch!(@profiles, profile)
    steps = Map.fetch!(attrs, :steps)

    edges =
      Enum.map(Map.get(attrs, :order_edges, []), fn {a, b} -> %{from: a, to: b, kind: :order} end) ++
        Enum.map(Map.get(attrs, :choice_edges, []), fn {a, b} ->
          %{from: a, to: b, kind: :choice}
        end)

    policy = %{
      provenance: Map.get(attrs, :provenance, :none),
      verified_digest: Map.get(attrs, :verified_digest),
      plan_digest: nil
    }

    ir = %{
      schema: @schema,
      profile: urn,
      plan_id: nil,
      nodes: Enum.map(steps, &%{id: &1.id, kind: Map.get(&1, :kind, :task)}),
      edges: edges,
      steps: Enum.map(steps, &Map.take(&1, [:id, :effect, :label, :compensator, :bound])),
      leases: Map.get(attrs, :leases, []),
      policy: policy,
      known_compensators: attrs |> Map.get(:known_compensators, []) |> Enum.sort(),
      refusals: []
    }

    digest = plan_digest(ir)
    %{ir | plan_id: "hpf-" <> binary_part(digest, 0, 16), policy: %{policy | plan_digest: digest}}
  end

  @doc "SHA-512 hex over the IR with `plan_id` and `policy.plan_digest` blanked."
  @spec plan_digest(map()) :: String.t()
  def plan_digest(ir) do
    ir
    |> Map.put(:plan_id, nil)
    |> update_in([:policy, :plan_digest], fn _ -> nil end)
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha512, &1))
    |> Base.encode16(case: :lower)
  end

  @doc "Encodes the IR as JSON."
  @spec to_json(map()) :: String.t()
  def to_json(ir), do: Jason.encode!(ir)

  @doc "Decodes IR JSON into string-keyed maps."
  @spec from_json(String.t()) :: {:ok, map()} | {:error, Jason.DecodeError.t()}
  def from_json(json), do: Jason.decode(json)
end
