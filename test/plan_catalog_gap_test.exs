defmodule PlanCatalogGapTest do
  @moduledoc """
  Aleph wave 1 lane L20 gap-closure court: GAP-05 (EU Data Act switching plan)
  and GAP-04 (break-glass key-rotation saga) must be RUNNABLE through the
  manufactured plan catalog, not merely modelled in `ontology.ttl`.

  ## What this court proves

  1. `AshPPlan.Catalog.Plan.fetch/1` resolves both plans (they were absent from
     the manufactured catalog before the pack ontology copies were re-synced to
     the root ontology: the sync reads `<pack-dir>/ontology.ttl`, and both
     copies were stale 2026-11-18 snapshots).
  2. The EU plan's four states drive in the statutory order
     `Art25_NoticeIssued -> Art25_TransitionWindow -> Art30_OpenExportIngest ->
     Art25_RetrievalAndErasure` through the real consumption chain
     `Plan.fetch -> AshPPlan.Compiler.compile -> Reactor.run` (via
     `AshPPlan.execute/5`) with real Reactor step modules as handlers.
  3. The rotation saga drives in the lawful order quorum (0x0101) -> break-glass
     assertion (0x0701) -> critical OCEL alert (0x0404) -> post-incident review
     duty -> write-forward rotation (0x0803) -> nullifier burn (0x0505).
  4. Each statutory clock refuses its mutant exactly as the profile does: the
     same scratch-manifest `ggen law validate` harness as
     `Gap04Gap05ClosureCourtTest`, with a weaken-the-clause flip leg per mutant
     proving the refusal comes from the pin under test and not from an
     unrelated engine failure.
  5. A DO actuation step without `ap:compensatedBy` is refused, and a rotation
     without the k-of-n RONR quorum is refused.

  ## Honest scope (recorded, not hidden)

  The catalog API carries P-PLAN topology only (IRIs, labels, predecessors,
  input/output variables). Statutory clocks, quorum kinds and erasure
  artifacts are ontology constraints enforced by the profile (`ontology/
  shapes.ttl` via `ggen law validate`), NOT by the catalog or the compiler —
  test "the catalog API carries topology, not clocks" pins that boundary so
  the execution claim can never be over-read.

  Harness mechanics mirror test/gap04_gap05_closure_court_test.exs, which in
  turn mirrors test/courts/law_validate_parity_court_test.exs.
  """

  use ExUnit.Case, async: false

  @repo File.cwd!()
  @ontology Path.join(@repo, "ontology.ttl")
  @shapes Path.join(@repo, "ontology/shapes.ttl")
  @capability_pack Path.join(@repo, "ontology/capability_pack.ttl")
  @law_parity Path.join(@repo, "ontology/law_parity.n3")

  @ap "https://w3id.org/ash-pplan#"
  @eu @ap <> "EuDataActSwitching"
  @rotation @ap <> "BreakGlassKeyRotation"

  @eu_states [
    "Art25_NoticeIssued",
    "Art25_TransitionWindow",
    "Art30_OpenExportIngest",
    "Art25_RetrievalAndErasure"
  ]

  @saga_chain [
    "RonrQuorumResolution",
    "BreakGlassAssertion",
    "EmitCriticalOcelAlert",
    "CreatePostIncidentReviewDuty",
    "WriteForwardRotation",
    "BurnLeaseNullifier"
  ]

  @compensation_steps [
    "ClearBreakGlassFlag",
    "IssueFreshLeaseNullifier",
    "MarkOcelAlertSuperseded",
    "RestorePriorPrfCommitment",
    "AbortPostIncidentReviewDuty"
  ]

  # A real Reactor step (the compiler's public contract: step behavior is
  # caller-supplied; Reactor is the executor). It records the step IRI into a
  # per-test ETS ordered set with an atomic sequence counter, so completion
  # order is observable without faking any collaborator.
  defmodule Recorder do
    use Reactor.Step

    @impl true
    def run(_arguments, context, _options) do
      %{table: table} = context.l20_plan_catalog_gap
      seq = :ets.update_counter(table, :seq, {2, 1}, {:seq, 0})
      true = :ets.insert(table, {seq, context.ash_pplan.step_iri})
      {:ok, context.ash_pplan.step_iri}
    end
  end

  # ---------------------------------------------------------------------------
  # Catalog + execution half
  # ---------------------------------------------------------------------------

  defp local(iri), do: iri |> String.split("#", parts: 2) |> List.last()

  defp handlers_for(plan),
    do: Map.new(plan.steps, fn step -> {step.iri, Recorder} end)

  # Walks the single predecessor chain of a linear plan: the unique root
  # first, then the unique step whose predecessors name the previous step.
  # Refuses to invent order (asserts the chain is unbroken and total).
  defp lawful_order(plan) do
    root = Enum.find(plan.steps, &(&1.predecessors == []))
    assert root != nil, "linear plan has no root step"

    chain_from(plan, root.iri, [root.iri])
  end

  defp chain_from(plan, prev, acc) when length(acc) < length(plan.steps) do
    next = Enum.find(plan.steps, &(&1.predecessors == [prev]))

    assert next != nil, "predecessor chain broken at #{inspect(prev)}"

    chain_from(plan, next.iri, acc ++ [next.iri])
  end

  defp chain_from(_plan, _prev, acc), do: acc

  defp execute_plan(plan_iri, run_id) do
    plan = AshPPlan.Catalog.Plan.fetch(plan_iri)
    assert %{} = plan, "#{plan_iri} must be in the manufactured catalog"

    table = :ets.new(:l20_completion, [:ordered_set, :public])

    context = %{l20_plan_catalog_gap: %{table: table}}

    {{:ok, result}, receipt} =
      AshPPlan.execute(plan_iri, handlers_for(plan), %{test_pid: self()}, context, run_id: run_id)

    completion =
      table
      |> :ets.tab2list()
      |> Enum.reject(&match?({:seq, _}, &1))
      |> Enum.sort()
      |> Enum.map(&elem(&1, 1))

    {completion, result, receipt}
  end

  test "both gap plans are in the manufactured catalog with their full step graphs" do
    eu = AshPPlan.Catalog.Plan.fetch(@eu)
    rotation = AshPPlan.Catalog.Plan.fetch(@rotation)

    assert %{} = eu
    assert %{} = rotation

    assert eu.label == "EU Data Act Chapter VI switching"
    assert rotation.label == "Break-glass key-rotation saga"

    assert MapSet.new(Enum.map(eu.steps, &local(&1.iri))) == MapSet.new(@eu_states)

    # step counts are derived from the canonical graph's isStepOfPlan edges,
    # never typed: the catalog must mirror the ontology edge-for-edge
    ontology = File.read!(Path.expand("ontology.ttl", File.cwd!()))

    for {plan, expected_locals} <- [
          {eu, @eu_states},
          {rotation, @saga_chain ++ @compensation_steps}
        ] do
      local = plan.iri |> String.split("#", parts: 2) |> List.last()
      edge_needle = "p-plan:isStepOfPlan ap:" <> local

      edge_iris =
        ontology
        |> String.split(edge_needle, trim: true)
        |> length()
        |> Kernel.-(1)

      assert length(plan.steps) == edge_iris,
             "catalog step count (#{length(plan.steps)}) != ontology isStepOfPlan edges (#{edge_iris})"
    end

    assert MapSet.new(Enum.map(rotation.steps, &local(&1.iri))) ==
             MapSet.new(@saga_chain ++ @compensation_steps)

    # variable flow is real: each non-root state consumes its predecessor's
    # declared output variable by catalog IRI
    transition = Enum.find(eu.steps, &(local(&1.iri) == "Art25_TransitionWindow"))
    notice = Enum.find(eu.steps, &(local(&1.iri) == "Art25_NoticeIssued"))

    assert transition.predecessors == [notice.iri]
    assert transition.inputs == [@ap <> "VarSwitchNotice"]
    assert transition.outputs == [@ap <> "VarTransitionResult"]

    burn = Enum.find(rotation.steps, &(local(&1.iri) == "BurnLeaseNullifier"))
    rotation_step = Enum.find(rotation.steps, &(local(&1.iri) == "WriteForwardRotation"))

    assert burn.predecessors == [rotation_step.iri]
    assert burn.inputs == [@ap <> "VarReplacementCommitment"]
    assert burn.outputs == [@ap <> "VarNullifierBurned"]
  end

  test "the EU plan compiles in exactly the statutory state order" do
    plan = AshPPlan.Catalog.Plan.fetch(@eu)
    {:ok, reactor} = AshPPlan.Compiler.compile(@eu, handlers_for(plan))

    assert is_map(reactor)

    order = lawful_order(plan)
    assert Enum.map(order, &local/1) == @eu_states
  end

  test "the EU plan executes Art25_NoticeIssued -> ... -> Art25_RetrievalAndErasure in order" do
    {completion, result, receipt} = execute_plan(@eu, "l20-eu-switching")

    assert Enum.map(completion, &local/1) == @eu_states,
           "completion order diverged from the statutory order: #{inspect(Enum.map(completion, &local/1))}"

    assert receipt.plan_iri == @eu
    # single terminal: the erasure state's result is the run result
    assert local(result) == "Art25_RetrievalAndErasure"
  end

  test "the rotation saga executes quorum -> 0x0701 -> 0x0404 -> duty -> 0x0803 -> 0x0505 in order" do
    {completion, _result, receipt} = execute_plan(@rotation, "l20-break-glass-rotation")

    chain_iris = Enum.map(@saga_chain, &(@ap <> &1))
    chain_completion = Enum.filter(completion, &(&1 in chain_iris))

    assert Enum.map(chain_completion, &local/1) == @saga_chain,
           "saga order diverged: #{inspect(Enum.map(chain_completion, &local/1))}"

    assert receipt.plan_iri == @rotation

    # every catalogued compensation step also ran (handlers are mandatory for
    # the whole plan; compensation scheduling is Reactor/ontology vocabulary)
    compensation = Enum.map(completion -- chain_iris, &local/1)
    assert MapSet.new(compensation) == MapSet.new(@compensation_steps)
  end

  test "the catalog API carries topology, not clocks (honest boundary pin)" do
    eu = AshPPlan.Catalog.Plan.fetch(@eu)

    for step <- eu.steps do
      refute Map.has_key?(step, :statutory_clock)
      refute Map.has_key?(step, :requires_artifact)
      assert Enum.all?(step.predecessors, &is_binary/1)
    end
  end

  # ---------------------------------------------------------------------------
  # Profile-refusal half: the clocks refuse their mutants exactly as the
  # profile does (same harness as Gap04Gap05ClosureCourtTest)
  # ---------------------------------------------------------------------------

  setup do
    scratch = Path.join(@repo, "tmp/l20-gap-court-#{System.system_time(:native)}")
    File.mkdir_p!(scratch)

    canonical = File.read!(@ontology)
    shapes = File.read!(@shapes)

    File.write!(Path.join(scratch, "ontology.ttl"), canonical)
    File.write!(Path.join(scratch, "shapes.ttl"), shapes)
    File.write!(Path.join(scratch, "capability_pack.ttl"), File.read!(@capability_pack))
    File.write!(Path.join(scratch, "law_parity.n3"), File.read!(@law_parity))

    manifest = """
    [project]
    name = "ash_pplan_l20_gap_court"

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
    {out, code} =
      System.cmd("/usr/bin/env", ["ggen", "law", "validate"],
        cd: scratch,
        stderr_to_stdout: true,
        env: %{"NO_COLOR" => "1"}
      )

    if code != 0,
      do:
        IO.puts(
          "== ggen law validate returned non-zero (#{scratch}); the leg-1 refusal is expected, a leg-2 non-zero means profile drift ==\n#{out}"
        )

    code
  end

  defp run_mutant(scratch, data, shapes) do
    File.write!(Path.join(scratch, "ontology.ttl"), data)
    File.write!(Path.join(scratch, "shapes.ttl"), shapes)
    code = ggen_validate(scratch)
    File.write!(Path.join(scratch, "ontology.ttl"), File.read!(@ontology))
    File.write!(Path.join(scratch, "shapes.ttl"), File.read!(@shapes))
    code
  end

  defp substitute(text, pairs, label) do
    Enum.reduce(pairs, text, fn {from, to}, acc ->
      assert String.contains?(acc, from),
             "mutation needle not found (#{label}): #{inspect(from)}"

      String.replace(acc, from, to, global: false)
    end)
  end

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

  # --- GAP-05 statutory-clock falsifiers ---

  test "notice clock over two months (Art. 25(2)(d)) is refused; weakening the pin admits it",
       ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:maxDuration \"P2M\"^^xsd:duration", "ap:maxDuration \"P3M\"^^xsd:duration"}],
      [{"sh:hasValue \"P2M\"^^xsd:duration", "sh:hasValue \"P3M\"^^xsd:duration"}],
      "notice clock violation"
    )
  end

  test "transition over 30 days (Art. 25(2)(a)) is refused; weakening the pin admits it", ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:maxDuration \"P30D\"^^xsd:duration", "ap:maxDuration \"P45D\"^^xsd:duration"}],
      [
        {"sh:path ap:maxDuration ;\n        sh:hasValue \"P30D\"^^xsd:duration ;",
         "sh:path ap:maxDuration ;\n        sh:hasValue \"P45D\"^^xsd:duration ;"}
      ],
      "transition clock violation"
    )
  end

  test "an unfeasibility notice shorter than the 14 working days of Art. 25(4) is refused",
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

  test "an extension beyond seven months is refused", ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:extensionMax \"P7M\"^^xsd:duration", "ap:extensionMax \"P8M\"^^xsd:duration"}],
      [{"sh:hasValue \"P7M\"^^xsd:duration", "sh:hasValue \"P8M\"^^xsd:duration"}],
      "extension clock violation"
    )
  end

  test "a retrieval window under 30 days (Art. 25(2)(g)) is refused", ctx do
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

  test "a retrieval step without the complete-erasure certificate (Art. 25(2)(h)) is refused",
       ctx do
    assert_refused_and_flips(
      ctx,
      [{"    ap:requiresArtifact ap:ErasureCertificateAodFossil ;\n", ""}],
      [
        # weaken exactly the retrieval-step pin: sh:hasValue -> sh:minCount 0
        # (the needle is anchored on this shape's unique message text, since
        # ap:ErasureDutyShape carries the same path/hasValue pair)
        {
          "        sh:path ap:requiresArtifact ;\n        sh:hasValue ap:ErasureCertificateAodFossil ;\n        sh:message \"The retrieval-and-erasure step",
          "        sh:path ap:requiresArtifact ;\n        sh:minCount 0 ;\n        sh:message \"The retrieval-and-erasure step"
        }
      ],
      "missing erasure certificate"
    )
  end

  test "a non-zero switching charge dated on or after 2027-01-12 (Art. 29(1)) is refused",
       ctx do
    assert_refused_and_flips(
      ctx,
      [{"ap:chargeAmount 0.00", "ap:chargeAmount 0.01"}],
      [
        {"sh:path ap:chargeAmount ;\n        sh:minInclusive 0.0 ;\n        sh:maxInclusive 0.0 ;",
         "sh:path ap:chargeAmount ;\n        sh:minInclusive 0.0 ;\n        sh:maxInclusive 1.0 ;"}
      ],
      "switching charge violation"
    )
  end

  # --- GAP-04 saga falsifiers ---

  test "a DO rotation step lacking compensatedBy is refused; weakening minCount admits it",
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

  test "a rotation without the k-of-n quorum (no authorizedBy) is refused", ctx do
    assert_refused_and_flips(
      ctx,
      [
        # remove ONLY the quorum authorization; keep the 0x0803 opcode line so
        # the residual violations can only come from the quorum clause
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
end
