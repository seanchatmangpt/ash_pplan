# SPDX-License-Identifier: Apache-2.0
defmodule AshPPlan.Steps.ReversibleHandlerTest do
  @moduledoc """
  Courts for `AshPPlan.Steps.ReversibleHandler`, driven through real reactors
  built with `Reactor.Builder` and run with `fully_reversible?: true`. Effects
  are recorded in a real Agent; assertions are on the final effect log.
  """

  use ExUnit.Case, async: true

  alias AshPPlan.Steps.ReversibleHandler
  alias Reactor.Argument

  defmodule ModuleInverse do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(_arguments, _context, _opts), do: {:ok, :unused_forward}

    @impl true
    def undo(value, arguments, _context, _opts) do
      Agent.update(arguments.log, &[{:module_undo, value} | &1])
      :ok
    end
  end

  defp new_log do
    {:ok, pid} = Agent.start_link(fn -> [] end)
    pid
  end

  defp effects(pid), do: pid |> Agent.get(& &1) |> Enum.reverse()

  defp record(pid, entry), do: Agent.update(pid, &[entry | &1])

  defp ok_step(name) do
    [
      forward: fn %{log: log}, _ctx ->
        record(log, {:forward, name})
        {:ok, name}
      end,
      inverse: fn %{log: log} = args, _ctx ->
        record(log, {:inverse, name, Map.fetch!(args, :__forward_result__)})
        :ok
      end,
      step_iri: "urn:step:#{name}"
    ]
  end

  defp failing_step(name) do
    [
      forward: fn %{log: log}, _ctx ->
        record(log, {:forward, name})
        {:error, :permanent}
      end,
      inverse: fn %{log: log}, _ctx ->
        record(log, {:inverse, name})
        :ok
      end,
      step_iri: "urn:step:#{name}"
    ]
  end

  # steps: [{name, opts}] chained linearly; each step receives :log plus the
  # previous step's result as :prev.
  defp build_chain(steps, extra_step_opts \\ []) do
    reactor = Reactor.Builder.new() |> ok!(&Reactor.Builder.add_input(&1, :log))

    {reactor, _prev} =
      Enum.reduce(steps, {reactor, nil}, fn {name, opts}, {r, prev} ->
        args =
          [Argument.from_input(:log, :log)] ++
            if(prev, do: [Argument.from_result(:prev, prev)], else: [])

        r =
          ok!(
            r,
            &Reactor.Builder.add_step(&1, name, {ReversibleHandler, opts}, args, extra_step_opts)
          )

        {r, name}
      end)

    {last, _} = List.last(steps)
    ok!(reactor, &Reactor.Builder.return(&1, last))
  end

  defp ok!(reactor, fun) do
    {:ok, reactor} = fun.(reactor)
    reactor
  end

  defp run_chain(steps, extra \\ []) do
    log = new_log()
    reactor = build_chain(steps, extra)
    result = Reactor.run(reactor, %{log: log}, %{}, fully_reversible?: true)
    {result, effects(log), log}
  end

  test "control: successful chain runs no inverse" do
    {result, effects, _} = run_chain([{:a, ok_step(:a)}, {:b, ok_step(:b)}])
    assert {:ok, :b, %Reactor{}} = result
    assert effects == [{:forward, :a}, {:forward, :b}]
  end

  test "two-step chain, step 2 fails: step 1 inverse ran exactly once" do
    {result, effects, _} = run_chain([{:a, ok_step(:a)}, {:b, failing_step(:b)}])
    assert_step_failure(result, :permanent)
    assert effects == [{:forward, :a}, {:forward, :b}, {:inverse, :a, :a}]
  end

  # Reactor 1.0.8 executor.ex:281 reverses a newest-first stack, so undo is oldest-first.
  test "three steps, failure at step 3: inverses run a then b (oldest-first)" do
    {result, effects, _} =
      run_chain([{:a, ok_step(:a)}, {:b, ok_step(:b)}, {:c, failing_step(:c)}])

    assert_step_failure(result, :permanent)

    assert effects == [
             {:forward, :a},
             {:forward, :b},
             {:forward, :c},
             {:inverse, :a, :a},
             {:inverse, :b, :b}
           ]
  end

  defp flaky_opts(counter, predicate) do
    [
      forward: fn _args, _ctx ->
        n = Agent.get_and_update(counter, &{&1 + 1, &1 + 1})
        if n < 3, do: {:error, :transient}, else: {:ok, {:done, n}}
      end,
      retry_predicate: predicate,
      step_iri: "urn:step:flaky"
    ]
  end

  defp run_flaky(predicate) do
    {:ok, counter} = Agent.start_link(fn -> 0 end)
    log = new_log()

    reactor =
      Reactor.Builder.new()
      |> ok!(&Reactor.Builder.add_input(&1, :log))
      |> ok!(
        &Reactor.Builder.add_step(
          &1,
          :flaky,
          {ReversibleHandler, flaky_opts(counter, predicate)},
          [Argument.from_input(:log, :log)],
          max_retries: 5
        )
      )
      |> ok!(&Reactor.Builder.return(&1, :flaky))

    result = Reactor.run(reactor, %{log: log}, %{}, fully_reversible?: true)
    {result, Agent.get(counter, & &1)}
  end

  test "retry predicate true: two transient failures then success, 3 attempts" do
    {result, attempts} = run_flaky(fn reason -> reason == :transient end)
    assert {:ok, {:done, 3}, %Reactor{}} = result
    assert attempts == 3
  end

  test "retry predicate false: no retry, exactly one attempt" do
    {result, attempts} = run_flaky(fn _ -> false end)
    assert_step_failure(result, :transient)
    assert attempts == 1
  end

  test "undo/4 without inverse returns typed error carrying the exact step_iri" do
    opts = [forward: fn _, _ -> {:ok, 1} end, step_iri: "urn:step:orphan"]

    assert {:error, {:missing_undo_handler, "urn:step:orphan"}} =
             ReversibleHandler.undo(1, %{}, %{}, opts)

    # control: with an inverse the same call succeeds
    assert :ok =
             ReversibleHandler.undo(1, %{}, %{}, opts ++ [inverse: fn _, _ -> :ok end])
  end

  test "Reactor.Step module inverse uses its own undo/4" do
    log = new_log()

    reactor =
      Reactor.Builder.new()
      |> ok!(&Reactor.Builder.add_input(&1, :log))
      |> ok!(
        &Reactor.Builder.add_step(
          &1,
          :a,
          {ReversibleHandler,
           [
             forward: fn %{log: l}, _ -> record(l, :fwd_a) && {:ok, :va} end,
             inverse: ModuleInverse,
             step_iri: "urn:step:a"
           ]},
          [Argument.from_input(:log, :log)]
        )
      )
      |> ok!(
        &Reactor.Builder.add_step(
          &1,
          :b,
          {ReversibleHandler, failing_step(:b)},
          [Argument.from_input(:log, :log), Argument.from_result(:prev, :a)]
        )
      )
      |> ok!(&Reactor.Builder.return(&1, :b))

    assert_step_failure(
      Reactor.run(reactor, %{log: log}, %{}, fully_reversible?: true),
      :permanent
    )

    assert effects(log) == [:fwd_a, {:forward, :b}, {:module_undo, :va}]
  end

  # Each mutant carries its own exact expected effect log (oldest-first undo).
  @mutants [
    {[:x, :y_fail], [{:forward, :x}, {:forward, :y_fail}, {:inverse, :x, :x}]},
    {[:a, :b, :c, :d_fail],
     [
       {:forward, :a},
       {:forward, :b},
       {:forward, :c},
       {:forward, :d_fail},
       {:inverse, :a, :a},
       {:inverse, :b, :b},
       {:inverse, :c, :c}
     ]}
  ]

  for {{names, expected}, idx} <- Enum.with_index(@mutants) do
    test "falsifier mutant #{idx}: #{inspect(names)} rejected with exact effect log" do
      names = unquote(names)
      expected = unquote(Macro.escape(expected))

      steps =
        Enum.map(names, fn name ->
          s = Atom.to_string(name)

          if String.ends_with?(s, "_fail"),
            do: {name, failing_step(name)},
            else: {name, ok_step(name)}
        end)

      {result, effects, _} = run_chain(steps)
      assert_step_failure(result, :permanent)
      assert effects == expected
    end
  end

  defp bounded_step(counter, handler_max) do
    [
      forward: fn _args, _ctx ->
        Agent.update(counter, &(&1 + 1))
        {:error, :transient}
      end,
      retry_predicate: fn _ -> true end,
      step_iri: "urn:step:bounded"
    ] ++ if(handler_max, do: [max_retries: handler_max], else: [])
  end

  defp run_bounded(handler_max, reactor_max) do
    {:ok, counter} = Agent.start_link(fn -> 0 end)
    log = new_log()

    reactor =
      Reactor.Builder.new()
      |> ok!(&Reactor.Builder.add_input(&1, :log))
      |> ok!(
        &Reactor.Builder.add_step(
          &1,
          :bounded,
          {ReversibleHandler, bounded_step(counter, handler_max)},
          [Argument.from_input(:log, :log)],
          max_retries: reactor_max
        )
      )
      |> ok!(&Reactor.Builder.return(&1, :bounded))

    result = Reactor.run(reactor, %{log: log}, %{}, fully_reversible?: true)
    {result, Agent.get(counter, & &1)}
  end

  describe "handler-level :max_retries through a Reactor run" do
    test "bound hit falls through to :ok: 3 attempts, original error surfaces" do
      # Reactor allows 10 retries; handler bound 2 stops after attempts at try 0, 1, 2.
      # Without the bound check the step would run 11 times.
      {result, attempts} = run_bounded(2, 10)
      assert_step_failure(result, :transient)
      assert attempts == 3
    end

    test "bound 0 permits no retry: exactly one attempt" do
      {result, attempts} = run_bounded(0, 10)
      assert_step_failure(result, :transient)
      assert attempts == 1
    end

    test "no handler bound: Reactor's own max_retries is the exhaustion bound" do
      {result, attempts} = run_bounded(nil, 2)
      assert {:error, %Reactor.Error.Invalid{}} = result
      assert attempts == 3
    end
  end

  describe "undo returning :retry, driven by Reactor" do
    test "handler normalizes it to an UndoStepError; inverse runs exactly once" do
      log = new_log()

      retrying_inverse = [
        forward: fn %{log: l}, _ -> record(l, {:forward, :a}) && {:ok, :va} end,
        inverse: fn %{log: l}, _ -> record(l, {:inverse, :a}) && :retry end,
        step_iri: "urn:step:a"
      ]

      reactor =
        Reactor.Builder.new()
        |> ok!(&Reactor.Builder.add_input(&1, :log))
        |> ok!(
          &Reactor.Builder.add_step(
            &1,
            :a,
            {ReversibleHandler, retrying_inverse},
            [Argument.from_input(:log, :log)]
          )
        )
        |> ok!(
          &Reactor.Builder.add_step(
            &1,
            :b,
            {ReversibleHandler, failing_step(:b)},
            [Argument.from_input(:log, :log), Argument.from_result(:prev, :a)]
          )
        )
        |> ok!(&Reactor.Builder.return(&1, :b))

      assert {:error, %Reactor.Error.Invalid{errors: errors}} =
               Reactor.run(reactor, %{log: log}, %{}, fully_reversible?: true)

      assert Enum.any?(
               errors,
               &match?(
                 %Reactor.Error.Invalid.UndoStepError{error: {:undo_retry_unsupported, nil}},
                 &1
               )
             )

      assert Enum.any?(
               errors,
               &match?(%Reactor.Error.Invalid.RunStepError{error: :permanent}, &1)
             )

      assert effects(log) == [{:forward, :a}, {:forward, :b}, {:inverse, :a}]
    end
  end

  describe "Reactor.Step.can?/2" do
    test ":compensate is true regardless of options" do
      assert Reactor.Step.can?(%Reactor.Step{impl: {ReversibleHandler, []}}, :compensate)

      assert Reactor.Step.can?(
               %Reactor.Step{impl: {ReversibleHandler, [forward: &__MODULE__.id/2]}},
               :compensate
             )
    end

    test ":undo is false when impl carries no options (fallthrough clause)" do
      refute Reactor.Step.can?(%Reactor.Step{impl: ReversibleHandler}, :undo)
    end

    test ":undo is true with an inverse, via Reactor.Step.can?/2" do
      step = %Reactor.Step{impl: {ReversibleHandler, [inverse: &__MODULE__.id/2]}}
      assert Reactor.Step.can?(step, :undo)
    end
  end

  describe "undo/4 result normalization" do
    defp undo_with(inverse),
      do: ReversibleHandler.undo(:v, %{}, %{}, forward: fn _, _ -> {:ok, 1} end, inverse: inverse)

    test "inverse {:error, reason} passes through exactly" do
      assert {:error, :cannot_undo} = undo_with(fn _, _ -> {:error, :cannot_undo} end)
    end

    test "inverse {:retry, reason} becomes :undo_retry_unsupported" do
      assert {:error, {:undo_retry_unsupported, :later}} =
               undo_with(fn _, _ -> {:retry, :later} end)
    end

    test "inverse :retry becomes :undo_retry_unsupported with nil reason" do
      assert {:error, {:undo_retry_unsupported, nil}} = undo_with(fn _, _ -> :retry end)
    end

    test "invalid undo result is typed" do
      assert {:error, {:invalid_undo_result, :weird}} = undo_with(fn _, _ -> :weird end)
    end

    test "{:ok, _} normalizes to :ok" do
      assert :ok = undo_with(fn _, _ -> {:ok, :ignored} end)
    end

    test "raising inverse yields :undo_raised carrying the exception" do
      assert {:error, {:undo_raised, %RuntimeError{message: "kaboom"}}} =
               undo_with(fn _, _ -> raise "kaboom" end)
    end

    test "{mod, fun} inverse is called with forward result injected" do
      log = new_log()

      assert :ok =
               ReversibleHandler.undo(:fwd, %{log: log}, %{},
                 forward: fn _, _ -> {:ok, 1} end,
                 inverse: {__MODULE__.TupleInverse, :undo_it}
               )

      assert effects(log) == [{:tuple_undo, :fwd}]
    end
  end

  test "nil forward handler yields typed :invalid_handler error" do
    assert {:error, {:invalid_handler, nil}} =
             ReversibleHandler.run(%{}, %{}, forward: nil)
  end

  test "can?/2 :undo is true only with a non-nil inverse" do
    with_inv = %Reactor.Step{
      impl: {ReversibleHandler, [forward: &__MODULE__.id/2, inverse: &__MODULE__.id/2]}
    }

    without = %Reactor.Step{impl: {ReversibleHandler, [forward: &__MODULE__.id/2]}}
    nil_inv = %Reactor.Step{impl: {ReversibleHandler, [forward: &__MODULE__.id/2, inverse: nil]}}

    assert ReversibleHandler.can?(with_inv, :undo)
    refute ReversibleHandler.can?(without, :undo)
    refute ReversibleHandler.can?(nil_inv, :undo)
  end

  def id(_args, _ctx), do: {:ok, 1}

  defmodule TupleInverse do
    @moduledoc false
    def undo_it(args, _ctx) do
      Agent.update(args.log, &[{:tuple_undo, Map.fetch!(args, :__forward_result__)} | &1])
      :ok
    end
  end

  # The reactor error carries the step failure: Invalid{errors: [RunStepError{error: reason}]}.
  defp assert_step_failure(result, reason) do
    assert {:error, %Reactor.Error.Invalid{errors: errors}} = result

    assert Enum.any?(errors, &match?(%Reactor.Error.Invalid.RunStepError{error: ^reason}, &1)),
           "expected a RunStepError with #{inspect(reason)}, got: #{inspect(errors)}"
  end
end
