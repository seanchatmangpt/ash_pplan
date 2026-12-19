defmodule AshPPlan.FrontierEvidenceTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  test "projects control-plane evidence without taking runtime authority" do
    descriptor = %{
      resource: Example.Resource,
      actions: [%{name: :advance, type: :update}],
      closure: %{
        hierarchical_process_semantics?: true,
        nondeterministic_policy_validation?: true,
        timer_dispatch?: true
      },
      authority: %{
        lifecycle_legality: AshStateMachine,
        timer_dispatch: AshPPlan.Scheduler,
        saga_execution: Reactor
      }
    }

    fragment =
      AshPPlan.FrontierEvidence.from_control_plane(
        descriptor,
        {:ok, %{valid?: true, policy: "fond-policy-1"}},
        producer_head: "e6fff05917d0976daa5e052015716d8b7f6857ad",
        standing: "PARTIAL_ALIVE"
      )

    assert fragment.schema == "frontier-evidence/v1"
    assert fragment.producer == "ash_pplan"
    assert fragment.authority_ceiling == "CONSTRUCT"
    assert fragment.artifact_hash =~ ~r/^ni:\/\/\/sha-512;[A-Za-z0-9_-]{86}$/
    assert "job_schedule" in fragment.refused
    assert "reactor_execution" in fragment.refused
  end

  test "same descriptor and validation produce the same hash" do
    descriptor = %{resource: "Example", closure: %{fond?: true}}
    validation = {:ok, %{valid?: true}}
    opts = [producer_head: "head"]

    first = AshPPlan.FrontierEvidence.from_control_plane(descriptor, validation, opts)
    second = AshPPlan.FrontierEvidence.from_control_plane(descriptor, validation, opts)

    assert first.artifact_hash == second.artifact_hash
  end
end

defmodule AshPPlan.GraphLawBridgeUnavailableTest do
  @moduledoc """
  Optional-dependency boundary court for `AshPPlan.GraphLawBridge`.

  `ash_graphlaw` is NOT declared in `mix.exs`. This test proves:
  1. The default (absent) path fails closed with `{:error, {:unsupported, :ash_graphlaw}}`.
  2. Loaded modules lacking `law/3` (e.g. `Map`) are refused identically.
  3. Serialization and `:graphlaw_module` stripping via a minimal contract probe
     module implementing `law/3` and `capabilities/1` (justified solely because
     the optional dependency is absent from `mix.exs`).
  """

  use ExUnit.Case, async: true

  alias AshPPlan.GraphLawBridge
  alias AshPPlan.Workflow.Model

  @unsupported {:error, {:unsupported, :ash_graphlaw}}

  defmodule ContractProbe do
    @moduledoc false
    def law(data, steps, opts), do: {:ok, %{data: data, steps: steps, opts: opts}}
    def capabilities(opts), do: {:ok, %{opts: opts}}
  end

  defp model do
    {:ok, m} =
      Model.new(%{
        name: :board_briefing_saga,
        version: "1.0.0",
        goal: "verified \"saga\"",
        tasks: [
          %{id: :observe, capability: "Repository.Observe", depends_on: []},
          %{id: :verify, capability: "Verification.Run", depends_on: [:observe]}
        ]
      })

    m
  end

  test "absent optional dep and modules lacking law/3 fail closed" do
    refute GraphLawBridge.available?()
    refute GraphLawBridge.available?(graphlaw_module: Map)
    refute GraphLawBridge.available?(graphlaw_module: AshPPlan.NoSuchEngine)
    assert GraphLawBridge.available?(graphlaw_module: ContractProbe)

    assert @unsupported = GraphLawBridge.capabilities(graphlaw_module: AshPPlan.NoSuchEngine)
    assert @unsupported = GraphLawBridge.verify_invariants("ttl", [], graphlaw_module: Map)

    assert @unsupported =
             GraphLawBridge.verify_standing(%{run_id: "r"}, [], graphlaw_module: Map)
  end

  test "capabilities, verify_invariants, verify_workflow and verify_standing dispatch cleanly" do
    assert {:ok, %{opts: [timeout: 5]}} =
             GraphLawBridge.capabilities(graphlaw_module: ContractProbe, timeout: 5)

    assert {:ok, %{data: "ttl", steps: [%{"op" => "x"}], opts: [timeout: 9]}} =
             GraphLawBridge.verify_invariants("ttl", [%{"op" => "x"}],
               graphlaw_module: ContractProbe,
               timeout: 9
             )

    assert {:ok, %{data: wf_ttl, steps: wf_steps, opts: []}} =
             GraphLawBridge.verify_workflow(model(), GraphLawBridge.default_workflow_steps(),
               graphlaw_module: ContractProbe
             )

    assert wf_steps == [%{"op" => "validate", "profile" => "ash_pplan_workflow"}]
    assert wf_ttl =~ "pplan:wf_board_briefing_saga a pplan:Plan"
    assert wf_ttl =~ ~s(ashp:goal "verified \\"saga\\"")
    assert wf_ttl =~ ~s(ashp:version "1.0.0")
    assert wf_ttl =~ "pplan:task_observe a pplan:Step"
    assert wf_ttl =~ ~s(ashp:capability "verification.Run")
    assert wf_ttl =~ "pplan:isPrecededBy pplan:task_observe"

    assert {:error, _} =
             GraphLawBridge.verify_workflow(%{not: :a_workflow}, [],
               graphlaw_module: ContractProbe
             )

    assert {:ok, %{data: st_ttl, steps: st_steps}} =
             GraphLawBridge.verify_standing(
               %{run_id: "r-1", standing: "ALIVE"},
               GraphLawBridge.default_standing_steps(),
               graphlaw_module: ContractProbe
             )

    assert st_steps == [%{"op" => "validate", "profile" => "ash_pplan_standing"}]
    assert st_ttl =~ "ashp:run_r_1 a ashp:StandingRun"
    assert st_ttl =~ ~s(ashp:standing "ALIVE")
  end
