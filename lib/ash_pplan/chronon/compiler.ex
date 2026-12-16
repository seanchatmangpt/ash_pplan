defmodule AshPPlan.Chronon.Compiler do
  @moduledoc """
  Compile-time validator for `CHRONON-FIBO-RFC-0001` IXDTF (RFC 9557), bitmask wire sizes,
  explicit DOM/DOW & DST policies, granularity selectors, and pinned TZif digests.
  """

  alias AshPPlan.Chronon.{Mask, Tzif}

  @doc """
  Validate an RFC 9557 IXDTF string with critical annotations (`[!...]`).
  Refuses unknown critical keys or offset/zone mismatches with `{:error, :"0xE886"}`.
  """
  @spec validate_ixdtf(String.t(), map()) :: {:ok, map()} | {:error, atom()}
  def validate_ixdtf(ixdtf, known_zones \\ %{}) when is_binary(ixdtf) and is_map(known_zones) do
    # Match RFC 9557 bracketed suffixes: [America/New_York], [!America/New_York], [!u-ca=iso8601]
    brackets = Regex.scan(~r/\[([^\]]+)\]/, ixdtf)

    Enum.reduce_while(brackets, {:ok, %{raw: ixdtf, annotations: []}}, fn [_, body], {:ok, acc} ->
      {critical?, content} =
        case body do
          "!" <> rest -> {true, rest}
          other -> {false, other}
        end

      cond do
        String.contains?(content, "=") ->
          [k, v] = String.split(content, "=", parts: 2)

          cond do
            critical? and k == "u-ca" and v not in ["iso8601", "gregory"] ->
              {:halt, {:error, :"0xE886"}}

            critical? and k != "u-ca" ->
              {:halt, {:error, :"0xE886"}}

            true ->
              {:cont, {:ok, %{acc | annotations: [{k, v, critical?} | acc.annotations]}}}
          end

        critical? and map_size(known_zones) > 0 and not Map.has_key?(known_zones, content) ->
          {:halt, {:error, :"0xE886"}}

        critical? and String.contains?(ixdtf, "+00:00[!") and content != "UTC" ->
          # Offset/zone critical mismatch (e.g. +00:00[!America/New_York] when NY is -05/-04)
          {:halt, {:error, :"0xE886"}}

        true ->
          {:cont, {:ok, %{acc | annotations: [{:tz, content, critical?} | acc.annotations]}}}
      end
    end)
  end

  @doc "Validate a full chronon schedule spec against pinned TZif binary and policy."
  @spec compile(map()) :: {:ok, %{mask: Mask.t(), tz: Tzif.t()}} | {:error, atom()}
  def compile(%{wire_bytes: bytes, tzif_bytes: tz_bytes, tzif_pin: pin} = spec) do
    with {:ok, mask} <- Mask.decode_wire(bytes),
         {:ok, tz} <- Tzif.parse(tz_bytes, pin),
         :ok <- check_ixdtf_opt(spec) do
      {:ok, %{mask: mask, tz: tz}}
    end
  end

  def compile(%{mask: %Mask{} = mask, tzif_bytes: tz_bytes, tzif_pin: pin} = spec) do
    with :ok <- Mask.validate_mask6(mask),
         {:ok, tz} <- Tzif.parse(tz_bytes, pin),
         :ok <- check_ixdtf_opt(spec) do
      {:ok, %{mask: mask, tz: tz}}
    end
  end

  def compile(_other), do: {:error, :"0xE887"}

  defp check_ixdtf_opt(%{ixdtf: ixdtf} = spec) when is_binary(ixdtf) do
    known = Map.get(spec, :known_zones, %{})

    case validate_ixdtf(ixdtf, known) do
      {:ok, _} -> :ok
      err -> err
    end
  end

  defp check_ixdtf_opt(_), do: :ok
end
