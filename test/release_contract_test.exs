defmodule AshPPlan.ReleaseContractTest do
  @moduledoc """
  Guards the release's own claims.

  Version identity, the admitted projection standings, and the manufactured
  catalogs are all things the release states in prose. Each is asserted here so
  drift fails the build instead of shipping.
  """

  use ExUnit.Case, async: true

  @root Path.expand("..", __DIR__)

  # ontology/shapes.ttl admits exactly these standings; bin/conform enforces
  # that at the semantic boundary and this mirrors it at the Elixir boundary.
  @admitted_standings ~w(reuse gap extension)

  describe "version identity" do
    test "the runtime surface reports the packaged version" do
      assert AshPPlan.version() == Mix.Project.config()[:version]
    end

    test "the changelog documents the packaged version first" do
      [_heading, first_release | _] =
        @root |> Path.join("CHANGELOG.md") |> File.read!() |> String.split("\n## ")

      assert String.starts_with?(first_release, AshPPlan.version() <> " ")
    end

    test "the canonical ontology carries the packaged release version" do
      ontology = @root |> Path.join("ontology.ttl") |> File.read!()

      assert [_, version] = Regex.run(~r/owl:versionInfo "([^"]+)"/, ontology)
      assert version == AshPPlan.version()
    end

    test "the producer lock records the packaged release" do
      lock = @root |> Path.join("ecosystem.lock.toml") |> File.read!()

      assert lock =~ ~s(release = "v#{AshPPlan.version()}")
    end
  end

  describe "manufactured projection catalog" do
    test "every projection carries an admitted standing" do
      for projection <- AshPPlan.projections() do
        assert projection.status in @admitted_standings,
               "projection #{projection.source} has unadmitted standing #{projection.status}"
      end
    end

    test "a role can be looked up by string as well as by atom" do
      assert AshPPlan.projections_for("temporal") == AshPPlan.projections_for(:temporal)
      assert AshPPlan.projections_for("release-evidence") != []
    end

    test "every projection is uniquely addressable by source IRI" do
      sources = Enum.map(AshPPlan.projections(), & &1.source)

      assert sources == Enum.uniq(sources)
    end

    test "every projection is complete" do
      for projection <- AshPPlan.projections() do
        for key <- [:source, :target, :primitive, :owner, :role, :status] do
          value = Map.fetch!(projection, key)

          assert is_binary(value) and value != "",
                 "projection #{projection.source} has an empty #{key}"
        end
      end
    end

    test "persistence is owned by the durable ledger Store behaviour, not a consumer gap" do
      assert [%{status: "reuse", owner: "durable", target: "AshPPlan.Reactor.Durable"}] =
               AshPPlan.projections_for(:persistence)
    end

    test "ash_pplan only owns the projections it declares as extensions" do
      owned = Enum.filter(AshPPlan.projections(), &(&1.owner == "ash_pplan"))

      assert owned != []
      assert Enum.all?(owned, &(&1.status == "extension"))

      # Semantic execution, its evidence, and release observation are the
      # extensions this release claims; everything else stays owned by an
      # existing runtime.
      assert owned |> Enum.map(& &1.role) |> Enum.sort() ==
               ["evidence", "execution", "observation", "release-evidence"]
    end
  end

  describe "manufactured plan catalog" do
    test "every cataloged plan compiles against handlers for its own steps" do
      for plan <- AshPPlan.plans() do
        handlers = Map.new(plan.steps, &{&1.iri, AshPPlan.ReleaseContractTest.PassThrough})

        assert {:ok, _reactor} = AshPPlan.compile_plan(plan.iri, handlers),
               "cataloged plan #{plan.iri} does not compile"
      end
    end

    test "every predecessor references a step of the same plan" do
      for plan <- AshPPlan.plans() do
        known = MapSet.new(plan.steps, & &1.iri)

        for step <- plan.steps, predecessor <- step.predecessors do
          assert MapSet.member?(known, predecessor),
                 "step #{step.iri} is preceded by #{predecessor}, which is outside its plan"
        end
      end
    end

    test "the catalog is non-empty, so the manufacture gate cannot pass vacuously" do
      assert AshPPlan.plans() != []
      assert AshPPlan.projections() != []
    end

    test "every projection declared in the ontology reaches the catalog" do
      # Every generated-catalog assertion quantifies over rows that survived the
      # SPARQL gate, so none of them can notice a row the gate dropped. Gate 010
      # requires all seven fields, so one missing field silently removes a
      # projection. This counts the declarations at the source instead.
      declared =
        @root
        |> Path.join("ontology.ttl")
        |> File.read!()
        |> then(&Regex.scan(~r/^ap:[\w-]+ a ap:Projection\b/m, &1))
        |> length()

      assert declared > 0
      assert length(AshPPlan.projections()) == declared
    end

    test "every plan and step declared in the ontology reaches the catalog" do
      ontology = @root |> Path.join("ontology.ttl") |> File.read!()

      # Mirror of gates/020_plan_steps.rq's 2026-10-04 anchor note: the R2
      # p-plan projection typed the reactor individuals `a ap:Workflow` /
      # `a ap:Task` (both rdfs:subClassOf their p-plan counterparts) and the
      # catalog enumerates them by their p-plan:isStepOfPlan edge, not by
      # direct p-plan typing. The declared count here must count the same
      # projection individuals, else the court's left side under-filters.
      declared_plans =
        Regex.scan(~r/^ap:[\w-]+ a (p-plan:Plan|ap:Workflow)\b/m, ontology) |> length()

      declared_steps =
        Regex.scan(~r/^ap:[\w-]+ a (p-plan:Step|ap:Task)\b/m, ontology) |> length()

      assert length(AshPPlan.plans()) == declared_plans
      assert AshPPlan.plans() |> Enum.flat_map(& &1.steps) |> length() == declared_steps
    end
  end

  describe "release gate" do
    test "the check alias declares the environment it needs" do
      # mix check runs mix test. Without a preferred env the alias refuses in
      # :dev and the gate passes over zero tests.
      assert AshPPlan.MixProject.cli()[:preferred_envs][:check] == :test
    end

    test "the check alias still runs both the formatter and the tests" do
      assert ["format --check-formatted", "test"] =
               Mix.Project.config()[:aliases][:check]
    end
  end

  describe "producer identities" do
    setup do
      %{
        lock: @root |> Path.join("ecosystem.lock.toml") |> File.read!(),
        ci: @root |> Path.join(".github/workflows/ci.yml") |> File.read!()
      }
    end

    test "CI pins the ggen-ecosystem digest recorded in the producer lock", %{
      lock: lock,
      ci: ci
    } do
      [_, digest] = Regex.run(~r/digest = "(sha256:[0-9a-f]{64})"/, lock)

      assert ci =~ digest,
             "CI does not qualify the ggen-ecosystem digest recorded in ecosystem.lock.toml"
    end

    test "CI pins the SHACL toolchain recorded in the producer lock", %{lock: lock, ci: ci} do
      [_, rdflib] = Regex.run(~r/rdflib = "([\d.]+)"/, lock)
      [_, pyshacl] = Regex.run(~r/pyshacl = "([\d.]+)"/, lock)

      assert ci =~ "rdflib==#{rdflib}"
      assert ci =~ "pyshacl==#{pyshacl}"
    end

    test "CI runs every gate the release gate claims", %{ci: ci} do
      for gate <- [
            "mix hex.audit",
            "./bin/conform",
            "./bin/conform-falsify",
            "mix check",
            "./bin/manufacture",
            "./bin/verify-package",
            "./bin/receipt"
          ] do
        assert ci =~ gate, "CI does not run the release gate step: #{gate}"
      end

      # The generated-diff gate must cover every manufacture output surface.
      # CI may cover a superset (e.g. `test/courts` wholesale or `priv/tla`),
      # so each ManufactureTargets dir needs a token that contains it.
      diff_line =
        ci
        |> String.split("\n")
        |> Enum.find(&String.contains?(&1, "git diff --exit-code"))

      assert diff_line, "CI does not run the generated-diff gate"

      diff_tokens = String.split(diff_line)

      for dir <- AshPPlan.ManufactureTargets.generated_dirs() do
        covered? =
          Enum.any?(
            diff_tokens,
            &(&1 == dir or String.starts_with?(dir, &1 <> "/"))
          )

        assert covered?,
               "the CI generated-diff gate does not cover the manufacture target: #{dir}"
      end
    end

    test "the manufacturer reference in mix.exs matches the producer lock" do
      lock = @root |> Path.join("ecosystem.lock.toml") |> File.read!()
      mix = @root |> Path.join("mix.exs") |> File.read!()

      # Since the hex-pin switch (26.10.2), mix.exs consumes ggen_igniter from
      # Hex with a version floor; the lock records the same floor and the sha
      # of the audited git tree the floor admits.
      [_, locked_floor] =
        Regex.run(~r/^\[ggen_igniter\]\n(?:.*\n)*?transport = "hex, floor >= ([0-9.]+)"/m, lock)

      assert mix =~ ~s({:ggen_igniter, ">= #{locked_floor}"),
             "mix.exs consumes a different ggen_igniter floor than ecosystem.lock.toml records"

      [_, locked_sha] = Regex.run(~r/^\[ggen_igniter\]\n(?:.*\n)*?sha = "([0-9a-f]{40})"/m, lock)

      assert mix =~ locked_sha or
               File.read!(Path.join(@root, "receipts/hex-pin-26.10.2.md")) =~ locked_sha,
             "the lock's audited ggen_igniter tree sha must stay recorded somewhere auditable"
    end

    test "the resolved dependency tree matches the versions the lock claims to have observed" do
      lock = @root |> Path.join("mix.lock") |> File.read!()
      ecosystem = @root |> Path.join("ecosystem.lock.toml") |> File.read!()

      for dependency <- ~w(ash reactor ash_state_machine ash_oban) do
        [_, observed] =
          Regex.run(~r/^\[#{dependency}\]\nversion_observed = "([^"]+)"/m, ecosystem)

        assert lock =~ ~s("#{dependency}": {:hex, :#{dependency}, "#{observed}"),
               "ecosystem.lock.toml observes #{dependency} #{observed}, mix.lock resolves something else"
      end
    end

    test "the lock covers the dev/test dependency changes and matches mix.lock and mix.exs" do
      ecosystem = @root |> Path.join("ecosystem.lock.toml") |> File.read!()
      lock = @root |> Path.join("mix.lock") |> File.read!()
      mix = @root |> Path.join("mix.exs") |> File.read!()

      for dependency <- ~w(bb_reactor bandit plug stream_data opentelemetry_api) do
        [_, observed] = Regex.run(~r/^#{dependency} = "([^"]+)"/m, ecosystem)

        assert lock =~ ~s("#{dependency}": {:hex, :#{dependency}, "#{observed}"),
               "ecosystem.lock.toml records #{dependency} #{observed}, mix.lock resolves something else"
      end

      [_, ex4pm_version] = Regex.run(~r/^ex4pm = "([0-9.]+)"/m, ecosystem)
      ex4pm_dep = Enum.find(Mix.Project.config()[:deps], &(elem(&1, 0) == :ex4pm))
      assert ex4pm_dep, "mix.exs does not declare ex4pm"

      assert :ok == ash_ex4pm_floor_verdict(ex4pm_dep, ex4pm_version, @root),
             "mix.exs ex4pm declaration does not admit the lock version #{ex4pm_version}"

      # ash_ex4pm and ex4pm are sibling path deps unlocked from mix.lock in 4d82c5a
      # (SWAP_TO_HEX_ON_RELEASE). Either transport must admit the floor the
      # producer lock records; the comparison is against the real declaration.
      [_, ash_ex4pm_floor] =
        Regex.run(~r/^ash_ex4pm_floor = "([0-9.]+)"/m, ecosystem)

      ash_ex4pm_dep = Enum.find(Mix.Project.config()[:deps], &(elem(&1, 0) == :ash_ex4pm))

      assert ash_ex4pm_dep, "mix.exs does not declare ash_ex4pm"

      assert :ok == ash_ex4pm_floor_verdict(ash_ex4pm_dep, ash_ex4pm_floor, @root),
             "mix.exs ash_ex4pm declaration does not admit the lock floor #{ash_ex4pm_floor}"

      refute lock =~ ~s("ex4pm": {:hex,)
      refute lock =~ ~s("ash_ex4pm": {:hex,)

      # gettext and websock_adapter carry two of the three permitted overrides:
      # both are required by the vendored petal_framework and are pinned to the
      # lock's existing versions (see the mix.exs dep comments). The third is
      # ex4pm, a dev/test path dep (../ex4pm) kept until Ex4pm.OCEL.Writer ships
      # in Hex ex4pm (SWAP_TO_HEX_ON_RELEASE in mix.exs). Any override beyond
      # these two is a contract violation.
      # A census must count code, not prose: strip Elixir comments (`#` to
      # end of line, outside string and sigil literals) before counting, so
      # the mix.exs comment announcing the future override drop is not
      # counted as a fourth override.
      override_lines =
        mix
        |> String.split("\n")
        |> Enum.map(&strip_elixir_comment/1)
        |> Enum.filter(&String.contains?(&1, "override: true"))

      assert length(override_lines) == 3,
             "mix.exs declares #{length(override_lines)} overrides; exactly the two documented petal_framework overrides plus the ex4pm path override are permitted"

      for line <- override_lines do
        assert line =~ ~r/\{:gettext, "\~> 1\.0", override: true/ or
                 line =~ ~r/\{:websock_adapter, "\~> 0\.6", override: true/ or
                 line =~
                   ~r/\{:ex4pm, path: "\.\.\/ex4pm", only: \[:dev, :test\], override: true\}/,
               "unexpected override in mix.exs: #{line}"
      end

      # Since the petal dep-strategy switch (ECO-PETAL-DEP-STRATEGY), the Petal
      # UI kit is consumed from Hex as petal_components; the former
      # test/petal_framework clone is deleted and undepended (comments only —
      # the assertions below pin the same contract as before).
      assert mix =~ ~s({:petal_components, "~> 2.8", only: [:dev, :test]})
      refute mix =~ "petal_framework, path:"
      refute mix =~ ~s(path: "test/petal_framework")

      # Path dependencies are dev/test only: vendored reactor_process and the
      # test-only pm4exunit conformance suite are the permitted path deps.
      assert mix =~ ~s({:reactor_process, path: "vendor/reactor_process", only: [:dev, :test]})
      assert mix =~ ~s({:pm4exunit, path: "../pm4exunit", only: :test})
      assert mix =~ ~s({:ex4pm, path: "../ex4pm", only: [:dev, :test], override: true})

      path_deps =
        for dep <- Mix.Project.config()[:deps],
            is_list(List.last(Tuple.to_list(dep))),
            Keyword.has_key?(List.last(Tuple.to_list(dep)), :path),
            do: elem(dep, 0)

      assert Enum.sort(path_deps) == [:ash_ex4pm, :ex4pm, :pm4exunit, :reactor_process],
             "path dependencies drifted from the permitted dev/test set: #{inspect(path_deps)}"

      # stream_data arrives through ash, so mix.exs must not declare it.
      refute mix =~ ":stream_data"
    end

    test "the ash_ex4pm floor verdict refuses declarations that do not admit the floor" do
      tmp = Path.join(System.tmp_dir!(), "ash_ex4pm_floor_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      on_exit(fn -> File.rm_rf!(tmp) end)
      File.write!(Path.join(tmp, "mix.exs"), ~s(  @version "26.10.17"\n))

      assert :ok == ash_ex4pm_floor_verdict({:ash_ex4pm, ">= 26.11.10"}, "26.11.10", tmp)

      assert :ok ==
               ash_ex4pm_floor_verdict({:ash_ex4pm, ">= 26.11.10", only: :test}, "26.11.10", tmp)

      assert {:refused, :hex_requirement_excludes_floor} ==
               ash_ex4pm_floor_verdict({:ash_ex4pm, "~> 26.10.0"}, "26.11.10", tmp)

      assert {:refused, :path_version_below_floor} ==
               ash_ex4pm_floor_verdict({:ash_ex4pm, path: tmp}, "26.11.10", tmp)

      assert :ok == ash_ex4pm_floor_verdict({:ash_ex4pm, path: tmp}, "26.10.17", tmp)

      assert {:refused, :path_mix_exs_missing} ==
               ash_ex4pm_floor_verdict(
                 {:ash_ex4pm, path: Path.join(tmp, "absent")},
                 "26.10.17",
                 tmp
               )
    end

    test "lock standing is truthfully stated with a stale_reason for every unobserved claim" do
      ecosystem = @root |> Path.join("ecosystem.lock.toml") |> File.read!()

      for section <- ~w(ggen_ecosystem durable_engine dev_test_dependencies) do
        [_, body] = Regex.run(~r/^\[#{section}\]\n((?:.+\n)*)/m, ecosystem)
        # The lock must state a standing (UNKNOWN *or* OBSERVED via a direct registry/API
        # observation receipt) and must carry a stale_reason for every claim not yet
        # witnessed by an exact-head CI run.
        assert body =~ ~r/standing = "(UNKNOWN|OBSERVED)"/,
               "#{section} standing is not a truthful value"

        assert body =~ ~r/stale_reason = ".+"/, "#{section} lacks a stale_reason"
      end
    end

    test "the declared ash requirement excludes versions below the advisory floor" do
      ecosystem = @root |> Path.join("ecosystem.lock.toml") |> File.read!()
      [_, floor] = Regex.run(~r/^\[ash\]\n(?:.*\n)*?version_floor = "([^"]+)"/m, ecosystem)

      {_, requirement} =
        Enum.find(
          Mix.Project.config()[:deps],
          &match?({:ash, requirement} when is_binary(requirement), &1)
        )

      requirement = Version.parse_requirement!(requirement)
      [major, minor, patch] = floor |> String.split(".") |> Enum.map(&String.to_integer/1)
      # Predecessor of the floor; a zero patch borrows from the minor (3.38.0 -> 3.37.999).
      below_floor =
        if patch > 0,
          do: Version.parse!("#{major}.#{minor}.#{patch - 1}"),
          else: Version.parse!("#{major}.#{minor - 1}.999")

      assert Version.match?(Version.parse!(floor), requirement)

      refute Version.match?(below_floor, requirement),
             "mix.exs admits ash #{below_floor}, below the advisory floor #{floor}"
    end

    test "the manufacture and conformance entrypoints are executable" do
      for script <-
            ~w(bin/manufacture bin/conform bin/conform-falsify bin/receipt bin/verify-package bin/gate bin/observe-ontology) do
        path = Path.join(@root, script)

        assert File.exists?(path), "#{script} is missing"
        assert {:ok, %File.Stat{mode: mode}} = File.stat(path)
        assert Bitwise.band(mode, 0o111) != 0, "#{script} is not executable"
      end
    end
  end

  describe "CI hardening" do
    setup do
      %{
        ci: @root |> Path.join(".github/workflows/ci.yml") |> File.read!(),
        mix: @root |> Path.join("mix.exs") |> File.read!()
      }
    end

    test "every third-party action is pinned to a full commit SHA", %{ci: ci} do
      uses = Regex.scan(~r/^\s*-?\s*uses:\s*(\S+)/m, ci)
      assert uses != []

      for [_, spec] <- uses do
        assert spec =~ ~r/^[\w.-]+\/[\w.-]+@[0-9a-f]{40}$/,
               "#{spec} is not pinned to a 40-hex commit SHA; a moved tag could change what CI runs"
      end
    end

    test "every job is time-bounded", %{ci: ci} do
      jobs =
        ci
        |> String.split(~r/^jobs:\n/m)
        |> List.last()
        |> then(&Regex.scan(~r/^  [\w-]+:\n/m, &1))

      assert length(jobs) >= 4
      assert length(Regex.scan(~r/^    timeout-minutes: \d+$/m, ci)) == length(jobs)
    end

    test "CI never widens the default read-only token", %{ci: ci} do
      assert ci =~ ~r/^permissions:\n  contents: read$/m
      refute ci =~ ~r/^\s+(contents|id-token|packages|pull-requests): write/m
    end

    test "a single aggregate job joins every gate and refuses on any non-success", %{ci: ci} do
      assert ci =~ "release-gate:"
      assert ci =~ "needs: [semantic, conformance, elixir]"
      # Without `always()` a failed dependency would skip the aggregate, and a
      # skipped required check reads as passing in branch protection.
      assert ci =~ ~r/release-gate:\n\s+name: release-gate\n\s+if: \$\{\{ always\(\) \}\}/
    end

    test "the Elixir version declared in mix.exs is tested at its floor", %{ci: ci, mix: mix} do
      [_, floor] = Regex.run(~r/elixir: "~> (\d+\.\d+)"/, mix)

      assert ci =~ ~r/elixir: '#{Regex.escape(floor)}\.\d+'/,
             "CI does not run the Elixir floor #{floor} that mix.exs declares"
    end

    test "CI refuses a stale or unused lock and audits dependencies", %{ci: ci} do
      assert ci =~ "mix deps.get --check-locked"
      assert ci =~ "mix deps.unlock --check-unused"
      assert ci =~ "mix hex.audit"
    end

    test "advisories are also swept on a schedule, not only on pull requests", %{ci: ci} do
      assert ci =~ ~r/^  schedule:\n    - cron: /m
    end

    test "Dependabot covers both dependency ecosystems the CI consumes" do
      dependabot = @root |> Path.join(".github/dependabot.yml") |> File.read!()

      assert dependabot =~ "package-ecosystem: mix"
      assert dependabot =~ "package-ecosystem: github-actions"
    end

    test "the ontology parse runs a reviewed script, not inline YAML python", %{ci: ci} do
      assert ci =~ "bin/observe-ontology"
      refute ci =~ "python3 -c"
    end
  end

  describe "semantic authority" do
    test "pack ontologies are real files stamped with provenance, matching the root source" do
      for pack_dir <- ["ash-pplan-pack", "ash-pplan-workflow-pack"] do
        pack_ontology = Path.join([@root, "priv/ggen", pack_dir, "ontology.ttl"])

        # The pack-digest court (ggen_igniter >= 26.10.1) refuses symlinks that
        # escape the pack root, so the copy convention is a real file + header.
        assert {:error, _} = File.read_link(pack_ontology)
        content = File.read!(pack_ontology)

        assert content =~
                 "GENERATED-PROVENANCE: real-file copy of the canonical repo-root ontology.ttl"

        header_lines = 4
        body = content |> String.split("\n") |> Enum.drop(header_lines) |> Enum.join("\n")

        assert body == File.read!(Path.join(@root, "ontology.ttl"))
      end
    end

    test "generated sources declare themselves generated" do
      for %{out: out} <- AshPPlan.ManufactureTargets.targets() do
        path = Path.join(@root, out)

        assert File.exists?(path),
               "manufacture target #{out} does not exist on disk"

        assert File.read!(path) =~ "GENERATED by ggen_igniter",
               "manufacture target #{out} does not carry the ggen_igniter generated marker"
      end
    end
  end

  # Compares a mix.exs dep declaration against the lock floor. A hex
  # requirement must admit the floor; a path dep must carry a version >= floor
  # in its own mix.exs (@version or version: literal).
  defp ash_ex4pm_floor_verdict(dep, floor, root) do
    opts = if is_list(List.last(Tuple.to_list(dep))), do: List.last(Tuple.to_list(dep)), else: []

    case {Keyword.get(opts, :path), dep} do
      {nil, {_name, requirement}} when is_binary(requirement) ->
        hex_verdict(requirement, floor)

      {nil, {_name, requirement, _opts}} when is_binary(requirement) ->
        hex_verdict(requirement, floor)

      {path, _} when is_binary(path) ->
        mix_exs = path |> Path.expand(root) |> Path.join("mix.exs")

        with {:ok, source} <- File.read(mix_exs),
             [_, found] <- Regex.run(~r/version:? "([0-9.]+)"/, source) do
          if Version.compare(found, floor) == :lt,
            do: {:refused, :path_version_below_floor},
            else: :ok
        else
          {:error, _} -> {:refused, :path_mix_exs_missing}
          _ -> {:refused, :path_version_unreadable}
        end

      _ ->
        {:refused, :undeclared_transport}
    end
  end

  defp hex_verdict(requirement, floor) do
    if Version.match?(floor, requirement),
      do: :ok,
      else: {:refused, :hex_requirement_excludes_floor}
  end

  # A census over source must count code, not prose. Strips an Elixir
  # `#`-comment (to end of line) from one line while honouring double-quoted
  # strings (with backslash escapes) and the sigil forms mix.exs uses
  # (~r{...}, ~r'...', ~w(...)), so a `#` inside a literal is not read as a
  # comment marker. Written for the mix.exs override census; not a general
  # Elixir lexer (no heredocs, no char literals like ?#).
  defp strip_elixir_comment(line) do
    line
    |> String.graphemes()
    |> strip_comment_graphemes([], :code)
    |> IO.iodata_to_binary()
  end

  defp strip_comment_graphemes([], acc, _state), do: acc

  defp strip_comment_graphemes(["#" | _rest], acc, :code), do: acc

  defp strip_comment_graphemes(["~", letter, delim | rest], acc, :code)
       when letter in ?a..?z or letter in ?A..?Z do
    close =
      case delim do
        "{" -> "}"
        "[" -> "]"
        "(" -> ")"
        "<" -> ">"
        other -> other
      end

    strip_comment_graphemes(rest, [acc, "~", letter, delim], {:sigil, delim, close, 0})
  end

  defp strip_comment_graphemes(["\"" | rest], acc, :code),
    do: strip_comment_graphemes(rest, [acc, "\""], {:string})

  defp strip_comment_graphemes([ch | rest], acc, :code),
    do: strip_comment_graphemes(rest, [acc, ch], :code)

  defp strip_comment_graphemes(["\\", next | rest], acc, {:string}),
    do: strip_comment_graphemes(rest, [acc, "\\", next], {:string})

  defp strip_comment_graphemes(["\"" | rest], acc, {:string}),
    do: strip_comment_graphemes(rest, [acc, "\""], :code)

  defp strip_comment_graphemes([ch | rest], acc, {:string}),
    do: strip_comment_graphemes(rest, [acc, ch], {:string})

  defp strip_comment_graphemes([ch | rest], acc, {:sigil, open, close, depth})
       when ch == open and open != close,
       do: strip_comment_graphemes(rest, [acc, ch], {:sigil, open, close, depth + 1})

  defp strip_comment_graphemes([ch | rest], acc, {:sigil, _open, close, depth})
       when ch == close and depth == 0,
       do: strip_comment_graphemes(rest, [acc, ch], :code)

  defp strip_comment_graphemes([ch | rest], acc, {:sigil, open, close, depth})
       when ch == close,
       do: strip_comment_graphemes(rest, [acc, ch], {:sigil, open, close, depth - 1})

  defp strip_comment_graphemes([ch | rest], acc, {:sigil, open, close, depth}),
    do: strip_comment_graphemes(rest, [acc, ch], {:sigil, open, close, depth})

  defmodule PassThrough do
    use Reactor.Step

    @impl true
    def run(_arguments, context, _options), do: {:ok, context.ash_pplan.step_iri}
  end
end
