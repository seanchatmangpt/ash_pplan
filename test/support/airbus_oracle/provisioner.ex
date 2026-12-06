defmodule AshPPlan.Test.AirbusOracle.Provisioner do
  @moduledoc """
  Manages the lifecycle and health verification of the Airbus Oracle Daemon.

  Fail-closed: the oracle is a mandatory collaborator of the parity courts.
  - When available (or bootable locally): `availability/0` returns `:ok`
  - When absent: `availability/0` raises `HARD_STOP`; there is no env-driven
    soft path and no skip tagging.
  """

  alias AshPPlan.Test.AirbusOracle.Client

  @doc """
  Returns `:ok` when the Airbus Oracle is reachable (starting it locally if
  possible); raises `HARD_STOP` otherwise.
  """
  @spec availability() :: :ok
  def availability do
    case observe_availability() do
      :ok ->
        :ok

      {:unavailable, reason} ->
        raise """
        HARD_STOP: AIRBUS PARITY ORACLE UNAVAILABLE

        The oracle daemon is unreachable:
          #{inspect(reason)}

        To boot the oracle daemon locally:
          ./bin/airbus-oracle-boot
        Or set ORACLE_SOCKET_PATH to an active daemon socket.
        """
    end
  end

  @doc """
  Probes socket or attempts in-process/background daemon boot.
  """
  @spec observe_availability() :: :ok | {:unavailable, term()}
  def observe_availability do
    case Client.ping(timeout: 1000) do
      :ok ->
        :ok

      {:error, _} ->
        # Try booting local python daemon if server.py exists and python3 is installed
        case try_boot_local_daemon() do
          :ok -> :ok
          {:error, boot_err} -> {:unavailable, boot_err}
        end
    end
  end

  defp try_boot_local_daemon do
    root = Path.expand("../../..", __DIR__)
    server_path = Path.join([root, "docker", "airbus_oracle", "server.py"])

    if File.exists?(server_path) and System.find_executable("python3") do
      socket_path = Client.socket_path()

      # Remove stale socket file if not accepting connections
      if File.exists?(socket_path) do
        File.rm(socket_path)
      end

      # Launch server.py in background
      port =
        Port.open(
          {:spawn_executable, System.find_executable("python3")},
          [
            :binary,
            args: [server_path],
            env: [{~c"ORACLE_SOCKET_PATH", to_charlist(socket_path)}]
          ]
        )

      # Register cleanup on VM exit
      Process.unlink(port)

      # Poll for readiness up to 5 seconds
      poll_until_ready(socket_path, 50, 100)
    else
      {:error, :python3_or_server_script_not_found}
    end
  end

  defp poll_until_ready(_socket_path, 0, _interval) do
    {:error, :oracle_boot_timeout}
  end

  defp poll_until_ready(socket_path, attempts_left, interval) do
    case Client.ping(timeout: interval) do
      :ok ->
        :ok

      {:error, _} ->
        # SLEEP-CLASS: POLL-STEP
        :timer.sleep(interval)
        poll_until_ready(socket_path, attempts_left - 1, interval)
    end
  end
end
