defmodule AshPPlan.MirrorSim.Ext02.Host do
  @moduledoc """
  Owns the real collaborators behind the ext02 routes: one `Store.Ets` and one
  `AshPPlan.Test.Effects` agent (names distinct from the `/durable` host), plus any test-clock
  agents the wire installs (the `Clock` agent is linked to its creator, so it must be created
  here and not in a short-lived request process). `terminate/2` stops everything synchronously.
  """
  use GenServer

  alias AshPPlan.Reactor.Durable.Clock

  @store :mirror_sim_ext02_store
  @fx :mirror_sim_ext02_effects

  def store, do: @store
  def fx, do: @fx

  @spec ensure() :: :ok
  def ensure do
    case GenServer.start(__MODULE__, [], name: __MODULE__) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end
  end

  @spec reset() :: :ok
  def reset do
    if Process.whereis(__MODULE__), do: GenServer.stop(__MODULE__)
    ensure()
  end

  @doc "Install a test clock from inside the host process; `nil` means `use_test_clock/0`."
  @spec use_test_clock(DateTime.t() | nil) :: :ok
  def use_test_clock(start), do: GenServer.call(__MODULE__, {:use_test_clock, start})

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    {:ok, store} = AshPPlan.Reactor.Durable.Store.Ets.start_link(name: @store)
    {:ok, fx} = AshPPlan.Test.Effects.start_link(name: @fx)
    {:ok, %{store: store, fx: fx, clocks: []}}
  end

  @impl true
  def handle_call({:use_test_clock, start}, _from, s) do
    pid = if start == nil, do: Clock.use_test_clock(), else: Clock.use_test_clock(start)
    {:reply, :ok, %{s | clocks: [pid | s.clocks]}}
  end

  @impl true
  def handle_info(_msg, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s) do
    Enum.each(s.clocks, fn pid -> if Process.alive?(pid), do: Agent.stop(pid) end)
    if Process.alive?(s.fx), do: Agent.stop(s.fx)
    if Process.alive?(s.store), do: GenServer.stop(s.store)
    :ok
  end
end

