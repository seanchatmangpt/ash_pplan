defmodule AshPPlan.Catalog.InputAdmissionTest do
  @moduledoc """
  Chicago court for `AshPPlan.Catalog.InputAdmission`: every law has an
  admitting row and a refusing row.
  """
  use ExUnit.Case, async: true

  alias AshPPlan.Catalog.InputAdmission
  alias AshPPlan.Catalog.InputAdmission.Refused

  doctest InputAdmission

  @step "https://w3id.org/ash-pplan#EmailIngestStep"
  @uuid "123e4567-e89b-12d3-a456-426614174000"

  # {name, spec, admitting_input, refusing_input, expected_violation}
  @table [
    {"required_missing", %{"a" => %{type: :string, required: true}}, %{"a" => "x"}, %{},
     %{var: "a", law: :required_missing, got: nil}},
    {"type integer", %{"n" => %{type: :integer}}, %{"n" => 3}, %{"n" => "3"},
     %{var: "n", law: :type, got: "3"}},
    {"type string", %{"s" => %{type: :string}}, %{"s" => "hi"}, %{"s" => 7},
     %{var: "s", law: :type, got: 7}},
    {"type uuid", %{"id" => %{type: :uuid}}, %{"id" => @uuid},
     %{"id" => "123e4567-e89b-12d3-a456-42661417400g"},
     %{var: "id", law: :type, got: "123e4567-e89b-12d3-a456-42661417400g"}},
    {"type uuid length", %{"id" => %{type: :uuid}}, %{"id" => @uuid}, %{"id" => "123e4567"},
     %{var: "id", law: :type, got: "123e4567"}},
    {"type boolean literal", %{"b" => %{type: :boolean}}, %{"b" => false}, %{"b" => "yes"},
     %{var: "b", law: :type, got: "yes"}},
    {"type boolean string", %{"b" => %{type: :boolean}}, %{"b" => "true"}, %{"b" => 1},
     %{var: "b", law: :type, got: 1}},
    {"type enum", %{"e" => %{type: :enum, values: ["a", "b"]}}, %{"e" => "a"}, %{"e" => 1},
     %{var: "e", law: :type, got: 1}},
    {"min", %{"n" => %{type: :integer, min: 2}}, %{"n" => 2}, %{"n" => 1},
     %{var: "n", law: :min, got: 1}},
    {"max", %{"n" => %{type: :integer, max: 2}}, %{"n" => 2}, %{"n" => 3},
     %{var: "n", law: :max, got: 3}},
    {"min_length", %{"t" => %{type: :string, min_length: 1}}, %{"t" => "hvac"}, %{"t" => ""},
     %{var: "t", law: :min_length, got: ""}},
    {"pattern string", %{"c" => %{type: :string, pattern: "^[A-Z]{3}$"}}, %{"c" => "ABC"},
     %{"c" => "abc"}, %{var: "c", law: :pattern, got: "abc"}},
    {"pattern regex", %{"c" => %{type: :string, pattern: ~r/^\d+$/}}, %{"c" => "42"},
     %{"c" => "4x"}, %{var: "c", law: :pattern, got: "4x"}},
    {"enum", %{"m" => %{type: :enum, values: ["fast", "slow"]}}, %{"m" => "fast"},
     %{"m" => "medium"}, %{var: "m", law: :enum, got: "medium"}},
    {"has_value", %{"k" => %{type: :string, has_value: "intake"}}, %{"k" => "intake"},
     %{"k" => "other"}, %{var: "k", law: :has_value, got: "other"}}
  ]

  test "every admission law admits its valid row and refuses its invalid row" do
    for {name, spec, admit_input, refuse_input, violation} <- @table do
      assert :ok == InputAdmission.admit(@step, admit_input, spec), "admit failed: #{name}"

      assert {:error, {:input_refused, violations}} =
               InputAdmission.admit(@step, refuse_input, spec)

      assert violation in violations, "refuse failed for #{name}: #{inspect(violations)}"
    end
  end

  test "key lookup, normalization, ordering, short-circuit, and admit!/3" do
    assert :ok ==
             InputAdmission.admit(@step, %{count: 1}, %{
               "count" => %{type: :integer, required: true}
             })

    assert {:error, {:input_refused, [%{law: :required_missing}]}} =
             InputAdmission.admit(@step, %{}, %{
               "definitely_not_an_existing_atom_zz9" => %{type: :integer, required: true}
             })

    assert :ok == InputAdmission.admit(@step, %{}, %{"x" => %{type: :integer}})

    bool_spec = %{"b" => %{type: :boolean, has_value: true}}
    assert :ok == InputAdmission.admit(@step, %{"b" => "true"}, bool_spec)

    assert {:error, {:input_refused, [%{var: "b", law: :has_value, got: false}]}} =
             InputAdmission.admit(@step, %{"b" => "false"}, bool_spec)

    assert :ok ==
             InputAdmission.admit(@step, %{"m" => :fast}, %{
               "m" => %{type: :enum, values: ["fast"]}
             })

    multi_spec = %{
      "z" => %{type: :integer, required: true},
      "a" => %{type: :integer, min: 5, max: 3}
    }

    assert {:error,
            {:input_refused,
             [
               %{var: "a", law: :min, got: 4},
               %{var: "a", law: :max, got: 4},
               %{var: "z", law: :required_missing, got: nil}
             ]}} = InputAdmission.admit(@step, %{"a" => 4}, multi_spec)

    assert {:error, {:input_refused, [%{var: "n", law: :type, got: "x"}]}} =
             InputAdmission.admit(@step, %{"n" => "x"}, %{"n" => %{type: :integer, min: 10}})

    assert :ok == InputAdmission.admit!(@step, %{"n" => 1}, %{"n" => %{type: :integer}})

    err =
      assert_raise Refused, fn ->
        InputAdmission.admit!(@step, %{}, %{"n" => %{type: :integer, required: true}})
      end

    assert err.step_iri == @step
    assert err.violations == [%{var: "n", law: :required_missing, got: nil}]
    assert Exception.message(err) =~ "n:required_missing"
  end

  describe "hardening against challenger bypasses" do
    test "invalid specs, keys, structs, and dual string+atom collisions refuse typed" do
      spec_cases = [
        {%{"trade" => %{type: :string, required: true, min_len: 1}}, %{"trade" => "hvac"},
         %{var: "trade", law: :invalid_spec, got: {:unknown_keys, [:min_len]}}},
        {%{"x" => %{type: :float}}, %{"x" => 1.5},
         %{var: "x", law: :invalid_spec, got: {:invalid_type, :float}}},
        {%{"x" => %{type: :float}}, %{},
         %{var: "x", law: :invalid_spec, got: {:invalid_type, :float}}},
        {%{"t" => %{type: :string, min_length: -1}}, %{"t" => "a"},
         %{var: "t", law: :invalid_spec}},
        {%{"t" => %{type: :string, pattern: "[bad"}}, %{"t" => "a"},
         %{var: "t", law: :invalid_spec}},
        {%{"t" => :not_a_map}, %{"t" => "a"}, %{var: "t", law: :invalid_spec}},
        {%{t: %{type: :integer}}, %{"t" => 1}, %{var: "t", law: :invalid_spec}},
        {%{{:bad, :key} => %{type: :integer}}, %{},
         %{var: "{:bad, :key}", law: :invalid_spec, got: {:invalid_var_name, {:bad, :key}}}},
        {%{%{nested: 1} => %{type: :string}}, %{},
         %{var: "%{nested: 1}", law: :invalid_spec, got: {:invalid_var_name, %{nested: 1}}}}
      ]

      for {spec, input, expected} <- spec_cases do
        assert {:error, {:input_refused, [v]}} = InputAdmission.admit(@step, input, spec)
        assert Map.take(v, Map.keys(expected)) == expected
      end

      for bad_spec <- [MapSet.new(), MapSet.new(["a"]), URI.parse("https://example.com")] do
        assert {:error,
                {:input_refused, [%{var: "__spec__", law: :invalid_spec, got: ^bad_spec}]}} =
                 InputAdmission.admit(@step, %{}, bad_spec)
      end

      for bad_input <- [MapSet.new(), URI.parse("https://example.com"), ~D[2026-11-17]] do
        assert {:error, {:input_refused, [%{var: "__input__", law: :type, got: ^bad_input}]}} =
                 InputAdmission.admit(@step, bad_input, %{
                   "n" => %{type: :integer, required: true}
                 })
      end

      nte_spec = %{"nte_cents" => %{type: :integer, required: true, min: 1}}

      assert {:error,
              {:input_refused,
               [%{var: "nte_cents", law: :ambiguous_key, got: %{string: 1, atom: -999}}]}} =
               InputAdmission.admit(@step, %{"nte_cents" => 1, nte_cents: -999}, nte_spec)

      assert {:error, {:input_refused, [%{var: "nte_cents", law: :ambiguous_key}]}} =
               InputAdmission.admit(@step, %{"nte_cents" => 100, nte_cents: 100}, nte_spec)

      assert :ok == InputAdmission.admit(@step, %{nte_cents: 100}, nte_spec)
    end

    test "regex anchoring blocks trailing newline, (?m), and top-level alternation bypasses" do
      valid_hash = String.duplicate("a", 64)
      newline_hash = valid_hash <> "\n"

      cases = [
        {"arrival_selfie_hash", "^[0-9a-f]{64}$", [valid_hash], [newline_hash]},
        {"digits", ~r/^\d+$/, ["42"], ["42\n"]},
        {"digits", ~r/^\d+$/m, ["42"], ["42\n"]},
        {"d", "(?m)^\\d+$", ["42"], ["42\n"]},
        {"a", ~r/(?m)^a$/, ["a"], ["b\na\nc"]},
        {"h", "(?m)^[0-9a-f]{64}$", [valid_hash], [newline_hash]},
        {"x", "^a|b$", ["a", "b"], ["a\nanything", "anything\nb", "a_evil", "evil_b"]}
      ]

      for {var, pattern, goods, bads} <- cases do
        spec = %{var => %{type: :string, required: true, pattern: pattern}}
        for g <- goods, do: assert(:ok == InputAdmission.admit(@step, %{var => g}, spec))

        for b <- bads do
          assert {:error, {:input_refused, [%{var: ^var, law: :pattern, got: ^b}]}} =
                   InputAdmission.admit(@step, %{var => b}, spec)
        end
      end
    end

    test "enum rejects nil/booleans as :type and refuses missing/empty :values" do
      spec = %{"provenance" => %{type: :enum, required: true, values: ["real", "pdf_ingest"]}}

      for bad <- [nil, true, false] do
        assert {:error, {:input_refused, [%{var: "provenance", law: :type, got: ^bad}]}} =
                 InputAdmission.admit(@step, %{"provenance" => bad}, spec)
      end

      for {bad_spec, val} <- [
            {%{"provenance" => %{type: :enum, required: true}}, :anything},
            {%{"provenance" => %{type: :enum, required: true}}, nil},
            {%{"provenance" => %{type: :enum, values: []}}, "real"}
          ] do
        assert {:error, {:input_refused, [%{var: "provenance", law: :invalid_spec}]}} =
                 InputAdmission.admit(@step, %{"provenance" => val}, bad_spec)
      end
    end
  end

  describe "canonical 8-variable WorkOrder input spec" do
    @valid_full %{
      "nte_cents" => 25_000,
      "quote_minutes" => 45,
      "trade" => "plumbing",
      "client_id" => @uuid,
      "provider_id" => "22222222-2222-2222-2222-222222222222",
      "site_id" => "33333333-3333-3333-3333-333333333333",
      "tenant_id" => "tenant-alpha",
      "provenance" => "real"
    }

    @valid_minimal %{
      "nte_cents" => 1,
      "trade" => "hvac",
      "client_id" => @uuid,
      "tenant_id" => "tenant-alpha",
      "provenance" => "pdf_ingest"
    }

    test "admits valid full, minimal, and all 4 provenance values; refuses all invalid vars" do
      spec = InputAdmission.work_order_input_spec()
      assert :ok == InputAdmission.admit(@step, @valid_full, spec)
      assert :ok == InputAdmission.admit(@step, @valid_minimal, spec)

      for prov <- [
            "real",
            "simulated",
            "stub",
            "pdf_ingest",
            :real,
            :simulated,
            :stub,
            :pdf_ingest
          ] do
        assert :ok == InputAdmission.admit(@step, %{@valid_minimal | "provenance" => prov}, spec)
      end

      bad_cases = [
        {"nte_cents", 0, %{var: "nte_cents", law: :min, got: 0}},
        {"quote_minutes", 0, %{var: "quote_minutes", law: :min, got: 0}},
        {"trade", "", %{var: "trade", law: :min_length, got: ""}},
        {"tenant_id", "", %{var: "tenant_id", law: :min_length, got: ""}},
        {"client_id", "bad", %{var: "client_id", law: :type}},
        {"provider_id", "bad", %{var: "provider_id", law: :type}},
        {"site_id", "bad", %{var: "site_id", law: :type}},
        {"provenance", "llm_magic", %{var: "provenance", law: :enum, got: "llm_magic"}},
        {"provenance", nil, %{var: "provenance", law: :type, got: nil}}
      ]

      for {field, val, expected} <- bad_cases do
        assert {:error, {:input_refused, [v]}} =
                 InputAdmission.admit(@step, Map.put(@valid_minimal, field, val), spec)

        assert Map.take(v, Map.keys(expected)) == expected
      end
    end
  end

  describe "AshPPlan.execute/5 and AshPPlan.Action.Run :input_spec enforcement" do
    @work_order_plan "https://w3id.org/ash-pplan#WorkOrderLifecycle"
    @work_order_steps [
      "https://w3id.org/ash-pplan#IngestMultimodal",
      "https://w3id.org/ash-pplan#ValidateFailClosedGates",
      "https://w3id.org/ash-pplan#FanoutProviders",
      "https://w3id.org/ash-pplan#AwaitTechArrival",
      "https://w3id.org/ash-pplan#SettleWorkOrder"
    ]

    defmodule CountingStep do
      use Reactor.Step

      @impl true
      def run(%{input: input}, context, _options) do
        if pid = Map.get(input, :notify_pid) || Map.get(context, :notify_pid) do
          send(pid, {:step_executed, context.ash_pplan.step_iri})
        end

        {:ok, context.ash_pplan.step_iri}
      end
    end

    test "AshPPlan.execute/5 refuses bad input/spec before running any step and admits valid input" do
      handlers = Map.new(@work_order_steps, &{&1, CountingStep})
      spec = InputAdmission.work_order_input_spec()

      assert {:error, %AshPPlan.Compiler.Error{reason: :input_refused, details: details}} =
               AshPPlan.execute(
                 @work_order_plan,
                 handlers,
                 %{"nte_cents" => -999, "provenance" => "bogus"},
                 %{notify_pid: self()},
                 input_spec: spec
               )

      assert details.plan_iri == @work_order_plan
      assert Enum.any?(details.violations, &(&1.var == "nte_cents" and &1.law == :min))
      assert Enum.any?(details.violations, &(&1.var == "provenance" and &1.law == :enum))

      for bad_input <- [nil, MapSet.new(), URI.parse("https://example.com")] do
        assert {:error,
                %AshPPlan.Compiler.Error{
                  reason: :input_refused,
                  details: %{violations: [%{var: "__input__", law: :type, got: ^bad_input}]}
                }} =
                 AshPPlan.execute(@work_order_plan, handlers, bad_input, %{}, input_spec: spec)
      end

      for bad_spec <- [
            :not_a_map,
            MapSet.new(),
            MapSet.new(["a"]),
            URI.parse("https://example.com")
          ] do
        assert {:error, %AshPPlan.Compiler.Error{reason: :invalid_input_spec}} =
                 AshPPlan.execute(@work_order_plan, handlers, %{}, %{}, input_spec: bad_spec)
      end

      refute_received {:step_executed, _}

      valid_input = %{
        "nte_cents" => 15_000,
        "trade" => "plumbing",
        "client_id" => @uuid,
        "tenant_id" => "tenant-alpha",
        "provenance" => "pdf_ingest"
      }

      assert {{:ok, _}, %{status: :succeeded}} =
               AshPPlan.execute(@work_order_plan, handlers, valid_input, %{notify_pid: self()},
                 input_spec: spec
               )

      assert_receive {:step_executed, "https://w3id.org/ash-pplan#IngestMultimodal"}
    end

    defmodule InputSpecDomain do
      @moduledoc false
      use Ash.Domain, validate_config_inclusion?: false

      resources do
        resource AshPPlan.Catalog.InputAdmissionTest.InputSpecResource
      end
    end

    defmodule InputSpecResource do
      @moduledoc false
      use Ash.Resource,
        domain: AshPPlan.Catalog.InputAdmissionTest.InputSpecDomain,
        data_layer: Ash.DataLayer.Ets

      alias AshPPlan.Catalog.InputAdmission
      alias AshPPlan.Catalog.InputAdmissionTest.CountingStep

      @plan "https://w3id.org/ash-pplan#WorkOrderLifecycle"

      ets do
        private? true
      end

      attributes do
        uuid_primary_key :id
      end

      actions do
        defaults [:read]

        action :run_with_spec, :map do
          argument :plan_iri, :string, allow_nil?: false
          argument :input, :term

          run {AshPPlan.Action.Run,
               plans: [@plan],
               handlers: %{
                 "https://w3id.org/ash-pplan#IngestMultimodal" => CountingStep,
                 "https://w3id.org/ash-pplan#ValidateFailClosedGates" => CountingStep,
                 "https://w3id.org/ash-pplan#FanoutProviders" => CountingStep,
                 "https://w3id.org/ash-pplan#AwaitTechArrival" => CountingStep,
                 "https://w3id.org/ash-pplan#SettleWorkOrder" => CountingStep
               },
               input_spec: InputAdmission.work_order_input_spec()}
        end
      end
    end

    defp run_with_spec(input) do
      InputSpecResource
      |> Ash.ActionInput.for_action(:run_with_spec, %{
        plan_iri: @work_order_plan,
        input: input
      })
      |> Ash.run_action()
    end

    defp refusal!({:error, error}) do
      assert [%AshPPlan.Action.Run.Refusal{} = refusal] =
               error |> Ash.Error.to_error_class() |> Map.fetch!(:errors)

      refusal
    end

    test "AshPPlan.Action.Run enforces :input_spec option fail-closed" do
      handlers = Map.new(@work_order_steps, &{&1, CountingStep})

      # Valid :input_spec cases enter through the real Ash action boundary.
      assert %AshPPlan.Action.Run.Refusal{reason: :input_refused, details: details} =
               refusal!(run_with_spec(%{"nte_cents" => 0}))

      assert details.plan_iri == @work_order_plan
      assert Enum.any?(details.violations, &(&1.var == "nte_cents" and &1.law == :min))

      for bad_input <- [MapSet.new(), URI.parse("https://example.com")] do
        assert %AshPPlan.Action.Run.Refusal{
                 reason: :input_refused,
                 details: %{violations: [%{var: "__input__", law: :type, got: ^bad_input}]}
               } = refusal!(run_with_spec(bad_input))
      end

      # Runtime-varied invalid :input_spec server options cannot be varied via a single
      # compile-time DSL action; pass a real %Ash.ActionInput{} to Action.Run.run/3.
      invalid_input =
        Ash.ActionInput.for_action(InputSpecResource, :run_with_spec, %{
          plan_iri: @work_order_plan,
          input: %{"nte_cents" => 0}
        })

      for bad_spec <- [
            :invalid,
            MapSet.new(),
            MapSet.new(["a"]),
            URI.parse("https://example.com")
          ] do
        assert {:error,
                %AshPPlan.Action.Run.Refusal{
                  reason: :invalid_action_options,
                  details: %{option: :input_spec}
                }} =
                 AshPPlan.Action.Run.run(
                   invalid_input,
                   [plans: [@work_order_plan], handlers: handlers, input_spec: bad_spec],
                   %{}
                 )
      end

      refute_received {:step_executed, _}

      assert {:ok, %{outcome: {:ok, _}, receipt: %{status: :succeeded}}} =
               run_with_spec(%{
                 "nte_cents" => 15_000,
                 "trade" => "hvac",
                 "client_id" => @uuid,
                 "tenant_id" => "tenant-alpha",
                 "provenance" => "real"
               })
    end
  end
end
