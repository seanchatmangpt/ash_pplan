defmodule AshPPlan.Hardening.CompilerHardeningTest do
  @moduledoc """
  HARDEN-lane court for `AshPPlan.Compiler` (`compile/2` and `compile_spec/2`).

  Consolidates malformed-spec, option-space, boundary, and seeded adversarial
  matrix coverage into one suite. Happy-path compiled reactors are executed via
  `Reactor.run/3` against a real step implementation that records runs and undo.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Compiler
  alias AshPPlan.Compiler.Error

  defmodule TrackedStep do
    use Reactor.Step

    @impl true
    def run(arguments, context, options) do
      tag = Keyword.get(options, :tag, :executed)

      if pid = context[:trace] do
        Agent.update(pid, fn log -> [{:run, tag, Map.keys(arguments)} | log] end)
      end

      if Keyword.get(options, :fail, false) do
        {:error, :step_failed}
      else
        {:ok, tag}
      end
    end

    @impl true
    def undo(_result, _arguments, context, options) do
      tag = Keyword.get(options, :tag, :executed)

      if pid = context[:trace] do
        Agent.update(pid, fn log -> [{:undo, tag} | log] end)
      end

      :ok
    end
  end

  @iris [nil, :atom, 42, 1.5, %{}, [], {:t}, "", <<0>>, "ok", true, false]
  @handler_containers [nil, :atom, "m", 42, [], [TrackedStep], {:t}, %{"k" => TrackedStep}]
  @step_iris [nil, 42, :a, "", <<0, 1>>, %{not: :binary}, [:list], {:t, :u}, " ", "urn:x"]
  @preds [nil, :a, 42, "a", %{}, {:t}, [], [:a], [:a | :b], :preds_x]

  defp step(iri, predecessors \\ []) do
    %{iri: iri, label: iri, predecessors: predecessors, inputs: [], outputs: []}
  end

  defp plan(steps, iri \\ "urn:plan:hardening"), do: %{iri: iri, steps: steps}
  defp handlers(%{steps: steps}), do: Map.new(steps, &{&1.iri, TrackedStep})

  defp rng do
    :rand.seed(:exsss, {1400, 600_000, 900_000})
    fn n -> :rand.uniform(n) end
  end

  defp pick(r, pool), do: Enum.at(pool, r.(length(pool)) - 1)

  defp random_step_spec(r) do
    %{
      iri: pick(r, @step_iris),
      label: pick(r, [nil, "", :lbl, 42, %{deep: self()}]),
      predecessors: pick(r, @preds),
      inputs: pick(r, [[], nil, [:in], :in, %{a: 1}, ["x" | :y]]),
      outputs: pick(r, [[], nil, [:out], :out]),
      options: pick(r, [[], nil, :opts, [a: 1], %{m: 1}])
    }
  end

  defp random_handlers(steps, r) do
    case r.(3) do
      1 -> Map.new(steps, &{&1.iri, TrackedStep})
      2 -> %{}
      _ -> %{"nope" => TrackedStep, extra: TrackedStep}
    end
  end

  describe "cycle and topology refusals" do
    test "refuses 2-step, self-loop, and mixed cycles with exact cycle members" do
      for {p, expected} <- [
            {plan([step("urn:step:a", ["urn:step:b"]), step("urn:step:b", ["urn:step:a"])]),
             ["urn:step:a", "urn:step:b"]},
            {plan([step("urn:step:a", ["urn:step:a"])]), ["urn:step:a"]},
            {plan([
               step("urn:step:root"),
               step("urn:step:mid", ["urn:step:root"]),
               step("urn:step:x", ["urn:step:y"]),
               step("urn:step:y", ["urn:step:z"]),
               step("urn:step:z", ["urn:step:x"])
             ]), ["urn:step:x", "urn:step:y", "urn:step:z"]}
          ] do
        assert {:error, %Error{reason: :cyclic_plan, details: %{steps: cycle}}} =
                 Compiler.compile_spec(p, handlers(p))

        assert Enum.sort(cycle) == expected
      end
    end

    test "cyclic refusal terminates within adversarial timeout" do
      p = plan([step("urn:step:a", ["urn:step:b"]), step("urn:step:b", ["urn:step:a"])])
      task = Task.async(fn -> Compiler.compile_spec(p, handlers(p)) end)
      assert {:error, %Error{reason: :cyclic_plan}} = Task.await(task, 2_000)
    end

    test "refuses dangling predecessors with exact offending edges" do
      p =
        plan([
          step("urn:step:a", ["urn:step:ghost", "urn:step:ghost2"]),
          step("urn:step:b", ["urn:step:a"])
        ])

      assert {:error, %Error{reason: :dangling_predecessors, details: %{edges: edges}}} =
               Compiler.compile_spec(p, handlers(p))

      assert Enum.sort(edges) == [
               {"urn:step:a", "urn:step:ghost"},
               {"urn:step:a", "urn:step:ghost2"}
             ]
    end
  end

  describe "compile/2 argument and unknown-plan matrix" do
    test "every (iri, handlers) pair produces its exact typed refusal" do
      for iri <- @iris, hs <- @handler_containers do
        expected =
          if is_binary(iri) and is_map(hs),
            do: :unknown_plan,
            else: :invalid_compile_arguments

        assert {:error, %Error{reason: ^expected}} = Compiler.compile(iri, hs)
      end
    end

    test "both invalid arguments report per-field flags" do
      assert {:error,
              %Error{
                reason: :invalid_compile_arguments,
                details: %{plan_iri?: false, handlers?: false}
              }} = Compiler.compile(nil, nil)
    end

    test "unknown and empty-string plan IRIs refuse as unknown_plan" do
      for iri <- ["urn:plan:definitely-not-cataloged", "urn:plan:absent", ""] do
        assert {:error, %Error{reason: :unknown_plan}} = Compiler.compile(iri, %{})
      end
    end
  end

  describe "compile_spec/2 spec and step garbage" do
    test "malformed plan specs and non-map handlers refuse as invalid_plan_spec" do
      base = [step("urn:step:a")]

      bad_specs = [
        nil,
        :atom,
        "binary",
        42,
        1.5,
        base,
        {:tuple, :garbage},
        make_ref(),
        %{iri: nil, steps: base},
        %{iri: 42, steps: base},
        %{iri: "urn:plan:ok", steps: nil},
        %{iri: "urn:plan:ok", steps: :not_a_list},
        %{iri: "urn:plan:ok", steps: %{"urn:step:a" => step("urn:step:a")}},
        %{iri: "urn:plan:improper", steps: [step("urn:step:a") | "not-a-list"]}
      ]

      for bad <- bad_specs do
        assert {:error, %Error{reason: :invalid_plan_spec}} = Compiler.compile_spec(bad, %{})
      end

      assert {:error, %Error{reason: :invalid_plan_spec}} = Compiler.compile_spec(nil, nil)

      assert {:error, %Error{reason: :invalid_plan_spec}} =
               Compiler.compile_spec(plan(base), [TrackedStep])
    end

    test "empty step IRI and malformed step bodies refuse as invalid_step_spec" do
      assert {:error, %Error{reason: :invalid_step_spec}} =
               Compiler.compile_spec(plan([step("")]), %{"" => TrackedStep})

      for bad <- [nil, :atom, "string", 42, [], %{iri: "urn:step:only-iri"}] do
        assert {:error, %Error{reason: :invalid_step_spec}} =
                 Compiler.compile_spec(plan([bad]), %{"urn:step:only-iri" => TrackedStep})
      end
    end

    test "empty plan refuses as empty_plan" do
      assert {:error, %Error{reason: :empty_plan}} = Compiler.compile_spec(plan([]), %{})
    end

    test "extra plan and step keys are projection-neutral and execute" do
      p =
        plan([Map.put(step("urn:step:a"), :metadata, %{anything: true})])
        |> Map.put(:generated_by, "urn:ggen:some-pack")
        |> Map.put(:totally_unknown_option, {:weird, :tuple})
        |> Map.put(:adapter, TrackedStep)
        |> Map.put(:options, unknown_key: :value)

      assert {:ok, reactor} = Compiler.compile_spec(p, handlers(p))
      assert Enum.any?(reactor.steps, &(&1.name == "urn:step:a"))
      assert {:ok, :executed} = Reactor.run(reactor, %{input: %{}})
    end
  end

  describe "handler option space" do
    test "malformed, improper, non-atom, and unloaded handlers refuse as invalid_handlers" do
      p = plan([step("urn:step:a")])

      bad_handlers = [
        {TrackedStep, [:not_a_keyword_pair]},
        {TrackedStep, [42, "mixed garbage"]},
        {TrackedStep, [[:nested, :list]]},
        {TrackedStep, [%{not: :keyword}]},
        {TrackedStep, "not-a-list"},
        {TrackedStep, [:ok | :tail]},
        {"TrackedStep", []},
        {42, []},
        {nil, []},
        {{TrackedStep}, []},
        nil,
        "TrackedStep",
        {:mod, [], :args},
        %{module: TrackedStep},
        [TrackedStep],
        Definitely.Not.Loaded,
        This.Module.Does.Not.Exist
      ]

      for bad <- bad_handlers do
        assert {:error, %Error{reason: :invalid_handlers}} =
                 Compiler.compile_spec(p, %{"urn:step:a" => bad})
      end
    end

    test "valid {module, keyword_options} compiles and forwards options on execution" do
      p = plan([step("urn:step:a")])

      assert {:ok, reactor} =
               Compiler.compile_spec(p, %{"urn:step:a" => {TrackedStep, [tag: :custom]}})

      assert {:ok, :custom} = Reactor.run(reactor, %{input: %{}})
    end
  end

  describe "predecessor and terminal budgets (16 admits, 17 refuses)" do
    test "16 predecessors admits and executes; dedup applies before budget" do
      unique = Enum.map(1..16, &"urn:step:p#{&1}")
      steps = Enum.map(unique, &step/1)

      for preds <- [unique, unique ++ [hd(unique), List.last(unique)]] do
        p = plan(steps ++ [step("urn:step:b", preds)])
        assert {:ok, reactor} = Compiler.compile_spec(p, handlers(p))
        assert length(reactor.steps) == 17
        assert {:ok, :executed} = Reactor.run(reactor, %{input: %{}})
      end
    end

    test "17 predecessors refuses typed regardless of step ordering" do
      wide = Enum.map(1..17, &"urn:step:p#{&1}")
      p1 = plan(Enum.map(wide, &step/1) ++ [step("urn:step:b", wide)])
      p2 = plan([step("urn:step:b", wide)] ++ Enum.map(wide, &step/1))

      for p <- [p1, p2] do
        assert {:error,
                %Error{
                  reason: :too_many_predecessors,
                  details: %{step: "urn:step:b", count: 17, maximum: 16}
                }} = Compiler.compile_spec(p, handlers(p))
      end
    end

    test "40-step linear chain admits because budget is per-step, not plan total" do
      chain =
        Enum.map(
          1..40,
          &step("urn:step:s#{&1}", if(&1 == 1, do: [], else: ["urn:step:s#{&1 - 1}"]))
        )

      p = plan(chain, "urn:plan:long-chain")
      assert {:ok, reactor} = Compiler.compile_spec(p, handlers(p))
      assert length(reactor.steps) == 40
    end

    test "terminal collector: absent for 1 terminal, minted for 16, refused for 17" do
      single = plan([step("urn:step:a"), step("urn:step:b", ["urn:step:a"])])
      assert {:ok, single_reactor} = Compiler.compile_spec(single, handlers(single))
      refute Enum.any?(single_reactor.steps, &(&1.name == {:ash_pplan, :return}))
      assert {:ok, :executed} = Reactor.run(single_reactor, %{input: %{}})

      t16 = plan(Enum.map(1..16, &step("urn:step:t#{&1}")), "urn:plan:16-terminals")
      assert {:ok, r16} = Compiler.compile_spec(t16, handlers(t16))
      assert Enum.any?(r16.steps, &(&1.name == {:ash_pplan, :return}))

      t17 = plan(Enum.map(1..17, &step("urn:step:t#{&1}")), "urn:plan:17-terminals")

      assert {:error,
              %Error{reason: :too_many_terminal_steps, details: %{count: 17, maximum: 16}}} =
               Compiler.compile_spec(t17, handlers(t17))
    end

    test "diamond plan executes in order and failing downstream step triggers undo" do
      p =
        plan([
          step("urn:step:root"),
          step("urn:step:left", ["urn:step:root"]),
          step("urn:step:right", ["urn:step:root"]),
          step("urn:step:sink", ["urn:step:left", "urn:step:right"])
        ])

      assert {:ok, reactor} = Compiler.compile_spec(p, handlers(p))
      assert length(reactor.steps) == 4
      assert {:ok, :executed} = Reactor.run(reactor, %{input: %{}})

      {:ok, trace} = Agent.start_link(fn -> [] end)
      on_exit(fn -> if Process.alive?(trace), do: Agent.stop(trace) end)

      fail_handlers = %{
        "urn:step:root" => {TrackedStep, [tag: :root]},
        "urn:step:left" => {TrackedStep, [tag: :left]},
        "urn:step:right" => {TrackedStep, [tag: :right]},
        "urn:step:sink" => {TrackedStep, [tag: :sink, fail: true]}
      }

      assert {:ok, fail_reactor} = Compiler.compile_spec(p, fail_handlers)
      assert {:error, _} = Reactor.run(fail_reactor, %{input: %{}}, %{trace: trace})

      events = Agent.get(trace, &Enum.reverse/1)
      assert {:undo, :root} in events
      assert {:undo, :left} in events
      assert {:undo, :right} in events
    end
  end

  describe "unicode, long, and whitespace IRIs" do
    test "unicode, very-long, and whitespace-only IRIs admit and survive projection" do
      unicode_root = "urn:step:héllo→🌍-ünïcode"
      long_step = "urn:step:" <> String.duplicate("s", 5_000)

      cases = [
        {plan([step(unicode_root), step("urn:step:後続", [unicode_root])], "urn:plan:ユニコード🌍"),
         unicode_root},
        {plan([step(long_step)], "urn:plan:" <> String.duplicate("p", 10_000)), long_step},
        {plan([step("   ")], "urn:plan:whitespace-iri"), "   "}
      ]

      for {p, expected_name} <- cases do
        assert {:ok, reactor} = Compiler.compile_spec(p, handlers(p))
        assert Enum.any?(reactor.steps, &(&1.name == expected_name))
        assert {:ok, :executed} = Reactor.run(reactor, %{input: %{}})
      end
    end
  end

  describe "seeded adversarial matrix" do
    test "random garbage/mixed specs and step options always return ok or typed Error" do
      r = rng()

      for _ <- 1..250 do
        steps = for _ <- 1..r.(4), do: random_step_spec(r)
        p = plan(steps, pick(r, @iris))
        res = Compiler.compile_spec(p, random_handlers(steps, r))
        assert match?({:ok, %Reactor{}}, res) or match?({:error, %Error{}}, res)
      end

      for _ <- 1..200 do
        base = [step("urn:s:1"), step("urn:s:2", ["urn:s:1"])]

        steps =
          for s <- base do
            if r.(2) == 1,
              do: s,
              else: %{s | iri: pick(r, @step_iris), predecessors: pick(r, @preds)}
          end

        p = if r.(2) == 1, do: plan(steps), else: pick(r, [nil, :atom, 42, %{iri: "x"}, %{}, :pl])
        res = Compiler.compile_spec(p, random_handlers(steps, r))
        assert match?({:ok, %Reactor{}}, res) or match?({:error, %Error{}}, res)
      end

      for _ <- 1..150 do
        s = Map.put(step("urn:s:o"), :options, pick(r, @preds ++ [[b: {:fun}], ["k" | :v]]))
        res = Compiler.compile_spec(plan([s]), %{"urn:s:o" => TrackedStep})
        assert match?({:ok, %Reactor{}}, res) or match?({:error, %Error{}}, res)
      end
    end

    test "same seed produces identical refusal stream" do
      run = fn ->
        r = rng()

        for _ <- 1..50 do
          steps = for _ <- 1..r.(3), do: random_step_spec(r)
          Compiler.compile_spec(plan(steps), random_handlers(steps, r))
        end
      end

      assert run.() == run.()
    end
  end
end
