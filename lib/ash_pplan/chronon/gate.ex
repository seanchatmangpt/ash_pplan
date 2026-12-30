defmodule AshPPlan.Chronon.Gate do
  @moduledoc """
  Blocking three-valued Kappa Gate `kappa(tau) in {:admit, :refuse, :partial}` over the
  wired admissibility mask (`0x5F`; bit `0x20` is RESERVED-UNWIRED), `CONSTRUCT8`
  (`<= 8` ground N-Quads), execution-time sort-stratified ODRL 2.2 + EU AI Act Article 14
  non-profiling biological oversight, PQC2 cryptographic agility (`20.1` vs `20.2`),
  non-custodial integer-cent conservation, and offline air-gapped detached receipt replay.

  Every admissibility input is REQUIRED. A proposal missing any checked key is refused
  with the wire-grammar refusal `0xE101` (`reason: {:missing_input, key}`), never
  defaulted to a passing value.
  """

  import Bitwise

  @admit_mask 0x5F
  @ni_sha512_prefix "ni:///sha-512;"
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
  def valid_ni_sha512?(<<prefix::binary-size(14), b64::binary-size(86)>>)
      when prefix == @ni_sha512_prefix do
    Regex.match?(~r/\A[A-Za-z0-9_-]{86}\z/, b64)
  end

  def valid_ni_sha512?(_), do: false

  @spec hash_ni_sha512(binary()) :: String.t()
  def hash_ni_sha512(bytes) when is_binary(bytes) do
    @ni_sha512_prefix <> Base.url_encode64(:crypto.hash(:sha512, bytes), padding: false)
  end

  @doc """
  Evaluate a transition proposal through every wired admissibility check (`0x5F`; bit
  `0x20` is RESERVED-UNWIRED). All admissibility inputs are required; a missing key is
  refused, never defaulted.
  Returns:
  - `{:admit, %{mask: 0x5F, triples: [...], receipt: map()}}`
  - `{:partial, %{reason: atom(), mask: integer(), route: :suspend_to_waking | :delegate_rested}}`
  - `{:refuse, %{code: atom(), delta_e: 0, delta_s: []}}`
  - `{:refuse, %{code: :"0xE101", reason: {:missing_input, key}, delta_e: 0, delta_s: []}}`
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
                triples = Map.fetch!(proposal, :triples)
                computed_mask = passed_mask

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
                case Map.fetch(proposal, :force_coerce_partial) do
                  {:ok, false} ->
                    {:partial, Map.put(route_info, :mask, passed_mask)}

                  {:ok, _coerce_requested} ->
                    refuse(:"0xE892")

                  :error ->
                    refuse({:missing_input, :force_coerce_partial})
                end

              {:error, code} ->
                refuse(code)
            end
        end
    end
  end

  defp refuse({:missing_input, key}) do
    {:refuse, %{code: :"0xE101", reason: {:missing_input, key}, delta_e: 0, delta_s: []}}
  end

  defp refuse(code), do: {:refuse, %{code: code, delta_e: 0, delta_s: []}}

  # Strict required-input contract: every admissibility input must be present in the
  # proposal; a missing key is a typed 0xE101 wire-grammar refusal, never a default-on
  # pass. Values are returned in key order for the callers' destructuring clauses.
  defp required_inputs(proposal, keys) when is_map(proposal) and is_list(keys) do
    keys
    |> Enum.reduce_while({:ok, []}, fn key, {:ok, acc} ->
      case Map.fetch(proposal, key) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        :error -> {:halt, {:error, {:missing_input, key}}}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      error -> error
    end
  end

  # K-P09 downward-only subordination (0xE620)
  defp check_heuristic_subordination(proposal) do
    case required_inputs(proposal, [:source_plane, :requests_upward_commit, :earl_outcome]) do
      {:ok, [source_plane, requests_upward, earl_outcome]} ->
        cond do
          not is_atom(source_plane) ->
            {:error, :"0xE101"}

          not is_boolean(requests_upward) ->
            {:error, :"0xE101"}

          source_plane == :heuristic and requests_upward == true ->
            {:error, :"0xE620"}

          earl_outcome != :passed ->
            {:error, :"0xE620"}

          true ->
            :ok
        end

      {:error, missing_input} ->
        {:error, missing_input}
    end
  end

  # ARD-INV-13 PQC2 Cryptographic Agility & Profile Exclusivity (0xE820..0xE824)
  defp check_crypto_agility(proposal) do
    case required_inputs(proposal, [
           :algorithms,
           :crypto_profile_oid,
           :crypto_profiles,
           :lms_software_key
         ]) do
      {:ok, [algs, profile, profiles, lms_key]} ->
        if not is_list(algs) or algs == [] or not is_list(profiles) do
          {:error, :"0xE820"}
        else
          with {:ok, canonical_algs} <- canonicalize_algs(algs) do
            norm_algs = Enum.map(algs, &normalize_alg/1)

            # Ban membership compares canonical spellings on BOTH sides: the proposal's
            # algorithms are canonicalized (case-folded, "-" and "_" stripped), so the
            # ban set must be canonicalized on the same terms or separator-carrying
            # banned names escape the closed set (measured: ml_dsa_65 admitted with
            # the raw-name set).
            banned_canonical =
              MapSet.new(@banned_algs, &String.replace(&1, ["-", "_"], ""))

            cond do
              profile not in [@profile_cnsa2_nss, @profile_eu_nato_hybrid] ->
                {:error, :"0xE824"}

              Enum.any?(canonical_algs, &MapSet.member?(banned_canonical, &1)) ->
                {:error, :"0xE820"}

              @profile_cnsa2_nss in profiles and @profile_eu_nato_hybrid in profiles ->
                {:error, :"0xE824"}

              Enum.uniq(profiles) != [profile] ->
                {:error, :"0xE824"}

              profile == @profile_cnsa2_nss and
                  Enum.any?(norm_algs, &(slh_dsa_alg?(&1) or hss_alg?(&1))) ->
                {:error, :"0xE821"}

              profile == @profile_cnsa2_nss and lms_key ->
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

      {:error, missing_input} ->
        {:error, missing_input}
    end
  end

  defp normalize_alg(alg) when is_binary(alg) or is_atom(alg),
    do: alg |> to_string() |> String.downcase() |> String.replace("-", "_")

  defp normalize_alg(other), do: inspect(other)

  # Canonical spelling for the ban set: case-folded, "-" and "_" stripped, so
  # "ALG-1", "alg_1" and "Alg1" all collapse to "alg1" and hit the same
  # closed ban set. A spelling that cannot be canonicalized refuses (0xE101),
  # never admits.
  defp canonical_alg(alg) when is_binary(alg),
    do: {:ok, String.replace(String.downcase(alg), ["-", "_"], "")}

  defp canonical_alg(alg) when is_atom(alg), do: canonical_alg(Atom.to_string(alg))

  defp canonical_alg(_unrecognizable), do: {:error, :"0xE101"}

  defp canonicalize_algs(algs) do
    algs
    |> Enum.reduce_while({:ok, []}, fn alg, {:ok, acc} ->
      case canonical_alg(alg) do
        {:ok, canonical} -> {:cont, {:ok, [canonical | acc]}}
        {:error, code} -> {:halt, {:error, code}}
      end
    end)
    |> case do
      {:ok, canonical} -> {:ok, Enum.reverse(canonical)}
      {:error, code} -> {:error, code}
    end
  end

  @cnsa2_excluded_slh_dsa_prefix "slh_dsa"

  defp slh_dsa_alg?(alg), do: alg_matches_prefix?(alg, @cnsa2_excluded_slh_dsa_prefix)
  defp hss_alg?(alg), do: alg_matches_prefix?(alg, "hss")

  defp alg_matches_prefix?(alg, prefix) when is_binary(alg) do
    trimmed = String.trim(alg)
    trimmed == prefix or String.starts_with?(trimmed, prefix <> "_")
  end

  defp alg_matches_prefix?(_, _), do: false

  # ARD-INV-01 Ground N-Quads, zero blank nodes (0xE880), zero private HTTP IRIs (0xE881)
  defp check_ground_quads_and_iris(proposal) do
    case required_inputs(proposal, [:triples, :dcat_enabled]) do
      {:ok, [triples, dcat_enabled]} ->
        cond do
          not is_list(triples) ->
            {:error, :"0xE101"}

          not is_boolean(dcat_enabled) ->
            {:error, :"0xE101"}

          dcat_enabled ->
            {:error, :"0xE881"}

          Enum.any?(triples, &(not valid_triple_shape?(&1))) ->
            {:error, :"0xE101"}

          Enum.any?(triples, &triple_has_blank?/1) ->
            {:error, :"0xE880"}

          Enum.any?(triples, &triple_has_private_http?/1) ->
            {:error, :"0xE881"}

          true ->
            :ok
        end

      {:error, missing_input} ->
        {:error, missing_input}
    end
  end

  # ARD-INV-01: a triple of any unrecognized shape is invalid wire input and refuses
  # (0xE101); the scan helpers run only on shapes that passed the shape check above,
  # so they carry no silent false fallback clauses.
  defp valid_triple_shape?({s, p, o}),
    do: is_binary(s) and is_binary(p) and is_binary(o)

  defp valid_triple_shape?({s, p, o, g}),
    do: is_binary(s) and is_binary(p) and is_binary(o) and is_binary(g)

  defp valid_triple_shape?(line) when is_binary(line), do: true
  defp valid_triple_shape?(_), do: false

  defp triple_has_blank?({s, p, o}), do: Enum.any?([s, p, o], &blank_term?/1)
  defp triple_has_blank?({s, p, o, g}), do: Enum.any?([s, p, o, g], &blank_term?/1)
  defp triple_has_blank?(line) when is_binary(line), do: String.contains?(line, "_:")

  defp blank_term?(t) when is_binary(t), do: String.starts_with?(String.trim(t), "_:")

  defp triple_has_private_http?({s, p, o}), do: Enum.any?([s, p, o], &private_http?/1)
  defp triple_has_private_http?({s, p, o, g}), do: Enum.any?([s, p, o, g], &private_http?/1)

  defp triple_has_private_http?(line) when is_binary(line) do
    Regex.scan(~r/<([^>]+)>/, line)
    |> Enum.any?(fn [_, iri] -> private_http?(iri) end) or private_http?(line)
  end

  defp private_http?(s) when is_binary(s) do
    lower =
      s
      |> String.trim()
      |> String.trim_leading("<")
      |> String.trim_trailing(">")
      |> String.downcase()

    cond do
      String.contains?(lower, "w3.org/ns/dcat") ->
        true

      String.starts_with?(lower, "http://") ->
        not Enum.any?(@allowed_public_http, &String.starts_with?(lower, &1))

      String.starts_with?(lower, "https://") ->
        not String.starts_with?(lower, "https://spdx.org/rdf/3.0.1/terms/")

      true ->
        false
    end
  end

  # ARD-INV-11 Non-custodial separation (0xE592) & exact integer-cent conservation (0xE593)
  defp check_financial_conservation(proposal) do
    case required_inputs(proposal, [:debit_minor_units, :credit_minor_units, :custodian_kind]) do
      {:ok, [debit, credit, custodian]} ->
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

      {:error, missing_input} ->
        {:error, missing_input}
    end
  end

  # ARD-INV-12 Privacy vault stripping (0xE597) & 4-char ISO 20275 GLEIF ELF bulkhead (0xE885)
  defp check_privacy_and_gleif(proposal) do
    case required_inputs(proposal, [:contains_g_vault_triples]) do
      {:ok, [g_vault]} ->
        cond do
          not is_boolean(g_vault) ->
            {:error, :"0xE101"}

          g_vault ->
            {:error, :"0xE597"}

          Map.has_key?(proposal, :gleif_elf) and
              not (is_binary(proposal.gleif_elf) and
                       Regex.match?(~r/\A[A-Z0-9]{4}\z/, proposal.gleif_elf)) ->
            {:error, :"0xE885"}

          true ->
            :ok
        end

      {:error, missing_input} ->
        {:error, missing_input}
    end
  end

  # ARD-INV-10 Execution-time sort-stratified ODRL 2.2 authority check (0xE884)
  defp check_odrl_authority(proposal) do
    with :ok <- require_odrl_flag(proposal, :odrl_delegation_active),
         :ok <- require_odrl_flag(proposal, :odrl_sort_valid) do
      :ok
    end
  end

  defp require_odrl_flag(proposal, key) do
    case Map.fetch(proposal, key) do
      :error -> {:error, {:missing_input, key}}
      {:ok, true} -> :ok
      {:ok, _other} -> {:error, :"0xE884"}
    end
  end

  defp check_lease_epoch(proposal) do
    case Map.fetch(proposal, :lease_epoch) do
      :error -> {:error, {:missing_input, :lease_epoch}}
      {:ok, epoch} when is_integer(epoch) and epoch >= 1 -> :ok
      {:ok, _invalid} -> {:error, :"0xE201"}
    end
  end

  # ARD-INV-10 EU AI Act Article 14 non-profiling biological oversight
  defp check_art14_oversight(proposal) do
    case Map.fetch(proposal, :art14) do
      :error ->
        {:error, {:missing_input, :art14}}

      {:ok, art14} when is_map(art14) ->
        art14_oversight(art14)

      {:ok, _malformed_art14} ->
        {:error, :"0xE101"}
    end
  end

  defp art14_oversight(art14) do
    with {:ok, profiling_attrs} <- art14_input(art14, :behavioral_profiling_attrs),
         {:ok, in_sleep} <- art14_input(art14, :in_sleep_interval),
         {:ok, in_meal} <- art14_input(art14, :in_meal_interval),
         {:ok, decisions_2h} <- art14_input(art14, :decisions_in_2h),
         {:ok, max_decisions} <- art14_input(art14, :max_decisions_per_2h) do
      cond do
        profiling_attrs != [] ->
          {:error, :"0xE884"}

        in_sleep ->
          art14_partial_route(art14, :art14_sleep_blackout)

        in_meal ->
          art14_partial_route(art14, :art14_meal_blackout)

        decisions_2h >= max_decisions ->
          art14_partial_route(art14, :art14_cognitive_2h_cap)

        true ->
          :ok
      end
    end
  end

  defp art14_input(art14, key) do
    case Map.fetch(art14, key) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, {:missing_input, {:art14, key}}}
    end
  end

  defp art14_partial_route(art14, reason) do
    case Map.fetch(art14, :rested_delegate_available) do
      :error ->
        {:error, {:missing_input, {:art14, :rested_delegate_available}}}

      {:ok, rested} when rested == true ->
        {:partial, %{reason: reason, route: :delegate_rested}}

      {:ok, _not_rested} ->
        {:partial, %{reason: reason, route: :suspend_to_waking}}
    end
  end

  @doc "Seal a detached `768B PccfV2` / `saga-receipt-envelope` receipt (`SHA-512-CHAIN-PHASE0`)."
  @spec seal_detached_receipt(map(), list()) :: map()
  def seal_detached_receipt(proposal, triples) do
    lease_epoch =
      case Map.fetch(proposal, :lease_epoch) do
        :error ->
          raise ArgumentError,
                "missing required :lease_epoch: expected integer >= 1"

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
            {:cont, {:ok, {r.new_state_uri, lease_epoch, count + 1, MapSet.put(seen_idem, idem)}}}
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

  @doc "Register (validate) the hook through `Pipeline.register_hook/1`, then evaluate the candidate through `Pipeline.evaluate/3`. An unregistrable hook refuses with its registration code."
  @spec evaluate_knowledge_hook(map(), map(), keyword()) ::
          {AshPPlan.Hooks.Pipeline.verdict(), map()}
  def evaluate_knowledge_hook(hook, candidate, opts \\ []) do
    alias AshPPlan.Hooks.Pipeline

    if is_map(hook) do
      case Pipeline.register_hook(hook) do
        {:ok, registered} -> Pipeline.evaluate(registered, candidate, opts)
        {:error, code} -> {:refuse, %{hook: Map.get(hook, :id), code: code}}
      end
    else
      {:refuse, %{hook: nil, code: :malformed_hook}}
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

  @doc """
  Sat-Sun Pacific-time blackout check (`0xE550`).

  Fail-closed across the PST/PDT boundary: the civil day is computed under BOTH UTC-8
  and UTC-7, and a weekend verdict under EITHER offset refuses. This deliberately
  over-refuses at most the two boundary hours per year where the two offsets disagree,
  instead of flipping seasonally on a single fixed offset.
  """
  @spec pacific_weekend_check(integer(), atom()) :: :ok | {:error, atom()}
  def pacific_weekend_check(unix_utc, plane) do
    weekend? =
      Enum.any?([8, 7], fn utc_offset_hours ->
        days = Integer.floor_div(unix_utc - utc_offset_hours * 3_600, 86_400)
        {_y, _m, _d, dow} = Mask.unix_days_to_civil(days)
        dow in [0, 6]
      end)

    if plane == :system5_explore and weekend? do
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
