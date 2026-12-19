defmodule AshPPlan.ReactorOutcomeFixtures.Succeeds do
  @moduledoc "Reactor that completes with a value."

  use Reactor

  input(:value)

  step :double do
    argument :value, input(:value)
    run fn %{value: value}, _context -> {:ok, value * 2} end
  end

  return :double
end

defmodule AshPPlan.ReactorOutcomeFixtures.Halts do
  @moduledoc "Reactor whose only step halts, so `Reactor.run/4` returns `{:halted, reactor}`."

  use Reactor

  step :pause do
    run fn _arguments, _context -> {:halt, :awaiting_approval} end
  end

  return :pause
end

defmodule AshPPlan.ReactorOutcomeFixtures.Fails do
  @moduledoc "Reactor whose only step fails without retry."

  use Reactor

  step :explode do
    max_retries 0
    run fn _arguments, _context -> {:error, :boom} end
  end

  return :explode
end

defmodule AshPPlan.StateMachineIntegrationResource do
  @moduledoc """
  Shared `AshStateMachine` fixture resource used by
  `AshPPlan.StateMachineTest` and `AshPPlan.StateMachineChartsTest`.

  Lives under `test/support` (compiled via `mix compile` through
  `elixirc_paths(:test)`) rather than being inlined into either test file, so
  it is guaranteed to be defined before any test references it regardless of
  the order ExUnit requires individual `*_test.exs` files in.
  """

  use Ash.Resource,
    domain: nil,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshStateMachine]

  state_machine do
    initial_states [:pending]
    deprecated_states [:legacy]

    transitions do
      transition :advance, from: :pending, to: :complete
      transition :*, from: :*, to: :cancelled
    end
  end

  actions do
    default_accept :*
    defaults [:read, :create]

    update :advance do
      change transition_state(:complete)
    end

    update :cancel do
      change transition_state(:cancelled)
    end
  end

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshPPlan.ControlPlaneIntegrationDomain do
  @moduledoc false

  use Ash.Domain, validate_config_inclusion?: false
end

defmodule AshPPlan.ControlPlaneIntegrationResource do
  @moduledoc """
  Shared AshStateMachine fixture resource for `AshPPlan.ControlPlaneTest`.

  Lives under `test/support` so it is compiled before protocol consolidation
  instead of being defined while the test file is loaded.
  """

  use Ash.Resource,
    domain: nil,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshStateMachine]

  state_machine do
    initial_states [:pending]

    transitions do
      transition :process, from: :pending, to: :complete
    end
  end

  actions do
    default_accept :*
    defaults [:create]

    read :read do
      primary? true
      pagination keyset?: true
    end

    update :process do
      change transition_state(:complete)
    end
  end

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshPPlan.DescriptorFixtures.Domain do
  @moduledoc false

  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshPPlan.DescriptorFixtures.PlainResource
    resource AshPPlan.DescriptorFixtures.MinimalLifecycle
    resource AshPPlan.DescriptorFixtures.ConfiguredLifecycle
    resource AshPPlan.DescriptorFixtures.PolicyGuardedLifecycle
    resource AshPPlan.DescriptorFixtures.PolicyBypassGroupLifecycle
  end
end

