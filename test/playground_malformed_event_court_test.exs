defmodule AshPPlan.PlaygroundMalformedEventCourtTest do
  @moduledoc """
  Malformed-event court for `AshPPlan.Playground.PlaygroundLive`.

  Hostile client payloads (missing params, NTE over the ceiling, unknown quick-signal action,
  non-binary signal label) must leave the LiveView process alive and surface a refusal in the
  status toast. Control: a valid `adjust_nte` still commits.
  """

  use ExUnit.Case, async: false

  @moduletag :slow
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint AshPPlan.Playground.Endpoint

  setup_all do
    previous = Application.fetch_env(:ash_pplan, AshPPlan.Playground.Endpoint)

    Application.put_env(:ash_pplan, AshPPlan.Playground.Endpoint,
      server: false,
      secret_key_base: String.duplicate("p", 64),
      pubsub_server: AshPPlan.Playground.PubSub,
      adapter: Bandit.PhoenixAdapter,
      render_errors: [view: AshPPlan.Playground.ErrorView, accepts: ~w(html json)],
      live_view: [signing_salt: "cop_play_salt"]
    )

    on_exit(fn ->
      case previous do
        {:ok, v} -> Application.put_env(:ash_pplan, AshPPlan.Playground.Endpoint, v)
        :error -> Application.delete_env(:ash_pplan, AshPPlan.Playground.Endpoint)
      end
    end)

    start_supervised!({Phoenix.PubSub, name: AshPPlan.Playground.PubSub})
    start_supervised!(AshPPlan.Playground.Endpoint)
    :ok
  end

  setup do
    {:ok, conn: build_conn()}
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp assert_refused(view, html) do
    assert Process.alive?(view.pid)
    assert html =~ ~r/refused/i
    assert has_element?(view, "#last-status-toast")
    assert assigns(view).last_status_msg =~ ~r/refused/i
    refute html =~ "NTE BUMP COMMITTED"
  end

  test "select_incident with no params is refused, view alive", %{conn: conn} do
    {:ok, view, _} = live(conn, "/")
    html = render_hook(view, "select_incident", %{})
    assert_refused(view, html)
  end

  test "adjust_nte over the ceiling is refused, view alive", %{conn: conn} do
    {:ok, view, _} = live(conn, "/")
    html = render_hook(view, "adjust_nte", %{"nte" => "999999"})
    assert_refused(view, html)
  end

  test "quick_signal with unknown action is refused, view alive", %{conn: conn} do
    {:ok, view, _} = live(conn, "/")
    html = render_hook(view, "quick_signal", %{"action" => "no_such_action"})
    assert_refused(view, html)
  end

  test "emit_engine_signal with non-binary label is refused, view alive", %{conn: conn} do
    {:ok, view, _} = live(conn, "/")
    run_id = assigns(view).incident.run_id

    html =
      render_hook(view, "emit_engine_signal", %{
        "run_id" => run_id,
        "label" => 12_345,
        "payload" => %{}
      })

    assert_refused(view, html)
  end

  test "control: valid adjust_nte still commits after refusals", %{conn: conn} do
    {:ok, view, _} = live(conn, "/")
    assert_refused(view, render_hook(view, "adjust_nte", %{"nte" => "999999"}))

    html = render_hook(view, "adjust_nte", %{"nte" => "1400"})
    assert Process.alive?(view.pid)
    assert html =~ "NTE BUMP COMMITTED: $1400"
  end
end
