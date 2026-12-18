defmodule AshPPlan.VSM.ResourceBargainTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.VSM.ResourceBargain

  defp s3, do: %{role: :s3}

  defp params(overrides \\ %{}) do
    Map.merge(
      %{
        viable_system_id: Ash.UUID.generate(),
        odrl_policy_uri: "urn:test:policy",
        compute_ceiling: 10,
        token_budget: 100,
        expires_at_monotonic: System.monotonic_time(:millisecond) + 60_000
      },
      overrides
    )
  end

  test "create yields :open and refuses a caller-supplied status" do
    b = Ash.create!(ResourceBargain, params(), actor: s3())
    assert b.status == :open
    assert {:error, _} = Ash.create(ResourceBargain, params(%{status: :granted}), actor: s3())
  end

  test "create refuses a missing or non-integer expires_at_monotonic" do
    for bad <- [nil, "soon", 1.5] do
      assert {:error, _} =
               Ash.create(ResourceBargain, params(%{expires_at_monotonic: bad}), actor: s3())
    end
  end

  test ":grant moves :open to :granted for s3" do
    b = Ash.create!(ResourceBargain, params(), actor: s3())
    g = b |> Ash.Changeset.for_update(:grant, %{}, actor: s3()) |> Ash.update!()
    assert g.status == :granted
  end

  test ":grant refuses a non-s3 actor and actorless calls" do
    b = Ash.create!(ResourceBargain, params(), actor: s3())

    for actor <- [nil, %{role: :s5}, %{role: :s3_star}] do
      assert {:error, _} =
               b |> Ash.Changeset.for_update(:grant, %{}, actor: actor) |> Ash.update()
    end
  end

  test ":grant refuses an already granted bargain" do
    b = Ash.create!(ResourceBargain, params(), actor: s3())
    g = b |> Ash.Changeset.for_update(:grant, %{}, actor: s3()) |> Ash.update!()
    assert {:error, _} = g |> Ash.Changeset.for_update(:grant, %{}, actor: s3()) |> Ash.update()
  end
end
