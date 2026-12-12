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

    result =
      try do
        Code.compile_string(source)
        {:ok, mod}
      rescue
        e in Spark.Error.DslError -> {:refused, Exception.message(e)}
      end

    result
  end

  @res "AshPPlan.Test.DomainActionTenantFixtures.TenantNote"

  test "compile-time: reactor read step with authorize? false is refused naming the step" do
    {result, _io} =
      ExUnit.CaptureIO.with_io(:stderr, fn ->
        compile_reactor("""
        read :fetch, #{@res}, :read do
          authorize? false
        end
        """)
      end)

    assert {:refused, message} = result
    assert message =~ "`:fetch`"
    assert message =~ "sets `authorize?: false`"
    assert message =~ "authorization quarantine"
  end

  test "compile-time: mutating create step with authorize? false is refused too" do
    {result, _io} =
      ExUnit.CaptureIO.with_io(:stderr, fn ->
        compile_reactor("""
        create :make, #{@res}, :create do
          authorize? false
          inputs %{body: value("x")}
        end
        """)
      end)

    assert {:refused, message} = result
    assert message =~ "`:make`"
    assert message =~ "authorization quarantine"
  end

  test "compile-time control: identical step without authorize? false compiles" do
    {result, _io} =
      ExUnit.CaptureIO.with_io(:stderr, fn ->
        compile_reactor("""
        read :fetch, #{@res}, :read
        """)
      end)

    assert {:ok, mod} = result
    assert function_exported?(mod, :spark_dsl_config, 0)
  end
end
