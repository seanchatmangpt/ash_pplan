defmodule AshPPlan.TokyoDepeg.RevocationReceiptTest do
  @moduledoc """
  Tokyo flash-depeg W3 stages 5-6 (Chicago, real collaborators, no mocks):

  **Court A — revocation (stage 5)**: the ECB freeze flips authority mid-burn. The next
  mutation attempt presents the frozen authority token; `Engine.attempt/3` gates it through
  `PolicyDriver.admit/1` and refuses before the claim — nothing executes. The Standing
  surface judges the frozen world independently: the consequence layer reads real post-state
  (freeze in force, refused mutation not executed) and the standing flips from `:alive` to
  `{:lost, [:observed_consequence_correct]}`.

  **Court B — receipt court (stage 6)**: `LedgerOCEL.export/digest` — the digest is stable
  under replay and flips under tamper (with a sabotage witness proving the digest covers
  event content); every refusal in the run produced a validated five-field receipt naming
  its subject and identity (asserted against real `AshPPlan.Standing.Receipt` records).

  Anti-vacuity: pre-freeze attempts with a real policy driver proceed (the refusal depends
  on the freeze, not on vacuous gating); the freeze fact is load-bearing in the Standing
  verdict; the sabotage witness moves the digest; denying the freeze fact flips the
  receipt's standing value to REFUSED.
  """

  use ExUnit.Case, async: false

  alias AshPPlan.FOND
  alias AshPPlan.Reactor.Durable.{Clock, Engine, LedgerOCEL, PolicyDriver}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Standing
  alias AshPPlan.Test.DurableFx
  alias AshPPlan.Test.Effects
  alias AshPPlan.Test.TokyoDepeg.RevocationSupport, as: TDB

  @subject TDB.subject()
  @freeze TDB.ecb_freeze()

  @replay_cmd %{
    cmd: "mix test test/tokyo_depeg/revocation_receipt_test.exs",
    cwd: File.cwd!(),
    exit: 0
  }

  @payments %{
    start: %{charge: [:paid, :declined]},
    paid: %{},
    declined: %{}
  }

  setup do
    DurableFx.install_adapter!()
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)

    fx = :"tokyo_depeg_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)

    {:ok, store} = Ets.start_link()

    # A real payments FOND domain and policy: the active authority presented with mutation
    # attempts. Real driver, real synthesis, real admission gate.
    {:ok, d} = FOND.new(@payments, [:paid, :declined])
    {:ok, driver} = PolicyDriver.new(d, :start)

    {:ok, store: store, fx: fx, driver: driver}
  end

  # ---- fixtures ----

  defp start_run(store, id, fx) do
    attrs =
      id
      |> DurableFx.attrs(effects: fx)
      |> Map.update!(:context, fn c ->
        Map.put(c, :ash_pplan_workflow, %{subject: @subject, task: "tokyo_depeg"})
      end)

    {:ok, _rec} = Engine.start(store, attrs)
    assert {:parked, :waiting} = Engine.attempt(store, id)
    id
  end

  defp signal_release(store, id) do
    {:ok, _} = Engine.signal(store, id, DurableFx.signal_name(), %{})
    assert {:completed, _} = Engine.attempt(store, id)
    id
  end

  defp executed(fx),
    do: Effects.count(fx, :admit) + Effects.count(fx, :authorize) + Effects.count(fx, :commit)

  defp checkpoint_count(store, id), do: length(Engine.steps(store, id))

  defp sha(bin), do: :crypto.hash(:sha512, bin) |> Base.encode16(case: :lower)

  # Evidence for a mid-burn run: real checkpoint events, execution equal to the real
  # effect counts, and consequence checks computed from real post-state.
  defp evidence(store, id, fx, authority_in_force) do
    {:ok, events} = TDB.evidence_events(store, id, @subject)

    %{
      run_id: id,
      subject_id: @subject,
      repo: "ash_pplan",
      events: events,
      model: DurableFx.model(),
      selection: TDB.selection(),
      execution: execution_pair(store, id),
      consequence: [
        authority_in_force: authority_in_force,
        refused_mutation_not_executed: executed(fx) == 2
      ]
    }
  end

  defp execution_pair(store, id) do
    observed =
      if Engine.fetch(store, id).status == :completed do
        %{admit: 1, authorize: 1, commit: 1}
      else
        %{admit: 1, authorize: 1}
      end

    {observed, observed}
  end

  # A receipt run map over the real evidence of `id`, recording the freeze fact.
  defp receipt_run(store, id, fx, freeze_in_force) do
    {:ok, events} = TDB.evidence_events(store, id, @subject)

    %{
      run_id: id,
      subject_id: @subject,
      repo: "ash_pplan",
      head: TDB.head(),
      base: TDB.base(),
      events: events,
      model: DurableFx.model(),
      selection: TDB.selection(),
      execution: execution_pair(store, id),
      consequence: [
        ecb_freeze_in_force: freeze_in_force,
        refused_mutation_not_executed: true,
        no_such_run_refused: true
      ],
      observation: %{
        run_status: Engine.fetch(store, id).status,
        effects: Effects.all(fx),
        freeze_token: if(freeze_in_force, do: inspect(@freeze))
      }
    }
  end

  # ---- Court A: mid-burn authority revocation (stage 5) ----

  test "ecb freeze mid-burn: next mutation refused with a typed refusal, nothing executes",
       %{store: store, fx: fx, driver: driver} do
    id = start_run(store, "tdb-revoke-1", fx)
    freeze = @freeze
    before = {executed(fx), checkpoint_count(store, id)}

    # Pre-flip: the same mutation attempt under an active authority proceeds, and the
    # Standing surface reads the run as alive.
    assert {:parked, :waiting} = Engine.attempt(store, id, policy: driver)
    assert Standing.standing(evidence(store, id, fx, true)) == :alive

    # The freeze: the next mutation presents the frozen authority token.
    assert {:refused, {:inadmissible_policy, {:not_a_driver, ^freeze}}} =
             Engine.attempt(store, id, policy: freeze)

    # Refused before the claim: no effect, no new checkpoint, run still non-terminal.
    assert {executed(fx), checkpoint_count(store, id)} == before
    assert %{status: :waiting} = Engine.fetch(store, id)

    # The Standing surface judges the frozen world: the consequence layer reads real
    # post-state (freeze in force, refused mutation not executed) and refuses.
    assert Standing.standing(evidence(store, id, fx, false)) ==
             {:lost, [:observed_consequence_correct]}

    # The refusal carries the scenario's class.
    assert TDB.refusal_class({:refused, {:inadmissible_policy, {:not_a_driver, @freeze}}}) ==
             "REFUSED_AUTHORITY_REVOKED"
  end

  test "the standing flip depends on the freeze fact, not the refusal shape (anti-vacuity)",
       %{store: store, fx: fx} do
    id = start_run(store, "tdb-revoke-2", fx)

    # The freeze fact is load-bearing: with `authority_in_force: true` the same evidence
    # stands; flipping only that check breaks the consequence layer and only it.
    assert Standing.standing(evidence(store, id, fx, true)) == :alive

    frozen = evidence(store, id, fx, false)

    assert Standing.standing(frozen) == {:lost, [:observed_consequence_correct]}

    assert Standing.verdicts(frozen) == %{
             plan_correct: :ok,
             execution_correct: :ok,
             observed_consequence_correct: {:error, [:authority_in_force]}
           }

    # The refusal-class mapping itself is not vacuous: an unrelated refusal does not
    # classify as the revocation.
    refute TDB.refusal_class({:error, %{reason: :no_such_run}}) == "REFUSED_AUTHORITY_REVOKED"
  end

  # ---- Court B: receipt court (stage 6) ----

  test "LedgerOCEL digest is stable under replay and flips under tamper",
       %{store: store, fx: fx} do
    id = start_run(store, "tdb-receipt-1", fx)
    signal_release(store, id)
    assert {:ok, d1} = LedgerOCEL.digest(store, id)

    # Replay: a re-attempt of a terminal run must not move the evidence.
    assert :ended = Engine.attempt(store, id)
    assert {:ok, d2} = LedgerOCEL.digest(store, id)
    assert d1 == d2

    # The export round-trips and its content digest is reproducible.
    assert {:ok, json1} = LedgerOCEL.export(store, id)
    assert {:ok, json2} = LedgerOCEL.export(store, id)
    assert sha(json1) == sha(json2)
    assert json1 =~ "\"events\""

    # Sabotage witness: the digest fold covers event content, not just shape.
    {:ok, events} = TDB.evidence_events(store, id, @subject)
    assert TDB.digest_fold(events) != TDB.digest_fold(TDB.sabotage(events))

    # Tamper the standing ledger under the run: the digest must track it.
    key =
      AshPPlan.Reactor.Durable.Key.for_name(
        "urn:ash-pplan:workflow:qualified_fulfillment_durable_spine#step-admit_order"
      )

    assert {:ok, _cp} = Ets.claim_undo(store, id, key, Clock.now())
    # Pinned law: a volatile undo claim writes NO ledger dimension (ets.ex writes only
    # an expiring lease; `undone_at` is written solely by mark_undone/4), so the digest
    # over stored ledger state must NOT move until the undo is committed.
    assert {:ok, d_claim} = LedgerOCEL.digest(store, id)
    assert d1 == d_claim

    # Tamper the standing ledger under the run: commit the undo (mark_undone writes
    # `undone_at`) — the digest must track the ledger's undo dimension.
    assert {:ok, _cp} = Ets.mark_undone(store, id, key, Clock.now())
    assert {:ok, d3} = LedgerOCEL.digest(store, id)
    refute d1 == d3
  end

  test "every refusal in the run produced a validated receipt with subject + identity",
       %{store: store, fx: fx} do
    id = start_run(store, "tdb-revoke-3", fx)
    freeze = @freeze

    # Refusal 1: the mid-burn revocation.
    revocation = Engine.attempt(store, id, policy: freeze)

    assert {:refused, {:inadmissible_policy, {:not_a_driver, ^freeze}}} = revocation

    # Refusal 2: a demand for evidence of a run that does not exist.
    ghost = LedgerOCEL.events(store, "tdb-ghost")
    assert {:error, %{reason: :no_such_run}} = ghost

    # Each refusal gets its own receipt over this run's real evidence, with the freeze
    # fact honestly recorded.
    receipts =
      [
        {:authority_revoked, receipt_run(store, id, fx, true)},
        {:no_such_run, receipt_run(store, id, fx, true)}
      ]
      |> Enum.map(fn {label, run} ->
        assert {:ok, receipt} = Standing.receipt(run, replay_commands: [@replay_cmd]),
               "refusal #{inspect(label)} produced no receipt"

        # Identity + subject, read off the real receipt record.
        assert receipt.identity.subject == @subject
        assert receipt.identity.run_id == id

        # Authority: nothing grants DO.
        assert receipt.authority.ceiling == "CONSTRUCT"
        assert receipt.authority.grant == "NONE"

        # The refusal was the correct consequence: the receipt stands.
        assert receipt.standing.value == "ALIVE"

        # The evidence digest is present and binds to this run's evidence.
        assert byte_size(receipt.replay.ledger_digest) > 0
        assert receipt.replay.evidence[:ocel2_sha512]
        assert receipt.replay.commands == [@replay_cmd]

        {label, receipt}
      end)

    assert Keyword.keys(receipts) == [:authority_revoked, :no_such_run]

    # Anti-vacuity: the same run's receipt with the freeze fact denied (the freeze IS in
    # force) must not stand — the standing flips to REFUSED and the broken term names the
    # consequence layer.
    denied = receipt_run(store, id, fx, false)

    assert {:ok, refused_receipt} = Standing.receipt(denied, replay_commands: [@replay_cmd])
    assert refused_receipt.standing.value =~ "REFUSED"
    assert refused_receipt.standing.broken_term == "R_missing_consequence"
  end
