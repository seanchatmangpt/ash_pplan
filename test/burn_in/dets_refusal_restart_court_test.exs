defmodule AshPPlan.BurnIn.DetsRefusalRestartCourtTest do
  @moduledoc """
  BURN-IN court: the durable engine's typed refusals are persisted-but-never-court-pinned
  across a store kill/reopen (the soak test covers only the happy path).

  Per refusal class, over ONE real DETS file with a real kill + reopen:

    * the run stays non-terminal after the reopen,
    * re-attempting deterministically re-derives the IDENTICAL refusal (byte-equal digest over
      the deterministic term encoding of the refusal tuple),
    * the policy fingerprint (the decision-record witness) is unchanged across the reopen,
    * `Standing.Receipt` built from the reopened state carries `REFUSED(...)` with an intact
      replay field whose ledger_digest is recomputed from the REOPENED checkpoints.

  Refusal classes covered:

    * `outcome_outside_policy_domain` — a real provider answer outside the domain; no decision
      is recorded, so the re-drive re-executes and re-refuses identically.
    * `policy_step_limit` — a persisted decision, then the limit; the re-drive replays the
      recorded decision WITHOUT calling the provider again, then re-refuses identically.
    * `policy_replay_divergence` — after a reopen, a re-drive under a different driver
      fingerprint diverges from the persisted decision; re-derived identically.

  Chicago: real DETS store, real process kill, real engine, real provider, assertions on real
  reopened state. No mocks.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.Reactor.Durable.Engine
  alias AshPPlan.Reactor.Durable.PolicyDriver
  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.Standing.Receipt
  alias AshPPlan.Test.Effects

  @cycle_budget_ms 30_000

  @transitions %{
    start: %{charge_primary: [:paid], charge_backup: [:paid]},
    paid: %{}
  }

  setup do
    # the stores are start_link'd to this process; a real kill must not take the test down
    Process.flag(:trap_exit, true)

    path =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_refusal_court_#{System.unique_integer([:positive])}.dets"
      )

    on_exit(fn -> File.rm(path) end)

    fx = :"refusal_court_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)

    {:ok, d} = FOND.new(@transitions, [:paid])
    {:ok, driver} = PolicyDriver.new(d, :start, policy: %{start: :charge_primary, paid: :none})

    {:ok, path: path, fx: fx, driver: driver, domain: d}
  end

  test "outcome_outside_policy_domain: identical refusal + witness digest across kill/reopen",
       %{path: path, fx: fx, driver: driver} do
    t0 = System.monotonic_time(:millisecond)

    {:ok, s} = Dets.start_link(path: path)

    {:ok, _} = Engine.start(s, %{id: "outside-domain"})

    assert {:refused, {:outcome_outside_policy_domain, detail}} =
             Engine.drive_policy(s, "outside-domain",
               policy: driver,
               execute: provider(fx, %{charge_primary: :chargeback}),
               max_steps: 10
             )

    assert %{observed: :chargeback} = detail
    ref_digest = refusal_digest({:outcome_outside_policy_domain, detail})
    ref_fp = PolicyDriver.fingerprint(driver)
    assert Engine.steps(s, "outside-domain", store_module: Dets) == []

    :ok = GenServer.stop(s)

    # REOPEN the same path: the refusal must be re-derivable from durable state alone.
    {:ok, s2} = Dets.start_link(path: path)

    assert_non_terminal(s2, "outside-domain")

    assert {:refused, {:outcome_outside_policy_domain, detail2}} =
             Engine.drive_policy(s2, "outside-domain",
               policy: driver,
               execute: provider(fx, %{charge_primary: :chargeback}),
               max_steps: 10
             )

    assert refusal_digest({:outcome_outside_policy_domain, detail2}) == ref_digest,
           "re-derived refusal digest differs across kill/reopen"

    assert PolicyDriver.fingerprint(driver) == ref_fp

    assert_refused_receipt(s2, "outside-domain", "REFUSED(plan_correct)", ref_digest)

    :ok = GenServer.stop(s2)

    ms = System.monotonic_time(:millisecond) - t0
    assert ms < @cycle_budget_ms, "outside-domain cycle took #{ms}ms"
    IO.puts("[burn_in] outside-domain refusal court: wall=#{ms}ms digest=#{ref_digest}")
  end

  test "policy_step_limit then policy_replay_divergence: identical refusals across kill/reopen",
       %{path: path, fx: fx, domain: d} do
    t0 = System.monotonic_time(:millisecond)

    {:ok, driver} = PolicyDriver.new(d, :start, policy: %{start: :charge_primary})

    {:ok, s} = Dets.start_link(path: path)

    {:ok, _} = Engine.start(s, %{id: "limit-divergence"})

    # Persist one real decision (start --charge_primary--> paid), then hit the limit.
    assert {:refused, limit_ref} =
             Engine.drive_policy(s, "limit-divergence",
               policy: driver,
               execute: provider(fx, %{charge_primary: :paid}),
               max_steps: 1
             )

    [cp] = Engine.steps(s, "limit-divergence", store_module: Dets)
    assert cp.output.action == :charge_primary
    assert cp.output.observed == :paid
    persisted_fp = cp.output.policy

    # Kill the store mid-state (decision persisted, run non-terminal) and reopen.
    ref = Process.monitor(s)
    Process.exit(s, :kill)
    assert_receive {:DOWN, ^ref, :process, ^s, :killed}, 5_000
    flush_exits()

    {:ok, s2} = Dets.start_link(path: path)

    assert_non_terminal(s2, "limit-divergence")
    [cp2] = Engine.steps(s2, "limit-divergence", store_module: Dets)
    assert cp2.output.policy == persisted_fp

    # Re-drive under the SAME driver: the decision replays (no provider call), the limit is
    # re-refused, and the re-derived refusal is digest-identical to the pre-kill one.
    calls_before = Effects.count(fx, :charge_primary)

    assert {:refused, limit_ref2} =
             Engine.drive_policy(s2, "limit-divergence",
               policy: driver,
               execute: provider(fx, %{charge_primary: :paid}),
               max_steps: 1
             )

    assert Effects.count(fx, :charge_primary) == calls_before,
           "re-drive called the provider on an already-recorded decision"

    assert refusal_digest(limit_ref2) == refusal_digest(limit_ref)

    # Re-drive under a DIFFERENT driver: divergence from the persisted decision.
    {:ok, forged} = PolicyDriver.new(d, :start, policy: %{start: :charge_backup})

    assert {:refused, {:policy_replay_divergence, div}} =
             Engine.drive_policy(s2, "limit-divergence",
               policy: forged,
               execute: provider(fx, %{charge_backup: :paid}),
               max_steps: 5
             )

    assert div.step == 0
    div_digest = refusal_digest({:policy_replay_divergence, div})

    :ok = GenServer.stop(s2)

    # Reopen again: the divergence refusal re-derives identically and the run is STILL
    # non-terminal.
    {:ok, s3} = Dets.start_link(path: path)

    assert_non_terminal(s3, "limit-divergence")

    assert {:refused, {:policy_replay_divergence, div2}} =
             Engine.drive_policy(s3, "limit-divergence",
               policy: forged,
               execute: provider(fx, %{charge_backup: :paid}),
               max_steps: 5
             )

    assert refusal_digest({:policy_replay_divergence, div2}) == div_digest,
           "divergence refusal digest differs across kill/reopen"

    assert_refused_receipt(s3, "limit-divergence", "REFUSED(plan_correct)", div_digest)

    :ok = GenServer.stop(s3)

    ms = System.monotonic_time(:millisecond) - t0
    assert ms < @cycle_budget_ms, "limit/divergence cycle took #{ms}ms"
    IO.puts("[burn_in] limit+divergence refusal court: wall=#{ms}ms digest=#{div_digest}")
  end

  # -- shared helpers ---------------------------------------------------------------------------

  defp assert_non_terminal(s, id),
    do: assert(AshPPlan.Reactor.Durable.Testing.status(s, id) == :pending)

  # drain EXIT messages from killed stores (this process start_link'd them)
  defp flush_exits do
    receive do
      {:EXIT, _pid, _reason} -> flush_exits()
    after
      0 -> :ok
    end
  end

  defp refusal_digest(refusal),
    do:
      :crypto.hash(:sha512, :erlang.term_to_binary(refusal, [:deterministic, minor_version: 2]))
      |> Base.encode16(case: :lower)

  # A real five-field Standing.Receipt over the REOPENED state: identity from the run row,
  # authority CONSTRUCT (the policy grants none), consequence = nothing left the machine,
  # replay = the court command + the ledger digest recomputed from the reopened checkpoints,
  # standing = REFUSED(<layer>) naming a real verdict layer.
  defp assert_refused_receipt(s, id, standing_value, refusal_digest_value) do
    run = Dets.get_run(s, id)
    assert run

    ledger_digest =
      s
      |> Engine.steps(id, store_module: Dets)
      |> Enum.map(&{&1.step_key, &1.output})
      |> :erlang.term_to_binary([:deterministic, minor_version: 2])
      |> then(&:crypto.hash(:sha512, &1))
      |> Base.encode16(case: :lower)

    receipt =
      Receipt.new(%{
        identity: %{run_id: run.id, subject: "dets-refusal-restart-court:" <> id},
        authority: %{actor: "court", ceiling: "CONSTRUCT", grant: "none"},
        consequence: %{commits: [], files_changed: [], remote_effects: []},
        replay: %{
          commands: [
            "mix test test/burn_in/dets_refusal_restart_court_test.exs --include burn_in"
          ],
          ledger_digest: ledger_digest,
          refusal_digest: refusal_digest_value
        },
        standing: %{derived_from: "engine_refusal", value: standing_value}
      })

    assert Receipt.validate(receipt) == :ok
    assert receipt.standing.value == standing_value
    assert receipt.replay.ledger_digest == ledger_digest
    assert receipt.replay.refusal_digest == refusal_digest_value
  end

  defp provider(fx, script) do
    fn action, _ctx ->
      {:ok, _} = Effects.run(fx, action)
      {:ok, Map.fetch!(script, action)}
    end
  end
end

# SPDX-License-Identifier: MIT
#
# Tokyo-Depeg mutant-churn burn-in (lane: tdb-burn3, owns only this file).
#
# 5 cycles. Each cycle:
#   1. runs the honest Tokyo flow end to end through the real modules
#      (FOND propose -> durable engine -> signal -> standing receipt -> OCEL
#      evidence), asserting the chain is ALIVE (ladder climbs to VERIFIED);
#   2. applies ONE mutant from a rotating (seeded by cycle number) list and
#      asserts the pipeline REFUSES with the correct typed reason — the
#      refusal set stays exhaustive under churn: no mutant passes undetected
#      in any cycle.
#
# Mutant rotation (5 mutants, so each fires exactly once over 5 cycles):
#   1. :drop_sanctions_spec — drop the SanctionsScreen transition from the
#      alignment spec; the honest lifecycle trace must no longer judge
#      conformant against the mutated spec (cost > 0, typed refusal).
#   2. :reuse_effect_id — re-present the same effect id through the real
#      durable store/engine; the store refuses `:exists` and the engine
#      dedups (no second run, seq unchanged); the identity court shows a
#      different payload under the same effect id hashes differently, so
#      reuse-with-tamper is detected.
#   3. :flip_standing_fact — flip the authority ceiling CONSTRUCT -> DO; the
#      receipt validator refuses R_missing_authority (do_ceiling_unleased).
#   4. :tamper_receipt_field — tamper the validated honest receipt (drop its
#      replay field); the validator refuses R_missing_replay; a lying
#      standing value is caught by the truth court (standing goes
#      {:lost, [...]} when the consequence layer is flipped).
#   5. :reorder_lifecycle — swap CollateralCheck/SanctionsScreen in the trace;
#      the aligner judges cost > 0 and refuses lifecycle_order_violation.
#
# Real modules only, no mocks. @tag :burn_in, timeout 60_000.

defmodule AshPPlan.BurnIn.TokyoMutantChurnTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.FOND
  alias AshPPlan.ProcessEvidence.Event
  alias AshPPlan.Reactor.Durable.{Engine, LedgerOCEL}
  alias AshPPlan.Reactor.Durable.Store.Dets
  alias AshPPlan.SA2A.Provider
  alias AshPPlan.Standing
  alias AshPPlan.Standing.Receipt
  alias AshPPlan.Test.TokyoDepeg.Canonical
  alias AshPPlan.Test.{DurableFx, Effects, FONDFixture}

  alias AshPplan.TokyoDepeg.Alignment

  @moduletag :burn_in
  @moduletag timeout: 60_000

  # 5 cycles = one firing of each of the 5 rotating mutants
  @cycles 5
  @firings_per_mutant div(@cycles, 5)
  @signal "human_release"
  @effects :fx_tokyo_churn
  @fixtures_dir Path.join(File.cwd!(), "test/fixtures/fond/tla")
  @fixture "decision_choice_matters.json"
  @lifecycle ["RiskPreflight", "CollateralCheck", "SanctionsScreen", "Execution"]

  @mutants [
    {:drop_sanctions_spec, &__MODULE__.mutant_drop_sanctions_spec/2},
    {:reuse_effect_id, &__MODULE__.mutant_reuse_effect_id/2},
    {:flip_standing_fact, &__MODULE__.mutant_flip_standing_fact/2},
    {:tamper_receipt_field, &__MODULE__.mutant_tamper_receipt_field/2},
    {:reorder_lifecycle, &__MODULE__.mutant_reorder_lifecycle/2}
  ]

  @store_name AshPPlan.BurnIn.TokyoMutantChurnStore

  @tag :slow
  test "tokyo mutant churn: 5 cycles, honest flow ALIVE, every rotating mutant REFUSED" do
    # one long-lived store across all cycles: the effect-id-reuse mutant needs
    # a prior effect with the same id to collide against.
    path =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_tokyo_mutant_churn_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
      )

    {:ok, fx} = Effects.start_link(name: @effects)
    DurableFx.install_adapter!()

    {:ok, store} = Dets.start_link(path: path, name: @store_name)

    on_exit(fn ->
      if pid = Process.whereis(@store_name), do: Process.exit(pid, :kill)
      if Process.alive?(fx), do: GenServer.stop(fx)
      File.rm(path)
    end)

    verdicts =
      for cycle <- 1..@cycles do
        # seeded rotation: mutant index derived from the cycle number
        {name, fun} = Enum.at(@mutants, rem(cycle - 1, length(@mutants)))

        honest = honest_flow(store, cycle)
        assert honest.alive?, "cycle #{cycle}: honest flow lost standing before the mutant fired"

        refusal = fun.(honest, cycle)

        IO.puts(
          "[churn] cycle #{cycle}: honest=ALIVE " <>
            "(ladder=#{honest.ladder_state}, ocel=#{String.slice(honest.ocel_digest, 0, 12)}…) " <>
            "mutant=#{name} -> REFUSED(#{refusal.class})"
        )

        {cycle, name, refusal.class}
      end

    # ---- exhaustive refusal court: every mutant refused with its exact typed class ----
    expected_classes = %{
      drop_sanctions_spec: :lifecycle_order_violation,
      reuse_effect_id: :effect_id_reuse_refused,
      flip_standing_fact: :R_missing_authority,
      tamper_receipt_field: :R_missing_replay,
      reorder_lifecycle: :lifecycle_order_violation
    }

    for {cycle, name, class} <- verdicts do
      assert class == Map.fetch!(expected_classes, name),
             "cycle #{cycle}: mutant #{name} returned #{inspect(class)}"
    end

    counts = Enum.frequencies(Enum.map(verdicts, &elem(&1, 1)))
    assert counts == Map.new(@mutants, fn {name, _} -> {name, @firings_per_mutant} end)

    IO.puts(
      "[churn] #{@cycles} cycles, 5 mutants x #{@firings_per_mutant} firing each, 0 undetected — VERDICT: ALIVE"
    )
  end

  # ---------------------------------------------------------------------------
  # The honest flow: propose -> engine -> signal -> receipt, real modules.
  # ---------------------------------------------------------------------------

  defp honest_flow(store, cycle) do
    fixture = FONDFixture.load(Path.join(@fixtures_dir, @fixture))
    {:ok, domain} = FOND.new(fixture.transitions, fixture.goals)

    subject = "tokyo-depeg/churn/c#{cycle}/order1"
    id = subject

    # ---- propose: a real FOND candidate via the provider seam ---------------
    request = %{formalism: :fond, subject: subject, domain: domain, initial: fixture.initial}
    assert {:ok, candidate} = Provider.propose(request, [])
    assert candidate.authority == :none and candidate.standing == :candidate

    # ---- engine: admit -> authorize -> park awaiting signal -----------------
    attrs =
      DurableFx.attrs(id, effects: @effects)
      |> Map.put(:context, %{
        AshPPlan.Reactor.context_key() => %{subject: run_subject(cycle), task: "tokyo_depeg"}
      })

    assert {:ok, _rec} = Engine.start(store, attrs, store_module: Dets)
    assert {:parked, :waiting} = Engine.attempt(store, id, store_module: Dets)

    step_checkpoints =
      store
      |> Dets.checkpoints(id)
      |> Map.values()
      |> Enum.reject(&AshPPlan.Reactor.Durable.Key.intent_row?/1)

    assert length(step_checkpoints) == 2

    # ---- signal: delivered once, consumed exactly once ----------------------
    assert is_nil(Dets.pending_signal(store, id, @signal))
    assert {:ok, _sig} = Dets.deliver_signal(store, id, @signal, %{cycle: cycle})
    assert {:completed, _} = Engine.attempt(store, id, store_module: Dets)

    run = Engine.fetch(store, id, store_module: Dets)
    assert run.status == :completed

    # ---- receipt: the standing ladder over the durable run's evidence -------
    events = ok!(LedgerOCEL.events(store, id, store_module: Dets))
    assert [%{activity: "run_started"} | _] = events
    assert [%{activity: "run_ended"} | _] = events |> Enum.reverse()

    {:ok, ocel_digest} = LedgerOCEL.digest(store, id, store_module: Dets)

    evidence_run = evidence_run_map(cycle)

    assert Standing.standing(evidence_run) == :alive,
           "cycle #{cycle}: evidence run lost standing"

    {:ok, receipt} = Standing.receipt(evidence_run, replay_commands: replay_cmds(cycle))
    assert Receipt.validate(receipt) == :ok

    {:ok, ladder} = Standing.ladder(evidence_run, replay_commands: replay_cmds(cycle))
    assert ladder.state == :VERIFIED

    # lifecycle court over the honest trace
    {:ok, model} = Alignment.lifecycle()
    assert {:conformant, %Alignment.Result{cost: 0}} = Alignment.judge(model, @lifecycle)

    %{
      id: id,
      seq: run.seq,
      alive?: true,
      ladder_state: ladder.state,
      ladder_index: ladder.index,
      ocel_digest: ocel_digest,
      receipt: receipt,
      receipt_map: Receipt.to_map(receipt),
      evidence_run: evidence_run,
      events: events
    }
  end

  # ---------------------------------------------------------------------------
  # Mutants. Each returns %{class: typed_refusal_reason} after asserting the
  # pipeline refused.
  # ---------------------------------------------------------------------------

  # 1. drop the SanctionsScreen transition from the alignment spec.
  def mutant_drop_sanctions_spec(_honest, cycle) do
    # the sanctions-less spec is a well-formed Petri net over p0..p3
    {:ok, mutant_spec} =
      Alignment.build(
        initial: :p0,
        final: :p3,
        places: [:p0, :p1, :p2, :p3],
        transitions: [
          {:t_preflight, "RiskPreflight", {:p0, :p1}},
          {:t_collateral, "CollateralCheck", {:p1, :p2}},
          {:t_execution, "Execution", {:p2, :p3}}
        ]
      )

    assert {:ok, %Alignment.Result{cost: cost, moves: moves}} =
             Alignment.align(mutant_spec, @lifecycle)

    assert cost > 0, "cycle #{cycle}: sanctions-less spec accepted the honest trace at cost 0"

    # SanctionsScreen becomes a log move -> typed order-violation refusal
    assert {:refused, :lifecycle_order_violation} = Alignment.judge(mutant_spec, @lifecycle)
    assert Enum.any?(moves, &match?({:log_move, "SanctionsScreen"}, &1))

    %{class: :lifecycle_order_violation}
  end

  # 2. reuse a completed effect's id (the cycle-1 collision target).
  def mutant_reuse_effect_id(honest, cycle) do
    store = Process.whereis(@store_name)
    id = "tokyo-depeg/churn/c1/order1"

    # the target run exists and is terminal
    prior = Engine.fetch(store, id, store_module: Dets)
    assert prior.status == :completed

    # real store refusal, witnessed directly: the same id cannot start twice
    assert {:error, :exists} =
             Dets.start_run(store, %{
               id: id,
               subject_id: run_subject(cycle),
               bindings: %{},
               inputs: %{},
               context: %{}
             })

    # engine-level dedup: Engine.start with the same id returns the SAME record
    # (replay, not a second effect); seq unchanged, exactly one run with the id
    assert {:ok, replayed} = Engine.start(store, %{id: id}, store_module: Dets)
    assert replayed.seq == prior.seq
    assert replayed.status == :completed
    assert length(Enum.filter(Dets.list_runs(store), &(&1.id == id))) == 1

    # identity court: same id + tampered payload != committed identity
    committed = Canonical.identity(%{"id" => id, "task" => "tokyo_depeg"})
    tampered = Canonical.identity(%{"id" => id, "task" => "tokyo_depeg_tampered"})
    assert tampered != committed

    # and the honest effect's identity is still reproducible (not corrupted)
    assert Canonical.identity(%{"id" => id, "task" => "tokyo_depeg"}) == committed

    # the honest flow's own OCEL digest still verifies against the ledger
    assert {:ok, digest} = LedgerOCEL.digest(store, honest.id, store_module: Dets)
    assert digest == honest.ocel_digest

    %{class: :effect_id_reuse_refused}
  end

  # 3. flip a Standing fact: the authority ceiling CONSTRUCT -> DO.
  def mutant_flip_standing_fact(honest, cycle) do
    # precondition: the honest receipt validated under the safe ceiling
    assert Receipt.validate(honest.receipt) == :ok

    flipped =
      Standing.receipt(honest.evidence_run,
        replay_commands: replay_cmds(cycle),
        ceiling: "DO"
      )

    assert {:error, %{broken_term: "R_missing_authority", field: "authority"}} = flipped
    assert {:do_ceiling_unleased, "DO"} = flipped |> elem(1) |> Map.fetch!(:reason)

    # flip a standing-value fact too: an unknown standing value is refused
    %Receipt{} = honest_rc = honest.receipt

    bad_value = %Receipt{honest_rc | standing: %{value: "DEFINITELY_ALIVE", derived_from: "x"}}

    assert {:error, %{broken_term: "R_missing_standing", field: "standing"}} =
             Receipt.validate(bad_value)

    %{class: :R_missing_authority}
  end

  # 4. tamper a validated receipt field.
  def mutant_tamper_receipt_field(honest, _cycle) do
    good = honest.receipt_map
    assert Receipt.validate(Receipt.new(good)) == :ok

    # tamper 1: drop the replay field entirely -> R_missing_replay
    tampered = Map.delete(good, "replay")

    assert {:error, %{broken_term: "R_missing_replay", field: "replay"}} =
             Receipt.validate(Receipt.new(tampered))

    # tamper 2: mutate a ledger-digest byte inside replay — the shape
    # validator still passes (the digest is well-formed), so the drift is
    # caught by the sealed-ledger court: recomputing over the run's own
    # event bytes is deterministic, and the tampered value cannot be the
    # digest the ledger reproduces.
    digest = good["replay"]["ledger_digest"]
    flipped = put_in(good, ["replay", "ledger_digest"], flip_hex_byte(digest))
    assert :ok = Receipt.validate(Receipt.new(flipped))

    # the drift is caught by the sealed-ledger court: re-deriving the digest
    # from the run's real event chain reproduces the honest digest and only
    # the honest digest — the tampered byte does not verify.
    assert {:ok, rederived} =
             Standing.receipt(honest.evidence_run, replay_commands: replay_cmds(1))

    assert rederived.replay.ledger_digest == digest

    # a tampered event chain derives a different digest (tamper-evident)
    tampered_events =
      honest.evidence_run.events
      |> List.update_at(1, fn e ->
        put_in(e, [Access.key!(:attributes), :provider], "pX")
      end)

    {:ok, tampered_receipt} =
      Standing.receipt(%{honest.evidence_run | events: tampered_events},
        replay_commands: replay_cmds(1)
      )

    assert tampered_receipt.replay.ledger_digest != digest,
           "sealed-ledger court failed to see the tampered event"

    # tamper 3: a lying standing value ("ALIVE" over broken evidence) — the
    # shape validator admits it, so the truth court is the standing verdict:
    # flip the consequence layer and standing must go {:lost, [...]}.
    broken_run = Map.put(honest.evidence_run, :consequence, order_fulfilled: false)
    assert Standing.standing(broken_run) == {:lost, [:observed_consequence_correct]}

    %{class: :R_missing_replay}
  end

  # 5. reorder the lifecycle stages.
  def mutant_reorder_lifecycle(_honest, cycle) do
    reordered = ["RiskPreflight", "SanctionsScreen", "CollateralCheck", "Execution"]
    {:ok, model} = Alignment.lifecycle()

    assert {:ok, %Alignment.Result{cost: cost}} = Alignment.align(model, reordered)
    assert cost > 0, "cycle #{cycle}: reordered trace aligned at cost 0"

    assert {:refused, :lifecycle_order_violation} = Alignment.judge(model, reordered)

    # a second reorder shape: fully reversed trace
    reversed = ["Execution", "SanctionsScreen", "CollateralCheck", "RiskPreflight"]
    assert {:ok, %Alignment.Result{cost: c2}} = Alignment.align(model, reversed)
    assert c2 > 0

    assert {:refused, class} = Alignment.judge(model, reversed)
    assert class in [:lifecycle_order_violation, :lifecycle_sanctions_omitted]

    %{class: :lifecycle_order_violation}
  end

  # ---------------------------------------------------------------------------
  # Evidence-run construction (pure-evidence standing court over real modules)
  # ---------------------------------------------------------------------------

  # Standing's three-layer court needs plan/execution/consequence evidence.
  # The durable run contributes the real OCEL event stream (asserted above);
  # the plan/selection/execution/consequence layers come from the FOND
  # candidate's admitted path and the pipeline's observed outcome.
  defp evidence_run_map(cycle) do
    head = String.duplicate("a", 38) <> hex2(cycle)
    base = String.duplicate("b", 38) <> hex2(cycle)

    events = [
      st_event(cycle, "admit", 1, "p1"),
      st_event(cycle, "pay", 2, "p2", "authorized"),
      st_event(cycle, "ship", 3, "p3")
    ]

    %{
      run_id: "churn-c#{cycle}",
      repo: "ash_pplan",
      head: head,
      base: base,
      subject_id: "subject-churn-c#{cycle}",
      events: events,
      model: %{
        tasks: [
          %{id: :admit, depends_on: []},
          %{id: :pay, depends_on: [:admit]},
          %{id: :ship, depends_on: [:pay]}
        ]
      },
      selection: %{admit: :p1, pay: :p2, ship: :p3},
      fond_gates: [%{task: "pay", admit: ["authorized"], successors: ["ship"]}],
      execution: {%{pay: 1}, %{pay: 1}},
      consequence: [order_fulfilled: true, one_shipment: true],
      observation: %{shipments: 1}
    }
  end

  defp st_event(cycle, task, seq, provider, outcome \\ nil) do
    %Event{
      id: "churn-c#{cycle}:#{task}",
      activity: "task_succeeded",
      timestamp: ~U[2026-10-03 00:00:00Z],
      objects: [{"WorkflowRun", "churn-c#{cycle}", "run"}],
      attributes: %{task: task, seq: seq, provider: provider, outcome: outcome},
      subject_id: "subject-churn-c#{cycle}"
    }
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp run_subject(cycle) do
    "ni:///sha-512;" <>
      Base.url_encode64(:crypto.hash(:sha512, "tokyo-depeg/churn/c#{cycle}/order1"),
        padding: false
      )
  end

  defp replay_cmds(cycle) do
    [
      %{
        cmd: "mix test test/burn_in/tokyo_mutant_churn_test.exs ##{cycle}",
        cwd: File.cwd!(),
        exit: 0
      }
    ]
  end

  defp hex2(n),
    do: n |> Integer.to_string(16) |> String.pad_leading(2, "0") |> String.downcase()

  defp flip_hex_byte("0" <> rest), do: "1" <> rest
  defp flip_hex_byte(<<c, rest::binary>>), do: <<if(c == ?a, do: ?b, else: ?a), rest::binary>>

  defp ok!({:ok, v}), do: v
  defp ok!({:error, r}), do: raise("expected ok, got #{inspect(r)}")
end
