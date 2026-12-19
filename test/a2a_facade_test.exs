defmodule AshPPlan.A2A.FacadeTest do
  @moduledoc """
  Chicago court for `AshPPlan.A2A.Facade`: start-or-adopt idempotency, Await/Poll
  parking and signal resume, the closed nine-status mapping table, typed engine
  refusals (`:rejected` never `:working`), unknown-key refusals, and cancel.

  Real collaborators only: `Store.Ets`, `AshPPlan.Test.Effects`, and the
  engine's own `Durable.Steps.Await` / `Durable.Steps.Poll`.
  """

  use ExUnit.Case, async: false

  @moduletag :slow

  doctest AshPPlan.A2A.Facade

  alias AshPPlan.A2A.Facade
  alias AshPPlan.Reactor.Durable.{Engine, Status}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.Effects

  defmodule Effect do
    use Reactor.Step

    @impl true
    def run(_arguments, _context, options) do
      fx = Keyword.fetch!(options, :effects)
      effect = Keyword.fetch!(options, :effect)

      case Effects.run(fx, effect) do
        {:ok, n} -> {:ok, {effect, n}}
        {:error, _} = err -> err
      end
    end
  end

  defmodule Adapter do
    @behaviour AshPPlan.Reactor.Adapter

    alias AshPPlan.Reactor.Durable.Steps

    @impl true
    def id, do: :a2a_facade_fx

    @impl true
    def available?, do: true

    @impl true
    def ops, do: [:process_prepare, :process_finish, :event_await, :state_hold]

    @impl true
    def step(op, options) do
      table = %{
        process_prepare: {Effect, [effect: :prepare]},
        process_finish: {Effect, [effect: :finish]},
        event_await: {Steps.Await, [signal: "go", timeout: nil]},
        state_hold:
          {Steps.Poll,
           [
             until: {AshPPlan.Reactor.Adapters.Durable, :argument_until, [:ready]},
             every: 3_600_000
           ]}
      }

      AshPPlan.Reactor.Adapter.resolve(__MODULE__, table, op, options)
    end
  end

  @a2a_states [:submitted, :working, :input_required, :completed, :failed, :canceled, :rejected]

  @expected_mapping %{
    pending: :submitted,
    waiting: :input_required,
    polling: :working,
    unwinding: :working,
    cancelling: :working,
    unwind_blocked: :working,
    completed: :completed,
    failed: :failed,
    cancelled: :canceled
  }

  defp model(name, tasks) do
    {:ok, m} = AshPPlan.Workflow.Model.new(name: name, goal: name, tasks: tasks)
    m
  end

  defp simple_model,
    do:
      model("a2a_facade_simple", [
        [id: :prepare, capability: "Process.Prepare", depends_on: []],
        [id: :finish, capability: "Process.Finish", depends_on: [:prepare]]
      ])

  defp await_model,
    do:
      model("a2a_facade_await", [
        [id: :prepare, capability: "Process.Prepare", depends_on: []],
        [id: :await, capability: "Event.Await", depends_on: [:prepare]],
        [id: :finish, capability: "Process.Finish", depends_on: [:await]]
      ])

  defp poll_model,
    do:
      model("a2a_facade_poll", [
        [id: :prepare, capability: "Process.Prepare", depends_on: []],
        [id: :hold, capability: "State.Hold", depends_on: [:prepare]]
      ])

  defp bindings(effects) do
    Map.new(
      [
        {:prepare, "Process.Prepare"},
        {:finish, "Process.Finish"},
        {:await, "Event.Await"},
        {:hold, "State.Hold"}
      ],
      fn {task, cap} ->
        {task,
         %AshPPlan.Realization{
           capability: cap,
           provider: :a2a_facade_fx,
           binding: %{adapter: :a2a_facade_fx, op: AshPPlan.Realization.op_for(cap)},
           options: [effects: effects]
         }}
      end
    )
  end

  setup do
    previous = Application.get_env(:ash_pplan, :extra_adapters, %{})

    Application.put_env(
      :ash_pplan,
      :extra_adapters,
      Map.put(Map.new(previous), :a2a_facade_fx, Adapter)
    )

    on_exit(fn -> Application.put_env(:ash_pplan, :extra_adapters, previous) end)

    fx = :"a2a_facade_effects_#{System.unique_integer([:positive])}"
    {:ok, _} = Effects.start_link(name: fx)
    {:ok, store} = Ets.start_link([])

    %{store: store, fx: fx, opts: [store: store, store_module: Ets]}
  end

  # -- start-or-adopt & cancel -------------------------------------------------

  test "start_or_adopt/5 completes once, re-dispatch adopts, cancel on ended returns sealed result",
       %{store: store, fx: fx, opts: opts} do
    key = "facade-idem-1"

    assert {:ok, :completed, {:finish, 1} = result} =
             Facade.start_or_adopt(store, key, simple_model(), bindings(fx), opts)

    tape0 = Engine.steps(store, key, store_module: Ets)

    assert {:ok, :completed, ^result} =
             Facade.start_or_adopt(store, key, simple_model(), bindings(fx), opts)

    tape1 = Engine.steps(store, key, store_module: Ets)
    assert Enum.map(tape1, & &1.step_key) == Enum.map(tape0, & &1.step_key)
    assert {:ok, :completed, ^result} = Facade.cancel(store, key, opts)

    assert %{prepare: 1, finish: 1} == %{
             prepare: Effects.count(fx, :prepare),
             finish: Effects.count(fx, :finish)
           }
  end

  # -- await park / resume / explicit & invalid signal -------------------------

  test "await park reports :input_required; resume consumes signal once and repeat resume is sealed",
       %{store: store, fx: fx, opts: opts} do
    key = "facade-await-1"

    assert {:ok, :input_required, ["go"]} =
             Facade.start_or_adopt(store, key, await_model(), bindings(fx), opts)

    assert {:ok, :input_required,
            %{run_status: :waiting, waiters: ["go"], version: v0, error: nil}} =
             Facade.status(store, key, opts)

    assert {:ok, :completed, result} = Facade.resume(store, key, %{answer: 42}, opts)

    assert [%{name: "go", consumed_at: consumed}] = Ets.signals(store, key)
    refute is_nil(consumed)

    assert {:ok, :completed, %{run_status: :completed, version: v1, waiters: []}} =
             Facade.status(store, key, opts)

    assert v1 > v0
    assert {:ok, :completed, ^result} = Facade.resume(store, key, :second, opts)
    assert {:ok, :completed, %{version: ^v1}} = Facade.status(store, key, opts)

    assert %{prepare: 1, finish: 1} == %{
             prepare: Effects.count(fx, :prepare),
             finish: Effects.count(fx, :finish)
           }
  end

  test "resume accepts explicit valid :signal and refuses invalid :signal without moving state",
       %{store: store, fx: fx, opts: opts} do
    key = "facade-signal-1"

    assert {:ok, :input_required, _} =
             Facade.start_or_adopt(store, key, await_model(), bindings(fx), opts)

    assert {:error, {:invalid_signal, :not_a_string}} =
             Facade.resume(store, key, :payload, Keyword.put(opts, :signal, :not_a_string))

    assert {:ok, :input_required, %{run_status: :waiting}} = Facade.status(store, key, opts)

    assert {:ok, :completed, _} =
             Facade.resume(store, key, :payload, Keyword.put(opts, :signal, "go"))
  end

  # -- poll park ---------------------------------------------------------------

  test "poll park reports :working and resume refuses without a signal waiter",
       %{store: store, fx: fx, opts: opts} do
    key = "facade-poll-1"

    assert {:ok, :working, nil} =
             Facade.start_or_adopt(store, key, poll_model(), bindings(fx), opts)

    assert {:ok, :working, %{run_status: :polling, version: v}} = Facade.status(store, key, opts)
    assert {:error, :no_signal_waiter} = Facade.resume(store, key, %{}, opts)
    assert {:ok, :working, %{run_status: :polling, version: ^v}} = Facade.status(store, key, opts)
  end

  # -- closed status mapping & engine refusals ---------------------------------

  test "to_state/1 matches the closed nine-status table and refuses unmapped or A2A-only atoms" do
    all = Status.all()
    assert Enum.sort(all) == Enum.sort(Map.keys(@expected_mapping))
    assert length(all) == 9

    for {run_status, a2a_state} <- @expected_mapping do
      assert Facade.to_state(run_status) == {:ok, a2a_state}
      assert a2a_state in @a2a_states
      refute a2a_state == :working and run_status in [:completed, :failed, :cancelled]
    end

    for bad <- [:someday_status, :rejected, :auth_required] do
      assert {:error, {:unmapped_status, ^bad}} = Facade.to_state(bad)
      refute bad in all
    end
  end

  test "attempt/3 maps typed policy admission refusal to :rejected leaving sealed run untouched",
       %{store: store, fx: fx, opts: opts} do
    key = "facade-mapping-rejected-1"

    assert {:ok, :completed, _} =
             Facade.start_or_adopt(store, key, simple_model(), bindings(fx), opts)

    assert {:ok, :rejected, {:inadmissible_policy, {:not_a_driver, :garbage_driver}}} =
             Facade.attempt(store, key, Keyword.put(opts, :policy, :garbage_driver))

    assert {:ok, :completed, %{run_status: :completed}} = Facade.status(store, key, opts)

    assert %{prepare: 1, finish: 1} == %{
             prepare: Effects.count(fx, :prepare),
             finish: Effects.count(fx, :finish)
           }
  end

  test "status/ resume/ cancel/ attempt on an unknown key fail closed with :no_such_run",
       %{store: store, opts: opts} do
    assert {:error, :no_such_run} = Facade.status(store, "facade-never-was", opts)
    assert {:error, :no_such_run} = Facade.resume(store, "facade-never-was", 1, opts)
    assert {:error, :no_such_run} = Facade.cancel(store, "facade-never-was", opts)
    assert {:error, :no_such_run} = Facade.attempt(store, "facade-never-was", opts)
  end

  test ":rejected is terminal per the A2A Task state machine when :ash_a2a is loaded" do
    if Code.ensure_loaded?(AshA2A.Protocol.Task) do
      attrs = apply(AshA2A.Protocol.Task, :module_info, [:attributes])

      terminal =
        case Keyword.fetch(attrs, :terminal_states) do
          {:ok, [value]} -> value
          :error -> []
        end

      assert :rejected in terminal
      refute :working in terminal
    end
  end
