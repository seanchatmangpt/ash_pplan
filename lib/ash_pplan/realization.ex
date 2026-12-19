defmodule AshPPlan.Realization do
  @moduledoc """
  A provider's description of how a capability is realized, independent of any
  Reactor extension. Only `AshPPlan.Reactor` turns a realization into Reactor
  steps; workflows and generated catalogs never name an implementation.

  The binding is `%{adapter: atom, op: atom}` where `op` is the capability id
  downcased with `.` replaced by `_` (`File.Write` -> `:file_write`) and
  `adapter` must be a key of `AshPPlan.Reactor.adapters/0` (built-ins plus any
  `config :ash_pplan, :extra_adapters`).
  """

  @enforce_keys [:capability, :provider]
  defstruct capability: nil, provider: nil, binding: nil, options: [], properties: []

  @type binding :: %{required(:adapter) => atom(), required(:op) => atom()}
  @type t :: %__MODULE__{
          capability: String.t(),
          provider: atom(),
          binding: binding() | nil,
          options: keyword(),
          properties: [atom()]
        }

  @doc "The adapter ids a binding may name."
  @spec adapters() :: [atom()]
  def adapters, do: Map.keys(AshPPlan.Reactor.adapters())

  @doc """
  Canonical operation id for a capability id: `File.Write` -> `:file_write`.

  Never mints atoms: raises `ArgumentError` if `capability` is malformed or its
  operation atom has not already been declared by an adapter or provider.
  """
  @spec op_for(String.t()) :: atom()
  def op_for(capability) when is_binary(capability) do
    case fetch_op(capability) do
      {:ok, op} ->
        op

      {:error, {:malformed_capability, _}} ->
        raise ArgumentError, "malformed capability id: #{inspect(capability, limit: 40)}"

      {:error, {:unknown_capability, _}} ->
        raise ArgumentError, "unknown capability id: #{inspect(capability, limit: 40)}"
    end
  end

  @doc """
  Like `op_for/1` for untrusted capability strings: never mints an atom. Returns
  `{:error, {:unknown_capability, cap}}` unless the op atom already exists (declared by an
  adapter or provider), and `{:error, {:malformed_capability, cap}}` for ill-formed ids.
  """
  @spec fetch_op(term()) :: {:ok, atom()} | {:error, term()}
  def fetch_op(capability) when is_binary(capability) do
    if well_formed?(capability) do
      {:ok, capability |> op_name() |> String.to_existing_atom()}
    else
      {:error, {:malformed_capability, String.slice(capability, 0, 40)}}
    end
  rescue
    ArgumentError -> {:error, {:unknown_capability, capability}}
  end

  def fetch_op(other), do: {:error, {:malformed_capability, other}}

  defp op_name(capability), do: capability |> String.downcase() |> String.replace(".", "_")

  defp well_formed?(capability),
    do: byte_size(capability) <= 128 and Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_.]*\z/, capability)

  @doc "Check the binding shape; returns `:ok` or `{:error, reason}`."
  @spec validate(t()) :: :ok | {:error, term()}
  def validate(%__MODULE__{capability: cap, binding: %{adapter: adapter, op: op}})
      when is_binary(cap) and is_atom(op) do
    cond do
      adapter not in adapters() ->
        {:error, {:invalid_binding, {:unknown_adapter, adapter}}}

      true ->
        case fetch_op(cap) do
          {:ok, ^op} -> :ok
          {:ok, expected} -> {:error, {:invalid_binding, {:op_mismatch, op, expected}}}
          {:error, _} = e -> e
        end
    end
  end

  def validate(%__MODULE__{binding: binding}), do: {:error, {:invalid_binding, binding}}

  @doc """
  Build a validated realization. Accepts `%{adapter:, op:}` bindings (or
  `:adapter`/`:operation` keys at the top level of `map`). A map without an explicit
  binding (the legacy `%{step:, options:, provider:}` shape) yields `binding: nil`, which
  `validate/1` refuses: providers describe, they never name a step.
  """
  @spec from_map(map(), String.t()) :: t()
  def from_map(%{provider: provider} = map, capability) do
    binding =
      case map do
        %{binding: %{adapter: _, op: _} = b} -> b
        %{adapter: a, op: o} -> %{adapter: a, op: o}
        %{adapter: a, operation: o} -> %{adapter: a, op: o}
        _ -> nil
      end

    %__MODULE__{
      capability: capability,
      provider: provider,
      binding: binding,
      options: Map.get(map, :options, []),
      properties: Map.get(map, :properties, [])
    }
  end

  @doc "Like `from_map/2` but returns `{:error, reason}` for an invalid binding."
  @spec new(map(), String.t()) :: {:ok, t()} | {:error, term()}
  def new(map, capability) do
    r = from_map(map, capability)

    case validate(r) do
      :ok -> {:ok, r}
      {:error, _} = e -> e
    end
  end
end
