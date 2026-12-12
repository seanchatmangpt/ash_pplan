defmodule AshPPlan.POWL.RoundTripCourt.Log do
  @moduledoc false
  def record(agent, event), do: Agent.update(agent, &[event | &1])
  def events(agent), do: agent |> Agent.get(& &1) |> Enum.reverse()
end

defmodule AshPPlan.POWL.RoundTripCourt.Steps do
  @moduledoc false

  alias AshPPlan.POWL.RoundTripCourt.Log

  defmodule Reversible do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :run_a)
      {:ok, :a_done}
    end

    @impl true
    def undo(_value, _args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :undo_a)
      :ok
    end
  end

  defmodule Irreversible do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :run_a)
      {:ok, :a_done}
    end
  end

  defmodule Forward do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :run_b)
      {:ok, :b_done}
    end
  end

  defmodule Inverse do
    @moduledoc false
    @behaviour Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :inverse_b)
      :ok
    end
  end

  defmodule Failing do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :run_c)
      {:error, :boom}
    end

    @impl true
    def undo(_value, _args, _ctx, opts) do
      Log.record(Keyword.fetch!(opts, :agent), :undo_c)
      :ok
    end
  end
end

defmodule AshPPlan.POWL.ExtensionRoundtripCourtTest do
  @moduledoc """
  Round-trip court for `AshPPlan.POWL.Extension`: a Reactor module is compiled at test
  time through the real Spark path, its persisted POWL model is read back, and the
  Reactor is run with a failing downstream step so the real Saga rollback is observed
  in a real Agent effect log. A paired falsifier swaps the reversible step for an
  undo-less one and asserts the compile is refused and the module never defined.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.POWL.Dsl.Model
  alias AshPPlan.POWL.RoundTripCourt.Log
  alias AshPPlan.POWL.RoundTripCourt.Steps

  defp source(mod, agent, step_a_impl) do
    """
    defmodule #{inspect(mod)} do
      use Reactor, extensions: [AshPPlan.POWL.Extension]

      powl do
        kind :choice_graph
        reversible? true

        edge :start, :a
        edge :a, :b
        edge :b, :c
        edge :c, :end
      end

      input :seed

      step :a, {#{inspect(step_a_impl)}, agent: #{inspect(agent)}} do
        argument :seed, input(:seed)
      end

      step :b,
           {AshPPlan.Steps.ReversibleHandler,
            forward: {#{inspect(Steps.Forward)}, agent: #{inspect(agent)}},
            inverse: {#{inspect(Steps.Inverse)}, agent: #{inspect(agent)}}} do
        argument :prev, result(:a)
      end

      step :c, {#{inspect(Steps.Failing)}, agent: #{inspect(agent)}} do
        argument :prev, result(:b)
      end
    end
    """
  end

  defp fresh(step_a_impl) do
    n = System.unique_integer([:positive])
    mod = Module.concat(__MODULE__, "R#{n}")
    agent = :"powl_roundtrip_log_#{n}"
    start_supervised!(%{id: agent, start: {Agent, :start_link, [fn -> [] end, [name: agent]]}})

    on_exit(fn ->
      :code.purge(mod)
      :code.delete(mod)
    end)

    {mod, agent, source(mod, agent, step_a_impl)}
  end

  defp attempt(code) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      result =
        try do
          Code.compile_quoted(Code.string_to_quoted!(code))
          :compiled
        rescue
          e -> {:raised, Exception.message(e)}
        end

      send(self(), {:result, result})
    end)

    receive do
      {:result, result} -> result
    end
  end

  test "compiled model round-trips and Saga rollback runs the inverse on downstream failure" do
    {mod, agent, code} = fresh(Steps.Reversible)

    assert :compiled = attempt(code)
    assert Code.ensure_loaded?(mod)

    assert {:ok, %Model{} = model} = AshPPlan.POWL.Info.model(mod)
    assert model.kind == :choice_graph
    assert model.reversible? == true
    assert model.step_names == [:a, :b, :c]

    assert Enum.map(model.edges, &{&1.from, &1.to}) ==
             [start: :a, a: :b, b: :c, c: :end]

    assert {:error, _} = Reactor.run(mod, %{seed: 1}, %{}, fully_reversible?: true)

    events = Log.events(agent)
    assert [:run_a, :run_b, :run_c] == Enum.filter(events, &(&1 in [:run_a, :run_b, :run_c]))
    assert :inverse_b in events
    assert :undo_a in events
    refute :undo_c in events
  end

  test "falsifier: irreversible step is refused naming the step and the module is not defined" do
    {mod, _agent, code} = fresh(Steps.Irreversible)

    assert {:raised, message} = attempt(code)
    assert message =~ "`:a`"
    assert message =~ inspect(Steps.Irreversible)
    refute Code.ensure_loaded?(mod)
  end
end
