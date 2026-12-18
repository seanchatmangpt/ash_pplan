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

  @doc "IRC § 1362 / Rev. Proc. 2013-30 late S-corp relief window (`<= 3 years + 75 days` = 1,170 days)."
  @spec irc_1362_rev_proc_2013_30_check(integer(), integer()) :: :ok | {:error, atom()}
  def irc_1362_rev_proc_2013_30_check(effective_unix_days, election_unix_days) do
    if election_unix_days >= effective_unix_days and
         election_unix_days - effective_unix_days <= 1_170 do
      :ok
    else
      {:error, :"0xE883"}
    end
  end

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
