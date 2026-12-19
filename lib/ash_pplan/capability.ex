defmodule AshPPlan.Capability do
  @moduledoc """
  Typed capability identity: `Family.Name`, e.g. `File.Write`.

  A capability is a semantic requirement, never an implementation. Plans target
  capabilities; `AshPPlan.Provider` realizations are resolved separately.
  """

  @families ~w(domain network filesystem process event state actuation transaction
               durability scheduling observation human_interaction distributed
               authority evidence file remote verification artifact workflow)a

  @id_pattern ~r/\A[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+\z/

  @enforce_keys [:id, :family, :name]
  defstruct [:id, :family, :name]

  @type id :: String.t()
  @type t :: %__MODULE__{id: id(), family: atom(), name: String.t()}

  @spec families() :: [atom()]
  def families, do: @families ++ extra_families()

  # Application-specific families are registered by the host (e.g. a test suite) via
  # `config :ash_pplan, :extra_capability_families, [...]`; the shipped set stays generic.
  defp extra_families, do: AshPPlan.Config.extra_capability_families()

  @doc "Parse `\"Family.Name\"` (name may contain further dots) into a capability."
  @spec parse(id() | atom() | t()) :: {:ok, t()} | {:error, map()}
  def parse(%__MODULE__{} = c), do: {:ok, c}
  def parse(id) when is_atom(id), do: id |> Atom.to_string() |> parse()

  def parse(id) when is_binary(id) do
    with true <- Regex.match?(@id_pattern, id),
         [family, name] <- String.split(id, ".", parts: 2),
         {:ok, fam} <- family_atom(family) do
      {:ok, %__MODULE__{id: id, family: fam, name: name}}
    else
      false -> {:error, %{reason: :invalid_capability, capability: id}}
      :error -> {:error, %{reason: :invalid_capability, capability: id}}
      parts when is_list(parts) -> {:error, %{reason: :invalid_capability, capability: id}}
    end
  end

  def parse(other), do: {:error, %{reason: :invalid_capability, capability: other}}

  @doc "True when `id` parses as a capability."
  @spec valid?(term()) :: boolean()
  def valid?(id), do: match?({:ok, _}, parse(id))

  @doc """
  Canonical string id of anything `parse/1` accepts.

  The family segment is canonicalized with `Macro.underscore/1` so `:"File.Write"`
  and `"File.Write"` and `"file.write"` all normalize to `"file.write"` — one
  canonical spelling per capability for registry keys and pack comparisons.
  """
  @spec normalize(id() | atom() | t()) :: {:ok, id()} | {:error, map()}
  def normalize(value) do
    with {:ok, %__MODULE__{family: family, name: name}} <- parse(value) do
      {:ok, "#{Atom.to_string(family)}.#{name}"}
    end
  end

  @doc """
  Fully lowercase canonical id: like `normalize/1` but the name segment is also
  downcased, so `"File.Write"` and `"file.Write"` and `"file.write"` all yield
  `"file.write"`. `normalize/1` is unchanged and remains case-preserving on the name.

  ## Examples

      iex> AshPPlan.Capability.normalize_canonical("File.Write")
      {:ok, "file.write"}

      iex> AshPPlan.Capability.normalize_canonical("file.Write")
      {:ok, "file.write"}

      iex> match?({:error, _}, AshPPlan.Capability.normalize_canonical("nope"))
      true
  """
  @spec normalize_canonical(id() | atom() | t()) :: {:ok, id()} | {:error, map()}
  def normalize_canonical(value) do
    with {:ok, id} <- normalize(value) do
      {:ok, String.downcase(id)}
    end
  end

  defp family_atom(family) do
    snake = Macro.underscore(family)

    Enum.find_value(families(), :error, fn fam ->
      if Atom.to_string(fam) == snake, do: {:ok, fam}
    end)
  end
end
