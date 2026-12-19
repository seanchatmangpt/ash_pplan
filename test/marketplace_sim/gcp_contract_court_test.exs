defmodule MarketplaceSim.GcpContractCourtTest do
  @moduledoc """
  Consumer court for the gcp-marketplace-saas-pack Zach-Daniel alignment pass
  (GCP side). The checked-in projection
  test/support/marketplace_sim/gcp_generated/gcp_generated_validation.ex is
  compiled at test boot (elixirc_paths(:test) includes test/support); these
  Chicago tests exercise the REAL generated module -- no mocks.
  """
  use ExUnit.Case, async: false

  alias MarketplaceSim.GcpMarketplace.GeneratedValidation, as: GV

  @root Path.expand("../..", __DIR__)
  @pack "/Users/sac/ggen-marketplace/packs/gcp-marketplace-saas-pack"
  @checked_in Path.join([
                @root,
                "test/support/marketplace_sim/gcp_generated/gcp_generated_validation.ex"
              ])

  # Verified against the live discovery doc (2026-10-03): 8 states.
  @discovery_states [
    "ENTITLEMENT_ACTIVATION_REQUESTED",
    "ENTITLEMENT_ACTIVE",
    "ENTITLEMENT_CANCELLED",
    "ENTITLEMENT_PENDING_CANCELLATION",
    "ENTITLEMENT_PENDING_PLAN_CHANGE",
    "ENTITLEMENT_PENDING_PLAN_CHANGE_APPROVAL",
    "ENTITLEMENT_STATE_UNSPECIFIED",
    "ENTITLEMENT_SUSPENDED"
  ]

  defp ev(event_type, effective_at, event_id) do
    %{
      entitlement_id: "providers/acme/entitlements/e1",
      event_id: event_id,
      event_type: event_type,
      effective_at: effective_at
    }
  end

  defp lifecycle_events do
    id = "providers/acme/entitlements/e1"

    [
      ev("ENTITLEMENT_CREATION_REQUESTED", "2026-01-01T00:00:00Z", id <> "-1"),
      ev("ENTITLEMENT_ACTIVE", "2026-01-02T00:00:00Z", id <> "-2"),
      ev("ENTITLEMENT_PLAN_CHANGE_REQUESTED", "2026-01-03T00:00:00Z", id <> "-3"),
      ev("ENTITLEMENT_PLAN_CHANGED", "2026-01-04T00:00:00Z", id <> "-4"),
      ev("ENTITLEMENT_PENDING_CANCELLATION", "2026-01-05T00:00:00Z", id <> "-5"),
      ev("ENTITLEMENT_CANCELLED", "2026-01-06T00:00:00Z", id <> "-6")
    ]
  end

  test "entitlement state enum is the 8 verified discovery-doc values" do
    assert Enum.sort(GV.entitlement_states()) == Enum.sort(@discovery_states)
  end

  test "transition table is 13 verified event types" do
    expected = [
      "ENTITLEMENT_ACTIVE",
      "ENTITLEMENT_CANCELLATION_REVERTED",
      "ENTITLEMENT_CANCELLED",
      "ENTITLEMENT_CANCELLING",
      "ENTITLEMENT_CREATION_REQUESTED",
      "ENTITLEMENT_DELETED",
      "ENTITLEMENT_OFFER_ACCEPTED",
      "ENTITLEMENT_OFFER_ENDED",
      "ENTITLEMENT_PENDING_CANCELLATION",
      "ENTITLEMENT_PLAN_CHANGED",
      "ENTITLEMENT_PLAN_CHANGE_CANCELLED",
      "ENTITLEMENT_PLAN_CHANGE_REQUESTED",
      "ENTITLEMENT_RENEWED"
    ]

    assert GV.transitions() |> Enum.map(&elem(&1, 0)) |> Enum.sort() == expected
  end

  test "full lifecycle fold: creation -> active -> plan change -> cancelled" do
    state = GV.fold(lifecycle_events())
    assert %GV{} = state
    assert state.status == "ENTITLEMENT_CANCELLED"
    assert state.updated_at == "2026-01-06T00:00:00Z"
    assert state.last_applied_event_id == "providers/acme/entitlements/e1-6"
  end

  test "duplicate event is an idempotent no-op (watermark ==)" do
    s1 = GV.fold(lifecycle_events())
    dup = ev("ENTITLEMENT_CANCELLED", "2026-01-06T00:00:00Z", "providers/acme/entitlements/e1-6")
    s2 = GV.fold(Enum.concat(lifecycle_events(), [dup]))
    assert s2 == s1
  end

  test "stale out-of-order event is a no-op (watermark >)" do
    s1 = GV.fold(lifecycle_events())
    stale = ev("ENTITLEMENT_ACTIVE", "2025-01-01T00:00:00Z", "providers/acme/entitlements/e1-old")
    s2 = GV.fold(Enum.concat(lifecycle_events(), [stale]))
    assert s2 == s1
  end

  test "unknown event type is a typed refusal" do
    refused = GV.reconcile(nil, ev("ENTITLEMENT_MADE_UP", "2026-01-01T00:00:00Z", "x-1"))
    assert {:error, {:unknown_event_type, "ENTITLEMENT_MADE_UP"}} = refused
  end

  test "anti-vacuity: empty event list does NOT yield ACTIVE" do
    state = GV.fold([])
    assert %GV{} = state
    assert state.status == "ENTITLEMENT_STATE_UNSPECIFIED"
    refute state.status == "ENTITLEMENT_ACTIVE"
  end

  test "malformed effective_at is refused before the watermark comparison" do
    refused =
      GV.reconcile(nil, %{
        entitlement_id: "e1",
        event_id: "x-1",
        event_type: "ENTITLEMENT_ACTIVE",
        effective_at: "zzz-not-a-timestamp"
      })

    assert {:error, {:malformed_event, :invalid_effective_at}} = refused
  end

  # --- Service Control report payload ---

  test "report payload matches the Service Control Operation shape" do
    payload =
      GV.build_usage_report(
        "op-123",
        "ecosystem.marketplace.endpoints.google.com",
        "usage-reporting-id-1",
        [
          %{
            metric_name: "ash_pplan.googleapis.com/plan_solves",
            value: 42,
            start_time: "2026-10-03T00:00:00Z",
            end_time: "2026-10-03T01:00:00Z"
          }
        ]
      )

    assert MapSet.new(Map.keys(payload)) == MapSet.new(["serviceName", "operations"])
    assert [op] = payload["operations"]
    assert op["operationId"] == "op-123"
    assert op["operationName"] == "MarketplaceUsageReporting"
    assert op["consumerId"] == "project:usage-reporting-id-1"
    assert is_binary(op["startTime"]) and is_binary(op["endTime"])

    assert [mvs] = op["metricValueSets"]
    assert mvs["metricName"] == "ash_pplan.googleapis.com/plan_solves"

    assert [mv] = mvs["metricValues"]
    assert mv["int64Value"] == "42"
    assert is_binary(mv["int64Value"])
  end

  # --- signup JWT claim checks ---

  defp b64(json), do: json |> Jason.encode!() |> Base.url_encode64(padding: false)

  defp jwt(payload) do
    [b64(%{"alg" => "RS256", "typ" => "JWT"}), b64(payload), "sig"] |> Enum.join(".")
  end

  @iss "https://www.googleapis.com/robot/v1/metadata/x509/cloud-commerce-partner@system.gserviceaccount.com"

  test "valid signup token claims accepted" do
    token =
      jwt(%{
        "iss" => @iss,
        "sub" => "account-1",
        "exp" => 4_999_999_999,
        "aud" => "svc.example.com"
      })

    assert {:ok, payload} =
             GV.validate_signup_token(token, expected_aud: "svc.example.com", now: 1_800_000_000)

    assert payload["sub"] == "account-1"
  end

  test "expired token refused" do
    token = jwt(%{"iss" => @iss, "sub" => "account-1", "exp" => 1_700_000_000})

    assert {:error, %{code: :token_expired}} =
             GV.validate_signup_token(token, now: 1_800_000_000)
  end

  test "wrong issuer refused" do
    token =
      jwt(%{"iss" => "https://evil.example.com/x509/rogue", "sub" => "a", "exp" => 4_999_999_999})

    assert {:error, %{code: :invalid_issuer}} = GV.validate_signup_token(token)
  end

  test "missing sub and wrong aud refused" do
    token = jwt(%{"iss" => @iss, "exp" => 4_999_999_999})
    assert {:error, %{code: :missing_subject}} = GV.validate_signup_token(token)

    token2 = jwt(%{"iss" => @iss, "sub" => "a", "exp" => 4_999_999_999, "aud" => "other"})

    assert {:error, %{code: :invalid_audience}} =
             GV.validate_signup_token(token2, expected_aud: "svc.example.com")
  end

  # --- regeneration (anti-vacuity on the sync itself) ---

  @tag :slow
  # Depends on external repo `/Users/sac/ggen-marketplace/packs/gcp-marketplace-saas-pack`,
  # whose `gates/030_codegen.rq` was flipped to 0-row violation polarity (2026-10-05) while
  # its `templates/gcp_validation.ex.eex:16` still invokes `codegen |> hd()`.
  @tag :external_oracle
  @tag timeout: 900_000
  test "pack re-syncs byte-identically into a run-unique scratch manifest dir" do
    # Run-unique, project-local scratch (manufacture_test precedent) so
    # concurrent suites never share a sync lock.
    scratch_root = Path.expand("../tmp/zd14_court_scratch", __DIR__)
    scratch = Path.join(scratch_root, "run-#{System.unique_integer([:positive])}")
    File.mkdir_p!(scratch)
    out = Path.join(scratch, "gcp_generated_validation.ex")

    on_exit(fn -> File.rm_rf!(scratch_root) end)

    # In-process sync (default oxigraph engine) with a trivial verify project; a
    # failing sync raises with the task's own message.
    AshPPlan.Test.GgenSync.render_jobs!(
      [
        %{
          pack_dir: @pack,
          template: Path.join(@pack, "templates/gcp_validation.ex.eex"),
          out: "gcp_generated_validation.ex"
        }
      ],
      scratch
    )

    assert File.regular?(out)

    normalize = fn path ->
      path |> File.read!() |> Code.format_string!() |> IO.iodata_to_binary()
    end

    assert normalize.(out) == normalize.(@checked_in),
           "regenerated projection differs from the checked-in one"
  end
