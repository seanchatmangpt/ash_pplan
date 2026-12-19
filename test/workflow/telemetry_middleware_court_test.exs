defmodule AshPPlan.Workflow.TelemetryMiddlewareCourtTest do
  @moduledoc """
  Court: the GENERATED `AshPPlan.Reactor.Middleware.Telemetry` fires around real
  step executions on a real Reactor run, tracking elapsed monotonic duration with
  zero process-dictionary residue.
  """
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Middleware.Telemetry
  alias AshPPlan.Workflow.{Model, Subject}

  defmodule Sink do
    @moduledoc false
    use Agent

    def start do
      {:ok, pid} = Agent.start_link(fn -> [] end)
      :telemetry.attach_many({__MODULE__, pid}, Telemetry.events(), &__MODULE__.handle/4, pid)
      pid
    end

    def events(pid), do: Agent.get(pid, &Enum.reverse/1)

    def stop(pid) do
      :telemetry.detach({__MODULE__, pid})
      Agent.stop(pid)
    end

    def handle(event, meas, meta, pid) do
      if Process.alive?(pid), do: Agent.update(pid, &[{event, meas, meta} | &1])
    end
  end

  defmodule Ok do
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:ok, :done}
  end

  defmodule Boom do
    use Reactor.Step
    @impl true
    def run(_a, _c, _o), do: {:error, :boom}
  end

  defmodule SlowOk do
    use Reactor.Step
    @impl true
    def run(_a, _c, _o) do
      Process.sleep(5)
      {:ok, :done}
    end
  end

  defmodule SlowBoom do
    use Reactor.Step
    @impl true
    def run(_a, _c, _o) do
      Process.sleep(5)
      {:error, :slow_boom}
    end
  end

  defp run(name, second, async? \\ false) do
    {:ok, m} =
      Model.new(
        name: name,
        goal: "close",
        tasks: [
          [id: :observe, capability: "File.Read", authority: :observe],
          [id: :build, capability: "File.Write", after: [:observe], authority: :construct]
        ]
      )

    obs = String.to_atom(Subject.correspondence(name, :observe).reactor)
    bld = String.to_atom(Subject.correspondence(name, :build).reactor)
    {:ok, r} = Reactor.Builder.add_step(Reactor.Builder.new(), obs, Ok, [])
    {:ok, r} = Reactor.Builder.add_step(r, bld, second, observed: {:result, obs})
    {:ok, r} = Reactor.Builder.return(r, bld)
    {:ok, r} = AshPPlan.Reactor.enrich(r, m)

    sink = Sink.start()
    res = Reactor.run(r, %{}, %{}, async?: async?)
    evs = Sink.events(sink)
    Sink.stop(sink)
    {res, evs}
  end

  defp assert_duration_event({meas, meta}, min_ms \\ 0) do
    assert is_integer(meas.duration) and meas.duration >= 0
    assert is_integer(meta.duration) and meta.duration >= 0
    assert meas.duration == meta.duration
    assert System.convert_time_unit(meta.duration, :native, :millisecond) >= min_ms
  end

  test "middleware fires start/stop around every step and the run" do
    {{:ok, :done}, evs} = run("tm-ok", Ok)
    freq = for({[:ash_pplan, :reactor, :step, p], _, _} <- evs, do: p) |> Enum.frequencies()
    assert freq[:start] == 2 and freq[:stop] == 2

    stops = for {[:ash_pplan, :reactor, :step, :stop], meas, meta} <- evs, do: {meas, meta}
    assert length(stops) == 2

    for {meas, _meta} = pair <- stops do
      assert_duration_event(pair)
      assert is_integer(meas.system_time)
    end

    assert Enum.any?(evs, &match?({[:ash_pplan, :reactor, :run, :start], _, _}, &1))
    assert Enum.any?(evs, &match?({[:ash_pplan, :reactor, :run, :stop], _, _}, &1))
  end

  test "failing step emits :error step and run events with matching duration" do
    {res, evs} = run("tm-boom", Boom)
    assert {:error, _} = res

    assert [pair] =
             for({[:ash_pplan, :reactor, :step, :error], meas, meta} <- evs, do: {meas, meta})

    assert_duration_event(pair)
    assert Enum.any?(evs, &match?({[:ash_pplan, :reactor, :run, :error], _, _}, &1))
  end

  test "step :stop and :error track real elapsed monotonic duration (sync/async) with no residue" do
    for async? <- [false, true],
        {tag, mod, phase, expect} <- [
          {"ok", SlowOk, :stop, :ok},
          {"err", SlowBoom, :error, :error}
        ] do
      wf = "tm-slow-#{tag}-#{async?}"
      {res, evs} = run(wf, mod, async?)
      assert elem(res, 0) == expect
      bld = String.to_atom(Subject.correspondence(wf, :build).reactor)

      assert [pair] =
               for(
                 {[:ash_pplan, :reactor, :step, ^phase], meas, %{step: ^bld} = meta} <- evs,
                 do: {meas, meta}
               )

      assert_duration_event(pair, 4)
    end

    assert Enum.filter(Process.get(), &match?({{Telemetry, :step_started, _}, _}, &1)) == []

    sink = Sink.start()
    assert :ok == Telemetry.event({:run_complete, :ok}, %{name: :unstarted_step}, %{})
    assert :ok == Telemetry.event({:run_error, :boom}, %{name: :unstarted_step}, %{})
    unstarted = Sink.events(sink)
    Sink.stop(sink)

    assert [
             {[:ash_pplan, :reactor, :step, :stop], %{duration: 0}, %{duration: 0}},
             {[:ash_pplan, :reactor, :step, :error], %{duration: 0}, %{duration: 0}}
           ] = unstarted
  end
end