end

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

defmodule AshPPlan.PlaygroundLiveInputCourtTest do
  @moduledoc """
  Forged-input and malformed-event court for `AshPPlan.Playground.PlaygroundLive`.

  Sends hostile payloads via `render_hook/3` (the wire path a forged client uses):
  the LiveView must stay alive, leave incident state unchanged, and surface a
  refusal toast. Controls prove the same paths still admit valid input.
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

  defp nte_badge(view),
    do: view |> render() |> then(&Regex.run(~r/ADJUST NTE CEILING:.*?\$(\d+)/s, &1))

  test "forged nte inputs are refused leaving state unchanged; valid nte commits", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    before_nte = nte_badge(view)

    for forged <- ["abc", "1400abc", "12.5", "-50", ""] do
      html = render_hook(view, "adjust_nte", %{"nte" => forged})
      assert Process.alive?(view.pid)
      assert html =~ "REFUSED: NTE must be a non-negative integer."
      assert has_element?(view, "#last-status-toast", "REFUSED: NTE must be a non-negative")
      assert nte_badge(view) == before_nte
      refute html =~ "NTE BUMP COMMITTED"
    end

    html = render_hook(view, "adjust_nte", %{"nte" => "1400"})
    assert html =~ "NTE BUMP COMMITTED: $1400"
    refute html =~ "REFUSED: NTE must be"
    assert has_element?(view, "#margin-status-tag[data-admitted='true']")
  end

  test "unknown scenarios are refused leaving hazard badge unchanged; known scenario admits", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/")

    for forged <- ["no_such_scenario", "", "NOMINAL", "nominal; drop"] do
      html = render_hook(view, "select_scenario", %{"scenario" => forged})
      assert Process.alive?(view.pid)
      assert html =~ "REFUSED: Unknown scenario."
      assert has_element?(view, "#last-status-toast", "REFUSED: Unknown scenario.")
      assert has_element?(view, "#hazard-z-badge[data-hazard-z='2.81']")
      refute html =~ "Switched scenario"
    end

    html = render_hook(view, "select_scenario", %{"scenario" => "nominal"})
    assert html =~ "Switched scenario: nominal"
    refute html =~ "REFUSED: Unknown scenario."
    assert has_element?(view, "#hazard-z-badge[data-hazard-z='0.8']")
  end

  test "malformed events refuse without crashing; valid adjust_nte still commits afterward", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/")
    run_id = assigns(view).incident.run_id

    for {event, params} <- [
          {"select_incident", %{}},
          {"adjust_nte", %{"nte" => "999999"}},
          {"quick_signal", %{"action" => "no_such_action"}},
          {"emit_engine_signal", %{"run_id" => run_id, "label" => 12_345, "payload" => %{}}},
          {"adjust_nte", %{"nte" => "x"}},
          {"select_scenario", %{"scenario" => "zzz"}}
        ] do
      html = render_hook(view, event, params)
      assert Process.alive?(view.pid)
      assert html =~ ~r/refused/i
      assert has_element?(view, "#last-status-toast")
      assert assigns(view).last_status_msg =~ ~r/refused/i
      refute html =~ "NTE BUMP COMMITTED"
    end

    html = render_hook(view, "adjust_nte", %{"nte" => "1500"})
    assert Process.alive?(view.pid)
    assert html =~ "NTE BUMP COMMITTED: $1500"
  end
end
