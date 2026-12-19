defmodule AshPPlan.MirrorSim.Run do
  @moduledoc """
  Mirror-sim area `/run/*`: drives the real `AshPPlan.Action.Run` refusal boundary
  over HTTP. Terms are rendered to JSON by `jsonable/1`.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json

  plug(:match)
  plug(:dispatch)

  @doc "Routes mounted by this area."
  @spec surfaces() :: [map()]
  def surfaces do
    [%{module: AshPPlan.Action.Run, fun: :run, arity: 3, route: "/run/run"}]
  end

  @doc """
  Render any term as JSON-safe data: atoms and structs become strings, tuples
  become lists, maps get string keys.
  """
  @spec jsonable(term()) :: term()
  def jsonable(nil), do: nil
  def jsonable(v) when is_boolean(v) or is_number(v) or is_binary(v), do: v
  def jsonable(v) when is_atom(v), do: Atom.to_string(v)
  def jsonable(v) when is_list(v), do: Enum.map(v, &jsonable/1)
  def jsonable(v) when is_tuple(v), do: v |> Tuple.to_list() |> Enum.map(&jsonable/1)

  def jsonable(%_{} = v), do: inspect(v, limit: 30)

  def jsonable(v) when is_map(v),
    do: Map.new(v, fn {k, val} -> {key(k), jsonable(val)} end)

  def jsonable(v), do: inspect(v, limit: 30)

  defp key(k) when is_binary(k), do: k
  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k), do: inspect(k)

  post "/run" do
    params = conn.params
    opts = run_opts(params["opts"])
    args = run_args(params["arguments"])

    case AshPPlan.Action.Run.run(%{arguments: args}, opts, %{}) do
      {:error, %AshPPlan.Action.Run.Refusal{} = e} ->
        Json.refuse(conn, e.reason, e.details)

      {:error, other} ->
        Json.refuse(conn, "action_error", inspect(other, limit: 20))

      {:ok, v} ->
        Json.send_json(conn, 200, %{"ok" => jsonable(v)})
    end
  end

  match _ do
    Json.refuse(conn, "unknown_route", "no run route #{conn.method} #{conn.request_path}", 404)
  end

  defp run_opts(%{} = o) do
    []
    |> maybe_put(:plans, o["plans"])
    |> maybe_put(:handlers, if(o["handlers"] == true, do: %{}, else: nil))
    |> maybe_put(:allow_halt?, o["allow_halt?"])
  end

  defp run_opts(_), do: []

  defp maybe_put(kw, _k, nil), do: kw
  defp maybe_put(kw, k, v), do: Keyword.put(kw, k, v)

  defp run_args(%{} = a) do
    Enum.reduce(a, %{}, fn
      {"plan_iri", v}, acc -> Map.put(acc, :plan_iri, v)
      {"input", v}, acc -> Map.put(acc, :input, v)
      {"handlers", v}, acc -> Map.put(acc, :handlers, v)
      _, acc -> acc
    end)
  end

  defp run_args(_), do: %{}
end

defmodule AshPPlan.MirrorSim.Router do
  @moduledoc """
  Mirror-sim router. Mounts each loaded area module at `/<area>/*`; `GET /surfaces` lists
  mounted and unmounted areas. Bad input never yields 500: JSON parse failures and handler
  exceptions become typed 4xx/422 refusals.
  """
  @behaviour Plug
  import Plug.Conn
  alias AshPPlan.MirrorSim.{Identity, Json}

  @areas %{
    "dsl" => AshPPlan.MirrorSim.Dsl,
    "state" => AshPPlan.MirrorSim.State,
    "reactor" => AshPPlan.MirrorSim.Reactor,
    "durable" => AshPPlan.MirrorSim.Durable,
    "providers" => AshPPlan.MirrorSim.Providers,
    "a2a" => AshPPlan.MirrorSim.A2A,
    "fond" => AshPPlan.MirrorSim.Fond,
    "tla" => AshPPlan.MirrorSim.TLA,
    "powl" => AshPPlan.MirrorSim.Powl,
    "standing" => AshPPlan.MirrorSim.Standing,
    "telemetry" => AshPPlan.MirrorSim.Telemetry,
    "run" => AshPPlan.MirrorSim.Run,
    "capability" => AshPPlan.MirrorSim.Capability,
    "mutation" => AshPPlan.MirrorSim.Mutation,
    "wire" => AshPPlan.MirrorSim.Wire,
    "coverage" => AshPPlan.MirrorSim.Coverage,
    "ext01" => AshPPlan.MirrorSim.Ext01,
    "ext02" => AshPPlan.MirrorSim.Ext02,
    "ext03" => AshPPlan.MirrorSim.Ext03,
    "ext04" => AshPPlan.MirrorSim.Ext04,
    "ext05" => AshPPlan.MirrorSim.Ext05,
    "ext06" => AshPPlan.MirrorSim.Ext06,
    "ext07" => AshPPlan.MirrorSim.Ext07,
    "ext08" => AshPPlan.MirrorSim.Ext08,
    "ext09" => AshPPlan.MirrorSim.Ext09,
    "ext10" => AshPPlan.MirrorSim.Ext10,
    "ext11" => AshPPlan.MirrorSim.Ext11,
    "ext12" => AshPPlan.MirrorSim.Ext12,
    "ext13" => AshPPlan.MirrorSim.Ext13
  }

  @doc "Area name => module map (mounted or not)."
  @spec areas() :: %{String.t() => module()}
  def areas, do: @areas

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    conn
    |> parse_body()
    |> dispatch()
  rescue
    e -> Json.refuse(conn, "handler_exception", Exception.message(e))
  catch
    kind, reason -> Json.refuse(conn, "handler_#{kind}", inspect(reason, limit: 20))
  end

  defp parse_body(conn) do
    opts =
      Plug.Parsers.init(parsers: [:json], pass: ["*/*"], json_decoder: Jason)

    Plug.Parsers.call(conn, opts)
  rescue
    e in Plug.Parsers.ParseError ->
      conn |> Json.refuse("malformed_json", Exception.message(e), 400) |> halt()

    _e in Plug.Parsers.RequestTooLargeError ->
      conn |> Json.refuse("body_too_large", "request body too large", 413) |> halt()
  end

  defp dispatch(%Plug.Conn{halted: true} = conn), do: conn

  defp dispatch(%Plug.Conn{method: "GET", path_info: ["health"]} = conn),
    do: Identity.health(conn)

  defp dispatch(%Plug.Conn{path_info: ["api" | _]} = conn), do: Identity.api(conn)
  defp dispatch(%Plug.Conn{method: "GET", path_info: ["surfaces"]} = conn), do: surfaces(conn)

  defp dispatch(%Plug.Conn{path_info: [area | rest]} = conn) do
    case Map.fetch(@areas, area) do
      {:ok, mod} ->
        if Code.ensure_loaded?(mod) and function_exported?(mod, :call, 2) do
          forward(conn, area, rest, mod)
        else
          Json.refuse(conn, "area_unmounted", "area #{area} is not mounted", 404)
        end

      :error ->
        not_found(conn)
    end
  end

  defp dispatch(conn), do: not_found(conn)

  defp forward(conn, area, rest, mod) do
    fwd = %{conn | path_info: rest, script_name: conn.script_name ++ [area]}
    out = mod.call(fwd, mod.init([]))
    %{out | path_info: conn.path_info, script_name: conn.script_name}
  end

  defp not_found(conn),
    do:
      Json.refuse(conn, "unknown_route", "no route for #{conn.method} #{conn.request_path}", 404)

  defp surfaces(conn) do
    {mounted, unmounted} =
      @areas
      |> Enum.sort()
      |> Enum.split_with(fn {_a, mod} ->
        Code.ensure_loaded?(mod) and function_exported?(mod, :call, 2)
      end)

    body = %{
      "mounted" =>
        Enum.map(mounted, fn {a, mod} ->
          %{"area" => a, "module" => inspect(mod), "surfaces" => area_surfaces(mod)}
        end),
      "unmounted" =>
        Enum.map(unmounted, fn {a, mod} -> %{"area" => a, "module" => inspect(mod)} end)
    }

    Json.send_json(conn, 200, body)
  end

  defp area_surfaces(mod) do
    if function_exported?(mod, :surfaces, 0) do
      Enum.map(mod.surfaces(), fn s ->
        %{
          "module" => inspect(s[:module]),
          "fun" => to_string(s[:fun]),
          "arity" => s[:arity],
          "route" => s[:route]
        }
      end)
    else
      []
    end
  rescue
    _ -> []
  end
end

defmodule AshPPlan.MirrorSim.Runner do
  @moduledoc """
  Integration runner for the mirror simulation.

  Each court file under `test/mirror_sim/` runs as a real `mix test` OS subprocess
  (the server is booted inside each court by `AshPPlan.MirrorSim.Server`). Files are
  classified into phases by name: `mutants_*` (mutation catalog), `parity*`
  (parity differential), `coverage*` (coverage), everything else (area courts).
  The runner records exit codes, test counts, killed/survived counts and MISSING
  cells, then renders `receipts/mirror-sim-<sha>.md` with a `Standing:` line after
  the H1.

  Pure parts (`classify/1`, `parse_tests/1`, `parse_mutants/1`, `parse_missing/1`,
  `standing/1`, `render/1`) are doctested.
  """

  @type phase :: :area | :parity | :mutants | :coverage
  @type step :: %{
          file: String.t(),
          phase: phase(),
          cmd: String.t(),
          exit: integer(),
          tests: non_neg_integer(),
          failures: non_neg_integer(),
          killed: non_neg_integer(),
          survived: non_neg_integer(),
          missing: [String.t()]
        }

  @standings ~w(ALIVE PARTIAL_ALIVE PASS BLOCKED UNVERIFIED PARTIAL)

  @doc "Closed standing vocabulary."
  @spec standings() :: [String.t()]
  def standings, do: @standings

  @doc """
  Classify a court file path into a phase.

      iex> AshPPlan.MirrorSim.Runner.classify("test/mirror_sim/mutants_core_test.exs")
      :mutants
      iex> AshPPlan.MirrorSim.Runner.classify("test/mirror_sim/parity_test.exs")
      :parity
      iex> AshPPlan.MirrorSim.Runner.classify("test/mirror_sim/coverage_test.exs")
      :coverage
      iex> AshPPlan.MirrorSim.Runner.classify("test/mirror_sim/powl_test.exs")
      :area
  """
  @spec classify(String.t()) :: phase()
  def classify(path) do
    base = Path.basename(path)

    cond do
      String.starts_with?(base, "mutants") -> :mutants
      String.starts_with?(base, "parity") -> :parity
      String.starts_with?(base, "coverage") -> :coverage
      true -> :area
    end
  end

  @doc """
  Parse ExUnit summary output.

      iex> AshPPlan.MirrorSim.Runner.parse_tests("3 doctests, 12 tests, 2 failures")
      {12, 2}
      iex> AshPPlan.MirrorSim.Runner.parse_tests("nothing")
      {0, 0}
  """
  @spec parse_tests(String.t()) :: {non_neg_integer(), non_neg_integer()}
  def parse_tests(out) do
    case Regex.run(~r/(\d+) tests?, (\d+) failures?/, out) do
      [_, t, f] -> {String.to_integer(t), String.to_integer(f)}
      _ -> {0, 0}
    end
  end

  @doc """
  Parse mutation counts from lines like `MUTANTS killed=5 survived=0`
  (summed over all matching lines).

      iex> AshPPlan.MirrorSim.Runner.parse_mutants("MUTANTS killed=5 survived=1\\nMUTANTS killed=2 survived=0")
      {7, 1}
      iex> AshPPlan.MirrorSim.Runner.parse_mutants("none")
      {0, 0}
  """
  @spec parse_mutants(String.t()) :: {non_neg_integer(), non_neg_integer()}
  def parse_mutants(out) do
    ~r/killed=(\d+)\s+survived=(\d+)/
    |> Regex.scan(out)
    |> Enum.reduce({0, 0}, fn [_, k, s], {ak, as} ->
      {ak + String.to_integer(k), as + String.to_integer(s)}
    end)
  end

  @doc """
  Parse `MISSING <cell>` lines.

      iex> AshPPlan.MirrorSim.Runner.parse_missing("ok\\nMISSING Mod.fun/2\\nMISSING Other.x/0")
      ["Mod.fun/2", "Other.x/0"]
  """
  @spec parse_missing(String.t()) :: [String.t()]
  def parse_missing(out) do
    ~r/^\s*MISSING[ :]+(\S.*)$/m
    |> Regex.scan(out)
    |> Enum.map(fn [_, cell] -> String.trim(cell) end)
  end

  @doc """
  Derive standing from steps. Fail-closed: any nonzero exit/failure, survivor or
  MISSING cell is never ALIVE; no steps is UNVERIFIED.

      iex> AshPPlan.MirrorSim.Runner.standing([])
      "UNVERIFIED"
  """
  @spec standing([step()]) :: String.t()
  def standing([]), do: "UNVERIFIED"

  def standing(steps) do
    green = Enum.count(steps, &(&1.exit == 0 and &1.failures == 0))
    survivors = Enum.sum(Enum.map(steps, & &1.survived))
    missing = Enum.flat_map(steps, & &1.missing)
    mutants? = Enum.any?(steps, &(&1.phase == :mutants and &1.killed > 0))

    cond do
      green == 0 -> "BLOCKED"
      green < length(steps) -> "PARTIAL"
      survivors > 0 or missing != [] -> "PARTIAL_ALIVE"
      not mutants? -> "PARTIAL_ALIVE"
      true -> "ALIVE"
    end
  end

  @doc """
  Render the receipt markdown. `meta` needs `:sha` and `:steps`; optional `:at`.
  """
  @spec render(%{sha: String.t(), steps: [step()]}) :: String.t()
  def render(%{sha: sha, steps: steps} = meta) do
    killed = Enum.sum(Enum.map(steps, & &1.killed))
    survived = Enum.sum(Enum.map(steps, & &1.survived))
    missing = steps |> Enum.flat_map(& &1.missing) |> Enum.uniq()

    rows =
      Enum.map_join(steps, "\n", fn s ->
        "| #{s.phase} | `#{s.file}` | `#{s.cmd}` | #{s.exit} | #{s.tests} | #{s.failures} | " <>
          "#{s.killed}/#{s.survived} |"
      end)

    missing_block =
      case missing do
        [] -> "none"
        cells -> Enum.map_join(cells, "\n", &"- MISSING #{&1}")
      end

    """
    # mirror-sim #{sha}

    Standing: #{standing(steps)}

    - Subject SHA: #{sha}
    - Generated: #{Map.get(meta, :at, DateTime.to_iso8601(DateTime.utc_now()))}
    - Mutants killed: #{killed}
    - Mutants survived: #{survived}
    - Steps: #{length(steps)} (#{Enum.count(steps, &(&1.exit == 0))} exit 0)

    ## Commands

    | phase | file | command | exit | tests | failures | killed/survived |
    |---|---|---|---|---|---|---|
    #{rows}

    ## MISSING cells

    #{missing_block}

    ## Replay

    `MIX_ENV=test mix test test/mirror_sim` or `scripts/mirror_sim/run_all.sh`.
    """
  end

  @doc "Current git HEAD (read-only), or `UNKNOWN-SHA`."
  @spec git_sha(String.t()) :: String.t()
  def git_sha(root) do
    case System.cmd("git", ["rev-parse", "HEAD"], cd: root, stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      _ -> "UNKNOWN-SHA"
    end
  rescue
    _ -> "UNKNOWN-SHA"
  end

  @doc "Run one court file as a `mix test` subprocess."
  @spec run_file(String.t(), String.t()) :: step()
  def run_file(root, file) do
    args = ["test", file]

    {out, code} =
      System.cmd("mix", args, cd: root, env: [{"MIX_ENV", "test"}], stderr_to_stdout: true)

    {tests, failures} = parse_tests(out)
    {killed, survived} = parse_mutants(out)

    %{
      file: file,
      phase: classify(file),
      cmd: "MIX_ENV=test mix " <> Enum.join(args, " "),
      exit: code,
      tests: tests,
      failures: failures,
      killed: killed,
      survived: survived,
      missing: parse_missing(out)
    }
  end

  @doc """
  Run every court under `test/mirror_sim/` (excluding the runner's own test) in phase
  order, write the receipt, and return `{:ok, path, steps}`.
  """
  @spec run(keyword()) :: {:ok, String.t(), [step()]}
  def run(opts \\ []) do
    root = Keyword.get(opts, :root, File.cwd!())

    files =
      root
      |> Path.join("test/mirror_sim/*_test.exs")
      |> Path.wildcard()
      |> Enum.map(&Path.relative_to(&1, root))
      |> Enum.reject(&(Path.basename(&1) == "runner_test.exs"))
      |> Enum.sort_by(&{phase_rank(classify(&1)), &1})

    steps = Enum.map(files, &run_file(root, &1))
    write_receipt(root, steps)
  end

  @doc "Write `receipts/mirror-sim-<sha>.md` under `root` for the given steps."
  @spec write_receipt(String.t(), [step()]) :: {:ok, String.t(), [step()]}
  def write_receipt(root, steps) do
    sha = git_sha(root)
    dir = Path.join(root, "receipts")
    File.mkdir_p!(dir)
    path = Path.join(dir, "mirror-sim-#{sha}.md")
    File.write!(path, render(%{sha: sha, steps: steps}))
    {:ok, path, steps}
  end

  defp phase_rank(:area), do: 0
  defp phase_rank(:parity), do: 1
  defp phase_rank(:mutants), do: 2
  defp phase_rank(:coverage), do: 3
end
