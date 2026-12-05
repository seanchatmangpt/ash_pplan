defmodule AshPPlan.VSM.ExecuteS1AllowlistTest do
  use ExUnit.Case, async: false

  alias AshPPlan.VSM.Reactors.HomeostaticCycle.ExecuteS1

  def write_witness(path), do: File.write!(path, "ran") && {:ok, :ran}

  setup do
    prev = Application.get_env(:ash_pplan, :s1_allowed_mfas)

    on_exit(fn ->
      if prev,
        do: Application.put_env(:ash_pplan, :s1_allowed_mfas, prev),
        else: Application.delete_env(:ash_pplan, :s1_allowed_mfas)
    end)

    path =
      Path.join(System.tmp_dir!(), "s1_witness_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm(path) end)

    bargain = %{status: :granted, expires_at_monotonic: System.monotonic_time(:millisecond) + 60_000}
    {:ok, path: path, bargain: bargain}
  end

  test "disallowed MFA is refused and side effect does not run", %{path: path, bargain: b} do
    Application.put_env(:ash_pplan, :s1_allowed_mfas, [])

    assert {:error, {:s1_not_allowed, __MODULE__, :write_witness, 1}} =
             ExecuteS1.run(%{s1_mfa: {__MODULE__, :write_witness, [path]}, bargain: b}, %{}, [])

    refute File.exists?(path)
  end

  test "allowed MFA runs", %{path: path, bargain: b} do
    Application.put_env(:ash_pplan, :s1_allowed_mfas, [{__MODULE__, :write_witness, [path]}])

    assert {:ok, :ran} =
             ExecuteS1.run(%{s1_mfa: {__MODULE__, :write_witness, [path]}, bargain: b}, %{}, [])

    assert File.read!(path) == "ran"
  end
end
