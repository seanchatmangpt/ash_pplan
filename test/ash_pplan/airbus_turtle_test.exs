defmodule AshPPlan.Airbus.TurtleTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Airbus.Turtle

  @rdf_type "http://www.w3.org/1999/02/22-rdf-syntax-ns#type"
  @max_input_bytes 1_048_576

  describe "parse/1 positive cases" do
    test "parses @prefix directives, rdf:type shorthand, and string literals" do
      input = """
      # Sample Airbus Turtle fragment
      @prefix ap: <https://example.org/ap#> .
      ap:s0 a ap:State .
      ap:s0 ap:mode "strong_cyclic" .
      """

      assert {:ok, %{prefixes: prefixes, triples: triples}} = Turtle.parse(input)
      assert prefixes == %{"ap" => "https://example.org/ap#"}

      assert {{:iri, "https://example.org/ap#s0"}, {:iri, @rdf_type},
              {:iri, "https://example.org/ap#State"}} in triples

      assert {
               {:iri, "https://example.org/ap#s0"},
               {:iri, "https://example.org/ap#mode"},
               {:literal, "strong_cyclic", nil, nil}
             } in triples
    end

    test "parses full IRIs with semicolon and comma grouping" do
      input = """
      @prefix ap: <https://example.org/ap#> .
      <https://example.org/state/start> ap:hasAction ap:act1, ap:act2 ;
                                        ap:initial "true" .
      """

      assert {:ok, %{triples: triples}} = Turtle.parse(input)
      assert length(triples) == 3

      assert {
               {:iri, "https://example.org/state/start"},
               {:iri, "https://example.org/ap#hasAction"},
               {:iri, "https://example.org/ap#act1"}
             } in triples

      assert {
               {:iri, "https://example.org/state/start"},
               {:iri, "https://example.org/ap#hasAction"},
               {:iri, "https://example.org/ap#act2"}
             } in triples

      assert {
               {:iri, "https://example.org/state/start"},
               {:iri, "https://example.org/ap#initial"},
               {:literal, "true", nil, nil}
             } in triples
    end
  end

  describe "parse/1 input size boundary (Red Witnesses)" do
    test "rejects input of 1_048_577 bytes with {:error, :input_too_large}" do
      input = String.duplicate("a", @max_input_bytes + 1)
      assert byte_size(input) == 1_048_577
      assert {:error, :input_too_large} = Turtle.parse(input)
    end

    test "does not return :input_too_large at exact boundary of 1_048_576 bytes" do
      prefix = "@prefix ex: <https://example.org/> .\nex:s ex:p \"ok\" .\n# "
      pad_len = @max_input_bytes - byte_size(prefix) - 1
      input = prefix <> String.duplicate("a", pad_len) <> "\n"

      assert byte_size(input) == 1_048_576
      result = Turtle.parse(input)
      refute result == {:error, :input_too_large}

      assert {:ok,
              %{
                prefixes: %{"ex" => "https://example.org/"},
                triples: [
                  {
                    {:iri, "https://example.org/s"},
                    {:iri, "https://example.org/p"},
                    {:literal, "ok", nil, nil}
                  }
                ]
              }} = result
    end
  end
end
