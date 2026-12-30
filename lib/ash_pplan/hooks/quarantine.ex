defmodule AshPPlan.Hooks.Quarantine do
  @moduledoc """
  Six-graph trust lattice and Ring 2 offload boundary.

  Graphs (pairwise disjoint): `:g_tbox`, `:g_charter`, `:g_telemetry`, `:g_design`,
  `:g_verdict`, `:g_quarantine`.

  - Admission gates may read every graph except `:g_quarantine` (`{:error, 0xE409}`).
  - `P28-SIL v3.0` offload leases carry exactly the keys `[:version, :sink, :epoch, :seal]`;
    any extra key refuses `:lease_unknown_keys`, so the `SHA-512-CHAIN-PHASE0` seal over
    `[:version, :sink, :epoch]` is total by construction. The sink must be `:g_quarantine`
    (`0xE409`). The seal is NOT a post-quantum signature; `ga_eligible = false` until HSM
    custody exists.
  """

  @graphs [:g_tbox, :g_charter, :g_telemetry, :g_design, :g_verdict, :g_quarantine]
  @lease_version "P28-SIL v3.0"
  @lease_seal_tag "ash_pplan/p28-sil-v3/phase0"
  @lease_keys [:version, :sink, :epoch, :seal]
  @lease_key_set MapSet.new(@lease_keys)

  @type graph :: :g_tbox | :g_charter | :g_telemetry | :g_design | :g_verdict | :g_quarantine

  @doc "The six trust graphs."
  @spec graphs() :: [graph()]
  def graphs, do: @graphs

  @doc "Check that an admission gate may read `graph`."
  @spec admission_read(atom()) :: :ok | {:error, 0xE409 | :unknown_graph}
  def admission_read(:g_quarantine), do: {:error, 0xE409}
  def admission_read(graph) when graph in @graphs, do: :ok
  def admission_read(_), do: {:error, :unknown_graph}

  @doc "Check every admission input graph; empty inputs fail closed with `0xE101`, first failure wins."
  @spec admission_inputs(term()) :: :ok | {:error, 0xE101 | 0xE409 | :unknown_graph}
  def admission_inputs([]), do: {:error, 0xE101}

  def admission_inputs(graphs) when is_list(graphs) do
    Enum.reduce_while(graphs, :ok, fn g, :ok ->
      case admission_read(g) do
        :ok -> {:cont, :ok}
        err -> {:halt, err}
      end
    end)
  end

  def admission_inputs(_), do: {:error, 0xE101}

  @doc "Build a Phase 0 sealed offload lease for `sink` at monotonic `epoch`."
  @spec issue_lease(atom(), non_neg_integer()) :: map()
  def issue_lease(sink, epoch) when is_atom(sink) and is_integer(epoch) and epoch >= 0 do
    lease = %{version: @lease_version, sink: sink, epoch: epoch}
    Map.put(lease, :seal, seal(lease))
  end

  @doc """
  Validate a lease: keys must stay inside `[:version, :sink, :epoch, :seal]`
  (`{:error, :lease_unknown_keys}`), the sink must be `:g_quarantine` (`0xE409`), and the
  `SHA-512-CHAIN-PHASE0` seal over `[:version, :sink, :epoch]` must be intact
  (`{:error, :lease_seal_mismatch}`).
  """
  @spec validate_lease(term()) ::
          {:ok, map()}
          | {:error, 0xE409 | :lease_invalid | :lease_seal_mismatch | :lease_unknown_keys}
  def validate_lease(%{version: @lease_version, sink: sink, epoch: epoch, seal: seal} = lease)
      when is_integer(epoch) and epoch >= 0 and is_binary(seal) do
    cond do
      not MapSet.subset?(MapSet.new(Map.keys(lease)), @lease_key_set) ->
        {:error, :lease_unknown_keys}

      sink != :g_quarantine ->
        {:error, 0xE409}

      not seal_equal?(seal, seal(Map.take(lease, [:version, :sink, :epoch]))) ->
        {:error, :lease_seal_mismatch}

      true ->
        {:ok, lease}
    end
  end

  def validate_lease(_), do: {:error, :lease_invalid}

  defp seal_equal?(a, b) when byte_size(a) == byte_size(b), do: :crypto.hash_equals(a, b)
  defp seal_equal?(_, _), do: false

  defp seal(%{version: v, sink: s, epoch: e}) do
    :crypto.hash(:sha512, [@lease_seal_tag, 0, v, 0, Atom.to_string(s), 0, Integer.to_string(e)])
  end
end
