defmodule AshPPlan.Courts.PackDslSmokeCourtTest do
  @moduledoc """
  Smoke-level pack court for `priv/ggen/ash-pplan-dsl-pack/`: the pack's
  `bin/manufacture-dsl` script must render the project-local Spark DSL
  surface (`lib/ash_pplan/dsl.ex`, `lib/ash_pplan/dsl/*.ex`,
  `lib/ash_pplan/dsl/pplan/*.ex`) byte-identically to the checked-in
  projections. Modeled on the `@pack_courts` entry in
  `test/manufacture_test.exs`, as a standalone court so the DSL pack has its
  own named receipt.

  Honors MANUFACTURE_MANIFEST_ROOT (unique per court) like every other
  pack-regeneration court; MIX_BUILD_ROOT is inherited from the runner so the
  nested sync's verify compile stays warm (see test/manufacture_test.exs).
  Select-only court: no DO authority.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  @repo Path.expand("../..", __DIR__)

  @pack_files [
    "lib/ash_pplan/dsl.ex",
    "lib/ash_pplan/dsl/pplan.ex",
    "lib/ash_pplan/dsl/pplan/lift.ex"
  ]

  @pack "priv/ggen/ash-pplan-dsl-pack"

  # Recipes of priv/ggen/ash-pplan-dsl-pack/bin/manufacture-dsl,rendered in-VM in one concurrent batch (no nested mix, no
  # whole-tree verify compile). The script's trailing `mix format` is reproduced by comparing
  # format-normalized bytes, as test/manufacture_test.exs does.
  @tag :slow
  test "dsl pack recipes render lib/ash_pplan/dsl* byte-identical" do
    scratch = Path.join(@repo, "tmp/dsl_smoke/run-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(Path.join(@repo, "tmp/dsl_smoke")) end)

    jobs =
      for {template, out} <- [
            {"dsl_extension.ex.eex", "lib/ash_pplan/dsl/pplan.ex"},
            {"lift.ex.eex", "lib/ash_pplan/dsl/pplan/lift.ex"},
            {"wrapper.ex.eex", "lib/ash_pplan/dsl.ex"}
          ] do
        %{pack_dir: @pack, template: Path.join([@pack, "templates", template]), out: out}
      end

    AshPPlan.Test.GgenSync.render_jobs!(jobs, scratch)

    normalize = &(&1 |> File.read!() |> Code.format_string!() |> IO.iodata_to_binary())

    for rel <- @pack_files do
      assert File.regular?(Path.join(scratch, rel)), "#{rel} was not rendered"

      assert normalize.(Path.join(scratch, rel)) == normalize.(Path.join(@repo, rel)),
             "#{rel} no longer manufactures byte-identically"
    end
  end
end
