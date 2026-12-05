defmodule AshPPlan.MarketplaceSim.Web.LifecycleSelectStepCourtTest do
  @moduledoc """
  Court for forged LiveView events against the real mounted LifecycleLive:
  an unknown step id must not change the active step, an oversized search
  query must not crash the view and must render bounded output.
  """

  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint AshPPlan.MarketplaceSim.Endpoint

  @first "Step1_EnrollAndVerifySupplier"
  @other "Step5_ProvisionEntitlementAndLinkAccount"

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

  defp card_ids(view) do
    ~r/data-step-card="([^"]+)"/
    |> Regex.scan(render(view), capture: :all_but_first)
    |> List.flatten()
  end

  test "forged select_step with an unknown id leaves the active step unchanged", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    assert card_ids(view) == [@first]

    for forged <- ["Step99_DoesNotExist", "", String.duplicate("x", 5_000), "../../etc/passwd"] do
      render_click(view, "select_step", %{"id" => forged})
      assert card_ids(view) == [@first]
    end

    # View process is still alive and interactive after the forgeries.
    assert Process.alive?(view.pid)
    assert render(view) =~ "GCP Marketplace Lifecycle Explorer"
  end

  test "control: a real step id selects it", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    assert card_ids(view) == [@first]

    render_click(view, "select_step", %{"id" => @other})
    assert card_ids(view) == [@other]
  end

  test "search_ontology with a 5000-char q survives and renders bounded output", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    full = element(view, "#turtle-viewer") |> render()
    q = String.duplicate("a", 5_000)

    render_change(view, "search_ontology", %{"q" => q})

    assert Process.alive?(view.pid)
    viewer = element(view, "#turtle-viewer") |> render()

    assert viewer =~ "@prefix p-plan:"
    assert byte_size(viewer) <= byte_size(full)
    # The oversized query is never echoed back into the rendering.
    refute viewer =~ String.duplicate("a", 1_000)
  end
end
