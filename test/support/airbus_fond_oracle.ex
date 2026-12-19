defmodule AshPPlan.Test.AirbusFondOracle do
  @moduledoc """
  `check_policy` client for the airbus-oracle daemon's FOND differential
  surface (lane A4).

  Lives beside — does not touch — `AshPPlan.Test.AirbusOracle.Client`
  (lane A3's JSON-RPC wrapper for the `solve` method). One JSON line per
  connection against `/tmp/airbus_oracle.sock`, same wire law:

      {"method": "check_policy", "params": {...}} ->
      {"id": ..., "result": {valid, strong_valid, strong_cyclic_valid, ...}}

  `transitions` is a list of `[state, action, [outcomes]]` triples because
  JSON object keys cannot be `(state, action)` tuples. The daemon rebuilds
  the tuple keys before handing the relation to autofde_lab's checker.
  """

  @socket_path "/tmp/airbus_oracle.sock"
  @timeout 5_000

  @doc """
  Sends one `check_policy` request. Returns the daemon's `result` object
  (a map with `valid`, `strong_valid`, `strong_cyclic_valid`,
  `reachable_states`, `non_goal_cycle_states`, ...) or `{:error, reason}`.

  `domain`/`policy`/`initial` are the native `AshPPlan.FOND` shapes with
  string states and actions; `semantics` is `"strong"` or
  `"strong_cyclic"` (the daemon returns BOTH semantics' verdicts regardless).
  """
  @spec check_policy(AshPPlan.FOND.t(), AshPPlan.FOND.policy(), AshPPlan.FOND.state(), String.t()) ::
          {:ok, map()} | {:error, term()}
  def check_policy(%AshPPlan.FOND{} = domain, policy, initial, semantics)
      when semantics in ["strong", "strong_cyclic"] do
    case request(%{
           "method" => "check_policy",
           "params" => %{
             "initial" => initial,
             "goal_states" => Enum.sort(MapSet.to_list(domain.goals)),
             "transitions" => transitions_triples(domain),
             "policy" => stringify_policy(policy),
             "semantics" => semantics
           }
         }) do
      {:ok, %{"error" => nil} = result} -> {:ok, result}
      {:ok, %{"error" => error} = result} -> {:error, {:oracle_error, error, result}}
      other -> other
    end
  end

  @doc """
  Verdict-only convenience: `{:ok, %{strong: bool, strong_cyclic: bool}}`.
  """
  @spec verdicts(AshPPlan.FOND.t(), AshPPlan.FOND.policy(), AshPPlan.FOND.state()) ::
          {:ok, map()} | {:error, term()}
  def verdicts(domain, policy, initial) do
    with {:ok, result} <- check_policy(domain, policy, initial, "strong_cyclic") do
      {:ok,
       %{
         strong: result["strong_valid"],
         strong_cyclic: result["strong_cyclic_valid"],
         autofde: result
       }}
    end
  end

  @doc "Loud skip probe: `:ok` when the daemon is up, `{:error, reason}` otherwise."
  @spec ping(keyword()) :: :ok | {:error, term()}
  def ping(opts \\ []) do
    path = Keyword.get(opts, :socket_path, System.get_env("ORACLE_SOCKET_PATH") || @socket_path)
    timeout = Keyword.get(opts, :timeout, @timeout)

    payload =
      Jason.encode!(%{
        "method" => "check_policy",
        "params" => %{
          "initial" => "s0",
          "goal_states" => ["goal"],
          "transitions" => [["s0", "go", ["goal"]]],
          "policy" => %{"s0" => "go"},
          "semantics" => "strong"
        }
      })

    with {:ok, socket} <- connect(path, timeout),
         :ok <- :gen_tcp.send(socket, payload <> "\n"),
         {:ok, line} <- :gen_tcp.recv(socket, 0, timeout) do
      :gen_tcp.close(socket)

      case Jason.decode(line) do
        {:ok, %{"result" => %{"error" => nil, "valid" => true}}} -> :ok
        {:ok, %{"result" => %{"error" => err}}} -> {:error, {:oracle_error, err}}
        {:ok, %{"error" => err}} -> {:error, {:oracle_error, err}}
        {:ok, other} -> {:error, {:unexpected_reply, other}}
        {:error, reason} -> {:error, {:json_decode_error, reason, line}}
      end
    else
      {:error, reason} -> {:error, {:connection_failure, reason}}
    end
  end

  defp transitions_triples(%AshPPlan.FOND{transitions: transitions}) do
    transitions
    |> Enum.flat_map(fn {state, actions} ->
      Enum.map(actions, fn {action, outcomes} ->
        [to_string(state), to_string(action), Enum.map(outcomes, &to_string/1)]
      end)
    end)
    |> Enum.sort()
  end

  defp stringify_policy(policy),
    do: Map.new(policy, fn {s, a} -> {to_string(s), to_string(a)} end)

  defp connect(path, timeout) do
    :gen_tcp.connect(
      {:local, to_charlist(path)},
      0,
      [:binary, packet: :line, active: false],
      timeout
    )
  end

  defp request(payload, opts \\ []) do
    path = Keyword.get(opts, :socket_path, System.get_env("ORACLE_SOCKET_PATH") || @socket_path)
    timeout = Keyword.get(opts, :timeout, @timeout)

    with {:ok, socket} <- connect(path, timeout),
         :ok <- :gen_tcp.send(socket, Jason.encode!(payload) <> "\n"),
         {:ok, line} <- :gen_tcp.recv(socket, 0, timeout) do
      :gen_tcp.close(socket)

      case Jason.decode(line) do
        {:ok, %{"result" => result}} -> {:ok, result}
        {:error, reason} -> {:error, {:json_decode_error, reason, line}}
      end
    else
      {:error, reason} -> {:error, {:connection_failure, reason}}
    end
  end
