defmodule AshPPlan.AtomSafetyTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.{FOND, Realization}
  alias AshPPlan.Airbus.Transpiler
  alias AshPPlan.Standing.Receipt

  @budget 50

  defp hostile(n, tag),
    do: for(i <- 1..n, do: "hostile_#{tag}_#{System.unique_integer([:positive])}_#{i}")

  test "Realization.fetch_op refuses unknown capabilities without minting atoms" do
    before = :erlang.system_info(:atom_count)

    for cap <- hostile(1_000, "cap") do
      assert {:error, {:unknown_capability, ^cap}} = Realization.fetch_op(cap)
    end

    assert :erlang.system_info(:atom_count) - before < @budget
  end

  test "Realization.fetch_op resolves a declared capability and types malformed ids" do
    assert {:ok, :file_write} = Realization.fetch_op("File.Write")
    assert {:error, {:malformed_capability, _}} = Realization.fetch_op("bad cap!")
    assert {:error, {:malformed_capability, _}} = Realization.fetch_op(String.duplicate("a", 500))
  end

  test "Realization.validate with hostile capability returns typed error, no atoms" do
    before = :erlang.system_info(:atom_count)

    for cap <- hostile(1_000, "val") do
      r = %Realization{
        capability: cap,
        provider: __MODULE__,
        binding: %{adapter: hd(Realization.adapters()), op: :file_write}
      }

      assert {:error, {:unknown_capability, ^cap}} = Realization.validate(r)
    end

    assert :erlang.system_info(:atom_count) - before < @budget
  end

  test "Receipt.new/validate/to_map treat hostile keys and values as data, minting no atoms" do
    before = :erlang.system_info(:atom_count)

    for {k, v} <- Enum.zip(hostile(1_000, "rk"), hostile(1_000, "rv")) do
      identity = %{"run_id" => v, "subject" => k, k => v}
      r = Receipt.new(%{k => v, "identity" => identity, v => %{k => v}})
      assert r.identity == identity
      assert r.authority == nil
      assert {:error, %{broken_term: "R_missing_authority"}} = Receipt.validate(r)
      assert Receipt.to_map(r)["identity"] == identity
      assert {:error, %{broken_term: "R_unknown_layer"}} = Receipt.layer_term(k)
    end

    assert :erlang.system_info(:atom_count) - before < @budget
  end

  test "Transpiler roundtrip over fresh per-iteration identifiers does not mint atoms" do
    before = :erlang.system_info(:atom_count)

    for [s, b, c, g] <- Enum.map(1..1_000, fn _ -> hostile(4, "tp") end) do
      {:ok, domain} =
        FOND.new(%{s => %{b => [b, c]}, b => %{c => [g]}, c => %{b => [g]}}, [g])

      assert :ok = Transpiler.verify_roundtrip!(domain, s, :strong)
    end

    assert :erlang.system_info(:atom_count) - before < @budget
  end
end
