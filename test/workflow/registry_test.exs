defmodule AshPPlan.Workflow.RegistryTest do
  @moduledoc """
  Court: provider resolution honors semantic compatibility, execution properties,
  evidence, authority ceiling, availability, and cost-then-id order.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.Providers.Registry

  defmodule Base do
    defmacro __using__(opts) do
      quote bind_quoted: [opts: opts] do
        @behaviour AshPPlan.Provider
        @o opts
        def id, do: @o[:id]
        def capabilities, do: Keyword.get(@o, :caps, ["File.Write"])
        def properties, do: Keyword.get(@o, :props, [])
        def evidence, do: Keyword.get(@o, :evidence, [])
        def cost, do: Keyword.get(@o, :cost, 1)
        def qualify(_r, _c), do: Keyword.get(@o, :qualify, :ok)

        def realize(_r, _c) do
          Keyword.get(
            @o,
            :realize,
            {:ok,
             %AshPPlan.Realization{
               capability: "File.Write",
               provider: id(),
               binding: %{adapter: :reactor_file, op: :file_write}
             }}
          )
        end
      end
    end
  end

  defmodule Cheap, do: use(Base, id: :cheap, cost: 1, props: [:durable], evidence: [:hash])

  defmodule Dear,
    do: use(Base, id: :dear, cost: 5, props: [:durable, :resumable], evidence: [:hash, :log])

  defmodule TieA, do: use(Base, id: :a_tie, cost: 3)
  defmodule TieB, do: use(Base, id: :b_tie, cost: 3)
  defmodule Down, do: use(Base, id: :down, cost: 0, qualify: {:error, :offline})
  defmodule Other, do: use(Base, id: :other, cost: 0, caps: ["Network.Fetch"])
  defmodule BadRealize, do: use(Base, id: :bad, cost: 0, realize: {:error, :boom})

  defmodule Ghost do
    use Base,
      id: :ghost,
      cost: 0,
      realize:
        {:ok,
         %AshPPlan.Realization{
           capability: "File.Write",
           provider: :ghost,
           binding: %{adapter: :reactor_process, op: :file_write}
         }}
  end

  defp req(extra \\ %{}), do: Map.merge(%{capability: "File.Write"}, extra)

  test "cost order, id tie-break, property and evidence filters" do
    assert {:ok, %{provider: Cheap, candidates: [Cheap, Dear]}} =
             Registry.resolve(Registry.new([Dear, Cheap]), req())

    assert {:ok, %{provider: TieA}} = Registry.resolve(Registry.new([TieB, TieA]), req())

    assert {:ok, %{provider: Dear, rejected: [{Cheap, {:missing_properties, [:resumable]}}]}} =
             Registry.resolve(Registry.new([Cheap, Dear]), req(%{properties: [:resumable]}))

    assert {:ok, %{provider: Dear}} =
             Registry.resolve(Registry.new([Cheap, Dear]), req(%{evidence: [:log]}))
  end

  test "unavailable, incompatible, failed-realize, and unsupported-adapter candidates fall through" do
    assert {:ok, %{provider: Cheap, rejected: rej}} =
             Registry.resolve(Registry.new([Down, Other, BadRealize, Cheap]), req())

    assert {Down, {:unavailable, :offline}} in rej
    assert {Other, :capability_unsupported} in rej
    assert {BadRealize, {:realize_failed, :boom}} in rej

    assert {:ok, %{provider: Cheap, adapter: :reactor_file, op: :file_write, rejected: ghost_rej}} =
             Registry.resolve(Registry.new([Ghost, Cheap]), req())

    assert [{Ghost, {:unsupported_adapter, %{reason: :unsupported}}}] = ghost_rej

    assert {:error, %{reason: :no_qualified_provider, rejected: [{Ghost, _}]}} =
             Registry.resolve(Registry.new([Ghost]), req())
  end

  test "authority ceiling, invalid capability, and register/generation invariants" do
    reg = Registry.new([Cheap])

    for {r, ctx} <- [
          {req(%{authority: :do}), %{}},
          {req(), %{ceiling: :do}},
          {req(%{authority: :construct}), %{ceiling: :observe}},
          {%{capability: "Bogus"}, %{}}
        ] do
      assert {:error, %{reason: :no_qualified_provider}} = Registry.resolve(reg, r, ctx)
    end

    assert {:ok, _} = Registry.resolve(reg, req(%{authority: :observe}), %{ceiling: :observe})

    reg2 = Registry.register(reg, Dear)
    assert reg2.generation == reg.generation + 1
    assert Registry.providers(reg2) == [Cheap, Dear]
    assert %Registry{} = Registry.default()
  end
end

defmodule AshPPlan.Workflow.RegistryB10Test do
  @moduledoc """
  B10-D1 court: namespaced provenance annotations (`powl:...`) qualify without
  being listed in static `properties/0`, while execution properties keep strict
  intersection. Runs a real Reactor over a projected POWL model.
  """
  use ExUnit.Case, async: false

  alias AshPPlan.POWL
  alias AshPPlan.Providers.Registry
  alias AshPPlan.Workflow.Runtime

  defmodule WfAdapter do
    @behaviour AshPPlan.Reactor.Adapter
    def id, do: :wf_local
    def available?, do: true
    def ops, do: [:workflow_execute]

    def step(:workflow_execute, options),
      do:
        {:ok,
         {AshPPlan.Reactor.Steps.Telemetry, Keyword.put(options || [], :name, :b10_executed)}}

    def step(op, _options), do: {:error, {:unknown_op, op}}
  end

  defmodule WfExec do
    @behaviour AshPPlan.Provider
    def id, do: :wf_exec
    def capabilities, do: ["workflow.execute"]
    def properties, do: [:compensable]
    def evidence, do: []
    def cost, do: 1
    def qualify(_r, _c), do: :ok

    def realize(_r, _c) do
      {:ok,
       %AshPPlan.Realization{
         capability: "workflow.execute",
         provider: :wf_exec,
         binding: %{adapter: :wf_local, op: :workflow_execute}
       }}
    end
  end

  setup do
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), :wf_local, WfAdapter)
    )

    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:ash_pplan, :extra_adapters, previous) end)
    :ok
  end

  test "annotation properties qualify; execution properties keep strict intersection" do
    reg = Registry.new([WfExec])

    for missing <- [:resumable, :unheard_of] do
      assert {:error,
              %{
                reason: :no_qualified_provider,
                rejected: [{WfExec, {:missing_properties, [^missing]}}]
              }} = Registry.resolve(reg, %{capability: "workflow.execute", properties: [missing]})
    end

    assert {:error, %{reason: :no_qualified_provider}} =
             Registry.resolve(reg, %{
               capability: "workflow.execute",
               properties: [:resumable, "powl:id=a"]
             })

    assert {:ok, %{provider: WfExec, rejected: []}} =
             Registry.resolve(reg, %{
               capability: "workflow.execute",
               properties: ["powl:operator=activity", "powl:id=a"]
             })

    assert {:ok, %{provider: WfExec}} =
             Registry.resolve(reg, %{
               capability: "workflow.execute",
               properties: [:compensable, "powl:id=a"]
             })
  end

  test "end-to-end: projected POWL steps qualify and execute on a real Reactor" do
    assert {:ok, %{steps: steps}} =
             POWL.sequence("s1", [
               POWL.activity("a"),
               POWL.choice("c1", [POWL.activity("b"), POWL.activity("d")])
             ])
             |> AshPPlan.POWL.Project.to_reactor_steps()

    model_src = [name: :wf_b10, tasks: steps]
    assert Enum.all?(steps, &(&1[:capability] == "workflow.execute"))
    assert Enum.any?(steps, fn s -> Enum.any?(s[:properties], &(&1 =~ "powl:id=")) end)

    assert {:ok, r} = Runtime.resolve(model_src, providers: [WfExec])

    assert Enum.all?(
             steps,
             &(r.resolutions[&1[:id]].provider == WfExec and r.resolutions[&1[:id]].rejected == [])
           )

    assert {:ok, %{observation: %{state: :succeeded}}} =
             Runtime.run(model_src, %{}, providers: [WfExec])
  end
end