defmodule AshPPlan.DescriptorFixtures.PlainResource do
  @moduledoc "Ash resource without AshStateMachine."

  use Ash.Resource,
    domain: AshPPlan.DescriptorFixtures.Domain,
    data_layer: Ash.DataLayer.Ets

  actions do
    default_accept :*
    defaults [:read, :create]
  end

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshPPlan.DescriptorFixtures.MinimalLifecycle do
  @moduledoc """
  AshStateMachine resource with one concrete transition and nothing optional:
  no `action: :*`, no policies, no `next_state`, no upsert transition. It also
  declares an update action literally named `:all` that has no transition.
  """

  use Ash.Resource,
    domain: AshPPlan.DescriptorFixtures.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshStateMachine]

  state_machine do
    initial_states [:draft]
    # ash_state_machine 0.2.13 does not guarantee `default_initial_state` is
    # back-propagated onto the `state` attribute: its `SetDefaultInitialState`
    # transformer declares no before?/after? constraints, so Spark's
    # `Transformer.sort/1` may emit `AddState` first, compiling `state` with
    # `default: nil` (creates then fail "attribute state is required").
    # Declaring it explicitly is compile-verified by `AddState`.
    default_initial_state :draft

    transitions do
      transition :publish, from: :draft, to: :published
    end
  end

  actions do
    default_accept :*
    defaults [:read, :create]

    update :publish do
      change transition_state(:published)
    end

    update :all
  end

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshPPlan.DescriptorFixtures.ConfiguredLifecycle do
  @moduledoc """
  AshStateMachine resource that configures the optional lifecycle surfaces that
  compile without a SAT solver: `next_state`, an upsert create transition and an
  `action: :*` transition. `:legacy` is deprecated but explicitly referenced by
  a transition, so AshStateMachine keeps it in the wildcard universe.
  `PolicyGuardedLifecycle` covers the `ValidNextState` policy preflight.
  """

  use Ash.Resource,
    domain: AshPPlan.DescriptorFixtures.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshStateMachine]

  state_machine do
    initial_states [:pending]
    default_initial_state :pending
    deprecated_states [:legacy]

    transitions do
      transition :advance, from: :pending, to: :complete
      transition :restore, from: :legacy, to: :pending
      transition :upsert_pending, from: :*, to: :pending
      transition :*, from: :complete, to: :archived
    end
  end

  actions do
    default_accept :*
    defaults [:read]

    create :upsert_pending do
      upsert? true
      change transition_state(:pending)
    end

    update :advance do
      require_atomic? false
      change next_state()
    end

    update :archive do
      change transition_state(:archived)
    end

    update :restore do
      change transition_state(:pending)
    end
  end

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshPPlan.DescriptorFixtures.PolicyGuardedLifecycle do
  @moduledoc """
  AshStateMachine resource whose policies use `AshStateMachine.Checks.ValidNextState`,
  the only configuration that makes `policy_preflight?` a resource fact.
  (`Ash.Policy.Authorizer` needs a SAT solver, so `simple_sat` is a test dependency.)
  """

  use Ash.Resource,
    domain: AshPPlan.DescriptorFixtures.Domain,
    data_layer: Ash.DataLayer.Ets,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  state_machine do
    initial_states [:draft]
    # Same ash_state_machine 0.2.13 transformer-ordering contract as
    # MinimalLifecycle: without an explicit default the compiled `state`
    # attribute can end up with `default: nil`.
    default_initial_state :draft

    transitions do
      transition :publish, from: :draft, to: :published
    end
  end

  policies do
    policy action_type(:create) do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if always()
    end

    policy action_type(:update) do
      authorize_if AshStateMachine.Checks.ValidNextState
    end
  end

  actions do
    default_accept :*
    defaults [:read, :create]

    update :publish do
      change transition_state(:published)
    end
  end

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshPPlan.DescriptorFixtures.PolicyBypassGroupLifecycle do
  @moduledoc """
  AshStateMachine resource whose update policy is a **bypass** policy carrying
  `AshStateMachine.Checks.ValidNextState`. Pins that the capability probe counts
  a ValidNextState check behind `bypass?: true` as configuring the preflight —
  not just top-level `policy` blocks.
  """

  use Ash.Resource,
    domain: AshPPlan.DescriptorFixtures.Domain,
    data_layer: Ash.DataLayer.Ets,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  state_machine do
    initial_states [:draft]
    default_initial_state :draft

    transitions do
      transition :publish, from: :draft, to: :published
    end
  end

  policies do
    policy action_type(:create) do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if always()
    end

    bypass action_type(:update) do
      authorize_if AshStateMachine.Checks.ValidNextState
    end
  end

  actions do
    default_accept :*
    defaults [:read, :create]

    update :publish do
      change transition_state(:published)
    end
  end

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshPPlan.Test.DetsStressHelper do
  @moduledoc false

  import ExUnit.Assertions

  alias AshPPlan.Reactor.Durable.Store.Dets

  defguard store_exit?(reason)
           when reason in [:killed, :noproc, :normal] or
                  (is_tuple(reason) and tuple_size(reason) == 2 and
                     elem(reason, 0) in [:killed, :noproc])

  def install_extra_adapter!(key, module) do
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), key, module)
    )

    ExUnit.Callbacks.on_exit(fn ->
      Application.put_env(:ash_pplan, :extra_adapters, previous)
    end)

    :ok
  end

  def raw_tmp_dets_path(prefix) do
    path =
      Path.join(
        System.tmp_dir!(),
        "#{prefix}-#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}.dets"
      )

    rm_dets_files(path)
    path
  end

  def tmp_dets_path!(prefix) do
    path = raw_tmp_dets_path(prefix)
    ExUnit.Callbacks.on_exit(fn -> rm_dets_files(path) end)
    path
  end

  def rm_dets_files(path) do
    File.rm(path)
    File.rm(path <> ".lock")
  end

  def reset_ets_table!(name) do
    if :ets.whereis(name) == :undefined do
      :ets.new(name, [:named_table, :public, :set])
    else
      :ets.delete_all_objects(name)
    end

    ExUnit.Callbacks.on_exit(fn ->
      if :ets.whereis(name) != :undefined, do: :ets.delete(name)
    end)

    name
  end

  def kill_and_await_down!(pid, timeout_ms \\ 10_000)

  def kill_and_await_down!(pid, timeout_ms) when is_pid(pid) do
    if Process.alive?(pid) do
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        timeout_ms -> flunk("process #{inspect(pid)} did not exit within #{timeout_ms}ms")
      end
    else
      :ok
    end
  end

  def kill_and_await_down!(_other, _timeout_ms), do: :ok

  def wedged?(store) when is_pid(store) do
    GenServer.call(store, {:get_run, "__ping__"}, 2_000)
    false
  catch
    :exit, _ -> true
  end

  def wedged?(_), do: true

  def store_reductions(pid) when is_pid(pid) do
    case Process.info(pid, :reductions) do
      {:reductions, r} -> r
      nil -> 0
    end
  end

  def store_reductions(_), do: 0

  def await_store_activity!(store, base_red, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_store_activity(store, base_red, deadline)
  end

  defp do_await_store_activity(store, base_red, deadline) do
    cond do
      not Process.alive?(store) ->
        :ok

      store_reductions(store) > base_red ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        :ok

      true ->
        :erlang.yield()
        do_await_store_activity(store, base_red, deadline)
    end
  end

  def await_entered!(tag, count, timeout_ms) do
    do_await_entered!(tag, count, System.monotonic_time(:millisecond) + timeout_ms)
  end

  defp do_await_entered!(_tag, 0, _deadline), do: :ok

  defp do_await_entered!(tag, remaining, deadline) do
    wait_ms = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^tag, _, _} -> do_await_entered!(tag, remaining - 1, deadline)
    after
      wait_ms -> flunk("timed out waiting for #{tag} (#{remaining} remaining)")
    end
  end

  def wait_until?(pred, ms \\ 30_000) do
    do_wait_until?(pred, System.monotonic_time(:millisecond) + ms)
  end

  defp do_wait_until?(pred, deadline) do
    cond do
      pred.() ->
        true

      System.monotonic_time(:millisecond) > deadline ->
        false

      true ->
        :erlang.yield()
        do_wait_until?(pred, deadline)
    end
  end

  def wait_until!(pred, ms \\ 30_000, msg \\ "wait_until timed out") do
    unless wait_until?(pred, ms), do: flunk(msg)
    :ok
  end

  # Spawn an unlinked keeper process that owns the reopened Dets store so a caller's exit
  # signal cannot tear down the freshly reopened GenServer after unlink/1.
  def open_under_keeper!(path, opts \\ []) do
    budget_ms = Keyword.get(opts, :budget_ms, 10_000)
    retry? = Keyword.get(opts, :retry?, true)
    label = Keyword.get(opts, :label, "REOPEN_REFUSED")
    me = self()

    keeper =
      spawn(fn ->
        # Trap before start_link so init {:stop, ...} reports a typed failure instead of
        # silently killing the keeper.
        Process.flag(:trap_exit, true)

        receive do
          {:open, ^path} ->
            deadline = System.monotonic_time(:millisecond) + budget_ms
            reopen_loop(me, path, deadline, retry?, nil)
        end
      end)

    send(keeper, {:open, path})

    receive do
      {:reopened, pid} ->
        {keeper, pid}

      {:reopen_failed, {:error, {:path_in_use, _}} = reason} ->
        flunk("#{label}{#{inspect(reason)}, slots=#{inspect(path_lock_slots(), limit: 20)}}")

      {:reopen_failed, reason} ->
        flunk("#{label}{open_failed, reason=#{inspect(reason, limit: 15)}}")
    after
      budget_ms ->
        bt =
          case Process.info(keeper, :backtrace) do
            {:backtrace, bin} -> bin
            nil -> "keeper DEAD"
          end

        flunk(
          "#{label}{:zombie_lock, budget_ms=#{budget_ms}}\n" <>
            "keeper alive=#{Process.alive?(keeper)} backtrace:\n" <> bt
        )
    end
  end

  defp reopen_loop(me, path, deadline, retry?, first_error) do
    res =
      try do
        Dets.start_link(path: path)
      rescue
        e -> {:raised, e}
      end

    case res do
      {:ok, pid} ->
        send(me, {:reopened, pid})

        receive do
          :done -> GenServer.stop(pid)
        end

      {:error, _reason} = other ->
        if retry? and System.monotonic_time(:millisecond) < deadline do
          :erlang.yield()
          reopen_loop(me, path, deadline, retry?, first_error || other)
        else
          send(me, {:reopen_failed, first_error || other})
        end

      other ->
        send(me, {:reopen_failed, other})
    end
  end

  defp path_lock_slots do
    case :ets.whereis(AshPPlan.Reactor.Durable.Store.Dets.PathLock) do
      :undefined ->
        []

      tab ->
        Enum.map(:ets.tab2list(tab), fn {p, owner, _tick} ->
          {p, owner, alive: Process.alive?(owner)}
        end)
    end
  end

  def release_keeper(keeper) when is_pid(keeper) do
    if Process.alive?(keeper), do: send(keeper, :done)
    :ok
  end

  def release_keeper(_), do: :ok

  def stop_store(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      try do
        GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  def stop_store(_), do: :ok

  # Run `fun.(store)` under a supervised task with a hard timeout; brutal-kill + recover +
  # retry on wedge. An exit/assertion failure fails immediately without retrying.
  def bounded_sweep(store_fn, label, timeout_ms, attempts, recover_fn, fun) do
    do_bounded_sweep(store_fn, label, timeout_ms, attempts, recover_fn, fun)
  end

  defp do_bounded_sweep(_store_fn, label, _timeout_ms, 0, _recover_fn, _fun) do
    flunk("DRAIN_REFUSED{#{label}}: store wedged on every attempt")
  end

  defp do_bounded_sweep(store_fn, label, timeout_ms, attempts, recover_fn, fun) do
    store = store_fn.()
    task = Task.async(fn -> fun.(store) end)

    case Task.yield(task, timeout_ms) do
      {:ok, value} ->
        {store, value}

      {:exit, reason} ->
        flunk("DRAIN_REFUSED{#{label}}: exited: #{inspect(reason, limit: 20)}")

      nil ->
        Task.shutdown(task, :brutal_kill)
        IO.puts(:stderr, "[stress-wedge] #{label} exceeded #{timeout_ms}ms; recovering")
        recover_fn.(store)
        do_bounded_sweep(store_fn, label, timeout_ms, attempts - 1, recover_fn, fun)
    end
  end
end
