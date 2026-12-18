defmodule AshPPlan.Cron.LeaseCompensationProbe do
  @moduledoc """
  Real compensation collaborator for the lease court: a plain module function
  invoked as a caller-supplied `{mod, fun, args}` MFA by the arbiter. It
  counts invocations by sending the expiry receipt to the parent process —
  no fakes, no interaction-only assertions.
  """

  def compensate(parent, receipt), do: send(parent, {:compensated, receipt})
end

defmodule AshPPlan.Cron.LeaseTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Cron.Lease
  alias AshPPlan.Cron.LeaseCompensationProbe

  @t0 1_797_861_600

  setup do
    {:ok, lease: start_supervised!({Lease, name: nil})}
  end

  describe "acquire/4 + complete/4 positive path" do
    test "grants a TTL-bounded lease and seals FIRED_COMPLETED", %{lease: lease} do
      assert {:ok, granted} =
               Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)

      assert granted.state == :lease_active
      assert granted.tick_seq == 1
      assert granted.granted_at == @t0
      assert granted.expires_at == @t0 + 10

      assert {:ok, sealed} = Lease.complete(lease, "sched", @t0, now: @t0 + 3)
      assert sealed.state == :fired_completed
      assert sealed.receipt.tick_seq == 1
      assert is_binary(sealed.digest)

      assert {:ok, snap} = Lease.snapshot(lease, "sched")
      assert snap.seq == 1
      assert snap.last_digest == sealed.digest
      assert snap.active == nil
      assert snap.ticks[@t0].state == :fired_completed
      assert snap.ticks[@t0].receipt == sealed.receipt
    end

    test "digest chain: next acquire requires the sealed prev_digest", %{lease: lease} do
      {:ok, _} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)
      {:ok, sealed} = Lease.complete(lease, "sched", @t0, now: @t0 + 1)

      assert {:ok, granted} =
               Lease.acquire(lease, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 60,
                 ttl: 10,
                 prev_digest: sealed.digest
               )

      assert granted.tick_seq == 2
    end
  end

  describe "CRON-E003 red witnesses" do
    test "red: at-most-once — replay after FIRED_COMPLETED is refused", %{lease: lease} do
      {:ok, _} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)
      {:ok, _} = Lease.complete(lease, "sched", @t0, now: @t0 + 1)

      assert {:error, %{reason: :lease_replay_refused, wire_code: "CRON-E003"} = refusal} =
               Lease.acquire(lease, "sched", @t0, tick_seq: 2, now: @t0 + 2)

      assert refusal.sealed_state == :fired_completed

      # the sealed tick holds no lease anymore: a second completion proof is a
      # no-active-lease refusal, not a second FIRED_COMPLETED
      assert {:error, %{reason: :no_active_lease}} =
               Lease.complete(lease, "sched", @t0, now: @t0 + 2)
    end

    test "red: tick-seq skip/gap is refused", %{lease: lease} do
      {:ok, _} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)
      {:ok, _} = Lease.complete(lease, "sched", @t0, now: @t0 + 1)

      assert {:error, %{reason: :tick_seq_gap_refused, wire_code: "CRON-E003"} = refusal} =
               Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 3, now: @t0 + 60)

      assert refusal.expected_seq == 2
      assert refusal.got_seq == 3

      # first tick of a fresh schedule must be seq 1, not 0
      assert {:error, %{reason: :invalid_tick_seq}} =
               Lease.acquire(lease, "other", @t0, tick_seq: 0, now: @t0)
    end

    test "red: prev_digest mismatch and missing prev_digest are refused", %{lease: lease} do
      {:ok, _} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)
      {:ok, sealed} = Lease.complete(lease, "sched", @t0, now: @t0 + 1)

      assert {:error, %{reason: :prev_digest_mismatch_refused, wire_code: "CRON-E003"} = refusal} =
               Lease.acquire(lease, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 60,
                 prev_digest: "deadbeef"
               )

      assert refusal.expected_digest == sealed.digest
      assert refusal.got_digest == "deadbeef"

      assert {:error, %{reason: :prev_digest_mismatch_refused}} =
               Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 2, now: @t0 + 60)
    end
  end

  describe "CRON-E008 red witnesses" do
    test "red: acquiring tick k+1 while tick k is LEASE_ACTIVE is refused", %{lease: lease} do
      {:ok, first} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 100)

      assert {:error, %{reason: :lease_overlap_refused, wire_code: "CRON-E008"} = refusal} =
               Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 2, now: @t0 + 1)

      assert refusal.active_tick == @t0
      assert refusal.active_expires_at == @t0 + 100

      # the active lease is preserved undisturbed
      assert {:ok, snap} = Lease.snapshot(lease, "sched")
      assert snap.active.scheduled_utc_sec == @t0
      assert snap.active.tick_seq == 1
      assert first.expires_at == snap.active.expires_at
    end

    test "red: duplicate trigger on the live lease itself is refused", %{lease: lease} do
      {:ok, _} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 100)

      assert {:error, %{reason: :lease_overlap_refused, detail: :duplicate_trigger_on_live_lease}} =
               Lease.acquire(lease, "sched", @t0, tick_seq: 2, now: @t0 + 1)

      assert {:error, %{reason: :lease_overlap_refused}} =
               Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0 + 1)
    end
  end

  describe "TTL expiry (injected clock, §6.1)" do
    test "expiry compensates exactly once, seals LEASE_EXPIRED_COMPENSATED, then admits the next tick",
         %{lease: lease} do
      {:ok, _} =
        Lease.acquire(lease, "sched", @t0,
          tick_seq: 1,
          now: @t0,
          ttl: 10,
          on_expire: {LeaseCompensationProbe, :compensate, [self()]}
        )

      # next acquire past ttl carries the injected clock that detects expiry.
      # The sweep compensates the prior lease and seals its receipt digest, so
      # the detecting acquire must then present that digest: the first verdict
      # is the typed mismatch that discloses it, and the retry is admitted.
      assert {:error, %{reason: :prev_digest_mismatch_refused, expected_digest: digest}} =
               Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 2, now: @t0 + 11, ttl: 10)

      assert_receive {:compensated, receipt}, 2_000
      assert receipt.state == :lease_expired_compensated
      assert receipt.scheduled_utc_sec == @t0
      assert receipt.tick_seq == 1
      assert receipt.compensated_at == @t0 + 11
      assert receipt.digest == digest

      assert {:ok, granted} =
               Lease.acquire(lease, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 11,
                 ttl: 10,
                 prev_digest: digest
               )

      assert granted.tick_seq == 2

      assert {:ok, snap} = Lease.snapshot(lease, "sched")
      assert snap.ticks[@t0].state == :lease_expired_compensated
      assert snap.last_digest == digest
      assert snap.active.tick_seq == 2

      # the same expiry can never be compensated twice (tick 2's lease,
      # ttl 10 granted at @t0+11, expires @t0+71 — the detecting clock must
      # run past it so the sweep seals tick 2 before tick 3 admits). The
      # sweep appends tick 2's receipt to the digest chain, so the stale
      # digest is disclosed first and the retry presents the fresh one.
      assert {:error, %{reason: :prev_digest_mismatch_refused, expected_digest: digest2}} =
               Lease.acquire(lease, "sched", @t0 + 120,
                 tick_seq: 3,
                 now: @t0 + 80,
                 prev_digest: digest
               )

      assert {:ok, _} =
               Lease.acquire(lease, "sched", @t0 + 120,
                 tick_seq: 3,
                 now: @t0 + 80,
                 prev_digest: digest2
               )

      refute_receive {:compensated, _}, 100
    end

    test "red: replay of the compensated tick is refused (terminal fencing)", %{lease: lease} do
      {:ok, _} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)

      # detecting acquire: sweep compensates and seals a digest the caller
      # does not hold yet — the disclosure refusal carries it
      assert {:error, %{reason: :prev_digest_mismatch_refused, expected_digest: digest}} =
               Lease.acquire(lease, "sched", @t0 + 60, tick_seq: 2, now: @t0 + 11)

      assert {:ok, _} =
               Lease.acquire(lease, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 11,
                 prev_digest: digest
               )

      assert {:error, %{reason: :lease_replay_refused, sealed_state: :lease_expired_compensated}} =
               Lease.acquire(lease, "sched", @t0, tick_seq: 3, now: @t0 + 12, prev_digest: digest)
    end

    test "red: completing after expiry is refused — compensation owns the tick", %{lease: lease} do
      {:ok, _} = Lease.acquire(lease, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)

      expected_expires_at = @t0 + 10

      assert {:error, %{reason: :lease_already_expired, expires_at: ^expected_expires_at}} =
               Lease.complete(lease, "sched", @t0, now: @t0 + 11)

      assert {:error, %{reason: :no_active_lease}} =
               Lease.complete(lease, "sched", @t0 + 60, now: @t0 + 11)
    end
  end

  describe "input validation reds (CRON-E013 class)" do
    test "red: float and out-of-domain inputs are typed refusals", %{lease: lease} do
      assert {:error, %{reason: :invalid_tick_seq, tick_seq: 1.5}} =
               Lease.acquire(lease, "s", @t0, tick_seq: 1.5, now: @t0)

      assert {:error, %{reason: :invalid_now, now: 1.5}} =
               Lease.acquire(lease, "s", @t0, tick_seq: 1, now: 1.5)

      assert {:error, %{reason: :invalid_lease_ttl, wire_code: "CRON-E013", ttl: 5.5}} =
               Lease.acquire(lease, "s", @t0, tick_seq: 1, now: @t0, ttl: 5.5)

      assert {:error, %{reason: :invalid_lease_ttl, ttl: 0}} =
               Lease.acquire(lease, "s", @t0, tick_seq: 1, now: @t0, ttl: 0)

      assert {:error, %{reason: :invalid_on_expire}} =
               Lease.acquire(lease, "s", @t0, tick_seq: 1, now: @t0, on_expire: :not_an_mfa)
    end
  end

  describe "classify_missed/3 positive classifications" do
    @ticks [@t0, @t0 + 3600, @t0 + 7200, @t0 + 10_800]

    test "SKIP_MISSED_EMIT_RECEIPT: zero catchup, every tick attested", %{lease: _lease} do
      assert {:ok, plan} = Lease.classify_missed(:skip_missed_emit_receipt, @ticks, 0)
      assert plan.mode == :skip_missed_emit_receipt
      assert plan.catchup == []
      assert Enum.map(plan.attested, & &1.scheduled_utc_sec) == @ticks
      assert Enum.all?(plan.attested, &(&1.state == :missed_skipped_attested))
      refute plan.halted
    end

    test "COALESCE_LATEST_ONCE: only the latest tick advances (K_max = 1)", %{lease: _lease} do
      assert {:ok, plan} = Lease.classify_missed(:coalesce_latest_once, @ticks, 1)
      assert plan.catchup == [List.last(@ticks)]

      assert Enum.map(plan.attested, & &1.state) ==
               Enum.map(1..(length(@ticks) - 1), fn _ -> :missed_coalesced_attested end)

      refute plan.halted
    end

    test "BOUNDED_REPLAY_N: latest min(k_max, n) ticks, sequential", %{lease: _lease} do
      # RFC-CRON-0001 §3.2/§6.1 pins the capped positive path at n <= k_max
      # (N_catchup <= K_max); n > k_max is the CRON-E012 thundering-herd
      # refusal pinned by the red witness below — fail-closed, never a
      # silent cap-and-continue. Both blocks here satisfy n <= k_max.
      assert {:ok, plan} = Lease.classify_missed(:bounded_replay_n, @ticks, 4)
      assert plan.catchup == @ticks
      assert plan.attested == []
      assert plan.sequential == true

      assert {:ok, plan} = Lease.classify_missed(:bounded_replay_n, Enum.take(@ticks, 2), 4)
      assert plan.catchup == Enum.take(@ticks, 2)
      assert plan.attested == []
    end

    test "ESCALATE_HALT_BREAKER: halt signal, breaker OPEN_TRIPPED, zero catchup", %{
      lease: _lease
    } do
      assert {:ok, plan} = Lease.classify_missed(:escalate_halt_breaker, @ticks, 0)
      assert plan.catchup == []
      assert plan.halted == true
      assert plan.breaker == :open_tripped
      assert Enum.all?(plan.attested, &(&1.state == :halted_breaker_open))
    end
  end

  describe "classify_missed/3 red witnesses" do
    @ticks [@t0, @t0 + 3600, @t0 + 7200]

    test "red: unknown policy is refused", %{lease: _lease} do
      assert {:error, %{reason: :invalid_recovery_policy, policy: :catchup_everything}} =
               Lease.classify_missed(:catchup_everything, @ticks, 1)
    end

    test "red: non-ascending or non-integer ticks are refused", %{lease: _lease} do
      assert {:error, %{reason: :invalid_missed_ticks}} =
               Lease.classify_missed(:skip_missed_emit_receipt, Enum.reverse(@ticks), 0)

      assert {:error, %{reason: :invalid_missed_ticks}} =
               Lease.classify_missed(:skip_missed_emit_receipt, [@t0, @t0 + 1.5], 0)
    end

    test "red: empty missed-tick list is refused", %{lease: _lease} do
      assert {:error, %{reason: :no_missed_ticks}} =
               Lease.classify_missed(:coalesce_latest_once, [], 1)
    end

    test "red: k_max inconsistent with the mode's declared constant is refused", %{lease: _lease} do
      assert {:error, %{reason: :invalid_k_max, declared_k_max: 0, got_k_max: 1}} =
               Lease.classify_missed(:skip_missed_emit_receipt, @ticks, 1)

      assert {:error, %{reason: :invalid_k_max, declared_k_max: 1, got_k_max: 3}} =
               Lease.classify_missed(:coalesce_latest_once, @ticks, 3)

      assert {:error, %{reason: :invalid_k_max, policy: :bounded_replay_n, got_k_max: 0}} =
               Lease.classify_missed(:bounded_replay_n, @ticks, 0)

      assert {:error, %{reason: :invalid_k_max, got_k_max: 2.0}} =
               Lease.classify_missed(:bounded_replay_n, @ticks, 2.0)
    end

    test "red: K_max breach is a typed thundering-herd refusal (CRON-E012)", %{lease: _lease} do
      assert {:error,
              %{
                reason: :thundering_herd_catchup_breach,
                wire_code: "CRON-E012"
              } = refusal} =
               Lease.classify_missed(:bounded_replay_n, @ticks, 2)

      assert refusal.requested_catchup == 3
      assert refusal.declared_k_max == 2
    end
  end

  describe "arbiter coexistence without table-label collision" do
    # The former fixed table label :ash_pplan_cron_lease was created by every
    # arbiter regardless of the name opt (W-INT defect, FM_BURNIN_8H driver):
    # two stacked Soak.run invocations raced two same-labeled arbiters in one
    # VM. These legs pin the fix law: the label is derived per instance from
    # the name opt (named -> name atom, anonymous -> unique integer) and each
    # arbiter keeps its own isolated table.
    test "two anonymous arbiters started concurrently both complete a full acquire/complete cycle without collision" do
      cycles =
        1..2
        |> Enum.map(fn _ ->
          Task.async(fn ->
            {:ok, arbiter} = Lease.start_link(name: nil)

            cycle =
              with {:ok, granted} <-
                     Lease.acquire(arbiter, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10),
                   {:ok, sealed} <- Lease.complete(arbiter, "sched", @t0, now: @t0 + 1),
                   {:ok, snap} <- Lease.snapshot(arbiter, "sched") do
                {:ok, granted, sealed, snap}
              end

            GenServer.stop(arbiter)
            cycle
          end)
        end)
        |> Enum.map(&Task.await/1)

      assert [{:ok, granted_a, sealed_a, snap_a}, {:ok, granted_b, sealed_b, snap_b}] = cycles

      pairs = [
        {granted_a, sealed_a, snap_a},
        {granted_b, sealed_b, snap_b}
      ]

      for {granted, sealed, snap} <- pairs do
        assert granted.state == :lease_active
        assert granted.tick_seq == 1
        assert granted.granted_at == @t0
        assert granted.expires_at == @t0 + 10
        assert sealed.state == :fired_completed
        assert is_binary(sealed.digest)
        assert snap.seq == 1
        assert snap.last_digest == sealed.digest
        assert snap.active == nil
        assert snap.ticks[@t0].state == :fired_completed
      end
    end

    test "a named arbiter and an anonymous arbiter coexist without collision" do
      named = :"lease_named_#{System.unique_integer([:positive])}"

      # Explicit unique child id: the setup already registered the default
      # child id (AshPPlan.Cron.Lease), and a second start_supervised! with
      # the same module spec id returns the supervisor's {:already_started,
      # pid} - which is a child-id collision, not a table collision.
      named_arbiter =
        start_supervised!(%{
          id: {:lease_named, named},
          start: {Lease, :start_link, [[name: named]]}
        })

      anon_arbiter = Lease.start_link(name: nil) |> elem(1)
      on_exit(fn -> if Process.alive?(anon_arbiter), do: GenServer.stop(anon_arbiter) end)

      assert Process.alive?(named_arbiter)
      assert Process.alive?(anon_arbiter)

      # Same schedule id on both arbiters: a shared table would make the
      # second acquire a tick-seq-gap refusal (seq 1 already committed), so
      # both grants prove the tables are per-instance.
      assert {:ok, granted_named} =
               Lease.acquire(named, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)

      assert {:ok, granted_anon} =
               Lease.acquire(anon_arbiter, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)

      assert granted_named.tick_seq == 1
      assert granted_anon.tick_seq == 1

      assert {:ok, sealed_named} = Lease.complete(named_arbiter, "sched", @t0, now: @t0 + 1)
      assert {:ok, sealed_anon} = Lease.complete(anon_arbiter, "sched", @t0, now: @t0 + 1)
      assert sealed_named.state == :fired_completed
      assert sealed_anon.state == :fired_completed

      assert {:ok, snap_named} = Lease.snapshot(named_arbiter, "sched")
      assert {:ok, snap_anon} = Lease.snapshot(anon_arbiter, "sched")
      assert snap_named.seq == 1
      assert snap_anon.seq == 1
      assert snap_named.ticks[@t0].state == :fired_completed
      assert snap_anon.ticks[@t0].state == :fired_completed
      assert snap_named.last_digest == sealed_named.digest
      assert snap_anon.last_digest == sealed_anon.digest
    end
  end

  describe "same-name start collision regression (WA-L2, FM_BURNIN_8H driver)" do
    # The burn-in collision class: two arbiters started with THE SAME explicit
    # name atom (not anonymous, and not merely the old fixed ETS label). Pinned
    # law: the GenServer registration collision is the lawful typed outcome —
    # `{:error, {:already_started, pid}}` naming the SURVIVOR — the refused
    # arbiter's init (including its per-name ETS table derivation) never runs,
    # and the survivor's schedule state is untouched by the refused start.

    test "red: second start on the same explicit name is typed {:error, {:already_started, _}}" do
      named = :"lease_wal2_#{System.unique_integer([:positive])}"

      first =
        start_supervised!(%{
          id: {:lease_wal2_first, named},
          start: {Lease, :start_link, [[name: named]]}
        })

      # the survivor seals tick 1 before the collision attempt
      assert {:ok, granted1} = Lease.acquire(first, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)
      assert granted1.state == :lease_active

      assert {:ok, sealed1} = Lease.complete(first, "sched", @t0, now: @t0 + 1)
      assert sealed1.state == :fired_completed

      # same explicit name atom: the registration collision is lawful and
      # typed, and it names the surviving arbiter's pid
      assert {:error, {:already_started, ^first}} = Lease.start_link(name: named)
      assert Process.alive?(first)

      # the refused start's init — the per-name ETS derivation — never ran, so
      # the survivor's digest chain is intact: the next acquire is admitted on
      # the sealed prev_digest and the sequence continues 1 -> 2 cleanly (a
      # corrupted or wiped table would surface as a prev_digest-mismatch or
      # tick-seq-gap refusal here). The tick-2 acquire goes through the
      # registered NAME to prove the name still resolves to the survivor.
      assert {:ok, granted2} =
               Lease.acquire(named, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 60,
                 ttl: 10,
                 prev_digest: sealed1.digest
               )

      assert granted2.tick_seq == 2

      assert {:ok, sealed2} = Lease.complete(first, "sched", @t0 + 60, now: @t0 + 61)
      assert sealed2.state == :fired_completed

      assert {:ok, snap} = Lease.snapshot(first, "sched")
      assert snap.seq == 2
      assert snap.last_digest == sealed2.digest
      assert snap.active == nil
      assert map_size(snap.ticks) == 2
      assert snap.ticks[@t0].state == :fired_completed
      assert snap.ticks[@t0].receipt == sealed1.receipt
      assert snap.ticks[@t0 + 60].state == :fired_completed
      assert snap.ticks[@t0 + 60].receipt == sealed2.receipt
    end

    test "two differently named arbiters interleave acquires on the same schedule id without cross-talk" do
      name_a = :"lease_wal2_a_#{System.unique_integer([:positive])}"
      name_b = :"lease_wal2_b_#{System.unique_integer([:positive])}"

      arbiter_a =
        start_supervised!(%{
          id: {:lease_wal2_a, name_a},
          start: {Lease, :start_link, [[name: name_a]]}
        })

      arbiter_b =
        start_supervised!(%{
          id: {:lease_wal2_b, name_b},
          start: {Lease, :start_link, [[name: name_b]]}
        })

      # Interleaved on the SAME schedule id: b's first acquire lands while a's
      # tick-1 lease is still ACTIVE on a's own table — a shared table would
      # refuse it as CRON-E008 overlap; two grants prove per-instance tables.
      assert {:ok, a1} = Lease.acquire(arbiter_a, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)
      assert {:ok, b1} = Lease.acquire(arbiter_b, "sched", @t0, tick_seq: 1, now: @t0, ttl: 10)
      assert a1.state == :lease_active
      assert b1.state == :lease_active

      assert {:ok, sealed_a1} = Lease.complete(arbiter_a, "sched", @t0, now: @t0 + 1)
      assert {:ok, sealed_b1} = Lease.complete(arbiter_b, "sched", @t0, now: @t0 + 1)

      # b's second acquire runs BEFORE a's: each arbiter independently advances
      # its own seq chain 1 -> 2 against the same schedule id
      assert {:ok, b2} =
               Lease.acquire(arbiter_b, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 60,
                 ttl: 10,
                 prev_digest: sealed_b1.digest
               )

      assert {:ok, a2} =
               Lease.acquire(arbiter_a, "sched", @t0 + 60,
                 tick_seq: 2,
                 now: @t0 + 60,
                 ttl: 10,
                 prev_digest: sealed_a1.digest
               )

      assert b2.tick_seq == 2
      assert a2.tick_seq == 2

      assert {:ok, sealed_a2} = Lease.complete(arbiter_a, "sched", @t0 + 60, now: @t0 + 61)
      assert {:ok, sealed_b2} = Lease.complete(arbiter_b, "sched", @t0 + 60, now: @t0 + 61)

      assert {:ok, snap_a} = Lease.snapshot(arbiter_a, "sched")
      assert {:ok, snap_b} = Lease.snapshot(arbiter_b, "sched")

      # independent seq chains: each snapshot carries exactly its own two
      # sealed ticks and its own digest chain — zero cross-arbiter
      # contamination (a shared table would show 4 tick rows per snapshot)
      assert snap_a.seq == 2
      assert snap_b.seq == 2
      assert map_size(snap_a.ticks) == 2
      assert map_size(snap_b.ticks) == 2
      assert snap_a.last_digest == sealed_a2.digest
      assert snap_b.last_digest == sealed_b2.digest
      assert snap_a.ticks[@t0].receipt == sealed_a1.receipt
      assert snap_b.ticks[@t0].receipt == sealed_b1.receipt
      assert snap_a.ticks[@t0 + 60].receipt == sealed_a2.receipt
      assert snap_b.ticks[@t0 + 60].receipt == sealed_b2.receipt
    end
  end
end
