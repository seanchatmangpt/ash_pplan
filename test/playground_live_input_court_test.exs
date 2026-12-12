defmodule AshPPlan.PlaygroundLiveInputCourtTest do
  @moduledoc """
  Forged-input court for `AshPPlan.Playground.PlaygroundLive`.

  Events are sent with `render_hook/3` (the wire path a forged client uses, bypassing the
  form/button DOM). Forged `nte` and `scenario` payloads must leave the LiveView process
  alive, leave the incident state unchanged, and surface a typed `REFUSED:` message.
  Controls prove the same code paths still admit valid input.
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

  describe "forged nte input" do
    for {label, forged} <- [
          {"non-numeric string", "abc"},
          {"trailing garbage", "1400abc"},
          {"decimal", "12.5"},
          {"negative", "-50"},
          {"empty", ""}
        ] do
      test "#{label} (#{inspect(forged)}) is refused and the view stays alive", %{conn: conn} do
        {:ok, view, _html} = live(conn, "/")
        before_nte = nte_badge(view)

        html = render_hook(view, "adjust_nte", %{"nte" => unquote(forged)})

        assert Process.alive?(view.pid)
        assert html =~ "REFUSED: NTE must be a non-negative integer."
        assert has_element?(view, "#last-status-toast", "REFUSED: NTE must be a non-negative")
        assert nte_badge(view) == before_nte
        refute html =~ "NTE BUMP COMMITTED"
      end
    end

    test "control: valid integer string is admitted", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      html = render_hook(view, "adjust_nte", %{"nte" => "1400"})

      assert html =~ "NTE BUMP COMMITTED: $1400"
      refute html =~ "REFUSED: NTE must be"
      assert has_element?(view, "#margin-status-tag[data-admitted='true']")
    end
  end

  describe "forged scenario input" do
    for forged <- ["no_such_scenario", "", "NOMINAL", "nominal; drop"] do
      test "unknown scenario #{inspect(forged)} is refused and the view stays alive",
           %{conn: conn} do
        {:ok, view, _html} = live(conn, "/")

        html = render_hook(view, "select_scenario", %{"scenario" => unquote(forged)})

        assert Process.alive?(view.pid)
        assert html =~ "REFUSED: Unknown scenario."
        assert has_element?(view, "#last-status-toast", "REFUSED: Unknown scenario.")
        # Initial scenario (hazard drift, Z = 2.81) is untouched.
        assert has_element?(view, "#hazard-z-badge[data-hazard-z='2.81']")
        refute html =~ "Switched scenario"
      end
    end

    test "control: known scenario is admitted", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      html = render_hook(view, "select_scenario", %{"scenario" => "nominal"})

      assert html =~ "Switched scenario: nominal"
      refute html =~ "REFUSED: Unknown scenario."
      assert has_element?(view, "#hazard-z-badge[data-hazard-z='0.8']")
    end
  end

  test "view survives a forged sequence and still serves a valid event", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    render_hook(view, "adjust_nte", %{"nte" => "x"})
    render_hook(view, "select_scenario", %{"scenario" => "zzz"})
    assert Process.alive?(view.pid)

    html = render_hook(view, "adjust_nte", %{"nte" => "1500"})
    assert html =~ "NTE BUMP COMMITTED: $1500"
  end

  defp nte_badge(view) do
    view |> render() |> then(&Regex.run(~r/ADJUST NTE CEILING:.*?\$(\d+)/s, &1))
  end
end
