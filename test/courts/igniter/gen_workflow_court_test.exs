defmodule AshPPlan.Courts.Igniter.GenWorkflowCourtTest do
  @moduledoc """
  Chicago court for the generated `mix ash_pplan.gen.workflow` Igniter task:
  runs through `Igniter.compose_task/4`, writes results to disk, re-parses
  from disk, and executes the scaffolded `AshPPlan.Workflow.Model` literal.
  """
  use ExUnit.Case, async: false

  @task "ash_pplan.gen.workflow"

  defp run_task(args, opts \\ []) do
    project_opts = Keyword.put(opts, :app_name, "my_app")

    Igniter.Test.test_project(project_opts)
    |> Igniter.compose_task(@task, args)
  end

  defp dump_and_reread(igniter) do
    tmp = Path.join(System.tmp_dir!(), "ash_pplan_court_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    ExUnit.Callbacks.on_exit(fn -> File.rm_rf!(tmp) end)

    for s <- Rewrite.sources(igniter.rewrite) do
      full = Path.join(tmp, to_string(s.path))
      File.mkdir_p!(Path.dirname(full))
      File.write!(full, Rewrite.Source.get(s, :content))
    end

    tmp
  end

  defp on_disk_read(tmp, path), do: File.read!(Path.join(tmp, path))

  defp eval_def_bodies!(content, funs) do
    ast = Code.string_to_quoted!(content)

    for fun <- funs, into: %{} do
      {:def, _, [{^fun, _, nil}, [do: body]]} =
        Macro.prewalk(ast, nil, fn
          {:def, _, [{^fun, _, nil}, [do: _]]} = node, _ -> {node, node}
          node, acc -> {node, acc}
        end)
        |> elem(1)

      {result, _} = Code.eval_string("alias AshPPlan.Workflow.Model\n" <> Macro.to_string(body))
      {fun, result}
    end
  end

  defp literal_of!(content, name) do
    ast = Code.string_to_quoted!(content)

    Macro.prewalk(ast, nil, fn
      {:@, _, [{^name, _, [value]}]} = node, _ -> {node, value}
      node, acc -> {node, acc}
    end)
    |> elem(1)
    |> case do
      nil -> flunk("no @#{name} literal in:\n" <> content)
      value -> strip_block(value)
    end
  end

  defp strip_block({:__block__, _, [only]}), do: strip_block(only)
  defp strip_block(other), do: other

  test "scaffold mode creates a real workflow module whose Model literal validates" do
    tmp =
      ["etl", "--goal", "Ingest then publish", "--providers", "file,network"]
      |> run_task()
      |> Igniter.Test.apply_igniter!()
      |> dump_and_reread()

    content = on_disk_read(tmp, "lib/my_app/workflows/etl.ex")
    assert {:defmodule, _, _} = Code.string_to_quoted!(content)

    assert {:ok, %AshPPlan.Workflow.Model{} = model} = eval_def_bodies!(content, [:model])[:model]
    assert model.name == "etl"
    assert model.goal == "Ingest then publish"
    assert :ok = AshPPlan.Workflow.Model.validate(model)

    assert literal_of!(content, :providers) == [:file, :network]
    assert {:%{}, _, [{"start", [:file, :network]}]} = literal_of!(content, :selection)
  end

  test "--add-provider rewrites @providers and @selection via AST and stays valid" do
    scaffolded =
      ["replicate", "--providers", "file,network"]
      |> run_task()
      |> Igniter.Test.apply_igniter!()

    content_first =
      scaffolded.rewrite
      |> Rewrite.sources()
      |> Enum.find(&(&1.path == "lib/my_app/workflows/replicate.ex"))
      |> Rewrite.Source.get(:content)

    tmp =
      ["replicate", "--add-provider", "durability"]
      |> run_task(files: %{"lib/my_app/workflows/replicate.ex" => content_first})
      |> dump_and_reread()

    content = on_disk_read(tmp, "lib/my_app/workflows/replicate.ex")
    assert literal_of!(content, :providers) == [:durability, :file, :network]

    assert {:%{}, _, [{"start", [:file, :network, :durability]}]} =
             literal_of!(content, :selection)

    assert {:ok, %AshPPlan.Workflow.Model{} = model} = eval_def_bodies!(content, [:model])[:model]
    assert model.name == "replicate"
    assert :ok = AshPPlan.Workflow.Model.validate(model)
  end

  test "--with-resource composes ash.gen.resource for real" do
    tmp =
      ["etl", "--with-resource", "Things.Thing"]
      |> run_task()
      |> dump_and_reread()

    resource_source = on_disk_read(tmp, "lib/things/thing.ex")
    assert {:defmodule, _, _} = Code.string_to_quoted!(resource_source)
    assert resource_source =~ "use Ash.Resource"
    assert on_disk_read(tmp, "lib/things.ex") =~ "defmodule Things"
    assert on_disk_read(tmp, "lib/my_app/workflows/etl.ex") =~ "defmodule MyApp.Workflows.Etl"
  end
end
