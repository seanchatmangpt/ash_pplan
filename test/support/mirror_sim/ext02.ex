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
