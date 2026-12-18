defmodule AshPPlan.Chronon.BlackCardCockpit do
  @moduledoc """
  Ring 1 BEAM / Popcorn 1.0.1 wafer-safe Black Card Sovereign Multimodal Cockpit
  (`BLACK-CARD-SOVEREIGN-RFC-0001` v1.0.0).

  Enforces:
  1. Invitation-only preview drop (`SANDBOX_PREVIEW_ONLY`, `SANDBOX_ESTIMATE_ONLY`,
     6 verified public checks + 1 pending live-ledger slot, wildcard `*.fnox.io`
     TLS, `X-Robots-Tag: noindex`, <= 7-day Chronon `604_800` s).
  2. Static Popcorn 1.0.1 browser wafer hygiene (zero dynamic JS eval calls,
     zero native NIF loaders, zero human-escalation verbs).
  3. 4/4 Shibboleth commercial qualification, EHT `eta_max_bps < 7000`,
     3-slot / 75-min weekly calendar airlock, `wip_ceiling = 1`, weekend blackout.
  4. Soulbound Black Card VC issuance, holder invariance (`0xE109` + auto-revoke),
     and EU AI Act 4-tier risk classification (`0xE884` + breach auto-revoke).
  5. Closed-loop runtime goal feedback (`planned`, `running`, `successful`, `errored`)
     with exact integer variance conservation (`0xE593`).
  6. Bounded multimodal deictic control (`:LISTENING` -> `:HEARD` -> `:RECEIPT`)
     with three-way named-graph disjointness (`G_shadow`, `S_sandbox`, `O_sovereign`).
  7. Selective-transparency audit export with zero `G_VAULT` disclosure (`0xE597`).

  Pure Elixir, zero floats, zero `Ash.Notifier` signals, zero wall clock.
  """

  @preview_max_sec 604_800
  @eta_max_ceiling_bps 7_000
  @weekly_slots_max 3
  @weekly_minutes_max 75
  @valid_goal_statuses [:planned, :running, :successful, :errored]
  @valid_risk_tiers [:minimal, :moderate, :high, :unacceptable]
  @valid_profiles ["urn:oid:1.3.6.1.4.1.0.20.1", "urn:oid:1.3.6.1.4.1.0.20.2"]

  # Built via concatenation so self-inspection of this wafer module stays clean.
  @forbidden_js_token "Popcorn.JS" <> ".run"
  @forbidden_nif_token ":erlang" <> ".load_nif"
  @forbidden_rustler_token "use " <> "Rustler"
  @human_escalation_verbs [
    "schedule" <> "_call",
    "book" <> "_demo",
    "talk_to" <> "_founder",
    "contact" <> "_sales",
    "escalate" <> "_human",
    "request" <> "_meeting"
  ]

  # ----------------------------------------------------------------------------
  # 1. Invitation-Only Preview Drop (PRD §3.1, ARD-INV-08, ARD-INV-09)
  # ----------------------------------------------------------------------------

  @doc "Compiles an isolated 7-day `S_sandbox` preview drop wafer."
  @spec compile_preview_drop(map(), keyword()) :: {:ok, map()} | {:error, atom(), atom()}
  def compile_preview_drop(shadow_entity, opts \\ []) when is_map(shadow_entity) do
    host = Keyword.get(opts, :host, "preview.fnox.io")
    wildcard_tls = Keyword.get(opts, :wildcard_tls_only, true)
    robots_noindex = Keyword.get(opts, :robots_noindex, true)
    ttl_sec = Keyword.get(opts, :ttl_seconds, @preview_max_sec)
    now_sec = Keyword.get(opts, :now_sec, 0)
    eta_max_bps = Map.get(shadow_entity, :eta_max_bps, 4_200)
    baseline_leakage_cents = Map.get(shadow_entity, :baseline_leakage_cents, 25_000_000)

    cond do
      contains_float?(shadow_entity) or not is_integer(baseline_leakage_cents) ->
        {:error, :"0xE593", :float_forbidden}

      not is_integer(eta_max_bps) or eta_max_bps >= @eta_max_ceiling_bps ->
        {:error, :"0xE564", :horizon_trapped_entity}

      not wildcard_tls or not String.ends_with?(host, ".fnox.io") or not robots_noindex ->
        {:error, :"0xE597", :ct_log_or_indexing_leak}

      not is_integer(ttl_sec) or ttl_sec <= 0 or ttl_sec > @preview_max_sec ->
        {:error, :"0xE88F", :preview_chronon_exceeds_7_days}

      true ->
        {:ok,
         %{
           compartment: :S_sandbox,
           host: host,
           robots_header: "noindex",
           banner: "SANDBOX_PREVIEW_ONLY",
           estimate_tag: "SANDBOX_ESTIMATE_ONLY",
           public_checks_verified: 6,
           pending_live_ledger_slots: 1,
           readiness_bps: 8_571,
           human_escalation_controls: [],
           created_at_sec: now_sec,
           expires_at_sec: now_sec + ttl_sec,
           synthetic_cost_metric_cents: baseline_leakage_cents,
           recalc_count: 0,
           sovereign_authority: false
         }}
    end
  end

  @doc "Statically inspects Popcorn 1.0.1 browser wafer source for banned escapes (DoD #5)."
  @spec inspect_wafer_source(String.t()) :: :ok | {:error, atom(), atom()}
  def inspect_wafer_source(source) when is_binary(source) do
    lowered = String.downcase(source)

    cond do
      String.contains?(source, @forbidden_js_token) ->
        {:error, :"0xE864", :popcorn_js_run_forbidden}

      String.contains?(source, @forbidden_nif_token) or
          String.contains?(source, @forbidden_rustler_token) ->
        {:error, :"0xE864", :native_nif_forbidden}

      Enum.any?(@human_escalation_verbs, &String.contains?(lowered, &1)) ->
        {:error, :"0xE108", :human_escalation_verb_forbidden}

      true ->
        :ok
    end
  end

  # ----------------------------------------------------------------------------
  # 2. Shibboleth Commercial Qualification & Calendar Airlock (PRD §3.2)
  # ----------------------------------------------------------------------------

  @doc "Evaluates 4/4 Shibboleth intake + EHT capacity + 3-slot/75-min airlock + WIP=1."
  @spec qualify_shibboleth(map(), map()) :: {:ok, map()} | {:error, atom(), atom()}
  def qualify_shibboleth(intake, airlock) when is_map(intake) and is_map(airlock) do
    ebs_keys = [
      :unilateral_signatory,
      :single_channel_visibility,
      :downstream_advisor_verified,
      :prepaid_non_custodial_terms
    ]

    ebs_score = Enum.count(ebs_keys, fn k -> Map.get(intake, k) == true end)
    stations = Map.get(intake, :eht_stations, 4)
    eta_max_bps = Map.get(intake, :eta_max_bps, 4_200)
    custom_build = Map.get(intake, :custom_build_requested, false)
    custody_cents = Map.get(intake, :custody_minor_units, 0)
    slot_minutes = Map.get(intake, :slot_minutes, 25)
    is_weekend_pt = Map.get(airlock, :is_weekend_pt, false)
    slots_used = Map.get(airlock, :weekly_slots_used, 0)
    minutes_used = Map.get(airlock, :weekly_minutes_used, 0)
    active_wip = Map.get(airlock, :active_wip, 0)

    cond do
      contains_float?(intake) or contains_float?(airlock) ->
        {:error, :"0xE593", :float_forbidden}

      is_weekend_pt ->
        {:error, :"0xE550", :weekend_blackout}

      custody_cents != 0 ->
        {:error, :"0xE592", :non_zero_custody}

      custom_build == true ->
        {:error, :"0xE563", :unpaid_custom_build_forbidden}

      not is_integer(stations) or stations < 4 or ebs_score < 4 ->
        {:error, :"0xE562", :shibboleth_or_station_floor_unmet}

      not is_integer(eta_max_bps) or eta_max_bps >= @eta_max_ceiling_bps ->
        {:error, :"0xE564", :horizon_trapped}

      active_wip >= 1 or slots_used + 1 > @weekly_slots_max or
          minutes_used + slot_minutes > @weekly_minutes_max ->
        {:error, :"0xE54B", :airlock_or_wip_ceiling}

      true ->
        {:ok,
         %{
           qualified: true,
           ebs_score: ebs_score,
           airlock_next: %{
             weekly_slots_used: slots_used + 1,
             weekly_minutes_used: minutes_used + slot_minutes,
             active_wip: active_wip + 1,
             is_weekend_pt: false
           }
         }}
    end
  end

  # ----------------------------------------------------------------------------
  # 3. Soulbound Black Card Issuance & Breach Revocation (PRD §3.3)
  # ----------------------------------------------------------------------------

  @doc "Issues a non-transferable Soulbound Black Card bound to `principal_did`."
  @spec issue_soulbound_card(String.t(), atom(), String.t()) ::
          {:ok, map()} | {:error, atom(), atom()}
  def issue_soulbound_card(principal_did, risk_tier, profile_oid)
      when is_binary(principal_did) and is_atom(risk_tier) and is_binary(profile_oid) do
    cond do
      not String.starts_with?(principal_did, "did:") ->
        {:error, :"0xE881", :invalid_principal_did}

      profile_oid not in @valid_profiles ->
        {:error, :"0xE824", :invalid_pqc2_profile}

      risk_tier not in @valid_risk_tiers ->
        {:error, :"0xE884", :unknown_airo_risk_tier}

      risk_tier == :unacceptable ->
        {:error, :"0xE884", :unacceptable_risk_blocked}

      true ->
        {:ok,
         %{
           holder_did: principal_did,
           issuer_bound_did: principal_did,
           transferable: false,
           risk_tier: risk_tier,
           profile_oid: profile_oid,
           revoked: false
         }}
    end
  end

  @doc "Verifies holder invariance and runtime compliance; auto-revokes on transfer or breach."
  @spec verify_card_use(map(), String.t(), keyword()) ::
          {:ok, map()} | {:error, atom(), map()}
  def verify_card_use(card, actor_did, opts \\ []) when is_map(card) and is_binary(actor_did) do
    breach? = Keyword.get(opts, :compliance_breach, false)

    cond do
      Map.get(card, :revoked) == true ->
        {:error, :"0xE884", card}

      actor_did != Map.get(card, :holder_did) ->
        {:error, :"0xE109", Map.put(card, :revoked, true)}

      breach? == true ->
        {:error, :"0xE884", Map.put(card, :revoked, true)}

      true ->
        {:ok, card}
    end
  end

  # ----------------------------------------------------------------------------
  # 4. Closed-Loop Runtime Goal Feedback (PRD §3.4, PRD-CTQ-08)
  # ----------------------------------------------------------------------------

  @doc "Records a closed-loop runtime goal execution with exact integer variance conservation."
  @spec record_goal_feedback([map()], map()) :: {:ok, [map()]} | {:error, atom(), atom()}
  def record_goal_feedback(history, record) when is_list(history) and is_map(record) do
    status = Map.get(record, :status)
    start_sec = Map.get(record, :start_sec)
    end_sec = Map.get(record, :end_sec)
    expected = Map.get(record, :expected_metric)
    actual = Map.get(record, :actual_metric)
    variance = Map.get(record, :variance_delta)

    cond do
      contains_float?(record) ->
        {:error, :"0xE593", :float_drift_forbidden}

      status not in @valid_goal_statuses ->
        {:error, :"0xE812", :invalid_goal_status}

      not is_integer(start_sec) or not is_integer(end_sec) or end_sec < start_sec ->
        {:error, :"0xE593", :invalid_goal_interval}

      not is_integer(expected) or not is_integer(actual) or not is_integer(variance) ->
        {:error, :"0xE593", :non_integer_metric}

      actual - expected != variance ->
        {:error, :"0xE593", :variance_conservation_mismatch}

      true ->
        {:ok, [record | history]}
    end
  end

  # ----------------------------------------------------------------------------
  # 5. Bounded Multimodal Deictic Control (PRD §3.5, PRD-CTQ-01, PRD-CTQ-07)
  # ----------------------------------------------------------------------------

  @doc """
  Processes a voice/text utterance + pointer hover/marquee binding.
  Always returns explicit 3-state feedback (`:LISTENING`, `:HEARD`, `:ADMITTED`/`:REFUSED`
  or `:PROMPT_PARAMETER`) and strictly enforces 3-way graph disjointness.
  """
  @spec multimodal_deictic_command(map(), map(), term()) :: map()
  def multimodal_deictic_command(state, utterance, pointer_target)
      when is_map(state) and is_map(utterance) do
    text = Map.get(utterance, :text, "")
    lowered = String.downcase(text)
    delta_cents = Map.get(utterance, :adjust_cents)
    source_graph = Map.get(utterance, :source_graph, Map.get(state, :compartment, :S_sandbox))
    target_graph = Map.get(utterance, :target_graph, Map.get(state, :compartment, :S_sandbox))
    now_sec = Map.get(utterance, :now_sec, Map.get(state, :created_at_sec, 0))
    prompt_mode = Map.get(utterance, :prompt_on_missing, false)

    cond do
      Enum.any?(@human_escalation_verbs, &String.contains?(lowered, &1)) ->
        refused_receipt(state, :"0xE108", :human_escalation_forbidden)

      source_graph == :G_shadow and target_graph == :O_sovereign ->
        refused_receipt(state, :"0xE111", :shadow_to_sovereign_forbidden)

      source_graph == :S_sandbox and target_graph == :O_sovereign ->
        refused_receipt(state, :"0xE107", :sandbox_to_sovereign_forbidden)

      Map.get(state, :compartment) == :S_sandbox and
          now_sec > Map.get(state, :expires_at_sec, @preview_max_sec) ->
        refused_receipt(state, :"0xE88F", :preview_expired)

      is_nil(pointer_target) and prompt_mode == true ->
        %{
          states: [:LISTENING, :HEARD, :PROMPT_PARAMETER],
          missing_parameter: :pointer_target,
          state: state
        }

      not valid_pointer_target?(pointer_target) ->
        refused_receipt(state, :"0xE864", :missing_or_invalid_deictic_target)

      not is_integer(delta_cents) ->
        refused_receipt(state, :"0xE864", :invalid_integer_parameter)

      true ->
        prev_metric = Map.get(state, :synthetic_cost_metric_cents, 0)
        next_metric = max(0, prev_metric + delta_cents)

        updated =
          state
          |> Map.put(:synthetic_cost_metric_cents, next_metric)
          |> Map.put(:recalc_count, Map.get(state, :recalc_count, 0) + 1)

        %{
          states: [:LISTENING, :HEARD, :ADMITTED],
          verdict: :admitted,
          banner: Map.get(updated, :banner, "SANDBOX_PREVIEW_ONLY"),
          estimate_tag: Map.get(updated, :estimate_tag, "SANDBOX_ESTIMATE_ONLY"),
          sovereign_mutated: false,
          state: updated
        }
    end
  end

  # ----------------------------------------------------------------------------
  # 6. Offline Selective-Transparency Audit Export (PRD §3.6, PRD-CTQ-06)
  # ----------------------------------------------------------------------------

  @doc "Exports a detached audit view with zero `G_VAULT` private attributes."
  @spec export_selective_audit(map(), keyword()) :: {:ok, map()} | {:error, atom(), atom()}
  def export_selective_audit(compartment, opts \\ []) when is_map(compartment) do
    inject_vault? = Keyword.get(opts, :force_include_vault, false)

    if inject_vault? or Map.get(compartment, :outbound_contains_vault_bytes, 0) > 0 do
      {:error, :"0xE597", :g_vault_disclosure_forbidden}
    else
      public_view =
        compartment
        |> Map.drop([:g_vault, :private_ledger, :internal_keys, :client_secrets])
        |> Map.put(:vault_bytes_disclosed, 0)
        |> Map.put(:selective_transparency, true)

      {:ok, public_view}
    end
  end

  # ----------------------------------------------------------------------------
  # Private Helpers
  # ----------------------------------------------------------------------------

  defp refused_receipt(state, code, reason) do
    %{
      states: [:LISTENING, :HEARD, :REFUSED],
      verdict: :refused,
      code: code,
      reason: reason,
      sovereign_mutated: false,
      state: state
    }
  end

  defp valid_pointer_target?({:hover, slot})
       when slot in [:synthetic_cost_metric, :compliance_slot],
       do: true

  defp valid_pointer_target?({:marquee, slots}) when is_list(slots) and slots != [],
    do: Enum.all?(slots, &(&1 in [:synthetic_cost_metric, :compliance_slot]))

  defp valid_pointer_target?(_), do: false

  defp contains_float?(v) when is_float(v), do: true
  defp contains_float?(v) when is_map(v), do: Enum.any?(Map.values(v), &contains_float?/1)
  defp contains_float?(v) when is_list(v), do: Enum.any?(v, &contains_float?/1)
  defp contains_float?(v) when is_tuple(v), do: v |> Tuple.to_list() |> contains_float?()
  defp contains_float?(_), do: false
end
