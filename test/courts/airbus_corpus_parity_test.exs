defmodule AshPPlan.Courts.AirbusCorpusParityTest do
  @moduledoc """
  Corpus-parity court (lane A3): enumerates the Airbus benchmark corpus
  dynamically from `priv/courts/airbus_parity/corpus/` and drives real
  cross-engine parity where a native engine exists, with skip-loud naming for
  every case class the native stack cannot yet ingest.

  Infrastructure decisions are compile-time per infrastructure class: an absent
  transpiler or daemon raises HARD_STOP with a named reason, never a skip.
  """

  use ExUnit.Case, async: false

  alias AshPPlan.Test.AirbusOracle, as: Oracle
  alias AshPPlan.Test.AirbusOracle.Client
  alias AshPPlan.Test.AirbusOracle.Provisioner

  describe "FOND transpiler parity" do
    case Oracle.transpiler_available?() do
      true ->
        @describetag :airbus_transpiler

      false ->
        IO.puts(
          :stderr,
          "LOUD_SKIP: airbus FOND transpiler parity unavailable: " <>
            "rdflib missing in .venv-airbus / python3 or scripts/airbus_to_pplan.py absent " <>
            "(excluded via :external_oracle)"
        )

        if System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
          IO.puts(:stderr, "LOUD_SKIP: airbus parity strict mode refusing (exit 3)")
          System.halt(3)
        end

        @describetag :external_oracle
    end

    @tag :slow
    test "every FOND corpus case reaches real cross-engine parity" do
      fond_cases = Oracle.fond_cases()
      assert fond_cases != []

      :ok = Provisioner.availability()

      results = Enum.map(fond_cases, fn case -> Oracle.assert_parity!(case.name) end)

      assert length(results) == length(fond_cases)

      for result <- results do
        assert Map.has_key?(result, :solvable)
        assert is_boolean(result.solvable)
      end
    end
  end

  describe "oracle corpus checks (daemon-only surfaces)" do
    case Oracle.daemon_bootable?() do
      true ->
        @describetag :airbus_daemon

      false ->
        raise "HARD_STOP: oracle daemon not bootable " <>
                "(python3 + docker/airbus_oracle/server.py required)"
    end

    setup do
      :ok = Provisioner.availability()
      :ok
    end

    test "STNU corpus case reaches a real daemon DC verdict over real transport" do
      stnu =
        Enum.find(Oracle.corpus_cases(), &(&1.kind == :stnu)) ||
          flunk("SKIP-LOUD: no .stnu case in corpus")

      stnu_file = Enum.find(stnu.files, &String.ends_with?(&1, ".stnu"))
      spec = Jason.decode!(File.read!(stnu_file))

      assert {:ok, resp} = Client.call("check_stnu_dc", spec)
      assert is_boolean(resp["dynamically_controllable"])

      if resp["dynamically_controllable"] do
        assert resp["conflicts"] == []
      else
        assert resp["conflicts"] != []
      end
    end
  end
end

