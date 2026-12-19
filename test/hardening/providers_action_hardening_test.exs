defmodule AshPPlan.Hardening.ProvidersActionHardeningTest do
  @moduledoc """
  HARDEN lane: typed-refusal law over `AshPPlan.Providers.Qualify`,
  `AshPPlan.Providers.Registry`, and `AshPPlan.Action.Run`.
  """

  use ExUnit.Case, async: false

  alias AshPPlan.Action.Run
  alias AshPPlan.Action.Run.Refusal
  alias AshPPlan.Providers.{Qualify, Registry}

  defmodule RaisingAdapter do
    def available?, do: raise("boom")
  end

  defmodule OkAdapter do
    def available?, do: true
  end

  describe "Qualify.check/6" do
    test "refuses malformed requirement, context, capabilities, properties, evidence, and :do" do
      cases = [
        {{nil, %{}, ["File.Write"], [], []}, :invalid_requirement},
        {{%{capability: "File.Write"}, :garbage, ["File.Write"], [], []}, :invalid_requirement},
        {{%{capability: "File.Write"}, %{}, :garbage, [], []}, :invalid_requirement},
        {{%{capability: "File.Write", properties: :fast}, %{}, ["File.Write"], [], []},
         {:missing_properties, [:fast]}},
        {{%{capability: "File.Write", evidence: :audit}, %{}, ["File.Write"], [], []},
         {:missing_evidence, [:audit]}},
        {{%{capability: "File.Write", authority: :do}, %{}, ["File.Write"], [], []},
         {:authority_exceeds_ceiling, :do}}
      ]

      for {{req, ctx, caps, props, ev}, expected} <- cases do
        assert {:error, ^expected} = Qualify.check(req, ctx, caps, props, ev, [:construct])
      end
    end
  end

  describe "Qualify.realize/4 and adapter_available/1" do
    test "refuses malformed binding tables and options; admits well-formed keyword options" do
      for table <- [:not_a_map, %{"File.Write" => :junk}, %{"File.Write" => {:a, :b}}] do
        assert {:error, {:invalid_binding_entry, _}} =
                 Qualify.realize(%{capability: "File.Write"}, :p, table, [])
      end

      assert {:error, {:invalid_options, [:not_kw]}} =
               Qualify.realize(
                 %{capability: "File.Write", options: [:not_kw]},
                 :p,
                 %{"File.Write" => {SomeAdapter, :file_write, []}},
                 []
               )

      assert {:ok, %AshPPlan.Realization{options: [timeout: 5]}} =
               Qualify.realize(
                 %{capability: "File.Write", options: [timeout: 5]},
                 :p,
                 %{"File.Write" => {SomeAdapter, :file_write, [timeout: 1]}},
                 []
               )
    end

    test "adapter_available contains non-atoms and raising callbacks" do
      assert {:error, {:unsupported, :reactor_process_unavailable}} =
               Qualify.adapter_available("NotAModule")

      assert {:error, {:unsupported, :reactor_process_unavailable}} =
               Qualify.adapter_available(RaisingAdapter)

      assert :ok = Qualify.adapter_available(OkAdapter)
    end
  end

  describe "Registry.resolve/3 and real generated providers" do
    test "malformed requirement/context and empty registry refuse typed" do
      assert {:error, %{detail: :invalid_requirement_or_context}} =
               Registry.resolve(Registry.new([String]), "not a requirement")

      assert {:error, %{detail: :invalid_requirement_or_context}} =
               Registry.resolve(Registry.new([String]), %{capability: "File.Write"}, :garbage)

      assert {:error, %{reason: :no_qualified_provider}} = Registry.resolve(Registry.new([]), nil)

      assert {:error, %{reason: :no_qualified_provider, rejected: []}} =
               Registry.resolve(Registry.new([]), %{capability: "File.Write"})
    end

    test "real generated providers resolve File.Write and contain garbage properties" do
      reg = Registry.default()
      assert {:ok, %{provider: provider}} = Registry.resolve(reg, %{capability: "File.Write"})
      assert provider in AshPPlan.Providers.Index.modules()

      first = hd(AshPPlan.Providers.Index.modules())

      assert {:error, reason} =
               first.qualify(%{capability: "File.Write", properties: :garbage}, %{})

      assert is_atom(reason) or (is_tuple(reason) and is_atom(elem(reason, 0)))
    end
  end

  describe "Action.Run boundary refusals" do
    @plan "https://w3id.org/ash-pplan#SubscriptionRenewal"
    @resource AshPPlan.Test.PlanRunResource

    defp call_run(arguments, opts) do
      Run.run(
        %{arguments: arguments, resource: @resource, action: %{touches_resources: []}},
        opts,
        %{}
      )
    end

    test "invalid invocation shapes and server options refuse typed" do
      assert {:error, %Refusal{reason: :invalid_action_invocation}} =
               Run.run(:not_a_map, [], %{})

      assert {:error, %Refusal{reason: :invalid_action_invocation}} =
               Run.run(%{arguments: %{}}, :not_a_list, %{})

      for opts <- [
            [handlers: :not_a_map],
            [handlers: 1],
            [plans: "not_a_list"],
            [plans: [1, 2]],
            [allow_halt?: "yes"],
            [reactor_options: :not_a_list],
            [reactor_options: [1, 2]]
          ] do
        assert {:error, %Refusal{reason: :invalid_action_options, details: %{option: opt}}} =
                 call_run(%{plan_iri: @plan, input: %{}}, opts)

        assert opt in [:handlers, :plans, :allow_halt?, :reactor_options]
      end
    end

    test "missing/invalid arguments, allowlist, and caller handlers refuse typed" do
      assert {:error, %Refusal{reason: :missing_action_argument, details: %{argument: :plan_iri}}} =
               call_run(%{handlers: %{}, input: %{}}, [])

      assert {:error, %Refusal{reason: :missing_action_argument, details: %{argument: :input}}} =
               call_run(%{plan_iri: @plan}, handlers: %{@plan => AshPPlan.Test.Steps.Emit})

      assert {:error,
              %Refusal{reason: :invalid_action_arguments, details: %{argument: :plan_iri}}} =
               call_run(%{plan_iri: 123, input: nil}, [])

      assert {:error, %Refusal{reason: :invalid_action_arguments}} =
               call_run(%{plan_iri: "e", input: %{}, handlers: :garbage}, [])

      assert {:error, %Refusal{reason: :plan_not_allowed}} =
               call_run(%{plan_iri: "https://example.com#nope", input: %{}}, plans: ["y"])

      assert {:error, %Refusal{reason: :handlers_argument_refused}} =
               call_run(%{plan_iri: @plan, handlers: %{}}, handlers: %{})
    end
  end
end
