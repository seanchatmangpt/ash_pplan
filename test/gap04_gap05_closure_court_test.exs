defmodule Gap04Gap05ClosureCourtTest do
  @moduledoc """
  Aleph wave 1 lane L09 gap-closure court for GAP-05 (EU Data Act switching
  plan) and GAP-04 (break-glass key-rotation saga), both landed in
  `ontology.ttl` with their executable profile half in `ontology/shapes.ttl`.

  ## What this court proves

  1. The canonical ontology still conforms under a scratch `[law]` manifest
     (shapes + capability pack + N3 rules) — the new vocabulary and shapes do
     not weaken the admitted profile.
  2. Every statutory clock is a real constraint: mutating the Regulation
     (EU) 2023/2854 value in the data makes `ggen law validate` refuse, and
     weakening exactly the pin under test makes the same mutant admit. A plan
     instance violating a clock is therefore refused by the profile.
  3. The compensatedBy rule is real: removing `ap:compensatedBy` from an
     `ap:ActuationStep` (the 0x0803 rotation, the 0x0505 nullifier burn) is
     refused, and the refusal flips when the minCount clause is weakened.
  4. The quorum rule is real: removing `ap:authorizedBy` from an actuation
     step is refused; a rotation without the k-of-n RONR quorum cannot be
     admitted.
  5. The cross-repo contract strings survive verbatim in the canonical
     ontology source: plan states, credential roles, FLAG_BREAK_GLASS, fmam
     opcodes, clock values and the odrl prefix.
  6. Anti-vacuity: gutting the shapes file admits the mutants, so the
     refusals above come from the shape clauses under test and not from an
     unrelated engine failure.

  Harness mechanics mirror test/courts/law_validate_parity_court_test.exs:
  scratch manifest under tmp/, `ggen law validate` exit code as the verdict.
  """

  use ExUnit.Case, async: false

  @repo File.cwd!()
  @ontology Path.join(@repo, "ontology.ttl")
  @shapes Path.join(@repo, "ontology/shapes.ttl")
  @capability_pack Path.join(@repo, "ontology/capability_pack.ttl")
  @law_parity Path.join(@repo, "ontology/law_parity.n3")

  # ---------------------------------------------------------------------------
  # Harness
  # ---------------------------------------------------------------------------

  setup do
    scratch = Path.join(@repo, "tmp/l09-gap-court-#{System.system_time(:native)}")
    File.mkdir_p!(scratch)

    canonical = File.read!(@ontology)
    shapes = File.read!(@shapes)

    File.write!(Path.join(scratch, "ontology.ttl"), canonical)
    File.write!(Path.join(scratch, "shapes.ttl"), shapes)
    File.write!(Path.join(scratch, "capability_pack.ttl"), File.read!(@capability_pack))
    File.write!(Path.join(scratch, "law_parity.n3"), File.read!(@law_parity))

    manifest = """
    [project]
    name = "ash_pplan_l09_gap_court"

    [templates]
    dir = "."

    [ontology]
    source = "ontology.ttl"

    [law]
    shapes = ["shapes.ttl", "capability_pack.ttl"]
    rules = ["law_parity.n3"]
    """

    File.write!(Path.join(scratch, "ggen.toml"), manifest)

    on_exit(fn -> File.rm_rf!(scratch) end)

    %{scratch: scratch, canonical: canonical, shapes: shapes}
  end

  defp ggen_validate(scratch) do
    {_, code} =
      System.cmd("/usr/bin/env", ["ggen", "law", "validate"],
        cd: scratch,
        stderr_to_stdout: true,
        env: %{"NO_COLOR" => "1"}
      )

    code
  end

  # Writes mutated data/shapes into the scratch copies and returns the exit code.
  defp run_mutant(scratch, data, shapes) do
    File.write!(Path.join(scratch, "ontology.ttl"), data)
    File.write!(Path.join(scratch, "shapes.ttl"), shapes)
    code = ggen_validate(scratch)
    File.write!(Path.join(scratch, "ontology.ttl"), File.read!(@ontology))
    File.write!(Path.join(scratch, "shapes.ttl"), File.read!(@shapes))
    code
  end

  # Applies {from, to} replacements, failing loudly if a needle is absent so a
  # drifted ontology can never make a mutation silently vacuous.
  defp substitute(text, pairs, label) do
    Enum.reduce(pairs, text, fn {from, to}, acc ->
      assert String.contains?(acc, from),
             "mutation needle not found (#{label}): #{inspect(from)}"

      String.replace(acc, from, to, global: false)
    end)
  end

  # Standard two-leg falsifier: canonical shapes refuse the mutant, the
  # weakened clause admits it.
  defp assert_refused_and_flips(
         %{scratch: scratch, canonical: canonical, shapes: shapes},
         data_pairs,
         shape_pairs,
         label
       ) do
    mutant = substitute(canonical, data_pairs, label)
    weakened_shapes = substitute(shapes, shape_pairs, label <> " (weaken)")

    assert run_mutant(scratch, mutant, shapes) != 0,
           "#{label}: canonical profile admitted the mutant; the pin is vacuous"

    assert run_mutant(scratch, mutant, weakened_shapes) == 0,
           "#{label}: weakened profile still refused; the refusal does not come from the clause under test"
  end

  # ---------------------------------------------------------------------------
  # Contract-string pins (S12: names are the contract)
  # ---------------------------------------------------------------------------

  @contract_needles [
    # GAP-05 plan states (exact cross-repo strings)
    "ap:planState \"Art25_NoticeIssued\"",
    "ap:planState \"Art25_TransitionWindow\"",
    "ap:planState \"Art30_OpenExportIngest\"",
    "ap:planState \"Art25_RetrievalAndErasure\"",
    # GAP-05 statutory clocks
    "ap:maxDuration \"P2M\"^^xsd:duration",
    "ap:maxDuration \"P30D\"^^xsd:duration",
    "ap:durationWorkingDays 14",
    "ap:extensionMax \"P7M\"^^xsd:duration",
    "ap:minDuration \"P30D\"^^xsd:duration",
    "ap:chargeFreeFrom \"2027-01-12\"^^xsd:date",
    "ap:chargeAmount 0.00",
    "ap:cpkFloor 2.0",
    # GAP-04 saga surfaces and roles
    "ap:fmamOpcode \"0x0101\"",
    "ap:fmamOpcode \"0x0404\"",
    "ap:fmamOpcode \"0x0505\"",
    "ap:fmamOpcode \"0x0701\"",
    "ap:fmamOpcode \"0x0803\"",
    "ap:fmamOpcode \"0x041F\"",
    "ap:flagName \"FLAG_BREAK_GLASS\"",
    "ap:setsFlagBit 6",
    "ap:requiresCredentialRole \"primary_hw\"",
    "ap:requiresCredentialRole \"backup_hw\"",
    "ap:requiresCredentialRole \"break_glass_vault\"",
    "ap:quorumKind \"k_of_n\"",
    "ap:witnessOpcode \"0x0101\"",
    "ap:witnessFormat \"pccf736\"",
    "ap:cloudRecoveryPath \"none\"",
    "ap:severity \"critical\"",
    "ap:logFormat \"ocel2\"",
    # Compensation vocabulary and the FOND outcome strings
    "ap:compensatedBy ",
    "ap:authorizedBy ",
    "rdfs:label \"ALIVE\"",
    "rdfs:label \"REFUTED\"",
    "rdfs:label \"BLOCKED\"",
    "@prefix odrl: <http://www.w3.org/ns/odrl/2/>"
  ]

  test "the canonical ontology carries every GAP-04/GAP-05 contract string verbatim" do
    source = File.read!(@ontology)

    for needle <- @contract_needles do
      assert String.contains?(source, needle), "missing contract string: #{needle}"
    end
  end

  test "the canonical ontology conforms under the scratch [law] manifest", ctx do
    assert ggen_validate(ctx.scratch) == 0
  end

  # ---------------------------------------------------------------------------
  # GAP-04 falsifiers: compensation and quorum are mandatory on actuation
  # ---------------------------------------------------------------------------

  test "0x0803 rotation without ap:compensatedBy is refused; weakening minCount admits it",
       ctx do
    assert_refused_and_flips(
      ctx,
      [{"    ap:compensatedBy ap:RestorePriorPrfCommitment ;\n", ""}],
      [
        {"sh:path ap:compensatedBy ;\n        sh:minCount 1 ;",
         "sh:path ap:compensatedBy ;\n        sh:minCount 0 ;"}
      ],
      "rotation uncompensated"
    )
  end

  test "0x0505 nullifier burn without ap:authorizedBy (quorum) is refused; weakening minCount admits it",
       ctx do
    assert_refused_and_flips(
      ctx,
      [
        {"    ap:fmamOpcode \"0x0505\" ;\n    ap:authorizedBy ap:BreakGlassQuorumKofN ;\n",
         "    ap:fmamOpcode \"0x0505\" ;\n"}
      ],
      [
        {"sh:path ap:authorizedBy ;\n        sh:minCount 1 ;",
         "sh:path ap:authorizedBy ;\n        sh:minCount 0 ;"}
      ],
      "burn without quorum"
    )
  end

  test "0x0803 rotation without the k-of-n quorum is refused", ctx do
    assert_refused_and_flips(
      ctx,
      [
        {"    ap:fmamOpcode \"0x0803\" ;\n    ap:authorizedBy ap:BreakGlassQuorumKofN ;\n",
         "    ap:fmamOpcode \"0x0803\" ;\n"}
      ],
      [
        {"sh:path ap:authorizedBy ;\n        sh:minCount 1 ;",
         "sh:path ap:authorizedBy ;\n        sh:minCount 0 ;"}
      ],
      "rotation without quorum"
    )
  end

  test "a quorum that is not k_of_n is refused; weakening hasValue admits it", ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:quorumKind \"k_of_n\"", "ap:quorumKind \"simple_majority\""}],
      [{"sh:hasValue \"k_of_n\"", "sh:hasValue \"simple_majority\""}],
      "quorum kind drift"
    )
  end

  test "a break-glass flag other than bit 6 is refused", ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:setsFlagBit 6", "ap:setsFlagBit 9"}],
      [
        {"sh:path ap:setsFlagBit ;\n        sh:hasValue 6 ;",
         "sh:path ap:setsFlagBit ;\n        sh:hasValue 9 ;"}
      ],
      "flag bit drift"
    )
  end

  # ---------------------------------------------------------------------------
  # GAP-05 falsifiers: the statutory clocks are constraints, not prose
  # ---------------------------------------------------------------------------

  test "a notice clock longer than P2M is refused; weakening the pin admits it", ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:maxDuration \"P2M\"^^xsd:duration", "ap:maxDuration \"P3M\"^^xsd:duration"}],
      [{"sh:hasValue \"P2M\"^^xsd:duration", "sh:hasValue \"P3M\"^^xsd:duration"}],
      "notice clock violation"
    )
  end

  test "a transition clock longer than P30D is refused", ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:maxDuration \"P30D\"^^xsd:duration", "ap:maxDuration \"P45D\"^^xsd:duration"}],
      [
        {"sh:targetNode ap:Clock_Transition30Days ;\n    sh:property [\n        sh:path ap:maxDuration ;\n        sh:hasValue \"P30D\"^^xsd:duration ;",
         "sh:targetNode ap:Clock_Transition30Days ;\n    sh:property [\n        sh:path ap:maxDuration ;\n        sh:hasValue \"P45D\"^^xsd:duration ;"}
      ],
      "transition clock violation"
    )
  end

  test "a 7-working-day unfeasibility notice skips the 14-working-day window and is refused",
       ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:durationWorkingDays 14", "ap:durationWorkingDays 7"}],
      [
        {"sh:path ap:durationWorkingDays ;\n        sh:hasValue 14 ;",
         "sh:path ap:durationWorkingDays ;\n        sh:hasValue 7 ;"}
      ],
      "unfeasibility notice violation"
    )
  end

  test "an extension beyond P7M is refused", ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:extensionMax \"P7M\"^^xsd:duration", "ap:extensionMax \"P8M\"^^xsd:duration"}],
      [{"sh:hasValue \"P7M\"^^xsd:duration", "sh:hasValue \"P8M\"^^xsd:duration"}],
      "extension clock violation"
    )
  end

  test "a retrieval window shorter than P30D is refused", ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:minDuration \"P30D\"^^xsd:duration", "ap:minDuration \"P7D\"^^xsd:duration"}],
      [
        {"sh:path ap:minDuration ;\n        sh:hasValue \"P30D\"^^xsd:duration ;",
         "sh:path ap:minDuration ;\n        sh:hasValue \"P7D\"^^xsd:duration ;"}
      ],
      "retrieval window violation"
    )
  end

  test "a charge-free date other than 2027-01-12 is refused", ctx do
    assert_refused_and_flips(
      ctx,
      [
        {"ap:chargeFreeFrom \"2027-01-12\"^^xsd:date",
         "ap:chargeFreeFrom \"2028-01-12\"^^xsd:date"}
      ],
      [{"sh:hasValue \"2027-01-12\"^^xsd:date", "sh:hasValue \"2028-01-12\"^^xsd:date"}],
      "charge-free date violation"
    )
  end

  test "a plan state string drift is refused", ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:planState \"Art25_NoticeIssued\"", "ap:planState \"Art25_NoticeSkipped\""}],
      [{"sh:hasValue \"Art25_NoticeIssued\"", "sh:hasValue \"Art25_NoticeSkipped\""}],
      "plan state drift"
    )
  end

  test "a Cpk floor below 2.0 on the 0x041F requirement is refused; weakening to 1.0 admits it",
       ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:cpkFloor 2.0", "ap:cpkFloor 1.5"}],
      [
        {"sh:path ap:cpkFloor ;\n        sh:minInclusive 2.0 ;",
         "sh:path ap:cpkFloor ;\n        sh:minInclusive 1.0 ;"}
      ],
      "cpk floor violation"
    )
  end

  # ---------------------------------------------------------------------------
  # Anti-vacuity
  # ---------------------------------------------------------------------------

  test "gutting the shapes file admits the uncompensated-rotation mutant (anti-vacuity)", ctx do
    mutant =
      substitute(
        ctx.canonical,
        [{"    ap:compensatedBy ap:RestorePriorPrfCommitment ;\n", ""}],
        "anti-vacuity mutant"
      )

    empty_shapes_path = Path.join(ctx.scratch, "shapes.ttl")
    File.write!(empty_shapes_path, "# gutted\n")
    code = run_mutant(ctx.scratch, mutant, "# gutted\n")
    File.write!(empty_shapes_path, File.read!(@shapes))

    assert code == 0,
           "with gutted shapes the mutant must be admitted, proving the refusal comes from the shapes"
  end
end
