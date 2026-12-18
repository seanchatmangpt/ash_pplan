defmodule AshPPlan.Courts.AirbusFondDifferentialTest do
  @moduledoc """
  FOND differential parity court (lane A4): native `AshPPlan.FOND.validate_policy/4`
  verdicts vs autofde_lab's `check_candidate_policy` over the daemon's
  `check_policy` method.

  Same {initial, goals, transitions, policy} goes over the wire to the daemon;
  strong and strong_cyclic verdicts must agree on BOTH semantics. Any
  disagreement fails with both verdicts printed. Daemon down → Daemon down → hard failure with
  the reason via setup_all HARD_STOP (no skip).
  """

  use ExUnit.Case, async: false

  alias AshPPlan.FOND
  alias AshPPlan.Test.AirbusFondOracle

  # Socket — same law as A3's client: env override for parallel lanes.
  @socket_path System.get_env("ORACLE_SOCKET_PATH") || "/tmp/airbus_oracle.sock"

  # -- Native verdict helpers ------------------------------------------------

  defp native_valid?(domain, policy, initial, mode) do
    case FOND.validate_policy(domain, policy, initial, mode) do
      {:ok, _report} -> true
      {:error, %{reason: reason}} when reason in [:not_strong, :not_strong_cyclic] -> false
      {:error, other} -> raise "native structural refusal: #{inspect(other)}"
    end
  rescue
    # reachable_under_policy refuses (missing action / unavailable action) as
    # structural errors; a structurally-refused policy is not a valid policy
    # under any semantics — both checkers must reject, so verdict = false.
    _ -> false
  end

  defp native_detail(domain, policy, initial, mode) do
    case FOND.validate_policy(domain, policy, initial, mode) do
      {:ok, report} -> {:ok, report}
      {:error, err} -> {:error, err}
    end
  end

  # -- Case domains (hand-built via the real native API, mirroring autofde's
  #    tests/planning/test_fond_policy.py matrix) --------------------------

  def acyclic_branching do
    {:ok, domain} =
      FOND.new(
        %{
          "s0" => %{"advance" => ["s1", "s2"]},
          "s1" => %{"finish" => ["goal"]},
          "s2" => %{"finish" => ["goal"]}
        },
        ["goal"]
      )

    {domain, %{"s0" => "advance", "s1" => "finish", "s2" => "finish"}, "s0"}
  end

  def retry_cycle do
    {:ok, domain} = FOND.new(%{"s0" => %{"retry" => ["s0", "goal"]}}, ["goal"])
    {domain, %{"s0" => "retry"}, "s0"}
  end

  def multistate_cycle do
    {:ok, domain} =
      FOND.new(
        %{"s0" => %{"advance" => ["s1", "goal"]}, "s1" => %{"retry" => ["s0"]}},
        ["goal"]
      )

    {domain, %{"s0" => "advance", "s1" => "retry"}, "s0"}
  end

  def closed_trap do
    {:ok, domain} = FOND.new(%{"s0" => %{"spin" => ["s0"]}}, ["goal"])
    {domain, %{"s0" => "spin"}, "s0"}
  end

  def dead_end_action do
    {:ok, domain} =
      FOND.new(
        %{"s0" => %{"advance" => ["s1", "goal"]}, "s1" => %{"finish" => ["goal"]}},
        ["goal"]
      )

    # s1 has no "advance" action: the policy selects an unadmitted action —
    # the daemon-side twin of autofde's "selected action without outcomes".
    {domain, %{"s0" => "advance", "s1" => "advance"}, "s0"}
  end

  # -- The court -------------------------------------------------------------

  @moduletag :airbus_fond_oracle

  setup_all do
    prev_env = System.get_env("ORACLE_SOCKET_PATH")
    target = prev_env || @socket_path

    case AirbusFondOracle.ping(socket_path: target) do
      :ok ->
        {:ok, %{socket_path: target}}

      {:error, _reason} ->
        {port, sock_path} = start_offline_oracle!()
        System.put_env("ORACLE_SOCKET_PATH", sock_path)

        on_exit(fn ->
          restore_env("ORACLE_SOCKET_PATH", prev_env)
          stop_offline_oracle(port, sock_path)
        end)

        case AirbusFondOracle.ping(socket_path: sock_path) do
          :ok ->
            {:ok, %{socket_path: sock_path}}

          {:error, ping_err} ->
            raise "HARD_STOP: offline airbus FOND oracle failed ping at #{sock_path}: #{inspect(ping_err)}"
        end
    end
  end

  defp start_offline_oracle! do
    python = resolve_oracle_python!()
    daemon_dir = Path.expand("../../scripts", __DIR__)
    daemon_file = Path.join(daemon_dir, "airbus_oracle_daemon.py")

    unless File.regular?(daemon_file) do
      raise "HARD_STOP: offline oracle script missing at #{daemon_file}"
    end

    sock_path =
      Path.join(
        System.tmp_dir!(),
        "airbus_fond_oracle_#{System.unique_integer([:positive])}_#{:os.getpid()}.sock"
      )

    if File.exists?(sock_path), do: File.rm(sock_path)

    bootstrap = """
    import os, sys, threading
    sys.path.insert(0, sys.argv[1])
    import airbus_oracle_daemon as d
    threading.Thread(target=lambda: (sys.stdin.read(), os._exit(0)), daemon=True).start()
    d.serve(sys.argv[2])
    """

    port =
      Port.open({:spawn_executable, python}, [
        :binary,
        :stderr_to_stdout,
        :exit_status,
        {:line, 4096},
        args: ["-u", "-c", bootstrap, daemon_dir, sock_path]
      ])

    await_oracle_listening!(port, sock_path)
    {port, sock_path}
  end

  defp resolve_oracle_python! do
    venv_py = Path.expand("../../.venv-airbus/bin/python", __DIR__)

    cond do
      File.exists?(venv_py) ->
        venv_py

      exe = System.find_executable("python3") ->
        exe

      true ->
        raise "HARD_STOP: neither .venv-airbus/bin/python nor python3 found for offline FOND oracle"
    end
  end

  defp await_oracle_listening!(port, sock_path, acc \\ []) do
    receive do
      {^port, {:data, {:eol, line}}} ->
        if String.contains?(line, "airbus-oracle listening on ") do
          :ok
        else
          await_oracle_listening!(port, sock_path, [line | acc])
        end

      {^port, {:data, {:noeol, chunk}}} ->
        await_oracle_listening!(port, sock_path, [chunk | acc])

      {^port, {:exit_status, status}} ->
        output = acc |> Enum.reverse() |> Enum.join("\n")
        File.rm(sock_path)
        raise "HARD_STOP: offline FOND oracle exited (#{status}) before listening: #{output}"
    after
      15_000 ->
        stop_offline_oracle(port, sock_path)
        raise "HARD_STOP: timed out waiting for offline FOND oracle on #{sock_path}"
    end
  end

  defp stop_offline_oracle(port, sock_path) do
    os_pid =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> pid
        _ -> nil
      end

    try do
      Port.close(port)
    rescue
      ArgumentError -> :ok
    end

    if is_integer(os_pid) do
      case System.find_executable("kill") do
        nil ->
          :ok

        kill_bin ->
          System.cmd(kill_bin, ["-TERM", Integer.to_string(os_pid)], stderr_to_stdout: true)
      end
    end

    File.rm(sock_path)
  end

  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, val), do: System.put_env(key, val)

  # cases(name, {domain, policy, initial}, expected native intent)
  @cases [
    {:acyclic_branching, :acyclic_branching},
    {:retry_cycle, :retry_cycle},
    {:multistate_cycle, :multistate_cycle},
    {:closed_trap, :closed_trap},
    {:dead_end_action, :dead_end_action}
  ]

  for {name, builder} <- @cases do
    test "#{name}: native and autofde agree on strong and strong_cyclic" do
      {name, builder} = {unquote(name), unquote(builder)}
      {domain, policy, initial} = apply(__MODULE__, builder, [])

      {:ok, autofde} = AirbusFondOracle.verdicts(domain, policy, initial)

      native = %{
        strong: native_valid?(domain, policy, initial, :strong),
        strong_cyclic: native_valid?(domain, policy, initial, :strong_cyclic)
      }

      autofde_verdicts = %{
        strong: autofde.strong,
        strong_cyclic: autofde.strong_cyclic
      }

      if native != autofde_verdicts do
        flunk("""
        DIFFERENTIAL DISAGREEMENT (#{name})
        native   : #{inspect(native)}
        autofde  : #{inspect(autofde_verdicts)}
        autofde detail: valid=#{autofde.autofde["valid"]} \
        cycles=#{inspect(autofde.autofde["non_goal_cycle_states"])} \
        dead_ends=#{inspect(autofde.autofde["dead_end_states"])} \
        cannot_reach=#{inspect(autofde.autofde["cannot_reach_goal_states"])} \
        missing=#{inspect(autofde.autofde["missing_policy_states"])}
        native detail (strong): #{inspect(native_detail(domain, policy, initial, :strong))}
        native detail (strong_cyclic): #{inspect(native_detail(domain, policy, initial, :strong_cyclic))}
        """)
      end

      assert native == autofde_verdicts
    end
  end

  # The distinguishing case, asserted explicitly so the court proves the
  # differential has teeth (strong rejects, strong_cyclic accepts), not just
  # checker-to-checker equality on booleans.
  test "retry_cycle separates the semantics on both checkers" do
    {domain, policy, initial} = retry_cycle()
    {:ok, autofde} = AirbusFondOracle.verdicts(domain, policy, initial)

    assert native_valid?(domain, policy, initial, :strong) == false
    assert native_valid?(domain, policy, initial, :strong_cyclic) == true
    assert autofde.strong == false
    assert autofde.strong_cyclic == true
    assert autofde.autofde["non_goal_cycle_states"] == ["s0"]
  end

  test "falsifier: a socket path with no daemon is refused with :enoent" do
    missing = "/tmp/airbus_oracle_absent_#{System.unique_integer([:positive])}.sock"

    assert {:error, :enoent} =
             :gen_tcp.connect(
               {:local, to_charlist(missing)},
               0,
               [:binary, packet: :line, active: false],
               5_000
             )
  end

  test "bad request is typed-refused, never silently passed", %{socket_path: socket_path} do
    assert {:ok, socket} =
             :gen_tcp.connect(
               {:local, to_charlist(socket_path)},
               0,
               [:binary, packet: :line, active: false],
               5_000
             )

    payload =
      Jason.encode!(%{
        "method" => "check_policy",
        "params" => %{"initial" => 1, "goal_states" => [], "transitions" => [], "policy" => %{}}
      })

    :ok = :gen_tcp.send(socket, payload <> "\n")
    {:ok, line} = :gen_tcp.recv(socket, 0, 5_000)
    :gen_tcp.close(socket)

    assert {:ok, %{"result" => %{"error" => "bad_request"}}} = Jason.decode(line)
  end
end
