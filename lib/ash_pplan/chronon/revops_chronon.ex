defmodule AshPPlan.Chronon.RevopsChronon do
  @moduledoc """
  `REVOPS-CHRONON-RFC-0001` pure exact-integer BEAM engine for:
  1. The 4 Revenue Chronons (`RC-1`..`RC-4`) and deterministic Second-Client ranking,
  2. Counterparty archetype classification (Sovereign VITO vs. Classic Seymour,
     Capitalized VC Seymour, Vince & Tony Custom Trap, and Horizon-Trapped VITO),
  3. The 4 Meta-compliant WhatsApp Business Platform Onboarding Chronons (`C_W0`..`C_W3`).

  Zero floats, zero ambient wall clock, zero `Ash.Notifier` signals, zero side effects.
  Produces bit-identical `ni:///sha-512;` admission digests to the compiled Rust `verge` binary.
  Refusal codes are cited strictly from `/Users/sac/sjira/rules/graphlaw/refusal_registry.toml`.
  """

  alias AshPPlan.Chronon.Gate

  @min_stations 4
  @sovereign_eta_max_bps 7_000
  @ebs_required 4
  @single_client_max_bps 4_000
  @founder_total_max_bps 6_500
  @foreign_revenue_max_bps 1_500
  @whatsapp_guard_sec 72_000
  @whatsapp_hard_expiry_sec 86_400
  @weekly_airlock_slots_max 3

  @doc """
  Evaluates a single Second-Client candidate map under exact-integer FM RevOps & VITO rules.
  Returns `{:ok, :admitted}` or `{:error, :"0xE***"}`.
  """
  @spec evaluate_candidate(map()) :: {:ok, :admitted} | {:error, atom()}
  def evaluate_candidate(c) when is_map(c) do
    cond do
      Map.get(c, :meeting_verb, false) == true ->
        {:error, :"0xE561"}

      Map.get(c, :stations, 0) < @min_stations ->
        {:error, :"0xE562"}

      Map.get(c, :custom_ask, false) == true ->
        # Vince & Tony custom partner / field-service scope-creep counter-example trap
        {:error, :"0xE563"}

      Map.get(c, :eta_bps, 10_000) >= @sovereign_eta_max_bps or
          Map.get(c, :ebs_score, 0) < @ebs_required ->
        {:error, :"0xE564"}

      Map.get(c, :custody, 1) != 0 or Map.get(c, :equity_bps, 100) != 0 ->
        {:error, :"0xE565"}

      Map.get(c, :client_bw_bps, 10_000) > @single_client_max_bps or
          Map.get(c, :founder_bw_bps, 10_000) > @founder_total_max_bps ->
        {:error, :"0xE54B"}

      Map.get(c, :is_federal, false) == true and
          Map.get(c, :foreign_bps, 0) > @foreign_revenue_max_bps ->
        {:error, :"0xE549"}

      true ->
        {:ok, :admitted}
    end
  end

  @doc """
  Deterministically ranks candidates across the 4 Revenue Chronons (`RC-1`..`RC-4`)
  by shortest-vector `(ttw_days, eta_bps, -weekly_cents)` and returns the top Sovereign VITO
  along with a canonical `ni:///sha-512;` digest matching Rust `verge revops rank-client2`.
  """
  @spec rank_client2([map()]) :: {:ok, map()} | {:error, atom()}
  def rank_client2(candidates) when is_list(candidates) do
    {admitted, refused_rev} =
      Enum.reduce(candidates, {[], []}, fn c, {adm, ref} ->
        case evaluate_candidate(c) do
          {:ok, :admitted} -> {[c | adm], ref}
          {:error, code} -> {adm, ["#{c.id}=#{Atom.to_string(code)}" | ref]}
        end
      end)

    refused_log = Enum.reverse(refused_rev)

    case Enum.sort_by(admitted, fn c -> {c.ttw_days, c.eta_bps, -c.weekly_cents, c.id} end) do
      [] ->
        {:error, :"0xE564"}

      [winner | _] ->
        summary =
          "WINNER=#{winner.id}|CHRONON=#{winner.chronon}|TTW_DAYS=#{winner.ttw_days}" <>
            "|ETA_BPS=#{winner.eta_bps}|WEEKLY_CENTS=#{winner.weekly_cents}" <>
            "|REFUSED=#{Enum.join(refused_log, ",")}"

        {:ok,
         %{
           winner: winner,
           refused: refused_log,
           summary: summary,
           digest_ni: Gate.hash_ni_sha512(summary)
         }}
    end
  end

  @doc """
  Evaluates the 4 Meta-compliant WhatsApp Business Platform Onboarding Chronons (`C_W0`..`C_W3`).
  """
  @spec evaluate_whatsapp_chronon(:cw0 | :cw1 | :cw2 | :cw3, map()) ::
          {:ok, map()} | {:error, atom()}
  def evaluate_whatsapp_chronon(:cw0, params) do
    if Map.get(params, :mode) == :open_llm_chat do
      {:error, :"0xE111"}
    else
      {:ok,
       %{
         step: :cw0,
         window_sec: @whatsapp_hard_expiry_sec,
         digest_ni: Gate.hash_ni_sha512("CW0|FINITE_ONBOARDING|G_OBS")
       }}
    end
  end

  def evaluate_whatsapp_chronon(:cw1, params) do
    eta_bps = Map.get(params, :eta_bps, 10_000)

    cond do
      Map.get(params, :custom_ask, false) ->
        {:error, :"0xE563"}

      Map.get(params, :equity_ask, false) ->
        {:error, :"0xE565"}

      eta_bps >= @sovereign_eta_max_bps ->
        {:error, :"0xE564"}

      not (Map.get(params, :authority, false) and Map.get(params, :cutover, false) and
             Map.get(params, :advisors, false) and Map.get(params, :commercial, false)) ->
        {:error, :"0xE561"}

      true ->
        {:ok,
         %{
           step: :cw1,
           ebs: 4,
           eta_bps: eta_bps,
           digest_ni: Gate.hash_ni_sha512("CW1|ADMIT|eta=#{eta_bps}|ebs=4")
         }}
    end
  end

  def evaluate_whatsapp_chronon(:cw2, params) do
    elapsed = Map.get(params, :elapsed_sec, 0)

    if elapsed > @whatsapp_hard_expiry_sec do
      {:error, :"0xE546"}
    else
      action = if elapsed >= @whatsapp_guard_sec, do: :send_20h_voss_check, else: :hold_active

      {:ok,
       %{
         step: :cw2,
         action: action,
         elapsed_sec: elapsed,
         digest_ni: Gate.hash_ni_sha512("CW2|#{action}|elapsed=#{elapsed}")
       }}
    end
  end

  def evaluate_whatsapp_chronon(:cw3, params) do
    pt_dow = Map.get(params, :pt_dow, 2)
    slots_used = Map.get(params, :slots_used, 0)

    cond do
      pt_dow in [6, 7] ->
        {:error, :"0xE550"}

      pt_dow not in 2..4 or slots_used >= @weekly_airlock_slots_max ->
        {:error, :"0xE54B"}

      true ->
        {:ok,
         %{
           step: :cw3,
           slot: slots_used + 1,
           pt_dow: pt_dow,
           digest_ni: Gate.hash_ni_sha512("CW3|BOOKED|dow=#{pt_dow}|slot=#{slots_used + 1}")
         }}
    end
  end
end
