defmodule AshPPlan.Catalog.InputAdmissionTest do
  @moduledoc """
  Chicago court for `AshPPlan.Catalog.InputAdmission`: every law has an
  admitting row and a refusing row. A law whose refusing row cannot produce a
  violation is a vacuous court and this file fails.

  Mutation note (which clause removal flips which test):

    * delete `admit_var(name, :absent, ...)` required branch -> `required_missing` refuse row
    * delete `type_ok?(:integer ...)` -> `type integer` refuse row (and admit row crashes)
    * delete byte_size/regex guard in `type_ok?(:uuid ...)` -> `type uuid` refuse row
    * delete `"true"/"false"` from `type_ok?(:boolean ...)` -> `type boolean string` admit row
    * delete `check_min` first clause -> `min` refuse row
    * delete `check_max` first clause -> `max` refuse row
    * delete `check_pattern` first clause -> `pattern string` / `pattern regex` refuse rows
    * delete `check_enum` first clause -> `enum` refuse row
    * delete `check_has_value` first clause -> `has_value` refuse row
    * delete `fetch_atom` -> `atom keys` admit row (reads as required_missing)
    * delete `Enum.sort_by` in `admit/3` -> `multiple violations ordered` test
    * delete `raise Refused` in `admit!/3` -> `admit! raises` test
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

  for {name, spec, admit_input, refuse_input, violation} <- @table do
    @spec_row spec
    @admit_input admit_input
    @refuse_input refuse_input
    @violation violation
    @row_name name

    test "law #{name}: admits" do
      assert :ok == InputAdmission.admit(@step, @admit_input, @spec_row)
    end

    test "law #{name}: refuses" do
      assert {:error, {:input_refused, violations}} =
               InputAdmission.admit(@step, @refuse_input, @spec_row)

      assert @violation in violations
      assert match?([_ | _], violations), "court for #{@row_name} could not refuse: VACUOUS"
    end
  end

  test "atom keys are accepted" do
    spec = %{"count" => %{type: :integer, required: true}}
    assert :ok == InputAdmission.admit(@step, %{count: 1}, spec)
  end

  test "unknown atom-named variable is absent, not minted" do
    spec = %{"definitely_not_an_existing_atom_zz9" => %{type: :integer, required: true}}

    assert {:error, {:input_refused, [%{law: :required_missing}]}} =
             InputAdmission.admit(@step, %{}, spec)
  end

  test "optional absent variable admits" do
    assert :ok == InputAdmission.admit(@step, %{}, %{"x" => %{type: :integer}})
  end

  test "boolean string normalizes before has_value" do
    spec = %{"b" => %{type: :boolean, has_value: true}}
    assert :ok == InputAdmission.admit(@step, %{"b" => "true"}, spec)

    assert {:error, {:input_refused, [%{var: "b", law: :has_value, got: false}]}} =
             InputAdmission.admit(@step, %{"b" => "false"}, spec)
  end

  test "enum accepts atom value against string values" do
    spec = %{"m" => %{type: :enum, values: ["fast"]}}
    assert :ok == InputAdmission.admit(@step, %{"m" => :fast}, spec)
  end

  test "multiple violations ordered by var name, all laws reported" do
    spec = %{
      "z" => %{type: :integer, required: true},
      "a" => %{type: :integer, min: 5, max: 3}
    }

    assert {:error, {:input_refused, violations}} = InputAdmission.admit(@step, %{"a" => 4}, spec)

    assert violations == [
             %{var: "a", law: :min, got: 4},
             %{var: "a", law: :max, got: 4},
             %{var: "z", law: :required_missing, got: nil}
           ]
  end

  test "type violation short-circuits the other laws" do
    spec = %{"n" => %{type: :integer, min: 10}}

    assert {:error, {:input_refused, [%{var: "n", law: :type, got: "x"}]}} =
             InputAdmission.admit(@step, %{"n" => "x"}, spec)
  end

  test "admit! returns :ok on admission" do
    assert :ok == InputAdmission.admit!(@step, %{"n" => 1}, %{"n" => %{type: :integer}})
  end

  test "admit! raises Refused carrying step and violations" do
    spec = %{"n" => %{type: :integer, required: true}}

    err = assert_raise Refused, fn -> InputAdmission.admit!(@step, %{}, spec) end
    assert err.step_iri == @step
    assert err.violations == [%{var: "n", law: :required_missing, got: nil}]
    assert Exception.message(err) =~ "n:required_missing"
  end

  describe "hardening against challenger bypasses" do
    test "unknown var_spec keys are refused as :invalid_spec (never silently ignored)" do
      spec = %{"trade" => %{type: :string, required: true, min_len: 1}}

      assert {:error,
              {:input_refused,
               [%{var: "trade", law: :invalid_spec, got: {:unknown_keys, [:min_len]}}]}} =
               InputAdmission.admit(@step, %{"trade" => "hvac"}, spec)
    end

    test "unknown :type returns typed :invalid_spec refusal (never raises FunctionClauseError)" do
      spec = %{"x" => %{type: :float}}

      assert {:error,
              {:input_refused, [%{var: "x", law: :invalid_spec, got: {:invalid_type, :float}}]}} =
               InputAdmission.admit(@step, %{"x" => 1.5}, spec)

      assert {:error,
              {:input_refused, [%{var: "x", law: :invalid_spec, got: {:invalid_type, :float}}]}} =
               InputAdmission.admit(@step, %{}, spec)
    end

    test "invalid min_length, invalid pattern, non-map var_spec, and atom spec keys refuse typed" do
      assert {:error, {:input_refused, [%{var: "t", law: :invalid_spec}]}} =
               InputAdmission.admit(@step, %{"t" => "a"}, %{
                 "t" => %{type: :string, min_length: -1}
               })

      assert {:error, {:input_refused, [%{var: "t", law: :invalid_spec}]}} =
               InputAdmission.admit(@step, %{"t" => "a"}, %{
                 "t" => %{type: :string, pattern: "[bad"}
               })

      assert {:error, {:input_refused, [%{var: "t", law: :invalid_spec}]}} =
               InputAdmission.admit(@step, %{"t" => "a"}, %{"t" => :not_a_map})

      assert {:error, {:input_refused, [%{var: "t", law: :invalid_spec}]}} =
               InputAdmission.admit(@step, %{"t" => 1}, %{t: %{type: :integer}})
    end

    test "regex pattern refuses trailing newline bypass on string patterns and Regex structs" do
      sha_spec = %{
        "arrival_selfie_hash" => %{type: :string, required: true, pattern: "^[0-9a-f]{64}$"}
      }

      valid_hash = String.duplicate("a", 64)
      newline_hash = valid_hash <> "\n"

      assert :ok == InputAdmission.admit(@step, %{"arrival_selfie_hash" => valid_hash}, sha_spec)

      assert {:error,
              {:input_refused, [%{var: "arrival_selfie_hash", law: :pattern, got: ^newline_hash}]}} =
               InputAdmission.admit(@step, %{"arrival_selfie_hash" => newline_hash}, sha_spec)

      regex_spec = %{"digits" => %{type: :string, pattern: ~r/^\d+$/}}
      assert :ok == InputAdmission.admit(@step, %{"digits" => "42"}, regex_spec)

      assert {:error, {:input_refused, [%{var: "digits", law: :pattern, got: "42\n"}]}} =
               InputAdmission.admit(@step, %{"digits" => "42\n"}, regex_spec)

      multiline_regex_spec = %{"digits" => %{type: :string, pattern: ~r/^\d+$/m}}

      assert {:error, {:input_refused, [%{var: "digits", law: :pattern, got: "42\n"}]}} =
               InputAdmission.admit(@step, %{"digits" => "42\n"}, multiline_regex_spec)
    end

    test "enum rejects nil and booleans with :type, and refuses missing/empty :values" do
      spec = %{"provenance" => %{type: :enum, required: true, values: ["real", "pdf_ingest"]}}

      assert {:error, {:input_refused, [%{var: "provenance", law: :type, got: nil}]}} =
               InputAdmission.admit(@step, %{"provenance" => nil}, spec)

      assert {:error, {:input_refused, [%{var: "provenance", law: :type, got: true}]}} =
               InputAdmission.admit(@step, %{"provenance" => true}, spec)

      assert {:error, {:input_refused, [%{var: "provenance", law: :type, got: false}]}} =
               InputAdmission.admit(@step, %{"provenance" => false}, spec)

      missing_values_spec = %{"provenance" => %{type: :enum, required: true}}

      assert {:error, {:input_refused, [%{var: "provenance", law: :invalid_spec}]}} =
               InputAdmission.admit(@step, %{"provenance" => :anything}, missing_values_spec)

      assert {:error, {:input_refused, [%{var: "provenance", law: :invalid_spec}]}} =
               InputAdmission.admit(@step, %{"provenance" => nil}, missing_values_spec)

      empty_values_spec = %{"provenance" => %{type: :enum, values: []}}

      assert {:error, {:input_refused, [%{var: "provenance", law: :invalid_spec}]}} =
               InputAdmission.admit(@step, %{"provenance" => "real"}, empty_values_spec)
    end

    test "dual string + atom key collision is refused with :ambiguous_key" do
      spec = %{"nte_cents" => %{type: :integer, required: true, min: 1}}

      assert {:error,
              {:input_refused,
               [%{var: "nte_cents", law: :ambiguous_key, got: %{string: 1, atom: -999}}]}} =
               InputAdmission.admit(@step, %{"nte_cents" => 1, nte_cents: -999}, spec)

      assert {:error, {:input_refused, [%{var: "nte_cents", law: :ambiguous_key}]}} =
               InputAdmission.admit(@step, %{"nte_cents" => 100, nte_cents: 100}, spec)

      assert :ok == InputAdmission.admit(@step, %{nte_cents: 100}, spec)
    end

    test "inline (?m) and top-level alternation (^a|b$) cannot bypass full-string anchoring" do
      inline_digits = %{"d" => %{type: :string, pattern: "(?m)^\\d+$"}}
      assert :ok == InputAdmission.admit(@step, %{"d" => "42"}, inline_digits)

      assert {:error, {:input_refused, [%{var: "d", law: :pattern, got: "42\n"}]}} =
               InputAdmission.admit(@step, %{"d" => "42\n"}, inline_digits)

      inline_regex = %{"a" => %{type: :string, pattern: ~r/(?m)^a$/}}
      assert :ok == InputAdmission.admit(@step, %{"a" => "a"}, inline_regex)

      assert {:error, {:input_refused, [%{var: "a", law: :pattern, got: "b\na\nc"}]}} =
               InputAdmission.admit(@step, %{"a" => "b\na\nc"}, inline_regex)

      inline_hash = %{"h" => %{type: :string, pattern: "(?m)^[0-9a-f]{64}$"}}
      valid_hash = String.duplicate("a", 64)
      newline_hash = valid_hash <> "\n"
      assert :ok == InputAdmission.admit(@step, %{"h" => valid_hash}, inline_hash)

      assert {:error, {:input_refused, [%{var: "h", law: :pattern, got: ^newline_hash}]}} =
               InputAdmission.admit(@step, %{"h" => newline_hash}, inline_hash)

      alt_spec = %{"x" => %{type: :string, pattern: "^a|b$"}}
      assert :ok == InputAdmission.admit(@step, %{"x" => "a"}, alt_spec)
      assert :ok == InputAdmission.admit(@step, %{"x" => "b"}, alt_spec)

      for evil <- ["a\nanything", "anything\nb", "a_evil", "evil_b"] do
        assert {:error, {:input_refused, [%{var: "x", law: :pattern, got: ^evil}]}} =
                 InputAdmission.admit(@step, %{"x" => evil}, alt_spec)
      end
    end

    test "non-String.Chars spec keys (tuples, maps) refuse typed without crashing" do
      tuple_key = {:bad, :key}

      assert {:error,
              {:input_refused,
               [%{var: "{:bad, :key}", law: :invalid_spec, got: {:invalid_var_name, ^tuple_key}}]}} =
               InputAdmission.admit(@step, %{}, %{tuple_key => %{type: :integer}})

      map_key = %{nested: 1}

      assert {:error,
              {:input_refused,
               [%{var: "%{nested: 1}", law: :invalid_spec, got: {:invalid_var_name, ^map_key}}]}} =
               InputAdmission.admit(@step, %{}, %{map_key => %{type: :string}})
    end

    test "structs passed as spec or input return typed refusals instead of bypassing or crashing" do
      for bad_spec <- [MapSet.new(), MapSet.new(["a"]), URI.parse("https://example.com")] do
        assert {:error,
                {:input_refused, [%{var: "__spec__", law: :invalid_spec, got: ^bad_spec}]}} =
                 InputAdmission.admit(@step, %{}, bad_spec)
      end

      plain_spec = %{"n" => %{type: :integer, required: true}}

      for bad_input <- [MapSet.new(), URI.parse("https://example.com"), ~D[2026-11-17]] do
        assert {:error, {:input_refused, [%{var: "__input__", law: :type, got: ^bad_input}]}} =
                 InputAdmission.admit(@step, bad_input, plain_spec)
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

    test "admits valid full, minimal, and all 4 provenance values" do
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
    end

    test "refuses invalid values across all 8 variables" do
      spec = InputAdmission.work_order_input_spec()

      assert {:error, {:input_refused, [%{var: "nte_cents", law: :min, got: 0}]}} =
               InputAdmission.admit(@step, %{@valid_minimal | "nte_cents" => 0}, spec)

      assert {:error, {:input_refused, [%{var: "quote_minutes", law: :min, got: 0}]}} =
               InputAdmission.admit(@step, Map.put(@valid_minimal, "quote_minutes", 0), spec)

      assert {:error, {:input_refused, [%{var: "trade", law: :min_length, got: ""}]}} =
               InputAdmission.admit(@step, %{@valid_minimal | "trade" => ""}, spec)

      assert {:error, {:input_refused, [%{var: "tenant_id", law: :min_length, got: ""}]}} =
               InputAdmission.admit(@step, %{@valid_minimal | "tenant_id" => ""}, spec)

      assert {:error, {:input_refused, [%{var: "client_id", law: :type}]}} =
               InputAdmission.admit(@step, %{@valid_minimal | "client_id" => "bad"}, spec)

      assert {:error, {:input_refused, [%{var: "provider_id", law: :type}]}} =
               InputAdmission.admit(@step, Map.put(@valid_minimal, "provider_id", "bad"), spec)

      assert {:error, {:input_refused, [%{var: "site_id", law: :type}]}} =
               InputAdmission.admit(@step, Map.put(@valid_minimal, "site_id", "bad"), spec)

      assert {:error, {:input_refused, [%{var: "provenance", law: :enum, got: "llm_magic"}]}} =
               InputAdmission.admit(@step, %{@valid_minimal | "provenance" => "llm_magic"}, spec)

      assert {:error, {:input_refused, [%{var: "provenance", law: :type, got: nil}]}} =
               InputAdmission.admit(@step, %{@valid_minimal | "provenance" => nil}, spec)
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

    test "AshPPlan.execute/5 fails closed before executing any step when :input_spec refuses" do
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
      refute_received {:step_executed, _}
    end

    test "AshPPlan.execute/5 refuses non-map input, struct input, and struct/invalid :input_spec option" do
      handlers = Map.new(@work_order_steps, &{&1, CountingStep})
      spec = InputAdmission.work_order_input_spec()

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
    end

    test "AshPPlan.execute/5 executes when :input_spec admits valid 8-variable WorkOrder input" do
      handlers = Map.new(@work_order_steps, &{&1, CountingStep})
      spec = InputAdmission.work_order_input_spec()

      valid_input = %{
        "nte_cents" => 15_000,
        "trade" => "plumbing",
        "client_id" => @uuid,
        "tenant_id" => "tenant-alpha",
        "provenance" => "pdf_ingest"
      }

      assert {{:ok, _result}, receipt} =
               AshPPlan.execute(
                 @work_order_plan,
                 handlers,
                 valid_input,
                 %{notify_pid: self()},
                 input_spec: spec
               )

      assert receipt.status == :succeeded
      assert_receive {:step_executed, "https://w3id.org/ash-pplan#IngestMultimodal"}
    end

    test "AshPPlan.Action.Run enforces :input_spec option fail-closed" do
      handlers = Map.new(@work_order_steps, &{&1, CountingStep})
      spec = InputAdmission.work_order_input_spec()

      invalid_input = %{
        arguments: %{plan_iri: @work_order_plan, input: %{"nte_cents" => 0}},
        resource: AshPPlan.Test.PlanRunResource,
        action: %{touches_resources: []}
      }

      assert {:error, %AshPPlan.Action.Run.Refusal{reason: :input_refused, details: details}} =
               AshPPlan.Action.Run.run(
                 invalid_input,
                 [plans: [@work_order_plan], handlers: handlers, input_spec: spec],
                 %{}
               )

      assert details.plan_iri == @work_order_plan
      assert Enum.any?(details.violations, &(&1.var == "nte_cents" and &1.law == :min))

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

      for bad_input <- [MapSet.new(), URI.parse("https://example.com")] do
        struct_action_input = %{
          arguments: %{plan_iri: @work_order_plan, input: bad_input},
          resource: AshPPlan.Test.PlanRunResource,
          action: %{touches_resources: []}
        }

        assert {:error,
                %AshPPlan.Action.Run.Refusal{
                  reason: :input_refused,
                  details: %{violations: [%{var: "__input__", law: :type, got: ^bad_input}]}
                }} =
                 AshPPlan.Action.Run.run(
                   struct_action_input,
                   [plans: [@work_order_plan], handlers: handlers, input_spec: spec],
                   %{}
                 )
      end

      refute_received {:step_executed, _}

      valid_input = %{
        arguments: %{
          plan_iri: @work_order_plan,
          input: %{
            "nte_cents" => 15_000,
            "trade" => "hvac",
            "client_id" => @uuid,
            "tenant_id" => "tenant-alpha",
            "provenance" => "real"
          }
        },
        resource: AshPPlan.Test.PlanRunResource,
        action: %{touches_resources: []}
      }

      assert {:ok, %{outcome: {:ok, _}, receipt: %{status: :succeeded}}} =
               AshPPlan.Action.Run.run(
                 valid_input,
                 [plans: [@work_order_plan], handlers: handlers, input_spec: spec],
                 %{}
               )
    end
  end
end
