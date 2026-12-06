defmodule AshPPlan.Playground.Web.WalTelemetryLiveTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AshPPlan.Playground.{EngineBridge, WalStore}
  alias AshPPlan.Reactor.Durable.Store.Wal
  alias AshPPlan.Telemetry.Broadcaster
  alias AshPPlan.Telemetry.Emit.Broadcaster, as: EmitBroadcaster

  @endpoint AshPPlan.Playground.Endpoint

  setup_all do
    Application.put_env(:ash_pplan, AshPPlan.Playground.Endpoint,
      server: false,
      secret_key_base: String.duplicate("p", 64),
      pubsub_server: AshPPlan.Playground.PubSub,
      adapter: Bandit.PhoenixAdapter,
      render_errors: [view: AshPPlan.Playground.ErrorView, accepts: ~w(html json)],
      live_view: [signing_salt: "cop_play_salt"]
    )

    start_supervised!({Phoenix.PubSub, name: AshPPlan.Playground.PubSub})
    start_supervised!(AshPPlan.Playground.Endpoint)
    :ok
  end

  setup do
    prev_impl = Application.get_env(:ash_pplan, :emit_impl)
    prev_wal_path = Application.get_env(:ash_pplan, :playground_wal_path)

    wal_path =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_pg_wal_test_#{System.unique_integer([:positive])}.wal"
      )

    Application.put_env(:ash_pplan, :emit_impl, EmitBroadcaster)
    Application.put_env(:ash_pplan, :playground_wal_path, wal_path)

    start_supervised!(Broadcaster)
    start_supervised!({WalStore, path: wal_path})

    on_exit(fn ->
      case prev_impl do
        nil -> Application.delete_env(:ash_pplan, :emit_impl)
        impl -> Application.put_env(:ash_pplan, :emit_impl, impl)
      end

      case prev_wal_path do
        nil -> Application.delete_env(:ash_pplan, :playground_wal_path)
        p -> Application.put_env(:ash_pplan, :playground_wal_path, p)
      end

      File.rm(wal_path)
    end)

    %{conn: build_conn(), wal_path: wal_path}
  end

  test "source contracts: EngineBridge and PlaygroundLive use Store.Wal instead of Store.Ets" do
    root = Path.expand("../../..", __DIR__)
    engine_bridge_src = File.read!(Path.join(root, "test/support/playground/engine_bridge.ex"))

    playground_live_src =
      File.read!(Path.join(root, "test/support/playground/web/live/playground_live.ex"))

    assert engine_bridge_src =~ "Store.Wal"
    refute engine_bridge_src =~ "Store.Ets"

    assert playground_live_src =~ "Wal"
    refute playground_live_src =~ "Ets.start_link()"
  end

  test "streams live Store.Wal telemetry into ticker and preserves tape across CAD> CRASH reopen",
       %{conn: conn, wal_path: wal_path} do
    {:ok, view, html} = live(conn, "/cop")
    assert html =~ "Store.Wal mounted"

    wal = WalStore.get()
    assert %Wal{path: ^wal_path} = wal
    old_writer = wal.writer

    # Perform a real NTE bump through the UI -> EngineBridge -> Store.Wal
    view
    |> element("#nte-slider")
    |> render_change(%{"nte" => "1500"})

    assert render(view) =~ "NTE BUMP COMMITTED: $1500"
    assert tape_count(view) == 2

    # External WAL write on the supervised WalStore streams live into PlaygroundLive
    {:ok, _cp} =
      Wal.record(
        wal,
        "rel-1",
        "step-live-sensor",
        "live_wal_probe",
        %{psi: 42.5},
        %{}
      )

    # Allow PubSub message processing in LiveView process
    live_html = render(view)
    assert live_html =~ "STORE_WAL"
    assert live_html =~ "WAL record"
    assert live_html =~ "step=step-live-sensor"
    assert tape_count(view) == 3

    # Trigger real CAD> CRASH (closes Store.Wal and reopens from disk)
    view
    |> element("#cad-bar form")
    |> render_submit(%{"cmd" => "CRASH"})

    crash_html = render(view)
    assert crash_html =~ "CRASH RECOVERY: Store.Wal closed and reopened (3 checkpoints preserved)"
    assert tape_count(view) == 3

    reopened_wal = WalStore.get()
    assert reopened_wal.writer != old_writer
    assert Process.alive?(reopened_wal.writer)

    # Tape read directly from reopened WAL matches all 3 durable checkpoints
    tape_ids = Enum.map(EngineBridge.get_run_tape(reopened_wal, "rel-1"), & &1.id)
    assert "step-1-intake" in tape_ids
    assert "step-nte-adjustment" in tape_ids
    assert "step-live-sensor" in tape_ids
  end

  defp tape_count(view) do
    scrubber_html =
      view
      |> element("#forensic-scrubber-stage")
      |> render()

    [_, encoded] = Regex.run(~r/data-tape="([^"]*)"/, scrubber_html)

    encoded
    |> String.replace("&quot;", "\"")
    |> String.replace("&amp;", "&")
    |> Jason.decode!()
    |> length()
  end
end