end

defmodule AshPPlan.L11WalDurabilityTest do
  use ExUnit.Case, async: false
  @moduletag :slow

  alias AshPPlan.Reactor.Durable.Store.Wal

  setup do
    dir = Path.join(System.tmp_dir!(), "l11_wal_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, path: Path.join(dir, "wal.log")}
  end

  defp seed(path, ids) do
    {:ok, wal} = Wal.open(path)
    Enum.each(ids, fn id -> {:ok, _} = Wal.start_run(wal, %{id: id}) end)
    Wal.close(wal)
  end

  defp frame_offsets(bin, off \\ 0, acc \\ [])
  defp frame_offsets(<<>>, _off, acc), do: Enum.reverse(acc)

  defp frame_offsets(<<len::32, _crc::32, _p::binary-size(len), rest::binary>>, off, acc),
    do: frame_offsets(rest, off + 8 + len, [{off, len} | acc])

  defp flip_payload_byte(path, off) do
    bin = File.read!(path)
    <<pre::binary-size(^off + 8), b, post::binary>> = bin
    File.write!(path, <<pre::binary, Bitwise.bxor(b, 0xFF), post::binary>>)
  end

  test "acked frames are on disk after the ack (datasync path completes, file readable)", %{
    path: path
  } do
    {:ok, wal} = Wal.open(path)
    {:ok, _} = Wal.start_run(wal, %{id: "r1"})
    assert byte_size(File.read!(path)) > 8
    Wal.close(wal)
    {:ok, wal2} = Wal.open(path)
    assert Wal.get_run(wal2, "r1")
    Wal.close(wal2)
  end

  test "torn tail CRC failure truncates only the tail and keeps earlier frames", %{path: path} do
    seed(path, ["r1", "r2", "r3"])
    offs = path |> File.read!() |> frame_offsets()
    {last_off, _} = List.last(offs)
    flip_payload_byte(path, last_off)

    {:ok, wal} = Wal.open(path)
    assert Wal.get_run(wal, "r1")
    assert Wal.get_run(wal, "r2")
    assert Wal.get_run(wal, "r3") == nil
    Wal.close(wal)
    assert byte_size(File.read!(path)) == last_off
  end

  test "mid-stream CRC failure with intact later frames is a typed error, nothing dropped", %{
    path: path
  } do
    seed(path, ["r1", "r2", "r3"])
    before = File.read!(path)
    [_, {second_off, _}, _] = frame_offsets(before)
    flip_payload_byte(path, second_off)
    corrupted = File.read!(path)

    assert {:error, {:wal_integrity, {:crc_mismatch, ^second_off}}} = Wal.open(path)
    assert File.read!(path) == corrupted
  end

  test "length-field flip in a mid-stream frame is :bad_length, file untouched", %{path: path} do
    seed(path, ["r1", "r2", "r3"])
    [_, {second_off, _}, _] = path |> File.read!() |> frame_offsets()
    bin = File.read!(path)
    <<pre::binary-size(^second_off), _len::32, post::binary>> = bin
    File.write!(path, <<pre::binary, 0x7FFFFFF0::32, post::binary>>)
    corrupted = File.read!(path)

    assert {:error, {:wal_integrity, {:bad_length, ^second_off}}} = Wal.open(path)
    assert File.read!(path) == corrupted
  end

  test "genuine torn tail (partial final frame) is truncated and earlier frames kept", %{
    path: path
  } do
    seed(path, ["r1", "r2"])
    bin = File.read!(path)
    [_, {second_off, _}] = frame_offsets(bin)
    File.write!(path, binary_part(bin, 0, byte_size(bin) - 3))

    {:ok, wal} = Wal.open(path)
    assert Wal.get_run(wal, "r1")
    assert Wal.get_run(wal, "r2") == nil
    Wal.close(wal)
    assert byte_size(File.read!(path)) == second_off
  end
end

defmodule AshPPlanTest do
  use ExUnit.Case, async: true
  @moduletag :slow

  doctest AshPPlan.Capability

  defmodule TransformReactor do
    use Reactor

    input(:value)

    step :tag do
      argument(:value, input(:value))
      run(fn %{value: value}, _context -> {:ok, {:tagged, value}} end)
    end

    step :wrap do
      argument(:tagged, result(:tag))
      run(fn %{tagged: tagged}, _context -> {:ok, {:wrapped, tagged}} end)
    end

    return(:wrap)
  end

  test "public P-PLAN terms resolve to existing runtime owners" do
    assert %{target: "Reactor", status: "reuse"} =
             AshPPlan.projection("http://purl.org/net/p-plan#Plan")

    assert [%{target: "AshPPlan.Reactor.Durable", owner: "durable", status: "reuse"}] =
             AshPPlan.projections_for(:temporal)

    assert [%{status: "extension", owner: "ash_pplan"}] =
             AshPPlan.projections_for(:execution)

    assert [%{status: "extension", owner: "ash_pplan"}] =
             AshPPlan.projections_for(:evidence)

    assert [%{status: "reuse", owner: "durable", primitive: "durable ledger checkpoint store"}] =
             AshPPlan.projections_for(:persistence)
  end

  test "run/4 delegates multi-step execution to Reactor rather than a second executor" do
    assert {:ok, {:wrapped, {:tagged, :hello}}} = AshPPlan.run(TransformReactor, %{value: :hello})
  end
end

defmodule AshPPlan.W345.ReqPolicyTest do
  use ExUnit.Case, async: true

  alias AshPPlan.Reactor.Adapters.ReactorReq

  defmodule Srv do
    @behaviour Plug
    import Plug.Conn

    def init(o), do: o

    def call(%{request_path: "/big"} = conn, _),
      do: send_resp(conn, 200, String.duplicate("x", 5_000))

    def call(%{request_path: "/small"} = conn, _), do: send_resp(conn, 200, "ok")

    def call(%{request_path: "/redir"} = conn, _),
      do: conn |> put_resp_header("location", "/small") |> send_resp(302, "")
  end

  setup do
    {:ok, pid} =
      Bandit.start_link(plug: Srv, port: 0, ip: :loopback, startup_log: false)

    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    {:ok, base: "http://127.0.0.1:#{port}"}
  end

  test "every verb entry carries the shared policy" do
    for op <- ReactorReq.ops() do
      assert {:ok, {Reactor.Req.Step, kw}} = ReactorReq.step(op, [])

      for {k, v} <- ReactorReq.policy(), do: assert(kw[k] == v, "#{op}/#{k}")
      assert is_atom(kw[:fun])
    end
  end

  test "apply_policy clamps timeout and disables redirects" do
    args = ReactorReq.apply_policy(receive_timeout: 600_000, url: "http://x")
    assert args[:receive_timeout] == 15_000
    assert args[:redirect] == false
    assert args[:max_redirects] == 0
    assert args[:url] == "http://x"
    assert ReactorReq.apply_policy([])[:receive_timeout] == 15_000
    assert ReactorReq.apply_policy(receive_timeout: 100)[:receive_timeout] == 100
  end

  test "oversized response is truncated at the cap", %{base: base} do
    policy = Keyword.put(ReactorReq.policy(), :max_body_bytes, 1_000)
    args = ReactorReq.apply_policy([url: base <> "/big", retry: false], policy)
    {:ok, resp} = Reactor.Req.Step.run(Map.new(args) |> Enum.to_list(), %{}, fun: :get)
    assert byte_size(resp.body) == 1_000
    assert resp.private[:ash_pplan_body_truncated] == true
  end

  test "small response passes untouched and redirect is not followed", %{base: base} do
    {:ok, ok} =
      Reactor.Req.Step.run(ReactorReq.apply_policy(url: base <> "/small", retry: false), %{},
        fun: :get
      )

    assert ok.status == 200 and ok.body == "ok"
    refute ok.private[:ash_pplan_body_truncated]

    {:ok, r} =
      Reactor.Req.Step.run(ReactorReq.apply_policy(url: base <> "/redir", retry: false), %{},
        fun: :get
      )

    assert r.status == 302
  end
end
