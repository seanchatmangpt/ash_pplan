defmodule AshPPlan.MixProject do
  use Mix.Project

  @version "26.12.1"
  @source_url "https://github.com/seanchatmangpt/ash_pplan"

  def project do
    [
      app: :ash_pplan,
      version: @version,
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      test_ignore_filters: [
        # fixture .exs files that are not *_test.exs.
        ~r{^test/durable/lane_b_fixture\.exs$},
        ~r{^test/standing/standing_fixtures\.exs$}
      ],
      deps: deps(),
      docs: docs(),
      aliases: aliases(),
      package: package(),
      description: "P-PLAN/PROV-O control plane over Ash, AshStateMachine, Reactor and AshOban",
      source_url: @source_url,
      homepage_url: @source_url
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto]]
  end

  # The check alias runs mix test, so it must declare its own CLI environment.
  # Without this the alias refuses in :dev and the release gate's central step
  # exits without running a single test.
  def cli do
    [preferred_envs: [check: :test]]
  end

  defp fmam_popcorn?, do: System.get_env("FMAM_POPCORN") == "1"

  defp elixirc_paths(env) do
    cond do
      fmam_popcorn?() ->
        (["lib/ash_pplan.ex"] ++ Path.wildcard("lib/ash_pplan/**/*.ex"))
        |> Enum.reject(&popcorn_excluded?/1)

      env == :test ->
        lib_paths() ++ ["test/support"]

      env == :prod ->
        ["lib/ash_pplan", "lib/ash_pplan.ex"]

      true ->
        lib_paths()
    end
  end

  defp popcorn_excluded?(path) do
    String.starts_with?(path, "lib/ash_pplan/chicago/") or
      path in [
        "lib/ash_pplan/oban.ex",
        "lib/ash_pplan/reactor/adapters/reactor_req.ex",
        "lib/ash_pplan/reactor/adapters/reactor_file.ex",
        "lib/ash_pplan/reactor/durable/store/wal.ex",
        "lib/ash_pplan/reactor/durable/store/dets.ex",
        "lib/ash_pplan/process_evidence/ash_ex4pm.ex",
        "lib/ash_pplan/process_evidence/ex4pm.ex",
        "lib/ash_pplan/cgap_bridge.ex",
        "lib/ash_pplan/release_receipt.ex"
      ]
  end

  # `lib/mix` (ash_pplan.gen.workflow) does `use Igniter.Mix.Task`; igniter is dev/test-only,
  # so a path consumer (fnox platform, v26.11.16 OI-01) or `:prod` package build has no
  # Igniter and must not compile `lib/mix`. In `:dev`/`:test`, check `deps/igniter` on disk
  # as well as `Code.ensure_loaded?/1` because `mix.exs` evaluates before `deps.loadpaths`.
  defp lib_paths do
    deps_dir = System.get_env("MIX_DEPS_PATH") || Path.join(__DIR__, "deps")

    if Code.ensure_loaded?(Igniter.Mix.Task) or File.dir?(Path.join(deps_dir, "igniter")),
      do: ["lib"],
      else: ["lib/ash_pplan", "lib/ash_pplan.ex"]
  end

  def docs do
    [
      source_url: @source_url,
      source_ref: "v#{@version}",
      main: "readme",
      extras: extras(),
      groups_for_extras: [
        Tutorials: ~r'docs/diataxis/tutorials',
        "How-To Guides": ~r'docs/diataxis/how-to',
        Reference: ~r'docs/diataxis/reference',
        Explanations: ~r'docs/diataxis/explanation',
        "About AshPPlan": ["CHANGELOG.md", "LICENSE"]
      ]
    ]
  end

  # Extras in reading order (mirrors ash_affidavit/ash_graphlaw). Single files are
  # filtered through File.exists?/1 so `mix docs` never fails on an absent optional
  # page; directories use Path.wildcard/1 so a new page under docs/diataxis/ is
  # picked up without editing this file.
  defp extras do
    existing([{"README.md", title: "Home"}]) ++
      [{"docs/diataxis/README.md", title: "Documentation Map", filename: "diataxis_map"}] ++
      Path.wildcard("docs/diataxis/tutorials/*.md") ++
      Path.wildcard("docs/diataxis/how-to/*.md") ++
      Path.wildcard("docs/diataxis/reference/*.md") ++
      Path.wildcard("docs/diataxis/explanation/*.md") ++
      existing(["CHANGELOG.md", "LICENSE"])
  end

  defp existing(files) do
    Enum.filter(files, fn
      {path, _} -> File.exists?(path)
      path when is_binary(path) -> File.exists?(path)
    end)
  end

  defp deps do
    if fmam_popcorn?() do
      [
        {:ash, "~> 3.0 and >= 3.38.0"},
        {:db_connection, "~> 2.0 and >= 2.10.3"},
        {:reactor, "~> 1.0"},
        {:ash_state_machine, "~> 0.2.13"},
        {:spark, "~> 2.7"},
        {:jason, "~> 1.4"}
      ]
    else
      full_deps()
    end
  end

  defp full_deps do
    [
      {:ash, "~> 3.0 and >= 3.38.0"},
      {:db_connection, "~> 2.0 and >= 2.10.3"},
      {:reactor, "~> 1.0"},
      {:reactor_req, "~> 0.1"},
      {:reactor_file, "~> 0.18"},
      {:bb_reactor, "~> 0.2", only: [:dev, :test]},
      {:bandit, "~> 1.5", only: [:dev, :test]},
      {:plug, "~> 1.16", only: [:dev, :test]},
      {:opentelemetry_api, "~> 1.4", optional: true},
      # vendored: upstream 0.5.0 pins `reactor == 1.0.6`; relaxed to `~> 1.0` (see vendor/README.md)
      {:reactor_process, path: "vendor/reactor_process", only: [:dev, :test]},
      {:ash_state_machine, "~> 0.2.13"},
      {:ash_oban, "~> 0.9"},
      # AshPPlan.Compiler applies Reactor's own behaviour check when admitting a
      # step implementation, so spark is a direct call, not a transitive.
      {:spark, "~> 2.7"},
      # ash_ex4pm from Hex; ex4pm from the sibling path (../ex4pm) with an
      # override so it wins over the Hex ex4pm that ash_ex4pm requires.
      # SWAP_TO_HEX_ON_RELEASE: Ex4pm.OCEL.Writer not in Hex ex4pm; path until release;
      # drop override: true with the path
      {:ex4pm, path: "../ex4pm", only: [:dev, :test], override: true},
      # SWAP_TO_HEX_ON_RELEASE: {:ash_ex4pm, ">= 26.11.10", only: [:dev, :test]}
      # Local path until 26.11.10 is published to Hex (Hex latest is 26.10.17).
      # CI checks out seanchatmangpt/ash_ex4pm at the ref in ecosystem.lock.toml
      # (ash_ex4pm_ref); the lock and ci.yml agree on that pin.
      {:ash_ex4pm, path: "../ash_ex4pm", only: [:dev, :test]},
      # Ash policies need a SAT solver; lib/ash_pplan/vsm/* uses Ash.Policy.Authorizer
      # in :dev/:prod as well as :test, so simple_sat cannot be test-only.
      {:simple_sat, "~> 0.1"},
      # Process-conformance assertions over the traces ash_pplan emits (test/pm4exunit/).
      # SWAP_TO_HEX_ON_RELEASE: {:pm4exunit, "~> 26.11", only: :test}
      {:pm4exunit, path: "../pm4exunit", only: :test},
      # ggen_igniter from Hex. The to:-substitution fix (per-row path rendering) lives
      # in the 26.9.31-class; the previous pin was a git ref to v26.9.31 (identical tree
      # to hex 26.9.31), so the hex pin admits it and anything newer with the fix.
      {:ggen_igniter, ">= 26.9.31", only: [:dev, :test], runtime: false},
      # Marketplace-sim LiveView court (test/marketplace_sim/web/): Phoenix
      # LiveView rendered through Phoenix.LiveViewTest. These are already
      # transitive (ash_admin/ash_phoenix pull phoenix_live_view ~> 1.0), so
      # the constraints are declared test-only and lock-stable. bandit (above)
      # serves the test endpoint's adapter.
      {:phoenix, "~> 1.7", only: [:dev, :test]},
      # Petal UI kit: ash_pplan imports only PetalComponents.* (badges/cards/
      # tables) — published on Hex; badges/cards render the marketplace-sim
      # explorer and the fleet dashboard. The former test/petal_framework clone
      # was deleted (commit 9de1277, 2026-11-07 session); Petal is Hex-only.
      {:petal_components, "~> 2.8", only: [:dev, :test]},
      # Phoenix.LiveViewTest element/DOM helpers need an HTML parser.
      {:lazy_html, "~> 0.1", only: [:dev, :test]},
      # petal_components pins gettext ~> 0.26 while cinder (via ash_admin) pins
      # ~> 1.0 — override to the lock's 1.x (transitive requirer: petal_components ~> 2.8); petal_components uses the stable
      # dgettext surface, which 1.x keeps.
      {:gettext, "~> 1.0", override: true, only: [:dev, :test]},
      # petal_components pins websock_adapter ~> 0.5.7 while phoenix (via bandit)
      # is on 0.6 (transitive requirer: petal_components ~> 2.8) — override to the lock's 0.6 line; the adapter API surface
      # petal_components touches is stable across 0.5/0.6.
      {:websock_adapter, "~> 0.6", override: true, only: [:dev, :test]},
      {:phoenix_live_view, "~> 1.0", only: [:dev, :test]},
      # jason is already a prod requirement of ash — a scoped entry is rejected
      # by the resolver, so it is declared unscoped to keep the court explicit.
      {:jason, "~> 1.4"},
      {:ex_doc, ">= 0.0.0", only: :dev, runtime: false}
    ]
  end

  defp aliases do
    [
      check: ["format --check-formatted", "test"],
      # Spark extension toolchain (docs + formatter), matching ash_state_machine:
      # both first-party extensions register through the same spark.* tasks.
      "spark.formatter": "spark.formatter --extensions AshPPlan.Dsl.PPlan,AshPPlan.Workflow.Dsl",
      "spark.cheat_sheets":
        "spark.cheat_sheets --extensions AshPPlan.Dsl.PPlan,AshPPlan.Workflow.Dsl",
      "spark.cheat_sheets_in_search":
        "spark.cheat_sheets_in_search --extensions AshPPlan.Dsl.PPlan,AshPPlan.Workflow.Dsl",
      "spark.replace_doc_links": "spark.replace_doc_links"
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      # lib/mix/tasks/ash_pplan.gen.workflow.ex `use Igniter.Mix.Task`; igniter is
      # a dev/test-only dep, so shipping the task in the hex package would make it
      # uncompilable for consumers. `lib/mix` is stripped here; the task stays
      # functional in-repo.
      files: package_files()
    ]
  end

  # `lib/mix` is stripped from the hex package: lib/mix/tasks/ash_pplan.gen.workflow.ex
  # does `use Igniter.Mix.Task` and igniter is a dev/test-only dep, so shipping the
  # task would make the package uncompilable for consumers. The task stays functional
  # in-repo. Hex has no `exclude` for `files:`, so the subtraction is done here.
  defp package_files do
    base =
      ~w(config lib priv bin ontology.ttl ontology planning docs ecosystem.lock.toml mix.exs README.md LICENSE CHANGELOG.md .formatter.exs)

    base
    |> Enum.flat_map(fn
      "lib" ->
        # NOTE: the bare "lib" directory entry must NOT be included — hex copies
        # directory entries recursively, which would drag lib/mix back in.
        # Directory entries anywhere in the list are fatal: hex recurses them
        # WHOLESALE, ignoring these Enum.rejects (witnessed: "lib/ash_pplan"
        # dragged playground/ back in; "priv/ggen" dragged macOS ._ AppleDouble
        # files in). So no directory entries may survive under lib/priv.
        Path.wildcard("lib/**")
        |> Enum.reject(fn path ->
          File.dir?(path) or
            path == "lib/mix" or String.starts_with?(path, "lib/mix/") or
            path == "lib/ash_pplan/playground" or
            String.starts_with?(path, "lib/ash_pplan/playground/")
        end)

      "priv" ->
        Path.wildcard("priv/**")
        |> Enum.reject(fn path ->
          File.dir?(path) or String.starts_with?(path, "priv/courts")
        end)

      "bin" ->
        Path.wildcard("bin/*")
        |> Enum.reject(fn path ->
          String.contains?(path, "airbus") or
            String.contains?(path, "playground") or
            String.ends_with?(path, ".py") or
            String.contains?(path, "__pycache__")
        end)

      "docs" ->
        Path.wildcard("docs/**")
        |> Enum.reject(fn path ->
          File.dir?(path) or
            String.starts_with?(path, "docs/sjira") or
            String.starts_with?(path, "docs/jira") or
            String.starts_with?(path, "docs/archive") or
            String.starts_with?(path, "docs/case-studies/receipts")
        end)

      "planning" ->
        Path.wildcard("planning/**")
        |> Enum.reject(fn path ->
          File.dir?(path) or
            path == "planning/archive" or
            String.starts_with?(path, "planning/archive/")
        end)

      other ->
        [other]
    end)
    |> Enum.uniq()
  end
end
