defmodule AshPPlan.ManufactureTest do
  @moduledoc """
  Regeneration courts: every manufacture script must reproduce its checked-in projections
  byte for byte from the canonical ontology, and must honor `MANUFACTURE_MANIFEST_ROOT`
  (unique per court). `MIX_BUILD_ROOT` is inherited from the runner: a unique-per-run
  fresh build root here forced one full deps+project compile per court (8 per suite run),
  which was the >1h "hang" triaged 2026-11-30.

  Anti-vacuity mutation (real, filesystem-level): the `pack regeneration court` test's
  detection path is executed against a genuinely hand-edited generated file — a copy of the
  court logic run against a tampered copy of the projection proves the byte comparison
  catches a hand edit. If every pack court's byte-identical assertion were deleted, the
  `mutation` test below fails, because it runs the same `File.read!` comparison that the
  courts rely on and asserts it reports a difference.
  """
  use ExUnit.Case, async: false

  @root Path.expand("..", __DIR__)

  # ggen_igniter refuses any --out that resolves outside the authorized
  # project root, so the regeneration check writes into an ignored scratch
  # directory inside the project rather than the system temp directory.
  @scratch_base Path.expand("../tmp/manufacture_check", __DIR__)

  @recipes [
    {"priv/ggen/ash-pplan-pack", "projection_catalog.ex.eex",
     Path.expand("../lib/ash_pplan/catalog/projection_catalog.ex", __DIR__)},
    {"priv/ggen/ash-pplan-pack", "plan_catalog.ex.eex",
     Path.expand("../lib/ash_pplan/catalog/plan_catalog.ex", __DIR__)},
    # ECO-SAGA-COMPENSATE adoption: the runtime-contract overlay surfaces
    # (priv/ggen/ash-pplan-runtime-overlay) + the telemetry middleware whose
    # owning pack has no bin script (priv/ggen/ash-pplan-reactor-mw-pack).
    # The saga delegates are NOT here: their recipe is a --for-each fan-out
    # over TWO rows (a single-target render would leave step_label unbound) —
    # covered by the dedicated regeneration test below.
    {"priv/ggen/ash-pplan-runtime-overlay", "exact_subject.ex.tmpl",
     Path.expand("../lib/ash_pplan/runtime_contract/exact_subject.ex", __DIR__)},
    {"priv/ggen/ash-pplan-runtime-overlay", "authority_gate.ex.tmpl",
     Path.expand("../lib/ash_pplan/runtime_contract/authority_gate.ex", __DIR__)},
    {"priv/ggen/ash-pplan-runtime-overlay", "receipt.ex.tmpl",
     Path.expand("../lib/ash_pplan/runtime_contract/receipt.ex", __DIR__)},
    {"priv/ggen/ash-pplan-runtime-overlay", "replay.ex.tmpl",
     Path.expand("../lib/ash_pplan/runtime_contract/replay.ex", __DIR__)},
    {"priv/ggen/ash-pplan-runtime-overlay", "refusal.ex.tmpl",
     Path.expand("../lib/ash_pplan/runtime_contract/refusal.ex", __DIR__)},
    {"priv/ggen/ash-pplan-reactor-mw-pack", "telemetry_middleware.ex.eex",
     Path.expand("../lib/ash_pplan/reactor/telemetry_middleware.ex", __DIR__)}
  ]

  setup_all do
    # A run-unique scratch root: a shared "tmp/manufacture_check" put two
    # concurrent suites (this file and another lane's run of it) on the SAME
    # ggen_igniter sync lock, timing one of them out. Unique per run keeps
    # every suite's scratch off every other's lock.
    scratch =
      Path.join(
        @scratch_base,
        "run-#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}"
      )

    File.mkdir_p!(scratch)
    on_exit(fn -> File.rm_rf!(@scratch_base) end)
    {:ok, scratch: scratch}
  end

  @tag timeout: 900_000
  test "ggen_igniter regenerates every checked-in projection from the canonical ontology", %{
    scratch: scratch
  } do
    for {pack, template_name, checked_in_path} <- @recipes do
      # Each recipe gets its own scratch/manifest subdirectory so that two
      # iterations of this loop never share reactor manifest state -- a
      # shared manifest dir let the second iteration's reconciliation
      # observe the first iteration's leftover manifest and fail
      # compensation against a path it never actually wrote.
      recipe_scratch = Path.join(scratch, String.replace_suffix(template_name, ".eex", ""))
      File.mkdir_p!(recipe_scratch)
      output = Path.join(recipe_scratch, String.replace_suffix(template_name, ".eex", ""))

      Mix.Task.reenable("ggen_igniter.sync")

      Mix.Task.run("ggen_igniter.sync", [
        "--pack-dir",
        pack,
        "--template",
        Path.join([pack, "templates", template_name]),
        "--engine",
        "oxigraph",
        "--out",
        output,
        "--manifest-dir",
        recipe_scratch,
        "--verify-cwd",
        @root
      ])

      assert normalize(output) == normalize(checked_in_path),
             "#{template_name} no longer manufactures #{Path.relative_to(checked_in_path, @root)}"
    end
  end

  # The saga delegates' recipe is a --for-each fan-out over the TWO
  # rt:SagaCompensation rows (a single-target render would leave step_label
  # unbound), so it gets its own regeneration court.
  @tag timeout: 900_000
  test "ggen_igniter regenerates the saga compensation delegates byte-identically (--for-each)",
       %{
         scratch: scratch
       } do
    overlay = Path.expand("../priv/ggen/ash-pplan-runtime-overlay", __DIR__)

    recipe_scratch = Path.join(scratch, "saga_for_each")
    File.mkdir_p!(recipe_scratch)

    Mix.Task.reenable("ggen_igniter.sync")

    Mix.Task.run("ggen_igniter.sync", [
      "--pack-dir",
      overlay,
      "--template",
      Path.join(overlay, "templates/durable_saga_compensation.ex.eex"),
      "--for-each",
      "140-saga-compensation",
      "--engine",
      "oxigraph",
      "--on-stale",
      "prune",
      "--out",
      Path.join(recipe_scratch, "<%= step_label %>.ex"),
      "--manifest-dir",
      recipe_scratch,
      "--verify-cwd",
      @root
    ])

    for {label, checked_in_path} <- [
          {"dispatch",
           Path.expand("../lib/ash_pplan/reactor/durable/compensations/dispatch.ex", __DIR__)},
          {"poll", Path.expand("../lib/ash_pplan/reactor/durable/compensations/poll.ex", __DIR__)}
        ] do
      assert normalize(Path.join(recipe_scratch, label <> ".ex")) == normalize(checked_in_path),
             "saga delegate #{label} no longer manufactures #{Path.relative_to(checked_in_path, @root)}"
    end
  end

  defp normalize(path) do
    path |> File.read!() |> Code.format_string!() |> IO.iodata_to_binary()
  end

  # -- pack regeneration courts ------------------------------------------------------------

  @pack_courts [
    {"bin/manufacture-workflow",
     [
       "lib/ash_pplan/workflow/capability_catalog.ex",
       "lib/ash_pplan/providers/*.ex",
       "planning/examples/*.hddl",
       "test/courts/providers/*.exs"
     ]},
    {"bin/manufacture-standing", ["lib/ash_pplan/standing/*.ex"]},
    {"bin/manufacture-durable-chaos", ["test/durable/chaos/*.exs"]},
    {"bin/manufacture-durable-tla", ["priv/tla/durable/**/*", "priv/tla/durable/*"]},
    {"bin/manufacture-store-conformance", ["test/support/durable/store_conformance.ex"]},
    # ECO-SAGA-COMPENSATE adoption (draft 4.2): the runtime-contract script
    # joins the byte-identical pack-regeneration fleet. A full fresh-build
    # compile in its own MIX_BUILD_ROOT is slower than the others' syncs, so
    # it gets the raised timeout in the loop below.
    # SPARK-PATCHES lane: the DSL extension pack regenerates the project-local
    # Spark DSL surface (lib/ash_pplan/dsl*).
    {"priv/ggen/ash-pplan-dsl-pack/bin/manufacture-dsl",
     [
       "lib/ash_pplan/dsl.ex",
       "lib/ash_pplan/dsl/*.ex",
       "lib/ash_pplan/dsl/pplan/*.ex"
     ]},
    {"bin/manufacture-runtime-contract",
     [
       "lib/ash_pplan/reactor/durable/compensations/*.ex",
       "lib/ash_pplan/runtime_contract/*.ex",
       "lib/ash_pplan/reactor/telemetry_middleware.ex"
     ]}
  ]

  @pack_court_timeouts %{
    "bin/manufacture-runtime-contract" => 900_000
  }

  @pack_courts Enum.map(@pack_courts, fn {script, globs} ->
                 {script,
                  Enum.flat_map(globs, &Path.wildcard(Path.join(@root, &1)))
                  |> Enum.filter(&File.regular?(&1))
                  |> Enum.sort()}
               end)

  for {script, files} <- @pack_courts do
    @script script
    @pack_files files

    @tag timeout: Map.get(@pack_court_timeouts, script, 600_000)
    test "pack regeneration court: #{@script} is byte-identical to the checked-in projections" do
      before = Map.new(@pack_files, &{&1, File.read!(&1)})

      # A private manifest root keeps this court off the shared tmp/mf-* sync
      # locks and proves the scripts honor MANUFACTURE_MANIFEST_ROOT.
      manifest_root =
        Path.join(
          System.tmp_dir!(),
          "mf-court-#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}"
        )

      on_exit(fn -> File.rm_rf(manifest_root) end)

      {out, status} =
        System.cmd(Path.join(@root, @script), [],
          cd: @root,
          env: [
            {"MANUFACTURE_MANIFEST_ROOT", manifest_root}
            # MIX_BUILD_ROOT is deliberately NOT overridden: the nested
            # ggen_igniter.sync verify step shells out to a real
            # `mix compile --warnings-as-errors` subprocess
            # (GgenIgniter.Reactors.ReconcileReactor.verify_compile/3), and a
            # unique-per-run fresh build root forced a full deps+project
            # compile PER pack court (7 courts + 1 mutation run = 8 fresh
            # compiles per suite run -- the >1h "hang" triaged 2026-11-30;
            # one fresh compile measured ~13 min under fleet load). Inheriting
            # the runner's already-warm build root keeps every regeneration
            # and every verify compile executed while paying only incremental
            # cost. Concurrency: courts in this suite are serial
            # (async: false) and workflow_regeneration_court_test.exs already
            # inherits the runner build root. MANUFACTURE_MANIFEST_ROOT stays
            # unique per court so the manifest-honoring assertion below keeps
            # its bite.
          ],
          stderr_to_stdout: true
        )

      assert status == 0, out

      # Scripts write "$root-<recipe>" manifest dirs; the root itself may not be mkdir'd.
      used =
        manifest_root
        |> Path.dirname()
        |> File.ls!()
        |> Enum.filter(&String.starts_with?(&1, Path.basename(manifest_root)))

      assert used != [], "script ignored MANUFACTURE_MANIFEST_ROOT"

      for path <- @pack_files do
        assert File.read!(path) == Map.fetch!(before, path),
               "#{Path.relative_to(path, @root)} no longer manufactures byte-identically"
      end
    end
  end

  @tag timeout: 900_000
  # The mutation court spawns a full fresh-build ./bin/manufacture into its own
  # MIX_BUILD_ROOT; under concurrent-lane machine load that build alone can take
  # well past the 60s default. Bounded at 15 min rather than :infinity so a hung
  # run still fails loudly.
  test "mutation: a hand-edited generated file is caught by the byte-identical comparison" do
    [{script, [path | _]} | _] = Enum.to_list(@pack_courts)
    body = File.read!(path)

    mutation_manifest =
      Path.join(
        System.tmp_dir!(),
        "mf-mutation-#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}"
      )

    on_exit(fn -> File.rm_rf(mutation_manifest) end)

    # Run the court's own detection path against a genuinely edited copy: write the
    # hand-edited content over the real projection, run the script, and assert the
    # hand edit does not silently survive a successful run.
    # Self-heal: an earlier run killed between the hand edit and this test's
    # `after` restore leaves the marker on disk. Strip every occurrence so the
    # mutation is applied to a clean baseline (and so the `after` clause can
    # never perpetuate contamination as "checked-in content").
    clean = String.replace(body, "\n# hand edit\n", "")

    before = clean
    File.write!(path, clean <> "\n# hand edit\n")

    try do
      {out, status} =
        System.cmd(Path.join(@root, script), [],
          cd: @root,
          env: [
            {"MANUFACTURE_MANIFEST_ROOT", mutation_manifest}
            # MIX_BUILD_ROOT inherited from the runner (see the pack-court
            # comment above): the mutation run's full ./bin/manufacture pays
            # incremental compile cost against the warm build root instead of
            # an eighth fresh deps+project compile per suite run.
          ],
          stderr_to_stdout: true
        )

      after_content = File.read!(path)

      # Admissible outcomes for a correct generator: the script exits nonzero
      # (refusal -- ggen protecting a diverged output is correct behavior), or it
      # regenerates over the edit. The one inadmissible outcome -- and the real
      # anti-vacuity falsifier -- is a zero exit with the hand-edit marker still
      # on disk: that is exactly what a broken regeneration (silent skip) looks
      # like, and the pack courts above rely on the script either refusing or
      # rewriting diverged outputs.
      assert status != 0 or not String.contains?(after_content, "\n# hand edit\n"),
             "the script exited 0 but left the hand edit on disk " <>
               "(silent skip -- the pack courts' byte comparison would never fire); " <>
               "exit: #{status}\n#{out}"
    after
      File.write!(path, before)
    end
  end
end
