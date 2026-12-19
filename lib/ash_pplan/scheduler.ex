defmodule AshPPlan.Scheduler do
  @moduledoc """
  Pure OTP delayed-job dispatch: a supervised `GenServer` over `Process.send_after/3`.

  A job is one of

    * `{:send, pid_or_name, message}` - deliver `message` to a process,
    * `{module, function, args}` - apply in a fresh unlinked task,
    * a zero-arity function - call in a fresh unlinked task.

  Jobs are held in memory; they do not survive a scheduler restart. Callers that
  need restart-survival record the continuation in `AshPPlan.Reactor.Durable`
  and re-`schedule/3` from their own recovery path. No queue, database or retry
  engine is involved: supervision owns restarts.

      iex> {:ok, pid} = AshPPlan.Scheduler.start_link(name: nil)
      iex> {:ok, id} = AshPPlan.Scheduler.schedule({:send, self(), :tick}, 0, server: pid)
      iex> is_integer(id)
      true
      iex> receive do
      ...>   :tick -> :delivered
      ...> after
      ...>   2_000 -> :timeout
      ...> end
      :delivered
  """

  use GenServer

  @type job :: {:send, pid() | atom(), term()} | {module(), atom(), [term()]} | (-> term())
  @type id :: pos_integer()

  @doc "Child spec for a supervision tree. Accepts `:name` (default `#{inspect(__MODULE__)}`)."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :name, __MODULE__),
      start: {__MODULE__, :start_link, [opts]},
      type: :worker,
      restart: :permanent
    }
  end

  @doc "Starts the scheduler. `name: nil` starts it unregistered."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    case Keyword.get(opts, :name, __MODULE__) do
      nil -> GenServer.start_link(__MODULE__, :ok)
      name -> GenServer.start_link(__MODULE__, :ok, name: name)
    end
  end

  @doc """
  Schedules `job` to dispatch after `delay_ms` milliseconds.

  Options: `:server` (pid or registered name, default `#{inspect(__MODULE__)}`).
  Returns `{:ok, id}` or a typed refusal.
  """
  @spec schedule(job(), non_neg_integer(), keyword()) :: {:ok, id()} | {:error, map()}
  def schedule(job, delay_ms, opts \\ [])

  @max_delay_ms 4_294_967_295

  def schedule(job, delay_ms, opts)
      when is_integer(delay_ms) and delay_ms >= 0 and delay_ms <= @max_delay_ms do
    if valid_job?(job) do
      GenServer.call(Keyword.get(opts, :server, __MODULE__), {:schedule, job, delay_ms})
    else
      {:error, %{reason: :invalid_scheduler_job, job: job}}
    end
  end

  def schedule(_job, delay_ms, _opts),
    do: {:error, %{reason: :invalid_scheduler_delay, delay_ms: delay_ms}}

  @doc "Cancels a pending job. Returns `{:error, :not_found}` if it already fired."
  @spec cancel(GenServer.server(), id()) :: :ok | {:error, :not_found}
  def cancel(server \\ __MODULE__, id), do: GenServer.call(server, {:cancel, id})

  @doc "Returns the ids of jobs still pending."
  @spec pending(GenServer.server()) :: [id()]
  def pending(server \\ __MODULE__), do: GenServer.call(server, :pending)

  @impl GenServer
  def init(:ok), do: {:ok, %{next_id: 1, jobs: %{}}}

  @impl GenServer
  def handle_call({:schedule, job, delay_ms}, _from, state) do
    id = state.next_id
    # SLEEP-CLASS: SCHEDULING
    timer = Process.send_after(self(), {:fire, id}, delay_ms)

    {:reply, {:ok, id}, %{state | next_id: id + 1, jobs: Map.put(state.jobs, id, {job, timer})}}
  end

  def handle_call({:cancel, id}, _from, state) do
    case Map.pop(state.jobs, id) do
      {nil, _jobs} ->
        {:reply, {:error, :not_found}, state}

      {{_job, timer}, jobs} ->
        Process.cancel_timer(timer)
        {:reply, :ok, %{state | jobs: jobs}}
    end
  end

  def handle_call(:pending, _from, state),
    do: {:reply, state.jobs |> Map.keys() |> Enum.sort(), state}

  @impl GenServer
  def handle_info({:fire, id}, state) do
    case Map.pop(state.jobs, id) do
      {nil, _jobs} ->
        {:noreply, state}

      {{job, _timer}, jobs} ->
        dispatch(job)
        {:noreply, %{state | jobs: jobs}}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp dispatch({:send, target, message}) when is_pid(target), do: send(target, message)

  defp dispatch({:send, target, message}) when is_atom(target) do
    case Process.whereis(target) do
      nil -> :ok
      pid -> send(pid, message)
    end
  end

  defp dispatch({m, f, a}), do: Task.start(fn -> apply(m, f, a) end)
  defp dispatch(fun) when is_function(fun, 0), do: Task.start(fun)

  defp valid_job?({:send, target, _msg})
       when is_pid(target) or (is_atom(target) and target not in [nil, true, false]),
       do: true

  defp valid_job?({m, f, a}) when is_atom(m) and is_atom(f) and is_list(a), do: true
  defp valid_job?(fun) when is_function(fun, 0), do: true
  defp valid_job?(_), do: false
end