end

defmodule AshPPlan.Test.AirbusOracle do
  @moduledoc """
  Corpus-parity runbook for the Airbus deliberation stack (lane A3).

  `assert_parity!/2` runs one FOND corpus case end to end: the A1 transpiler
  (`scripts/airbus_to_pplan.py <corpus_file>`) emits `ap:`/`p-plan:` Turtle,
  `AshPPlan.Airbus.Turtle` ingests it into a native `AshPPlan.FOND` domain,
  the BEAM synthesizer and the A2 oracle daemon solve it independently, and
  the verdicts are asserted equal (solvable?, winning-region set equality,
  per-state policy map).

  Missing infrastructure raises with a named reason — a skip is decided by the
  court (skip-loud with reason), never by a silent fake pass.
  """

  alias AshPPlan.Airbus.{Turtle, Transpiler}
  alias AshPPlan.FOND.Synthesis
  alias AshPPlan.Test.AirbusOracle.{Assertions, Client}

  import ExUnit.Assertions, only: [assert: 2]

  @doc "Corpus root (env-overridable via AIRBUS_PARITY_CORPUS_ROOT)."
  def corpus_root do
    System.get_env("AIRBUS_PARITY_CORPUS_ROOT") ||
      Path.join(app_root(), "priv/courts/airbus_parity/corpus")
  end

  @doc """
  Enumerates the corpus dynamically (no hardcoded filenames), grouping files
  by basename stem and classifying each case by kind.
  """
  def corpus_cases do
    case File.ls(corpus_root()) do
      {:ok, files} ->
        files
        |> Enum.reject(&(&1 == "MANIFEST.md" or File.dir?(Path.join(corpus_root(), &1))))
        |> group_by_stem()
        |> Enum.map(&new_case/1)

      {:error, _} ->
        []
    end
  end

  defp group_by_stem(files) do
    Enum.group_by(files, fn name ->
      name |> String.split(".") |> List.first()
    end)
  end

  defp new_case({stem, names}) do
    case_files = names |> Enum.sort() |> Enum.map(&Path.join(corpus_root(), &1))

    %{name: stem, kind: classify(case_files), files: case_files}
  end

  defp classify(case_files) do
    if Enum.any?(case_files, &String.contains?(Path.basename(&1), ".fond.")),
      do: :fond,
      else: classify_other(case_files)
  end

  defp classify_other(case_files) do
    basename = case_files |> List.first() |> Path.basename()

    cond do
      String.ends_with?(basename, ".stnu") -> :stnu
      String.ends_with?(basename, ".hddl") -> :hddl
      String.contains?(basename, ".po.pddl") -> :po_pddl
      true -> :unknown
    end
  end

  @doc "FOND corpus cases (the kind `assert_parity!/2` runs)."
  def fond_cases do
    corpus_cases() |> Enum.filter(&(&1.kind == :fond))
  end

  @doc "Path of the A1 python transpiler."
  def transpiler_script, do: Path.join(app_root(), "scripts/airbus_to_pplan.py")

  defp transpiler_python do
    venv_py = Path.join(app_root(), ".venv-airbus/bin/python")
    if File.exists?(venv_py), do: venv_py, else: "python3"
  end

  @doc "True when the A1 transpiler script exists and its Python runtime can import rdflib."
  def transpiler_available? do
    File.regular?(transpiler_script()) and
      match?(
        {_, 0},
        System.cmd(transpiler_python(), ["-c", "import rdflib"], stderr_to_stdout: true)
      )
  end

  @doc "True when the oracle daemon could be booted locally (python3 + server.py)."
  def daemon_bootable? do
    System.find_executable("python3") != nil and
      File.regular?(Path.join(app_root(), "docker/airbus_oracle/server.py"))
  end

  @doc """
  Transpiles one FOND corpus case to Turtle and ingests it natively.

  Returns `{:ok, %{domain:, initial:, mode:, turtle:}}`; raises with a named
  reason when the transpiler has not landed, exits non-zero, or the Turtle
  fails to ingest.
  """
  def transpile_case!(case_name) when is_binary(case_name) do
    fond_file = case_fond_file!(case_name)

    unless transpiler_available?() do
      raise "AIRBUS PARITY SKIP: A1 python transpiler absent at #{transpiler_script()} — " <>
              "case #{case_name} cannot reach a real parity assertion"
    end

    {turtle, exit_code} =
      System.cmd(transpiler_python(), [transpiler_script(), fond_file], stderr_to_stdout: true)

    if exit_code != 0 do
      raise "AIRBUS PARITY ERROR: transpiler failed for #{case_name} (exit #{exit_code}): " <>
              String.slice(turtle, 0, 400)
    end

    with {:ok, graph} <- Turtle.parse(turtle),
         {:ok, ingested} <- Turtle.to_fond_domain(graph) do
      {:ok, Map.put(ingested, :turtle, turtle)}
    else
      {:error, reason} ->
        raise "AIRBUS PARITY ERROR: Turtle ingest failed for #{case_name}: #{inspect(reason)}"
    end
  end

  defp case_fond_file!(case_name) do
    case =
      case Enum.find(corpus_cases(), &(&1.name == case_name)) do
        nil -> raise "AIRBUS PARITY ERROR: corpus case #{case_name} not found in #{corpus_root()}"
        c -> c
      end

    case Enum.find(case.files, &String.contains?(Path.basename(&1), ".fond.")) do
      nil -> raise "AIRBUS PARITY ERROR: corpus case #{case_name} has no .fond. file"
      path -> path
    end
  end

  @doc """
  Runs one FOND corpus case to a real cross-engine parity assertion.

  Raises on any divergence: solvable? mismatch, winning-region set
  difference, or per-state policy divergence. Returns a receipt map.
  """
  def assert_parity!(case_name, opts \\ []) when is_binary(case_name) do
    {:ok, ingested} = transpile_case!(case_name)
    domain = ingested.domain
    initial = ingested.initial
    mode = ingested.mode

    native =
      case Synthesis.synthesize(domain, initial, mode) do
        {:ok, policy} ->
          {:solvable, policy}

        {:error, {:unsolvable, ^mode, witness}} ->
          {:unsolvable, witness}

        other ->
          raise "AIRBUS PARITY ERROR: unexpected native synthesis result: #{inspect(other)}"
      end

    {:ok, native_solvable_set} = Synthesis.solvable_states(domain, mode)

    oracle_params = Transpiler.to_oracle_fond(domain, initial, mode)
    {:ok, oracle} = Client.call("solve_fond", oracle_params, opts)

    native_solvable? = native |> elem(0) == :solvable
    oracle_solvable? = oracle["solvable"] == true

    assert native_solvable? == oracle_solvable?,
           "SOLVABILITY DIVERGENCE for #{case_name}: native=#{native_solvable?} " <>
             "oracle=#{oracle_solvable?}"

    Assertions.assert_winning_region_parity(
      MapSet.new(oracle["winning_region"] || []),
      native_solvable_set
    )

    detail =
      case native do
        {:solvable, policy} ->
          Assertions.assert_policy_parity(oracle["policy"], policy, domain)
          %{policy_states: map_size(policy)}

        {:unsolvable, witness} ->
          Assertions.assert_witness_parity(List.wrap(oracle["witness"] || []), List.wrap(witness))
          %{witness_states: length(List.wrap(witness))}
      end

    Map.merge(
      %{
        case: case_name,
        solvable: native_solvable?,
        winning_region: MapSet.size(native_solvable_set),
        mode: mode
      },
      detail
    )
  end

  defp app_root, do: Path.expand("../..", __DIR__)
