defmodule AshPPlan.CapabilityNormalizeCanonicalTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Capability

  describe "normalize_canonical/1" do
    test "File.Write and file.write map to the same lowercase value" do
      assert {:ok, "file.write"} = Capability.normalize_canonical("File.Write")
      assert {:ok, "file.write"} = Capability.normalize_canonical("file.write")

      assert Capability.normalize_canonical("File.Write") ==
               Capability.normalize_canonical("file.write")
    end

    test "non-binary input is refused with the invalid_capability reason" do
      assert {:error, %{reason: :invalid_capability, capability: 42}} =
               Capability.normalize_canonical(42)

      assert {:error, %{reason: :invalid_capability, capability: 3.5}} =
               Capability.normalize_canonical(3.5)

      assert {:error, %{reason: :invalid_capability, capability: ["file.write"]}} =
               Capability.normalize_canonical(["file.write"])
    end
  end

  describe "normalize/1 control" do
    test "still preserves case of the name segment" do
      assert {:ok, "file.Write"} = Capability.normalize("File.Write")
      assert {:ok, "file.write"} = Capability.normalize("file.write")
      refute Capability.normalize("File.Write") == Capability.normalize("file.write")
    end
  end
end
