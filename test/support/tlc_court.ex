defmodule AshPPlan.Test.TLCCourt do
  @moduledoc """
  Runs the pinned TLC model checker (tla2tools 1.7.4) as a real `java`
  subprocess over a model rendered by `AshPPlan.FOND.to_tla/4`.

  The jar is read from the autofde-lab cache and admitted only when its SHA-256
  equals the pinned digest. A present jar with another digest is a court error
  (raised), never a skip: a wrong checker must not silently decide verdicts.

  Verdict classification fails closed: only TLC's explicit completion line
  counts as `:admitted`, only an explicit temporal-property or deadlock
  violation counts as `:refused`; anything else (parse error, crash, missing
  output) raises, so a broken rendering cannot masquerade as a refusal.
  """

  @jar_version "1.7.4"
  @jar_sha256 "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"

  def jar_sha256, do: @jar_sha256

  def jar_path do
    System.get_env("ASH_PPLAN_TLA2TOOLS_JAR") ||
      Path.join([
        System.user_home!(),
        ".cache/autofde-lab/tla2tools",
        @jar_version,
        "tla2tools.jar"
      ])
  end

  @doc """
  Returns `:ok` or `{:unavailable, reason}` for skip tagging.

  With `ASH_PPLAN_REQUIRE_TLC=1` (set by CI) an unavailable checker raises
  instead: the court is mandatory there, so a missing jar or JVM must fail the
  run rather than turn every differential test into a skip.
  """
  def availability do
    decide_availability(observe_availability(), System.get_env("ASH_PPLAN_REQUIRE_TLC"))
  end

  @doc """
  The availability decision itself, separated from observation so the
  mandatory-court path is exercised by a committed test: an unavailable
  checker under `require == "1"` raises; otherwise the observation is returned
  unchanged (`:ok` is never turned into a skip, and a skip is only allowed when
  the court is not required).
  """
  def decide_availability(:ok, _require), do: :ok

  def decide_availability({:unavailable, reason}, "1") when is_binary(reason) do
    raise "ASH_PPLAN_REQUIRE_TLC=1 but the TLC court is unavailable: " <> reason
  end

  def decide_availability({:unavailable, reason} = unavailable, _require)
      when is_binary(reason),
      do: unavailable

  @doc false
  def observe_availability do
    cond do
      System.find_executable("java") == nil ->
        {:unavailable,
         "java executable not on PATH (TLC runs as a java subprocess); " <>
           "remedy: install a JRE/JDK and ensure `java` is on PATH"}

      not File.regular?(jar_path()) ->
        {:unavailable,
         "tla2tools #{@jar_version} jar absent at #{jar_path()} (path source: #{jar_source()}); " <>
           "expected sha256 #{@jar_sha256} (@jar_sha256 in #{inspect(__MODULE__)}); " <>
           "remedy: place the pinned tla2tools.jar at that path, or set " <>
           "ASH_PPLAN_TLA2TOOLS_JAR to the jar's absolute path"}

      true ->
        :ok
    end
  end

  defp jar_source do
    if System.get_env("ASH_PPLAN_TLA2TOOLS_JAR"),
      do: "ASH_PPLAN_TLA2TOOLS_JAR",
      else: "default ~/.cache/autofde-lab/tla2tools/#{@jar_version}/tla2tools.jar"
  end

  @doc "Verifies the pinned digest; raises on mismatch."
  # BL-0692 / 0xE820 migration requirement: switching `:crypto.hash/2` below to
  # `:sha512` is not self-contained in this file. External pins expect the
  # 32-byte (64-hex) tla2tools 1.7.4 digest across `.github/workflows/ci.yml`,
  # `bin/fetch-tlc`, `jar_sha256/0`, and `observe_availability/0`, and the
  # tla2tools.jar artifact is absent locally. To complete 0xE820 migration
  # without silently breaking pins: compute the 64-byte (128-hex lowercase)
  # SHA-512 digest from the verified tla2tools 1.7.4 jar and update the CI pin,
  # `bin/fetch-tlc`, module pin/messages, and `:crypto.hash(:sha512, ...)`
  # together.
  def verify_jar!(path \\ jar_path()) do
    digest = :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower)

    if digest != @jar_sha256 do
      raise "tla2tools digest mismatch at #{path}: #{digest} != #{@jar_sha256}"
    end

    digest
  end

  @doc """
  Checks a rendered model. Returns `%{verdict: :admitted | :refused, kind: ...,
  exit_status: integer, output: binary}`.
  """
  def check!(%{module_name: name, module: module, cfg: cfg}) do
    verify_jar!()

    dir =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_tlc_#{System.unique_integer([:positive])}_#{:os.getpid()}"
      )

    File.mkdir_p!(dir)

    try do
      File.write!(Path.join(dir, name <> ".tla"), module)
      File.write!(Path.join(dir, name <> ".cfg"), cfg)

      {output, status} =
        System.cmd(
          "java",
          [
            "-XX:+UseSerialGC",
            "-Xmx256m",
            "-Djava.io.tmpdir=" <> dir,
            "-cp",
            jar_path(),
            "tlc2.TLC",
            "-workers",
            "1",
            "-nowarning",
            "-metadir",
            Path.join(dir, "states"),
            "-config",
            name <> ".cfg",
            name <> ".tla"
          ],
          cd: dir,
          stderr_to_stdout: true
        )

      classify!(output, status)
    after
      File.rm_rf!(dir)
    end
  end

  # Exit codes are TLC 1.7.4's (witnessed in autofde-lab
  # tests/iec/fixtures/tlc/v1.7.4/MANIFEST.json): 0 success, 11 deadlock,
  # 13 liveness violation. A verdict needs both the exit code and TLC's own
  # message on a line of its own; a message echoed elsewhere (a state term in a
  # trace, a parse error quoting source) or a code without its message raises.
  @doc false
  def classify!(output, status) when is_binary(output) and is_integer(status) do
    cond do
      status == 0 and line?(output, "Model checking completed. No error has been found.") ->
        %{verdict: :admitted, kind: :no_error, exit_status: status, output: output}

      status == 11 and line?(output, "Deadlock reached.") ->
        %{verdict: :refused, kind: :deadlock, exit_status: status, output: output}

      status == 13 and line?(output, "Temporal properties were violated.") ->
        %{verdict: :refused, kind: :liveness, exit_status: status, output: output}

      true ->
        raise "TLC produced no classifiable verdict (exit #{status}):\n" <> output
    end
  end

  defp line?(output, message) do
    output
    |> String.split(~r/\R/)
    |> Enum.any?(&(String.trim(&1) in [message, "Error: " <> message]))
  end
end
