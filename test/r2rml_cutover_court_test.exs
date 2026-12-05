defmodule AshPPlan.R2rmlCutoverCourtTest do
  @moduledoc """
  Post-cutover contract court. EXPECTED RED against the pre-cutover tree.

  Real file reads and real module calls only; no doubles.
  """
  use ExUnit.Case, async: true

  @moduletag :r2rml_cutover

  @root Path.expand("..", __DIR__)
  @mix_exs Path.join(@root, "mix.exs")
  @ex4pm_adapter Path.join(@root, "lib/ash_pplan/process_evidence/ex4pm.ex")

  defp mix_ast, do: @mix_exs |> File.read!() |> Code.string_to_quoted!()

  # All `{:name, "req" | path: ..., opts}` tuples inside deps/0.
  defp deps do
    {_, acc} =
      Macro.prewalk(mix_ast(), [], fn
        {:defp, _, [{:full_deps, _, _}, [do: body]]} = node, acc -> {node, [body | acc]}
        node, acc -> {node, acc}
      end)

    [body] = acc

    Enum.flat_map(body, fn
      {name, req} when is_atom(name) and is_binary(req) -> [{name, req}]
      {:{}, _, [name, req | _]} when is_atom(name) and is_binary(req) -> [{name, req}]
      {name, _opts} when is_atom(name) -> [{name, nil}]
      {:{}, _, [name | _]} when is_atom(name) -> [{name, nil}]
      _ -> []
    end)
  end

  defp requirement!(name) do
    case List.keyfind(deps(), name, 0) do
      {^name, req} when is_binary(req) ->
        req

      other ->
        flunk("dep #{inspect(name)} has no string requirement in mix.exs: #{inspect(other)}")
    end
  end

  # Lowest `>= X.Y.Z` bound stated in the requirement string, as a Version.
  defp floor_of(req) do
    case Regex.scan(~r/>=\s*(\d+\.\d+\.\d+)/, req) do
      [] -> nil
      hits -> hits |> Enum.map(fn [_, v] -> Version.parse!(v) end) |> Enum.max(Version)
    end
  end

  test "(1a) ash requirement floors at >= 3.38.0" do
    req = requirement!(:ash)
    floor = floor_of(req)
    assert floor, "ash requirement #{inspect(req)} has no `>= x.y.z` floor"
    assert Version.compare(floor, Version.parse!("3.38.0")) != :lt, "ash req: #{req}"
  end

  test "(1b) db_connection requirement floors at >= 2.10.3" do
    req = requirement!(:db_connection)
    floor = floor_of(req)
    assert floor, "db_connection requirement #{inspect(req)} has no `>= x.y.z` floor"
    assert Version.compare(floor, Version.parse!("2.10.3")) != :lt, "db_connection req: #{req}"
  end

  test "(2) mix.exs declares no direct rdf/sparql/json_ld/tesla dep" do
    banned = [:rdf, :sparql, :sparql_client, :json_ld, :tesla]
    declared = deps() |> Keyword.keys() |> Enum.filter(&(&1 in banned))
    assert declared == [], "banned direct deps present: #{inspect(declared)}"
  end

  test "(3) one OCEL serializer: private serialize/1 gone or delegates to Ex4pm.OCEL.Writer" do
    ast = @ex4pm_adapter |> File.read!() |> Code.string_to_quoted!()

    {_, serializers} =
      Macro.prewalk(ast, [], fn
        {:defp, _, [{:serialize, _, [_]}, _]} = node, acc -> {node, [node | acc]}
        node, acc -> {node, acc}
      end)

    for {:defp, _, [_, body]} <- serializers do
      {_, delegates?} =
        Macro.prewalk(body, false, fn
          {:__aliases__, _, [:Ex4pm, :OCEL, :Writer]} = n, _ -> {n, true}
          n, acc -> {n, acc}
        end)

      assert delegates?,
             "private serialize/1 in ex4pm.ex is a local OCEL serializer, not a delegate to Ex4pm.OCEL.Writer"
    end
  end

  test "(4) PARITY: ProcessEvidence.Ex4pm export equals Ex4pm.OCEL.Writer byte-for-byte" do
    unless Code.ensure_loaded?(Ex4pm.OCEL.Writer) do
      flunk("SUBJECT_MISSING: Ex4pm.OCEL.Writer (not loadable; court cannot be skipped)")
    end

    t0 = ~U[2026-11-25 10:00:00Z]

    events = [
      %AshPPlan.ProcessEvidence.Event{
        id: "run:r1/t1/attempted",
        activity: "task_attempted",
        timestamp: t0,
        objects: [{"WorkflowRun", "run:r1", "run"}, {"Capability", "cap:c1", "capability"}],
        attributes: %{task: "t1", status: "succeeded"},
        subject_id: "s1"
      },
      %AshPPlan.ProcessEvidence.Event{
        id: "run:r1/t1/succeeded",
        activity: "task_succeeded",
        timestamp: DateTime.add(t0, 5, :second),
        objects: [{"WorkflowRun", "run:r1", "run"}, {"Capability", "cap:c1", "capability"}],
        attributes: %{task: "t1", status: "succeeded"},
        subject_id: "s1"
      }
    ]

    {:ok, log} = AshPPlan.ProcessEvidence.Ex4pm.to_event_log(events)
    {:ok, exported} = AshPPlan.ProcessEvidence.Ex4pm.export(events, :ocel2_json, [])

    # Writer entry point unconfirmed: probe the plausible arity-1 names loudly.
    fun =
      Enum.find([:write, :encode, :to_json, :serialize, :dump], fn f ->
        function_exported?(Ex4pm.OCEL.Writer, f, 1)
      end)

    unless fun do
      flunk(
        "SUBJECT_MISSING: Ex4pm.OCEL.Writer exports none of write/encode/to_json/serialize/dump arity 1 " <>
          "(exports: #{inspect(Ex4pm.OCEL.Writer.__info__(:functions))})"
      )
    end

    written =
      case apply(Ex4pm.OCEL.Writer, fun, [log]) do
        {:ok, bin} when is_binary(bin) -> bin
        bin when is_binary(bin) -> bin
        other -> flunk("Ex4pm.OCEL.Writer.#{fun}/1 returned unexpected shape: #{inspect(other)}")
      end

    assert exported == written
  end

  # Non-comment lines of `file` that name `needle` inside a string literal.
  # `needle` must appear between double quotes on a code line (not after `#`).
  defp live_refs(file, needle, line_filter) do
    file
    |> File.read!()
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, _} ->
      code = line |> String.split("#", parts: 2) |> hd()
      String.contains?(code, "\"" <> needle) and line_filter.(code)
    end)
    |> Enum.map(fn {_, n} -> "#{Path.relative_to(file, @root)}:#{n}" end)
  end

  test "(5) ontology/shapes.ttl and ontology/law_parity.n3 exist and have a real consumer" do
    this_file = Path.expand(__ENV__.file)
    lib_files = Path.wildcard(Path.join(@root, "lib/**/*.ex"))
    ggen_toml = Path.join(@root, "ggen.toml")
    test_files = Path.wildcard(Path.join(@root, "test/**/*.exs")) -- [this_file]

    # A test is a consumer only if the string literal sits on a line that
    # builds a path or reads the file (Path.join / File.read), not prose.
    reads? = fn code -> code =~ ~r/Path\.(join|expand)|File\.(read|stream)/ end

    consumers =
      for name <- ["shapes.ttl", "law_parity.n3"], into: %{} do
        rel = "ontology/" <> name
        assert File.exists?(Path.join(@root, rel)), "missing #{rel}"

        in_lib = Enum.flat_map(lib_files, &live_refs(&1, rel, fn _ -> true end))

        # ggen.toml is TOML: `#` starts a comment, entries are quoted strings.
        in_toml = live_refs(ggen_toml, rel, fn _ -> true end)

        in_tests = Enum.flat_map(test_files, &live_refs(&1, rel, reads?))

        {rel, %{lib: in_lib, ggen_toml: in_toml, tests: in_tests}}
      end

    for {rel, found} <- consumers do
      all = found.lib ++ found.ggen_toml ++ found.tests

      assert all != [],
             "#{rel} has NO real consumer in lib/**, ggen.toml, or a reading test"
    end
  end
end
