defmodule AshPPlan.Catalog.W308RegexGuardTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Catalog.InputAdmission

  defp admit(pattern, value),
    do: InputAdmission.admit("s", %{"x" => value}, %{"x" => %{type: :string, pattern: pattern}})

  defp refused_invalid_pattern?(result) do
    match?({:error, _}, result) and inspect(result) =~ "invalid_pattern"
  end

  test "catastrophic (a+)+$ is refused fast" do
    {us, result} = :timer.tc(fn -> admit("(a+)+$", "aaaaaaaaaaaaaaaaaaaaaaaaaaaa!") end)
    assert refused_invalid_pattern?(result)
    assert us < 1_000_000
  end

  test "other nested quantifier shapes are refused" do
    for p <- ["(a*)*", "(a+)*", "(?:ab+)+"] do
      assert refused_invalid_pattern?(admit(p, "aaa")), p
    end
  end

  test "delimited linear patterns are admitted (D3)" do
    assert :ok = admit("[A-Za-z]+([.][A-Za-z][A-Za-z0-9_]*)+", "a.b1.c_2")
    assert :ok = admit("^[a-z]+(-[a-z]+)*$", "my-slug-name")
    assert {:error, {:input_refused, [%{law: :pattern}]}} = admit("^[a-z]+(-[a-z]+)*$", "My-Slug")
  end

  test "undelimited or alternation bodies stay refused" do
    for p <- ["([a-z][a-z]*)+", "(a+|b)+", "(-a-+)+"] do
      assert refused_invalid_pattern?(admit(p, "aaa")), p
    end
  end

  test "pattern over 256 bytes is refused" do
    assert refused_invalid_pattern?(admit(String.duplicate("a", 257), "a"))
  end

  test "legit patterns still pass and fail normally" do
    assert :ok = admit("^[A-Z]{3}$", "ABC")
    assert :ok = admit(String.duplicate("a", 256), String.duplicate("a", 256))
    assert {:error, {:input_refused, [%{law: :pattern}]}} = admit("^[A-Z]{3}$", "abc")
    assert :ok = admit("(ab)+", "abab")
  end
end
