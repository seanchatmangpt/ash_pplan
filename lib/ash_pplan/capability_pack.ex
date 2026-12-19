defmodule AshPPlan.CapabilityPack do
  @moduledoc """
  A named bundle of capability declarations contributed by a provider package.

  A pack declares capabilities, execution properties and evidence kinds only.
  Declaring a capability confers no authority; `authority` is a ceiling
  capped at `:construct`.
  """

  alias AshPPlan.Capability
  alias AshPPlan.PolicyClosure.AuthorityCeiling

  @enforce_keys [:id, :capabilities]
  defstruct id: nil,
            version: "0.0.0",
            capabilities: [],
            properties: [],
            evidence: [],
            authority: :construct

  @type t :: %__MODULE__{}

  @doc "Build a pack from a map or keyword list (atom or string keys), then validate it."
  @spec load(map() | keyword() | t()) :: {:ok, t()} | {:error, map()}
  def load(%__MODULE__{} = pack), do: with(:ok <- validate(pack), do: {:ok, pack})

  def load(attrs) when is_map(attrs), do: do_load(Map.new(attrs, fn {k, v} -> {to_key(k), v} end))

  # Guard-safe keyword-list check: a list of `{key, value}` pairs. A bare list
  # (e.g. `[1, 2]`) falls through to the typed `:not_a_map` refusal below.
  def load(attrs) when is_list(attrs) and attrs != [] do
    if Enum.all?(attrs, &match?({_k, _v}, &1)) do
      do_load(Map.new(attrs, fn {k, v} -> {to_key(k), v} end))
    else
      {:error, %{reason: :invalid_pack, detail: :not_a_map}}
    end
  end

  def load(_), do: {:error, %{reason: :invalid_pack, detail: :not_a_map}}

  defp do_load(attrs) do
    case attrs do
      %{id: id, capabilities: caps} when is_list(caps) ->
        with {:ok, properties} <- safe_to_atom_list(Map.get(attrs, :properties, [])),
             {:ok, evidence} <- safe_to_atom_list(Map.get(attrs, :evidence, [])) do
          authority = attrs |> Map.get(:authority, :construct) |> parse_authority()

          pack = %__MODULE__{
            id: to_string(id),
            version: Map.get(attrs, :version, "0.0.0"),
            capabilities: Enum.map(caps, &to_string/1),
            properties: properties,
            evidence: evidence,
            authority: authority
          }

          with :ok <- validate(pack), do: {:ok, pack}
        end

      _ ->
        {:error, %{reason: :invalid_pack, detail: :missing_id_or_capabilities}}
    end
  end

  @doc "Validate pack invariants (SHACL shape `ontology/capability_pack.ttl` mirrors these)."
  @spec validate(t()) :: :ok | {:error, map()}
  def validate(%__MODULE__{} = p) do
    cond do
      p.id in [nil, ""] ->
        {:error, %{reason: :invalid_pack, detail: :empty_id}}

      p.capabilities == [] ->
        {:error, %{reason: :invalid_pack, detail: :no_capabilities}}

      p.capabilities != Enum.uniq(p.capabilities) ->
        {:error, %{reason: :invalid_pack, detail: :duplicate_capabilities}}

      bad = Enum.find_value(p.capabilities, &invalid_capability/1) ->
        {:bad, cap} = bad
        {:error, %{reason: :invalid_capability, capability: cap}}

      match?({:error, _}, AuthorityCeiling.admit(p.authority)) ->
        {:error, %{reason: :authority_ceiling, authority: p.authority, max: :construct}}

      true ->
        :ok
    end
  end

  def validate(_), do: {:error, %{reason: :invalid_pack, detail: :not_a_pack}}

  defp invalid_capability(cap) do
    if match?({:error, _}, Capability.parse(cap)), do: {:bad, cap}
  end

  defp to_key(k) when is_atom(k), do: k

  defp to_key(k) when is_binary(k) do
    String.to_existing_atom(k)
  rescue
    ArgumentError -> k
  end

  # Non-string/atom keys never map to `:id`/`:capabilities`; pass them through so
  # `load/1` refuses with a typed `:missing_id_or_capabilities` instead of raising.
  defp to_key(other), do: other

  defp parse_authority("observe"), do: :observe
  defp parse_authority("select"), do: :select
  defp parse_authority("construct"), do: :construct
  defp parse_authority(other), do: other

  defp safe_to_atom(a) when is_atom(a), do: {:ok, a}

  defp safe_to_atom(s) when is_binary(s) do
    {:ok, String.to_existing_atom(s)}
  rescue
    ArgumentError -> {:error, {:unknown_string_value, s}}
  end

  defp safe_to_atom(other), do: {:ok, other}

  defp safe_to_atom_list(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      case safe_to_atom(item) do
        {:ok, val} -> {:cont, {:ok, [val | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      {:error, _} = err -> err
    end
  end

  defp safe_to_atom_list(_), do: {:error, %{reason: :invalid_pack, detail: :invalid_list_field}}
end
