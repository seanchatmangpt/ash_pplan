defmodule AshPPlan.StateMachineHardeningTest do
  @moduledoc """
  HARDEN lane: adversarial inputs over `AshPPlan.StateMachine` descriptors,
  FOND transition projection, and `AshPPlan.StateMachine.Charts.render/1,2`
  (including the seeded fuzz matrix).
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.StateMachine
  alias AshPPlan.StateMachine.Charts

  @lifecycle AshPPlan.DescriptorFixtures.MinimalLifecycle
  @charts_resource AshPPlan.StateMachineIntegrationResource
  @plain AshPPlan.DescriptorFixtures.PlainResource

  @garbage_resources [
    nil,
    42,
    1.5,
    "resource",
    "",
    <<0, 255>>,
    :ok,
    :undefined,
    {1, 2},
    {:t},
    [],
    [:a],
    %{},
    %{a: 1},
    {:ok, :nested},
    &String.length/1,
    <<1::1>>
  ]

  @diagram_types [:state, :flow, :gantt, :bogus, nil, 42, "state", {:state}, [:state], %{}]

  describe "from_transitions" do
    test "refuses malformed states, transitions, goals, and wildcards with exact reasons" do
      cases = [
        {fn -> StateMachine.from_transitions([], [%{action: :x, from: :a, to: :b}]) end,
         %{reason: :empty_state_machine}},
        {fn -> StateMachine.from_transitions(:states, [], []) end,
         %{reason: :invalid_state_machine_projection}},
        {fn -> StateMachine.from_transitions([:a], :transitions, []) end,
         %{reason: :invalid_state_machine_projection}},
        {fn -> StateMachine.from_transitions([:a], [], [:a], :not_opts) end,
         %{reason: :invalid_state_machine_projection}},
        {fn -> StateMachine.from_transitions([:a], [:not_a_map], []) end,
         %{reason: :invalid_state_machine_transition}},
        {fn -> StateMachine.from_transitions([:a], [%{action: :x, from: :a}], []) end,
         %{reason: :invalid_state_machine_transition}},
        {fn -> StateMachine.from_transitions([:a], [%{action: :x, from: [:%], to: :a}], []) end,
         %{reason: :unknown_state_in_transition, states: [:%]}},
        {fn -> StateMachine.from_transitions([:a], [%{action: :x, from: nil, to: :a}], []) end,
         %{reason: :unknown_state_in_transition}},
        {fn -> StateMachine.from_transitions([:a], [%{action: :x, from: [], to: :a}], []) end,
         %{reason: :empty_transition_source}},
        {fn -> StateMachine.from_transitions([:a], [%{action: :x, from: :a, to: []}], []) end,
         %{reason: :empty_transition_target}},
        {fn ->
           StateMachine.from_transitions([:a, :b], [%{action: :x, from: :a, to: :b}], [:ghost])
         end, %{reason: :unknown_goal_states, states: [:ghost]}},
        {fn -> StateMachine.from_transitions([:a], [], :a) end,
         %{reason: :invalid_goal_states, goals: :a}},
        {fn -> StateMachine.from_transitions([:a], [], %{a: 1}) end,
         %{reason: :unknown_goal_states}},
        {fn -> StateMachine.from_transitions([:a], [], state: :a) end,
         %{reason: :unknown_goal_states, states: [state: :a]}},
        {fn ->
           StateMachine.from_transitions(
             [:a, :b],
             [%{action: :x, from: :a, to: :b}],
             [],
             wildcard_states: [:a, :b, :ghost]
           )
         end, %{reason: :unknown_wildcard_state, states: [:ghost]}},
        {fn ->
           StateMachine.from_transitions(
             [:a],
             [%{action: :*, from: :a, to: :a}],
             [],
             wildcard_actions: [:*]
           )
         end, %{reason: :wildcard_action_must_be_concrete}},
        {fn -> StateMachine.from_transitions([:a], [%{action: :*, from: :a, to: :a}], []) end,
         %{reason: :wildcard_action_requires_actions}},
        {fn ->
           StateMachine.from_transitions([:a, :b], [%{action: [:x, :*], from: :a, to: :b}], [])
         end, %{reason: :wildcard_action_requires_actions}},
        {fn ->
           StateMachine.from_transitions([:a], [%{action: [:y, :*], from: :a, to: :a}], [])
         end, %{reason: :wildcard_action_requires_actions}}
      ]

      for {call, expected} <- cases do
        assert {:error, error} = call.()

        for {k, v} <- expected do
          assert Map.fetch!(error, k) == v
        end
      end
    end

    test "projects concrete, deduplicated, action-list, wildcard, and empty-transition graphs" do
      assert {:ok, %AshPPlan.FOND{} = concrete} =
               StateMachine.from_transitions(
                 [:a, :a, :b],
                 [
                   %{action: :x, from: :a, to: :b},
                   %{action: :x, from: :a, to: :b}
                 ],
                 [:b, :b]
               )

      assert MapSet.equal?(concrete.goals, MapSet.new([:b]))
      assert concrete.transitions == %{a: %{x: [:b]}, b: %{}}

      assert {:ok, list_exp} =
               StateMachine.from_transitions(
                 [:a, :b],
                 [%{action: [:x, :y], from: :a, to: :b}],
                 []
               )

      assert list_exp.transitions[:a] == %{x: [:b], y: [:b]}

      assert {:ok, star_exp} =
               StateMachine.from_transitions(
                 [:a, :b],
                 [%{action: :*, from: :a, to: :b}],
                 [],
                 wildcard_actions: [:x, :y]
               )

      assert star_exp.transitions[:a] == %{x: [:b], y: [:b]}

      assert {:ok, %AshPPlan.FOND{transitions: %{a: %{}}}} =
               StateMachine.from_transitions([:a], [], [])
    end
  end

  describe "describe_resource, capabilities, from_resource, and possible_next_states" do
    test "refuses non-ash and unconfigured resources; exposes configured lifecycle" do
      for bad <- [URI, "nope", nil] do
        assert {:error, %{reason: :not_an_ash_resource}} = StateMachine.describe_resource(bad)
      end

      assert {:error, %{reason: :not_an_ash_resource}} = StateMachine.capabilities("nope")

      assert {:error, %{reason: :ash_state_machine_not_configured}} =
               StateMachine.describe_resource(@plain)

      assert {:error, %{reason: :ash_state_machine_not_configured}} =
               StateMachine.capabilities(@plain)

      assert {:ok, lifecycle} = StateMachine.describe_resource(@lifecycle)
      assert lifecycle.states == [:draft, :published]
      assert lifecycle.initial_states == [:draft]
      assert [%{action: :publish, from: [:draft], to: [:published]}] = lifecycle.transitions
      assert lifecycle.wildcard_states == [:draft, :published]

      assert {:ok, %{configured: cfg}} = StateMachine.capabilities(@lifecycle)
      assert cfg.possible_next_states? == true
      assert cfg.diagrams? == true
      assert cfg.wildcard_transitions? == false
      assert cfg.deprecated_states_configured? == false

      assert {:ok, fond} = StateMachine.from_resource(@lifecycle, [:published])
      assert MapSet.equal?(fond.goals, MapSet.new([:published]))
      assert fond.transitions[:draft][:publish] == [:published]
    end

    test "possible_next_states validates records/actions and delegates for configured records" do
      assert {:error, %{reason: :invalid_state_machine_record, record: nil}} =
               StateMachine.possible_next_states(nil)

      assert {:error, %{reason: :not_an_ash_resource, resource: URI}} =
               StateMachine.possible_next_states(%URI{})

      rec = struct(@lifecycle, state: :draft)

      assert {:error, %{reason: :unknown_state_machine_action}} =
               StateMachine.possible_next_states(rec, nil)

      assert {:error, %{reason: :invalid_state_machine_action}} =
               StateMachine.possible_next_states(rec, "publish")

      assert {:error, %{reason: :unknown_state_machine_action}} =
               StateMachine.possible_next_states(rec, :no_such_action)

      assert {:ok, [:published]} = StateMachine.possible_next_states(rec)
      assert {:ok, [:published]} = StateMachine.possible_next_states(rec, :publish)
    end
  end

  describe "Charts.render/1,2 and seeded fuzz matrix" do
    test "renders state/flow/default diagrams and refuses unsupported types and bad resources" do
      assert {:ok, state} = Charts.render(@lifecycle, :state)
      assert state =~ "stateDiagram-v2" and state =~ "draft" and state =~ "published"
      assert {:ok, ^state} = Charts.render(@lifecycle)

      assert {:ok, flow} = Charts.render(@lifecycle, :flow)
      assert flow =~ "flowchart TD" and flow =~ "draft"

      assert {:error, %{reason: :ash_state_machine_not_configured}} =
               Charts.render(@plain, :state)

      assert {:error, %{reason: :not_an_ash_resource}} = Charts.render("resource")

      for type <- @diagram_types do
        result = Charts.render(@charts_resource, type)

        cond do
          type == :state ->
            assert {:ok, "stateDiagram-v2" <> _} = result

          type == :flow ->
            assert {:ok, "flowchart TD" <> _} = result

          true ->
            assert {:error,
                    %{reason: :unsupported_diagram_type, type: ^type, supported: [:state, :flow]}} =
                     result
        end
      end
    end

    test "garbage resources and random non-resource atoms refuse typed and deterministically" do
      rng = fn ->
        :rand.seed(:exsss, {77, 500_000, 400_000})
        fn n -> :rand.uniform(n) - 1 end
      end

      r = rng.()

      for term <- [self() | @garbage_resources] do
        type = Enum.at(@diagram_types, r.(length(@diagram_types)))

        if is_atom(term) and type not in [:state, :flow] do
          assert {:error,
                  %{reason: :unsupported_diagram_type, type: ^type, supported: [:state, :flow]}} =
                   Charts.render(term, type)
        else
          assert {:error, %{reason: :not_an_ash_resource, resource: ^term}} =
                   Charts.render(term, type)
        end
      end

      random_atoms = for i <- 1..100, do: String.to_atom("fuzz_charts_#{i}_#{r.(1000)}")

      for a <- random_atoms do
        assert {:error, %{reason: :not_an_ash_resource}} = Charts.render(a)

        for type <- [:state, :flow] do
          assert {:error, %{reason: :not_an_ash_resource}} = Charts.render(a, type)
        end
      end

      replay = fn ->
        r2 = rng.()
        pool = @garbage_resources

        for _ <- 1..100 do
          Charts.render(
            Enum.at(pool, r2.(length(pool))),
            Enum.at(@diagram_types, r2.(length(@diagram_types)))
          )
        end
      end

      assert replay.() == replay.()
    end
  end
end
