defmodule AshPPlan.CapabilityPackTest do
  @moduledoc """
  Capability pack court: accepts valid packs (atom/string keys, keyword list)
  and refuses invalid capability, empty/duplicate capabilities, authority above
  `:construct`, and malformed inputs.
  """
  use ExUnit.Case, async: true
  @moduletag :slow

  alias AshPPlan.CapabilityPack

  @valid %{
    id: "local",
    capabilities: ["File.Read", "Process.Run"],
    properties: [:durable],
    evidence: [:receipt]
  }

  test "loads valid packs and validates built struct" do
    assert {:ok, %CapabilityPack{id: "local", authority: :construct} = pack} =
             CapabilityPack.load(@valid)

    assert :ok = CapabilityPack.validate(pack)

    assert {:ok, %CapabilityPack{properties: [:durable]}} =
             CapabilityPack.load(%{
               "id" => "x",
               "capabilities" => ["Work.Select"],
               "properties" => ["durable"]
             })

    assert {:ok, %CapabilityPack{id: "local"}} = CapabilityPack.load(Map.to_list(@valid))
  end

  test "mutations: invalid, empty, duplicate caps, :do authority, and malformed inputs refused" do
    cases = [
      {%{@valid | capabilities: ["File.Read", "Nope.X"]},
       %{reason: :invalid_capability, capability: "Nope.X"}},
      {%{@valid | capabilities: []}, %{detail: :no_capabilities}},
      {%{@valid | capabilities: ["File.Read", "File.Read"]}, %{detail: :duplicate_capabilities}},
      {Map.put(@valid, :authority, :do), %{reason: :authority_ceiling, authority: :do}},
      {%{capabilities: ["File.Read"]}, %{reason: :invalid_pack}},
      {:nope, %{reason: :invalid_pack}},
      {[{:a}], %{reason: :invalid_pack}},
      {[{:a, 1}, :bad], %{reason: :invalid_pack}},
      {%{@valid | capabilities: [nil]}, %{reason: :invalid_capability}},
      {%{@valid | capabilities: [false]}, %{reason: :invalid_capability}}
    ]

    for {input, expected} <- cases do
      assert {:error, err} = CapabilityPack.load(input)
      assert Map.take(err, Map.keys(expected)) == expected
    end

    assert {:error, %{reason: :invalid_pack}} = CapabilityPack.validate(%{})
  end
end
