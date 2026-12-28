defmodule AshPPlan.AutonomicLoop do
  @moduledoc """
  Canonical `v26.12.19` closed 5-stage autonomic cybernetic loop transition validator.

  Pure Elixir (zero external dependencies). Enforces the fail-closed 6-step
  transition contract across the closed 5-stage loop:

  - Stages (`u8`): `Sense(OCEL2)=1`, `Plan(HTN-FOND/POWL2)=2`, `Admit(Kappa/Lease)=3`,
    `Actuate(A2A/MCP)=4`, `Receipt(Feedback)=5`
  - `KappaVerdict` (`u8`): `Admit=1`, `Refuse=2`, `Partial=3`
  - Existing refusal codes only:
    - `0xE501` (`E501BadEnvelope`)
    - `0xE546` (`E546StaleOrDestroyedEpoch`)
    - `0xE547` (`E547BrokenCausalLink`)
    - `0xE812` (`E812IfrRefusal`)

  Standing ceiling: `PARTIAL_ALIVE`, `ga_eligible = false`,
  `PAPER_FIRST_PRIVATE_IMPL`, `foss_steward_exemption_claimed = false`.
  """

  @contract_version "v26.12.19"
  @u8_max 0xFF
  @u64_max 0xFFFFFFFFFFFFFFFF

  @stage_sense 1
  @stage_plan 2
  @stage_admit 3
  @stage_actuate 4
  @stage_receipt 5

  @kappa_admit 1
  @kappa_refuse 2
  @kappa_partial 3

  @e501_bad_envelope 0xE501
  @e546_stale_or_destroyed_epoch 0xE546
  @e547_broken_causal_link 0xE547
  @e812_ifr_refusal 0xE812

  @type stage :: 1..5
  @type kappa_verdict :: 1..3
  @type refusal_code :: 0xE501 | 0xE546 | 0xE547 | 0xE812

  defguardp valid_u8?(value)
            when is_integer(value) and value >= 0 and value <= @u8_max

  defguardp valid_u64?(value)
            when is_integer(value) and value >= 0 and value <= @u64_max

  @doc "Returns the autonomic loop contract version (`\"v26.12.19\"`)."
  @spec contract_version() :: String.t()
  def contract_version, do: @contract_version

  @doc "Returns the maximum `u64` epoch bound (`0xFFFFFFFFFFFFFFFF`)."
  @spec u64_max() :: non_neg_integer()
  def u64_max, do: @u64_max

  @doc "Returns the canonical 5-stage map (`sense..receipt` => `1..5`)."
  @spec stages() :: %{sense: 1, plan: 2, admit: 3, actuate: 4, receipt: 5}
  def stages do
    %{
      sense: @stage_sense,
      plan: @stage_plan,
      admit: @stage_admit,
      actuate: @stage_actuate,
      receipt: @stage_receipt
    }
  end

  @doc "Returns the canonical `KappaVerdict` map (`admit: 1, refuse: 2, partial: 3`)."
  @spec kappa_verdicts() :: %{admit: 1, refuse: 2, partial: 3}
  def kappa_verdicts do
    %{
      admit: @kappa_admit,
      refuse: @kappa_refuse,
      partial: @kappa_partial
    }
  end

  @doc "Returns the existing `RefusalCode` hex codes used by the transition contract."
  @spec refusal_codes() :: %{
          E501BadEnvelope: 0xE501,
          E546StaleOrDestroyedEpoch: 0xE546,
          E547BrokenCausalLink: 0xE547,
          E812IfrRefusal: 0xE812
        }
  def refusal_codes do
    %{
      E501BadEnvelope: @e501_bad_envelope,
      E546StaleOrDestroyedEpoch: @e546_stale_or_destroyed_epoch,
      E547BrokenCausalLink: @e547_broken_causal_link,
      E812IfrRefusal: @e812_ifr_refusal
    }
  end

  @doc """
  Validates a transition `(from_stage, to_stage, from_epoch, to_epoch, kappa)`
  against the closed 5-stage autonomic cybernetic loop contract.

  Rejects non-integer, boolean, negative, or out-of-range (`> 0xFF` for `u8`,
  `> 0xFFFFFFFFFFFFFFFF` for `u64`) inputs with `{:error, 0xE501}`, then applies
  steps 1 through 6 in strict precedence:

  1. `from_stage` or `to_stage` not in `1..5` -> `{:error, 0xE547}`
  2. `kappa` not in `1..3` -> `{:error, 0xE501}`
  3. `from_epoch == 0` or `to_epoch == 0` -> `{:error, 0xE546}`
  4. `5 -> 1` requires `to_epoch == from_epoch + 1` without `u64` overflow -> `{:error, 0xE546}`
  5. `to_stage == from_stage + 1` requires `to_epoch == from_epoch` (`0xE546`),
     and `3 -> 4` requires `kappa == 1` (`0xE812`)
  6. Any other transition -> `{:error, 0xE547}`
  """
  @spec validate_transition(term(), term(), term(), term(), term()) ::
          :ok | {:error, refusal_code()}
  def validate_transition(from_stage, to_stage, from_epoch, to_epoch, kappa)
      when valid_u8?(from_stage) and valid_u8?(to_stage) and
             valid_u64?(from_epoch) and valid_u64?(to_epoch) and
             valid_u8?(kappa) do
    cond do
      from_stage not in @stage_sense..@stage_receipt or
          to_stage not in @stage_sense..@stage_receipt ->
        {:error, @e547_broken_causal_link}

      kappa not in @kappa_admit..@kappa_partial ->
        {:error, @e501_bad_envelope}

      from_epoch == 0 or to_epoch == 0 ->
        {:error, @e546_stale_or_destroyed_epoch}

      from_stage == @stage_receipt and to_stage == @stage_sense ->
        if from_epoch < @u64_max and to_epoch == from_epoch + 1 do
          :ok
        else
          {:error, @e546_stale_or_destroyed_epoch}
        end

      to_stage == from_stage + 1 ->
        cond do
          to_epoch != from_epoch ->
            {:error, @e546_stale_or_destroyed_epoch}

          from_stage == @stage_admit and to_stage == @stage_actuate and kappa != @kappa_admit ->
            {:error, @e812_ifr_refusal}

          true ->
            :ok
        end

      true ->
        {:error, @e547_broken_causal_link}
    end
  end

  def validate_transition(_from_stage, _to_stage, _from_epoch, _to_epoch, _kappa) do
    {:error, @e501_bad_envelope}
  end

  @doc "Alias of `validate_transition/5` matching the canonical cross-language symbol name."
  @spec validate_loop_transition(term(), term(), term(), term(), term()) ::
          :ok | {:error, refusal_code()}
  def validate_loop_transition(from_stage, to_stage, from_epoch, to_epoch, kappa) do
    if is_integer(from_stage) and is_integer(to_stage) do
      validate_transition(from_stage, to_stage, from_epoch, to_epoch, kappa)
    else
      {:error, @e501_bad_envelope}
    end
  end
end
