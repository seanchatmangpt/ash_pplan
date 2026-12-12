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
