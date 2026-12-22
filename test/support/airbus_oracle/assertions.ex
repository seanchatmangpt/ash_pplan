defmodule AshPPlan.Test.AirbusOracle.Assertions do
  @moduledoc """
  ExUnit assertions for cross-engine mathematical and behavioral parity checking
  between Airbus deliberation outputs and native `ash_pplan` policies.
  """

  import ExUnit.Assertions

  @doc """
  Asserts that an Airbus policy map and an `AshPPlan.FOND` policy map select
  semantically equivalent actions for every reachable state.
  """
  def assert_policy_parity(airbus_policy, ash_policy, domain) do
    # Normalize keys to strings or atoms
    airbus_norm =
      Map.new(airbus_policy, fn {k, v} -> {to_string(k), to_string(v)} end)

    ash_norm =
      Map.new(ash_policy, fn {k, v} -> {to_string(k), to_string(v)} end)

    assert Map.keys(airbus_norm) == Map.keys(ash_norm),
           """
           POLICY DOMAIN REACHABILITY MISMATCH:
             Airbus states: #{inspect(Map.keys(airbus_norm))}
             Ash states:    #{inspect(Map.keys(ash_norm))}
             Domain:        #{inspect(domain)}
           """

    for {state, airbus_action} <- airbus_norm do
      ash_action = Map.get(ash_norm, state)

      assert airbus_action == ash_action,
             """
             POLICY ACTION SELECTION DIVERGENCE at state '#{state}':
               Airbus selected: #{airbus_action}
               Ash selected:    #{ash_action}
             """
    end

    :ok
  end

  @doc """
  Asserts bit-for-bit winning region equivalence (Solvable_A == Solvable_E).
  """
  def assert_winning_region_parity(airbus_winning_region, ash_winning_region) do
    airbus_set = airbus_winning_region |> Enum.map(&to_string/1) |> MapSet.new()
    ash_set = ash_winning_region |> Enum.map(&to_string/1) |> MapSet.new()

    assert MapSet.equal?(airbus_set, ash_set),
           """
           WINNING REGION PARITY VIOLATION:
             Airbus solvable: #{inspect(MapSet.to_list(airbus_set))}
             Ash solvable:    #{inspect(MapSet.to_list(ash_set))}
             Difference A\\E:  #{inspect(MapSet.difference(airbus_set, ash_set) |> MapSet.to_list())}
             Difference E\\A:  #{inspect(MapSet.difference(ash_set, airbus_set) |> MapSet.to_list())}
           """

    :ok
  end

  @doc """
  Asserts that deadlock witnesses match when a domain is deemed unsolvable.
  """
  def assert_witness_parity(airbus_witness, ash_witness) do
    airbus_sorted = airbus_witness |> Enum.map(&to_string/1) |> Enum.sort()
    ash_sorted = ash_witness |> Enum.map(&to_string/1) |> Enum.sort()

    assert airbus_sorted == ash_sorted,
           """
           DEADLOCK WITNESS MISMATCH:
             Airbus witness: #{inspect(airbus_sorted)}
             Ash witness:    #{inspect(ash_sorted)}
           """

    :ok
  end

  @doc """
  Asserts that STNU Dynamic Controllability verdicts match between engines.
  """
  def assert_stnu_dc_parity(airbus_dc_result, ash_dc_result) do
    a_dc = Map.get(airbus_dc_result, "dynamically_controllable", false)
    e_dc = Map.get(ash_dc_result, :dynamically_controllable, false)

    assert a_dc == e_dc,
           """
           STNU DYNAMIC CONTROLLABILITY DIVERGENCE:
             Airbus verdict: #{inspect(a_dc)}
             Ash verdict:    #{inspect(e_dc)}
             Conflicts:      #{inspect(Map.get(airbus_dc_result, "conflicts"))}
           """

    :ok
  end
end

defmodule AshPPlan.Test.AirbusOracle.Client do
  @moduledoc """
  UNIX domain socket client for communicating with the Airbus Deliberation Oracle daemon.
  Uses `:gen_tcp` in `{:local, path}` mode with line-delimited JSON-RPC 2.0 payloads.
  """

  @default_socket_path "/tmp/airbus_oracle.sock"
  @default_timeout 5000

  @doc """
  Sends a JSON-RPC 2.0 call to the oracle daemon.
  """
  @spec call(String.t(), map(), keyword()) :: {:ok, term()} | {:error, term()}
  def call(method, params \\ %{}, opts \\ []) do
    socket_path = Keyword.get(opts, :socket_path, socket_path())
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    request_id = :erlang.unique_integer([:positive])

    payload = %{
      "jsonrpc" => "2.0",
      "id" => request_id,
      "method" => method,
      "params" => params
    }

    with {:ok, json} <- Jason.encode(payload),
         {:ok, socket} <- connect(socket_path, timeout),
         :ok <- :gen_tcp.send(socket, json <> "\n"),
         {:ok, response_line} <- :gen_tcp.recv(socket, 0, timeout) do
      :gen_tcp.close(socket)

      case Jason.decode(response_line) do
        {:ok, %{"result" => result}} ->
          {:ok, result}

        {:ok, %{"error" => %{"message" => message} = error}} ->
          {:error, {:oracle_error, message, error}}

        {:error, decode_err} ->
          {:error, {:json_decode_error, decode_err, response_line}}
      end
    else
      {:error, reason} ->
        {:error, {:connection_failure, reason}}
    end
  end

  @doc "Pings the oracle daemon to verify liveness."
  @spec ping(keyword()) :: :ok | {:error, term()}
  def ping(opts \\ []) do
    case call("health_check", %{}, opts) do
      {:ok, %{"status" => "ok"}} -> :ok
      other -> {:error, other}
    end
  end

  def socket_path do
    System.get_env("ORACLE_SOCKET_PATH") || @default_socket_path
  end

  defp connect(socket_path, timeout) do
    path_charlist = to_charlist(socket_path)
    :gen_tcp.connect({:local, path_charlist}, 0, [:binary, packet: :line, active: false], timeout)
  end
end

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
        receive do
        after
          interval -> :ok
        end

        poll_until_ready(socket_path, attempts_left - 1, interval)
    end
  end
end
