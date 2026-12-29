defmodule AshPPlan.Standing.Cnsa2Allowlist do
  @moduledoc """
  Pure, fail-closed cryptographic algorithm allowlist for standing profiles
  `0x0014` (`cnsa2-nss`) and `0x0015` (extended CNSA 2.0 profile with stateless
  hash-based signatures).

  Performs zero I/O. Any unrecognized profile returns
  `{:error, {:refusal, 0xE820, :unknown_profile}}`. Any algorithm not explicitly
  present in the target profile allowlist returns
  `{:error, {:refusal, 0xE820, :algorithm_not_in_cnsa2_allowlist}}`.
  """

  @refusal_code 0xE820
  @profile_cnsa2_nss 0x0014
  @profile_cnsa2_ext 0x0015

  @cnsa2_0x0014_algorithms [
    "sha-512",
    "aes-256-gcm",
    "aes-256-gmac",
    "hkdf-sha-512",
    "ml-kem-1024",
    "ml-dsa-87",
    "lms",
    "xmss"
  ]

  @cnsa2_0x0015_extra_algorithms [
    "slh-dsa",
    "slh-dsa-sha2-256f"
  ]

  @cnsa2_0x0014_set MapSet.new(@cnsa2_0x0014_algorithms)
  @cnsa2_0x0015_set MapSet.new(@cnsa2_0x0014_algorithms ++ @cnsa2_0x0015_extra_algorithms)

  @type profile :: 0x0014 | 0x0015
  @type refusal_reason :: :algorithm_not_in_cnsa2_allowlist | :unknown_profile
  @type admission_result :: :ok | {:error, {:refusal, 0xE820, refusal_reason()}}

  @doc """
  Returns the refusal code used by this allowlist (`0xE820`).
  """
  @spec refusal_code() :: 0xE820
  def refusal_code, do: @refusal_code

  @doc """
  Returns the strict allowlist for the given profile code.
  """
  @spec allowed_algorithms(term()) ::
          {:ok, MapSet.t(String.t())} | {:error, {:refusal, 0xE820, :unknown_profile}}
  def allowed_algorithms(@profile_cnsa2_nss), do: {:ok, @cnsa2_0x0014_set}
  def allowed_algorithms(@profile_cnsa2_ext), do: {:ok, @cnsa2_0x0015_set}
  def allowed_algorithms(_unknown), do: {:error, {:refusal, @refusal_code, :unknown_profile}}

  @doc """
  Admits a cryptographic algorithm identifier against a standing profile code.

  Accepts profile `0x0014` or `0x0015`. Algorithm matching is case-insensitive
  for binary identifiers and strictly exact (no prefix/substring or whitespace
  coercion). Non-binary algorithm inputs are rejected fail-closed.
  """
  @spec admit_algorithm(term(), term()) :: admission_result()
  def admit_algorithm(profile, algorithm) do
    case allowed_algorithms(profile) do
      {:ok, allowlist} ->
        if is_binary(algorithm) and MapSet.member?(allowlist, String.downcase(algorithm, :ascii)) do
          :ok
        else
          {:error, {:refusal, @refusal_code, :algorithm_not_in_cnsa2_allowlist}}
        end

      {:error, _} = err ->
        err
    end
  end
end
