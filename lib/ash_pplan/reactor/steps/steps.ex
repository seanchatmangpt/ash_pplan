defmodule AshPPlan.Reactor.Step.ReturnTerminals do
  @moduledoc false

  use Reactor.Step

  @impl true
  def run(arguments, _context, options) do
    terminals = Keyword.fetch!(options, :terminals)

    result =
      Map.new(terminals, fn {argument_name, step_iri} ->
        {step_iri, Map.fetch!(arguments, argument_name)}
      end)

    {:ok, result}
  end
end

defmodule AshPPlan.Reactor.Steps.Actuate do
  @moduledoc """
  Actuation intent step. Constructs an intent descriptor and NEVER performs
  the actuation: `executed?` is always `false`. Execution of an intent needs
  a lease outside this library (authority ceiling is `:construct`).
  """
  use Reactor.Step

  @impl true
  def run(arguments, context, options) do
    with :ok <- AshPPlan.Reactor.Durable.StatutoryGate.admit(arguments, context, options) do
      {:ok,
       %{
         intent: Keyword.get(options, :name),
         arguments: arguments,
         executed?: false,
         authority: :construct
       }}
    end
  end
end

defmodule AshPPlan.Reactor.Steps.Await do
  @moduledoc """
  Provider-polled await/observe step.

  Option `:probe` is `{module, function, extra_args}`; it is called as
  `apply(module, function, [arguments | extra_args])` and returns
  `{:ok, value}` (condition holds), `:pending` (the Reactor halts, to be
  resumed and re-polled) or `{:error, reason}`. `mode: :observe` never halts:
  it returns `{:ok, %{observed: false}}` for pending.
  """
  use Reactor.Step

  @impl true
  def run(arguments, context, options) do
    with :ok <- AshPPlan.Reactor.Durable.StatutoryGate.admit(arguments, context, options) do
      {m, f, extra} = Keyword.fetch!(options, :probe)

      case apply(m, f, [arguments | extra]) do
        {:ok, value} ->
          {:ok, %{observed: true, value: value}}

        :pending ->
          if Keyword.get(options, :mode, :await) == :observe do
            {:ok, %{observed: false, value: nil}}
          else
            {:halt, %{awaiting: Keyword.get(options, :name)}}
          end

        {:error, _} = error ->
          error
      end
    end
  end
end

defmodule AshPPlan.Reactor.Steps.Command do
  @moduledoc """
  Command step: invokes a named local handler `{module, function}` with the
  step arguments. The handler is fixed in the options by the plan author; the
  step grants no authority beyond what the handler itself does.
  """
  use Reactor.Step

  @impl true
  def run(arguments, context, options) do
    with :ok <- AshPPlan.Reactor.Durable.StatutoryGate.admit(arguments, context, options) do
      {m, f} = Keyword.fetch!(options, :handler)

      case apply(m, f, [arguments]) do
        {:ok, value} -> {:ok, %{command: Keyword.get(options, :name), result: value}}
        {:error, _} = error -> error
      end
    end
  end
end

defmodule AshPPlan.Reactor.Steps.Propose do
  @moduledoc """
  A2A step wrapping `AshPPlan.SA2A.Provider.propose/2`. Result is a candidate
  only (`authority: :none`); a candidate is never executed here.
  """
  use Reactor.Step

  @impl true
  def run(arguments, context, options) do
    with :ok <- AshPPlan.Reactor.Durable.StatutoryGate.admit(arguments, context, options) do
      request = Map.fetch!(arguments, :request)

      case AshPPlan.SA2A.Provider.propose(request, Keyword.get(options, :opts, [])) do
        {:ok, candidate} -> {:ok, candidate}
        {:error, _} = error -> error
      end
    end
  end
end

defmodule AshPPlan.Reactor.Steps.Telemetry do
  @moduledoc """
  Observation step: emits `[:ash_pplan, :observation, name]` telemetry with the
  step arguments as metadata and returns the observation.
  """
  use Reactor.Step

  @impl true
  def run(arguments, context, options) do
    with :ok <- AshPPlan.Reactor.Durable.StatutoryGate.admit(arguments, context, options) do
      name = Keyword.get(options, :name, :observed)
      measurements = %{system_time: AshPPlan.Reactor.Durable.Clock.system_time()}
      :telemetry.execute([:ash_pplan, :observation, name], measurements, %{arguments: arguments})
      {:ok, %{observed: name, arguments: arguments}}
    end
  end
end