defmodule AshPPlan.MirrorSim.Ext02 do
  @moduledoc """
  Mirror-sim routes (mounted at `/ext02/*`) for `AshPPlan.Reactor.Durable.Testing`,
  `AshPPlan.Reactor.Durable.Clock` and `AshPPlan.Reactor.Durable.RingBuffer`.

  Testing routes drive a run on a host-owned real `Store.Ets` (the caller must have installed
  `AshPPlan.Test.DurableFx`'s adapter). Clock routes act on the process-global test clock.
  RingBuffer routes act on the real global ring table. Typed refusals are HTTP 422
  `{"refused":true,"broken_term":...,"reason":...}`; bad input never yields 500.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Ext02.Host
  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.Reactor.Durable.{Clock, Engine, RingBuffer, Testing}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.DurableFx

  plug(:match)
  plug(:dispatch)

  @sm [store_module: Ets]

  @doc "Surfaces mirrored by this area (every arity, defaults included)."
  def surfaces do
    t = "/ext02/testing"
    c = "/ext02/clock"
    r = "/ext02/ring"

    [
      {Testing, :drain, 1, "#{t}/drain"},
      {Testing, :drain, 2, "#{t}/drain"},
      {Testing, :tape, 2, "#{t}/tape"},
      {Testing, :recorded, 3, "#{t}/recorded"},
      {Testing, :status, 2, "#{t}/status"},
      {Testing, :age_deadline, 4, "#{t}/age_deadline"},
      {Testing, :age_deadline, 5, "#{t}/age_deadline"},
      {Testing, :signal, 3, "#{t}/signal"},
      {Testing, :signal, 4, "#{t}/signal"},
      {Testing, :waiting_on, 2, "#{t}/waiting_on"},
      {Testing, :waiting_on, 3, "#{t}/waiting_on"},
      {Clock, :add, 2, "#{c}/add"},
      {Clock, :now, 0, "#{c}/now"},
      {Clock, :reset, 0, "#{c}/reset"},
      {Clock, :use_test_clock, 0, "#{c}/use_test_clock"},
      {Clock, :use_test_clock, 1, "#{c}/use_test_clock"},
      {RingBuffer, :capacity, 0, "#{r}/capacity"},
      {RingBuffer, :init, 0, "#{r}/init"},
      {RingBuffer, :push, 3, "#{r}/push"},
      {RingBuffer, :push, 4, "#{r}/push"},
      {RingBuffer, :evict_now, 0, "#{r}/evict_now"},
      {RingBuffer, :read_batch, 1, "#{r}/read_batch"},
      {RingBuffer, :read_batch, 2, "#{r}/read_batch"},
      {RingBuffer, :head_seq, 0, "#{r}/head_seq"},
      {RingBuffer, :prune, 1, "#{r}/prune"}
    ]
    |> Enum.map(fn {m, f, a, rt} -> %{module: m, fun: f, arity: a, route: rt} end)
  end

  # ---- testing --------------------------------------------------------------------------

  post "/testing/start" do
    safe(conn, fn ->
      case conn.params["id"] do
        id when is_binary(id) and id != "" ->
          {:ok, rec} = Engine.start(Host.store(), DurableFx.attrs(id, effects: Host.fx()), @sm)
          ok(conn, %{"id" => rec.id})

        other ->
          refuse(conn, "bad_id", other)
      end
    end)
  end

  post "/testing/drain" do
    safe(conn, fn ->
      p = conn.params

      with {:ok, opts} <- drain_opts(p) do
        out =
          if opts == [],
            do: Testing.drain(Host.store()),
            else: Testing.drain(Host.store(), opts)

        ok(conn, %{"outcomes" => Enum.map(out, &drain_item/1)})
      else
        {:error, term, reason} -> refuse(conn, term, reason)
      end
    end)
  end

  get "/testing/tape" do
    with_run(conn, fn id -> ok(conn, %{"tape" => Testing.tape(Host.store(), id)}) end)
  end

  get "/testing/recorded" do
    with_run(conn, fn id ->
      case conn.params["name"] do
        name when is_binary(name) and name != "" ->
          atom = String.to_existing_atom(name)
          ok(conn, %{"output" => enc(Testing.recorded(Host.store(), id, atom))})

        other ->
          refuse(conn, "bad_name", other)
      end
    end)
  end

  get "/testing/status" do
    with_run(conn, fn id -> ok(conn, %{"status" => enc(Testing.status(Host.store(), id))}) end)
  end

  post "/testing/signal" do
    with_run(conn, fn id ->
      p = conn.params
      name = p["name"] || DurableFx.signal_name()

      result =
        if Map.has_key?(p, "payload"),
          do: Testing.signal(Host.store(), id, name, p["payload"]),
          else: Testing.signal(Host.store(), id, name)

      case result do
        {:ok, _} -> ok(conn, %{"delivered" => true})
        {:error, reason} -> refuse(conn, "signal_refused", reason)
      end
    end)
  end

  get "/testing/waiting_on" do
    with_run(conn, fn id ->
      names =
        if conn.params["explicit_opts"] in [true, "true"],
          do: Testing.waiting_on(Host.store(), id, @sm),
          else: Testing.waiting_on(Host.store(), id)

      ok(conn, %{"waiting_on" => names})
    end)
  end

  post "/testing/age_deadline" do
    with_run(conn, fn id ->
      p = conn.params

      case {p["name"], p["ms"]} do
        {name, ms} when is_binary(name) and is_integer(ms) and ms >= 0 ->
          try do
            result =
              if p["explicit_opts"] in [true, "true"],
                do: Testing.age_deadline(Host.store(), id, name, ms, @sm),
                else: Testing.age_deadline(Host.store(), id, name, ms)

            ok(conn, %{"result" => enc(result)})
          rescue
            e in ArgumentError -> refuse(conn, "no_deadline_waiter", Exception.message(e))
          end

        other ->
          refuse(conn, "bad_age_args", other)
      end
    end)
  end

  # ---- clock ----------------------------------------------------------------------------

  post "/clock/use_test_clock" do
    safe(conn, fn ->
      case conn.params["start"] do
        nil ->
          Host.use_test_clock(nil)
          ok(conn, %{"installed" => true, "now" => DateTime.to_iso8601(Clock.now())})

        s when is_binary(s) ->
          case DateTime.from_iso8601(s) do
            {:ok, dt, _} ->
              Host.use_test_clock(dt)
              ok(conn, %{"installed" => true, "now" => DateTime.to_iso8601(Clock.now())})

            {:error, reason} ->
              refuse(conn, "bad_start", reason)
          end

        other ->
          refuse(conn, "bad_start", other)
      end
    end)
  end

  get "/clock/now" do
    safe(conn, fn -> ok(conn, %{"now" => DateTime.to_iso8601(Clock.now())}) end)
  end

  post "/clock/reset" do
    safe(conn, fn -> ok(conn, %{"reset" => Clock.reset() == :ok}) end)
  end

  post "/clock/add" do
    safe(conn, fn ->
      p = conn.params

      with t when is_binary(t) <- p["t"],
           {:ok, dt, _} <- DateTime.from_iso8601(t),
           ms when is_integer(ms) and ms >= 0 <- p["ms"] do
        ok(conn, %{"result" => DateTime.to_iso8601(Clock.add(dt, ms))})
      else
        other -> refuse(conn, "bad_add_args", other)
      end
    end)
  end

  # ---- ring buffer ----------------------------------------------------------------------

  get "/ring/capacity" do
    safe(conn, fn -> ok(conn, %{"capacity" => RingBuffer.capacity()}) end)
  end

  post "/ring/init" do
    safe(conn, fn -> ok(conn, %{"init" => RingBuffer.init() == :ok}) end)
  end

  post "/ring/push" do
    safe(conn, fn ->
      p = conn.params

      case p["run_id"] do
        run_id when is_binary(run_id) and run_id != "" ->
          case p["meta"] do
            nil ->
              {:ok, seq} = RingBuffer.push(run_id, p["step_name"], p["output"])
              ok(conn, %{"seq" => seq})

            %{} = meta ->
              {:ok, seq} = RingBuffer.push(run_id, p["step_name"], p["output"], meta)
              ok(conn, %{"seq" => seq})

            other ->
              refuse(conn, "bad_meta", other)
          end

        other ->
          refuse(conn, "bad_run_id", other)
      end
    end)
  end

  post "/ring/evict_now" do
    safe(conn, fn -> ok(conn, %{"evicted" => RingBuffer.evict_now() == :ok}) end)
  end

  get "/ring/head_seq" do
    safe(conn, fn -> ok(conn, %{"head_seq" => RingBuffer.head_seq()}) end)
  end

  get "/ring/read_batch" do
    safe(conn, fn ->
      p = conn.params

      with {:ok, from} <- int(p["from_seq"], 0),
           {:ok, limit} <- opt_limit(p["limit"]) do
        entries =
          case limit do
            nil -> RingBuffer.read_batch(from)
            n -> RingBuffer.read_batch(from, n)
          end

        ok(conn, %{"entries" => Enum.map(entries, &entry/1)})
      else
        {:error, reason} -> refuse(conn, "bad_read_args", reason)
      end
    end)
  end

  post "/ring/prune" do
    safe(conn, fn ->
      case conn.params["ack_seq"] do
        n when is_integer(n) and n >= 0 -> ok(conn, %{"pruned" => RingBuffer.prune(n) == :ok})
        other -> refuse(conn, "bad_ack_seq", other)
      end
    end)
  end

  match _ do
    Json.refuse(conn, "unknown_route", conn.request_path, 404)
  end

  # ---- helpers --------------------------------------------------------------------------

  @doc false
  def entry({seq, run_id, step_name, output, meta, _ts}),
    do: [seq, enc(run_id), enc(step_name), enc(output), enc(meta)]

  defp drain_opts(p) do
    keys = Enum.filter(["max_rounds", "advance"], &Map.has_key?(p, &1))

    Enum.reduce_while(keys, {:ok, []}, fn
      "max_rounds", {:ok, acc} ->
        case p["max_rounds"] do
          n when is_integer(n) and n >= 0 -> {:cont, {:ok, [{:max_rounds, n} | acc]}}
          other -> {:halt, {:error, "bad_max_rounds", other}}
        end

      "advance", {:ok, acc} ->
        case p["advance"] do
          nil -> {:cont, {:ok, [{:advance, nil} | acc]}}
          "next_deadline" -> {:cont, {:ok, [{:advance, :next_deadline} | acc]}}
          other -> {:halt, {:error, "bad_advance", other}}
        end
    end)
  end

  @doc false
  def drain_item({run_id, outcome}),
    do: %{"run_id" => run_id, "tag" => tag(outcome), "outcome" => enc(outcome)}

  @doc false
  def tag(o) when is_atom(o), do: Atom.to_string(o)
  def tag(o) when is_tuple(o) and tuple_size(o) > 0, do: tag(elem(o, 0))
  def tag(_), do: "other"

  defp with_run(conn, fun) do
    safe(conn, fn ->
      case conn.params["run_id"] do
        id when is_binary(id) and id != "" -> fun.(id)
        other -> refuse(conn, "bad_run_id", other)
      end
    end)
  end

  defp int(nil, default), do: {:ok, default}
  defp int(n, _) when is_integer(n) and n >= 0, do: {:ok, n}

  defp int(s, _) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} when n >= 0 -> {:ok, n}
      _ -> {:error, s}
    end
  end

  defp int(other, _), do: {:error, other}

  defp opt_limit(nil), do: {:ok, nil}

  defp opt_limit(v) do
    case int(v, 1) do
      {:ok, n} when n > 0 -> {:ok, n}
      {:ok, n} -> {:error, n}
      err -> err
    end
  end

  @doc false
  def enc(nil), do: nil
  def enc(v) when is_boolean(v) or is_number(v), do: v
  def enc(v) when is_atom(v), do: Atom.to_string(v)
  def enc(v) when is_binary(v), do: if(String.valid?(v), do: v, else: inspect(v))
  def enc(%DateTime{} = v), do: DateTime.to_iso8601(v)
  def enc(%_{} = v), do: inspect(v, limit: 50)
  def enc(v) when is_list(v), do: Enum.map(v, &enc/1)
  def enc(v) when is_tuple(v), do: v |> Tuple.to_list() |> Enum.map(&enc/1)
  def enc(v) when is_map(v), do: Map.new(v, fn {k, x} -> {key(k), enc(x)} end)
  def enc(v), do: inspect(v, limit: 50)

  defp key(k) when is_binary(k), do: k
  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k), do: inspect(k)

  defp safe(conn, fun) do
    Host.ensure()
    fun.()
  rescue
    e -> refuse(conn, "exception", Exception.message(e))
  catch
    :exit, reason -> refuse(conn, "exit", inspect(reason, limit: 20))
  end

  defp ok(conn, map), do: Json.send_json(conn, 200, map)
  defp refuse(conn, term, reason), do: Json.refuse(conn, term, reason)
end

defmodule AshPPlan.MirrorSim.Ext03.Gate do
  @moduledoc """
  Real step implementation the `/ext03/health_gate` scenario routes run through
  `HealthGate.execute/4`. `pre_check/2` refuses when `arguments["margin"]` is below 22.
  """

  @doc "Fail-closed margin check."
  def pre_check(arguments, _context) do
    case Map.get(arguments, "margin") do
      m when is_number(m) and m < 22 -> {:error, {:margin_below_minimum, m}}
      _ -> :ok
    end
  end

  @doc "Outcome capture hook (observable by the caller only through the result)."
  def post_telemetry(_value, _arguments, _context), do: :ok
end

defmodule AshPPlan.MirrorSim.Ext03 do
  @moduledoc """
  Mirror-sim routes (finishing wave, lane Ext03), mounted at `/ext03/*`. Mirrors
  `Reactor.Durable.PolicyDriver`, `Engine.drive_policy/3|lease_ms/0|runnable/2,3`,
  `Compensations.Poll|Dispatch.compensate/4`, `Steps.Dispatch.signal_name/1`,
  `HealthGate.execute/4` and `Reactor.Adapters.Durable.argument_until|clock_reached|step_signal`.

  Bodies arrive pre-parsed (`conn.body_params`). Durable scenarios run against the real
  `Store.Ets` owned by `AshPPlan.MirrorSim.Durable.Host`. FOND states and actions are JSON
  strings end to end. Typed refusals are HTTP 422
  `{"refused":true,"broken_term":...,"reason":...}`; bad input never answers 500.
  """
  use Plug.Router

  alias AshPPlan.FOND
  alias AshPPlan.MirrorSim.Durable.Host
  alias AshPPlan.MirrorSim.Ext03.Gate
  alias AshPPlan.Reactor.Adapters.Durable, as: DurableAdapter
  alias AshPPlan.Reactor.Durable.{Clock, Engine, HealthGate, PolicyDriver}
  alias AshPPlan.Reactor.Durable.Compensations.{Dispatch, Poll}
  alias AshPPlan.Reactor.Durable.Steps.Dispatch, as: StepsDispatch
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.DurableFx
  alias AshPPlan.Workflow.Model

  plug(:match)
  plug(:dispatch)

  @sm [store_module: Ets]
  @ids [:t1, :t2, :t3, :t4, :t5, :t6]

  @doc "Surfaces mirrored by this area."
  def surfaces do
    [
      {PolicyDriver, :new, 2, "/ext03/policy/new"},
      {PolicyDriver, :new, 3, "/ext03/policy/new"},
      {PolicyDriver, :from_model, 1, "/ext03/policy/from_model"},
      {PolicyDriver, :from_model, 2, "/ext03/policy/from_model"},
      {PolicyDriver, :admit, 1, "/ext03/policy/admit"},
      {PolicyDriver, :goal?, 2, "/ext03/policy/goal"},
      {PolicyDriver, :decide, 2, "/ext03/policy/decide"},
      {PolicyDriver, :observe, 4, "/ext03/policy/observe"},
      {PolicyDriver, :fingerprint, 1, "/ext03/policy/fingerprint"},
      {Engine, :drive_policy, 3, "/ext03/engine/drive_policy"},
      {Engine, :lease_ms, 0, "/ext03/engine/lease_ms"},
      {Engine, :runnable, 2, "/ext03/engine/runnable"},
      {Engine, :runnable, 3, "/ext03/engine/runnable"},
      {Poll, :compensate, 4, "/ext03/compensate"},
      {Dispatch, :compensate, 4, "/ext03/compensate"},
      {StepsDispatch, :signal_name, 1, "/ext03/steps_dispatch/signal_name"},
      {HealthGate, :execute, 4, "/ext03/health_gate"},
      {DurableAdapter, :argument_until, 3, "/ext03/adapter/argument_until"},
      {DurableAdapter, :clock_reached, 3, "/ext03/adapter/clock_reached"},
      {DurableAdapter, :step_signal, 2, "/ext03/adapter/step_signal"}
    ]
    |> Enum.map(fn {m, f, a, r} -> %{module: m, fun: f, arity: a, route: r} end)
  end

  # ---- PolicyDriver ---------------------------------------------------------------------

  post "/policy/new" do
    safe(conn, fn ->
      case new_driver(params(conn)) do
        {:ok, driver} -> reply(conn, 200, %{"driver" => drv(driver)})
        {:error, e} -> refuse_error(conn, e)
      end
    end)
  end

  post "/policy/from_model" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, model} <- scenario_model(b),
           {:ok, opts} <- mode_opts(b) do
        result =
          if opts == [],
            do: PolicyDriver.from_model(model),
            else: PolicyDriver.from_model(model, opts)

        case result do
          {:ok, driver} -> reply(conn, 200, %{"driver" => drv(driver)})
          {:error, e} -> refuse_error(conn, e)
        end
      else
        {:error, e} -> refuse_error(conn, e)
      end
    end)
  end

  post "/policy/admit" do
    safe(conn, fn ->
      b = params(conn)

      result =
        if b["not_a_driver"] == true do
          PolicyDriver.admit(:bogus)
        else
          with {:ok, driver} <- raw_driver(b), do: PolicyDriver.admit(driver)
        end

      case result do
        :ok -> reply(conn, 200, %{"admitted" => true})
        {:error, e} -> refuse_error(conn, e)
      end
    end)
  end

  post "/policy/goal" do
    safe(conn, fn ->
      b = params(conn)

      case raw_driver(b) do
        {:ok, d} -> reply(conn, 200, %{"goal" => PolicyDriver.goal?(d, b["state"])})
        {:error, e} -> refuse_error(conn, e)
      end
    end)
  end

  post "/policy/decide" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, d} <- raw_driver(b) do
        case PolicyDriver.decide(d, b["state"]) do
          {:ok, action} -> reply(conn, 200, %{"decision" => "action", "action" => enc(action)})
          {:done, state} -> reply(conn, 200, %{"decision" => "done", "state" => enc(state)})
          {:error, e} -> refuse_error(conn, e)
        end
      else
        {:error, e} -> refuse_error(conn, e)
      end
    end)
  end

  post "/policy/observe" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, d} <- raw_driver(b) do
        case PolicyDriver.observe(d, b["state"], b["action"], b["observed"]) do
          {:ok, o} -> reply(conn, 200, %{"observed" => enc(o)})
          {:error, e} -> refuse_error(conn, e)
        end
      else
        {:error, e} -> refuse_error(conn, e)
      end
    end)
  end

  post "/policy/fingerprint" do
    safe(conn, fn ->
      case raw_driver(params(conn)) do
        {:ok, d} -> reply(conn, 200, %{"fingerprint" => PolicyDriver.fingerprint(d)})
        {:error, e} -> refuse_error(conn, e)
      end
    end)
  end

  # ---- Engine ---------------------------------------------------------------------------

  get "/engine/lease_ms" do
    safe(conn, fn -> reply(conn, 200, %{"lease_ms" => Engine.lease_ms()}) end)
  end

  post "/engine/start" do
    safe(conn, fn ->
      case params(conn)["run_id"] do
        id when is_binary(id) and id != "" ->
          {:ok, rec} = start_run(id)
          reply(conn, 200, %{"run_id" => id, "status" => enc(rec.status)})

        other ->
          refuse(conn, "bad_run_id", other)
      end
    end)
  end

  get "/engine/runnable" do
    safe(conn, fn ->
      now = Clock.now()

      reply(conn, 200, %{
        "runnable2" => Engine.runnable(Host.store(), now),
        "runnable3" => Engine.runnable(Host.store(), now, @sm),
        "now" => DateTime.to_iso8601(now)
      })
    end)
  end

  post "/engine/drive_policy" do
    safe(conn, fn ->
      b = params(conn)
      run_id = b["run_id"] || "ext03-run-#{System.unique_integer([:positive])}"

      driver_result = if is_map(b["policy"]), do: raw_driver(b), else: new_driver(b)

      with {:ok, driver} <- driver_result do
        if b["no_run"] != true, do: {:ok, _} = start_run(run_id)

        opts =
          @sm ++
            [policy: driver, execute: executor(driver, b)] ++
            if(is_integer(b["max_steps"]), do: [max_steps: b["max_steps"]], else: [])

        drive_reply(conn, run_id, Engine.drive_policy(Host.store(), run_id, opts))
      else
        {:error, e} -> refuse_error(conn, e)
      end
    end)
  end

  # ---- compensations --------------------------------------------------------------------

  post "/compensate" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, mod} <- comp_module(b["step"]),
           {:ok, ctx, run_id} <- comp_context(b["context"], b["run_id"]) do
        case mod.compensate(b["reason"], b["arguments"] || %{}, ctx, []) do
          :ok ->
            names = if run_id, do: undo_signals(run_id), else: []
            reply(conn, 200, %{"compensated" => true, "run_id" => run_id, "undo" => names})

          {:error, {:saga_undo_refused, detail}} ->
            refuse(conn, "saga_undo_refused", detail)
        end
      else
        {:error, term, detail} -> refuse(conn, term, detail)
      end
    end)
  end

  # ---- Steps.Dispatch -------------------------------------------------------------------

  post "/steps_dispatch/signal_name" do
    safe(conn, fn ->
      case step_name(params(conn)) do
        {:ok, name} -> reply(conn, 200, %{"signal_name" => StepsDispatch.signal_name(name)})
        {:error, term, detail} -> refuse(conn, term, detail)
      end
    end)
  end

  # ---- HealthGate -----------------------------------------------------------------------

  post "/health_gate" do
    safe(conn, fn ->
      b = params(conn)
      args = if is_map(b["arguments"]), do: b["arguments"], else: %{}

      case gate_impl(b["scenario"]) do
        {:ok, impl} ->
          run_fun = fn a, _ctx ->
            if a["fail"] == true,
              do: {:error, :actuation_failed},
              else: {:ok, %{"actuated" => true}}
          end

          case HealthGate.execute(%{impl: impl}, args, %{}, run_fun) do
            {:ok, v} ->
              reply(conn, 200, %{"result" => "ok", "value" => enc(v)})

            {:error, {:refused, {term, detail}}} ->
              refuse(conn, term, detail)

            {:error, other} ->
              reply(conn, 200, %{"result" => "error", "reason" => enc(other)})
          end

        {:error, term, detail} ->
          refuse(conn, term, detail)
      end
    end)
  end

  # ---- Adapters.Durable -----------------------------------------------------------------

  post "/adapter/step_signal" do
    safe(conn, fn ->
      case step_name(params(conn)) do
        {:ok, name} ->
          signal = DurableAdapter.step_signal(%{}, %{current_step: %{name: name}})
          reply(conn, 200, %{"signal" => signal})

        {:error, term, detail} ->
          refuse(conn, term, detail)
      end
    end)
  end

  post "/adapter/argument_until" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, key} <- existing_atom(b["key"], "unknown_key"),
           {:ok, args} <- atom_keys(b["arguments"]) do
        case DurableAdapter.argument_until(args, %{}, key) do
          {:ok, v} -> reply(conn, 200, %{"result" => "ok", "value" => enc(v)})
          :not_yet -> reply(conn, 200, %{"result" => "not_yet"})
        end
      else
        {:error, term, detail} -> refuse(conn, term, detail)
      end
    end)
  end

  post "/adapter/clock_reached" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, key} <- existing_atom(b["key"], "unknown_key"),
           {:ok, args} <- atom_keys(b["arguments"]),
           {:ok, args} <- datetimes(args) do
        case DurableAdapter.clock_reached(args, %{}, key) do
          {:ok, %DateTime{} = at} ->
            reply(conn, 200, %{"result" => "ok", "at" => DateTime.to_iso8601(at)})

          :not_yet ->
            reply(conn, 200, %{"result" => "not_yet"})
        end
      else
        {:error, term, detail} -> refuse(conn, term, detail)
      end
    end)
  end

  match _ do
    refuse(conn, "unknown_route", conn.request_path, 404)
  end

  # ---- policy helpers -------------------------------------------------------------------

  defp domain(b) do
    case b["transitions"] do
      t when is_map(t) ->
        case FOND.new(t, goals(b["goals"])) do
          {:ok, d} -> {:ok, d}
          {:error, reason} -> {:error, {:invalid_domain, reason}}
        end

      other ->
        {:error, {:invalid_domain, %{reason: :invalid_transition_relation, got: other}}}
    end
  end

  defp goals(g) when is_list(g), do: g
  defp goals(_), do: []

  defp mode_opts(b) do
    case b["mode"] do
      nil -> {:ok, []}
      "strong" -> {:ok, [mode: :strong]}
      "strong_cyclic" -> {:ok, [mode: :strong_cyclic]}
      other -> {:error, {:invalid_domain, %{reason: :bad_mode, got: other}}}
    end
  end

  defp new_driver(b) do
    with {:ok, d} <- domain(b),
         {:ok, mode_opts} <- mode_opts(b) do
      opts = if is_map(b["policy"]), do: mode_opts ++ [policy: b["policy"]], else: mode_opts

      if opts == [],
        do: PolicyDriver.new(d, b["initial"]),
        else: PolicyDriver.new(d, b["initial"], opts)
    end
  end

  # Hand-built driver: bypasses `new/3` so admit/decide/observe courts can probe a driver that
  # was never gated.
  defp raw_driver(b) do
    with {:ok, d} <- domain(b),
         {:ok, mode_opts} <- mode_opts(b) do
      policy = if is_map(b["policy"]), do: b["policy"], else: %{}

      {:ok,
       %PolicyDriver{
         domain: d,
         policy: policy,
         initial: b["initial"],
         mode: Keyword.get(mode_opts, :mode, :strong_cyclic)
       }}
    end
  end

  defp drv(d) do
    %{
      "fingerprint" => PolicyDriver.fingerprint(d),
      "policy" => enc(d.policy),
      "mode" => enc(d.mode),
      "initial" => enc(d.initial),
      "authority" => enc(d.authority),
      "ceiling" => enc(d.ceiling)
    }
  end

  defp scenario_model(b) do
    case b["scenario"] do
      "blocked" ->
        Model.new(
          name: :ext03_blocked,
          goal: "ext03_blocked",
          tasks: [
            [
              id: :t1,
              capability: "File.Write",
              outcomes: ["BLOCKED"],
              terminal_outcomes: ["BLOCKED"],
              evidence: ["prov"]
            ]
          ]
        )

      "chain" ->
        case b["n"] || 3 do
          n when is_integer(n) and n >= 1 and n <= length(@ids) ->
            ids = Enum.take(@ids, n)

            {tasks, _prev_deps} =
              Enum.map_reduce(ids, [], fn id, deps ->
                {%{id: id, capability: "Order.Admit", depends_on: deps}, [id]}
              end)

            Model.new(name: :ext03_chain, goal: "ext03_chain", tasks: tasks)

          other ->
            {:error, {:bad_scenario, %{n: other}}}
        end

      other ->
        {:error, {:bad_scenario, %{scenario: other}}}
    end
  end

  # ---- engine helpers -------------------------------------------------------------------

  defp start_run(id), do: Engine.start(Host.store(), DurableFx.attrs(id, effects: Host.fx()), @sm)

  defp executor(driver, b) do
    observed = if is_map(b["observed"]), do: b["observed"], else: %{}
    fails? = b["execute_fails"] == true

    fn action, ctx ->
      if fails? do
        {:error, :boom}
      else
        default = List.first(FOND.outcomes(driver.domain, ctx.state, action))
        {:ok, Map.get(observed, to_string(action), default)}
      end
    end
  end

  defp drive_reply(conn, run_id, result) do
    case result do
      {:completed, r} ->
        reply(conn, 200, %{"outcome" => "completed", "run_id" => run_id, "result" => enc(r)})

      {:refused, reason} ->
        refuse_error(conn, reason)

      {:failed, detail} ->
        reply(conn, 200, %{"outcome" => "failed", "detail" => enc(detail)})

      atom when is_atom(atom) ->
        reply(conn, 200, %{"outcome" => Atom.to_string(atom)})
    end
  end

  # ---- compensation helpers -------------------------------------------------------------

  defp comp_module("poll"), do: {:ok, Poll}
  defp comp_module("dispatch"), do: {:ok, Dispatch}
  defp comp_module(other), do: {:error, "bad_step", other}

  defp comp_context("ledger", run_id) do
    id =
      if is_binary(run_id) and run_id != "",
        do: run_id,
        else: "ext03-comp-#{System.unique_integer([:positive])}"

    {:ok, _} = start_run(id)
    {:ok, %{durable: %{store: Host.store(), run_id: id, store_module: Ets}}, id}
  end

  defp comp_context("none", _), do: {:ok, %{}, nil}
  defp comp_context("bad", _), do: {:ok, "not-a-map", nil}
  defp comp_context(other, _), do: {:error, "bad_context", other}

  defp undo_signals(run_id) do
    Host.store()
    |> Ets.signals(run_id)
    |> Enum.map(fn s ->
      %{"name" => s.name, "type" => enc(s.payload.type), "step" => s.payload.step}
    end)
  end

  # ---- misc helpers ---------------------------------------------------------------------

  defp step_name(b) do
    case b["name"] do
      n when is_binary(n) ->
        if b["atom"] == true, do: existing_atom(n, "unknown_atom"), else: {:ok, n}

      other ->
        {:error, "bad_name", other}
    end
  end

  defp existing_atom(s, term) when is_binary(s) do
    {:ok, String.to_existing_atom(s)}
  rescue
    ArgumentError -> {:error, term, s}
  end

  defp existing_atom(other, term), do: {:error, term, other}

  defp atom_keys(nil), do: {:ok, %{}}

  defp atom_keys(m) when is_map(m) do
    Enum.reduce_while(m, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
      case existing_atom(k, "unknown_key") do
        {:ok, a} -> {:cont, {:ok, Map.put(acc, a, v)}}
        {:error, _, _} = e -> {:halt, e}
      end
    end)
  end

  defp atom_keys(other), do: {:error, "bad_arguments", other}

  defp datetimes(args) do
    Enum.reduce_while(args, {:ok, %{}}, fn
      {k, v}, {:ok, acc} when is_binary(v) ->
        case DateTime.from_iso8601(v) do
          {:ok, dt, _} -> {:cont, {:ok, Map.put(acc, k, dt)}}
          _ -> {:halt, {:error, "bad_datetime", v}}
        end

      {k, v}, {:ok, acc} ->
        {:cont, {:ok, Map.put(acc, k, v)}}
    end)
  end

  # HealthGate probes `function_exported?/3`, which does not load modules: load first.
  defp gate_impl("gated") do
    {:module, Gate} = Code.ensure_loaded(Gate)
    {:ok, Gate}
  end

  defp gate_impl("nil_impl"), do: {:ok, nil}
  defp gate_impl("invalid_impl"), do: {:ok, "not-a-module"}
  defp gate_impl(other), do: {:error, "bad_scenario", other}

  defp params(conn) do
    case conn.body_params do
      %{} = m when not is_struct(m) -> m
      _ -> %{}
    end
  end

  @doc false
  def enc(nil), do: nil
  def enc(v) when is_boolean(v) or is_number(v), do: v
  def enc(v) when is_atom(v), do: Atom.to_string(v)
  def enc(v) when is_binary(v), do: if(String.valid?(v), do: v, else: inspect(v))
  def enc(%DateTime{} = v), do: DateTime.to_iso8601(v)
  def enc(%_{} = v), do: inspect(v, limit: 50)
  def enc(v) when is_list(v), do: Enum.map(v, &enc/1)
  def enc(v) when is_tuple(v), do: v |> Tuple.to_list() |> Enum.map(&enc/1)
  def enc(v) when is_map(v), do: Map.new(v, fn {k, x} -> {key(k), enc(x)} end)
  def enc(v), do: inspect(v, limit: 50)

  defp key(k) when is_binary(k), do: k
  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k), do: inspect(k)

  defp safe(conn, fun) do
    Host.ensure()
    fun.()
  rescue
    e -> refuse(conn, "exception", Exception.message(e))
  catch
    :exit, reason -> refuse(conn, "exit", inspect(reason))
  end

  defp reply(conn, status, map) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, Jason.encode!(map))
  end

  defp refuse_error(conn, reason) do
    term =
      case reason do
        {t, _} when is_atom(t) -> t
        %{reason: r} when is_atom(r) -> r
        a when is_atom(a) -> a
        _ -> "refused"
      end

    refuse(conn, term, reason)
  end

  defp refuse(conn, term, reason, status \\ 422) do
    reply(conn, status, %{
      "refused" => true,
      "broken_term" => to_string(term),
      "reason" => enc(reason)
    })
  end
end

defmodule AshPPlan.MirrorSim.Ext04 do
  @moduledoc """
  Mirror-sim ext lane 04, mounted at `/ext04/*` (paths here are relative to the mount).

  Closes KD-29 (LeaseMonitor), KD-30 (LedgerOCEL.events), KD-31 (Migration), KD-33 (Portable
  check/decode), KD-38 (Store.Dets), KD-39 (Store.Ets), KD-40 (Store.Wal) and the Store.Wal.Writer
  row. Pids, funs, structs and file handles never cross the wire: each route is a named scenario
  that builds the real collaborators server-side (in a throwaway process that traps exits, so a
  refused `start_link` cannot kill the request process) and returns a JSON-able outcome.

  File-backed scenarios (`dets`, `wal`, `wal_writer`) take `"dir"`, which must be an existing
  directory under `System.tmp_dir!/0`; the caller owns and deletes it. Migration scenarios need
  the `:durable_fx` test adapter (`AshPPlan.Test.DurableFx.install_adapter!/0`). Typed refusals
  are HTTP 422 `{"refused":true,"broken_term":...,"reason":...}`.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.Reactor.Durable.{Engine, LeaseMonitor, LedgerOCEL, Migration, Portable}
  alias AshPPlan.Reactor.Durable.Store.{Dets, Ets, Wal}
  alias AshPPlan.Reactor.Durable.Store.Wal.Writer
  alias AshPPlan.Test.DurableFx

  plug(:match)
  plug(:dispatch)

  @scenario_timeout_ms 30_000
  @poll_budget_ms 5_000

  @doc "Surfaces mirrored by this area."
  def surfaces do
    [
      {Ets, :child_spec, 1, "/ext04/ets/scenario"},
      {Ets, :park, 5, "/ext04/ets/scenario"},
      {Ets, :park, 6, "/ext04/ets/scenario"},
      {Ets, :start_link, 0, "/ext04/ets/scenario"},
      {Ets, :start_link, 1, "/ext04/ets/scenario"},
      {Dets, :child_spec, 1, "/ext04/dets/restart"},
      {Dets, :park, 5, "/ext04/dets/restart"},
      {Dets, :park, 6, "/ext04/dets/restart"},
      {Dets, :start_link, 1, "/ext04/dets/restart"},
      {Wal, :open, 1, "/ext04/wal/restart"},
      {Wal, :close, 1, "/ext04/wal/restart"},
      {Writer, :append_ack, 2, "/ext04/wal_writer/scenario"},
      {Writer, :append_async, 2, "/ext04/wal_writer/scenario"},
      {Writer, :child_spec, 1, "/ext04/wal_writer/scenario"},
      {Writer, :flush, 1, "/ext04/wal_writer/scenario"},
      {Writer, :flush_and_stop, 1, "/ext04/wal_writer/scenario"},
      {Writer, :start_link, 1, "/ext04/wal_writer/scenario"},
      {Migration, :plan, 2, "/ext04/migration/plan"},
      {Migration, :plan, 3, "/ext04/migration/plan"},
      {Migration, :apply, 3, "/ext04/migration/apply"},
      {Migration, :apply, 4, "/ext04/migration/apply"},
      {Migration, :evidence, 1, "/ext04/migration/evidence"},
      {LeaseMonitor, :child_spec, 1, "/ext04/lease/scenario"},
      {LeaseMonitor, :start_link, 0, "/ext04/lease/scenario"},
      {LeaseMonitor, :start_link, 1, "/ext04/lease/scenario"},
      {LedgerOCEL, :events, 2, "/ext04/ocel/events"},
      {LedgerOCEL, :events, 3, "/ext04/ocel/events"},
      {Portable, :check, 1, "/ext04/portable/check"},
      {Portable, :decode, 1, "/ext04/portable/decode"}
    ]
    |> Enum.map(fn {m, f, a, r} -> %{module: m, fun: f, arity: a, route: r} end)
  end

  # ---- Store.Ets ------------------------------------------------------------------------

  post "/ets/scenario" do
    p = params(conn)

    result =
      isolated(fn ->
        name = :mirror_sim_ext04_ets
        {:ok, a} = Ets.start_link()
        {:ok, b} = Ets.start_link([])
        spec = Ets.child_spec(name: name)
        {:ok, c} = start_spec(spec)

        try do
          out = %{
            "start_link_0" => waiter_scenario(Ets, a, "e-a"),
            "start_link_1" => waiter_scenario(Ets, b, "e-b"),
            "child_spec" => waiter_scenario(Ets, c, "e-c"),
            "child_spec_start" => spec_start(spec)
          }

          if p["name_twice"] do
            case Ets.start_link(name: name) do
              {:error, {:already_started, _}} -> {:error, {"already_started", inspect(name)}}
              other -> {:error, {"name_twice_unexpected", inspect(other)}}
            end
          else
            {:ok, out}
          end
        after
          Enum.each([a, b, c], &stop/1)
        end
      end)

    respond(conn, result)
  end

  # ---- Store.Dets -----------------------------------------------------------------------

  post "/dets/restart" do
    with_dir(conn, params(conn), fn dir ->
      file = Path.join(dir, "store.dets")
      spec = Dets.child_spec(path: file)
      {:ok, s1} = start_spec(spec)

      try do
        {:ok, _} = Dets.start_run(s1, DurableFx.attrs("d1"))
        {:ok, _} = Dets.park(s1, "d1", "sig", :signal, nil)
        {:ok, _} = Dets.park(s1, "d1", "sig2", :poll, nil, [])
        busy = Dets.start_link(path: file)
        :ok = GenServer.stop(s1)
        {:ok, s2} = Dets.start_link(path: file)

        try do
          run = Dets.get_run(s2, "d1")

          {:ok,
           %{
             "busy" => busy_term(busy),
             "run_survived" => run != nil,
             "run_version" => run && run.version,
             "waiters" => s2 |> Dets.waiters("d1") |> Enum.map(& &1.name) |> Enum.sort(),
             "kinds" =>
               s2
               |> Dets.waiters("d1")
               |> Enum.map(&{&1.name, enc(&1.kind)})
               |> Enum.sort()
               |> Map.new(),
             "child_spec_start" => spec_start(spec)
           }}
        after
          stop(s2)
        end
      after
        stop(s1)
      end
    end)
  end

  post "/dets/busy" do
    with_dir(conn, params(conn), fn dir ->
      file = Path.join(dir, "busy.dets")
      {:ok, s1} = Dets.start_link(path: file)

      try do
        case Dets.start_link(path: file) do
          {:error, {:path_in_use, path}} -> {:error, {"path_in_use", to_string(path)}}
          other -> {:error, {"busy_unexpected", inspect(other)}}
        end
      after
        stop(s1)
      end
    end)
  end

  # ---- Store.Wal ------------------------------------------------------------------------

  post "/wal/restart" do
    with_dir(conn, params(conn), fn dir ->
      file = Path.join(dir, "wal.log")
      {:ok, w1} = Wal.open(file)
      {:ok, _} = Wal.start_run(w1, DurableFx.attrs("w1"))
      {:ok, _} = Wal.record(w1, "w1", "k1", "label1", %{"v" => 1}, %{})
      {:ok, _} = Wal.park(w1, "w1", "sig", :signal, nil, [])
      :ok = Wal.close(w1)
      {:ok, w2} = Wal.open(file)

      try do
        {:ok, wal_restart_summary(w2, file)}
      after
        Wal.close(w2)
      end
    end)
  end

  post "/wal/open" do
    p = params(conn)

    with_dir(conn, p, fn dir ->
      file = Path.join(dir, "open.log")
      if p["corrupt"], do: File.write!(file, corrupt_mid_stream_bytes(dir))

      case Wal.open(file) do
        {:ok, w} ->
          :ok = Wal.close(w)
          {:ok, %{"opened" => true}}

        {:error, {:wal_integrity, detail}} ->
          {:error, {"wal_integrity", inspect(detail)}}

        {:error, other} ->
          {:error, {"wal_open_refused", inspect(other)}}
      end
    end)
  end

  # ---- Store.Wal.Writer -----------------------------------------------------------------

  post "/wal_writer/scenario" do
    with_dir(conn, params(conn), fn dir ->
      {:ok, writer_summary(dir)}
    end)
  end

  post "/wal_writer/open_missing" do
    with_dir(conn, params(conn), fn dir ->
      case Writer.start_link(Path.join([dir, "no_such_subdir", "x.bin"])) do
        {:error, reason} ->
          {:error, {"writer_open_failed", inspect(reason, limit: 5)}}

        {:ok, pid} ->
          stop(pid)
          {:error, {"writer_open_unexpected", "opened"}}
      end
    end)
  end

  # ---- Migration ------------------------------------------------------------------------

  post "/migration/plan" do
    p = params(conn)
    old = DurableFx.model()
    new = DurableFx.model()

    res =
      if Map.has_key?(p, "renames") or Map.has_key?(p, "compensate") do
        Migration.plan(old, new,
          renames: resolve_renames(p["renames"], old, new),
          compensate: p["compensate"] == true
        )
      else
        Migration.plan(old, new)
      end

    case res do
      {:ok, plan} ->
        Json.send_json(conn, 200, %{"plan" => plan_summary(plan)})

      {:error, %{reason: reason} = detail} ->
        Json.refuse(conn, reason, inspect(detail, limit: 20))
    end
  end

  post "/migration/apply" do
    p = params(conn)

    result =
      isolated(fn ->
        {store, id} = migration_run("mig-run")
        {:ok, plan} = Migration.plan(DurableFx.model(), DurableFx.model())

        try do
          res =
            case p["scenario"] || "ok" do
              "no_such_run" ->
                Migration.apply(store, "ghost", plan, store_module: Ets)

              "terminal" ->
                _ = Engine.cancel(store, id, store_module: Ets)
                Migration.apply(store, id, plan, store_module: Ets)

              "default_store" ->
                Migration.apply(store, id, plan)

              "ok" ->
                Migration.apply(store, id, plan, store_module: Ets)

              other ->
                {:error, %{reason: :bad_scenario, value: other}}
            end

          case res do
            {:ok, applied} ->
              {:ok, %{"applied" => apply_summary(applied)}}

            {:error, %{reason: reason} = detail} ->
              {:error, {reason, inspect(detail, limit: 20)}}
          end
        after
          stop(store)
        end
      end)

    respond(conn, result)
  end

  post "/migration/evidence" do
    p = params(conn)
    run_id = Map.get(p, "run_id", "mig-run")

    if is_binary(run_id) and run_id != "" do
      result =
        isolated(fn ->
          {store, id} = migration_run(run_id)
          {:ok, plan} = Migration.plan(DurableFx.model(), DurableFx.model())

          try do
            if p["apply"] != false do
              {:ok, _} = Migration.apply(store, id, plan, store_module: Ets)
            end

            {:ok, %{"evidence" => evidence_summary(Ets.get_run(store, id))}}
          after
            stop(store)
          end
        end)

      respond(conn, result)
    else
      Json.refuse(conn, "bad_run_id", inspect(run_id))
    end
  end

  # ---- LeaseMonitor ---------------------------------------------------------------------

  post "/lease/scenario" do
    p = params(conn)

    result =
      isolated(fn ->
        name = :mirror_sim_ext04_lease_a

        {:ok, s} = LeaseMonitor.start_link(name: name)

        try do
          if p["dup"] do
            case LeaseMonitor.start_link(name: name) do
              {:error, {:already_started, _}} -> {:error, {"already_started", inspect(name)}}
              other -> {:error, {"dup_unexpected", inspect(other)}}
            end
          else
            {:ok, lease_summary(s)}
          end
        after
          stop(s)
        end
      end)

    respond(conn, result)
  end

  # ---- LedgerOCEL -----------------------------------------------------------------------

  post "/ocel/events" do
    p = params(conn)
    query = Map.get(p, "query", "ocel-1")

    if is_binary(query) do
      result =
        isolated(fn ->
          store = ocel_store()

          try do
            res =
              if p["with_opts"],
                do: LedgerOCEL.events(store, query, timestamps: :stored),
                else: LedgerOCEL.events(store, query)

            case res do
              {:ok, events} -> {:ok, %{"events" => events_summary(events)}}
              {:error, %{reason: reason} = d} -> {:error, {reason, inspect(d)}}
            end
          after
            stop(store)
          end
        end)

      respond(conn, result)
    else
      Json.refuse(conn, "bad_query", inspect(query))
    end
  end

  # ---- Portable -------------------------------------------------------------------------

  post "/portable/check" do
    p = params(conn)

    term =
      case p["probe"] do
        "pid" -> %{"runtime" => self()}
        "fun" -> %{"runtime" => fn -> :ok end}
        "ref" -> [make_ref()]
        _ -> p["term"]
      end

    case Portable.check(term) do
      :ok -> Json.send_json(conn, 200, %{"ok" => true})
      {:error, reason} -> Json.refuse(conn, reason, "term is not portable")
    end
  end

  post "/portable/decode" do
    p = params(conn)

    blob =
      case p["probe"] do
        "pid" -> :erlang.term_to_binary(%{"runtime" => self()}, [:deterministic])
        _ -> decode_b64(p["blob"])
      end

    case Portable.decode(blob) do
      {:ok, term} -> Json.send_json(conn, 200, %{"ok" => true, "term" => term})
      {:error, reason} -> Json.refuse(conn, reason, "blob refused")
    end
  end

  match _ do
    Json.refuse(conn, "unknown_route", conn.request_path, 404)
  end

  # ---- scenarios (public so a court can compare against direct calls) -------------------

  @doc "Waiter insert / adopt / overwrite on `store` through `mod.park/5` and `mod.park/6`."
  @spec waiter_scenario(module(), term(), String.t()) :: map()
  def waiter_scenario(mod, store, id) do
    {:ok, _} = mod.start_run(store, DurableFx.attrs(id))
    {:ok, w1} = mod.park(store, id, "sig", :signal, nil)
    {:ok, w2} = mod.park(store, id, "sig", :poll, nil)
    {:ok, w3} = mod.park(store, id, "sig", :poll, nil, overwrite: true)

    %{
      "first" => enc(w1.kind),
      "adopted" => enc(w2.kind),
      "overwritten" => enc(w3.kind),
      "waiters" => length(mod.waiters(store, id))
    }
  end

  @doc "Summary of a reopened Wal store (`wal` is the open store, `file` its path)."
  @spec wal_restart_summary(Wal.t(), String.t()) :: map()
  def wal_restart_summary(wal, file) do
    run = Wal.get_run(wal, "w1")
    cps = Wal.checkpoints(wal, "w1")

    %{
      "run_survived" => run != nil,
      "run_version" => run && run.version,
      "checkpoint_labels" => cps |> Map.values() |> Enum.map(& &1.label) |> Enum.sort(),
      "k1_output" => enc(cps["k1"] && cps["k1"].output),
      "waiters" => wal |> Wal.waiters("w1") |> Enum.map(& &1.name) |> Enum.sort(),
      "file_nonempty" => File.stat!(file).size > 0
    }
  end

  @doc "Writer append/flush/stop outcome rooted at `dir`."
  @spec writer_summary(String.t()) :: map()
  def writer_summary(dir) do
    file = Path.join(dir, "writer.bin")
    {:ok, w} = Writer.start_link(file)
    :ok = Writer.append_ack(w, "abc")
    :ok = Writer.append_async(w, "defg")
    :ok = Writer.flush(w)
    mid = File.read!(file)
    down = stop_and_await(w)

    file2 = Path.join(dir, "writer_spec.bin")
    spec = Writer.child_spec(file2)
    {:ok, w2} = start_spec(spec)
    :ok = Writer.append_ack(w2, "xyz")
    down2 = stop_and_await(w2)

    %{
      "flushed" => mid,
      "stop_reason" => enc(down),
      "spec_file" => File.read!(file2),
      "spec_stop_reason" => enc(down2),
      "spec_start" => spec_start(spec)
    }
  end

  defp stop_and_await(pid) do
    ref = Process.monitor(pid)
    :ok = Writer.flush_and_stop(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, reason} -> reason
    after
      @scenario_timeout_ms -> :stop_timeout
    end
  end

  @doc "LeaseMonitor claim/status/kill/release outcome on the already-started server `s`."
  @spec lease_summary(pid() | atom()) :: map()
  def lease_summary(s) do
    holder = spawn(fn -> receive(do: (:stop -> :ok)) end)
    {:ok, epoch} = LeaseMonitor.claim(s, "ext04-run", holder)
    held = LeaseMonitor.status(s, "ext04-run")
    Process.exit(holder, :kill)
    vacant = poll_until(fn -> LeaseMonitor.status(s, "ext04-run") == :vacant end)

    {:ok, c} = start_spec(LeaseMonitor.child_spec(name: :mirror_sim_ext04_lease_b))
    spec_status = LeaseMonitor.status(c, "ext04-run")
    stop(c)

    zero =
      case LeaseMonitor.start_link() do
        {:ok, pid} ->
          stop(pid)
          "started"

        {:error, {:already_started, _}} ->
          "already_started"
      end

    %{
      "epoch" => epoch,
      "held_epoch" => match?({:held, ^holder, ^epoch}, held),
      "vacant_after_kill" => vacant,
      "child_spec_status" => enc(spec_status),
      "start_link_0" => zero
    }
  end

  @doc "Run + one checkpoint in a fresh Ets store; returns the store pid."
  @spec ocel_store() :: pid()
  def ocel_store do
    {:ok, store} = Ets.start_link()
    {:ok, _} = Ets.start_run(store, DurableFx.attrs("ocel-1"))
    {:ok, _} = Ets.record(store, "ocel-1", "k1", "label1", %{"v" => 1}, %{})
    store
  end

  @doc "Timestamp-free summary of `LedgerOCEL` events."
  @spec events_summary([struct()]) :: [map()]
  def events_summary(events) do
    Enum.map(events, fn e ->
      %{"id" => e.id, "activity" => e.activity, "attributes" => enc(e.attributes)}
    end)
  end

  @doc "Fresh Ets store holding a pending run `id` of the durable-fx model."
  @spec migration_run(String.t()) :: {pid(), String.t()}
  def migration_run(id) do
    {:ok, store} = Ets.start_link()
    {:ok, _} = Engine.start(store, DurableFx.attrs(id), store_module: Ets)
    {store, id}
  end

  @doc "JSON-able projection of a `Migration.Plan`."
  @spec plan_summary(struct()) :: map()
  def plan_summary(plan) do
    %{
      "schema" => plan.schema,
      "old_subject" => enc(plan.old_subject),
      "new_subject" => enc(plan.new_subject),
      "mapping" => enc(plan.mapping),
      "renames" => enc(plan.renames),
      "removed" => enc(plan.removed),
      "added" => enc(plan.added),
      "capability_changed" => enc(plan.capability_changed),
      "dependencies_changed" => enc(plan.dependencies_changed),
      "compensate" => plan.compensate,
      "step_count" => length(plan.steps),
      "old_keys" => enc(Enum.map(plan.steps, & &1.old_key))
    }
  end

  @doc "JSON-able projection of a `Migration.apply` success (ledger entry without its clock)."
  @spec apply_summary(map()) :: map()
  def apply_summary(%{status: status, record: record, entry: entry}) do
    %{
      "status" => enc(status),
      "version" => record.version,
      "entry" =>
        enc(
          entry &&
            Map.take(entry, [
              :schema,
              :from,
              :to,
              :renames,
              :removed,
              :added,
              :rekeyed,
              :compensated
            ])
        )
    }
  end

  @doc "JSON-able projection of `Migration.evidence/1` for `record`."
  @spec evidence_summary(struct()) :: map()
  def evidence_summary(record) do
    events = Migration.evidence(record)

    %{"count" => length(events), "ids" => Enum.map(events, & &1.id)}
    |> Map.put(
      "activities",
      Enum.map(events, & &1.activity)
    )
  end

  # ---- helpers --------------------------------------------------------------------------

  defp resolve_renames(nil, _old, _new), do: %{}

  defp resolve_renames(renames, old, new) when is_map(renames) do
    Map.new(renames, fn {from, to} ->
      {task_atom(from, old.tasks), task_atom(to, new.tasks)}
    end)
  end

  defp resolve_renames(_other, _old, _new), do: %{}

  # Matches a wire string against real task ids; an unknown name stays a string so the plan's
  # own check refuses it (no atom minting from wire input).
  defp task_atom(name, tasks) do
    case Enum.find(tasks, &(Atom.to_string(&1.id) == to_string(name))) do
      nil -> name
      task -> task.id
    end
  end

  defp decode_b64(b64) when is_binary(b64) do
    case Base.decode64(b64) do
      {:ok, bin} -> bin
      :error -> :not_base64
    end
  end

  defp decode_b64(_), do: :not_base64

  defp start_spec(%{start: {m, f, a}}), do: apply(m, f, a)

  defp spec_start(%{start: {m, f, a}}),
    do: %{"module" => inspect(m), "fun" => to_string(f), "args" => length(a)}

  defp busy_term({:error, {:path_in_use, _}}), do: "path_in_use"
  defp busy_term(other), do: inspect(other)

  defp stop(pid) when is_pid(pid) do
    if Process.alive?(pid), do: GenServer.stop(pid)
    true
  catch
    :exit, _ -> true
  end

  defp stop(_), do: true

  defp poll_until(fun) do
    deadline = System.monotonic_time(:millisecond) + @poll_budget_ms
    do_poll(fun, deadline)
  end

  defp do_poll(fun, deadline) do
    cond do
      fun.() -> true
      System.monotonic_time(:millisecond) > deadline -> false
      true -> do_poll(fun, deadline)
    end
  end

  # Runs `fun` in a throwaway exit-trapping process and waits (bounded) for its result.
  defp isolated(fun) do
    parent = self()
    ref = make_ref()

    {pid, mref} =
      spawn_monitor(fn ->
        Process.flag(:trap_exit, true)
        send(parent, {ref, run_catching(fun)})
      end)

    receive do
      {^ref, result} ->
        Process.demonitor(mref, [:flush])
        result

      {:DOWN, ^mref, :process, ^pid, reason} ->
        {:error, {"scenario_down", inspect(reason, limit: 10)}}
    after
      @scenario_timeout_ms ->
        Process.exit(pid, :kill)
        {:error, {"scenario_timeout", "no result"}}
    end
  end

  defp run_catching(fun) do
    fun.()
  rescue
    e -> {:error, {"exception", Exception.message(e)}}
  catch
    kind, reason -> {:error, {"scenario_#{kind}", inspect(reason, limit: 10)}}
  end

  defp with_dir(conn, p, fun) do
    dir = p["dir"]
    tmp = Path.expand(System.tmp_dir!())

    if is_binary(dir) and String.starts_with?(Path.expand(dir), tmp <> "/") and File.dir?(dir) do
      respond(conn, isolated(fn -> fun.(dir) end))
    else
      Json.refuse(conn, "bad_dir", inspect(dir))
    end
  end

  defp respond(conn, {:ok, map}), do: Json.send_json(conn, 200, map)
  defp respond(conn, {:error, {term, reason}}), do: Json.refuse(conn, term, reason)
  defp respond(conn, {:error, reason}), do: Json.refuse(conn, "scenario_failed", reason)

  defp params(conn) do
    case conn.body_params do
      %{__struct__: _} -> %{}
      %{} = m -> m
      _ -> %{}
    end
  end

  @doc false
  def enc(nil), do: nil
  def enc(v) when is_boolean(v) or is_number(v), do: v
  def enc(v) when is_atom(v), do: Atom.to_string(v)

  def enc(v) when is_binary(v),
    do: if(String.valid?(v), do: v, else: Base.encode16(v, case: :lower))

  def enc(%DateTime{} = v), do: DateTime.to_iso8601(v)
  def enc(%_{} = v), do: inspect(v, limit: 50)
  def enc(v) when is_list(v), do: Enum.map(v, &enc/1)
  def enc(v) when is_tuple(v), do: v |> Tuple.to_list() |> Enum.map(&enc/1)
  def enc(v) when is_map(v), do: Map.new(v, fn {k, x} -> {key(k), enc(x)} end)
  def enc(v), do: inspect(v, limit: 50)

  defp key(k) when is_binary(k), do: k
  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k), do: inspect(k)

  @doc """
  Bytes of a WAL whose first frame is CRC-corrupt and is followed by an intact frame (mid-stream
  corruption: `Wal.open/1` must refuse it; a lone corrupt final frame is a torn tail and is
  truncated instead). The intact frame comes from a real `Wal.start_run/2` on a scratch log.
  """
  def corrupt_mid_stream_bytes(dir) do
    good = Path.join(dir, "good-frame-#{System.unique_integer([:positive])}.log")
    {:ok, w} = Wal.open(good)
    {:ok, _} = Wal.start_run(w, %{id: "ext04-good"})
    :ok = Wal.close(w)
    <<3::32, 0::32, "abc">> <> File.read!(good)
  end
end
