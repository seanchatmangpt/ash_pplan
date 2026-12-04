defmodule AshPPlan.VSM.AlgedonicInterrupt.Mint do
  @moduledoc """
  Issues and verifies HMAC-SHA256 seals over the four `:admit` attributes. The 32-byte key
  is held in a `:private` ETS table owned by `Mint.Owner` (under `AshPPlan.VSM.Supervisor`);
  this module only ever receives MACs, never the key.
  """

  alias AshPPlan.VSM.AlgedonicInterrupt.Mint.Owner

  @fields [:settlement_rail, :settled_amount_usd, :acceptance_receipt_hex, :crcb_receipt_hex]

  @doc false
  # Sealing is reachable only from `AshPPlan.VSM.AlgedonicInterrupt.admit/2`, which
  # verifies the turnstile gate verdict first. The caller is checked on the stacktrace.
  @spec seal_for_admit(map()) :: {:ok, binary()} | {:error, :unauthorized_caller}
  def seal_for_admit(attrs) when is_map(attrs) do
    {:current_stacktrace, frames} = Process.info(self(), :current_stacktrace)

    caller =
      frames
      |> Enum.map(&elem(&1, 0))
      |> Enum.drop_while(&(&1 in [Process, __MODULE__]))
      |> List.first()

    if caller == AshPPlan.VSM.AlgedonicInterrupt,
      do: {:ok, mac(attrs)},
      else: {:error, :unauthorized_caller}
  end

  defp mac(attrs), do: sign(canonical(attrs))

  @doc "Constant-time check that `mac` seals `attrs`."
  @spec valid?(map(), term()) :: boolean()
  def valid?(attrs, mac) when is_map(attrs) and is_binary(mac) do
    expected = mac(attrs)
    byte_size(mac) == byte_size(expected) and :crypto.hash_equals(expected, mac)
  end

  def valid?(_, _), do: false

  defp canonical(attrs) do
    @fields
    |> Enum.map(fn f -> {f, norm(f, fetch(attrs, f))} end)
    |> :erlang.term_to_binary()
  end

  defp fetch(attrs, f), do: Map.get(attrs, f, Map.get(attrs, Atom.to_string(f)))

  defp norm(:settled_amount_usd, %Decimal{} = d), do: Decimal.to_string(d)
  defp norm(:settled_amount_usd, nil), do: nil
  defp norm(:settled_amount_usd, other), do: to_string(other)
  defp norm(_, v), do: v

  defp sign(payload) do
    AshPPlan.VSM.Supervisor.ensure_started()

    try do
      Owner.mac(payload)
    catch
      # owner restarted between ensure and call; one retry against the fresh owner
      :exit, {:noproc, _} ->
        AshPPlan.VSM.Supervisor.ensure_started()
        Owner.mac(payload)
    end
  end
end