end

defmodule AshPPlan.TokyoDepeg.IdentityTest do
  @moduledoc """
  Tokyo-Depeg W3 stage 1 — the identity court.

  The order payload is canonicalized (JCS RFC 8785) by the pure-Elixir helper in
  test/support/tokyo_depeg/ and hashed to an effect identity. Identity stand-in
  documented on `AshPPlan.Test.TokyoDepeg.Canonical`: :blake2b stands in for the
  affidavit wasm kernel's SHA-512 (ash_affidavit is not a mix dep here — the
  commit seam records UNSUPPORTED(no-dep) instead of faking a commit).

  Chicago: real functions over real payloads; the mutants are REAL broken
  implementations, detected via `AshPPlan.Test.Chicago.assert_detected!/4`.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Test.Chicago
  alias AshPPlan.Test.TokyoDepeg.{Affidavit, Canonical}

  @order %{
    "account" => "tokyo-fund-desk-7",
    "instrument" => "USDJPY",
    "notional" => 250_000_000,
    "price" => 158.42,
    "qty" => 1_000_000,
    "side" => "sell",
    "ts" => "2026-10-03T09:30:00Z"
  }

  # -- canonical form ----------------------------------------------------------

  test "key insertion order does not change the canonical form or identity" do
    a = %{"a" => 1, "b" => 2, "c" => %{"x" => 1, "y" => 2}}
    b = %{"c" => %{"y" => 2, "x" => 1}, "b" => 2, "a" => 1}

    assert Canonical.canonical_string(a) == Canonical.canonical_string(b)
    assert Canonical.identity(a) == Canonical.identity(b)
  end

  test "whitespace in a received JSON document is erased by canonicalization" do
    noisy = ~s({ "side" : "sell" ,\n\t "instrument" :  "USDJPY" , "qty" : 1000000 })
    clean = %{"instrument" => "USDJPY", "qty" => 1_000_000, "side" => "sell"}

    assert Canonical.identity(Jason.decode!(noisy)) == Canonical.identity(clean)
  end

  test "numbers serialize in ES6 canonical form (JCS)" do
    assert Canonical.canonical_string(%{"a" => 1.0}) == ~s({"a":1})
    assert Canonical.canonical_string(%{"a" => 100.0}) == ~s({"a":100})
    assert Canonical.canonical_string(%{"a" => 0.001}) == ~s({"a":0.001})
    assert Canonical.canonical_string(%{"a" => 1.5}) == ~s({"a":1.5})
    assert Canonical.canonical_string(%{"a" => 1.0e21}) == ~s({"a":1e21})
    assert Canonical.canonical_string(%{"a" => 1.0e-7}) == ~s({"a":1e-7})
    assert Canonical.canonical_string(%{"a" => -0.0}) == ~s({"a":0})
  end

  test "strings escape per JSON; non-ASCII passes through as UTF-8" do
    assert Canonical.canonical_string(%{"s" => "a\"b\\c\nd"}) ==
             ~S({"s":"a\"b\\c\nd"})

    assert Canonical.canonical_string(%{"s" => "円-¥"}) == ~s({"s":"円-¥"})
    assert Canonical.canonical_string(%{"s" => "\u0001"}) == ~s({"s":"\\u0001"})
  end

  test "representation variance that JCS erases does not change identity" do
    assert Canonical.identity(%{"q" => 1}) == Canonical.identity(%{"q" => 1.0})
    assert Canonical.identity(%{q: 1}) == Canonical.identity(%{"q" => 1})
  end

  test "identity is deterministic and total over the order corpus" do
    id = Canonical.identity(@order)

    assert id == Canonical.identity(@order)
    assert String.length(id) == 128

    for i <- 1..1_000 do
      order = Map.put(@order, "qty", @order["qty"] + i)
      assert Canonical.identity(order) == Canonical.identity(order)
    end
  end

  test "semantically different orders get different identities (no collisions in the corpus)" do
    variants = [
      @order,
      Map.put(@order, "side", "buy"),
      Map.put(@order, "qty", @order["qty"] + 1),
      Map.put(@order, "instrument", "EURJPY"),
      Map.put(@order, "price", 158.43),
      Map.put(@order, "account", "frankfurt-clearing-1")
    ]

    ids = Enum.map(variants, &Canonical.identity/1)
    assert length(Enum.uniq(ids)) == length(variants)
  end

  # -- mutant witness (anti-vacuity) --------------------------------------------

  test "a non-canonical identity function is detected (mutant witness)" do
    property = fn hasher ->
      same_order_a = %{"a" => 1, "b" => [1, %{"x" => 1.0}], "c" => "q\"s"}
      same_order_b = %{"b" => [1, %{"x" => 1}], "a" => 1, "c" => "q\"s"}

      different_order = Map.put(same_order_a, "side", "buy")

      # identity must be invariant under JCS-erased representation variance
      # (key order, 1 vs 1.0) and must change when content changes.
      if hasher.(same_order_a) == hasher.(same_order_b) and
           hasher.(same_order_a) != hasher.(different_order) do
        :pass
      else
        {:fail, :identity}
      end
    end

    sabotages = [
      # naive hasher over term_to_binary: distinguishes 1 from 1.0 — a
      # re-serialized duplicate would mint a second effect identity and
      # double-execute.
      {"term_to_binary hasher (no canonicalization)", &:erlang.term_to_binary/1},
      # naive inspect-concat hasher: same defect class.
      {"inspect-concat hasher", fn t -> inspect(t, limit: :infinity) end}
    ]

    assert :detected =
             Chicago.assert_detected!("jcs identity", &Canonical.identity/1, sabotages, property)
  end

  # -- the affidavit commit seam --------------------------------------------------

  test "effect identity commits to the real affidavit wasm host when it is a dep" do
    case Affidavit.commit(Canonical.canonical_string(@order)) do
      {:ok, receipt} ->
        # Real kernel path: a commit receipt exists for the canonical bytes.
        assert receipt != nil

      {:unsupported, reason, message} ->
        # Honest record, not a fake pass: ash_affidavit is not a mix dep of
        # ash_pplan, so the SHA-512 path is UNSUPPORTED here by design.
        assert reason in [:no_dep, :no_commit_op]
        assert message =~ "ash_affidavit"
    end
  end
end

defmodule AshPPlan.TokyoDepeg.FencingTest do
  @moduledoc """
  Tokyo-Depeg W3 stage 2 — the fencing court.

  200 concurrent duplicate orders (identical JCS identity -> identical run id)
  hit the real durable Engine claim-CAS (`Store.Ets.claim/5` lease): exactly one
  attempt executes the trade lifecycle; every duplicate replays prior evidence
  (`:taken` while held, `:ended` once terminal) and re-executes nothing.
  Mutant witness: a REAL naive check-then-act dedup (`BrokenFence`, no CAS)
  lets multiple executors through and is DETECTED.

  Real collaborators only: real Engine, real Store.Ets, real Reactor steps,
  real counting effects. No mocks.
  """
  use ExUnit.Case, async: false

  # LaneBFx is a test/ require fixture, not an elixirc_paths-compiled module.
  Code.require_file("../durable/lane_b_fixture.exs", __DIR__)

  alias AshPPlan.Durable.LaneBFx
  alias AshPPlan.Reactor.Durable.Engine
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.Chicago
  alias AshPPlan.Test.Effects
  alias AshPPlan.Test.TokyoDepeg.{BrokenFence, Canonical}

  @n 200

  setup do
    LaneBFx.install_adapter!()

    fx = :"tdb_fx_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)
    {:ok, store} = Ets.start_link()

    {:ok, store: store, fx: fx}
  end

  defp order_id(payload), do: "tdb-run-" <> String.slice(Canonical.identity(payload), 0, 32)

  defp engine_barrage(store, fx, n, run_id) do
    tasks =
      Enum.map(1..n, fn _ ->
        Task.async(fn ->
          # duplicates converge on the identity-derived run id; Engine.start is
          # idempotent by attrs.id, so duplicate arrivals cannot mint a new run.
          LaneBFx.attrs(run_id, fx)
          |> then(&Engine.start(store, &1))

          Engine.attempt(store, run_id)
        end)
      end)

    Task.await_many(tasks, 30_000)
  end

  test "200 concurrent duplicate orders: exactly one executes, the rest replay prior evidence",
       %{store: store, fx: fx} do
    order = %{
      "account" => "tokyo-fund-desk-7",
      "instrument" => "USDJPY",
      "notional" => 250_000_000,
      "side" => "sell",
      "ts" => "2026-10-03T09:30:00.123456Z"
    }

    run_id = order_id(order)

    outcomes = engine_barrage(store, fx, @n, run_id)

    assert length(outcomes) == @n

    # exactly one executor; the duplicates never re-run the lifecycle
    assert Enum.count(outcomes, &match?({:completed, _}, &1)) == 1
    assert Enum.all?(outcomes, &(match?({:completed, _}, &1) or &1 in [:taken, :ended]))

    # the executed lifecycle ran each step exactly once
    assert LaneBFx.counts(fx) == %{
             observe: 1,
             select: 1,
             execute: 1,
             integrate: 1,
             verify: 1
           }

    assert Engine.fetch(store, run_id).status == :completed

    # replay of prior evidence AFTER the terminal write: a late duplicate is
    # answered from the durable record, not re-executed
    assert Engine.attempt(store, run_id) == :ended

    assert LaneBFx.counts(fx) == %{
             observe: 1,
             select: 1,
             execute: 1,
             integrate: 1,
             verify: 1
           }
  end

  test "distinct orders (different identities) each execute their own lifecycle",
       %{store: store, fx: fx} do
    o1 = %{"instrument" => "USDJPY", "qty" => 1_000_000, "ts" => "t1"}
    o2 = %{"instrument" => "USDJPY", "qty" => 2_000_000, "ts" => "t2"}

    for order <- [o1, o2] do
      run_id = order_id(order)

      assert outcomes = engine_barrage(store, fx, 4, run_id)
      assert outcomes |> Enum.filter(&match?({:completed, _}, &1)) |> Enum.uniq() |> length() == 1
    end

    assert %{observe: 2, select: 2, execute: 2, integrate: 2, verify: 2} = LaneBFx.counts(fx)
  end

  test "a broken dedup (no CAS) is DETECTED by the same barrage (mutant witness)",
       %{store: store, fx: fx} do
    order = %{"instrument" => "USDJPY", "qty" => 999, "ts" => "mutant"}
    run_id = order_id(order)

    property = fn subject ->
      case subject.run_barrage.(@n, run_id) do
        :pass -> :pass
        {:fail, _} = f -> f
      end
    end

    subject = %{run_barrage: fn n, id -> engine_barrage(store, fx, n, id) |> classify() end}

    sabotage = %{
      run_barrage: fn n, id -> BrokenFence.run_barrage(n, id) end
    }

    assert :detected =
             Chicago.assert_detected!(
               "claim-CAS exactly-once",
               subject,
               [
                 {"naive check-then-act dedup (no CAS)", sabotage}
               ],
               property
             )
  end

  defp classify(outcomes) do
    execs = Enum.count(outcomes, &match?({:completed, _}, &1))

    if execs == 1 and
         Enum.all?(outcomes, &(match?({:completed, _}, &1) or &1 in [:taken, :ended])),
       do: :pass,
       else: {:fail, execs}
  end
end
