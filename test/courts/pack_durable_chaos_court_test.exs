defmodule AshPPlan.Courts.PackDurableChaosCourtTest do
  @moduledoc """
  Pack court for `priv/ggen/ash-pplan-durable-chaos-pack/`, following the
  `pack_chaos_court_test.exs` pattern (real ggen_igniter sync runs). The
  in-tree `dc:` pack is the manufacturing source for `test/durable/chaos/`
  (the C4 MANIFEST documents the vendor `acp:` pack relationship), so its
  templates are rendered the same way the chaos court renders the vendored
  `acp:` pack.

    1. RENDER — both templates (`invariant_property.exs.eex`, for_each over
       dc:Invariant rows; `kill_matrix.exs.eex`, for_each over dc:KillPhase
       rows) render via a real `mix ggen_igniter.sync` into a run-unique
       scratch under `tmp/`: 6 invariant suites + 4 kill suites, every file
       non-empty and a parseable Elixir AST.
    2. DETERMINISM — a second full render is byte-identical.
    3. GATES — both gates fire with exact row counts (6 / 4) via
       `GgenIgniter.Query.Oxigraph`.
    4. ANTI-VACUITY — a corrupt copy of the pack (one dc:Invariant individual
       stripped of its class membership) drops gate 010 to 5 rows and the
       re-render loses that invariant's suite file. A court that admits its
       own corruption is vacuous.

  Select-only court: no DO authority.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.Test.GgenSync

  @repo Path.expand("../..", __DIR__)
  @pack "priv/ggen/ash-pplan-durable-chaos-pack"
  @invariant_template "templates/invariant_property.exs.eex"
  @kill_template "templates/kill_matrix.exs.eex"

  @gates [
    {"gates/010_invariants.rq", 6},
    {"gates/020_kill_phases.rq", 4}
  ]

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  # name "shared" is cleaned by the module-level setup_all, not per test.
  defp scratch(name) do
    dir =
      Path.join(@repo, "tmp/court-5courts-dchaos-#{name}-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)

    if name != "shared", do: ExUnit.Callbacks.on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end

  defp invariant_job(pack) do
    %{
      pack_dir: pack,
      template: Path.join(pack, @invariant_template),
      out: "<%= invariantId %>_property_test.exs",
      for_each: "invariants"
    }
  end

  defp kill_job(pack) do
    %{
      pack_dir: pack,
      template: Path.join(pack, @kill_template),
      out: "kill_<%= phaseId %>_test.exs",
      for_each: "kill_phases"
    }
  end

  # Both templates render concurrently in ONE in-process call.
  defp render_dir(name, pack_dir \\ nil) do
    dir = scratch(name)
    pack = pack_dir || Path.join(@repo, @pack)
    GgenSync.render_jobs!([invariant_job(pack), kill_job(pack)], dir)
  end

  defp rendered_files(dir), do: Path.wildcard(Path.join(dir, "**/*.exs")) |> Enum.sort()

  defp snapshot(dir) do
    Map.new(rendered_files(dir), fn path ->
      {Path.relative_to(path, dir), File.read!(path)}
    end)
  end

  defp parse_check!(path) do
    case Code.string_to_quoted(File.read!(path)) do
      {:ok, ast} ->
        ast

      {:error, reason} ->
        flunk("rendered file does not parse as Elixir: #{path}\n#{inspect(reason)}")
    end
  end

  defp ontology_graph(pack_dir), do: RDF.Turtle.read_file!(Path.join(pack_dir, "ontology.ttl"))

  defp gate_rows(graph, gate_rel, pack_dir \\ nil) do
    path =
      if pack_dir, do: Path.join(pack_dir, gate_rel), else: Path.join([@repo, @pack, gate_rel])

    length(GgenIgniter.Query.Oxigraph.run(graph, File.read!(path)))
  end

  # ---------------------------------------------------------------------------
  # Court 1: render
  # ---------------------------------------------------------------------------

  # One real render shared by the render, determinism and anti-vacuity courts
  # (each previously paid for its own full mix subprocess renders).
  # Rendered lazily by the first slow court (so the fast tier, which excludes
  # :slow, never pays for it); cleanup is registered here, cheaply.
  setup_all do
    key = {__MODULE__, :shared, System.unique_integer([:positive])}

    on_exit(fn ->
      with dir when is_binary(dir) <- :persistent_term.get(key, nil), do: File.rm_rf!(dir)
    end)

    {:ok, shared_key: key}
  end

  defp shared_dir(key) do
    case :persistent_term.get(key, nil) do
      nil ->
        dir = render_dir("shared")
        :persistent_term.put(key, dir)
        dir

      dir ->
        dir
    end
  end

  @tag :slow
  @tag timeout: 600_000
  test "render: 6 invariant suites + 4 kill suites, non-empty, parseable Elixir", %{
    shared_key: key
  } do
    dir = shared_dir(key)
    files = rendered_files(dir)

    assert length(files) == 10,
           "expected 6 invariant + 4 kill suites, got #{length(files)}: #{inspect(files)}"

    assert length(Path.wildcard(Path.join(dir, "*_property_test.exs"))) == 6
    assert length(Path.wildcard(Path.join(dir, "kill_*_test.exs"))) == 4

    for file <- files do
      content = File.read!(file)
      assert content != "" and String.trim(content) != "", "empty render: #{file}"
      assert content =~ "# GENERATED by ggen_igniter", "missing provenance header: #{file}"
      parse_check!(file)
    end
  end

  # ---------------------------------------------------------------------------
  # Court 2: determinism
  # ---------------------------------------------------------------------------

  @tag :slow
  @tag timeout: 600_000
  test "determinism: two independent full renders are byte-identical", %{shared_key: key} do
    a = snapshot(shared_dir(key))
    b = snapshot(render_dir("render-b"))

    assert map_size(a) == 10
    assert a == b, "two renders of the same pack diverged — generation is not deterministic"
  end

  # ---------------------------------------------------------------------------
  # Court 3: gates (read-only, exact row counts)
  # ---------------------------------------------------------------------------

  test "gates: both fire with exact row counts via oxigraph" do
    graph = ontology_graph(Path.join(@repo, @pack))

    for {gate, expected} <- @gates do
      rows = gate_rows(graph, gate)
      assert rows == expected, "gate #{gate}: expected #{expected} rows, got #{rows}"
    end
  end

  # ---------------------------------------------------------------------------
  # Court 4: anti-vacuity mutation (tmp pack copy only)
  # ---------------------------------------------------------------------------

  @tag :slow
  @tag timeout: 600_000
  test "anti-vacuity: corrupting one Invariant in a tmp pack copy changes gate + render output",
       %{shared_key: key} do
    baseline = snapshot(shared_dir(key))

    corrupt = scratch("mutation-corrupt-pack")
    corrupt_pack = Path.join(corrupt, "pack")
    File.cp_r!(Path.join(@repo, @pack), corrupt_pack)

    ontology_path = Path.join(corrupt_pack, "ontology.ttl")
    ttl = File.read!(ontology_path)
    needle = "dc:at_most_once a dc:Invariant ;"

    assert ttl =~ needle, "corruption target triple not found in pack ontology"

    corrupted = String.replace(ttl, needle, "dc:at_most_once a dc:NotAnInvariant ;", count: 1)
    assert corrupted != ttl, "corruption changed nothing"
    File.write!(ontology_path, corrupted)

    # (a) GATE SENSITIVITY: 010_invariants drops 6 -> 5 on the corrupted graph.
    graph = ontology_graph(corrupt_pack)

    assert gate_rows(graph, "gates/010_invariants.rq", corrupt_pack) == 5,
           "gate 010_invariants did not see the corruption (vacuous)"

    # (b) RENDER SENSITIVITY: re-render from the corrupted pack copy; the
    # invariant file set must lose at_most_once and never gain the killed row.
    GgenSync.render_jobs!([invariant_job(corrupt_pack)], corrupt)

    mutated_files = Path.wildcard(Path.join(corrupt, "*_property_test.exs")) |> Enum.sort()

    baseline_files =
      baseline |> Map.keys() |> Enum.filter(&String.ends_with?(&1, "_property_test.exs"))

    refute "at_most_once_property_test.exs" in Enum.map(mutated_files, &Path.basename/1),
           "corrupted render still produced the stripped invariant's suite (render is vacuous)"

    assert length(mutated_files) == length(baseline_files) - 1
  end
end
