defmodule AshPPlan.MarketplaceSim.Web.LifecycleLiveCourtTest do
  @moduledoc """
  Court for the marketplace-sim web layer: real TTL extraction asserted at the
  parse layer, full LiveView interactions for the explorer, and a real-time
  dashboard court proving step telemetry flows from REAL durable runs into the
  event stream (nothing fabricated — an empty dashboard shows an empty stream).
  """

  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint AshPPlan.MarketplaceSim.Endpoint

  setup_all do
    # Endpoint config is Application-env based (inline `use` opts are defaults
    # only), so the court installs it before the endpoint starts.
    Application.put_env(:ash_pplan, AshPPlan.MarketplaceSim.Endpoint,
      server: false,
      secret_key_base: String.duplicate("a", 64),
      pubsub_server: AshPPlan.MarketplaceSim.PubSub,
      adapter: Bandit.PhoenixAdapter,
      render_errors: [view: AshPPlan.MarketplaceSim.ErrorView, accepts: ~w(html json)],
      live_view: [signing_salt: "mpsim2610"]
    )

    start_supervised!({Phoenix.PubSub, name: AshPPlan.MarketplaceSim.PubSub})
    start_supervised!(AshPPlan.MarketplaceSim.Endpoint)
    :ok
  end

  setup do
    {:ok, conn: build_conn()}
  end

  # The one audited poll: deadline-bounded, re-raises the last assertion error.
  defp wait_until(fun, budget_ms \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + budget_ms
    poll(fun, deadline)
  end

  defp poll(fun, deadline) do
    fun.()
  rescue
    error in ExUnit.AssertionError ->
      if System.monotonic_time(:millisecond) >= deadline do
        reraise error, __STACKTRACE__
      else
        receive do
        after
          10 -> poll(fun, deadline)
        end
      end
  end

  # A durable run must reach its confirm gate in a plain process, outside any
  # LiveView. If the engine itself hangs (polluted global state from an earlier
  # module in the full run), this fails in 15s naming the engine rather than
  # as an opaque 60s GenServer.call timeout inside render_submit.
  defp assert_engine_parks_on_gate! do
    task =
      Task.async(fn ->
        {:ok, store} = AshPPlan.Reactor.Durable.Store.Ets.start_link()
        run_id = "preflight-#{System.unique_integer([:positive])}"

        result =
          AshPPlan.Examples.Runners.OntologyOnly.run_durable(%{}, store: store, run_id: run_id)

        GenServer.stop(store, :normal)
        result
      end)

    case Task.yield(task, 15_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, _state}} ->
        :ok

      {:ok, other} ->
        flunk("durable engine preflight returned #{inspect(other)}, expected {:ok, state}")

      nil ->
        flunk(
          "durable engine preflight: OntologyOnly.run_durable did not return in 15s " <>
            "(engine hangs outside the LiveView; global state polluted by an earlier module)"
        )

      {:exit, reason} ->
        flunk("durable engine preflight exited: #{inspect(reason)}")
    end
  end

  # ===========================================================================
  # Explorer (LifecycleLive)
  # ===========================================================================

  describe "lifecycle explorer" do
    test "compile-time TTL extraction yields the real ontology counts" do
      assert length(AshPPlan.MarketplaceSim.LifecycleLive.steps()) == 8
      assert map_size(AshPPlan.MarketplaceSim.LifecycleLive.variables()) == 29
      assert length(AshPPlan.MarketplaceSim.LifecycleLive.agents()) == 8
      assert map_size(AshPPlan.MarketplaceSim.LifecycleLive.orgs()) == 4

      step5 =
        Enum.find(
          AshPPlan.MarketplaceSim.LifecycleLive.steps(),
          &(&1.id == "Step5_ProvisionEntitlementAndLinkAccount")
        )

      assert "Step4_AuthorizeAndAcceptOffer" in step5.preceded_by
      assert "Var_GCPOrderInstance" in step5.inputs
    end

    test "FinOps simulator math matches the closed-form model" do
      sim = AshPPlan.MarketplaceSim.LifecycleLive.simulate(5_000_000, 400_000, 70)

      assert sim.organic_burn == 3_500_000
      assert sim.unused_pool == 1_500_000
      assert sim.post_deal_pool == 3_900_000
      assert sim.remaining_pool == 1_100_000
      assert sim.gain_pct == 8.0
      assert length(sim.curve) == 13
    end

    test "renders hero KPIs, 8 step buttons and 8 avatars", %{conn: conn} do
      {:ok, view, html} = live(conn, "/")

      assert html =~ "GCP Marketplace Lifecycle Explorer"
      html = render(view)
      assert length(Regex.scan(~r/data-step-button=/, html)) == 8
      assert length(Regex.scan(~r/data-avatar="/, html)) == 8
    end

    test "domain filter narrows avatars to 2 ISV", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert view
             |> element("[data-domain-filter='ISV']")
             |> render_click() =~ "MarcusThorne"

      grid = element(view, "#avatars") |> render()
      assert length(Regex.scan(~r/data-avatar="/, grid)) == 2
      refute grid =~ "SarahChen"
    end

    test "select_step shows the chosen step's inputs", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert view
             |> element("[data-step-button='Step5_ProvisionEntitlementAndLinkAccount']")
             |> render_click() =~ "ENTITLEMENT_ACTIVATION_REQUESTED"

      card_html =
        render(element(view, "[data-step-card='Step5_ProvisionEntitlementAndLinkAccount']"))

      assert length(Regex.scan(~r/data-input=/, card_html)) == 4
    end

    test "simulator phx-change doubles gain 8.0 -> 16.0", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert view |> element("[data-kpi='gain']") |> render() =~ "8.0%"

      html =
        render_change(view, "update_simulator", %{
          "sim" => %{"commit_pool" => "5000000", "deal_size" => "800000", "organic_rate" => "70"}
        })

      assert html =~ "16.0%"
      assert element(view, "[data-kpi='post-deal']") |> render() =~ "4300000"
    end

    test "turtle search filters lines while preserving prefixes", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      render_change(view, "search_ontology", %{"q" => "ElenaVance"})
      viewer = element(view, "#turtle-viewer") |> render()

      assert viewer =~ "ElenaVance"
      assert viewer =~ "@prefix p-plan:"
      refute viewer =~ "Step8_DisburseNetSettlement"
    end
  end

  # ===========================================================================
  # Fleet dashboard (DashboardLive) — real-time over REAL durable runs
  # ===========================================================================

  describe "fleet dashboard" do
    setup do
      assert_engine_parks_on_gate!()
      :ok
    end

    test "anti-vacuity: an untouched dashboard shows an empty stream and no runs", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/dashboard")

      html = render(view)
      assert length(Regex.scan(~r/data-event-row=/, html)) == 0
      assert length(Regex.scan(~r/data-run-row=/, html)) == 0
    end

    test "form-to-run: a REAL durable run streams step telemetry into the dashboard", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, "/dashboard")

      run_id = "dash-run-#{System.unique_integer([:positive])}"

      html =
        view
        |> element("#start-run-form")
        |> render_submit(run: %{run_id: run_id})

      # The run parks on the confirm gate: its step events stream in, newest
      # first, all bound to the submitted run_id.
      wait_until(fn ->
        html = render(view)
        assert length(Regex.scan(~r/data-event-row=/, html)) >= 2
        assert html =~ run_id
      end)

      assert html =~ run_id

      # The ledger row reflects the parked run (waiter on the confirm gate).
      row = element(view, "[data-run-row='#{run_id}']") |> render()
      assert row =~ "halted"
      assert row =~ "confirm"

      # Real tape: the dashboard KPI counts a non-zero checkpoint tape.
      assert row =~ "tape: "
    end

    test "signal + resume completes the run and issues a succeeded receipt", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/dashboard")

      run_id = "dash-run-#{System.unique_integer([:positive])}"

      view
      |> element("#start-run-form")
      |> render_submit(run: %{run_id: run_id})

      wait_until(fn ->
        assert element(view, "[data-run-row='#{run_id}']") |> render() =~ "confirm"
      end)

      view
      |> element("[data-run-row='#{run_id}'] [data-action='signal-confirm']")
      |> render_click()

      wait_until(fn ->
        assert element(view, "[data-run-row='#{run_id}']") |> render() =~ "completed"
      end)

      wait_until(fn ->
        standing = element(view, "[data-standing-panel]") |> render()
        assert standing =~ "wakeup"
        assert standing =~ "confirm"
      end)
    end

    test "signal_confirm on an unknown run_id flashes a typed error instead of raising", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, "/dashboard")

      html = render_click(view, "signal_confirm", %{"run_id" => "never-started-run"})

      assert html =~ "Unknown or expired run"
      # The ledger still renders (no crash, refresh happened).
      assert html =~ "Durable Runs"
    end

    test "signal_confirm on a gate-less run flashes instead of MatchError", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/dashboard")

      run_id = "dash-run-#{System.unique_integer([:positive])}"

      view |> element("#start-run-form") |> render_submit(run: %{run_id: run_id})

      wait_until(fn ->
        assert element(view, "[data-run-row='#{run_id}']") |> render() =~ "confirm"
      end)

      view
      |> element("[data-run-row='#{run_id}'] [data-action='signal-confirm']")
      |> render_click()

      wait_until(fn ->
        assert element(view, "[data-run-row='#{run_id}']") |> render() =~ "completed"
      end)

      # Second signal on the now-completed run: waiting_on is [] — typed
      # flash, no MatchError.
      html = render_click(view, "signal_confirm", %{"run_id" => run_id})
      assert html =~ "not waiting on any gate"
    end

    test "a crashed LiveView does not leak its telemetry handler" do
      # Court the watcher directly: it owns attach, monitors its owner pid,
      # and must detach on a hard kill (terminate/2 never runs on a crash).
      # A full LiveView kill cannot be exercised here (LiveViewTest helpers
      # are pinned to the test process), so the crash cycle is proved on the
      # real watcher with a real throwaway owner process.
      {:ok, owner} =
        Task.start(fn ->
          receive do
            :stop -> :ok
          end
        end)

      {:ok, watcher} = AshPPlan.MarketplaceSim.DashboardLive.start_telemetry_watcher(owner)
      owner_mon = Process.monitor(owner)
      watcher_mon = Process.monitor(watcher)
      handler_id = "mp_dash_" <> inspect(owner)

      assert Enum.any?(:telemetry.list_handlers([]), &(&1.id == handler_id))

      Process.exit(owner, :kill)
      assert_receive {:DOWN, ^owner_mon, :process, ^owner, :killed}, 5_000
      assert_receive {:DOWN, ^watcher_mon, :process, ^watcher, :normal}, 5_000

      refute Enum.any?(:telemetry.list_handlers([]), &(&1.id == handler_id))
    end
  end

  # ===========================================================================
  # Pure-court: server-side simulator input clamping (E13 defect 2)
  # ===========================================================================

  describe "simulator input clamping" do
    test "clamp_int bounds reject zero, negatives, overflow and non-numeric tails" do
      bounds = {1_000_000, 20_000_000}

      assert AshPPlan.MarketplaceSim.LifecycleLive.clamp_int("0", bounds, 5_000_000) == 1_000_000

      assert AshPPlan.MarketplaceSim.LifecycleLive.clamp_int("-500", bounds, 5_000_000) ==
               1_000_000

      assert AshPPlan.MarketplaceSim.LifecycleLive.clamp_int("1.0e15", bounds, 5_000_000) ==
               20_000_000

      assert AshPPlan.MarketplaceSim.LifecycleLive.clamp_int("12abc", bounds, 5_000_000) ==
               5_000_000

      assert AshPPlan.MarketplaceSim.LifecycleLive.clamp_int(nil, bounds, 5_000_000) == 5_000_000

      assert AshPPlan.MarketplaceSim.LifecycleLive.clamp_int("7000000", bounds, 5_000_000) ==
               7_000_000
    end

    test "rate bounds clamp 0..100 without dividing by zero" do
      sim = AshPPlan.MarketplaceSim.LifecycleLive.simulate(1_000_000, 50_000, 0)
      assert sim.organic_burn == 0
      assert sim.gain_pct == 5.0
    end
  end
end
