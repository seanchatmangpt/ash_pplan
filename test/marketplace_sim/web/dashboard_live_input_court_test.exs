defmodule AshPPlan.MarketplaceSim.Web.DashboardLiveInputCourtTest do
  @moduledoc """
  Input court for DashboardLive: forged `start_run` run ids are refused with the
  id refusal flash and start no run; a valid id is accepted (control); the
  disconnected static render owns no telemetry handler.
  """

  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint AshPPlan.MarketplaceSim.Endpoint
  @refusal "Run ID must be 1-64 characters of letters, digits, _ or -."

  setup_all do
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

  defp dash_handler_ids do
    for %{id: id} <- :telemetry.list_handlers([]),
        is_binary(id) and String.starts_with?(id, "mp_dash_"),
        do: id
  end

  describe "forged start_run ids" do
    for {label, run_id} <- [
          {"whitespace-only", "   "},
          {"65 characters", String.duplicate("a", 65)},
          {"illegal characters", "a b!"}
        ] do
      test "#{label} is refused with the id flash and starts no run", %{conn: conn} do
        {:ok, view, _html} = live(conn, "/dashboard")

        html =
          view
          |> element("#start-run-form")
          |> render_submit(run: %{run_id: unquote(run_id)})

        assert html =~ @refusal
        assert length(Regex.scan(~r/data-run-row=/, html)) == 0
        assert length(Regex.scan(~r/data-run-row=/, render(view))) == 0
      end
    end

    test "control: a valid id is accepted, no refusal flash, run row appears", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/dashboard")
      run_id = "input-court-#{System.unique_integer([:positive])}"

      html =
        view
        |> element("#start-run-form")
        |> render_submit(run: %{run_id: run_id})

      refute html =~ @refusal

      wait_until(fn ->
        assert element(view, "[data-run-row='#{run_id}']") |> render() =~ run_id
      end)
    end

    test "control: a 64-character id is the accepted boundary", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/dashboard")
      run_id = String.duplicate("b", 64)

      html = view |> element("#start-run-form") |> render_submit(run: %{run_id: run_id})
      refute html =~ @refusal

      wait_until(fn ->
        assert length(Regex.scan(~r/data-run-row=/, render(view))) == 1
      end)
    end
  end

  describe "disconnected static render" do
    test "GET /dashboard renders without attaching any telemetry handler", %{conn: conn} do
      # Settle: handlers from LiveViews of earlier tests detach asynchronously
      # via their watcher's :DOWN monitor.
      wait_until(fn -> assert dash_handler_ids() == [] end)

      before_ids = :telemetry.list_handlers([]) |> Enum.map(& &1.id) |> Enum.sort()

      conn = get(conn, "/dashboard")
      assert html_response(conn, 200) =~ "ash_pplan Fleet Dashboard"

      after_ids = :telemetry.list_handlers([]) |> Enum.map(& &1.id) |> Enum.sort()

      assert dash_handler_ids() == []
      assert after_ids == before_ids
    end
  end
end
