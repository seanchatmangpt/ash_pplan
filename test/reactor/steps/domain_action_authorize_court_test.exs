defmodule AshPPlan.Reactor.Steps.DomainActionAuthorizeCourtTest do
  @moduledoc """
  Court: `DomainAction` never forwards a handler-supplied `authorize?: false`.

  Real ETS-backed resource with `Ash.Policy.Authorizer`; no mocks.
    * Control: default options + unauthorized actor => `Ash.Error.Forbidden`.
    * Bypass: `authorize?: false` (and any non-true value) => typed refusal,
      resource state unchanged.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  alias AshPPlan.Reactor.Steps.DomainAction
  alias AshPPlan.Test.DomainActionTenantFixtures.TenantNote

  @allowed %{id: "a", allowed?: true}
  @denied %{id: "d", allowed?: false}
  @ctx %{tenant: "tenant-auth", actor: @denied}
  @base [resource: TenantNote, action: :create, kind: :create]

  setup do
    Ash.DataLayer.Ets.stop(TenantNote)
    :ok
  end

  defp notes do
    {:ok, list} = Ash.read(TenantNote, authorize?: false, tenant: "tenant-auth")
    list
  end

  test "control: unauthorized actor with default options is refused by Ash policy" do
    assert {:error, %Ash.Error.Forbidden{}} =
             DomainAction.run(%{input: %{body: "x"}}, @ctx, @base)

    assert notes() == []
  end

  test "authorize?: true with authorized actor still succeeds" do
    assert {:ok, note} =
             DomainAction.run(
               %{input: %{body: "ok"}},
               %{@ctx | actor: @allowed},
               @base ++ [authorize?: true]
             )

    assert note.body == "ok"
    assert [%{body: "ok"}] = notes()
  end

  test "handler authorize?: false is refused with a typed error and state is unchanged" do
    assert {:error, {:authorize_bypass_refused, false}} =
             DomainAction.run(%{input: %{body: "bypass"}}, @ctx, @base ++ [authorize?: false])

    assert notes() == []
  end

  test "non-boolean authorize? values are refused too" do
    assert {:error, {:authorize_bypass_refused, nil}} =
             DomainAction.run(%{input: %{body: "n"}}, @ctx, @base ++ [authorize?: nil])

    assert {:error, {:authorize_bypass_refused, :skip}} =
             DomainAction.run(%{input: %{body: "s"}}, @ctx, @base ++ [authorize?: :skip])

    assert notes() == []
  end

  # Compile-time half of the quarantine (X5): `VerifySagaCompleteness` refuses a
  # Reactor step declaring `authorize? false` while the module is being compiled.
  defp compile_reactor(step_body) do
    mod = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    source = """
    defmodule #{inspect(mod)} do
      use Reactor, extensions: [Ash.Reactor, AshPPlan.POWL.Extension]
      #{step_body}
    end
    """

    {result, _io} =
      ExUnit.CaptureIO.with_io(:stderr, fn ->
        try do
          Code.compile_string(source)
          {:ok, mod}
        rescue
          e in Spark.Error.DslError -> {:refused, Exception.message(e)}
        end
      end)

    result
  end

  @res "AshPPlan.Test.DomainActionTenantFixtures.TenantNote"

  test "compile-time: read and create steps with authorize? false are refused naming the step" do
    cases = [
      {":fetch", "read :fetch, #{@res}, :read do\n  authorize? false\nend",
       "sets `authorize?: false`"},
      {":make",
       "create :make, #{@res}, :create do\n  authorize? false\n  inputs %{body: value(\"x\")}\nend",
       "authorization quarantine"}
    ]

    for {step_name, body, detail} <- cases do
      assert {:refused, message} = compile_reactor(body)
      assert message =~ "`#{step_name}`"
      assert message =~ detail
      assert message =~ "authorization quarantine"
    end
  end

  test "compile-time control: identical step without authorize? false compiles" do
    assert {:ok, mod} = compile_reactor("read :fetch, #{@res}, :read")
    assert function_exported?(mod, :spark_dsl_config, 0)
  end

  test "duplicate authorize? keys with any non-true value are refused even for an allowed actor" do
    ctx = %{@ctx | actor: @allowed}

    for opts <- [[authorize?: false, authorize?: true], [authorize?: true, authorize?: false]] do
      assert {:error, {:authorize_bypass_refused, false}} =
               DomainAction.run(%{input: %{body: "dup"}}, ctx, @base ++ opts)
    end

    assert notes() == []
  end

  test "update and destroy refuse mismatched record structs and non-struct records" do
    ctx = %{@ctx | actor: @allowed}
    foreign = %AshPPlan.Test.DomainActionTenantFixtures.PlanGateway{}

    assert {:error,
            {:resource_mismatch,
             %{
               kind: :update,
               expected: TenantNote,
               got: AshPPlan.Test.DomainActionTenantFixtures.PlanGateway
             }}} =
             DomainAction.run(
               %{record: foreign, input: %{body: "x"}},
               ctx,
               resource: TenantNote,
               action: :update,
               kind: :update
             )

    assert {:error,
            {:resource_mismatch,
             %{
               kind: :destroy,
               expected: TenantNote,
               got: AshPPlan.Test.DomainActionTenantFixtures.PlanGateway
             }}} =
             DomainAction.run(
               %{record: foreign},
               ctx,
               resource: TenantNote,
               action: :destroy,
               kind: :destroy
             )

    assert {:error, {:resource_mismatch, %{kind: :update, expected: TenantNote, got: %{id: "f"}}}} =
             DomainAction.run(
               %{record: %{id: "f"}, input: %{body: "x"}},
               ctx,
               resource: TenantNote,
               action: :update,
               kind: :update
             )

    assert notes() == []
  end

  test "explicit actor: nil and tenant: nil do not escalate to context or option values" do
    # Explicit actor: nil in arguments overrides context/options actor.
    assert {:error, %Ash.Error.Forbidden{}} =
             DomainAction.run(
               %{input: %{body: "arg-nil-actor"}, actor: nil},
               %{@ctx | actor: @allowed},
               @base ++ [actor: @allowed]
             )

    # Explicit actor: nil in context overrides options actor.
    assert {:error, %Ash.Error.Forbidden{}} =
             DomainAction.run(
               %{input: %{body: "ctx-nil-actor"}},
               %{@ctx | actor: nil},
               @base ++ [actor: @allowed]
             )

    # Explicit tenant: nil in arguments overrides context/options tenant.
    assert {:error, %Ash.Error.Invalid{}} =
             DomainAction.run(
               %{input: %{body: "arg-nil-tenant"}, tenant: nil},
               %{@ctx | actor: @allowed},
               @base ++ [tenant: "tenant-auth"]
             )

    # Explicit tenant: nil in context overrides options tenant.
    assert {:error, %Ash.Error.Invalid{}} =
             DomainAction.run(
               %{input: %{body: "ctx-nil-tenant"}},
               %{tenant: nil, actor: @allowed},
               @base ++ [tenant: "tenant-auth"]
             )

    assert notes() == []
  end
end
