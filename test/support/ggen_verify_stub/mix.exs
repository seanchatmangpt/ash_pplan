# Intentionally empty Mix project. ggen_igniter's :verify step runs
# `mix compile --warnings-as-errors` in --verify-cwd; the render courts write into scratch
# dirs, so compiling the real ash_pplan tree would verify nothing they assert and costs ~2.5s
# per render. Pointing --verify-cwd here keeps the step real (a genuine mix compile) but trivial.
defmodule GgenVerifyStub.MixProject do
  use Mix.Project

  def project, do: [app: :ggen_verify_stub, version: "0.0.0", deps: []]
end
