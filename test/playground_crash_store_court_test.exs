defmodule AshPPlan.PlaygroundCrashStoreCourtTest do
  @moduledoc """
  Crash-recovery court for `AshPPlan.Playground.PlaygroundLive`.

  The `{:cad_action, :crash, _, _}` message closes the view's WAL and reopens it from disk.
  Healthy WAL: the reopened store serves a following event. Unopenable WAL (the `.wal` path
  replaced by a directory on the real filesystem): store becomes nil, a visible `Crash recovery
  failed` status is rendered, and a following event is refused with a typed message instead of
  raising.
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

  defp crash(view) do
    send(view.pid, {:cad_action, :crash, "WO", %{}})
    render(view)
  end

  test "healthy WAL: crash reopens the store and a following event is admitted", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    assert assigns(view).owns_store?, "court requires the view to own its WAL"

    html = crash(view)

    assert html =~ "CRASH RECOVERY: Store.Wal closed and reopened"
    refute is_nil(assigns(view).store)

    html = render_hook(view, "adjust_nte", %{"nte" => "1400"})
    assert Process.alive?(view.pid)
    assert html =~ "NTE BUMP COMMITTED: $1400"
  end

  test "unopenable WAL: store is nil, error visible, following event does not raise",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    assert assigns(view).owns_store?, "court requires the view to own its WAL"
    path = assigns(view).wal_path

    # Real filesystem condition: a directory occupies the WAL path, so open fails (eisdir).
    File.rm!(path)
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf(path) end)

    html = crash(view)

    assert Process.alive?(view.pid)
    assert is_nil(assigns(view).store)
    assert html =~ "Crash recovery failed"
    assert has_element?(view, "#last-status-toast", "Crash recovery failed")

    html = render_hook(view, "adjust_nte", %{"nte" => "1400"})
    assert Process.alive?(view.pid)
    assert html =~ "REFUSED: store unavailable after failed crash recovery."
    refute html =~ "NTE BUMP COMMITTED"
  end
end
