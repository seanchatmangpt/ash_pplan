defmodule AshPPlan.MirrorSim.Powl do
  @moduledoc """
  Mirror-sim route handlers for the POWL area (`AshPPlan.POWL`,
  `.Verifier`, `.Project`, `.Reachability`).

  Mounted at `/powl/*` (also tolerates a leading `/powl` when called
  directly, so the module can be served standalone by Bandit).

  Routes (all POST, JSON in/out):

  - `/normalize`    -> `AshPPlan.POWL.normalize/1`
  - `/verify`       -> `AshPPlan.POWL.Verifier.verify/1`
  - `/project`      -> `AshPPlan.POWL.Project.to_reactor_steps/1`
  - `/reachability` -> `AshPPlan.POWL.Reachability.simulate/2` (200 verdict)
  - `/court`        -> same simulation, 422 typed refusal unless `sound`

  ## Wire format

  A model is a node object
  `{"id","operator","label","children":[...],"order_edges":[[s,t]],
  "edges":[[from,to]],"metadata":{"max_iterations":n,"compensation":x}}`
  with operator one of `activity|sequence|choice|loop|partial_order|
  choice_graph`. Choice-graph endpoints are `"start"`, `"end"`,
  `{"child":i}` or a bare integer. Alternatively `{"steps":[...]}` (catalog
  plan) or `{"model": node}`.

  Typed refusals: HTTP 422, `{"refused":true,"broken_term":<reason>,
  "reason":..., "block":...}`. Never 500 on bad input.
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.POWL
  alias AshPPlan.POWL.Node
  alias AshPPlan.POWL.Project
  alias AshPPlan.POWL.Reachability
  alias AshPPlan.POWL.Verifier

  @operators %{
    "activity" => :activity,
    "sequence" => :sequence,
    "choice" => :choice,
    "loop" => :loop,
    "partial_order" => :partial_order,
    "choice_graph" => :choice_graph
  }

  @max_markings_cap 5_000

  plug(:strip_prefix)
  plug(:match)
  plug(:dispatch)

  @doc "Wired surfaces (module, fun, arity, route)."
  @spec surfaces() :: [
          %{module: module(), fun: atom(), arity: non_neg_integer(), route: String.t()}
        ]
  def surfaces do
    [
      %{module: POWL, fun: :normalize, arity: 1, route: "/powl/normalize"},
      %{module: Verifier, fun: :verify, arity: 1, route: "/powl/verify"},
      %{module: Project, fun: :to_reactor_steps, arity: 1, route: "/powl/project"},
      %{module: Reachability, fun: :simulate, arity: 2, route: "/powl/reachability"},
      %{module: Reachability, fun: :simulate, arity: 2, route: "/powl/court"}
    ]
  end

  @doc false
  def strip_prefix(%Plug.Conn{path_info: ["powl" | rest]} = conn, _opts),
    do: %{conn | path_info: rest}

  def strip_prefix(conn, _opts), do: conn

  post "/normalize" do
    run(conn, fn input, _body ->
      case POWL.normalize(input) do
        {:ok, %Node{} = n} ->
          Json.send_json(conn, 200, %{
            "ok" => true,
            "root_id" => n.id,
            "operator" => Atom.to_string(n.operator),
            "children" => length(n.children),
            "order_edges" => length(n.order_edges)
          })

        {:error, err} ->
          refuse_err(conn, err)
      end
    end)
  end

  post "/verify" do
    run(conn, fn input, _body ->
      case Verifier.verify(input) do
        :ok -> Json.send_json(conn, 200, %{"ok" => true})
        {:error, err} -> refuse_err(conn, err)
      end
    end)
  end

  post "/project" do
    run(conn, fn input, _body ->
      case Project.to_reactor_steps(input) do
        {:ok, %{steps: steps, warnings: warnings}} ->
          Json.send_json(conn, 200, %{
            "ok" => true,
            "steps" => Enum.map(steps, fn s -> j(Map.new(s)) end),
            "warnings" => j(warnings)
          })

        {:error, err} ->
          refuse_err(conn, err)
      end
    end)
  end

  post "/reachability" do
    run(conn, fn input, body ->
      case Reachability.simulate(input, sim_opts(body)) do
        {:ok, verdict} -> Json.send_json(conn, 200, verdict_json(verdict))
        {:error, err} -> refuse_err(conn, err)
      end
    end)
  end

  post "/court" do
    run(conn, fn input, body ->
      case Reachability.simulate(input, sim_opts(body)) do
        {:ok, %{outcome: :sound} = verdict} ->
          Json.send_json(conn, 200, verdict_json(verdict))

        {:ok, verdict} ->
          refuse_err(conn, %{
            reason: verdict.outcome,
            block: %{
              deadlocks: length(verdict.deadlocks),
              orphans: length(verdict.orphans),
              final_reachable: verdict.final_reachable
            }
          })

        {:error, err} ->
          refuse_err(conn, err)
      end
    end)
  end

  match _ do
    Json.refuse(conn, "unknown_route", "no powl route #{conn.request_path}", 404)
  end

  # -- request plumbing

  defp run(conn, fun) do
    with {:ok, raw, conn} <- read_all(conn),
         {:ok, body} <- Json.decode(raw),
         {:ok, input} <- input(body) do
      try do
        fun.(input, body)
      rescue
        e -> Json.refuse(conn, "powl_crash", Exception.message(e))
      catch
        kind, value -> Json.refuse(conn, "powl_crash", inspect({kind, value}, limit: 20))
      end
    else
      {:error, %Jason.DecodeError{}} -> Json.refuse(conn, "powl_decode", "invalid json")
      {:error, reason} -> Json.refuse(conn, "powl_decode", reason)
    end
  end

  defp read_all(conn, acc \\ "") do
    case Plug.Conn.read_body(conn) do
      {:ok, chunk, conn} -> {:ok, acc <> chunk, conn}
      {:more, chunk, conn} -> read_all(conn, acc <> chunk)
      {:error, reason} -> {:error, "body read failed: #{inspect(reason)}"}
    end
  end

  defp input(%{"steps" => steps}) when is_list(steps) do
    decoded =
      Enum.map(steps, fn
        %{} = s ->
          %{
            iri: s["iri"],
            label: s["label"],
            predecessors: s["predecessors"] || []
          }

        other ->
          other
      end)

    {:ok, %{steps: decoded}}
  end

  defp input(%{"model" => model}), do: decode_node(model)
  defp input(%{"operator" => _} = node), do: decode_node(node)
  defp input(_), do: {:error, "body is not a POWL model, {model}, or {steps}"}

  defp sim_opts(body) do
    case body do
      %{"max_markings" => n} when is_integer(n) and n > 0 ->
        [max_markings: min(n, @max_markings_cap)]

      _ ->
        [max_markings: @max_markings_cap]
    end
  end

  defp verdict_json(v) do
    %{
      "outcome" => Atom.to_string(v.outcome),
      "deadlock_count" => length(v.deadlocks),
      "orphan_count" => length(v.orphans),
      "final_reachable" => v.final_reachable,
      "budget_exhausted" => v.budget_exhausted,
      "markings_explored" => v.markings_explored,
      "deadlocks" => Enum.map(v.deadlocks, fn m -> Enum.map(m, &inspect(&1, limit: 8)) end)
    }
  end

  defp refuse_err(conn, %{reason: reason} = err) do
    body =
      reason
      |> Json.refusal(inspect(Map.delete(err, :reason), limit: 30))
      |> Map.put("block", j(Map.get(err, :block, %{})))

    Json.send_json(conn, 422, body)
  end

  defp refuse_err(conn, other), do: Json.refuse(conn, "powl_error", inspect(other, limit: 30))

  # -- decode / encode of the node wire format

  @doc "Decode a wire node map into `%AshPPlan.POWL.Node{}`."
  @spec decode_node(term()) :: {:ok, Node.t()} | {:error, String.t()}
  def decode_node(%{"operator" => op, "id" => id} = m) when is_binary(id) do
    with {:ok, operator} <- fetch_operator(op),
         {:ok, children} <- decode_children(Map.get(m, "children", [])),
         :ok <- check_arity(operator, children),
         {:ok, order_edges} <- decode_pairs(Map.get(m, "order_edges", []), &id_pair/1),
         {:ok, edges} <- decode_pairs(Map.get(m, "edges", []), &endpoint_pair/1) do
      {:ok,
       %Node{
         id: id,
         operator: operator,
         label: label(m["label"]),
         children: children,
         order_edges: order_edges,
         edges: edges,
         metadata: decode_metadata(Map.get(m, "metadata", %{}))
       }}
    end
  end

  def decode_node(_), do: {:error, "node needs string id and operator"}

  defp fetch_operator(op) do
    case Map.fetch(@operators, op) do
      {:ok, operator} -> {:ok, operator}
      :error -> {:error, "unknown operator #{inspect(op)}"}
    end
  end

  defp label(nil), do: nil
  defp label(l) when is_binary(l), do: l
  defp label(l), do: inspect(l)

  defp decode_children(list) when is_list(list) do
    list
    |> Enum.reduce_while({:ok, []}, fn c, {:ok, acc} ->
      case decode_node(c) do
        {:ok, n} -> {:cont, {:ok, [n | acc]}}
        {:error, _} = e -> {:halt, e}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      e -> e
    end
  end

  defp decode_children(_), do: {:error, "children must be a list"}

  defp check_arity(:loop, children) when length(children) != 2,
    do: {:error, "loop needs exactly two children (body, redo)"}

  defp check_arity(_, _), do: :ok

  defp decode_pairs(list, f) when is_list(list) do
    list
    |> Enum.reduce_while({:ok, []}, fn
      [a, b], {:ok, acc} ->
        case f.({a, b}) do
          {:ok, pair} -> {:cont, {:ok, [pair | acc]}}
          :error -> {:halt, {:error, "bad edge #{inspect([a, b])}"}}
        end

      other, _ ->
        {:halt, {:error, "bad edge #{inspect(other)}"}}
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      e -> e
    end
  end

  defp decode_pairs(_, _), do: {:error, "edges must be a list"}

  defp id_pair({a, b}) when is_binary(a) and is_binary(b), do: {:ok, {a, b}}
  defp id_pair(_), do: :error

  defp endpoint_pair({a, b}) do
    with {:ok, x} <- endpoint(a), {:ok, y} <- endpoint(b), do: {:ok, {x, y}}
  end

  defp endpoint("start"), do: {:ok, :start}
  defp endpoint("end"), do: {:ok, :end}
  defp endpoint(%{"child" => i}) when is_integer(i), do: {:ok, {:child, i}}
  defp endpoint(i) when is_integer(i), do: {:ok, {:child, i}}
  defp endpoint(_), do: :error

  defp decode_metadata(%{} = m) do
    Enum.reduce(m, %{}, fn
      {"max_iterations", n}, acc when is_integer(n) -> Map.put(acc, :max_iterations, n)
      {"compensation", c}, acc when not is_nil(c) -> Map.put(acc, :compensation, c)
      _, acc -> acc
    end)
  end

  defp decode_metadata(_), do: %{}

  @doc "Encode a `%Node{}` to the wire map (test helper; inverse of `decode_node/1`)."
  @spec encode_node(Node.t()) :: map()
  def encode_node(%Node{} = n) do
    %{
      "id" => n.id,
      "operator" => Atom.to_string(n.operator),
      "label" => n.label,
      "children" => Enum.map(n.children, &encode_node/1),
      "order_edges" => Enum.map(n.order_edges, fn {s, t} -> [s, t] end),
      "edges" => Enum.map(n.edges, fn {f, t} -> [enc_ep(f), enc_ep(t)] end),
      "metadata" => Map.new(n.metadata, fn {k, v} -> {to_string(k), v} end)
    }
  end

  defp enc_ep(:start), do: "start"
  defp enc_ep(:end), do: "end"
  defp enc_ep({:child, i}), do: %{"child" => i}

  # -- generic jsonable

  defp j(v) when is_struct(v), do: inspect(v, limit: 20)
  defp j(v) when is_map(v), do: Map.new(v, fn {k, x} -> {key(k), j(x)} end)
  defp j(v) when is_tuple(v), do: v |> Tuple.to_list() |> Enum.map(&j/1)
  defp j(v) when is_list(v), do: Enum.map(v, &j/1)
  defp j(v) when is_nil(v) or is_boolean(v) or is_binary(v) or is_number(v), do: v
  defp j(v) when is_atom(v), do: Atom.to_string(v)
  defp j(v), do: inspect(v, limit: 20)

  defp key(k) when is_atom(k), do: Atom.to_string(k)
  defp key(k) when is_binary(k), do: k
  defp key(k), do: inspect(k)
end

defmodule AshPPlan.MirrorSim.Providers do
  @moduledoc """
  Mirror-sim routes for `AshPPlan.Provider*` (registry, resolver, index, qualify and the
  eleven generated providers). Mounted by the router at `/providers/*`; routes below are
  relative to that mount.

  Routes (JSON in/out, typed refusals are HTTP 422):

    * `GET  /index`      - `AshPPlan.Providers.Index.modules/0` with each provider's surface
    * `POST /registry`   - `{providers?: [id], ops: [{op: "seal"|"register", provider: id}]}`
    * `POST /resolve`    - `AshPPlan.Providers.Registry.resolve/3`
    * `POST /qualify`    - `Provider.qualify/2` of one provider
    * `POST /realize`    - `Provider.realize/2` of one provider
    * `POST /check`      - `AshPPlan.Providers.Qualify.check/6`
    * `POST /execute`    - resolve, then run the realization for real: file ops inside a tmp
                           sandbox, network ops against a loopback upstream; other adapters
                           report the resolved step module only
    * `ANY  /upstream/echo` - real local upstream for the network provider
  """
  use Plug.Router

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.Providers.{Index, Qualify, Registry}

  plug(:match)
  plug(:dispatch)

  @doc "Surface inventory for the coverage compiler."
  @spec surfaces() :: [map()]
  def surfaces do
    [
      %{module: Index, fun: :modules, arity: 0, route: "/providers/index"},
      %{module: Registry, fun: :new, arity: 1, route: "/providers/registry"},
      %{module: Registry, fun: :register, arity: 2, route: "/providers/registry"},
      %{module: Registry, fun: :seal, arity: 3, route: "/providers/registry"},
      %{module: Registry, fun: :providers, arity: 1, route: "/providers/registry"},
      %{module: Registry, fun: :resolve, arity: 3, route: "/providers/resolve"},
      %{
        module: AshPPlan.Providers.Resolver,
        fun: :resolve,
        arity: 3,
        route: "/providers/resolve"
      },
      %{module: Qualify, fun: :check, arity: 6, route: "/providers/check"},
      %{module: Qualify, fun: :realize, arity: 4, route: "/providers/realize"},
      %{module: Qualify, fun: :adapter_available, arity: 1, route: "/providers/qualify"}
    ] ++
      Enum.flat_map(Index.modules(), fn mod ->
        [
          %{module: mod, fun: :qualify, arity: 2, route: "/providers/qualify"},
          %{module: mod, fun: :realize, arity: 2, route: "/providers/realize"}
        ]
      end)
  end

  get "/index" do
    data =
      Enum.map(Index.modules(), fn mod ->
        %{
          "id" => to_string(mod.id()),
          "module" => inspect(mod),
          "capabilities" => mod.capabilities(),
          "properties" => Enum.map(mod.properties(), &to_string/1),
          "evidence" => Enum.map(mod.evidence(), &to_string/1),
          "cost" => mod.cost()
        }
      end)

    Json.send_json(conn, 200, %{"providers" => data})
  end

  post "/registry" do
    with_body(conn, fn m ->
      with {:ok, mods} <- modules_from(m["providers"]),
           {:ok, reg} <- apply_ops(Registry.new(mods), List.wrap(m["ops"])) do
        Json.send_json(conn, 200, registry_json(reg))
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/resolve" do
    with_body(conn, fn m ->
      with {:ok, mods} <- modules_from(m["providers"]),
           {:ok, reg} <- apply_ops(Registry.new(mods), seal_ops(m["seal"])) do
        case Registry.resolve(reg, requirement(m), context(m)) do
          {:ok, res} -> Json.send_json(conn, 200, resolution_json(res))
          {:error, err} -> send_resolve_refusal(conn, err)
        end
      else
        {:error, term, reason} -> Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/qualify" do
    with_body(conn, fn m ->
      case provider(m["provider"]) do
        {:ok, mod} ->
          case mod.qualify(requirement(m), context(m)) do
            :ok -> Json.send_json(conn, 200, %{"ok" => true, "provider" => to_string(mod.id())})
            {:error, reason} -> Json.refuse(conn, "qualify_refused", reason)
          end

        {:error, term, reason} ->
          Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/realize" do
    with_body(conn, fn m ->
      case provider(m["provider"]) do
        {:ok, mod} ->
          case mod.realize(requirement(m), context(m)) do
            {:ok, r} ->
              Json.send_json(conn, 200, %{
                "ok" => true,
                "capability" => r.capability,
                "provider" => to_string(r.provider),
                "adapter" => to_string(r.binding.adapter),
                "op" => to_string(r.binding.op),
                "options" => inspect(r.options),
                "properties" => Enum.map(r.properties, &to_string/1)
              })

            {:error, reason} ->
              Json.refuse(conn, "realize_refused", reason)
          end

        {:error, term, reason} ->
          Json.refuse(conn, term, reason)
      end
    end)
  end

  post "/check" do
    with_body(conn, fn m ->
      known = known_atoms()

      result =
        Qualify.check(
          requirement(m),
          context(m),
          List.wrap(m["capabilities"]),
          Enum.map(List.wrap(m["declared_properties"]), &to_known(&1, known)),
          Enum.map(List.wrap(m["declared_evidence"]), &to_known(&1, known)),
          Enum.map(
            List.wrap(m["authorities"] || ["none", "observe", "select", "plan", "construct"]),
            &to_known(&1, known)
          )
        )

      case result do
        :ok -> Json.send_json(conn, 200, %{"ok" => true})
        {:error, reason} -> Json.refuse(conn, "qualify_check_refused", reason)
      end
    end)
  end

  post "/execute" do
    with_body(conn, fn m ->
      case Registry.resolve(Registry.default(), requirement(m), context(m)) do
        {:ok, res} -> execute(conn, res, if(is_map(m["args"]), do: m["args"], else: %{}))
        {:error, err} -> send_resolve_refusal(conn, err)
      end
    end)
  end

  match "/upstream/echo" do
    {:ok, raw, conn} = read_body(conn)

    Json.send_json(conn, 200, %{
      "upstream" => "mirror-sim",
      "method" => conn.method,
      "body" => raw
    })
  end

  match _ do
    Json.refuse(
      conn,
      "unknown_route",
      "no providers route #{conn.method} #{conn.request_path}",
      404
    )
  end

  # --- execution ------------------------------------------------------------------------

  defp execute(conn, %{adapter: :reactor_file, op: op, step: {step, _}}, args) do
    case file_exec(op, args) do
      {:ok, result} ->
        Json.send_json(conn, 200, %{
          "executed" => true,
          "adapter" => "reactor_file",
          "op" => to_string(op),
          "step" => inspect(step),
          "result" => result
        })

      {:error, term, reason} ->
        Json.refuse(conn, term, reason)
    end
  end

  defp execute(conn, %{adapter: :reactor_req, op: op, realization: r, step: {step, _}}, args) do
    method = Keyword.get(r.options, :fun, :get)

    with url when is_binary(url) <- args["url"],
         :ok <- loopback?(url) do
      opts =
        [method: method, url: url, retry: false, decode_body: false] ++
          if method in [:post, :put, :patch], do: [body: to_string(args["body"] || "")], else: []

      case Req.request(opts) do
        {:ok, resp} ->
          Json.send_json(conn, 200, %{
            "executed" => true,
            "adapter" => "reactor_req",
            "op" => to_string(op),
            "step" => inspect(step),
            "status" => resp.status,
            "body" => body_text(resp.body)
          })

        {:error, e} ->
          Json.refuse(conn, "network_failed", Exception.message(e))
      end
    else
      nil -> Json.refuse(conn, "missing_url", "args.url required")
      {:error, term, reason} -> Json.refuse(conn, term, reason)
      _ -> Json.refuse(conn, "invalid_url", "args.url must be a string")
    end
  end

  defp execute(conn, %{adapter: adapter, op: op, step: {step, _}}, _args) do
    Json.send_json(conn, 200, %{
      "executed" => false,
      "adapter" => to_string(adapter),
      "op" => to_string(op),
      "step" => inspect(step),
      "note" => "resolved to a real Reactor.Step module; no sandboxed run for this adapter"
    })
  end

  defp file_exec(:file_write, args) do
    with {:ok, p} <- sandbox_path(args["path"]),
         :ok <- File.mkdir_p(Path.dirname(p)),
         :ok <- File.write(p, to_string(args["content"] || "")) do
      {:ok, %{"path" => args["path"]}}
    else
      {:error, term, reason} -> {:error, term, reason}
      {:error, reason} -> {:error, "file_error", reason}
    end
  end

  defp file_exec(:file_read, args) do
    with {:ok, p} <- sandbox_path(args["path"]),
         {:ok, bin} <- File.read(p) do
      {:ok, %{"content" => bin}}
    else
      {:error, term, reason} -> {:error, term, reason}
      {:error, reason} -> {:error, "file_error", reason}
    end
  end

  defp file_exec(:file_mkdir, args) do
    with {:ok, p} <- sandbox_path(args["path"]),
         :ok <- File.mkdir_p(p) do
      {:ok, %{"path" => args["path"]}}
    else
      {:error, term, reason} -> {:error, term, reason}
      {:error, reason} -> {:error, "file_error", reason}
    end
  end

  defp file_exec(:file_copy, args) do
    with {:ok, src} <- sandbox_path(args["path"]),
         {:ok, dest} <- sandbox_path(args["dest"]),
         :ok <- File.mkdir_p(Path.dirname(dest)),
         :ok <- File.cp(src, dest) do
      {:ok, %{"dest" => args["dest"]}}
    else
      {:error, term, reason} -> {:error, term, reason}
      {:error, reason} -> {:error, "file_error", reason}
    end
  end

  defp file_exec(:file_delete, args) do
    with {:ok, p} <- sandbox_path(args["path"]),
         :ok <- File.rm(p) do
      {:ok, %{"path" => args["path"]}}
    else
      {:error, term, reason} -> {:error, term, reason}
      {:error, reason} -> {:error, "file_error", reason}
    end
  end

  defp file_exec(op, _args), do: {:error, "unsupported_file_op", op}

  @doc "Sandbox root for file execution."
  @spec sandbox_root() :: Path.t()
  def sandbox_root, do: Path.join(System.tmp_dir!(), "mirror_sim_providers")

  defp sandbox_path(rel) when is_binary(rel) and rel != "" do
    if Path.type(rel) == :relative and ".." not in Path.split(rel) do
      {:ok, Path.join(sandbox_root(), rel)}
    else
      {:error, "path_outside_sandbox", rel}
    end
  end

  defp sandbox_path(other), do: {:error, "invalid_path", other}

  defp loopback?(url) do
    case URI.parse(url) do
      %URI{host: h} when h in ["127.0.0.1", "localhost", "::1"] -> :ok
      _ -> {:error, "non_loopback_upstream", url}
    end
  end

  defp body_text(b) when is_binary(b), do: b
  defp body_text(b), do: inspect(b)

  # --- request decoding -----------------------------------------------------------------

  defp with_body(conn, fun) do
    case body_map(conn) do
      {:ok, m} -> fun.(m)
      {:error, reason} -> Json.refuse(conn, "invalid_body", reason)
    end
  end

  defp body_map(%Plug.Conn{body_params: %Plug.Conn.Unfetched{}} = conn) do
    case read_body(conn) do
      {:ok, "", _} ->
        {:ok, %{}}

      {:ok, raw, _} ->
        case Jason.decode(raw) do
          {:ok, m} when is_map(m) -> {:ok, m}
          {:ok, _} -> {:error, "body must be a JSON object"}
          {:error, _} -> {:error, "body is not valid JSON"}
        end

      _ ->
        {:error, "body unreadable"}
    end
  end

  defp body_map(%Plug.Conn{body_params: %{"_json" => _}}),
    do: {:error, "body must be a JSON object"}

  defp body_map(%Plug.Conn{body_params: m}) when is_map(m), do: {:ok, m}

  defp known_atoms do
    from_providers =
      Enum.flat_map(Index.modules(), fn mod -> mod.properties() ++ mod.evidence() end)

    (from_providers ++ Qualify.authorities() ++ [:do])
    |> Map.new(&{Atom.to_string(&1), &1})
  end

  defp to_known(v, known) when is_binary(v), do: Map.get(known, v, v)
  defp to_known(v, _known), do: v

  defp requirement(m) do
    known = known_atoms()

    base = %{
      capability: m["capability"],
      properties: m["properties"] |> List.wrap() |> Enum.map(&to_known(&1, known)),
      evidence: m["evidence"] |> List.wrap() |> Enum.map(&to_known(&1, known))
    }

    case Map.fetch(m, "authority") do
      {:ok, a} -> Map.put(base, :authority, to_known(a, known))
      :error -> base
    end
  end

  defp context(m) do
    known = known_atoms()

    case Map.fetch(m, "ceiling") do
      {:ok, c} -> %{ceiling: to_known(c, known)}
      :error -> %{}
    end
  end

  defp provider(id) when is_binary(id) do
    case Enum.find(Index.modules(), &(to_string(&1.id()) == id)) do
      nil -> {:error, "unknown_provider", id}
      mod -> {:ok, mod}
    end
  end

  defp provider(other), do: {:error, "unknown_provider", other}

  defp modules_from(nil), do: {:ok, Index.modules()}

  defp modules_from(ids) when is_list(ids) do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, acc} ->
      case provider(id) do
        {:ok, mod} -> {:cont, {:ok, acc ++ [mod]}}
        err -> {:halt, err}
      end
    end)
  end

  defp modules_from(other), do: {:error, "invalid_providers", other}

  defp seal_ops(nil), do: []
  defp seal_ops(ids) when is_list(ids), do: Enum.map(ids, &%{"op" => "seal", "provider" => &1})
  defp seal_ops(other), do: [%{"op" => "seal", "provider" => other}]

  defp apply_ops(reg, ops) do
    Enum.reduce_while(ops, {:ok, reg}, fn
      %{"op" => "seal", "provider" => id}, {:ok, r} ->
        case provider(id) do
          {:ok, mod} -> {:cont, {:ok, Registry.seal(r, mod, :mirror_sim_sealed)}}
          err -> {:halt, err}
        end

      %{"op" => "register", "provider" => id}, {:ok, r} ->
        case provider(id) do
          {:ok, mod} -> {:cont, {:ok, Registry.register(r, mod)}}
          err -> {:halt, err}
        end

      other, _ ->
        {:halt, {:error, "invalid_op", other}}
    end)
  end

  # --- response encoding ----------------------------------------------------------------

  defp registry_json(reg) do
    %{
      "providers" => Enum.map(Registry.providers(reg), &to_string(&1.id())),
      "sealed" => Map.new(reg.sealed, fn {mod, why} -> {to_string(mod.id()), inspect(why)} end),
      "generation" => reg.generation
    }
  end

  defp resolution_json(res) do
    {step, _opts} = res.step

    %{
      "ok" => true,
      "provider" => to_string(res.provider.id()),
      "adapter" => to_string(res.adapter),
      "op" => to_string(res.op),
      "step" => inspect(step),
      "candidates" => Enum.map(res.candidates, &to_string(&1.id())),
      "rejected" => rejected_json(res.rejected),
      "reason" => res.reason
    }
  end

  defp rejected_json(rejected) do
    Enum.map(rejected, fn {mod, why} ->
      %{"provider" => to_string(mod.id()), "why" => inspect(why, limit: 20)}
    end)
  end

  defp send_resolve_refusal(conn, err) do
    body =
      Json.refusal(err[:reason] || "no_qualified_provider", inspect(err, limit: 30))
      |> Map.put("rejected", rejected_json(Map.get(err, :rejected, [])))
      |> Map.put("detail", inspect(Map.get(err, :detail)))

    Json.send_json(conn, 422, body)
  end
end

defmodule AshPPlan.MirrorSim.Reactor.OkStep do
  @moduledoc false
  use Reactor.Step
  @impl true
  def run(_arguments, _context, _options), do: {:ok, :done}
end

defmodule AshPPlan.MirrorSim.Reactor.FailStep do
  @moduledoc false
  use Reactor.Step
  @impl true
  def run(_arguments, _context, _options), do: {:error, :boom}
end

defmodule AshPPlan.MirrorSim.Reactor.CollectStep do
  @moduledoc false
  use Reactor.Step
  @impl true
  def run(arguments, _context, _options), do: {:ok, Map.new(arguments)}
end

defmodule AshPPlan.MirrorSim.Reactor.SimWorker do
  @moduledoc false
  use Agent

  @doc false
  def start_link(_opts), do: Agent.start_link(fn -> 0 end)
end

defmodule AshPPlan.MirrorSim.Reactor do
  @moduledoc """
  Mirror-sim routes for `lib/ash_pplan/reactor/**` (except `durable/`).

  Every route builds and runs a REAL `Reactor` through the real adapters, steps and
  middleware, and answers final outcomes plus evidence as JSON. Mounted at `/reactor/*`
  (a leading `reactor` path segment is tolerated and stripped, so the module also serves
  standalone). Typed refusals: HTTP 422 `{"refused":true,"broken_term":...,"reason":...}`.

  Atoms are never minted from request text: adapter, op, authority and telemetry names
  are resolved against closed tables.
  """
  use Plug.Router

  import Plug.Conn

  alias AshPPlan.MirrorSim.Json
  alias AshPPlan.MirrorSim.Reactor.{CollectStep, FailStep, OkStep, SimWorker}
  alias AshPPlan.Reactor, as: PlanReactor
  alias AshPPlan.Reactor.Durable.Clock
  alias AshPPlan.Reactor.Middleware.Observation
  alias AshPPlan.ReactorOutcome
  alias AshPPlan.Workflow.{Model, Subject}
  alias Reactor.Argument

  @key AshPPlan.Reactor.context_key()
  @telemetry_names %{"alpha" => :alpha, "beta" => :beta, "gamma" => :gamma}
  @req_ops %{
    "get" => :network_get,
    "post" => :network_post,
    "put" => :network_put,
    "patch" => :network_patch,
    "delete" => :network_delete,
    "head" => :network_head,
    "remote_read" => :remote_read
  }
  @body_ops [:network_post, :network_put, :network_patch]
  @loopback ["127.0.0.1", "localhost", "::1"]

  plug(:strip_prefix)
  plug(:match)
  plug(:load_params)
  plug(:dispatch)

  @doc "Routable surfaces (module, function, arity, route)."
  @spec surfaces() :: [
          %{module: module(), fun: atom(), arity: non_neg_integer(), route: String.t()}
        ]
  def surfaces do
    [
      {PlanReactor, :adapters, 0, "/reactor/adapters"},
      {PlanReactor, :step_for, 2, "/reactor/step_for"},
      {PlanReactor, :validate_step, 1, "/reactor/step_for"},
      {PlanReactor, :context_key, 0, "/reactor/run/enriched"},
      {PlanReactor, :enrich, 3, "/reactor/run/enriched"},
      {PlanReactor, :identity_of, 1, "/reactor/run/enriched"},
      {PlanReactor, :inherit, 2, "/reactor/inherit"},
      {PlanReactor, :add_middleware, 2, "/reactor/run/identity_missing"},
      {AshPPlan.Reactor.Adapter, :resolve, 4, "/reactor/step_for"},
      {AshPPlan.Reactor.Adapters.Local, :step, 2, "/reactor/run/local/command"},
      {AshPPlan.Reactor.Adapters.Local, :wake_due, 2, "/reactor/run/local/wakeup"},
      {AshPPlan.Reactor.Adapters.Local, :continuation, 2, "/reactor/run/local/checkpoint"},
      {AshPPlan.Reactor.Adapters.ReactorFile, :step, 2, "/reactor/run/file"},
      {AshPPlan.Reactor.Adapters.ReactorReq, :step, 2, "/reactor/run/req"},
      {AshPPlan.Reactor.Adapters.ReactorProcess, :step, 2, "/reactor/run/process"},
      {AshPPlan.Reactor.Adapters.BbReactor, :step, 2, "/reactor/step_for"},
      {AshPPlan.Reactor.Adapters.AshReactor, :step, 2, "/reactor/step_for"},
      {AshPPlan.Reactor.Adapters.AshReactorExtended, :step, 2, "/reactor/step_for"},
      {AshPPlan.Reactor.Steps.Await, :run, 3, "/reactor/run/local/await"},
      {AshPPlan.Reactor.Steps.Command, :run, 3, "/reactor/run/local/command"},
      {AshPPlan.Reactor.Steps.Actuate, :run, 3, "/reactor/run/local/actuate"},
      {AshPPlan.Reactor.Steps.Telemetry, :run, 3, "/reactor/run/local/telemetry"},
      {AshPPlan.Reactor.Middleware.Identity, :init, 1, "/reactor/run/identity_missing"},
      {AshPPlan.Reactor.Middleware.Evidence, :complete, 2, "/reactor/run/enriched"},
      {AshPPlan.Reactor.Middleware.Observation, :event, 3, "/reactor/run/enriched"},
      {AshPPlan.Reactor.Middleware.Observation, :ledger_events, 2, "/reactor/run/enriched"},
      {AshPPlan.ReactorOutcome, :state, 1, "/reactor/outcome"},
      {AshPPlan.ReactorOutcome, :observe, 1, "/reactor/outcome"}
    ]
    |> Enum.map(fn {m, f, a, r} -> %{module: m, fun: f, arity: a, route: r} end)
  end

  # ---------------------------------------------------------------- routes

  get "/adapters" do
    safe(conn, fn ->
      list =
        PlanReactor.adapters()
        |> Enum.map(fn {id, mod} ->
          %{
            "id" => Atom.to_string(id),
            "module" => inspect(mod),
            "available" => mod.available?(),
            "ops" => mod.ops() |> Enum.map(&Atom.to_string/1) |> Enum.sort()
          }
        end)
        |> Enum.sort_by(& &1["id"])

      {:ok, %{"adapters" => list}}
    end)
  end

  post "/step_for" do
    safe(conn, fn -> step_for(conn.assigns.params) end)
  end

  post "/outcome" do
    safe(conn, fn -> outcome(conn.assigns.params) end)
  end

  post "/inherit" do
    safe(conn, fn -> inherit(conn.assigns.params) end)
  end

  post "/run/file" do
    safe(conn, fn -> run_file(conn.assigns.params) end)
  end

  post "/run/file_missing" do
    safe(conn, fn ->
      path =
        Path.join(System.tmp_dir!(), "mirror_sim_absent_#{System.unique_integer([:positive])}")

      single(:reactor_file, :file_read, [], [Argument.from_value(:path, path)])
    end)
  end

  post "/run/req" do
    safe(conn, fn -> run_req(conn.assigns.params) end)
  end

  post "/run/process" do
    safe(conn, fn -> run_process() end)
  end

  post "/run/local/command" do
    safe(conn, fn ->
      p = conn.assigns.params
      handler = if p["handler"] == "boom", do: :boom, else: :echo

      single(:local, :actuation_command, [name: :sim_cmd, handler: {__MODULE__, handler}], [
        Argument.from_value(:value, p["value"])
      ])
    end)
  end

  post "/run/local/actuate" do
    safe(conn, fn ->
      single(:local, :actuation_actuate, [name: :sim_intent], [
        Argument.from_value(:payload, conn.assigns.params["payload"])
      ])
    end)
  end

  post "/run/local/await" do
    safe(conn, fn ->
      p = conn.assigns.params

      ops = %{
        "state_await" => :state_await,
        "event_await" => :event_await,
        "state_observe" => :state_observe
      }

      case Map.fetch(ops, p["op"] || "state_await") do
        {:ok, op} ->
          single(:local, op, [name: :sim_wait, probe: {__MODULE__, :probe, []}], [
            Argument.from_value(:ready, p["ready"] == true)
          ])

        :error ->
          {:refuse, "unknown_op", p["op"]}
      end
    end)
  end

  post "/run/local/telemetry" do
    safe(conn, fn -> run_telemetry(conn.assigns.params) end)
  end

  post "/run/local/wakeup" do
    safe(conn, fn -> run_wakeup(conn.assigns.params) end)
  end

  post "/run/local/checkpoint" do
    safe(conn, fn ->
      single(:local, :durability_checkpoint, [name: :sim_checkpoint], [
        Argument.from_value(:continuation, conn.assigns.params["continuation"])
      ])
    end)
  end

  post "/run/enriched" do
    safe(conn, fn -> run_enriched(conn.assigns.params) end)
  end

  post "/run/identity_missing" do
    safe(conn, fn -> run_identity_missing() end)
  end

  match _ do
    Json.refuse(conn, "unknown_route", "no reactor route #{conn.request_path}", 404)
  end

  # ---------------------------------------------------------------- plugs

  @doc false
  def strip_prefix(%{path_info: ["reactor" | rest]} = conn, _opts), do: %{conn | path_info: rest}
  def strip_prefix(conn, _opts), do: conn

  @doc false
  def load_params(conn, _opts) do
    case conn.body_params do
      %Plug.Conn.Unfetched{} -> read_params(conn)
      %{} = map -> assign(conn, :params, map)
    end
  end

  defp read_params(conn) do
    case read_body(conn) do
      {:ok, "", conn} ->
        assign(conn, :params, %{})

      {:ok, body, conn} ->
        case Jason.decode(body) do
          {:ok, %{} = map} ->
            assign(conn, :params, map)

          {:ok, _other} ->
            conn |> Json.refuse("invalid_body", "body must be a JSON object") |> halt()

          {:error, _} ->
            conn |> Json.refuse("malformed_json", "body is not valid JSON") |> halt()
        end

      _ ->
        conn |> Json.refuse("unreadable_body", "body could not be read") |> halt()
    end
  end

  # ---------------------------------------------------------------- handlers

  defp step_for(params) do
    # AshReactorExtended is not in the built-in table; the sim reaches it through the
    # step_for `:adapters` override so its table is exercised over the wire too.
    adapters =
      Map.put_new(
        PlanReactor.adapters(),
        :ash_reactor_extended,
        AshPPlan.Reactor.Adapters.AshReactorExtended
      )

    adapter =
      Enum.find_value(adapters, :__unknown_adapter__, fn {id, _} ->
        if Atom.to_string(id) == params["adapter"], do: id
      end)

    all_ops = adapters |> Enum.flat_map(fn {_, m} -> m.ops() end) |> Enum.uniq()
    op = Enum.find(all_ops, :__unknown_op__, &(Atom.to_string(&1) == params["op"]))

    opts =
      if Map.has_key?(params, "available?"),
        do: [available?: params["available?"] == true],
        else: []

    realization = %AshPPlan.Realization{
      capability: "mirror_sim",
      provider: "mirror_sim",
      binding: %{adapter: adapter, op: op},
      options: []
    }

    case PlanReactor.step_for(realization, [adapters: adapters] ++ opts) do
      {:ok, {mod, kw}} ->
        {:ok, %{"ok" => true, "module" => inspect(mod), "options" => render(Map.new(kw))}}

      {:error, err} ->
        {:refuse, Map.get(err, :reason, :error), err}
    end
  end

  defp outcome(params) do
    value = params["value"]

    term =
      case params["kind"] do
        "ok" -> {:ok, value}
        "ok3" -> {:ok, value, Reactor.Builder.new()}
        "halted" -> {:halted, Reactor.Builder.new()}
        "error" -> {:error, value}
        _ -> {:unrecognized, value}
      end

    obs = ReactorOutcome.observe(term)

    {:ok,
     %{
       "state" => Atom.to_string(ReactorOutcome.state(term)),
       "observe_state" => Atom.to_string(obs.state),
       "observe_keys" => obs |> Map.keys() |> Enum.map(&Atom.to_string/1) |> Enum.sort(),
       "value" => render(Map.get(obs, :value)),
       "reason" => render(Map.get(obs, :reason))
     }}
  end

  defp inherit(params) do
    authorities = Model.authorities()
    to_auth = fn name -> Enum.find(authorities, :bogus, &(Atom.to_string(&1) == name)) end
    parent_authority = to_auth.(params["parent_authority"])

    parent = %{
      task: "parent",
      subject: "ni:///sha-512;mirror-sim",
      workflow: "mirror-sim",
      capability: "File.Read",
      properties: [],
      authority: parent_authority,
      iri: "urn:mirror-sim:parent",
      parent: nil
    }

    context =
      case params["child_authority"] do
        nil -> %{}
        name -> %{@key => %{authority: to_auth.(name)}}
      end

    child = %Reactor.Step{name: :kid, ref: :kid, impl: {OkStep, []}, context: context}

    case PlanReactor.inherit(parent, child) do
      {:ok, step} ->
        id = PlanReactor.identity_of(step)

        {:ok,
         %{
           "task" => id.task,
           "iri" => id.iri,
           "authority" => Atom.to_string(id.authority),
           "parent" => id.parent
         }}

      {:error, err} ->
        {:refuse, Map.get(err, :reason, :error), err}
    end
  end

  defp run_file(params) do
    content = params["content"]

    if is_binary(content) do
      dir =
        Path.join(System.tmp_dir!(), "mirror_sim_reactor_#{System.unique_integer([:positive])}")

      sub = Path.join(dir, "sub")
      source = Path.join(sub, "a.txt")
      copy = Path.join(sub, "b.txt")

      try do
        result = file_reactor(sub, source, copy, content)

        case result do
          {:ok, res} ->
            body =
              outcome_json(res)
              |> Map.merge(%{
                "source_exists" => File.exists?(source),
                "source_content" => File.read(source) |> elem_ok(),
                "copy_exists" => File.exists?(copy)
              })

            {:ok, body}

          {:error, err} ->
            {:refuse, Map.get(err, :reason, :error), err}
        end
      after
        File.rm_rf(dir)
      end
    else
      {:refuse, "invalid_content", "content must be a string"}
    end
  end

  defp elem_ok({:ok, v}), do: v
  defp elem_ok(_), do: nil

  defp file_reactor(sub, source, copy, content) do
    b = Reactor.Builder

    with {:ok, {mk, mkkw}} <- resolve(:reactor_file, :file_mkdir, []),
         {:ok, {wr, wrkw}} <- resolve(:reactor_file, :file_write, []),
         {:ok, {rd, rdkw}} <- resolve(:reactor_file, :file_read, []),
         {:ok, {cp, cpkw}} <- resolve(:reactor_file, :file_copy, []),
         {:ok, {rm, rmkw}} <- resolve(:reactor_file, :file_delete, []),
         {:ok, r} <- b.add_step(b.new(), :mkdir, {mk, mkkw}, [Argument.from_value(:path, sub)]),
         {:ok, r} <-
           b.add_step(r, :write, {wr, wrkw}, [
             Argument.from_result(:path, :mkdir, fn _ -> source end),
             Argument.from_value(:content, content)
           ]),
         {:ok, r} <-
           b.add_step(r, :read, {rd, rdkw}, [
             Argument.from_result(:path, :write, fn _ -> source end)
           ]),
         {:ok, r} <-
           b.add_step(r, :copy, {cp, cpkw}, [
             Argument.from_result(:source, :read, fn _ -> source end),
             Argument.from_value(:target, copy)
           ]),
         {:ok, r} <-
           b.add_step(r, :rm, {rm, rmkw}, [Argument.from_result(:path, :copy, fn _ -> copy end)]),
         {:ok, r} <-
           b.add_step(r, :report, CollectStep, [
             Argument.from_result(:written, :write, fn w -> %{changed: w.changed?} end),
             Argument.from_result(:read, :read),
             Argument.from_result(:removed, :rm, fn x -> %{changed: x.changed?} end)
           ]),
         {:ok, r} <- b.return(r, :report) do
      {:ok, Reactor.run(r, %{}, %{}, async?: false)}
    else
      {:error, err} -> {:error, wrap_error(err)}
    end
  end

  defp run_req(params) do
    url = params["url"]
    method = params["method"] || "get"

    cond do
      not is_binary(url) ->
        {:refuse, "invalid_url", "url must be a string"}

      URI.parse(url).host not in @loopback ->
        {:refuse, "non_loopback_url", "mirror sim only reaches loopback upstreams"}

      not Map.has_key?(@req_ops, method) ->
        {:refuse, "unknown_method", method}

      true ->
        op = Map.fetch!(@req_ops, method)

        args =
          [Argument.from_value(:url, url), Argument.from_value(:retry, false)] ++
            if(op in @body_ops and Map.has_key?(params, "json"),
              do: [Argument.from_value(:json, params["json"])],
              else: []
            )

        case run_step(:reactor_req, op, [], args) do
          {:ok, {:ok, %Req.Response{} = resp}} ->
            {:ok,
             %{
               "state" => "succeeded",
               "status" => resp.status,
               "body" => render(resp.body),
               "content_type" => resp |> Req.Response.get_header("content-type") |> List.first()
             }}

          {:ok, res} ->
            {:ok, outcome_json(res)}

          {:error, err} ->
            {:refuse, Map.get(err, :reason, :error), err}
        end
    end
  end

  defp run_process do
    b = Reactor.Builder
    {:ok, sup} = Supervisor.start_link([], strategy: :one_for_one)

    try do
      with {:ok, {st, stkw}} <- resolve(:reactor_process, :process_start, []),
           {:ok, {ct, ctkw}} <- resolve(:reactor_process, :process_count, []),
           {:ok, {tm, tmkw}} <- resolve(:reactor_process, :process_terminate, []),
           {:ok, r} <-
             b.add_step(b.new(), :start, {st, stkw}, [
               Argument.from_value(:supervisor, sup),
               Argument.from_value(:child_spec, {SimWorker, []})
             ]),
           {:ok, r} <-
             b.add_step(r, :count, {ct, ctkw}, [
               Argument.from_result(:supervisor, :start, fn _ -> sup end)
             ]),
           {:ok, r} <-
             b.add_step(r, :terminate, {tm, tmkw}, [
               Argument.from_result(:supervisor, :count, fn _ -> sup end),
               Argument.from_value(:child_id, SimWorker)
             ]),
           {:ok, r} <-
             b.add_step(r, :count_after, {ct, ctkw}, [
               Argument.from_result(:supervisor, :terminate, fn _ -> sup end)
             ]),
           {:ok, r} <-
             b.add_step(r, :report, CollectStep, [
               Argument.from_result(:started, :start, fn s ->
                 %{id: inspect(s.id), started: s.started?}
               end),
               Argument.from_result(:count_before, :count),
               Argument.from_result(:terminated, :terminate),
               Argument.from_result(:count_after, :count_after)
             ]),
           {:ok, r} <- b.return(r, :report) do
        {:ok, outcome_json(Reactor.run(r, %{}, %{}, async?: false))}
      else
        {:error, err} ->
          err = wrap_error(err)
          {:refuse, Map.get(err, :reason, :error), err}
      end
    after
      Supervisor.stop(sup)
    end
  end

  defp run_telemetry(params) do
    case Map.fetch(@telemetry_names, params["name"]) do
      {:ok, name} ->
        id = {__MODULE__, make_ref()}

        :ok =
          :telemetry.attach(
            id,
            [:ash_pplan, :observation, name],
            &__MODULE__.forward_event/4,
            self()
          )

        try do
          case run_step(:local, :observation_telemetry, [name: name], [
                 Argument.from_value(:payload, params["payload"])
               ]) do
            {:ok, res} ->
              {:ok, Map.put(outcome_json(res), "emitted", drain_events([]))}

            {:error, err} ->
              {:refuse, Map.get(err, :reason, :error), err}
          end
        after
          :telemetry.detach(id)
        end

      :error ->
        {:refuse, "unknown_telemetry_name", params["name"]}
    end
  end

  @doc false
  def forward_event(event, measurements, metadata, pid),
    do: send(pid, {:sim_telemetry, event, measurements, metadata})

  defp drain_events(acc) do
    receive do
      {:sim_telemetry, event, _meas, meta} ->
        drain_events([
          %{
            "event" => Enum.map(event, &Atom.to_string/1),
            "arguments" => render(Map.get(meta, :arguments))
          }
          | acc
        ])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp run_wakeup(params) do
    offset = int(params["offset_ms"])
    advance = int(params["advance_ms"])
    t0 = ~U[2030-01-01 00:00:00Z]
    agent = Clock.use_test_clock(t0)

    try do
      at = Clock.add(t0, offset)
      args = [Argument.from_value(:wake_at, at)]

      with {:ok, first} <- run_step(:local, :scheduling_wakeup, [name: :sim_wake], args),
           _ <- Clock.advance(advance),
           {:ok, second} <- run_step(:local, :scheduling_wakeup, [name: :sim_wake], args) do
        {:ok,
         %{
           "before" => outcome_json(first),
           "after" => outcome_json(second),
           "now" => DateTime.to_iso8601(Clock.now()),
           "wake_at" => DateTime.to_iso8601(at)
         }}
      else
        {:error, err} -> {:refuse, Map.get(err, :reason, :error), err}
      end
    after
      Clock.reset()
      Agent.stop(agent)
    end
  end

  defp int(n) when is_integer(n) and n >= 0, do: n
  defp int(_), do: 0

  defp run_enriched(params) do
    workflow = params["workflow"] || "mirror-sim-enriched"
    fail? = params["fail"] == true

    if is_binary(workflow) and workflow =~ ~r/\A[A-Za-z0-9_-]{1,64}\z/ do
      b = Reactor.Builder
      obs = Subject.correspondence(workflow, :observe).reactor
      bld = Subject.correspondence(workflow, :build).reactor
      second = if fail?, do: FailStep, else: OkStep

      with {:ok, model} <-
             Model.new(
               name: workflow,
               goal: "close",
               tasks: [
                 [id: :observe, capability: "File.Read", authority: :observe],
                 [id: :build, capability: "File.Write", after: [:observe], authority: :construct]
               ]
             ),
           {:ok, r} <- b.add_step(b.new(), obs, OkStep, []),
           {:ok, r} <- b.add_step(r, bld, second, observed: {:result, obs}),
           {:ok, r} <- b.return(r, bld),
           {:ok, r} <- PlanReactor.enrich(r, model),
           {:ok, r} <- PlanReactor.add_middleware(r, [Observation]) do
        {:ok, collector} = Observation.Collector.start()

        try do
          res = Reactor.run(r, %{}, %{}, async?: false)
          events = Observation.Collector.events(collector)
          {:ok, enriched_body(model, res, events)}
        after
          Observation.Collector.stop(collector)
        end
      else
        {:error, err} -> {:refuse, "enrich_refused", err}
      end
    else
      {:refuse, "invalid_workflow", "workflow must match [A-Za-z0-9_-]{1,64}"}
    end
  end

  defp enriched_body(model, res, events) do
    subject = Subject.bind(model).id

    steps =
      for {[:ash_pplan, :observation, :step, phase], _, meta} <- events do
        %{
          "phase" => Atom.to_string(phase),
          "task" => meta.task,
          "subject_id" => meta.subject_id,
          "evidence_subject" => meta.evidence.subject_id,
          "activity" => meta.evidence.activity
        }
      end

    runs =
      for {[:ash_pplan, :observation, :run, phase], _, meta} <- events do
        %{
          "phase" => Atom.to_string(phase),
          "subject_id" => meta.subject_id,
          "status" => Atom.to_string(meta.receipt.status),
          "prov_activity" => String.contains?(meta.prov, "prov#Activity"),
          "outcome_digest" => render(meta.receipt.outcome_digest)
        }
      end

    outcome_json(res)
    |> Map.merge(%{
      "subject" => subject,
      "steps" => steps,
      "runs" => runs,
      "ledger_events" => length(Observation.ledger_events(%{}, subject))
    })
  end

  defp run_identity_missing do
    b = Reactor.Builder

    with {:ok, r} <- b.add_step(b.new(), :only, OkStep, []),
         {:ok, r} <- b.return(r, :only),
         {:ok, r} <- PlanReactor.add_middleware(r, [AshPPlan.Reactor.Middleware.Identity]) do
      {:ok, outcome_json(Reactor.run(r, %{}, %{}, async?: false))}
    else
      {:error, err} -> {:refuse, "build_failed", err}
    end
  end

  # ---------------------------------------------------------------- probes / handlers

  @doc "Command handler: echo the arguments."
  @spec echo(map()) :: {:ok, map()}
  def echo(arguments), do: {:ok, arguments}

  @doc "Command handler: always fails."
  @spec boom(map()) :: {:error, atom()}
  def boom(_arguments), do: {:error, :boom}

  @doc "Await probe: `{:ok, :up}` when `:ready` is true, else `:pending`."
  @spec probe(map()) :: {:ok, :up} | :pending
  def probe(%{ready: true}), do: {:ok, :up}
  def probe(_arguments), do: :pending

  # ---------------------------------------------------------------- reactor plumbing

  defp resolve(adapter, op, op_opts) do
    realization = %AshPPlan.Realization{
      capability: "mirror_sim",
      provider: "mirror_sim",
      binding: %{adapter: adapter, op: op},
      options: op_opts
    }

    PlanReactor.step_for(realization)
  end

  # Resolve + build + run a one-step reactor. {:ok, reactor_result} | {:error, map}.
  defp run_step(adapter, op, op_opts, args) do
    b = Reactor.Builder

    with {:ok, {mod, kw}} <- resolve(adapter, op, op_opts),
         {:ok, r} <- b.add_step(b.new(), :only, {mod, kw}, args),
         {:ok, r} <- b.return(r, :only) do
      {:ok, Reactor.run(r, %{}, %{}, async?: false)}
    else
      {:error, err} -> {:error, wrap_error(err)}
    end
  end

  defp single(adapter, op, op_opts, args) do
    case run_step(adapter, op, op_opts, args) do
      {:ok, res} -> {:ok, outcome_json(res)}
      {:error, err} -> {:refuse, Map.get(err, :reason, :error), err}
    end
  end

  defp wrap_error(%{reason: _} = err) when not is_struct(err), do: err
  defp wrap_error(other), do: %{reason: :build_failed, error: other}

  defp outcome_json(res) do
    base = %{"state" => Atom.to_string(ReactorOutcome.state(res))}

    case res do
      {:ok, value} -> Map.put(base, "value", render(value))
      {:error, err} -> Map.put(base, "reason", render(err))
      _ -> base
    end
  end

  defp safe(conn, fun) do
    case fun.() do
      {:ok, map} -> Json.send_json(conn, 200, map)
      {:refuse, term, reason} -> Json.refuse(conn, term, reason)
    end
  rescue
    e -> Json.refuse(conn, "internal_refusal", Exception.message(e))
  catch
    kind, value -> Json.refuse(conn, "internal_#{kind}", value)
  end

  # JSON-safe rendering of arbitrary terms.
  defp render(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp render(%_{} = struct), do: inspect(struct, limit: 200, printable_limit: 1000)

  defp render(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {render_key(k), render(v)} end)

  defp render(list) when is_list(list), do: Enum.map(list, &render/1)
  defp render(tuple) when is_tuple(tuple), do: inspect(tuple, limit: 50, printable_limit: 500)
  defp render(nil), do: nil
  defp render(bool) when is_boolean(bool), do: bool
  defp render(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp render(num) when is_number(num), do: num

  defp render(bin) when is_binary(bin),
    do: if(String.valid?(bin), do: bin, else: inspect(bin, limit: 50))

  defp render(other), do: inspect(other, limit: 50)

  defp render_key(k) when is_binary(k), do: k
  defp render_key(k) when is_atom(k) or is_number(k), do: to_string(k)
  defp render_key(k), do: inspect(k)
end
