defmodule AshPPlan.Test.FONDTLABench do
  @moduledoc """
  Deterministic timing harness for the FOND -> TLA+ projection.

  Two scalable domain families, both with a known verdict:

    * `:retry_chain` — `c<i> --step--> {c<i>, c<i+1>}`, goal `c<n>`: every state
      retries, so strong refuses and strong-cyclic admits.
    * `:fanout` — `root --split--> {w1..wn}`, `w<i> --finish--> {goal}`: strong
      and strong-cyclic both admit; stresses the validator's frontier.
    * `:terminal_chain` — an `n`-task workflow chain where every task declares
      `outcomes ["proceed", "BLOCKED"]` with `terminal_outcomes ["BLOCKED"]`:
      the `Workflow.Project.FOND` projection strips the terminal outcome, so
      each action is deterministic, `:strong` admits, and the projection must
      return `{:ok, %{refusal: nil, ...}}`.

  `measure/3` returns, for `render` (`FOND.to_tla/4`), `reader`
  (`TLAReader.check!/1` on the rendered text) and `validate`
  (`FOND.validate_policy/4`): the median wall-clock microseconds of `runs`
  repetitions after one warm-up (`*_us`, host-load sensitive, recorded only),
  and the BEAM reductions of one run in a fresh process (`*_reductions`,
  deterministic for a given OTP release and input, used for the regression
  bound), plus the rendered byte size and both verdicts.
  `measure_projection/2` runs the `Workflow.Project.FOND` projection of the
  `:terminal_chain` family through the same `reductions/1` discipline.
  Used by `bench/fond_tla_bench.exs` (numbers) and
  `test/fond_tla_bench_test.exs` (regression bound).
  """

  @bench_families [:retry_chain, :fanout]
  @bench_modes [:strong, :strong_cyclic]
  @bench_sizes [100, 1_000, 5_000]

  @doc """
  The canonical benchmark matrix: every `{family, n, mode}` cell the bench
  receipt records. Single source of truth for `bench/fond_tla_bench.exs`
  (which measures every cell) and `test/fond_tla_bench_test.exs` (which pins
  the small-cell verdicts), so the two entries cannot drift apart.
  """
  def matrix do
    for family <- @bench_families, n <- @bench_sizes, mode <- @bench_modes do
      {family, n, mode}
    end
  end

  @doc "Domain sizes the `:terminal_chain` projection sweep runs at."
  def projection_sizes, do: @bench_sizes

  alias AshPPlan.FOND
  alias AshPPlan.Test.TLAReader
  alias AshPPlan.Workflow.Model
  alias AshPPlan.Workflow.Project.FOND, as: Proj

  def domain(:retry_chain, n) do
    states = for i <- 0..n, do: :"c#{i}"

    transitions =
      states
      |> Enum.chunk_every(2, 1, :discard)
      |> Map.new(fn [a, b] -> {a, %{step: [a, b]}} end)
      |> Map.put(:"c#{n}", %{})

    policy = for i <- 0..(n - 1), into: %{}, do: {:"c#{i}", :step}
    {:ok, domain} = FOND.new(transitions, [:"c#{n}"])
    {domain, policy, :c0}
  end

  def domain(:fanout, n) do
    workers = for i <- 1..n, do: {:w, i}

    transitions =
      workers
      |> Map.new(&{&1, %{finish: [:goal]}})
      |> Map.put(:root, %{split: workers})
      |> Map.put(:goal, %{})

    policy = workers |> Map.new(&{&1, :finish}) |> Map.put(:root, :split)
    {:ok, domain} = FOND.new(transitions, [:goal])
    {domain, policy, :root}
  end

  def domain(:terminal_chain, n) do
    {:ok, m} =
      Model.new(
        name: :terminal_chain,
        tasks:
          for i <- 1..n do
            [
              id: :"t#{i}",
              capability: "File.Write",
              depends_on: if(i == 1, do: [], else: [:"t#{i - 1}"]),
              outcomes: ["proceed", "BLOCKED"],
              terminal_outcomes: ["BLOCKED"],
              evidence: ["prov"]
            ]
          end
      )

    m
  end

  @doc """
  Projects the `:terminal_chain` model with `Workflow.Project.FOND.project/2`
  (`:strong`) and reports the projection's reductions in a fresh process, the
  projected state count and the verdict. The projection must succeed with a nil
  refusal — a terminal-declaring chain is exactly as solvable as its
  terminal-free counterpart.
  """
  def measure_projection(:terminal_chain, n) do
    model = domain(:terminal_chain, n)
    fun = fn -> Proj.project(model, mode: :strong) end
    {:ok, result} = fun.()

    %{
      family: :terminal_chain,
      n: n,
      mode: :strong,
      states: MapSet.size(result.domain.states),
      verdict: if(result.refusal == nil, do: :admitted, else: :refused),
      refusal: result.refusal,
      project_reductions: reductions(fun)
    }
  end

  def measure(family, n, mode, runs \\ 5) do
    {domain, policy, initial} = domain(family, n)
    {:ok, rendered} = FOND.to_tla(domain, policy, initial, mode)

    validate = fn -> FOND.validate_policy(domain, policy, initial, mode) end
    render = fn -> FOND.to_tla(domain, policy, initial, mode) end
    reader = fn -> TLAReader.check!(rendered) end

    verdict =
      case validate.() do
        {:ok, _} -> :admitted
        {:error, _} -> :refused
      end

    %{
      family: family,
      n: n,
      mode: mode,
      states: MapSet.size(domain.states),
      module_bytes: byte_size(rendered.module),
      verdict: verdict,
      reader_verdict: reader.().verdict,
      render_us: median_us(render, runs),
      reader_us: median_us(reader, runs),
      validate_us: median_us(validate, runs),
      render_reductions: reductions(render),
      reader_reductions: reductions(reader),
      validate_reductions: reductions(validate)
    }
  end

  @doc "Reductions spent by `fun` in a fresh process (no inherited heap or mailbox)."
  def reductions(fun) do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        {:reductions, before} = Process.info(self(), :reductions)
        _ = fun.()
        {:reductions, after_run} = Process.info(self(), :reductions)
        send(parent, {:bench_reductions, self(), after_run - before})
      end)

    receive do
      {:bench_reductions, ^pid, count} ->
        Process.demonitor(ref, [:flush])
        count

      {:DOWN, ^ref, :process, ^pid, reason} ->
        raise "bench process died: #{inspect(reason)}"
    end
  end

  defp median_us(fun, runs) do
    _warm = fun.()

    1..runs
    |> Enum.map(fn _ -> fun |> :timer.tc() |> elem(0) end)
    |> Enum.sort()
    |> Enum.at(div(runs, 2))
  end
