defmodule AshPPlan.Test.PaymentServer do
  @moduledoc """
  Real local HTTP payment authorizer (Bandit + Plug) on an ephemeral loopback port.

  `POST /payments/authorize` answers with the status returned by the `:mode`
  function (200, 402 or 503; default 200). Every request is counted.
  """
  @behaviour Plug
  import Plug.Conn

  @type t :: %{url: String.t(), stop: (-> :ok), counter: pid(), server: pid(), port: integer()}

  @spec start(keyword()) :: {:ok, t()}
  def start(opts \\ []) do
    mode = Keyword.get(opts, :mode, fn _n -> 200 end)
    {:ok, counter} = Agent.start_link(fn -> 0 end)

    {:ok, server} =
      Bandit.start_link(
        plug: {__MODULE__, %{counter: counter, mode: mode}},
        port: 0,
        ip: :loopback,
        startup_log: false
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    stop = fn ->
      safely(fn -> if Process.alive?(server), do: Supervisor.stop(server, :normal, 5_000) end)
      safely(fn -> if Process.alive?(counter), do: Agent.stop(counter) end)
      :ok
    end

    {:ok,
     %{url: "http://127.0.0.1:#{port}", stop: stop, counter: counter, server: server, port: port}}
  end

  defp safely(fun) do
    fun.()
  catch
    :exit, _ -> :ok
  end

  @doc "Number of requests the server has received."
  @spec request_count(t() | pid()) :: non_neg_integer()
  def request_count(%{counter: c}), do: request_count(c)
  def request_count(c) when is_pid(c), do: Agent.get(c, & &1)

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "POST", request_path: "/payments/authorize"} = conn, %{
        counter: counter,
        mode: mode
      }) do
    n = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)

    case mode.(n) do
      200 -> json(conn, 200, ~s({"status":"authorized"}))
      402 -> json(conn, 402, ~s({"status":"declined"}))
      503 -> json(conn, 503, ~s({"status":"unavailable"}))
      other when is_integer(other) -> json(conn, other, ~s({"status":"error"}))
    end
  end

  def call(conn, %{counter: _}), do: send_resp(conn, 404, "not found")

  defp json(conn, status, body) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, body)
  end
end

defmodule AshPPlan.Test.FulfillmentRobot do
  @moduledoc """
  Real OTP state machine standing in for the pick robot.

  States: `:idle :picking :carrying :packing_station :fault`. `{:pick, sku}`
  moves idle -> picking -> carrying -> packing_station on a short timer; `:fault`
  is entered via `fault/1`. Subscribers receive `{:robot_event, pid, state}`.
  """
  use GenServer

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts)

  @doc "Send a command. Returns `:ok` or `{:error, reason}`."
  def command(pid, {:pick, _sku} = cmd), do: GenServer.call(pid, {:command, cmd})
  def subscribe(pid, subscriber \\ self()), do: GenServer.call(pid, {:subscribe, subscriber})
  def state(pid), do: GenServer.call(pid, :state)
  def command_count(pid), do: GenServer.call(pid, :command_count)
  def fault(pid), do: GenServer.call(pid, :fault)
  def reset(pid), do: GenServer.call(pid, :reset)

  @impl true
  def init(opts) do
    {:ok,
     %{
       state: :idle,
       step_ms: Keyword.get(opts, :step_ms, 10),
       subs: MapSet.new(),
       count: 0,
       sku: nil
     }}
  end

  @impl true
  def handle_call({:command, {:pick, sku}}, _from, %{state: :idle} = s) do
    s = %{s | count: s.count + 1, sku: sku} |> transition(:picking)
    Process.send_after(self(), {:advance, :carrying}, s.step_ms)
    {:reply, :ok, s}
  end

  def handle_call({:command, _}, _from, s),
    do: {:reply, {:error, {:busy, s.state}}, %{s | count: s.count + 1}}

  def handle_call({:subscribe, pid}, _from, s),
    do: {:reply, :ok, %{s | subs: MapSet.put(s.subs, pid)}}

  def handle_call(:state, _from, s), do: {:reply, s.state, s}
  def handle_call(:command_count, _from, s), do: {:reply, s.count, s}
  def handle_call(:fault, _from, s), do: {:reply, :ok, transition(s, :fault)}
  def handle_call(:reset, _from, s), do: {:reply, :ok, transition(s, :idle)}

  @impl true
  def handle_info({:advance, :carrying}, %{state: :picking} = s) do
    Process.send_after(self(), {:advance, :packing_station}, s.step_ms)
    {:noreply, transition(s, :carrying)}
  end

  def handle_info({:advance, :packing_station}, %{state: :carrying} = s),
    do: {:noreply, transition(s, :packing_station)}

  def handle_info({:advance, _}, s), do: {:noreply, s}

  defp transition(s, new) do
    Enum.each(s.subs, &send(&1, {:robot_event, self(), new}))
    %{s | state: new}
  end
end

defmodule AshPPlan.Test.FulfillmentWorker do
  @moduledoc """
  Real supervised, restartable worker process. Registered under a name so
  availability is observable via `Process.whereis/1`; `start_count/1` survives
  restarts through an Agent-free counter kept in `:persistent_term`-free ETS.
  """
  use GenServer

  def child_spec(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    %{id: name, start: {__MODULE__, :start_link, [opts]}, restart: :permanent, type: :worker}
  end

  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def ping(name \\ __MODULE__), do: GenServer.call(name, :ping)
  def starts(name \\ __MODULE__), do: GenServer.call(name, :starts)

  @impl true
  def init(opts) do
    counter = Keyword.get(opts, :counter) || :counters.new(1, [])
    :counters.add(counter, 1, 1)
    {:ok, %{counter: counter}}
  end

  @impl true
  def handle_call(:ping, _from, s), do: {:reply, :pong, s}
  def handle_call(:starts, _from, s), do: {:reply, :counters.get(s.counter, 1), s}
end

defmodule AshPPlan.Test.QualifiedFulfillmentCollab do
  @moduledoc """
  Starts the real collaborators (payment HTTP server, robot, worker) under one
  test supervisor. Returns handles and a `stop` fun.
  """
  alias AshPPlan.Test.{FulfillmentRobot, FulfillmentWorker, PaymentServer}

  def start(opts \\ []) do
    {:ok, sup} = Supervisor.start_link([], strategy: :one_for_one)
    {:ok, payment} = PaymentServer.start(Keyword.take(opts, [:mode]))
    counter = :counters.new(1, [])
    worker_name = Keyword.get(opts, :worker_name, FulfillmentWorker)

    {:ok, robot} =
      Supervisor.start_child(sup, %{
        id: :robot,
        start: {FulfillmentRobot, :start_link, [Keyword.take(opts, [:step_ms])]}
      })

    worker_spec = FulfillmentWorker.child_spec(name: worker_name, counter: counter)
    {:ok, worker} = Supervisor.start_child(sup, worker_spec)

    stop = fn ->
      payment.stop.()

      try do
        if Process.alive?(sup), do: Supervisor.stop(sup, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end

      :ok
    end

    {:ok,
     %{
       payment: payment,
       robot: robot,
       worker: worker,
       worker_name: worker_name,
       supervisor: sup,
       stop: stop
     }}
  end
end
