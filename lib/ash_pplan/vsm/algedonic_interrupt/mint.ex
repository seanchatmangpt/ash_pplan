defmodule AshPPlan.VSM.AlgedonicInterrupt.Mint do
  @moduledoc """
  Issues and verifies HMAC-SHA256 seals over the four `:admit` attributes. The 32-byte key
  is created lazily in `:persistent_term` and never leaves the VM.
  """

  @key {__MODULE__, :secret}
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

  defp mac(attrs), do: :crypto.mac(:hmac, :sha256, secret(), canonical(attrs))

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

  defp secret do
    case :persistent_term.get(@key, nil) do
      nil ->
        :global.trans({{__MODULE__, :init}, self()}, fn ->
          case :persistent_term.get(@key, nil) do
            nil ->
              s = :crypto.strong_rand_bytes(32)
              :persistent_term.put(@key, s)
              s

            s ->
              s
          end
        end)

      s ->
        s
    end
  end
end