end

defmodule AshPPlan.Test.GgenSync do
  @moduledoc """
  In-process, parallel `ggen_igniter.sync` for the render courts.

  The courts used to shell out `mix ggen_igniter.sync` once per template: each call paid a
  fresh BEAM boot plus the task's terminal `:verify` step, a real `mix compile
  --warnings-as-errors` of the whole ash_pplan tree (about 2.5s). The courts render into
  scratch dirs and assert on the rendered bytes, so compiling the real tree verified nothing
  they assert. Here the task runs in the already-booted test VM and `--verify-cwd` points at
  `test/support/ggen_verify_stub` - a genuine, empty Mix project, so `:verify` is still a real
  `mix compile` that is just trivial.

  ggen_igniter treats `--manifest-dir` as both the lock key and the path-escape boundary (every
  `--out` must resolve inside it). `render_jobs!/2` therefore gives every job its own private
  root, renders into it, and merges the produced files (never the `.ggen_igniter` manifest)
  into the caller's destination dir, so jobs run concurrently without sharing a lock.
  """

  @stub Path.expand("ggen_verify_stub", __DIR__)
  @skip_top [".ggen_igniter", ".verify_stub"]
  # Flags for which Mix.Tasks.GgenIgniter.Sync.run/1 halts the VM.
  @halting_flags ["--check", "--json", "--lock", "--help", "-h", "--version", "-v"]

  @type job :: %{
          required(:pack_dir) => Path.t(),
          required(:template) => Path.t(),
          required(:out) => String.t(),
          optional(:for_each) => String.t() | nil
        }

  @doc """
  Renders `jobs` concurrently and merges every produced file into `dest`.

  `job.out` is relative to `dest` and may be an EEx path pattern when `job.for_each` is set.
  Returns `dest`. A failing job raises with the task's own message; no `.ggen-job-*` dir is
  left behind in `dest` on success, failure, or timeout.
  """
  @spec render_jobs!([job()], Path.t()) :: Path.t()
  def render_jobs!(jobs, dest) do
    dest = Path.expand(dest)

    # The task halts the whole VM (System.halt(2)) on a missing --template instead of raising.
    for job <- jobs, not File.exists?(Path.expand(job.template)) do
      raise ArgumentError, "ggen template not found: #{job.template}"
    end

    # The :verify child inherits the OS env: pin MIX_ENV (idempotent, same value) so it uses the
    # precompiled stub _build, and refuse an absolute shared build path it would write into.
    System.put_env("MIX_ENV", to_string(Mix.env()))

    for var <- ["MIX_BUILD_ROOT", "MIX_BUILD_PATH"],
        value = System.get_env(var),
        Path.type(value) == :absolute do
      raise "#{var}=#{value} is absolute: the verify stub would write into a shared build dir"
    end

    File.mkdir_p!(dest)
    stub = precompiled_stub!()

    indexed =
      jobs
      |> Enum.map(fn job ->
        %{job | pack_dir: Path.expand(job.pack_dir), template: Path.expand(job.template)}
      end)
      |> Enum.with_index()
      |> Enum.map(fn {job, idx} ->
        root = Path.join(dest, ".ggen-job-#{idx}-#{System.unique_integer([:positive])}")
        {job, root}
      end)

    try do
      indexed
      |> Task.async_stream(&render_one(&1, dest, stub),
        max_concurrency: System.schedulers_online(),
        timeout: 120_000,
        on_timeout: :kill_task,
        ordered: false
      )
      |> Enum.map(fn
        {:ok, :ok} -> :ok
        {:ok, {:error, message}} -> {:error, message}
        {:exit, reason} -> {:error, "ggen render job exited: #{inspect(reason)}"}
      end)
      |> Enum.each(fn
        :ok -> :ok
        {:error, message} -> raise message
      end)
    after
      # Covers killed (timed-out) jobs whose own `after` never ran.
      Enum.each(indexed, fn {_job, root} -> File.rm_rf!(root) end)
    end

    dest
  end

  # Runs inside a task. Raises are converted to a returned error so sibling jobs finish (and
  # clean up) instead of being killed by a linked crash.
  defp render_one({job, root}, dest, stub) do
    File.mkdir_p!(root)
    # Private copy of the pre-compiled stub (includes its _build): concurrent `mix compile`
    # runs never share a _build.
    job_stub = Path.join(root, ".verify_stub")
    File.cp_r!(stub, job_stub)

    args =
      ["--pack-dir", job.pack_dir, "--template", job.template] ++
        if(job[:for_each], do: ["--for-each", job.for_each], else: []) ++
        ["--out", Path.join(root, job.out), "--manifest-dir", root, "--verify-cwd", job_stub]

    try do
      run_task!(args)
      merge!(root, dest)
      :ok
    rescue
      e -> {:error, Exception.message(e)}
    after
      File.rm_rf!(root)
    end
  end

  # Compile the stub exactly once per VM (global lock serializes first callers); jobs copy it.
  # Resource id is the constant module; `self()` is the requester id, so all callers contend
  # for the same lock.
  defp precompiled_stub! do
    :global.trans({__MODULE__, self()}, &compile_stub_once/0, [node()], :infinity)
  end

  defp compile_stub_once do
    case :persistent_term.get({__MODULE__, :stub}, nil) do
      nil ->
        dir =
          Path.join(System.tmp_dir!(), "ggen_verify_stub_#{System.unique_integer([:positive])}")

        File.rm_rf!(dir)
        File.cp_r!(@stub, dir)

        # Unset build-path overrides so `_build` lands inside `dir` and is copied per job.
        env = [
          {"MIX_ENV", to_string(Mix.env())},
          {"MIX_BUILD_ROOT", nil},
          {"MIX_BUILD_PATH", nil}
        ]

        case System.cmd("mix", ["compile"], cd: dir, stderr_to_stdout: true, env: env) do
          {_out, 0} ->
            :ok

          {out, status} ->
            raise "ggen verify stub precompile failed (exit #{status}):\n#{out}"
        end

        :persistent_term.put({__MODULE__, :stub}, dir)
        dir

      dir ->
        dir
    end
  end

  # Mix.Tasks.GgenIgniter.Sync.run/1 is called directly (not Mix.Task.run/2, which is
  # once-per-VM). Its plain path never halts; the halting flags are refused here.
  # capture_io/1 swaps only the calling process's group leader, so it is safe per task.
  defp run_task!(args) do
    case Enum.filter(args, &(&1 in @halting_flags)) do
      [] -> :ok
      bad -> raise ArgumentError, "flags #{inspect(bad)} halt the VM and are not allowed here"
    end

    ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.GgenIgniter.Sync.run(args) end)
  end

  # Walk only allowed top-level entries (dotfiles kept) so the `.verify_stub` _build and the
  # `.ggen_igniter` manifest subtrees are never traversed.
  defp merge!(root, dest) do
    root
    |> File.ls!()
    |> Enum.reject(&(&1 in @skip_top))
    |> Enum.flat_map(fn entry ->
      full = Path.join(root, entry)

      if File.dir?(full),
        do: Path.wildcard(Path.join(full, "**/*"), match_dot: true),
        else: [full]
    end)
    |> Enum.filter(&File.regular?/1)
    |> Enum.each(fn path ->
      target = Path.join(dest, Path.relative_to(path, root))
      File.mkdir_p!(Path.dirname(target))
      File.cp!(path, target)
    end)

    :ok
  end
