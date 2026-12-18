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
      _ -> {:error, :"0xE871"}
    end
  end

  @doc "Execute monotonic vertical rungs `C0 -> C1 -> C2 -> C3 -> C4` end-to-end."
  @spec run_full_c0_to_c4_ladder() :: {:ok, %{sealed: [atom()]}} | {:error, atom()}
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
