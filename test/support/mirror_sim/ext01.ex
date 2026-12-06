defmodule AshPPlan.MirrorSim.Ext01 do
  @moduledoc """
  Mirror-sim ext lane 01, mounted at `/ext01/*`: `AshPPlan.Reactor.Durable.Run`,
  `.Status` and `.Key` (KD-28, KD-35, KD-36).

  `Key` and `Status` routes are pure and take JSON terms. `Run` routes are named scenarios: each
  builds a private real `Store.Ets` + `AshPPlan.Test.Effects` counter + a started
  `AshPPlan.Test.DurableFx` run server-side (the caller must have installed the `:durable_fx`
  adapter), executes the real function, and tears the collaborators down before replying.
  Typed refusals are HTTP 422 `{"refused":true,"broken_term":...,"reason":...}`.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Durable, as: DurableArea
  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.Reactor.Durable.{Engine, Key, Run, Status}
  alias AshPPlan.Reactor.Durable.Store.Ets
  alias AshPPlan.Test.{DurableFx, Effects}

  plug(:match)
  plug(:dispatch)

  @sm [store_module: Ets]

  @doc "Surfaces mirrored by this area."
  def surfaces do
    [
      {Key, :child_id, 2, "/ext01/key/child_id"},
      {Key, :for_name, 1, "/ext01/key/for_name"},
      {Key, :intent_id, 2, "/ext01/key/intent_id"},
      {Key, :intent_label_prefix, 0, "/ext01/key/intent_label_prefix"},
      {Key, :intent_row?, 1, "/ext01/key/intent_row"},
      {Key, :label, 1, "/ext01/key/label"},
      {Status, :all, 0, "/ext01/status/all"},
      {Status, :can?, 2, "/ext01/status/can"},
      {Status, :cancellable?, 1, "/ext01/status/cancellable"},
      {Status, :parked?, 1, "/ext01/status/parked"},
      {Status, :rolling_back?, 1, "/ext01/status/rolling_back"},
      {Status, :terminal?, 1, "/ext01/status/terminal"},
      {Run, :store_module, 0, "/ext01/run/store_module"},
      {Run, :store_module, 1, "/ext01/run/store_module"},
      {Run, :reactor_for, 1, "/ext01/run/reactor_for"},
      {Run, :decorate, 2, "/ext01/run/decorate"},
      {Run, :decorate_step, 2, "/ext01/run/decorate_step"},
      {Run, :run, 2, "/ext01/run/run"},
      {Run, :run, 3, "/ext01/run/run"},
      {Run, :record, 3, "/ext01/run/record"},
      {Run, :record, 4, "/ext01/run/record"},
      {Run, :record_intent, 2, "/ext01/run/record_intent"},
      {Run, :record_error, 2, "/ext01/run/record_error"},
      {Run, :recorded, 2, "/ext01/run/recorded"},
      {Run, :mark_undone, 2, "/ext01/run/mark_undone"},
      {Run, :assert_own_step!, 2, "/ext01/run/assert_own_step"}
    ]
    |> Enum.map(fn {m, f, a, r} -> %{module: m, fun: f, arity: a, route: r} end)
  end

  # ---- Key ------------------------------------------------------------------------------------

  post "/key/for_name" do
    with_name(conn, fn name ->
      send_json(conn, 200, %{"key" => Base.encode16(Key.for_name(name), case: :lower)})
    end)
  end

  post "/key/intent_id" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, run_id} <- fetch_binary(b, "run_id"),
           {:ok, name} <- name_term(b) do
        send_json(conn, 200, %{"intent_id" => Key.intent_id(run_id, name)})
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/key/child_id" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, parent} <- fetch_binary(b, "parent_id"),
           {:ok, name} <- name_term(b) do
        send_json(conn, 200, %{"child_id" => Key.child_id(parent, name)})
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  get "/key/intent_label_prefix" do
    send_json(conn, 200, %{"prefix" => Key.intent_label_prefix()})
  end

  post "/key/intent_row" do
    safe(conn, fn ->
      b = params(conn)

      if Map.has_key?(b, "label") do
        send_json(conn, 200, %{"intent_row" => Key.intent_row?(%{label: b["label"]})})
      else
        Json.refuse(conn, "missing_label", "body needs a label")
      end
    end)
  end

  post "/key/label" do
    with_name(conn, fn name -> send_json(conn, 200, %{"label" => Key.label(name)}) end)
  end

  # ---- Status ---------------------------------------------------------------------------------

  get "/status/all" do
    send_json(conn, 200, %{"all" => Enum.map(Status.all(), &Atom.to_string/1)})
  end

  post("/status/terminal", do: status_pred(conn, "terminal", &Status.terminal?/1))
  post("/status/parked", do: status_pred(conn, "parked", &Status.parked?/1))
  post("/status/rolling_back", do: status_pred(conn, "rolling_back", &Status.rolling_back?/1))
  post("/status/cancellable", do: status_pred(conn, "cancellable", &Status.cancellable?/1))

  post "/status/can" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, from} <- to_status(b["from"]),
           {:ok, to} <- to_status(b["to"]) do
        send_json(conn, 200, %{"can" => Status.can?(from, to)})
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  # ---- Run ------------------------------------------------------------------------------------

  post "/run/store_module" do
    safe(conn, fn ->
      b = params(conn)

      try do
        mod =
          cond do
            not Map.has_key?(b, "store_module") -> Run.store_module()
            b["store_module"] == "ets" -> Run.store_module(store_module: Ets)
            true -> Run.store_module(store_module: b["store_module"])
          end

        send_json(conn, 200, %{"store_module" => inspect(mod)})
      rescue
        e in ArgumentError -> Json.refuse(conn, "invalid_store_module", Exception.message(e))
      end
    end)
  end

  post "/run/reactor_for" do
    scenario(conn, fn _store, _fx, rec ->
      rec = if params(conn)["break"] == "model", do: %{rec | model: nil}, else: rec

      case Run.reactor_for(rec) do
        {:ok, reactor} -> send_json(conn, 200, %{"steps" => step_names(reactor)})
        {:error, reason} -> Json.refuse(conn, "reactor_unbuildable", DurableArea.enc(reason))
      end
    end)
  end

  post "/run/decorate" do
    scenario(conn, fn store, _fx, rec ->
      {:ok, reactor} = Run.reactor_for(rec)
      decorated = Run.decorate(reactor, durable(store, rec))

      send_json(conn, 200, %{
        "middleware_head" => inspect(hd(decorated.middleware)),
        "steps" => step_impls(decorated),
        "context_run_id" => decorated.context.durable.run_id
      })
    end)
  end

  post "/run/decorate_step" do
    scenario(conn, fn store, _fx, rec ->
      {:ok, reactor} = Run.reactor_for(rec)
      step = reactor.steps |> Enum.sort_by(&inspect(&1.name)) |> hd()

      step =
        if params(conn)["compose"] == true, do: %{step | name: {:compose, :ext01}}, else: step

      ctx = %{durable: durable(store, rec)}
      once = Run.decorate_step(step, ctx)
      twice = Run.decorate_step(once, ctx)
      {_impl, opts} = once.impl

      send_json(conn, 200, %{
        "impl" => inspect(elem(once.impl, 0)),
        "inner_module" => inner_module(Keyword.get(opts, :durable_inner)),
        "inner_effect" => inner_effect(Keyword.get(opts, :durable_inner)),
        "intent_only" => Keyword.get(opts, :intent_only, false),
        "idempotent" => once == twice
      })
    end)
  end

  post "/run/run" do
    scenario(conn, fn store, fx, rec ->
      b = params(conn)

      with {:ok, opts} <- run_opts(b["opts"] || %{}) do
        outcome =
          if b["arity"] == 2,
            do: Run.run(store, rec),
            else: Run.run(store, rec, @sm ++ opts)

        case outcome do
          {:halted, _} ->
            send_json(conn, 200, %{"outcome" => "halted", "effects" => counts(fx)})

          {:ok, result} ->
            send_json(conn, 200, %{
              "outcome" => "ok",
              "result" => DurableArea.enc(result),
              "effects" => counts(fx)
            })

          {:error, {:invalid_option, key, value}} ->
            Json.refuse(conn, "invalid_option", %{
              "key" => DurableArea.enc(key),
              "value" => DurableArea.enc(value)
            })

          {:error, reason} ->
            Json.refuse(conn, "run_error", DurableArea.enc(reason))
        end
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/record" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)

      with {:ok, name} <- name_term(b) do
        if b["terminal"] == true, do: _ = fail_run(store, rec)
        ctx = %{durable: durable(store, rec)}
        meta = %{}

        first =
          if b["arity"] == 3,
            do: Run.record(ctx, name, b["output"]),
            else: Run.record(ctx, name, b["output"], meta)

        case first do
          {:ok, stood} ->
            {:ok, again} = Run.record(ctx, name, %{"second" => "writer"}, meta)

            send_json(conn, 200, %{
              "first" => DurableArea.enc(stood),
              "second" => DurableArea.enc(again),
              "checkpoints" => length(step_rows(store, rec))
            })

          {:error, reason} ->
            Json.refuse(conn, Atom.to_string(reason), "record refused: #{reason}")
        end
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/record_intent" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)

      with {:ok, name} <- name_term(b) do
        if b["terminal"] == true, do: _ = fail_run(store, rec)
        ctx = %{durable: durable(store, rec)}

        case Run.record_intent(ctx, name) do
          {:ok, token} ->
            {:ok, adopted} = Run.record_intent(ctx, name)

            send_json(conn, 200, %{
              "token" => token,
              "adopted" => adopted,
              "no_context" => DurableArea.enc(Run.record_intent(%{}, name)),
              "intent_rows" => length(Enum.filter(all_rows(store, rec), &Key.intent_row?/1))
            })

          {:error, reason} ->
            Json.refuse(conn, Atom.to_string(reason), "intent refused: #{reason}")
        end
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/recorded" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)

      with {:ok, name} <- name_term(b) do
        ctx = %{durable: durable(store, rec)}
        {:ok, _} = Run.record(ctx, name, b["output"])
        loaded = %{durable: %{ctx.durable | checkpoints: loaded_checkpoints(store, rec)}}

        send_json(conn, 200, %{
          "hit" => DurableArea.enc(Run.recorded(loaded, name)),
          "miss" => DurableArea.enc(Run.recorded(loaded, {:other, name})),
          "unloaded" => DurableArea.enc(Run.recorded(ctx, name)),
          "no_context" => DurableArea.enc(Run.recorded(%{}, name))
        })
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/record_error" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)
      ctx = %{durable: durable(store, rec)}
      ok = Run.record_error(ctx, b["error"])
      no_ctx = Run.record_error(%{}, b["error"])
      run = Ets.get_run(store, rec.id)

      send_json(conn, 200, %{
        "return" => DurableArea.enc(ok),
        "no_context" => DurableArea.enc(no_ctx),
        "status" => DurableArea.enc(run.status),
        "error" => DurableArea.enc(run.error)
      })
    end)
  end

  post "/run/mark_undone" do
    scenario(conn, fn store, _fx, rec ->
      b = params(conn)

      with {:ok, name} <- name_term(b) do
        ctx = %{durable: durable(store, rec)}
        {:ok, _} = Run.record(ctx, name, b["output"])
        ret = Run.mark_undone(ctx, name)
        run = Ets.get_run(store, rec.id)
        cp = Enum.find(all_rows(store, rec), &(&1.step_key == Key.for_name(name)))

        send_json(conn, 200, %{
          "return" => DurableArea.enc(ret),
          "undone" => cp.undone_at != nil,
          "status" => DurableArea.enc(run.status),
          "no_context" => DurableArea.enc(Run.mark_undone(%{}, name))
        })
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/run/assert_own_step" do
    safe(conn, fn ->
      b = params(conn)

      with {:ok, own} <- step_ref(b, "own"),
           {:ok, current} <- step_ref(b, "current") do
        ctx = %{durable_step: own, current_step: current}

        try do
          :ok = Run.assert_own_step!(ctx, to_string(b["entity"] || "Step"))
          send_json(conn, 200, %{"own" => true})
        rescue
          e in RuntimeError -> Json.refuse(conn, "nested_step", Exception.message(e))
        end
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  match _ do
    Json.refuse(conn, "unknown_route", conn.request_path, 404)
  end

  # ---- helpers --------------------------------------------------------------------------------

  defp send_json(conn, status, data), do: Json.send_json(conn, status, data)

  defp params(conn) do
    case conn.body_params do
      %{} = m when not is_struct(m) -> m
      _ -> %{}
    end
  end

  defp safe(conn, fun) do
    fun.()
  rescue
    e -> Json.refuse(conn, "exception", Exception.message(e))
  catch
    :exit, reason -> Json.refuse(conn, "exit", inspect(reason, limit: 20))
  end

  # Private real collaborators for one request; always torn down before replying.
  defp scenario(conn, fun) do
    safe(conn, fn ->
      b = params(conn)
      id = if is_binary(b["id"]) and b["id"] != "", do: b["id"], else: "ext01-run"
      {:ok, store} = Ets.start_link()
      {:ok, fx} = Effects.start_link(name: :"ext01_fx_#{System.unique_integer([:positive])}")

      try do
        {:ok, rec} = Engine.start(store, DurableFx.attrs(id, effects: fx), @sm)
        fun.(store, fx, rec)
      after
        Agent.stop(fx)
        GenServer.stop(store)
      end
    end)
  end

  defp durable(store, rec),
    do: %{store: store, store_module: Ets, run_id: rec.id, checkpoints: %{}}

  defp fail_run(store, rec), do: Ets.transition(store, rec.id, :any, :failed, %{})

  defp all_rows(store, rec), do: store |> Ets.checkpoints(rec.id) |> Enum.map(&row/1)
  defp step_rows(store, rec), do: Enum.reject(all_rows(store, rec), &Key.intent_row?/1)

  defp row({_k, cp}), do: cp
  defp row(cp), do: cp

  defp loaded_checkpoints(store, rec) do
    store
    |> Ets.checkpoints(rec.id)
    |> Enum.reject(fn {_k, cp} -> Key.intent_row?(cp) end)
    |> Map.new(fn {k, cp} -> {k, cp.output} end)
  end

  # Structural shape of a step impl: module and effect key, never the effects handle.
  defp inner_module({mod, _opts}), do: inspect(mod)
  defp inner_module(mod), do: inspect(mod)

  defp inner_effect({_mod, opts}) when is_list(opts),
    do: DurableArea.enc(Keyword.get(opts, :effect))

  defp inner_effect(_), do: nil

  defp counts(fx), do: DurableArea.enc(Effects.all(fx))

  defp step_names(reactor), do: reactor.steps |> Enum.map(&inspect(&1.name)) |> Enum.sort()

  defp step_impls(reactor) do
    reactor.steps
    |> Enum.map(fn s -> %{"name" => inspect(s.name), "impl" => inspect(elem(s.impl, 0))} end)
    |> Enum.sort_by(& &1["name"])
  end

  defp run_opts(opts) when is_map(opts) do
    Enum.reduce_while(opts, {:ok, []}, fn
      {"halt_timeout", v}, {:ok, acc} -> {:cont, {:ok, [{:halt_timeout, v} | acc]}}
      {"max_concurrency", v}, {:ok, acc} -> {:cont, {:ok, [{:max_concurrency, v} | acc]}}
      {k, _}, _ -> {:halt, {:error, "unknown_option", k}}
    end)
  end

  defp run_opts(_), do: {:error, "bad_opts", "opts must be an object"}

  defp with_name(conn, fun) do
    safe(conn, fn ->
      case name_term(params(conn)) do
        {:ok, name} -> fun.(name)
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  # `name` is the JSON term itself; `as_atom: true` turns a string into an existing atom.
  defp name_term(b) do
    case {Map.fetch(b, "name"), b["as_atom"]} do
      {:error, _} ->
        {:error, "missing_name", "body needs a name"}

      {{:ok, n}, true} when is_binary(n) ->
        try do
          {:ok, String.to_existing_atom(n)}
        rescue
          ArgumentError -> {:error, "unknown_atom", n}
        end

      {{:ok, n}, _} ->
        {:ok, n}
    end
  end

  defp fetch_binary(b, key) do
    case b[key] do
      v when is_binary(v) -> {:ok, v}
      other -> {:error, "bad_#{key}", inspect(other)}
    end
  end

  defp step_ref(b, key) do
    case Map.fetch(b, key) do
      {:ok, v} -> {:ok, %{name: v}}
      :error -> {:error, "missing_#{key}", "body needs #{key}"}
    end
  end

  defp status_pred(conn, name, fun) do
    safe(conn, fn ->
      case to_status(params(conn)["status"]) do
        {:ok, s} -> send_json(conn, 200, %{name => fun.(s)})
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  defp to_status(s) when is_binary(s) do
    case Enum.find(Status.all(), &(Atom.to_string(&1) == s)) do
      nil -> {:error, "unknown_status", s}
      atom -> {:ok, atom}
    end
  end

  defp to_status(other), do: {:error, "unknown_status", inspect(other)}
end