end

defmodule AshPPlan.Sim.Marketplace.MarketplaceSimTest do
  @moduledoc """
  End-to-end marketplace-sim court: real Reactor runs over real sim processes
  (portal JWT, ProcurementApi, Pub/Sub, metering, billing) plus a real durable
  `AshPPlan.Workflow.Runtime.run` per usage event. Chicago-style: assert on
  real process state, no mocks.

  Anti-vacuity probes: expired-JWT signup refusal leaves no account, duplicate
  run id does not double-count usage, duplicate report ref does not double-
  draw the committed pool.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.Examples.UltraCode.Steps
  alias AshPPlan.Reactor.Durable.{Clock, Store.Ets}
  alias AshPPlan.Reactor.Durable.LedgerOCEL
  alias AshPPlan.Sim.Marketplace.Google.ProcurementApi
  alias AshPPlan.Sim.Marketplace.Google.Pubsub

  alias AshPPlan.Sim.Marketplace.Reactors.{
    ActivationReactor,
    ReportingReactor,
    SignupReactor,
    UsageReactor
  }

  alias AshPPlan.Sim.Marketplace.Support
  alias AshPPlan.Sim.Marketplace.Vendor.Portal
  alias Vendor.{Billing, MeteringServer}

  @aud "marketplace"
  @now 1_700_000_000
  @pool_id :edp_pool_test
  @pool_committed 10_000
  @ts 1_700_000_500

  setup do
    Clock.use_test_clock()
    on_exit(&Clock.reset/0)

    {:ok, store} = Ets.start_link()
    sim = Support.start_marketplace()
    :ok = Billing.allocate(@pool_id, @pool_committed)

    %{
      store: store,
      sim: sim,
      api: sim.api,
      portal: sim.portal,
      metering: sim.metering,
      pubsub: sim.pubsub
    }
  end

  defp signup(ctx, account_id, token) do
    Reactor.run(SignupReactor, %{
      portal: ctx.portal,
      api: ctx.api,
      jwt: token,
      now: @now,
      aud: @aud,
      account_id: account_id,
      entitlement_id: account_id <> "-ent"
    })
  end

  defp activate(ctx, account_id) do
    Reactor.run(ActivationReactor, %{
      api: ctx.api,
      account_id: account_id,
      entitlement_id: account_id <> "-ent"
    })
  end

  defp usage(ctx, run_id) do
    Reactor.run(UsageReactor, %{
      store: ctx.store,
      run_id: run_id,
      source: Steps.workflow(),
      inputs: %{frontier: [%{id: :a, status: :open, deps: []}]},
      metering: ctx.metering,
      entitlement_id: "acct-1-ent",
      ts: @ts
    })
  end

  defp report(ctx, report_ref, ent_id \\ "acct-1-ent") do
    Reactor.run(ReportingReactor, %{
      metering: ctx.metering,
      entitlement_id: ent_id,
      window_from: @ts - 100,
      window_to: @ts + 100,
      consumer_id: "acct-1",
      report_ref: report_ref,
      pool_id: @pool_id,
      pool_committed: @pool_committed
    })
  end

  defp decode(envelope) do
    {:ok, json} = Base.url_decode64(envelope.data, padding: false)
    Jason.decode!(json)
  end

  defp collect_pubsub(n, timeout \\ 2000) do
    Enum.map(1..n//1, fn _ ->
      assert_receive {:"$gen_cast", {:pubsub_message, _topic, envelope}}, timeout
      decode(envelope)
    end)
  end

  test "happy path: signup -> activation -> two real runs -> report decrements the pool", %{
    store: store,
    portal: portal,
    api: api,
    metering: metering,
    pubsub: pubsub
  } do
    Pubsub.subscribe(pubsub, "google-procurement")

    # -- signup --
    {:ok, token} =
      Portal.issue(portal, sub: "acct-1", aud: @aud, now: @now, exp_seconds: 3600)

    assert {:ok, %{account: account, entitlement: ent}} =
             signup(%{portal: portal, api: api}, "acct-1", token)

    assert account.state == "ACCOUNT_CREATED"
    assert ent.status == "ENTITLEMENT_ACTIVATION_REQUESTED"

    # -- activation: account approved BEFORE entitlement activation --
    assert {:ok, %{entitlement: active}} = activate(%{api: api}, "acct-1")
    assert active.status == "ENTITLEMENT_ACTIVE"
    assert {:ok, approved} = ProcurementApi.get_account(api, "acct-1")
    assert approved.approved? == true

    # journal ordering: creation < active, and both journaled once
    journal = ProcurementApi.event_journal(api)
    types = Enum.map(journal, & &1.event_type)
    assert types == ["ENTITLEMENT_CREATION_REQUESTED", "ENTITLEMENT_ACTIVE"]

    # lifecycle events published in order
    events = collect_pubsub(2)

    assert Enum.map(events, & &1["eventType"]) == [
             "ENTITLEMENT_CREATION_REQUESTED",
             "ENTITLEMENT_ACTIVE"
           ]

    # -- two real durable runs through UsageReactor --
    assert {:ok, %{run: run1, usage: :recorded}} =
             usage(%{store: store, metering: metering}, "wf-1")

    assert {:ok, %{run: run2, usage: :recorded}} =
             usage(%{store: store, metering: metering}, "wf-2")

    assert run1.observation.state == :succeeded
    assert run2.observation.state == :succeeded

    # duplicate run_id posts no new usage
    assert {:ok, :duplicate} =
             MeteringServer.post_usage(
               metering,
               "acct-1-ent",
               "plan_solve-wf-1",
               "plan_solve",
               500,
               @ts
             )

    assert {:ok, totals} = MeteringServer.totals(metering)
    assert totals == %{"acct-1-ent" => 1000}

    # evidence: each completed run exported real OCEL events carrying the run id
    for run_id <- ["wf-1", "wf-2"] do
      assert {:ok, [_ | _] = events} = LedgerOCEL.events(store, run_id)
      assert Enum.any?(events, &(&1.id =~ "run:#{run_id}"))
    end

    # -- reporting draws down exactly the two events' worth --
    assert {:ok,
            %{
              payload: payload,
              total: 1000,
              drawdown: :recorded,
              balance: %{committed: 10_000, spent: 1000, remaining: 9000}
            }} = report(%{metering: metering}, "report-1")

    assert payload["operationId"] == "report-1"
    assert payload["consumerId"] == "project:acct-1"

    assert %{"int64Value" => 1000} =
             payload |> get_in(["metricValueSets"]) |> hd() |> Map.get("metricValues") |> hd()

    assert {:ok, {10_000, 1000, 9000}} = Billing.balance(@pool_id)
  end

  test "refusal: expired and wrong-audience JWTs are refused at signup with no account created",
       %{
         portal: portal,
         api: api
       } do
    cases = [
      {"acct-2", [aud: @aud, exp_seconds: -60], "expired"},
      {"acct-3", [aud: "some-one-else", exp_seconds: 3600], "wrong_aud"}
    ]

    for {acct, opts, reason} <- cases do
      {:ok, token} = Portal.issue(portal, Keyword.merge([sub: acct, now: @now], opts))

      assert {:error, error} = signup(%{portal: portal, api: api}, acct, token)
      assert inspect(error) =~ "jwt_refused"
      assert inspect(error) =~ reason
      assert :error = ProcurementApi.get_account(api, acct)
    end

    assert [] = ProcurementApi.event_journal(api)
  end

  test "idempotency: re-running the same report ref does not double-draw", %{
    metering: metering,
    api: api
  } do
    # seed usage directly, then report twice with the same ref
    {:ok, _} = ProcurementApi.create_account(api, "acct-4")

    assert {:ok, :recorded} =
             MeteringServer.post_usage(
               metering,
               "acct-4-ent",
               "plan_solve-wf-9",
               "plan_solve",
               250,
               @ts
             )

    assert {:ok, %{drawdown: :recorded, balance: %{spent: 250}}} =
             report(%{metering: metering}, "report-dup", "acct-4-ent")

    assert {:ok, %{drawdown: :duplicate, balance: %{spent: 250}}} =
             report(%{metering: metering}, "report-dup", "acct-4-ent")
  end
end

defmodule Support.MarketplaceSim.MeteringBillingCourtTest do
  @moduledoc """
  Chicago-style court over the marketplace-sim metering and billing vendors:
  real GenServer process state and real ETS tables, no doubles.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias Vendor.Billing
  alias Vendor.MeteringServer

  setup do
    start_supervised!(MeteringServer)
    Billing.start()
    :ok
  end

  describe "metering" do
    test "happy path aggregates posted usage" do
      t0 = ~U[2026-10-03 00:00:00Z] |> DateTime.to_unix()
      t1 = ~U[2026-10-03 01:00:00Z] |> DateTime.to_unix()

      assert {:ok, :recorded} =
               MeteringServer.post_usage("ent-1", "evt-1", "tokens", 100, t0 + 10)

      assert {:ok, :recorded} =
               MeteringServer.post_usage("ent-1", "evt-2", "tokens", 250, t0 + 20)

      assert {:ok, 350} = MeteringServer.aggregate("ent-1", {t0, t1})
      assert {:ok, %{"ent-1" => 350}} = MeteringServer.totals()
    end

    test "duplicate usage_event_id is a no-op, no double count" do
      t0 = ~U[2026-10-03 00:00:00Z] |> DateTime.to_unix()

      assert {:ok, :recorded} = MeteringServer.post_usage("ent-1", "evt-1", "tokens", 100, t0)
      assert {:ok, :duplicate} = MeteringServer.post_usage("ent-1", "evt-1", "tokens", 100, t0)
      assert {:ok, :duplicate} = MeteringServer.post_usage("ent-1", "evt-1", "requests", 999, t0)

      assert {:ok, 100} = MeteringServer.aggregate("ent-1", {t0, t0 + 60})
    end

    test "same event id under different entitlements does not dedupe across entitlements" do
      t0 = ~U[2026-10-03 00:00:00Z] |> DateTime.to_unix()

      assert {:ok, :recorded} = MeteringServer.post_usage("ent-1", "evt-1", "tokens", 10, t0)
      assert {:ok, :recorded} = MeteringServer.post_usage("ent-2", "evt-1", "tokens", 20, t0)

      assert {:ok, %{"ent-1" => 10, "ent-2" => 20}} = MeteringServer.totals()
    end

    test "half-open window: event exactly at to_ts is excluded" do
      t0 = ~U[2026-10-03 00:00:00Z] |> DateTime.to_unix()
      t1 = ~U[2026-10-03 01:00:00Z] |> DateTime.to_unix()

      assert {:ok, :recorded} = MeteringServer.post_usage("ent-1", "evt-1", "tokens", 100, t0)
      assert {:ok, :recorded} = MeteringServer.post_usage("ent-1", "evt-2", "tokens", 200, t1)

      assert {:ok, 100} = MeteringServer.aggregate("ent-1", {t0, t1})
      assert {:ok, 300} = MeteringServer.aggregate("ent-1", {t0, t1 + 1})
    end

    test "anti-vacuity: zero usage yields zero aggregate" do
      t0 = ~U[2026-10-03 00:00:00Z] |> DateTime.to_unix()

      assert {:ok, 0} = MeteringServer.aggregate("ent-never-posted", {t0, t0 + 60})
      assert {:ok, %{}} = MeteringServer.totals()
    end
  end

  describe "billing" do
    test "allocate -> record -> balance draws down committed spend" do
      assert :ok = Billing.allocate("pool-edp", 10_000)

      assert {:ok, :recorded} = Billing.record("pool-edp", 4_000, "inv-1")
      assert {:ok, {10_000, 4_000, 6_000}} = Billing.balance("pool-edp")

      assert {:ok, :recorded} = Billing.record("pool-edp", 6_000, "inv-2")
      assert {:ok, {10_000, 10_000, 0}} = Billing.balance("pool-edp")
    end

    test "overdraw refusal exact tuple, committed spend unchanged" do
      assert :ok = Billing.allocate("pool-edp", 5_000)

      assert {:error, {:overdraw, 5_001, 5_000}} = Billing.record("pool-edp", 5_001, "inv-big")
      assert {:ok, {5_000, 0, 5_000}} = Billing.balance("pool-edp")
    end

    test "duplicate ref is a no-op without a second drawdown" do
      assert :ok = Billing.allocate("pool-edp", 10_000)

      assert {:ok, :recorded} = Billing.record("pool-edp", 3_000, "inv-1")
      assert {:ok, :duplicate} = Billing.record("pool-edp", 3_000, "inv-1")

      assert {:ok, {10_000, 3_000, 7_000}} = Billing.balance("pool-edp")
    end

    test "record against unknown pool is refused" do
      assert {:error, :unknown_pool} = Billing.record("pool-ghost", 100, "inv-ghost")
      assert {:error, :unknown_pool} = Billing.balance("pool-ghost")
    end
  end
end
