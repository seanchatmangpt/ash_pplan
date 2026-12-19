defmodule AshPPlan.Reactor.Durable.Store.DetsReadNoSyncCourt do
  @moduledoc """
  Regression court for the DETS wedge fix:
    1. Read-only ops complete without `:dets.sync` (kill mid read-burst, reopen inside bound).
    2. `Dets.call/2` uses a finite positive `@call_timeout_ms <= 120_000`, never `:infinity`.
    3. Write + sync survives hard kill with monotonic seq continuity.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Reactor.Durable.{Checkpoint, Record}
  alias AshPPlan.Reactor.Durable.Store.Dets

  defp tmp_path do
    Path.join(
      System.tmp_dir!(),
      "ash_pplan_read_no_sync_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
    )
  end

  defp reductions(pid) do
    case Process.info(pid, :reductions) do
      {:reductions, n} -> n
      nil -> 0
    end
  end

  defp wait_until(fun, timeout_ms) do
    do_wait_until(fun, System.monotonic_time(:millisecond) + timeout_ms)
  end

  defp do_wait_until(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        :erlang.yield()
        do_wait_until(fun, deadline)
    end
  end

  defp read_mix(store) do
    %Record{} = Dets.get_run(store, "r1")
    _ = Dets.signals(store, "r1")
    _ = Dets.waiters(store, "r1")
    _ = Dets.list_runs(store)
    _ = Dets.checkpoints(store, "r1")
    _ = Dets.standing(store, "r1")
    _ = Dets.pending_signal(store, "r1", "go1")
  end

  test "kill mid read-burst reopens inside the bounded repair window" do
    path = tmp_path()
    on_exit(fn -> File.rm(path) end)
    Process.flag(:trap_exit, true)

    {:ok, s} = Dets.start_link(path: path)
    {:ok, _} = Dets.start_run(s, %{id: "r1", model: :m, bindings: %{}})
    for n <- 1..50, do: {:ok, _} = Dets.deliver_signal(s, "r1", "go#{n}", n)
    GenServer.stop(s, :normal)

    {:ok, s2} = Dets.start_link(path: path)
    control_before = reductions(s2)
    read_mix(s2)
    control_delta = reductions(s2) - control_before
    in_flight_threshold = max(div(control_delta, 2), 1000)
    base_reductions = reductions(s2)

    readers =
      for _ <- 1..8 do
        spawn(fn ->
          try do
            for _ <- 1..300, do: read_mix(s2)
          rescue
            _ -> :ok
          catch
            :exit, _ -> :ok
          end
        end)
      end

    assert wait_until(
             fn -> reductions(s2) >= base_reductions + in_flight_threshold end,
             10_000
           ),
           "read burst never reached #{in_flight_threshold} reductions (control #{control_delta})"

    Process.unlink(s2)
    down = Process.monitor(s2)
    Process.exit(s2, :kill)
    assert_receive {:DOWN, ^down, :process, ^s2, :killed}
    Enum.each(readers, &Process.exit(&1, :kill))

    {reopen_us, {:ok, s3}} = :timer.tc(fn -> Dets.start_link(path: path) end)
    assert reopen_us < 10_000_000, "reopen took #{div(reopen_us, 1000)}ms"
    assert %Record{id: "r1"} = Dets.get_run(s3, "r1")
    GenServer.stop(s3, :normal)
  end

  test "Dets.call/2 enforces a finite positive @call_timeout_ms bound" do
    src = Dets.module_info(:compile) |> Keyword.fetch!(:source) |> List.to_string()
    assert File.exists?(src), "DETS source not found at #{src}"
    assert {:ok, ast} = src |> File.read!() |> Code.string_to_quoted()

    {_, value} =
      Macro.prewalk(ast, nil, fn
        {:@, _, [{:call_timeout_ms, _, [v]}]} = node, nil -> {node, v}
        node, acc -> {node, acc}
      end)

    assert value != nil, "@call_timeout_ms not found in Dets source"
    {timeout_ms, []} = Code.eval_quoted(value)
    assert is_integer(timeout_ms) and timeout_ms > 0 and timeout_ms <= 120_000

    {_, call_forms} =
      Macro.prewalk(ast, [], fn
        {:defp, _, [{:call, _, [_, _]}, [do: body]]} = node, acc -> {node, [body | acc]}
        node, acc -> {node, acc}
      end)

    assert [body] = call_forms, "defp call/2 not found exactly once in Dets source"

    assert {{:., _, [{:__aliases__, _, [:GenServer]}, :call]}, _,
            [_, _, {:@, _, [{:call_timeout_ms, _, _}]}]} = body
  end

  test "write + sync survives hard kill with monotonic seq continuity" do
    path = tmp_path()
    on_exit(fn -> File.rm(path) end)
    Process.flag(:trap_exit, true)

    {:ok, s} = Dets.start_link(path: path)
    {:ok, _rec} = Dets.start_run(s, %{id: "r1", model: :m, bindings: %{a: 1}})
    {:ok, _cp} = Dets.record(s, "r1", "k1", "one", 42, %{})
    {:ok, sig} = Dets.deliver_signal(s, "r1", "go", :payload)

    Process.unlink(s)
    down = Process.monitor(s)
    Process.exit(s, :kill)
    assert_receive {:DOWN, ^down, :process, ^s, :killed}

    {:ok, s2} = Dets.start_link(path: path)
    assert %Record{bindings: %{a: 1}} = Dets.get_run(s2, "r1")
    assert %Checkpoint{output: 42} = Dets.checkpoints(s2, "r1")["k1"]
    assert Dets.pending_signal(s2, "r1", "go").id == sig.id

    {:ok, sig2} = Dets.deliver_signal(s2, "r1", "go", 2)
    assert sig2.seq > sig.seq and sig2.id > sig.seq
    GenServer.stop(s2, :normal)
  end
end

defmodule AshPPlan.Reactor.Durable.DetsReopenRetryTest do
  @moduledoc """
  Regression court for repair-aware DETS reopen: hard kill during a large-blob
  sync burst must reopen cleanly within 10s with the anchor run intact.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Record
  alias AshPPlan.Reactor.Durable.Store.Dets

  @reopen_budget_ms 10_000

  setup do
    Process.flag(:trap_exit, true)

    path =
      Path.join(
        System.tmp_dir!(),
        "ash_pplan_reopen_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
      )

    on_exit(fn ->
      File.rm(path)
      File.rm(path <> ".tmp")
    end)

    %{path: path}
  end

  test "kill mid-sync with large blobs reopens immediately within budget", %{path: path} do
    test_pid = self()

    holder =
      spawn(fn ->
        {:ok, store} = Dets.start_link(path: path)
        send(test_pid, {:store_up, store})

        receive do
          :stop -> :ok
        end
      end)

    assert_receive {:store_up, store}, 5_000
    assert {:ok, %Record{id: "anchor-run"}} = Dets.start_run(store, %{id: "anchor-run"})
    blob = :binary.copy(<<7>>, 1_024 * 1_024)

    {total_ms, {:ok, fresh}} =
      Enum.reduce(1..3, {0, {:ok, store}}, fn _round, {acc_ms, {:ok, current}} ->
        ctl_red = store_reductions(current)
        ctl_size = file_size(path)

        {:ok, _} =
          Dets.record(
            current,
            "anchor-run",
            "control-#{System.unique_integer([:positive])}",
            "control",
            blob,
            %{}
          )

        ctl_red_delta = store_reductions(current) - ctl_red
        ctl_size_delta = max(file_size(path) - ctl_size, 1)

        red_target = store_reductions(current) + max(ctl_red_delta * 3, 1000)
        size_target = file_size(path) + ctl_size_delta * 3

        writer =
          spawn(fn ->
            for i <- 0..300 do
              try do
                Dets.record(current, "anchor-run", "burst-#{i}", "burst", blob, %{})
              catch
                :exit, _ -> exit(:store_dead)
              end
            end
          end)

        assert wait_until(
                 fn ->
                   store_reductions(current) >= red_target and file_size(path) >= size_target
                 end,
                 10_000
               ),
               "writer burst never reached sync-in-progress"

        Process.exit(current, :kill)
        ref = Process.monitor(current)

        assert_receive {:DOWN, ^ref, :process, ^current, reason}
                       when reason in [:killed, :noproc],
                       5_000

        {elapsed_us, {:ok, next}} = :timer.tc(fn -> Dets.start_link(path: path) end)
        elapsed_ms = div(elapsed_us, 1_000)
        assert elapsed_ms < @reopen_budget_ms

        send(writer, :done)
        {acc_ms + elapsed_ms, {:ok, next}}
      end)

    assert total_ms < @reopen_budget_ms
    assert %Record{id: "anchor-run"} = Dets.get_run(fresh, "anchor-run")

    send(holder, :stop)
    GenServer.stop(fresh, :normal)
  end

  defp file_size(path) do
    case File.stat(path) do
      {:ok, %File.Stat{size: n}} -> n
      {:error, _} -> 0
    end
  end

  defp store_reductions(pid) do
    case Process.info(pid, :reductions) do
      {:reductions, n} -> n
      nil -> 0
    end
  end

  defp wait_until(fun, timeout_ms) do
    do_wait_until(fun, System.monotonic_time(:millisecond) + timeout_ms)
  end

  defp do_wait_until(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        :erlang.yield()
        do_wait_until(fun, deadline)
    end
  end
end

defmodule AshPPlan.Hardening.FondPolicyFuzzTest do
  @moduledoc """
  Seeded fuzz court for `AshPPlan.FOND` (`new/2`, `check/1`, `validate_policy/4`):
  totality, normalization closure, exact defect reasons, and mode lattice.
  """

  use ExUnit.Case, async: true

  @moduletag :slow

  alias AshPPlan.FOND

  @states [:a, :b, :c, :done]
  @actions [:go, :retry]

  defp transition_garbage do
    [
      nil,
      :atom,
      42,
      1.5,
      "x",
      "",
      <<0, 255>>,
      [],
      [:a],
      {:t},
      self(),
      make_ref(),
      fn -> :ok end,
      MapSet.new([:a]),
      %{a: :not_a_map},
      %{a: %{x: :not_a_list}},
      %{a: %{x: nil}},
      %{a: %{x: []}},
      %{a: %{x: [:done, :done]}}
    ]
  end

  defp goal_garbage, do: [nil, :atom, 42, "goals", %{}, {:t}, self()]

  defp rng do
    :rand.seed(:exsss, {2026, 1_000_000, 300_000})
    fn n -> :rand.uniform(n) end
  end

  defp pick(r, pool), do: Enum.at(pool, r.(length(pool)) - 1)

  defp random_domain(r) do
    transitions =
      for s <- @states, r.(2) == 1, into: %{} do
        actions =
          for a <- @actions, r.(2) == 1, into: %{} do
            {a, Enum.uniq(for _ <- 1..r.(3), do: pick(r, @states))}
          end

        {s, if(map_size(actions) == 0, do: %{go: [hd(@states)]}, else: actions)}
      end

    transitions = if map_size(transitions) == 0, do: %{a: %{go: [:done]}}, else: transitions
    goals = Enum.filter(@states, fn _s -> r.(2) == 1 end)
    {:ok, domain} = FOND.new(transitions, goals)
    domain
  end

  defp assert_typed_error({:error, %{reason: reason}}, _ctx) when is_atom(reason), do: :ok

  defp assert_typed_error(other, ctx),
    do: flunk("off-contract #{ctx}: #{inspect(other, limit: 5)}")

  describe "new/2 totality and check/1 normalization closure" do
    test "new/2 is total over garbage transitions x goals and refuses exact defects" do
      for transitions <- transition_garbage(), goals <- goal_garbage() do
        case FOND.new(transitions, goals) do
          {:ok, %FOND{}} ->
            :ok

          other ->
            assert_typed_error(
              other,
              "new(#{inspect(transitions, limit: 2)}, #{inspect(goals, limit: 2)})"
            )
        end
      end

      assert {:error, %{reason: :empty_nondeterministic_outcome, state: :a, action: :x}} =
               FOND.new(%{a: %{x: []}}, [])

      assert {:error, %{reason: :invalid_nondeterministic_outcomes, state: :a, action: :x}} =
               FOND.new(%{a: %{x: :not_a_list}}, [])

      assert {:error, %{reason: :invalid_actions, state: :a, actions: :not_a_map}} =
               FOND.new(%{a: :not_a_map}, [])

      assert {:error, %{reason: :invalid_goals, goals: :nope}} = FOND.new(%{}, :nope)
      assert {:error, %{reason: :invalid_transition_relation}} = FOND.new(:not_a_map, [])
    end

    test "every admitted domain passes check/1; actions/outcomes stay empty on garbage" do
      r = rng()
      garbage_terms = [nil, :atom, 42, "s", {:t}, %{}]

      for _ <- 1..50 do
        domain = random_domain(r)
        assert FOND.check(domain) == :ok

        for term <- garbage_terms do
          assert FOND.actions(domain, term) == []
          assert FOND.outcomes(domain, term, term) == []
        end
      end
    end

    test "check/1 refuses malformed hand-built structs and accepts normalized ones" do
      bad_cases = [
        {:garbage, %{reason: :invalid_domain, detail: :not_a_fond_domain}},
        {%FOND{states: %{}, goals: MapSet.new(), transitions: %{}},
         %{reason: :invalid_domain, detail: :not_a_fond_domain}},
        {%FOND{states: MapSet.new([:a]), goals: [], transitions: %{}},
         %{reason: :invalid_domain, detail: :not_a_fond_domain}},
        {%FOND{
           states: MapSet.new([:a, :done]),
           goals: MapSet.new([:done]),
           transitions: %{a: %{go: [:done, :done]}, done: %{}}
         }, %{reason: :invalid_domain, detail: :unnormalized_transitions}},
        {%FOND{
           states: MapSet.new([:a]),
           goals: MapSet.new([]),
           transitions: %{a: %{go: [:done]}}
         }, %{reason: :invalid_domain, detail: :undeclared_states, states: [:done]}}
      ]

      for {input, expected} <- bad_cases do
        assert {:error, ^expected} = FOND.check(input)
      end

      good = %FOND{
        states: MapSet.new([:a, :done]),
        goals: MapSet.new([:done]),
        transitions: %{a: %{go: [:done]}, done: %{}}
      }

      assert :ok = FOND.check(good)
    end
  end

  describe "validate_policy/4 totality, defects, and mode lattice" do
    test "total over valid domain x garbage policy/initial/mode and over garbage domains" do
      r = rng()
      domain = random_domain(r)
      policies = [nil, :atom, 42, "p", [], {:t}, MapSet.new([:x]), %{nope: :go}, %{missing: :go}]
      initials = [nil, :atom, 42, "i", {:t} | MapSet.to_list(domain.states)]
      modes = [:strong, :strong_cyclic, :bogus, nil, 42, "strong"]

      for policy <- policies, initial <- initials, mode <- modes do
        case FOND.validate_policy(domain, policy, initial, mode) do
          {:ok, %{semantics: sem}} when sem in [:strong, :strong_cyclic] -> :ok
          other -> assert_typed_error(other, "validate_policy(#{inspect(mode)})")
        end
      end

      bad_domains = [
        nil,
        :atom,
        42,
        "d",
        [],
        {:t},
        %{},
        %FOND{states: %{}, goals: MapSet.new(), transitions: %{}},
        %{states: [], goals: [], transitions: %{}}
      ]

      for bad <- bad_domains do
        assert_typed_error(
          FOND.validate_policy(bad, %{a: :go}, :a, :strong_cyclic),
          "bad domain #{inspect(bad, limit: 2)}"
        )
      end
    end

    test "policy defects carry exact typed reasons" do
      {:ok, domain} = FOND.new(%{pending: %{attempt: [:done]}, done: %{}}, [:done])

      assert {:error, %{reason: :missing_policy_action, state: :pending}} =
               FOND.validate_policy(domain, %{}, :pending, :strong)

      assert {:error, %{reason: :unavailable_policy_action, state: :pending, action: :bogus}} =
               FOND.validate_policy(domain, %{pending: :bogus}, :pending, :strong)

      assert {:error, %{reason: :unknown_policy_states, states: [:nope]}} =
               FOND.validate_policy(domain, %{nope: :attempt}, :pending, :strong)

      assert {:error, %{reason: :unknown_initial_state, state: :nope}} =
               FOND.validate_policy(domain, %{pending: :attempt}, :nope, :strong)

      assert {:error, %{reason: :invalid_policy_request}} =
               FOND.validate_policy(domain, %{pending: :attempt}, :pending, :bogus)

      assert {:error, %{reason: :invalid_policy_request}} =
               FOND.validate_policy(:garbage, %{pending: :attempt}, :pending, :strong)
    end

    test "mode lattice: retry cycle is :not_strong yet :strong_cyclic; strong implies strong_cyclic" do
      {:ok, cycle} = FOND.new(%{pending: %{attempt: [:pending, :done]}, done: %{}}, [:done])
      policy = %{pending: :attempt}

      assert {:error, %{reason: :not_strong}} =
               FOND.validate_policy(cycle, policy, :pending, :strong)

      assert {:ok,
              %{
                semantics: :strong_cyclic,
                reachable_states: [:done, :pending],
                reachable_count: 2,
                ignored_policy_states: []
              }} = FOND.validate_policy(cycle, policy, :pending, :strong_cyclic)

      {:ok, straight} = FOND.new(%{pending: %{attempt: [:done]}, done: %{}}, [:done])

      assert {:ok, %{semantics: :strong}} =
               FOND.validate_policy(straight, policy, :pending, :strong)

      assert {:ok, %{semantics: :strong_cyclic}} =
               FOND.validate_policy(straight, policy, :pending, :strong_cyclic)
    end

    test "seed reproducibility produces identical domain/check stream" do
      run = fn ->
        r = rng()
        for _ <- 1..50, do: FOND.check(random_domain(r))
      end

      assert run.() == run.()
    end
  end
end
