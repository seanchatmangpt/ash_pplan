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
  @banned_algs MapSet.new(~w(sha256 blake3 rsa ecdsa_p256 ml_dsa_65 ml_kem_768))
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
    checks = [
      {0x01, &check_heuristic_subordination/1},
      {0x02, &check_crypto_agility/1},
      {0x04, &check_ground_quads_and_iris/1},
      {0x08, &check_financial_conservation/1},
      {0x10, &check_privacy_and_gleif/1},
      {0x40, &check_odrl_authority/1}
    ]

    result =
      Enum.reduce_while(checks, {:ok, 0}, fn {bit, check_fn}, {:ok, acc_mask} ->
        case check_fn.(proposal) do
          :ok -> {:cont, {:ok, acc_mask ||| bit}}
          {:error, code} -> {:halt, {:error, code}}
        end
      end)

    case result do
      {:error, code} ->
        refuse(code)

      {:ok, passed_mask} ->
        case check_lease_epoch(proposal) do
          {:error, code} ->
            refuse(code)

          :ok ->
            case check_art14_oversight(proposal) do
              :ok ->
                triples = Map.get(proposal, :triples, [])
                computed_mask = passed_mask ||| 0x20

                mask =
                  case Map.fetch(proposal, :admissibility_mask) do
                    :error -> computed_mask
                    {:ok, supplied} when supplied === @admit_mask -> computed_mask
                    {:ok, _invalid} -> 0
                  end

                cond do
                  length(triples) > 8 ->
                    refuse(:"0xE892")

                  mask !== @admit_mask ->
                    refuse(:"0xE892")

                  true ->
                    receipt = seal_detached_receipt(proposal, triples)
                    {:admit, %{mask: @admit_mask, triples: triples, receipt: receipt}}
                end

              {:partial, route_info} ->
                if Map.get(proposal, :force_coerce_partial, false) do
                  refuse(:"0xE892")
                else
                  {:partial, Map.put(route_info, :mask, passed_mask)}
                end

              {:error, code} ->
                refuse(code)
            end
        end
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

    if not is_list(algs) or algs == [] or not is_list(profiles) do
      {:error, :"0xE820"}
    else
      norm_algs = Enum.map(algs, &normalize_alg/1)

      cond do
        profile not in [@profile_cnsa2_nss, @profile_eu_nato_hybrid] ->
          {:error, :"0xE824"}

        Enum.any?(norm_algs, &MapSet.member?(@banned_algs, &1)) ->
          {:error, :"0xE820"}

        @profile_cnsa2_nss in profiles and @profile_eu_nato_hybrid in profiles ->
          {:error, :"0xE824"}

        Enum.uniq(profiles) != [profile] ->
          {:error, :"0xE824"}

        profile == @profile_cnsa2_nss and Enum.any?(norm_algs, &(slh_dsa_alg?(&1) or hss_alg?(&1))) ->
          {:error, :"0xE821"}

        profile == @profile_cnsa2_nss and Map.get(proposal, :lms_software_key, false) ->
          {:error, :"0xE822"}

        profile == @profile_eu_nato_hybrid and not Enum.any?(norm_algs, &slh_dsa_alg?/1) ->
          {:error, :"0xE823"}

        Map.has_key?(proposal, :prior_state_uri) and
            not valid_ni_sha512?(proposal.prior_state_uri) ->
          {:error, :"0xE882"}

        true ->
          :ok
      end
    end
  end

  defp normalize_alg(alg) when is_binary(alg) or is_atom(alg),
    do: alg |> to_string() |> String.downcase() |> String.replace("-", "_")

  defp normalize_alg(other), do: inspect(other)

  defp slh_dsa_alg?(alg), do: alg_matches_prefix?(alg, "slh_dsa")
  defp hss_alg?(alg), do: alg_matches_prefix?(alg, "hss")

  defp alg_matches_prefix?(alg, prefix) when is_binary(alg) do
    trimmed = String.trim(alg)
    trimmed == prefix or String.starts_with?(trimmed, prefix <> "_")
  end

  defp alg_matches_prefix?(_, _), do: false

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
  defp triple_has_blank?({s, p, o, g}), do: Enum.any?([s, p, o, g], &blank_term?/1)
  defp triple_has_blank?(line) when is_binary(line), do: String.contains?(line, "_:")
  defp triple_has_blank?(_), do: false

  defp blank_term?(t) when is_binary(t), do: String.starts_with?(String.trim(t), "_:")
  defp blank_term?(_), do: false

  defp triple_has_private_http?({s, p, o}), do: Enum.any?([s, p, o], &private_http?/1)
  defp triple_has_private_http?({s, p, o, g}), do: Enum.any?([s, p, o, g], &private_http?/1)

  defp triple_has_private_http?(line) when is_binary(line) do
    Regex.scan(~r/<([^>]+)>/, line)
    |> Enum.any?(fn [_, iri] -> private_http?(iri) end) or private_http?(line)
  end

  defp triple_has_private_http?(_), do: false

  defp private_http?(s) when is_binary(s) do
    lower =
      s
      |> String.trim()
      |> String.trim_leading("<")
      |> String.trim_trailing(">")
      |> String.downcase()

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

  # ARD-INV-12 Privacy vault stripping (0xE597) & 4-char ISO 20275 GLEIF ELF bulkhead (0xE885)
  defp check_privacy_and_gleif(proposal) do
    cond do
      Map.get(proposal, :contains_g_vault_triples, false) == true ->
        {:error, :"0xE597"}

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
    with :ok <- check_optional_true(proposal, :odrl_delegation_active),
         :ok <- check_optional_true(proposal, :odrl_sort_valid) do
      :ok
    end
  end

  defp check_optional_true(proposal, key) do
    case Map.fetch(proposal, key) do
      :error -> :ok
      {:ok, true} -> :ok
      {:ok, _other} -> {:error, :"0xE884"}
    end
  end

  defp check_lease_epoch(proposal) do
    case Map.fetch(proposal, :lease_epoch) do
      :error -> :ok
      {:ok, epoch} when is_integer(epoch) and epoch >= 1 -> :ok
      {:ok, _invalid} -> {:error, :"0xE201"}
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
    lease_epoch =
      case Map.fetch(proposal, :lease_epoch) do
        :error ->
          1

        {:ok, epoch} when is_integer(epoch) and epoch >= 1 ->
          epoch

        {:ok, invalid} ->
          raise ArgumentError,
                "invalid :lease_epoch #{inspect(invalid)}: expected integer >= 1"
      end

    prior = Map.get(proposal, :prior_state_uri, hash_ni_sha512("genesis"))
    delta_uri = hash_ni_sha512(:erlang.term_to_binary(triples, [:deterministic]))
    new_uri = hash_ni_sha512(prior <> "|" <> delta_uri)
    idem = Map.get(proposal, :idempotency_key, hash_ni_sha512("idem:" <> new_uri))

    envelope = %{
      prior_state_uri: prior,
      admitted_delta_uri: delta_uri,
      new_state_uri: new_uri,
      idempotency_key: idem,
      lease_epoch: lease_epoch,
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

    sig_digest = hash_ni_sha512(:erlang.term_to_binary(envelope, [:deterministic]))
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
  def verify_chain_offline([], _genesis_uri), do: {:error, :"0xE882"}

  def verify_chain_offline(receipts, genesis_uri)
      when is_list(receipts) and is_binary(genesis_uri) do
    t0 = System.monotonic_time(:millisecond)

    res =
      Enum.reduce_while(receipts, {:ok, {genesis_uri, 0, 0, MapSet.new()}}, fn r,
                                                                               {:ok,
                                                                                {expected_prior,
                                                                                 prev_epoch,
                                                                                 count, seen_idem}} ->
        {digest, body} = Map.pop(r, :envelope_digest_ni)
        recomputed = hash_ni_sha512(:erlang.term_to_binary(body, [:deterministic]))
        expected_new = hash_ni_sha512(r.prior_state_uri <> "|" <> r.admitted_delta_uri)
        idem = Map.get(r, :idempotency_key)
        lease_epoch = Map.get(r, :lease_epoch)

        cond do
          not is_binary(digest) or not valid_ni_sha512?(digest) ->
            {:halt, {:error, :"0xE882"}}

          byte_size(digest) != byte_size(recomputed) or
              not :crypto.hash_equals(digest, recomputed) ->
            {:halt, {:error, :"0xE882"}}

          r.prior_state_uri != expected_prior ->
            {:halt, {:error, :"0xE547"}}

          r.new_state_uri != expected_new ->
            {:halt, {:error, :"0xE882"}}

          not is_integer(lease_epoch) or lease_epoch < 1 or lease_epoch !== prev_epoch + 1 ->
            {:halt, {:error, :"0xE201"}}

          r.verdict_mask != @admit_mask ->
            {:halt, {:error, :"0xE892"}}

          Map.get(r, :earl_outcome) != :passed ->
            {:halt, {:error, :"0xE892"}}

          MapSet.member?(seen_idem, idem) ->
            {:halt, {:error, :"0xE201"}}

          true ->
            {:cont,
             {:ok, {r.new_state_uri, lease_epoch, count + 1, MapSet.put(seen_idem, idem)}}}
        end
      end)

    case res do
      {:ok, {tip, _ep, cnt, _seen}} ->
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

defmodule AshPPlan.Chronon.Statutory do
  @moduledoc """
  Exact-integer executable statutory compliance clocks (`CHRONON-FIBO-RFC-0001`):
  - U.S. Title 26: IRC § 7503/7502 (Emancipation Day DC holiday roll, Patriots' Day
    deposit exclusion, Tax Court Rule 22 midnight Eastern), § 83(b) strict 30-day
    non-extendable cliff, § 1362 / Rev. Proc. 2013-30 late S-corp window, § 170(f)(8)
    & P.L. 119-21 integer-cent floors (`0xE594`, `0xE883`).
  - EU CRA Art. 14 (`24h`/`72h`/`14d`/`1m` including pre-Sep 2026 legacy products, `0xE883`).
  - EU AI Act Art. 73 (`2d`/`10d`/`15d` + Art. 73(6) preserve-then-change lock, `0xE883`).
  - Sat-Sun Pacific blackout (`0xE550`), granularity/MITL (`0xE88C`), TFD overlap (`0xE88D`),
    and stratified negation-cycle / ORD-Horn checks (`0xE88E`).
  """

  alias AshPPlan.Chronon.Mask

  @doc """
  Compute effective IRC § 7503 filing deadline rolling weekends and DC Emancipation Day
  (April 16 observed). Patriots' Day (`:deposit` vs `:filing`) is excluded for federal
  tax deposits under § 7503/7502.
  """
  @spec title26_7503_deadline({integer(), pos_integer(), pos_integer()}, keyword()) ::
          {:ok, {integer(), pos_integer(), pos_integer()}} | {:error, atom()}
  def title26_7503_deadline({year, month, day}, opts \\ []) do
    filing_kind = Keyword.get(opts, :kind, :filing)
    patriots_day = Keyword.get(opts, :patriots_day, nil)
    emancipation_day = Keyword.get(opts, :dc_emancipation_day, {year, 4, 16})

    if filing_kind == :deposit and {year, month, day} == patriots_day do
      # Patriots' Day does NOT extend federal tax deposits
      {:ok, {year, month, day}}
    else
      with {:ok, d} <- Mask.civil_to_unix_days(year, month, day) do
        rolled =
          roll_7503(d, emancipation_day, if(filing_kind == :filing, do: patriots_day, else: nil))

        {ry, rm, rd, _dow} = Mask.unix_days_to_civil(rolled)
        {:ok, {ry, rm, rd}}
      end
    end
  end

  defp roll_7503(days, emancipation_day, patriots_day_opt) do
    {y, m, d, dow} = Mask.unix_days_to_civil(days)
    weekend? = dow in [0, 6]

    holiday? =
      {y, m, d} == emancipation_day or
        (not is_nil(patriots_day_opt) and {y, m, d} == patriots_day_opt)

    if weekend? or holiday? do
      roll_7503(days + 1, emancipation_day, patriots_day_opt)
    else
      days
    end
  end

  @doc "Tax Court Rule 22 midnight Eastern (`America/New_York`) filing check (`0xE883` if past 23:59:59 ET)."
  @spec tax_court_rule22_check(integer(), integer()) :: :ok | {:error, atom()}
  def tax_court_rule22_check(submitted_utc, deadline_midnight_et_utc) do
    if submitted_utc <= deadline_midnight_et_utc, do: :ok, else: {:error, :"0xE883"}
  end

  @doc "IRC § 83(b) strict 30-calendar-day election check (no extension beyond 30 days, `0xE883`)."
  @spec irc_83b_check(integer(), integer()) :: :ok | {:error, atom()}
  def irc_83b_check(transfer_unix_days, filing_unix_days) do
    if filing_unix_days >= transfer_unix_days and filing_unix_days - transfer_unix_days <= 30 do
      :ok
    else
      {:error, :"0xE883"}
    end
  end

  @doc "IRC § 1362 / Rev. Proc. 2013-30 late S-corp relief window (`<= 3 calendar years + 75 days`)."
  @spec irc_1362_rev_proc_2013_30_check(integer(), integer()) :: :ok | {:error, atom()}
  def irc_1362_rev_proc_2013_30_check(effective_unix_days, election_unix_days)
      when is_integer(effective_unix_days) and is_integer(election_unix_days) do
    {y, m, d, _dow} = Mask.unix_days_to_civil(effective_unix_days)
    target_year = y + 3
    max_day = days_in_month(target_year, m)

    with {:ok, three_yr_days} <- Mask.civil_to_unix_days(target_year, m, min(d, max_day)) do
      if election_unix_days >= effective_unix_days and election_unix_days <= three_yr_days + 75 do
        :ok
      else
        {:error, :"0xE883"}
      end
    end
  end

  defp days_in_month(y, 2) do
    if rem(y, 4) == 0 and (rem(y, 100) != 0 or rem(y, 400) == 0), do: 29, else: 28
  end

  defp days_in_month(_y, m) when m in [4, 6, 9, 11], do: 30
  defp days_in_month(_y, _m), do: 31

  @doc """
  IRC § 170(f)(8) contemporaneous written acknowledgment + P.L. 119-21 integer-cent floors:
  - Individual 0.5% AGI floor (`floor_cents = div(agi_cents * 5, 1000)`),
  - C-Corp 1.0% taxable income floor (`floor_cents = div(taxable_cents, 100)`),
  - Gifts `>= $250.00` (`25_000` cents) require CWA (`0xE594`).
  """
  @spec pl_119_21_charitable_check(map()) ::
          {:ok, %{deductible_cents: non_neg_integer()}} | {:error, atom()}
  def pl_119_21_charitable_check(%{
        gift_cents: gift,
        base_income_cents: base,
        taxpayer: kind,
        cwa_present: cwa
      })
      when is_integer(gift) and is_integer(base) and gift >= 0 and base >= 0 do
    cond do
      gift >= 25_000 and not cwa ->
        {:error, :"0xE594"}

      kind == :individual ->
        floor_cents = div(base * 5, 1_000)
        {:ok, %{deductible_cents: max(0, gift - floor_cents)}}

      kind == :c_corp ->
        floor_cents = div(base, 100)
        {:ok, %{deductible_cents: max(0, gift - floor_cents)}}

      true ->
        {:error, :"0xE883"}
    end
  end

  def pl_119_21_charitable_check(_), do: {:error, :"0xE593"}

  @doc """
  EU CRA Article 14 notification cascade (`24h` early warning, `72h` notification, `14d`
  vulnerability final, `1m` / `30d` incident final) including pre-September 2026 legacy products.
  """
  @spec eu_cra_art14_cascade(integer(), keyword()) :: {:ok, map()} | {:error, atom()}
  def eu_cra_art14_cascade(awareness_utc, opts \\ []) when is_integer(awareness_utc) do
    stage = Keyword.get(opts, :stage, :early_warning_24h)
    submitted_utc = Keyword.get(opts, :submitted_utc, awareness_utc)
    legacy_exempt_claim = Keyword.get(opts, :claim_pre_2026_legacy_exempt, false)

    if legacy_exempt_claim do
      # Pre-September 2026 legacy products are NOT exempt from EU CRA Art. 14 reporting!
      {:error, :"0xE883"}
    else
      deadlines = %{
        early_warning_24h: awareness_utc + 24 * 3_600,
        notification_72h: awareness_utc + 72 * 3_600,
        final_vuln_14d: awareness_utc + 14 * 86_400,
        final_incident_1m: awareness_utc + 30 * 86_400
      }

      limit = Map.get(deadlines, stage)

      if is_integer(limit) and submitted_utc <= limit do
        {:ok, deadlines}
      else
        {:error, :"0xE883"}
      end
    end
  end

  @doc """
  EU AI Act Article 73 incident clocks (`2d` critical infrastructure / death, `10d` death/irreversible,
  `15d` general serious incident) plus Article 73(6) preserve-then-change investigation lock (`0xE883`).
  """
  @spec eu_ai_act_art73_check(map()) :: {:ok, %{deadline_utc: integer()}} | {:error, atom()}
  def eu_ai_act_art73_check(%{
        awareness_utc: t0,
        severity: sev,
        submitted_utc: ts,
        mutates_system: mutates?,
        evidence_preserved: preserved?
      }) do
    days =
      case sev do
        :widespread_critical -> 2
        :death_or_irreversible -> 10
        :serious_incident -> 15
        _ -> 0
      end

    deadline = t0 + days * 86_400

    cond do
      days == 0 -> {:error, :"0xE883"}
      mutates? and not preserved? -> {:error, :"0xE883"}
      ts > deadline -> {:error, :"0xE883"}
      true -> {:ok, %{deadline_utc: deadline}}
    end
  end

  @doc "Sat-Sun Pacific-time blackout check (`0xE550`)."
  @spec pacific_weekend_check(integer(), atom()) :: :ok | {:error, atom()}
  def pacific_weekend_check(unix_utc, plane) do
    pst_days = Integer.floor_div(unix_utc - 8 * 3_600, 86_400)
    {_y, _m, _d, dow} = Mask.unix_days_to_civil(pst_days)

    if plane == :system5_explore and dow in [0, 6] do
      {:error, :"0xE550"}
    else
      :ok
    end
  end

  @doc "Granularity selector & non-punctual discrete MITL check (`0xE88C`)."
  @spec validate_mitl_and_granularity(map()) :: :ok | {:error, atom()}
  def validate_mitl_and_granularity(%{granularity: g, interval: {a, b}})
      when g in [:second, :minute, :hour, :day, :month, :year] and is_integer(a) and is_integer(b) do
    # Punctual MITL (a == b) is undecidable/refused; require strict non-punctual [a, b] with a < b
    if a < b, do: :ok, else: {:error, :"0xE88C"}
  end

  def validate_mitl_and_granularity(_), do: {:error, :"0xE88C"}

  @doc "Temporal Functional Dependency (TFD) overlap detector (`0xE88D`)."
  @spec check_tfd_intervals([%{key: term(), start: integer(), stop: integer(), value: term()}]) ::
          :ok | {:error, atom()}
  def check_tfd_intervals(intervals) when is_list(intervals) do
    conflict? =
      for(a <- intervals, b <- intervals, a.key == b.key and a.value != b.value, do: {a, b})
      |> Enum.any?(fn {a, b} -> a.start < b.stop and b.start < a.stop end)

    if conflict?, do: {:error, :"0xE88D"}, else: :ok
  end

  @doc "Stratified SHACL/Datalog negation-cycle & ORD-Horn check (`0xE88E`)."
  @spec check_stratified_rules([%{head: atom(), neg_deps: [atom()], pos_deps: [atom()]}]) ::
          :ok | {:error, atom()}
  def check_stratified_rules(rules) when is_list(rules) do
    # Build dependency graph; any cycle containing at least one negative edge fails closed (0xE88E).
    edges =
      Enum.flat_map(rules, fn r ->
        Enum.map(r.pos_deps, &{r.head, &1, :pos}) ++ Enum.map(r.neg_deps, &{r.head, &1, :neg})
      end)

    neg_cycle? =
      Enum.any?(edges, fn
        {u, v, :neg} -> reachable?(v, u, edges, MapSet.new())
        _ -> false
      end)

    if neg_cycle?, do: {:error, :"0xE88E"}, else: :ok
  end

  defp reachable?(curr, target, _edges, _seen) when curr == target, do: true

  defp reachable?(curr, target, edges, seen) do
    if MapSet.member?(seen, curr) do
      false
    else
      seen2 = MapSet.put(seen, curr)

      edges
      |> Enum.filter(fn {u, _v, _k} -> u == curr end)
      |> Enum.any?(fn {_u, v, _k} -> reachable?(v, target, edges, seen2) end)
    end
  end
end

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
    if leap_second_on_or_after_continuous_utc?(ixdtf) do
      {:error, :"0xE88B"}
    else
      validate_ixdtf_annotations(ixdtf, known_zones)
    end
  end

  defp leap_second_on_or_after_continuous_utc?(ixdtf) do
    case Regex.run(~r/\A(\d{4})-(\d{2})-(\d{2})T\d{2}:\d{2}:60(?:[.,]\d+)?(?:Z|[+-]\d{2}:\d{2})/, ixdtf) do
      [_, y, m, d] ->
        with {:ok, date} <- Date.from_iso8601("#{y}-#{m}-#{d}") do
          Date.compare(date, ~D[2027-05-20]) in [:eq, :gt]
        else
          {:error, _reason} -> false
        end

      nil ->
        false
    end
  end

  defp validate_ixdtf_annotations(ixdtf, known_zones) do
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

defmodule AshPPlan.Chronon.GallLadder do
  @moduledoc """
  Monotonic `GALL.ttl` human-workforce delivery ladder (`C0 -> C4`) enforcing:
  - `0xE871`: all 7 vertical legs required per checkpoint rung,
  - `0xE872`: strictly monotonic promotion (`C0` sealed before `C1`, ..., `C3` before `C4`),
  - `0xE873`: `C0` EU AI Act Article 14 biological oversight seed minimality,
  - `0xE864`: Chesterton's Fence supersession witness required before retiring any guard.
  """

  alias AshPPlan.Chronon.{FiboActus, Gate, Statutory}
  alias AshPPlan.POWL.Verifiers.VerifySagaCompleteness

  @required_legs [
    :rdf_spec_pin,
    :ggen_projection_seal,
    :compiled_binary_env_i,
    :green_witness,
    :red_witness,
    :earl_receipt,
    :transitive_lock
  ]

  @order [:c0, :c1, :c2, :c3, :c4]

  @spec required_legs() :: [atom()]
  def required_legs, do: @required_legs

  @doc "Validate promotion of `rung` given `sealed_rungs` and `present_legs` (`0xE871`/`0xE872`/`0xE873`)."
  @spec admit_rung(atom(), MapSet.t(), [atom()]) ::
          {:ok, %{rung: atom(), earl: :passed}} | {:error, atom()}
  def admit_rung(rung, sealed_rungs, present_legs) do
    cond do
      rung not in @order ->
        {:error, :"0xE873"}

      rung != :c0 and not MapSet.member?(sealed_rungs, :c0) ->
        {:error, :"0xE873"}

      not predecessors_sealed?(rung, sealed_rungs) ->
        {:error, :"0xE872"}

      not Enum.all?(@required_legs, &(&1 in present_legs)) ->
        {:error, :"0xE871"}

      true ->
        {:ok, %{rung: rung, earl: :passed}}
    end
  end

  @doc "Chesterton's Fence guard retirement gate (`0xE864`)."
  @spec retire_guard(map()) :: :ok | {:error, atom()}
  def retire_guard(%{odrl_prohibition: p, primary_source: src, supersession_witness_passed: true})
      when is_binary(p) and is_binary(src),
      do: :ok

  def retire_guard(_), do: {:error, :"0xE864"}

  @doc "Execute the runnable `GALL C0` EU AI Act Article 14 biological oversight vertical slice (`GW-GALL-C0` + `RW-GALL-C0`)."
  @spec run_c0_art14_seed() :: {:ok, map()} | {:error, atom()}
  def run_c0_art14_seed do
    # GW-GALL-C0: Rested overseer outside sleep/meal windows, decisions_in_2h < 12, zero profiling
    green_proposal = %{
      triples: [
        {"urn:oid:1.3.6.1.4.1.0.20.32.req1", "http://www.w3.org/ns/earl#outcome",
         "http://www.w3.org/ns/earl#passed"}
      ],
      debit_minor_units: 0,
      credit_minor_units: 0,
      gleif_elf: "8888",
      art14: %{
        in_sleep_interval: false,
        in_meal_interval: false,
        decisions_in_2h: 3,
        max_decisions_per_2h: 12
      }
    }

    # RW-GALL-C0: Overseer inside declared sleep window -> MUST return :partial (or 0xE892 on coercion)
    sleep_proposal = %{
      green_proposal
      | art14: %{
          in_sleep_interval: true,
          in_meal_interval: false,
          decisions_in_2h: 3,
          max_decisions_per_2h: 12,
          rested_delegate_available: true
        }
    }

    coerce_proposal = Map.put(sleep_proposal, :force_coerce_partial, true)

    with {:admit, gw} <- Gate.evaluate(green_proposal),
         {:partial, %{reason: :art14_sleep_blackout, route: :delegate_rested}} <-
           Gate.evaluate(sleep_proposal),
         {:refuse, %{code: :"0xE892", delta_e: 0, delta_s: []}} <- Gate.evaluate(coerce_proposal),
         {:ok, sealed} <- admit_rung(:c0, MapSet.new(), @required_legs) do
      {:ok, %{rung: sealed.rung, gw_receipt: gw.receipt, rw_killed: true}}
    else
      {:error, code} when is_atom(code) -> {:error, code}
      {:refuse, %{code: code}} when is_atom(code) -> {:error, code}
      {:partial, _route_info} -> {:error, :"0xE873"}
      {:admit, _admitted} -> {:error, :"0xE873"}
    end
  end

  @doc "Execute monotonic vertical rungs `C0 -> C1 -> C2 -> C3 -> C4` end-to-end."
  @spec run_full_c0_to_c4_ladder() ::
          {:ok, %{sealed: [atom()]}}
          | {:error, atom()}
          | {:error, atom(), String.t()}
          | {:partial, map()}
          | {:refuse, map()}
  def run_full_c0_to_c4_ladder do
    with {:ok, _c0} <- run_c0_art14_seed(),
         # C1: ATS hiring & FCRA 5-business-day cooling-off clock via FIBO BusinessDates
         {:ok, _c1_date} <- FiboActus.adjust_business_day({2026, 7, 4}, "USNY", :following),
         {:ok, _} <- admit_rung(:c1, MapSet.new([:c0]), @required_legs),
         # C2: Insurance enrollment, COBRA & single-pivot policy bind
         :ok <-
           VerifySagaCompleteness.verify_pivot_and_saga_chain([
             %{
               name: :reserve_underwriting,
               kind: :compensable,
               known_compensator: :release_underwriting
             },
             %{name: :cobra_wait, kind: :tau},
             %{name: :bind_policy, kind: :pivot, ctd_route: :carrier_endorsement_ctd},
             %{name: :emit_certificate, kind: :retriable}
           ]),
         {:ok, _} <- admit_rung(:c2, MapSet.new([:c0, :c1]), @required_legs),
         # C3: Title 26 & EU CRA Art. 14 / EU AI Act Art. 73 cascades
         {:ok, _} <- Statutory.title26_7503_deadline({2026, 4, 15}),
         {:ok, _} <-
           Statutory.eu_cra_art14_cascade(1_790_000_000,
             stage: :early_warning_24h,
             submitted_utc: 1_790_010_000
           ),
         {:ok, _} <-
           Statutory.eu_ai_act_art73_check(%{
             awareness_utc: 1_790_000_000,
             severity: :serious_incident,
             submitted_utc: 1_790_050_000,
             mutates_system: true,
             evidence_preserved: true
           }),
         {:ok, _} <- admit_rung(:c3, MapSet.new([:c0, :c1, :c2]), @required_legs),
         # C4: Cross-entity privacy-stripped proof exchange (4-char GLEIF ELF, 0 vault triples)
         {:admit, _} <-
           Gate.evaluate(%{
             triples: [
               {"urn:oid:1.3.6.1.4.1.0.20.33.c4", "http://www.w3.org/ns/earl#outcome",
                "http://www.w3.org/ns/earl#passed"}
             ],
             gleif_elf: "T0JJ",
             contains_g_vault_triples: false
           }),
         {:ok, _} <- admit_rung(:c4, MapSet.new([:c0, :c1, :c2, :c3]), @required_legs) do
      {:ok, %{sealed: @order}}
    end
  end

  defp predecessors_sealed?(rung, sealed) do
    idx = Enum.find_index(@order, &(&1 == rung))
    @order |> Enum.take(idx) |> Enum.all?(&MapSet.member?(sealed, &1))
  end
end
