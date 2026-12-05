defmodule AshPPlan.Telemetry.Emit.Broadcaster do
  @moduledoc """
  `AshPPlan.Telemetry.Emit` implementation backed by `AshPPlan.Telemetry.Broadcaster`.

  OTP-pure: relies only on `AshPPlan.Telemetry.Broadcaster` and Erlang/Elixir stdlib.
  Advisory: when the broadcaster server is not running, `emit/2` returns `:ok`
  silently without raising.

  When `topic != "wal:telemetry"` (and `:mirror` is not `false`), the event is
  also mirrored to `"wal:telemetry"` so fleet/COP observers receive live telemetry
  across all runs without duplicating when `topic == "wal:telemetry"`.
  """

  @behaviour AshPPlan.Telemetry.Emit

  alias AshPPlan.Telemetry.Broadcaster

  @global_topic "wal:telemetry"

  @impl AshPPlan.Telemetry.Emit
  @spec emit(AshPPlan.Telemetry.Emit.Event.t(), keyword()) :: :ok
  def emit(event, opts) do
    server = Keyword.get(opts, :server, Broadcaster)
    topic = Keyword.get(opts, :topic, @global_topic)
    mirror? = Keyword.get(opts, :mirror, true)

    if server_alive?(server) do
      Broadcaster.broadcast(server, topic, event)

      if mirror? and topic != @global_topic do
        Broadcaster.broadcast(server, @global_topic, event)
      end
    end

    :ok
  catch
    :exit, _ -> :ok
  end

  defp server_alive?(server) when is_atom(server), do: not is_nil(Process.whereis(server))
  defp server_alive?(server) when is_pid(server), do: Process.alive?(server)
  defp server_alive?(_), do: false
end
