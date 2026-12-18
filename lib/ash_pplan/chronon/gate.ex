defmodule AshPPlan.Chronon.Gate do
  @moduledoc """
  Blocking three-valued Kappa Gate `kappa(tau) in {:admit, :refuse, :partial}` over the
  7-bit admissibility mask (`0x7F`), `CONSTRUCT8` (`<= 8` ground N-Quads), execution-time
  sort-stratified ODRL 2.2 + EU AI Act Article 14 non-profiling biological oversight,
  PQC2 cryptographic agility (`20.1` vs `20.2`), non-custodial integer-cent conservation,
  and offline air-gapped detached receipt replay.
  """

  import Bitwise

  @admit_mask 0x7F
  @profile_cnsa2_nss "urn:oid:1.3.6.1.4.1.0.20.1"
  @profile_eu_nato_hybrid "urn:oid:1.3.6.1.4.1.0.20.2"
  @banned_algs MapSet.new(~w(sha256 sha384 blake3 rsa ecdsa_p256 ml_dsa_65 ml_kem_768))
  @allowed_public_http [
    "http://www.w3.org/",
    "http://purl.org/net/p-plan#",
    "http://qudt.org/",
    "http://spdx.org/",
    "http://open-services.net/"
  ]

  @doc "Validate an 86-character unpadded Base64url `ni:///sha-512;` URI (`0xE882`)."
  @spec valid_ni_sha512?(term()) :: boolean()
  def valid_ni_sha512?("ni:///sha-512;" <> b64) when byte_size(b64) == 86 do
    Regex.match?(~r/\A[A-Za-z0-9_-]{86}\z/, b64)
  end

  def valid_ni_sha512?(_), do: false

  @spec hash_ni_sha512(binary()) :: String.t()
  def hash_ni_sha512(bytes) when is_binary(bytes) do
    "ni:///sha-512;" <> Base.url_encode64(:crypto.hash(:sha512, bytes), padding: false)
  end

  @doc """
  Evaluate a transition proposal through all 7 admissibility checks (`0x7F`).
  Returns:
  - `{:admit, %{mask: 0x7F, triples: [...], receipt: map()}}`
  - `{:partial, %{reason: atom(), mask: integer(), route: :suspend_to_waking | :delegate_rested}}`
  - `{:refuse, %{code: atom(), delta_e: 0, delta_s: []}}`
  """
  @spec evaluate(map()) :: {:admit, map()} | {:partial, map()} | {:refuse, map()}
  def evaluate(proposal) when is_map(proposal) do
    with :ok <- check_heuristic_subordination(proposal),
         :ok <- check_crypto_agility(proposal),
         :ok <- check_ground_quads_and_iris(proposal),
         :ok <- check_financial_conservation(proposal),
         :ok <- check_privacy_and_gleif(proposal),
         :ok <- check_odrl_authority(proposal) do
      case check_art14_oversight(proposal) do
        :ok ->
          triples = Map.get(proposal, :triples, [])
          mask = Map.get(proposal, :admissibility_mask, @admit_mask)

          cond do
            length(triples) > 8 ->
              refuse(:"0xE892")

            mask != @admit_mask ->
              refuse(:"0xE892")

            true ->
              receipt = seal_detached_receipt(proposal, triples)
              {:admit, %{mask: @admit_mask, triples: triples, receipt: receipt}}
          end

        {:partial, route_info} ->
          if Map.get(proposal, :force_coerce_partial, false) do
            refuse(:"0xE892")
          else
            {:partial, Map.put(route_info, :mask, @admit_mask &&& bnot(0x20))}
          end

        {:error, code} ->
          refuse(code)
      end
    else
      {:error, code} -> refuse(code)
    end
  end

  defp refuse(code), do: {:refuse, %{code: code, delta_e: 0, delta_s: []}}

  # K-P09 downward-only subordination (0xE620)
  defp check_heuristic_subordination(%{source_plane: :heuristic, requests_upward_commit: true}),
    do: {:error, :"0xE620"}

  defp check_heuristic_subordination(%{earl_outcome: outcome}) when outcome != :passed,
    do: {:error, :"0xE620"}

  defp check_heuristic_subordination(_), do: :ok

  # ARD-INV-13 PQC2 Cryptographic Agility & Profile Exclusivity (0xE820..0xE824)
  defp check_crypto_agility(proposal) do
    algs = Map.get(proposal, :algorithms, ["sha512", "ml_dsa_87"])
    profile = Map.get(proposal, :crypto_profile_oid, @profile_cnsa2_nss)
    profiles = Map.get(proposal, :crypto_profiles, [profile])

    cond do
      Enum.any?(algs, &MapSet.member?(@banned_algs, String.downcase(to_string(&1)))) ->
        {:error, :"0xE820"}

      @profile_cnsa2_nss in profiles and @profile_eu_nato_hybrid in profiles ->
        {:error, :"0xE824"}

      profile == @profile_cnsa2_nss and
          Enum.any?(algs, &(String.downcase(to_string(&1)) in ["slh_dsa", "hss"])) ->
        {:error, :"0xE821"}

      profile == @profile_cnsa2_nss and Map.get(proposal, :lms_software_key, false) ->
        {:error, :"0xE822"}

      profile == @profile_eu_nato_hybrid and
          "slh_dsa" not in Enum.map(algs, &String.downcase(to_string(&1))) ->
        {:error, :"0xE823"}

      Map.has_key?(proposal, :prior_state_uri) and not valid_ni_sha512?(proposal.prior_state_uri) ->
        {:error, :"0xE882"}

      true ->
        :ok
    end
  end

  # ARD-INV-01 Ground N-Quads, zero blank nodes (0xE880), zero private HTTP IRIs (0xE881)
  defp check_ground_quads_and_iris(proposal) do
    triples = Map.get(proposal, :triples, [])

    cond do
      Map.get(proposal, :dcat_enabled, false) == true ->
        {:error, :"0xE881"}

      Enum.any?(triples, &triple_has_blank?/1) ->
        {:error, :"0xE880"}

      Enum.any?(triples, &triple_has_private_http?/1) ->
        {:error, :"0xE881"}

      true ->
        :ok
    end
  end

  defp triple_has_blank?({s, p, o}), do: Enum.any?([s, p, o], &blank_term?/1)
  defp triple_has_blank?(line) when is_binary(line), do: String.contains?(line, "_:")
  defp triple_has_blank?(_), do: false

  defp blank_term?(t) when is_binary(t), do: String.starts_with?(String.trim(t), "_:")
  defp blank_term?(_), do: false

  defp triple_has_private_http?({s, p, o}), do: Enum.any?([s, p, o], &private_http?/1)
  defp triple_has_private_http?(line) when is_binary(line), do: private_http?(line)
  defp triple_has_private_http?(_), do: false

  defp private_http?(s) when is_binary(s) do
    lower = String.downcase(s)

    cond do
      String.contains?(lower, "http://www.w3.org/ns/dcat") ->
        true

      String.starts_with?(lower, "http://") ->
        not Enum.any?(@allowed_public_http, &String.starts_with?(lower, &1))

      String.starts_with?(lower, "https://") ->
        not String.starts_with?(lower, "https://spdx.org/rdf/3.0.1/terms/")

      true ->
        false
    end
  end

  defp private_http?(_), do: false

  # ARD-INV-11 Non-custodial separation (0xE592) & exact integer-cent conservation (0xE593)
  defp check_financial_conservation(proposal) do
    debit = Map.get(proposal, :debit_minor_units, 0)
    credit = Map.get(proposal, :credit_minor_units, 0)
    custodian = Map.get(proposal, :custodian_kind, :external_bank)

    cond do
      custodian in [:software_agent, "SoftwareAgent", "prov:SoftwareAgent"] ->
        {:error, :"0xE592"}

      is_float(debit) or is_float(credit) ->
        {:error, :"0xE593"}

      not is_integer(debit) or not is_integer(credit) or debit != credit ->
        {:error, :"0xE593"}

      true ->
        :ok
    end
  end

  # ARD-INV-12 Privacy vault stripping (0xE549) & 4-char ISO 20275 GLEIF ELF bulkhead (0xE885)
  defp check_privacy_and_gleif(proposal) do
    cond do
      Map.get(proposal, :contains_g_vault_triples, false) == true ->
        {:error, :"0xE549"}

      Map.has_key?(proposal, :gleif_elf) and
          not (is_binary(proposal.gleif_elf) and
                   Regex.match?(~r/\A[A-Z0-9]{4}\z/, proposal.gleif_elf)) ->
        {:error, :"0xE885"}

      true ->
        :ok
    end
  end

  # ARD-INV-10 Execution-time sort-stratified ODRL 2.2 authority check (0xE884)
  defp check_odrl_authority(proposal) do
    cond do
      Map.get(proposal, :odrl_delegation_active, true) == false ->
        {:error, :"0xE884"}

      Map.get(proposal, :odrl_sort_valid, true) == false ->
        {:error, :"0xE884"}

      true ->
        :ok
    end
  end

  # ARD-INV-10 EU AI Act Article 14 non-profiling biological oversight
  defp check_art14_oversight(proposal) do
    art14 = Map.get(proposal, :art14, %{})

    cond do
      Map.get(art14, :behavioral_profiling_attrs, []) != [] ->
        {:error, :"0xE884"}

      Map.get(art14, :in_sleep_interval, false) ->
        route =
          if Map.get(art14, :rested_delegate_available, false),
            do: :delegate_rested,
            else: :suspend_to_waking

        {:partial, %{reason: :art14_sleep_blackout, route: route}}

      Map.get(art14, :in_meal_interval, false) ->
        route =
          if Map.get(art14, :rested_delegate_available, false),
            do: :delegate_rested,
            else: :suspend_to_waking

        {:partial, %{reason: :art14_meal_blackout, route: route}}

      Map.get(art14, :decisions_in_2h, 0) >= Map.get(art14, :max_decisions_per_2h, 12) ->
        route =
          if Map.get(art14, :rested_delegate_available, false),
            do: :delegate_rested,
            else: :suspend_to_waking

        {:partial, %{reason: :art14_cognitive_2h_cap, route: route}}

      true ->
        :ok
    end
  end

  @doc "Seal a detached `768B PccfV2` / `saga-receipt-envelope` receipt (`SHA-512-CHAIN-PHASE0`)."
  @spec seal_detached_receipt(map(), list()) :: map()
  def seal_detached_receipt(proposal, triples) do
    prior = Map.get(proposal, :prior_state_uri, hash_ni_sha512("genesis"))
    delta_uri = hash_ni_sha512(:erlang.term_to_binary(triples))
    new_uri = hash_ni_sha512(prior <> "|" <> delta_uri)
    idem = Map.get(proposal, :idempotency_key, hash_ni_sha512("idem:" <> new_uri))

    envelope = %{
      prior_state_uri: prior,
      admitted_delta_uri: delta_uri,
      new_state_uri: new_uri,
      idempotency_key: idem,
      lease_epoch: Map.get(proposal, :lease_epoch, 1),
      lease_nonce: Map.get(proposal, :lease_nonce, :binary.copy(<<1>>, 32)),
      proper_time_ns: Map.get(proposal, :proper_time_ns, 0),
      tzdb_pin_uri:
        Map.get(
          proposal,
          :tzdb_pin_uri,
          "ni:///sha-512;MM2UD6Szu62D38j6FQgmihbbXvFA11tlnozrZ-nqU_jKZsVRSH9JrOtlaoTPn4kTnEL4xem6oOTWDvSsvQeAHw"
        ),
      receipt_kind: Map.get(proposal, :receipt_kind, "FORWARD"),
      verdict_mask: @admit_mask,
      earl_outcome: :passed,
      crypto_profile_uri: Map.get(proposal, :crypto_profile_oid, @profile_cnsa2_nss),
      seal_mode: "SHA-512-CHAIN-PHASE0",
      pccf_v2_bytes: 768
    }

    sig_digest = hash_ni_sha512(:erlang.term_to_binary(envelope))
    Map.put(envelope, :envelope_digest_ni, sig_digest)
  end

  @doc "Offline air-gapped receipt chain verifier (`< 5.0 s` SLO for annual chain, zero network)."
  @spec verify_chain_offline([map()], String.t()) ::
          {:ok,
           %{
             verified_count: non_neg_integer(),
             elapsed_ms: non_neg_integer(),
             tip_uri: String.t()
           }}
          | {:error, atom()}
  def verify_chain_offline(receipts, genesis_uri)
      when is_list(receipts) and is_binary(genesis_uri) do
    t0 = System.monotonic_time(:millisecond)

    res =
      Enum.reduce_while(receipts, {:ok, {genesis_uri, 0, 0}}, fn r,
                                                                 {:ok,
                                                                  {expected_prior, prev_epoch,
                                                                   count}} ->
        {digest, body} = Map.pop(r, :envelope_digest_ni)
        recomputed = hash_ni_sha512(:erlang.term_to_binary(body))
        expected_new = hash_ni_sha512(r.prior_state_uri <> "|" <> r.admitted_delta_uri)

        cond do
          not valid_ni_sha512?(digest) or digest != recomputed ->
            {:halt, {:error, :"0xE882"}}

          r.prior_state_uri != expected_prior ->
            {:halt, {:error, :"0xE547"}}

          r.new_state_uri != expected_new ->
            {:halt, {:error, :"0xE882"}}

          r.lease_epoch != prev_epoch + 1 ->
            {:halt, {:error, :"0xE546"}}

          r.verdict_mask != @admit_mask ->
            {:halt, {:error, :"0xE892"}}

          true ->
            {:cont, {:ok, {r.new_state_uri, r.lease_epoch, count + 1}}}
        end
      end)

    case res do
      {:ok, {tip, _ep, cnt}} ->
        {:ok,
         %{
           verified_count: cnt,
           elapsed_ms: System.monotonic_time(:millisecond) - t0,
           tip_uri: tip
         }}

      err ->
        err
    end
  end
end
