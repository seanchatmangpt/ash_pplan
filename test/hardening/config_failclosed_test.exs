defmodule AshPPlan.Hardening.ConfigFailClosedTest do
  @moduledoc """
  Fail-closed config seams. `async: false` because these mutate application env.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  describe "config fail-closed seams" do
    test "invalid scalar config values raise ArgumentError at the seam" do
      cases = [
        {:digest_module, nil, ~r/misconfiguration/, &AshPPlan.Config.digest_module/0},
        {:durable_halt_timeout, 0, ~r/durable_halt_timeout/,
         &AshPPlan.Config.durable_halt_timeout/0},
        {:durable_halt_timeout, "five", ~r/durable_halt_timeout/,
         &AshPPlan.Config.durable_halt_timeout/0},
        {:standing_flight_timeout_ms, -1, ~r/standing_flight_timeout_ms/,
         &AshPPlan.Config.standing_flight_timeout_ms/0}
      ]

      for {key, bad, pattern, reader} <- cases do
        previous = Application.get_env(:ash_pplan, key)

        try do
          Application.put_env(:ash_pplan, key, bad)
          assert_raise ArgumentError, pattern, reader
        after
          restore(key, previous)
        end
      end
    end

    test "explicit nil or unset durable_store_module refuses fail-closed" do
      previous = Application.get_env(:ash_pplan, :durable_store_module)
      on_exit(fn -> restore(:durable_store_module, previous) end)

      Application.put_env(:ash_pplan, :durable_store_module, nil)

      assert {:error, %{reason: :durable_store_unconfigured}} =
               AshPPlan.Config.durable_store_module()

      assert_raise ArgumentError, ~r/durable store unconfigured/, fn ->
        AshPPlan.Reactor.Durable.Run.store_module([])
      end

      Application.delete_env(:ash_pplan, :durable_store_module)

      assert {:error, %{reason: :durable_store_unconfigured}} =
               AshPPlan.Config.durable_store_module()

      assert_raise ArgumentError, ~r/durable store unconfigured/, fn ->
        AshPPlan.Reactor.Durable.Run.store_module([])
      end
    end
  end

  defp restore(key, nil), do: Application.delete_env(:ash_pplan, key)
  defp restore(key, value), do: Application.put_env(:ash_pplan, key, value)
end