end

defmodule AshPPlan.Test.CanonicalExample do
  @moduledoc """
  THE canonical pplan example: the QualifiedFulfillment durable spine
  (`admit_order -> authorize_payment -> await_human_release -> commit_shipment`) run on the real
  durable engine. Every moonshot-capability court validates against THIS one example, so a
  capability regression shows up as the same example failing in a new place.

  Chicago-school: everything real — real engine, real stores, real signals, real effect counters.
  `run/2` drives one completion (start, park at the release gate, signal approval, converge) on the
  given store pid and returns:

      %{id:, store:, store_mod:, record:, tape: [labels], counts: %{admit: n, ...}}
  """

  alias AshPPlan.Reactor.Durable.Engine
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  @id "canonical-1"

  def id, do: @id
  def signal_name, do: DurableFx.signal_name()

  @doc "Model + bindings + inputs; the attrs map consumed by `Engine.start/3`."
  def attrs(id \\ @id, opts \\ []), do: DurableFx.attrs(id, opts)

  def model, do: DurableFx.model()

  @doc "Drive one canonical completion on `store_pid` (Store.Ets or Store.Dets pid)."
  @spec run(pid(), keyword()) :: %{
          id: String.t(),
          store: pid(),
          store_mod: module(),
          record: AshPPlan.Reactor.Durable.Record.t(),
          tape: [String.t()],
          counts: map()
        }
  def run(store_pid, opts \\ []) do
    store_mod = opts[:store_mod] || Ets
    id = opts[:id] || @id

    {:ok, _} = Engine.start(store_pid, DurableFx.attrs(id, opts))

    {:parked, :waiting} = Engine.attempt(store_pid, id, store_module: store_mod)

    {:ok, _sig} = Engine.signal(store_pid, id, DurableFx.signal_name(), :approved)
    {:completed, _result} = Engine.attempt(store_pid, id, store_module: store_mod)

    %{
      id: id,
      store: store_pid,
      store_mod: store_mod,
      record: Engine.fetch(store_pid, id, store_module: store_mod),
      tape: Enum.map(Engine.steps(store_pid, id, store_module: store_mod), & &1.label),
      counts: Effects.all(opts[:effects] || default_effects())
    }
  end

  defp default_effects,
    do: Application.get_env(:ash_pplan, :canonical_effects, AshPPlan.Test.Effects)
end