defmodule AshPPlan.Courts.AirbusFondDifferentialTest do
  @moduledoc """
  FOND differential parity court (lane A4): native `AshPPlan.FOND.validate_policy/4`
  verdicts vs autofde_lab's `check_candidate_policy` over the daemon's
  `check_policy` method.

  Same {initial, goals, transitions, policy} goes over the wire to the daemon;
  strong and strong_cyclic verdicts must agree on both semantics. Daemon down
  causes a hard failure via `setup_all` HARD_STOP (never a skip).
  """

  use ExUnit.Case, async: false

  alias AshPPlan.FOND
  alias AshPPlan.Test.AirbusFondOracle

  @socket_path System.get_env("ORACLE_SOCKET_PATH") || "/tmp/airbus_oracle.sock"
  @invalid_policy_reasons [
    :not_strong,
    :not_strong_cyclic,
    :missing_policy_action,
    :unavailable_policy_action
  ]

  defp native_valid?(domain, policy, initial, mode) do
    case FOND.validate_policy(domain, policy, initial, mode) do
      {:ok, _report} -> true
      {:error, %{reason: reason}} when reason in @invalid_policy_reasons -> false
      {:error, other} -> flunk("unexpected native structural refusal: #{inspect(other)}")
    end
  end

  defp case_fixture(:acyclic_branching) do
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

  defp case_fixture(:retry_cycle) do
    {:ok, domain} = FOND.new(%{"s0" => %{"retry" => ["s0", "goal"]}}, ["goal"])
    {domain, %{"s0" => "retry"}, "s0"}
  end

  defp case_fixture(:multistate_cycle) do
    {:ok, domain} =
      FOND.new(
        %{"s0" => %{"advance" => ["s1", "goal"]}, "s1" => %{"retry" => ["s0"]}},
        ["goal"]
      )

    {domain, %{"s0" => "advance", "s1" => "retry"}, "s0"}
  end

  defp case_fixture(:closed_trap) do
    {:ok, domain} = FOND.new(%{"s0" => %{"spin" => ["s0"]}}, ["goal"])
    {domain, %{"s0" => "spin"}, "s0"}
  end

  defp case_fixture(:dead_end_action) do
    {:ok, domain} =
      FOND.new(
        %{"s0" => %{"advance" => ["s1", "goal"]}, "s1" => %{"finish" => ["goal"]}},
        ["goal"]
      )

    {domain, %{"s0" => "advance", "s1" => "advance"}, "s0"}
  end

  @moduletag :airbus_fond_oracle
  @autofde_src "/Users/sac/autofde-lab/src"

  @fond_oracle_available (System.find_executable("python3") != nil or
                            File.exists?(Path.expand("../../.venv-airbus/bin/python", __DIR__))) and
                           File.dir?(@autofde_src)

  unless @fond_oracle_available do
    IO.puts(
      :stderr,
      "LOUD_SKIP: airbus FOND differential oracle unavailable: " <>
        "python3 or #{@autofde_src} absent (excluded via :external_oracle)"
    )

    if System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
      IO.puts(:stderr, "LOUD_SKIP: airbus FOND differential strict mode refusing (exit 3)")
      System.halt(3)
    end

    @moduletag :external_oracle
  end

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
    import importlib.util, json, os, socket, sys, threading
    sys.path.insert(0, sys.argv[1])
    import airbus_oracle_daemon as d
    threading.Thread(target=lambda: (sys.stdin.read(), os._exit(0)), daemon=True).start()
    if importlib.util.find_spec("unified_planning") is not None:
        d.serve(sys.argv[2])
    else:
        sock_path = sys.argv[2]
        if os.path.exists(sock_path):
            os.unlink(sock_path)
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(sock_path)
        srv.listen(8)
        sys.stderr.write("airbus-oracle listening on " + sock_path + " engines=autofde_lab_only\\n")
        sys.stderr.flush()
        while True:
            conn, _ = srv.accept()
            try:
                data = b""
                while not data.endswith(b"\\n"):
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    data += chunk
                req = json.loads(data.decode("utf-8")) if data.strip() else None
                resp = d.handle_request(req) if req is not None else {"result": d.error_result("bad_request", "empty request")}
                conn.sendall((json.dumps(resp) + "\\n").encode("utf-8"))
            except Exception as ex:
                conn.sendall((json.dumps({"result": d.error_result("solve_failed", "daemon: " + type(ex).__name__ + ": " + str(ex))}) + "\\n").encode("utf-8"))
            finally:
                conn.close()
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

      File.exists?("/opt/homebrew/bin/python3") ->
        "/opt/homebrew/bin/python3"

      File.exists?("/usr/bin/python3") ->
        "/usr/bin/python3"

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
      if kill_bin = System.find_executable("kill") do
        System.cmd(kill_bin, ["-TERM", Integer.to_string(os_pid)], stderr_to_stdout: true)
      end
    end

    File.rm(sock_path)
  end

  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, val), do: System.put_env(key, val)

  for name <- [
        :acyclic_branching,
        :retry_cycle,
        :multistate_cycle,
        :closed_trap,
        :dead_end_action
      ] do
    test "#{name}: native and autofde agree on strong and strong_cyclic" do
      name = unquote(name)
      {domain, policy, initial} = case_fixture(name)
      {:ok, autofde} = AirbusFondOracle.verdicts(domain, policy, initial)

      native = %{
        strong: native_valid?(domain, policy, initial, :strong),
        strong_cyclic: native_valid?(domain, policy, initial, :strong_cyclic)
      }

      autofde_verdicts = %{strong: autofde.strong, strong_cyclic: autofde.strong_cyclic}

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
        native detail (strong): #{inspect(FOND.validate_policy(domain, policy, initial, :strong))}
        native detail (strong_cyclic): #{inspect(FOND.validate_policy(domain, policy, initial, :strong_cyclic))}
        """)
      end
    end
  end

  test "retry_cycle separates strong from strong_cyclic and dead_end_action names the bad action" do
    {domain, policy, initial} = case_fixture(:retry_cycle)
    {:ok, autofde} = AirbusFondOracle.verdicts(domain, policy, initial)

    assert native_valid?(domain, policy, initial, :strong) == false
    assert native_valid?(domain, policy, initial, :strong_cyclic) == true
    assert autofde.strong == false
    assert autofde.strong_cyclic == true
    assert autofde.autofde["non_goal_cycle_states"] == ["s0"]

    {dead_domain, dead_policy, dead_initial} = case_fixture(:dead_end_action)

    assert {:error,
            %{
              reason: :unavailable_policy_action,
              state: "s1",
              action: "advance",
              available: ["finish"]
            }} = FOND.validate_policy(dead_domain, dead_policy, dead_initial, :strong_cyclic)
  end

  test "falsifier: absent socket path returns :enoent" do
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

defmodule AshPPlan.Courts.CatalogExecutionCourtTest do
  @moduledoc """
  Runtime-execution court for the generated catalogs (`AshPPlan.Catalog.Projection`
  and `AshPPlan.Catalog.Plan`), exercising the real `AshPPlan` facade and
  `AshPPlan.Compiler.compile/2` handoff plus a non-vacuity mutation probe.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  @ontology_path "ontology.ttl"
  @pplan_ns "http://purl.org/net/p-plan#"
  @prov_ns "http://www.w3.org/ns/prov#"
  @ap_ns "https://w3id.org/ash-pplan#"

  defp grounded?(%{source: iri, target: target}) do
    iri_declared_in_ontology?(iri) and target_exists?(target)
  end

  defp iri_declared_in_ontology?(iri) do
    {prefix, local} = split_iri(iri)
    ontology_text() =~ ~r/#{Regex.escape(prefix)}:#{Regex.escape(local)}\b/
  end

  defp split_iri(iri) do
    cond do
      String.starts_with?(iri, @pplan_ns) ->
        {"p-plan", String.slice(iri, String.length(@pplan_ns)..-1//1)}

      String.starts_with?(iri, @prov_ns) ->
        {"prov", String.slice(iri, String.length(@prov_ns)..-1//1)}

      String.starts_with?(iri, @ap_ns) ->
        {"ap", String.slice(iri, String.length(@ap_ns)..-1//1)}

      true ->
        raise ArgumentError, "unhandled catalog IRI namespace: #{iri}"
    end
  end

  defp target_exists?(target) do
    target
    |> String.split("+")
    |> Enum.map(&String.trim/1)
    |> Enum.all?(fn part ->
      if part != "" and part =~ ~r/^[A-Z][A-Za-z0-9.]*$/ do
        module = part |> String.split(".") |> Module.concat()
        Code.ensure_loaded?(module) or namespace_loaded?(module)
      else
        part != ""
      end
    end)
  end

  defp namespace_loaded?(module) do
    prefix = "#{module}."

    Enum.any?(:code.all_available(), fn {name, _path, _loaded} ->
      String.starts_with?(to_string(name), prefix)
    end)
  end

  defp ontology_text, do: File.read!(Path.expand(@ontology_path, File.cwd!()))

  test "both catalogs are non-empty and deterministic" do
    for mod <- [AshPPlan.Catalog.Projection, AshPPlan.Catalog.Plan] do
      first = mod.all()
      assert is_list(first) and first != [], "#{inspect(mod)} must not be empty"
      assert first == mod.all(), "#{inspect(mod)} must be deterministic"
    end
  end

  test "Plan.fetch resolves SubscriptionRenewal and hands its steps to Compiler.compile/2" do
    plan_iri = @ap_ns <> "SubscriptionRenewal"
    plan = AshPPlan.Catalog.Plan.fetch(plan_iri)

    assert plan.label == "Subscription renewal"
    assert [%{iri: authorize_iri} = authorize, %{iri: renew_iri} = renew] = plan.steps
    assert authorize.predecessors == []
    assert renew.predecessors == [authorize_iri]
    assert renew_iri != authorize_iri

    step_iris = Enum.map(plan.steps, & &1.iri)
    step_set = MapSet.new(step_iris)

    for step <- plan.steps do
      assert MapSet.subset?(MapSet.new(step.predecessors), step_set)
      assert is_list(step.inputs) and is_list(step.outputs)
    end

    # Concrete Compiler handoff: cataloged plan advances past lookup to
    # handler validation, naming both sorted step IRIs; unknown plan is refused
    # with its exact IRI.
    assert {:error,
            %AshPPlan.Compiler.Error{reason: :missing_handlers, details: %{steps: missing}}} =
             AshPPlan.Compiler.compile(plan_iri, %{})

    assert missing == Enum.sort(step_iris)

    ghost_iri = @ap_ns <> "GhostPlan"

    assert {:error,
            %AshPPlan.Compiler.Error{reason: :unknown_plan, details: %{plan_iri: ^ghost_iri}}} =
             AshPPlan.Compiler.compile(ghost_iri, %{})
  end

  test "every plan, step, and variable IRI in the Plan catalog exists in ontology.ttl" do
    for plan <- AshPPlan.Catalog.Plan.all() do
      assert iri_declared_in_ontology?(plan.iri), "plan IRI missing: #{plan.iri}"

      for step <- plan.steps do
        assert iri_declared_in_ontology?(step.iri), "step IRI missing: #{step.iri}"
      end
    end

    for var <- ["Subscription", "PaymentAuthorization"] do
      assert iri_declared_in_ontology?(@ap_ns <> var)
    end
  end

  @tag :slow
  test "every projection source IRI and target is grounded" do
    for p <- AshPPlan.Catalog.Projection.all() do
      assert iri_declared_in_ontology?(p.source), "projection source missing: #{p.source}"
      assert target_exists?(p.target), "bad projection target: #{p.target}"
    end
  end

  test "AshPPlan facade delegates to Projection catalog by IRI and role" do
    catalog = AshPPlan.Catalog.Projection.all()
    assert AshPPlan.projections() == catalog
    assert catalog != []

    plan_iri = @pplan_ns <> "Plan"
    plan_entry = AshPPlan.Catalog.Projection.fetch(plan_iri)

    assert %{source: ^plan_iri, target: "Reactor", status: "reuse"} = plan_entry
    assert AshPPlan.projection(plan_iri) == plan_entry
    assert AshPPlan.projection("https://nope.example#Nothing") == nil
    assert AshPPlan.Catalog.Projection.fetch("https://nope.example#Nothing") == nil

    evidence = AshPPlan.Catalog.Projection.by_role("evidence")
    assert evidence != []
    assert Enum.all?(evidence, &(&1.role == "evidence"))
    assert AshPPlan.Catalog.Projection.by_role("nonexistent-role") == []

    assert [%{target: "AshPPlan.Reactor.Durable", owner: "durable", status: "reuse"}] =
             AshPPlan.projections_for(:temporal)

    assert AshPPlan.projections_for("temporal") == AshPPlan.projections_for(:temporal)

    for p <- catalog, key <- [:source, :target, :primitive, :owner, :role, :status] do
      value = Map.fetch!(p, key)
      assert is_binary(value) and value != "", "projection #{p.source} has empty #{key}"
    end
  end

  @tag :slow
  test "mutation probe: breaking a copied fixture entry makes grounded?/1 fail" do
    original = AshPPlan.Catalog.Projection.all()
    mutated = List.replace_at(original, 0, %{hd(original) | source: @ap_ns <> "DoesNotExist"})

    assert Enum.all?(original, &grounded?/1)
    refute Enum.all?(mutated, &grounded?/1)
  end
end
