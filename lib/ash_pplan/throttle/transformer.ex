defmodule AshPPlan.Throttle.Transformer do
  @moduledoc """
  Compile-time `Spark.Dsl.Transformer` that runs `AshPPlan.Verifiers.VerifyThrottleLoop` before
  `Reactor.Dsl.Transformer` plans the Reactor. A transformer error raises during compilation, which
  a plain `verifiers:` entry does not (Spark verifiers run after the module is already defined).
  """

  use Spark.Dsl.Transformer

  alias AshPPlan.Verifiers.VerifyThrottleLoop

  @impl Spark.Dsl.Transformer
  def before?(Reactor.Dsl.Transformer), do: true
  def before?(_), do: false

  @impl Spark.Dsl.Transformer
  def transform(dsl_state) do
    case VerifyThrottleLoop.verify(dsl_state) do
      :ok -> {:ok, dsl_state}
      {:error, _} = error -> error
    end
  end
end
