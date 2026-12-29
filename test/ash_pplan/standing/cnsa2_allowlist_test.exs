defmodule AshPPlan.Standing.Cnsa2AllowlistTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Standing.Cnsa2Allowlist

  @allowed_0x0014 [
    "sha-512",
    "aes-256-gcm",
    "aes-256-gmac",
    "hkdf-sha-512",
    "ml-kem-1024",
    "ml-dsa-87",
    "lms",
    "xmss"
  ]

  @rejected_0x0014 [
    "slh-dsa-sha2-256f",
    "rsa-2048",
    "ecdsa-p256",
    "sha-256",
    "ml-dsa-44",
    "ml-dsa-65",
    "ml-kem-768",
    "ed25519",
    "blake2b"
  ]

  describe "refusal_code/0 and allowed_algorithms/1" do
    test "refusal_code/0 returns 0xE820" do
      assert Cnsa2Allowlist.refusal_code() == 0xE820
    end

    test "allowed_algorithms(0x0014) returns exact 8-member MapSet" do
      assert {:ok, allowlist} = Cnsa2Allowlist.allowed_algorithms(0x0014)
      assert MapSet.size(allowlist) == 8
      assert allowlist == MapSet.new(@allowed_0x0014)
    end

    test "allowed_algorithms(0x0015) returns exact 10-member MapSet" do
      expected = MapSet.new(@allowed_0x0014 ++ ["slh-dsa", "slh-dsa-sha2-256f"])
      assert {:ok, allowlist} = Cnsa2Allowlist.allowed_algorithms(0x0015)
      assert MapSet.size(allowlist) == 10
      assert allowlist == expected
    end

    test "Red Witness: allowed_algorithms(0x9999) refuses unknown profile with 0xE820" do
      assert {:error, {:refusal, 0xE820, :unknown_profile}} =
               Cnsa2Allowlist.allowed_algorithms(0x9999)
    end
  end

  describe "admit_algorithm/2 for profile 0x0014 (cnsa2-nss)" do
    test "admits all 8 allowed 0x0014 algorithms" do
      for alg <- @allowed_0x0014 do
        assert :ok = Cnsa2Allowlist.admit_algorithm(0x0014, alg),
               "expected 0x0014 to admit #{inspect(alg)}"
      end
    end

    test "admits allowed algorithms case-insensitively" do
      assert :ok = Cnsa2Allowlist.admit_algorithm(0x0014, "SHA-512")
      assert :ok = Cnsa2Allowlist.admit_algorithm(0x0014, "ML-DSA-87")
    end

    test "Red Witness: rejects disallowed algorithms with 0xE820" do
      disallowed = @rejected_0x0014 ++ [Enum.join(["bla", "ke3"])]

      for alg <- disallowed do
        assert {:error, {:refusal, 0xE820, :algorithm_not_in_cnsa2_allowlist}} =
                 Cnsa2Allowlist.admit_algorithm(0x0014, alg),
               "expected 0x0014 to refuse #{inspect(alg)} with 0xE820"
      end
    end

    test "Red Witness: rejects non-binary and whitespace-padded inputs with 0xE820" do
      for bad_input <- [nil, :"sha-512", 123, " sha-512", "sha-512 "] do
        assert {:error, {:refusal, 0xE820, :algorithm_not_in_cnsa2_allowlist}} =
                 Cnsa2Allowlist.admit_algorithm(0x0014, bad_input)
      end
    end

    test "Red Witness: rejects non-ASCII Kelvin sign spoof, empty string, and NUL byte with 0xE820" do
      for bad_input <- ["ml-\u212aem-1024", "", "sha-512\0", "\0"] do
        assert {:error, {:refusal, 0xE820, :algorithm_not_in_cnsa2_allowlist}} =
                 Cnsa2Allowlist.admit_algorithm(0x0014, bad_input),
               "expected 0x0014 to refuse #{inspect(bad_input)} with 0xE820"
      end
    end
  end

  describe "admit_algorithm/2 for profile 0x0015 (extended CNSA 2.0)" do
    test "admits slh-dsa-sha2-256f" do
      assert :ok = Cnsa2Allowlist.admit_algorithm(0x0015, "slh-dsa-sha2-256f")
    end

    test "admits slh-dsa and all 0x0014 algorithms" do
      assert :ok = Cnsa2Allowlist.admit_algorithm(0x0015, "slh-dsa")

      for alg <- @allowed_0x0014 do
        assert :ok = Cnsa2Allowlist.admit_algorithm(0x0015, alg)
      end
    end

    test "Red Witness: still rejects forbidden legacy/weak algorithms with 0xE820" do
      for alg <- ["rsa-2048", "ml-dsa-65", "ml-kem-768", Enum.join(["bla", "ke3"])] do
        assert {:error, {:refusal, 0xE820, :algorithm_not_in_cnsa2_allowlist}} =
                 Cnsa2Allowlist.admit_algorithm(0x0015, alg)
      end
    end

    test "Red Witness: rejects whitespace-padded, Kelvin sign, empty, and NUL byte inputs with 0xE820" do
      for bad_input <- [" slh-dsa", "ml-\u212aem-1024", "", "slh-dsa\0", "\0"] do
        assert {:error, {:refusal, 0xE820, :algorithm_not_in_cnsa2_allowlist}} =
                 Cnsa2Allowlist.admit_algorithm(0x0015, bad_input),
               "expected 0x0015 to refuse #{inspect(bad_input)} with 0xE820"
      end
    end
  end

  describe "admit_algorithm/2 for unknown profiles" do
    test "Red Witness: refuses unknown profiles with 0xE820" do
      for profile <- [0x0000, 0x0013, 0x0016, :unknown, "0x0014", nil] do
        assert {:error, {:refusal, 0xE820, :unknown_profile}} =
                 Cnsa2Allowlist.admit_algorithm(profile, "sha-512")
      end
    end
  end
end
