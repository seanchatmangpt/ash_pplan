defmodule AshPPlan.Throttle.Extension do
  @moduledoc """
  `Spark.Dsl.Extension` exposing the POWL `powl` section with the throttle retry-cycle check
  (`AshPPlan.Throttle.Transformer`, which runs `AshPPlan.Verifiers.VerifyThrottleLoop` at compile
  time). Use alongside `Reactor`.
  """

  use Spark.Dsl.Extension,
    sections: AshPPlan.POWL.Dsl.sections(),
    transformers: [AshPPlan.Throttle.Transformer],
    verifiers: [AshPPlan.Verifiers.VerifyThrottleLoop]
end
