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

            tasks =
              ids
              |> Enum.with_index()
              |> Enum.map(fn {id, i} ->
                %{
                  id: id,
                  capability: "Order.Admit",
                  depends_on: if(i == 0, do: [], else: [Enum.at(ids, i - 1)])
                }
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
    {:ok, %{durable: %{store: Host.store(), run_id: id}}, id}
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