end

defmodule AshPPlan.Test.NativeTLA do
  @moduledoc """
  JVM-free TLA+ court helper: runs the pinned `tla-rs` (tla v0.11.1, Rust) binary as a
  real subprocess over a `.tla`/`.cfg` pair.

  The binary is fetched from
  `https://github.com/fabracht/tla-rs/releases/download/v0.11.1/tla-macos-arm64`
  into `tools/tla-rs` (gitignored, not packaged: `lib/` and `priv/` stay clean) and is
  admitted only when its SHA-256 equals the pinned digest — a present binary with another
  digest raises, so a wrong checker never decides verdicts.

  Classification fails closed: only tla-rs's explicit completion line ("No errors found")
  counts as `:admitted`; only an explicit "violated!" + counterexample counts as `:refused`;
  anything else raises, so a broken run can never masquerade as a pass. (tla-rs v0.11.1
  exits 0 even on an invariant violation, so the exit status is NOT load-bearing.)

  Skip semantics mirror `AshPPlan.Test.TLCCourt`: the checker is optional locally (named
  skip when the binary is absent) and mandatory under `ASH_PPLAN_REQUIRE_TLA=1`, where an
  unavailable checker raises.
  """

  @version "0.11.1"
  @sha512 "72f11b9c85d341641bf556e02eaa239172e401f883f34c63aaa17a0937c7e0928d361853c9568a2b0ce63c07b2227c600aa296b3d63b61858dec8516901f1fbf"

  @doc "Pinned tla-rs version."
  def version, do: @version

  @doc "Pinned SHA-512 of the checker binary."
  def binary_sha512, do: @sha512

  @doc "Path of the pinned checker binary (overridable via ASH_PPLAN_TLA_RS)."
  def binary_path do
    System.get_env("ASH_PPLAN_TLA_RS") ||
      Path.expand("tools/tla-rs", File.cwd!())
  end

  @doc """
  Returns `:ok` or `{:unavailable, reason}` for skip tagging. Under
  `ASH_PPLAN_REQUIRE_TLA=1` an unavailable checker raises instead of skipping.
  """
  def availability do
    decide_availability(observe_availability(), System.get_env("ASH_PPLAN_REQUIRE_TLA"))
  end

  @doc false
  def decide_availability({:unavailable, reason}, "1") when is_binary(reason) do
    raise "ASH_PPLAN_REQUIRE_TLA=1 but the native tla-rs court is unavailable: " <> reason
  end

  def decide_availability({:unavailable, _reason} = unavailable, _require), do: unavailable

  def decide_availability(:ok, _require), do: :ok

  @doc false
  def observe_availability do
    path = binary_path()

    cond do
      not File.regular?(path) ->
        {:unavailable, "tla-rs #{@version} binary absent at #{path}"}

      not executable?(path) ->
        {:unavailable, "tla-rs binary at #{path} is not executable"}

      true ->
        :ok
    end
  end

  @doc "Verifies the pinned digest; raises on mismatch."
  def verify_binary!(path \\ binary_path()) do
    digest = :crypto.hash(:sha512, File.read!(path)) |> Base.encode16(case: :lower)

    if digest != @sha512 do
      raise "tla-rs digest mismatch at #{path}: #{digest} != #{@sha512}"
    end

    digest
  end

  @doc """
  Runs tla-rs on `spec_path` with `cfg_path`. Returns
  `%{verdict: :admitted | :refused, kind: atom, output: binary, stats: %{states, transitions, depth}}`.
  Raises on unavailable checker, digest mismatch or unclassifiable output (fail closed).
  """
  def check!(spec_path, cfg_path) when is_binary(spec_path) and is_binary(cfg_path) do
    :ok = availability()
    verify_binary!()

    args = [Path.absname(spec_path), "--config", Path.absname(cfg_path)]

    {output, _status} =
      System.cmd(binary_path(), args, stderr_to_stdout: true, env: [{"NO_COLOR", "1"}])

    Map.put(classify!(output), :output, output)
  end

  @doc """
  Writes `cfg_text`/`spec_text` into a scratch dir and checks them.
  Takes `name` (module name), `spec` and `cfg` strings.
  """
  def check_string!(name, spec, cfg) when is_binary(name) do
    dir =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_tlars_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}"
      )

    File.mkdir_p!(dir)

    try do
      File.write!(Path.join(dir, name <> ".tla"), spec)
      File.write!(Path.join(dir, name <> ".cfg"), cfg)
      check!(Path.join(dir, name <> ".tla"), Path.join(dir, name <> ".cfg"))
    after
      File.rm_rf!(dir)
    end
  end

  # tla-rs v0.11.1 output classification, fail closed.
  # - admitted: "Model checking complete. No errors found."
  # - refused:  "violated!" plus a "Counterexample trace"
  # - anything else raises: parse errors, crashes, missing output never decide verdicts.
  defp classify!(output) when is_binary(output) do
    cond do
      line?(output, "No errors found") ->
        %{verdict: :admitted, kind: :no_error, stats: stats(output)}

      line?(output, "violated!") and line?(output, "Counterexample trace") ->
        %{verdict: :refused, kind: :counterexample, stats: stats(output)}

      true ->
        raise "unclassifiable tla-rs output (fail closed): #{inspect(binary_part(output, 0, min(byte_size(output), 400)))}"
    end
  end

  defp line?(output, needle), do: output =~ needle

  defp stats(output) do
    states = match_int(output, ~r/Reachable states:\s*(\d+)/)
    transitions = match_int(output, ~r/Transitions:\s*(\d+)/)
    depth = match_int(output, ~r/Max depth:\s*(\d+)/)
    %{states: states, transitions: transitions, depth: depth}
  end

  defp match_int(output, re) do
    case Regex.run(re, output) do
      [_, n] -> String.to_integer(n)
      _ -> nil
    end
  end

  defp executable?(path) do
    case File.stat(path) do
      {:ok, %{mode: mode}} -> Bitwise.band(mode, 0o111) != 0
      _ -> false
    end
  end
end
