defmodule AshPPlan.MirrorSim.Fond do
  @moduledoc """
  Mirror-sim route handlers for the FOND area (`AshPPlan.FOND`, `AshPPlan.HTN` and
  `AshPPlan.FOND.*` except the `TLA` family).

  Mounted by the mirror router at `/fond/*` (the router strips the `/fond` prefix, so
  this plug dispatches on `conn.path_info`). Every route is `POST` with a JSON body and
  drives the REAL library function; there are no doubles. The one hand-written function
  is the independent checker passed to `AshPPlan.FOND.Differential.check/5`: a real TLC
  run is infeasible in-process, so `/differential` takes the checker verdict from the
  request (or, when omitted, derives it from the native validator).

  ## Wire conventions

    * States, actions and provider ids are JSON strings. FOND state/action strings are
      mapped to existing atoms (`String.to_existing_atom/1`, falling back to the string
      itself if unknown) so the library sees the same terms the direct-call courts use;
      HTN facts/names stay strings.
    * Results are encoded by `enc/1`: atoms become strings, tuples become lists, `MapSet`s
      become sorted lists, structs become maps. `normalize/1` is `enc/1` followed by a
      JSON round trip and is what parity courts compare against.
    * Success is `200 {"ok": enc(result)}` (or `{"value": ...}` for non-tagged returns).
      Refusal is `422 {"refused":true,"broken_term":...,"reason":...,"detail": enc(error)}`.
      Malformed input is a typed 422 (`bad_input`), never a 500.
  """

  @behaviour Plug

  alias AshPPlan.FOND

  alias AshPPlan.FOND.{
    Corpus,
    Counterexample,
    Differential,
    PolicySupervisor,
    PolicySwitch,
    Projection,
    ProviderRegistry,
    Recovery,
    Replay,
    Subject,
    SupervisionSession,
    Synthesis,
    Trace
  }

  alias AshPPlan.HTN
  alias AshPPlan.MirrorSim.Json

  @default_corpus_count 5

  @doc "Surface inventory for the router's `GET /surfaces`."
  @spec surfaces() :: [map()]
  def surfaces do
    [
      {FOND, :new, 2, "domain"},
      {FOND, :check, 1, "check"},
      {FOND, :actions, 2, "actions"},
      {FOND, :outcomes, 3, "outcomes"},
      {FOND, :validate_policy, 4, "validate"},
      {FOND, :to_tla, 5, "to_tla"},
      {Synthesis, :synthesize, 3, "synthesize"},
      {Synthesis, :solvable_states, 2, "solvable_states"},
      {PolicySwitch, :select, 3, "select"},
      {PolicySupervisor, :start, 4, "supervisor/run"},
      {PolicySupervisor, :intent, 1, "supervisor/run"},
      {PolicySupervisor, :observe, 3, "supervisor/run"},
      {PolicySupervisor, :horizon_exceeded?, 1, "supervisor/run"},
      {PolicySupervisor, :replace_domain, 2, "supervisor/replace_domain"},
      {SupervisionSession, :start, 3, "session/run"},
      {SupervisionSession, :intent, 1, "session/run"},
      {SupervisionSession, :observe_outcome, 3, "session/run"},
      {SupervisionSession, :observe_provider_health, 4, "session/run"},
      {SupervisionSession, :replace_registry, 2, "session/run"},
      {SupervisionSession, :rebind, 1, "session/run"},
      {ProviderRegistry, :new, 1, "registry/run"},
      {ProviderRegistry, :put, 2, "registry/run"},
      {ProviderRegistry, :remove, 2, "registry/run"},
      {ProviderRegistry, :observe_health, 4, "registry/run"},
      {ProviderRegistry, :select, 2, "registry/run"},
      {Differential, :check, 5, "differential"},
      {Replay, :build, 5, "replay/build"},
      {Replay, :fingerprint, 1, "replay/fingerprint"},
      {Replay, :bind_fingerprint, 1, "replay/build"},
      {Replay, :hashable?, 1, "replay/hashable"},
      {Subject, :bind, 4, "subject/bind"},
      {Subject, :same?, 2, "subject/same"},
      {Trace, :edges, 2, "trace/edges"},
      {Trace, :shortest_goal_path, 3, "trace/shortest_goal_path"},
      {Projection, :portable, 4, "projection/portable"},
      {Counterexample, :from_validator, 2, "counterexample/from_validator"},
      {Counterexample, :from_checker, 2, "counterexample/from_checker"},
      {Counterexample, :classify, 1, "counterexample/classify"},
      {Recovery, :route, 1, "recovery/route"},
      {Corpus, :seeded, 2, "corpus/seeded"},
      {AshPPlan.Test.FONDCorpus, :cases, 0, "corpus/fixtures"},
      {AshPPlan.Test.FONDCorpus, :random, 2, "corpus/random"},
      {HTN, :new, 3, "htn/decompose"},
      {HTN, :decompose, 4, "htn/decompose"},
      {HTN, :plan, 4, "htn/plan"},
      {HTN, :strips_plan, 4, "htn/strips_plan"},
      {HTN, :applicable?, 2, "htn/applicable"},
      {HTN, :apply_action, 2, "htn/apply_action"}
    ]
    |> Enum.map(fn {mod, fun, arity, route} ->
      %{module: mod, fun: fun, arity: arity, route: "/fond/" <> route}
    end)
  end

  # ---------------------------------------------------------------------------
  # Encoding (also used by parity courts)
  # ---------------------------------------------------------------------------

  @doc "Encodes an Elixir term into JSON-encodable data (see moduledoc)."
  @spec enc(term()) :: term()
  def enc(nil), do: nil
  def enc(v) when is_boolean(v) or is_number(v), do: v
  def enc(v) when is_atom(v), do: Atom.to_string(v)
  def enc(v) when is_binary(v), do: if(String.valid?(v), do: v, else: Base.encode64(v))
  def enc(%MapSet{} = set), do: set |> Enum.map(&enc/1) |> Enum.sort()
  def enc(%_{} = struct), do: struct |> Map.from_struct() |> enc()
  def enc(map) when is_map(map), do: Map.new(map, fn {k, v} -> {enc_key(k), enc(v)} end)
  def enc(list) when is_list(list), do: Enum.map(list, &enc/1)
  def enc(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> Enum.map(&enc/1)
  def enc(other), do: inspect(other)

  defp enc_key(k) when is_binary(k), do: k
  defp enc_key(k) when is_atom(k), do: Atom.to_string(k)
  defp enc_key(k), do: inspect(k)

  @doc "`enc/1` followed by a JSON round trip: exactly what a wire client decodes."
  @spec normalize(term()) :: term()
  def normalize(term), do: term |> enc() |> Jason.encode!() |> Jason.decode!()

  # ---------------------------------------------------------------------------
  # Plug
  # ---------------------------------------------------------------------------

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "POST"} = conn, _opts),
    do: route(conn.path_info, conn, params(conn))

  def call(conn, _opts), do: Json.refuse(conn, "method_not_allowed", "POST only", 405)

  defp params(%Plug.Conn{body_params: %Plug.Conn.Unfetched{}}), do: %{}
  defp params(%Plug.Conn{body_params: %{} = p}), do: p
  defp params(_conn), do: %{}

  # --- FOND core -------------------------------------------------------------

  defp route(["domain"], conn, p), do: domain_route(conn, p, fn d, _ -> {:ok, d} end)

  defp route(["check"], conn, p) do
    domain_route(conn, p, fn d, _ ->
      case FOND.check(d) do
        :ok -> {:ok, :ok}
        {:error, _} = err -> err
      end
    end)
  end

  defp route(["actions"], conn, p),
    do: domain_route(conn, p, fn d, p -> {:value, FOND.actions(d, dec_state(p["state"]))} end)

  defp route(["outcomes"], conn, p) do
    domain_route(conn, p, fn d, p ->
      {:value, FOND.outcomes(d, dec_state(p["state"]), dec_state(p["action"]))}
    end)
  end

  defp route(["validate"], conn, p),
    do:
      domain_route(conn, p, fn d, p -> FOND.validate_policy(d, pol(p), init_state(p), mode(p)) end)

  defp route(["to_tla"], conn, p),
    do: domain_route(conn, p, fn d, p -> FOND.to_tla(d, pol(p), init_state(p), mode(p)) end)

  defp route(["synthesize"], conn, p),
    do: domain_route(conn, p, fn d, p -> Synthesis.synthesize(d, init_state(p), mode(p)) end)

  defp route(["solvable_states"], conn, p),
    do: domain_route(conn, p, fn d, p -> Synthesis.solvable_states(d, mode(p)) end)

  defp route(["select"], conn, p),
    do:
      domain_route(conn, p, fn d, p -> PolicySwitch.select(d, init_state(p), select_opts(p)) end)

  # --- supervisor / session / registry ---------------------------------------

  defp route(["supervisor", "run"], conn, p),
    do: domain_route(conn, p, fn d, p -> run_supervisor(d, p) end)

  defp route(["supervisor", "replace_domain"], conn, p),
    do: domain_route(conn, p, fn d, p -> run_replace(d, p) end)

  defp route(["session", "run"], conn, p),
    do: domain_route(conn, p, fn d, p -> run_session(d, p) end)

  defp route(["registry", "run"], conn, p), do: plain_route(conn, fn -> run_registry(p) end)

  # --- differential / replay / subject / projection --------------------------

  defp route(["differential"], conn, p) do
    domain_route(conn, p, fn d, p ->
      policy = pol(p)
      initial = init_state(p)
      mode = mode(p)

      checker =
        case p["checker"] do
          nil ->
            fn _rendered -> native_checker(d, policy, initial, mode) end

          given ->
            fn _rendered -> dec_error(given) end
        end

      Differential.check(d, policy, initial, mode, checker)
    end)
  end

  defp route(["replay", "build"], conn, p) do
    domain_route(conn, p, fn d, p ->
      opts = if Map.has_key?(p, "seed"), do: [seed: p["seed"]], else: []

      bind? = p["bind"] == true

      case Replay.build(d, pol(p), init_state(p), mode(p), opts) do
        {:ok, bundle} when bind? -> {:ok, Replay.bind_fingerprint(bundle)}
        other -> other
      end
    end)
  end

  defp route(["replay", "fingerprint"], conn, p),
    do: plain_route(conn, fn -> {:value, Replay.fingerprint(p["bundle"])} end)

  defp route(["replay", "hashable"], conn, p),
    do: plain_route(conn, fn -> {:value, Replay.hashable?(p["term"])} end)

  defp route(["subject", "bind"], conn, p),
    do:
      domain_route(conn, p, fn d, p -> {:ok, Subject.bind(d, pol(p), init_state(p), mode(p))} end)

  defp route(["subject", "same"], conn, p) do
    plain_route(conn, fn ->
      with {:ok, a} <- subject_of(p["a"]),
           {:ok, b} <- subject_of(p["b"]) do
        {:value, Subject.same?(a, b)}
      end
    end)
  end

  defp route(["trace", "edges"], conn, p),
    do: domain_route(conn, p, fn d, p -> {:value, Trace.edges(d, pol(p))} end)

  defp route(["trace", "shortest_goal_path"], conn, p),
    do: domain_route(conn, p, fn d, p -> Trace.shortest_goal_path(d, pol(p), init_state(p)) end)

  defp route(["projection", "portable"], conn, p),
    do:
      domain_route(conn, p, fn d, p ->
        {:ok, Projection.portable(d, pol(p), init_state(p), mode(p))}
      end)

  # --- counterexample / recovery ----------------------------------------------

  defp route(["counterexample", "from_validator"], conn, p) do
    plain_route(conn, fn ->
      with {:ok, subject} <- subject_of(p["subject"]) do
        {:value, Counterexample.from_validator(subject, dec_error(p["error"]))}
      end
    end)
  end

  defp route(["counterexample", "from_checker"], conn, p) do
    plain_route(conn, fn ->
      with {:ok, subject} <- subject_of(p["subject"]) do
        {:value, Counterexample.from_checker(subject, dec_error(p["result"]))}
      end
    end)
  end

  defp route(["counterexample", "classify"], conn, p),
    do: plain_route(conn, fn -> {:value, Counterexample.classify(dec_atomish(p["reason"]))} end)

  defp route(["recovery", "route"], conn, p),
    do: plain_route(conn, fn -> {:value, Recovery.route(recovery_input(p))} end)

  # --- corpus ----------------------------------------------------------------

  defp route(["corpus", "seeded"], conn, p) do
    plain_route(conn, fn -> {:value, seeded(p)} end)
  end

  defp route(["corpus", "verdicts"], conn, p) do
    plain_route(conn, fn ->
      verdicts =
        Enum.map(seeded(p), fn c ->
          %{id: c.id, verdicts: verdicts({c.transitions, c.goals, c.policy, c.initial})}
        end)

      {:value, verdicts}
    end)
  end

  defp route(["corpus", "random"], conn, p) do
    plain_route(conn, fn ->
      count = Map.get(p, "count", @default_corpus_count)

      cases =
        count
        |> AshPPlan.Test.FONDCorpus.random(random_seed(p))
        |> Enum.with_index()
        |> Enum.map(fn {{t, g, pol, i}, idx} ->
          %{index: idx, verdicts: verdicts({t, g, pol, i})}
        end)

      {:value, cases}
    end)
  end

  defp route(["corpus", "fixtures"], conn, _p) do
    plain_route(conn, fn ->
      cases =
        Enum.map(AshPPlan.Test.FONDCorpus.cases(), fn {name, {t, g, pol, i, expected}} ->
          v = verdicts({t, g, pol, i})

          %{
            name: name,
            expected: expected,
            actual: v.validate
          }
        end)

      {:value, cases}
    end)
  end

  # --- HTN -------------------------------------------------------------------

  defp route(["htn", "strips_plan"], conn, p) do
    plain_route(conn, fn ->
      HTN.strips_plan(
        MapSet.new(p["initial"] || []),
        MapSet.new(p["goal"] || []),
        p["actions"] || [],
        htn_opts(p)
      )
    end)
  end

  defp route(["htn", "decompose"], conn, p) do
    plain_route(conn, fn ->
      domain = HTN.new(p["actions"] || [], p["methods"] || [], p["metadata"] || %{})
      HTN.decompose(domain, p["tasks"] || [], p["initial"] || [], htn_opts(p))
    end)
  end

  defp route(["htn", "plan"], conn, p) do
    plain_route(conn, fn ->
      domain = HTN.new(p["actions"] || [], p["methods"] || [], p["metadata"] || %{})

      opts =
        case Map.fetch(p, "goal_state") do
          {:ok, goal} -> [goal_state: goal]
          :error -> []
        end

      HTN.plan(domain, p["tasks"] || [], p["initial"] || [], [mode: :htn] ++ opts ++ htn_opts(p))
    end)
  end

  defp route(["htn", "applicable"], conn, p) do
    plain_route(conn, fn ->
      {:value, HTN.applicable?(MapSet.new(p["state"] || []), HTN.Action.new(p["action"]))}
    end)
  end

  defp route(["htn", "apply_action"], conn, p) do
    plain_route(conn, fn ->
      {:ok, HTN.apply_action(MapSet.new(p["state"] || []), HTN.Action.new(p["action"]))}
    end)
  end

  defp route(_path, conn, _p),
    do: Json.refuse(conn, "unknown_route", "no fond route #{conn.request_path}", 404)

  # ---------------------------------------------------------------------------
  # Reply plumbing
  # ---------------------------------------------------------------------------

  defp domain_route(conn, p, fun) do
    result =
      safe(fn ->
        case build_domain(p) do
          {:ok, domain} -> fun.(domain, p)
          {:error, _} = err -> err
        end
      end)

    reply(conn, result)
  end

  defp plain_route(conn, fun), do: reply(conn, safe(fun))

  defp reply(conn, {:ok, v}), do: Json.send_json(conn, 200, %{"ok" => enc(v)})
  defp reply(conn, {:value, v}), do: Json.send_json(conn, 200, %{"value" => enc(v)})
  defp reply(conn, {:error, e}), do: Json.send_json(conn, 422, refusal_body(e))

  defp refusal_body(e) do
    broken_term(e)
    |> Json.refusal(inspect(e, limit: 50))
    |> Map.put("detail", enc(e))
  end

  defp broken_term(%{reason: r}) when is_atom(r) and not is_nil(r), do: Atom.to_string(r)
  defp broken_term(e) when is_atom(e) and not is_nil(e), do: Atom.to_string(e)

  defp broken_term(t) when is_tuple(t) and tuple_size(t) > 0 and is_atom(elem(t, 0)),
    do: Atom.to_string(elem(t, 0))

  defp broken_term(_), do: "error"

  defp safe(fun) do
    case fun.() do
      {tag, _} = result when tag in [:ok, :error, :value] ->
        result

      # three-tuples such as select/2 never reach here; library `{:error, _}` is two-tuple
      other ->
        {:value, other}
    end
  rescue
    e -> {:error, %{reason: :bad_input, exception: Exception.message(e)}}
  catch
    kind, reason ->
      {:error, %{reason: :bad_input, exception: "#{kind}: #{inspect(reason, limit: 10)}"}}
  end

  # ---------------------------------------------------------------------------
  # Decoding
  # ---------------------------------------------------------------------------

  defp build_domain(p) do
    transitions = dec_transitions(p["transitions"])
    goals = dec_goals(p["goals"])

    case p["raw_states"] do
      nil ->
        FOND.new(transitions, goals)

      states when is_list(states) ->
        {:ok,
         %FOND{
           states: states |> Enum.map(&dec_state/1) |> MapSet.new(),
           goals: MapSet.new(goals),
           transitions: transitions
         }}

      _ ->
        {:error, %{reason: :invalid_raw_states}}
    end
  end

  defp subject_of(%{} = sub) do
    with {:ok, d} <- build_domain(sub) do
      {:ok, Subject.bind(d, pol(sub), init_state(sub), mode(sub))}
    end
  end

  defp subject_of(other), do: {:error, %{reason: :invalid_subject, subject: other}}

  @known_atomish %{
    "not_strong" => :not_strong,
    "not_strong_cyclic" => :not_strong_cyclic,
    "liveness" => :liveness,
    "missing_policy_action" => :missing_policy_action,
    "unavailable_policy_action" => :unavailable_policy_action,
    "deadlock" => :deadlock,
    "unknown_initial_state" => :unknown_initial_state,
    "invalid_policy_request" => :invalid_policy_request,
    "something_else" => :something_else,
    "admitted" => :admitted,
    "refused" => :refused
  }

  @error_keys %{
    "reason" => :reason,
    "kind" => :kind,
    "verdict" => :verdict,
    "witness" => :witness,
    "state" => :state,
    "outcome" => :outcome,
    "action" => :action,
    "mode" => :mode,
    "detail" => :detail,
    "horizon" => :horizon
  }

  @htn_opt_keys %{"max_depth" => :max_depth, "max_steps" => :max_steps}

  defp dec_existing_atom(v) do
    String.to_existing_atom(v)
  rescue
    ArgumentError -> v
  end

  defp dec_state(v) when is_binary(v), do: dec_existing_atom(v)
  defp dec_state(v), do: v

  defp dec_atomish(v) when is_binary(v) do
    case Map.fetch(@known_atomish, v) do
      {:ok, atom} -> atom
      :error -> dec_existing_atom(v)
    end
  end

  defp dec_atomish(v), do: v

  defp dec_transitions(m) when is_map(m),
    do: Map.new(m, fn {s, acts} -> {dec_state(s), dec_actions(acts)} end)

  defp dec_transitions(other), do: other

  defp dec_actions(a) when is_map(a),
    do: Map.new(a, fn {act, outs} -> {dec_state(act), dec_outs(outs)} end)

  defp dec_actions(other), do: other

  defp dec_outs(l) when is_list(l), do: Enum.map(l, &dec_state/1)
  defp dec_outs(other), do: other

  defp dec_goals(nil), do: []
  defp dec_goals(l) when is_list(l), do: Enum.map(l, &dec_state/1)
  defp dec_goals(other), do: other

  defp dec_policy(nil), do: %{}
  defp dec_policy(m) when is_map(m), do: Map.new(m, fn {k, v} -> {dec_state(k), dec_state(v)} end)
  defp dec_policy(other), do: other

  defp dec_mode(nil), do: :strong_cyclic
  defp dec_mode("strong"), do: :strong
  defp dec_mode("strong_cyclic"), do: :strong_cyclic
  defp dec_mode(other), do: other

  defp pol(p), do: dec_policy(p["policy"])
  defp init_state(p), do: dec_state(p["initial"])
  defp mode(p), do: dec_mode(p["mode"])

  @atom_valued ~w(reason kind verdict)

  defp dec_error(m) when is_map(m) do
    Map.new(m, fn {k, v} ->
      key = Map.get(@error_keys, k) || dec_existing_atom(k)
      val = if k in @atom_valued and is_binary(v), do: dec_atomish(v), else: v
      {key, val}
    end)
  end

  defp dec_error(other), do: other

  defp select_opts(p) do
    opts = if Map.has_key?(p, "horizon"), do: [horizon: p["horizon"]], else: []

    if Map.has_key?(p, "modes") do
      modes =
        case p["modes"] do
          l when is_list(l) -> Enum.map(l, &dec_mode/1)
          other -> other
        end

      [modes: modes] ++ opts
    else
      opts
    end
  end

  defp horizon_opts(p), do: if(Map.has_key?(p, "horizon"), do: [horizon: p["horizon"]], else: [])

  defp htn_opts(p) do
    for {key, atom} <- @htn_opt_keys, Map.has_key?(p, key) do
      {atom, p[key]}
    end
  end

  defp native_checker(d, policy, initial, mode) do
    case FOND.validate_policy(d, policy, initial, mode) do
      {:ok, _} -> %{verdict: :admitted}
      {:error, %{reason: reason}} -> %{verdict: :refused, kind: reason}
      {:error, _} -> %{verdict: :refused}
    end
  end

  defp recovery_input(%{"shape" => shape} = p) do
    case shape do
      "unsolvable" ->
        {:error, {:unsolvable, dec_mode(p["mode"]), Enum.map(p["witness"] || [], &dec_state/1)}}

      "horizon_exceeded" ->
        {:error, {:horizon_exceeded, p["horizon"], p["witness"]}}

      "missing_policy_action" ->
        {:error, {:missing_policy_action, dec_state(p["state"])}}

      "unadmitted_outcome" ->
        {:error, {:unadmitted_outcome, dec_state(p["state"]), dec_state(p["outcome"])}}

      "validator_error" ->
        {:error, dec_error(p["error"])}

      "bare_map" ->
        dec_error(p["error"])

      _ ->
        p["error"]
    end
  end

  defp recovery_input(p), do: p["error"]

  # ---------------------------------------------------------------------------
  # Supervisor
  # ---------------------------------------------------------------------------

  defp run_supervisor(d, p) do
    with {:ok, sup} <- PolicySupervisor.start(d, init_state(p), mode(p), horizon_opts(p)) do
      drive(sup, List.wrap(p["outcomes"]), [])
    end
  end

  defp drive(sup, [], steps) do
    {:ok,
     %{
       steps: Enum.reverse(steps),
       final_intent: PolicySupervisor.intent(sup),
       horizon_exceeded: PolicySupervisor.horizon_exceeded?(sup),
       supervisor: sup
     }}
  end

  defp drive(sup, [entry | rest], steps) do
    {outcome, epoch} = decode_entry(entry, sup.epoch)
    intent = PolicySupervisor.intent(sup)
    step = %{intent: intent, outcome: outcome}

    case PolicySupervisor.observe(sup, epoch, outcome) do
      {:ok, next} ->
        drive(next, rest, [step | steps])

      {:error, err} ->
        {:error,
         %{
           reason: error_tag(err),
           error: err,
           steps: Enum.reverse([step | steps]),
           supervisor: sup
         }}
    end
  end

  defp decode_entry(%{"outcome" => o} = m, current),
    do: {dec_state(o), Map.get(m, "epoch", current)}

  defp decode_entry(o, current), do: {dec_state(o), current}

  defp run_replace(d, p) do
    with {:ok, sup} <- PolicySupervisor.start(d, init_state(p), mode(p), horizon_opts(p)),
         {:ok, new_domain} <-
           FOND.new(
             dec_transitions(p["new_transitions"]),
             dec_goals(p["new_goals"] || p["goals"])
           ) do
      times = Map.get(p, "times", 1)
      replace_n(sup, new_domain, times)
    end
  end

  defp replace_n(sup, _domain, 0), do: {:ok, sup}

  defp replace_n(sup, domain, n) when is_integer(n) and n > 0 do
    case PolicySupervisor.replace_domain(sup, domain) do
      {:ok, next} -> replace_n(next, domain, n - 1)
      {:error, _} = err -> err
    end
  end

  defp error_tag(err) when is_tuple(err) and tuple_size(err) > 0 and is_atom(elem(err, 0)),
    do: elem(err, 0)

  # ---------------------------------------------------------------------------
  # Session
  # ---------------------------------------------------------------------------

  defp run_session(d, p) do
    with {:ok, sup} <- PolicySupervisor.start(d, init_state(p), mode(p), horizon_opts(p)),
         registry = ProviderRegistry.new(dec_providers(p["providers"])),
         {:ok, session} <- SupervisionSession.start(sup, registry, List.wrap(p["requirements"])) do
      session_drive(session, List.wrap(p["events"]), [])
    end
  end

  defp session_drive(session, [], results),
    do: {:ok, %{events: Enum.reverse(results), session: session}}

  defp session_drive(session, [event | rest], results) do
    result = safe_event(fn -> session_event(session, event) end)

    next =
      case result do
        {:ok, %SupervisionSession{} = s} -> s
        _ -> session
      end

    session_drive(next, rest, [result | results])
  end

  defp session_event(session, %{"kind" => "intent"}), do: SupervisionSession.intent(session)
  defp session_event(session, %{"kind" => "rebind"}), do: SupervisionSession.rebind(session)

  defp session_event(session, %{"kind" => "outcome"} = ev) do
    SupervisionSession.observe_outcome(
      session,
      Map.get(ev, "epoch", session.policy.epoch),
      dec_state(ev["outcome"])
    )
  end

  defp session_event(session, %{"kind" => "health"} = ev) do
    SupervisionSession.observe_provider_health(
      session,
      Map.get(ev, "generation", session.provider_generation),
      ev["provider"],
      ev["healthy"]
    )
  end

  defp session_event(session, %{"kind" => "replace_registry"} = ev) do
    SupervisionSession.replace_registry(
      session,
      ProviderRegistry.new(dec_providers(ev["providers"]))
    )
  end

  defp session_event(_session, ev), do: {:error, {:unknown_event, ev}}

  # ---------------------------------------------------------------------------
  # Registry
  # ---------------------------------------------------------------------------

  defp run_registry(p) do
    registry = ProviderRegistry.new(dec_providers(p["providers"]))
    registry_drive(registry, List.wrap(p["ops"]), [])
  end

  defp registry_drive(registry, [], results),
    do: {:ok, %{results: Enum.reverse(results), registry: registry}}

  defp registry_drive(registry, [op | rest], results) do
    result = safe_event(fn -> registry_op(registry, op) end)

    next =
      case result do
        {:ok, %ProviderRegistry{} = r} -> r
        _ -> registry
      end

    registry_drive(next, rest, [result | results])
  end

  defp registry_op(registry, %{"op" => "put", "provider" => provider}),
    do: ProviderRegistry.put(registry, dec_provider(provider))

  defp registry_op(registry, %{"op" => "remove", "id" => id}),
    do: ProviderRegistry.remove(registry, id)

  defp registry_op(registry, %{"op" => "observe_health"} = op) do
    ProviderRegistry.observe_health(
      registry,
      Map.get(op, "generation", registry.generation),
      op["id"],
      op["healthy"]
    )
  end

  defp registry_op(registry, %{"op" => "select"} = op),
    do: ProviderRegistry.select(registry, List.wrap(op["requirements"]))

  defp registry_op(_registry, op), do: {:error, {:unknown_op, op}}

  defp safe_event(fun) do
    fun.()
  rescue
    e -> {:error, %{reason: :bad_input, exception: Exception.message(e)}}
  catch
    kind, reason ->
      {:error, %{reason: :bad_input, exception: "#{kind}: #{inspect(reason, limit: 10)}"}}
  end

  defp dec_providers(nil), do: []
  defp dec_providers(l) when is_list(l), do: Enum.map(l, &dec_provider/1)
  defp dec_providers(other), do: other

  defp dec_provider(%{} = m) do
    [{"id", :id}, {"capabilities", :capabilities}, {"cost", :cost}, {"healthy", :healthy?}]
    |> Enum.reduce(%{}, fn {wire, key}, acc ->
      case Map.fetch(m, wire) do
        {:ok, v} -> Map.put(acc, key, v)
        :error -> acc
      end
    end)
  end

  defp dec_provider(other), do: other

  # ---------------------------------------------------------------------------
  # Corpus
  # ---------------------------------------------------------------------------

  defp seeded(p) do
    count = Map.get(p, "count", @default_corpus_count)

    case p["seed"] do
      [a, b, c] -> Corpus.seeded(count, {a, b, c})
      _ -> Corpus.seeded(count)
    end
  end

  defp random_seed(p) do
    case p["seed"] do
      [a, b, c] -> {a, b, c}
      _ -> {1, 2, 3}
    end
  end

  defp verdicts({transitions, goals, policy, initial}) do
    case FOND.new(transitions, goals) do
      {:ok, d} ->
        %{
          validate: %{
            strong: validate_verdict(d, policy, initial, :strong),
            strong_cyclic: validate_verdict(d, policy, initial, :strong_cyclic)
          },
          synthesize: %{
            strong: synth_verdict(d, initial, :strong),
            strong_cyclic: synth_verdict(d, initial, :strong_cyclic)
          }
        }

      {:error, e} ->
        %{invalid_domain: e}
    end
  end

  defp validate_verdict(d, policy, initial, mode) do
    case FOND.validate_policy(d, policy, initial, mode) do
      {:ok, _} -> :admitted
      {:error, _} -> :refused
    end
  end

  defp synth_verdict(d, initial, mode) do
    case Synthesis.synthesize(d, initial, mode) do
      {:ok, policy} ->
        %{
          verdict: :admitted,
          validates: match?({:ok, _}, FOND.validate_policy(d, policy, initial, mode))
        }

      {:error, e} ->
        %{verdict: :refused, error: error_tag(e)}
    end
  end
end

defmodule AshPPlan.MirrorSim.MutantsCore do
  @moduledoc """
  Mutant catalog A (core): compiler, standing, execution_receipt, obligation, digest.

  Pure data consumed by the mutation engine. Each entry is
  `%{id, file, anchor, replacement, court, expected_kill}` where `file` and `court`
  are repo-root-relative paths, `anchor` occurs exactly once in `file` (verified by
  `test/mirror_sim/mutants_core_test.exs` against the on-disk source), and
  `expected_kill` is `:killed` (court asserts the mutated behavior directly) or
  `:probable` (court exercises the path; kill not proven until run).
  """

  @compiler "lib/ash_pplan/compiler.ex"
  @standing "lib/ash_pplan/standing.ex"
  @receipt "lib/ash_pplan/execution_receipt.ex"
  @obligation "lib/ash_pplan/obligation.ex"
  @digest "lib/ash_pplan/digest.ex"

  @c_refusal "test/compiler_refusal_test.exs"
  @c_sem_court "test/courts/semantic_compiler_court_test.exs"
  @c_hard "test/hardening/compiler_hardening_test.exs"
  @c_exec "test/semantic_execution_test.exs"
  @c_standing "test/standing_test.exs"
  @c_receipt "test/execution_receipt_test.exs"
  @c_kill_compiler "test/mirror_sim/kill_compiler_test.exs"
  @c_kill_standing "test/mirror_sim/kill_standing_test.exs"

  @doc "The mutant catalog (list of specs)."
  @spec catalog() :: [map()]
  def catalog do
    compiler() ++ standing() ++ receipt() ++ obligation() ++ digest()
  end

  @doc "Distinct source files mutated by this catalog."
  def files, do: catalog() |> Enum.map(& &1.file) |> Enum.uniq()

  defp m(id, file, anchor, replacement, court, expected) do
    %{
      id: id,
      file: file,
      anchor: anchor,
      replacement: replacement,
      court: court,
      expected_kill: expected
    }
  end

  defp compiler do
    [
      m(
        "CMP-01-empty-plan-admitted",
        @compiler,
        ~S'defp validate_steps([]), do: {:error, error(:empty_plan, %{})}',
        ~S'defp validate_steps([]), do: :ok',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-02-duplicates-admitted",
        @compiler,
        ~S'if duplicates == [] do',
        ~S'if true do',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-03-dangling-admitted",
        @compiler,
        ~S'not MapSet.member?(known, predecessor),',
        ~S'false,',
        @c_hard,
        :probable
      ),
      m(
        "CMP-04-missing-handlers-admitted",
        @compiler,
        ~S'{:error, error(:missing_handlers, %{steps: missing})}',
        ~S':ok',
        @c_sem_court,
        :probable
      ),
      m(
        "CMP-05-handler-behaviour-unchecked",
        @compiler,
        ~S'Code.ensure_loaded?(module) and Spark.implements_behaviour?(module, Reactor.Step)',
        ~S'Code.ensure_loaded?(module)',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-06-handler-options-unchecked",
        @compiler,
        ~S'proper_list?(options) and Keyword.keyword?(options) and valid_handler?(module)',
        ~S'valid_handler?(module)',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-07-root-indegree-off",
        @compiler,
        ~S'fn {_iri, degree} -> degree == 0 end',
        ~S'fn {_iri, degree} -> degree <= 1 end',
        @c_sem_court,
        :probable
      ),
      m(
        "CMP-08-cycle-check-bypassed",
        @compiler,
        ~S'if length(order) == length(steps) do',
        ~S'if true do',
        @c_sem_court,
        :probable
      ),
      m(
        "CMP-09-never-ready",
        @compiler,
        ~S'ready = if degree == 0, do: [dependent | ready], else: ready',
        ~S'ready = ready',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-10-indegree-counts-duplicates",
        @compiler,
        ~S'{step.iri, step.predecessors |> Enum.uniq() |> length()}',
        ~S'{step.iri, length(step.predecessors)}',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-11-predecessor-bound-off-by-one",
        @compiler,
        ~S'when length(predecessors) <= length(@predecessor_argument_names) do',
        ~S'when length(predecessors) < length(@predecessor_argument_names) do',
        @c_hard,
        :probable
      ),
      m(
        "CMP-12-predecessor-bound-zero",
        @compiler,
        ~S'when length(predecessors) <= length(@predecessor_argument_names) do',
        ~S'when length(predecessors) <= 0 do',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-13-terminal-bound-off-by-one",
        @compiler,
        ~S'terminals when length(terminals) <= length(@terminal_argument_names) ->',
        ~S'terminals when length(terminals) <= length(@terminal_argument_names) + 1 ->',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-14-context-dropped",
        @compiler,
        ~S'context: context,',
        ~S'context: %{},',
        @c_exec,
        :probable
      ),
      m(
        "CMP-15-predecessor-binding-value",
        @compiler,
        ~S'Argument.from_result(argument_name, predecessor)',
        ~S'Argument.from_value(argument_name, predecessor)',
        @c_exec,
        :probable
      ),
      m(
        "CMP-16-input-argument-dropped",
        @compiler,
        ~S'[{:input, {:input, :input}}] ++',
        ~S'[] ++',
        @c_exec,
        :probable
      ),
      m(
        "CMP-17-terminals-inverted",
        @compiler,
        ~S'|> Enum.reject(&MapSet.member?(depended_on, &1))',
        ~S'|> Enum.filter(&MapSet.member?(depended_on, &1))',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-18-powl-always-refused",
        @compiler,
        ~S'defp validate_powl(_plan), do: :ok',
        ~S'defp validate_powl(_plan), do: {:error, error(:invalid_plan_spec, %{})}',
        @c_refusal,
        :killed
      ),
      m(
        "CMP-19-unsupported-powl-shape-refused",
        @compiler,
        ~S'defp admit_powl({:error, %{reason: :unsupported_powl_shape}}, strict?: false), do: :ok',
        ~S'defp admit_powl({:error, %{reason: :unsupported_powl_shape}}, strict?: false), do: {:error, error(:unsupported_powl_shape, %{})}',
        @c_kill_compiler,
        :killed
      ),
      m(
        "CMP-20-empty-iri-admitted",
        @compiler,
        ~S'when is_binary(iri) and byte_size(iri) > 0 do',
        ~S'when is_binary(iri) do',
        @c_hard,
        :probable
      )
    ]
  end

  defp standing do
    [
      m(
        "STD-01-always-alive",
        @standing,
        ~S'if broken == [], do: :alive, else: {:lost, broken}',
        ~S':alive',
        @c_standing,
        :killed
      ),
      m(
        "STD-02-verdict-inverted",
        @standing,
        ~S'v != :ok, do: layer',
        ~S'v == :ok, do: layer',
        @c_standing,
        :killed
      ),
      m(
        "STD-03-execution-always-ok",
        @standing,
        ~S'do: if(observed == wanted, do: :ok, else: {:error, {observed, wanted}})',
        ~S'do: :ok',
        @c_standing,
        :killed
      ),
      m(
        "STD-04-consequence-misses-false",
        @standing,
        ~S'{name, _other}, acc -> [name | acc]',
        ~S'{_name, false}, acc -> acc',
        @c_standing,
        :killed
      ),
      m(
        "STD-05-provider-unchecked",
        @standing,
        ~S'provider != nil and provider != to_string(selected(selection, task))',
        ~S'false',
        @c_standing,
        :killed
      ),
      m(
        "STD-06-dependency-order-flipped",
        @standing,
        ~S'{:ok, p} -> p > Map.fetch!(position, task)',
        ~S'{:ok, p} -> p < Map.fetch!(position, task)',
        @c_standing,
        :killed
      ),
      m(
        "STD-07-missing-dependency-tolerated",
        @standing,
        ~S':error -> true',
        ~S':error -> false',
        @c_standing,
        :probable
      ),
      m(
        "STD-08-task-outside-model-inverted",
        @standing,
        ~S'&(not Map.has_key?(tasks, &1.attributes.task))',
        ~S'&(Map.has_key?(tasks, &1.attributes.task))',
        @c_standing,
        :killed
      ),
      m(
        "STD-09-fond-gate-inverted",
        @standing,
        ~S'gate.attributes.outcome not in admit and',
        ~S'gate.attributes.outcome in admit and',
        @c_standing,
        :probable
      ),
      m(
        "STD-10-events-unsorted",
        @standing,
        ~S'Enum.sort_by(events, & &1.attributes.seq)',
        ~S'events',
        @c_standing,
        :probable
      ),
      m(
        "STD-11-seal-always-alive",
        @standing,
        ~S'final = if result == :alive, do: "ALIVE", else: "REFUSED"',
        ~S'final = "ALIVE"',
        @c_standing,
        :probable
      ),
      m(
        "STD-12-empty-ledger-verifies",
        @standing,
        ~S'{Chain.head(chain), events != [] and Chain.verify(chain)}',
        ~S'{Chain.head(chain), Chain.verify(chain)}',
        @c_standing,
        :probable
      ),
      m(
        "STD-13-standing-field-always-alive",
        @standing,
        ~S'%{value: "ALIVE", derived_from: "ledger #{digest} at #{anchor}"}',
        ~S'%{value: "REFUSED(none)", derived_from: "ledger #{digest} at #{anchor}"}',
        @c_standing,
        :killed
      ),
      m(
        "STD-14-ceiling-do",
        @standing,
        ~S'Keyword.get(opts, :ceiling, "CONSTRUCT")',
        ~S'Keyword.get(opts, :ceiling, "DO")',
        @c_standing,
        :killed
      ),
      m(
        "STD-15-ocel-digest-unprefixed",
        @standing,
        "\"ni:///sha-512;\" <>\n                (:crypto.hash(:sha512, json) |> Base.url_encode64(padding: false))",
        ~S'(:crypto.hash(:sha512, json) |> Base.url_encode64(padding: false))',
        @c_kill_standing,
        :killed
      ),
      m(
        "STD-16-observed-rung-vacuous",
        @standing,
        ~S'OBSERVED: {events != [], "process_evidence events=#{length(events)}"},',
        ~S'OBSERVED: {true, "process_evidence events=#{length(events)}"},',
        @c_standing,
        :probable
      ),
      m(
        "STD-17-empty-observation-actuates",
        @standing,
        ~S'defp observed?(%{observation: o}), do: is_map(o) and map_size(o) > 0',
        ~S'defp observed?(%{observation: o}), do: is_map(o)',
        @c_standing,
        :probable
      ),
      m(
        "STD-18-validated-rung-vacuous",
        @standing,
        ~S'VALIDATED: {v.plan_correct == :ok, "plan_correct=ok"},',
        ~S'VALIDATED: {true, "plan_correct=ok"},',
        @c_standing,
        :killed
      )
    ]
  end

  defp receipt do
    [
      m(
        "RCP-01-failed-status-unknown",
        @receipt,
        ~S'defp status({:error, _reason}), do: :failed',
        ~S'defp status({:error, _reason}), do: :unknown',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-02-halted-status-failed",
        @receipt,
        ~S'defp status({:halted, _reactor}), do: :halted',
        ~S'defp status({:halted, _reactor}), do: :failed',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-03-stacktrace-kept",
        @receipt,
        ~S'|> Map.drop([:stacktrace])',
        ~S'|> Map.drop([])',
        @c_receipt,
        :probable
      ),
      m(
        "RCP-04-pid-not-canonical",
        @receipt,
        ~S'defp canonical(value, _seen) when is_pid(value), do: :"$pid"',
        ~S'defp canonical(value, _seen) when is_pid(value), do: value',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-05-reference-not-canonical",
        @receipt,
        ~S'defp canonical(value, _seen) when is_reference(value), do: :"$reference"',
        ~S'defp canonical(value, _seen) when is_reference(value), do: value',
        @c_receipt,
        :probable
      ),
      m(
        "RCP-06-sha-width-wrong",
        @receipt,
        ~S'Regex.match?(~r/\A[0-9a-f]{40}\z/, sha)',
        ~S'Regex.match?(~r/\A[0-9a-f]{64}\z/, sha)',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-07-blank-repo-admitted",
        @receipt,
        ~S'is_binary(receipt.repo) and String.trim(receipt.repo) != "" -> :ok',
        ~S'is_binary(receipt.repo) -> :ok',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-08-result-digest-constant",
        @receipt,
        ~S'{receipt_iri, @ap <> "resultDigest", {:literal, receipt.outcome_digest}},',
        ~S'{receipt_iri, @ap <> "resultDigest", {:literal, "constant"}},',
        @c_receipt,
        :probable
      ),
      m(
        "RCP-09-newline-unescaped",
        @receipt,
        ~S'defp escape_char(?\n), do: "\\n"',
        ~S'defp escape_char(?\n), do: "\n"',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-10-backslash-unescaped",
        @receipt,
        ~S'defp escape_char(?\\), do: "\\\\"',
        ~S'defp escape_char(?\\), do: "\\"',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-11-invalid-utf8-iri-admitted",
        @receipt,
        ~S'defp iri_byte_admitted?(byte, utf8?) when byte >= 0x80, do: utf8?',
        ~S'defp iri_byte_admitted?(byte, utf8?) when byte >= 0x80, do: true',
        @c_receipt,
        :probable
      ),
      m(
        "RCP-12-space-admitted-in-iri",
        @receipt,
        ~S'when byte <= 0x20 or byte == 0x7F, do: false',
        ~S'when byte < 0x20 or byte == 0x7F, do: false',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-13-persisted-steps-ignored",
        @receipt,
        ~S'Keyword.get(opts, :corresponds_to_steps) || receipt.corresponds_to_steps || []',
        ~S'Keyword.get(opts, :corresponds_to_steps) || []',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-14-binding-ignores-observed-outcome",
        @receipt,
        ~S'if raw_outcome == :__no_outcome__, do: outcome, else: raw_outcome',
        ~S'raw_outcome',
        @c_receipt,
        :killed
      ),
      m(
        "RCP-15-digest-version-bump",
        @receipt,
        ~S'@digest_version {:ash_pplan_receipt_digest, 2}',
        ~S'@digest_version {:ash_pplan_receipt_digest, 3}',
        @c_receipt,
        :probable
      )
    ]
  end

  defp obligation do
    [
      m(
        "OBL-01-id-prefix-truncated",
        @obligation,
        ~S'id = "obl-" <> binary_part(Base.encode16(raw, case: :lower), 0, 16)',
        ~S'id = "obl-" <> binary_part(Base.encode16(raw, case: :lower), 0, 8)',
        @c_kill_standing,
        :killed
      ),
      m(
        "OBL-02-digest-unprefixed",
        @obligation,
        ~S'digest: "ni:///sha-512;" <> digest,',
        ~S'digest: digest,',
        @c_kill_standing,
        :killed
      ),
      m(
        "OBL-03-verify-always-true",
        @obligation,
        ~S'actual_hash == expected_hash',
        ~S'true',
        @c_kill_standing,
        :killed
      ),
      m(
        "OBL-04-malformed-verifies",
        @obligation,
        ~S'def verify_digest(_), do: false',
        ~S'def verify_digest(_), do: true',
        @c_kill_standing,
        :killed
      )
    ]
  end

  defp digest do
    [
      m(
        "DIG-01-sha256-downgrade",
        @digest,
        ~S'def hash(input), do: :crypto.hash(:sha512, IO.iodata_to_binary(input))',
        ~S'def hash(input), do: :crypto.hash(:sha256, IO.iodata_to_binary(input))',
        @c_receipt,
        :probable
      ),
      m(
        "DIG-02-hex-uppercase",
        @digest,
        ~S'def hex(digest), do: Base.encode16(digest, case: :lower)',
        ~S'def hex(digest), do: Base.encode16(digest, case: :upper)',
        @c_receipt,
        :probable
      )
    ]
  end
end

defmodule AshPPlan.MirrorSim.MutantsMisc do
  @moduledoc """
  Mutant catalog E (misc side) as data: Action.Run, Capability / CapabilityPack,
  ManufactureTargets, Airbus Turtle ingest, Telemetry (event / emit / broadcaster / buffering
  emitter), ProcessEvidence (+ Ex4pm, Xaas) and the generated example providers.

  Each mutant is `%{id, file, anchor, replacement, court, equivalent}`:

    * `file`        path relative to the repo root (a file under `lib/`)
    * `anchor`      substring that occurs EXACTLY ONCE in `file`
    * `replacement` text substituted for `anchor`
    * `court`       existing test file that must fail on the mutated source
    * `equivalent`  nil, or a note that the mutant is expected to SURVIVE and why

  This module never writes `lib/`. `apply_mutant/2` is pure (binary in, binary out); callers
  mutate a scratch copy only.
  """

  @ar "lib/ash_pplan/action/run.ex"
  @ca "lib/ash_pplan/capability.ex"
  @cp "lib/ash_pplan/capability_pack.ex"
  @mt "lib/ash_pplan/manufacture_targets.ex"
  @tu "lib/ash_pplan/airbus/turtle.ex"
  @be "lib/ash_pplan/telemetry/emit/buffering_emitter.ex"
  @br "lib/ash_pplan/telemetry/broadcaster.ex"
  @te "lib/ash_pplan/telemetry/event.ex"
  @ee "lib/ash_pplan/telemetry/emit/event.ex"
  @pe "lib/ash_pplan/process_evidence.ex"
  @ex "lib/ash_pplan/process_evidence/ex4pm.ex"
  @xa "lib/ash_pplan/process_evidence_xaas.ex"

  @c_ar "test/action_run_test.exs"
  @c_ca "test/mirror_sim/capability_test.exs"
  @c_cp "test/workflow/capability_pack_test.exs"
  @c_mt "test/mirror_sim/capability_test.exs"
  @c_tel "test/mirror_sim/telemetry_test.exs"
  @c_br "test/telemetry/broadcaster_test.exs"
  @c_ev "test/telemetry/emit_broadcaster_test.exs"
  @c_em "test/telemetry/emit_integration_test.exs"
  @c_pe "test/workflow/process_evidence_test.exs"
  @c_ex "test/workflow/process_evidence_ex4pm_test.exs"
  @c_xa "test/workflow/process_evidence_xaas_test.exs"
  @c_pv "test/mirror_sim/providers_test.exs"

  @spec catalog() :: [map()]
  def catalog do
    [
      # --- action run -------------------------------------------------------------------------
      m("AR-01", @ar, ~S'if plan_iri in plans do', ~S'if true do', @c_ar),
      m(
        "AR-02",
        @ar,
        ~S'defp validate_plan_iri(_plan_iri, nil), do: :ok',
        ~S'defp validate_plan_iri(_plan_iri, nil), do: refuse(:plan_not_allowed, %{})',
        @c_ar
      ),
      m("AR-03", @ar, ~S'refuse(:handlers_argument_refused, %{})', ~S'{:ok, configured}', @c_ar),
      m("AR-04", @ar, ~S'if is_nil(Map.get(arguments, :handlers)) do', ~S'if true do', @c_ar),
      m(
        "AR-05",
        @ar,
        ~S'Keyword.put(reactor_options, :async?, false)',
        ~S'Keyword.put(reactor_options, :async?, true)',
        @c_ar
      ),
      m(
        "AR-06",
        @ar,
        ~S'defp admit({{:halted, _reactor} = outcome, receipt}, true),',
        ~S'defp admit({{:halted, _reactor} = outcome, receipt}, false),',
        @c_ar
      ),
      m(
        "AR-07",
        @ar,
        ~S'do: refuse(:reactor_halted, %{run_id: receipt.run_id, receipt: receipt})',
        ~S'do: {:error, :reactor_halted}',
        @c_ar
      ),
      m(
        "AR-08",
        @ar,
        ~S'allow_halt? = Keyword.get(opts, :allow_halt?, false)',
        ~S'allow_halt? = Keyword.get(opts, :allow_halt?, true)',
        @c_ar
      ),
      m("AR-09", @ar, ~S'not is_boolean(allow_halt?) ->', ~S'false ->', @c_ar),
      m("AR-10", @ar, ~S'do: {:error, errors}', ~S'do: {:error, %{errors: errors}}', @c_ar),
      m(
        "AR-11",
        @ar,
        ~S'refuse(:unrecognised_outcome, %{outcome: outcome, receipt: receipt})',
        ~S'{:ok, %{outcome: outcome, receipt: receipt}}',
        @c_ar
      ),
      m(
        "AR-12",
        @ar,
        ~S'{:ok, handlers} when is_map(handlers) -> {:ok, handlers}',
        ~S'{:ok, handlers} -> {:ok, handlers}',
        @c_ar
      ),
      # --- capability / pack ------------------------------------------------------------------
      m(
        "CA-01",
        @ca,
        ~S'with true <- Regex.match?(@id_pattern, id),',
        ~S'with true <- true,',
        @c_ca
      ),
      m(
        "CA-02",
        @ca,
        ~S'def parse(id) when is_atom(id), do: id |> Atom.to_string() |> parse()',
        ~S'def parse(id) when is_atom(id), do: {:error, %{reason: :invalid_capability, capability: id}}',
        @c_ca
      ),
      m(
        "CA-03",
        @ca,
        ~S'String.split(id, ".", parts: 2)',
        ~S'String.split(id, ".", parts: 3)',
        @c_ca
      ),
      m("CA-04", @ca, ~S'snake = Macro.underscore(family)', ~S'snake = family', @c_ca),
      m(
        "CA-05",
        @ca,
        ~S'def families, do: @families ++ extra_families()',
        ~S'def families, do: @families',
        @c_ca,
        "Survives unless a court configures :extra_capability_families and asserts it is parsed."
      ),
      m("CA-06", @ca, ~S'@families ~w(domain network', ~S'@families ~w(network', @c_ca),
      m("PK-01", @cp, ~S'p.capabilities != Enum.uniq(p.capabilities) ->', ~S'false ->', @c_cp),
      m("PK-02", @cp, ~S'p.capabilities == [] ->', ~S'false ->', @c_cp),
      m("PK-03", @cp, ~S'p.id in [nil, ""] ->', ~S'p.id in [nil] ->', @c_cp),
      m(
        "PK-04",
        @cp,
        ~S'match?({:error, _}, AuthorityCeiling.admit(p.authority)) ->',
        ~S'false ->',
        @c_cp
      ),
      m(
        "PK-05",
        @cp,
        ~S'attrs |> Map.get(:authority, :construct) |> parse_authority()',
        ~S'attrs |> Map.get(:authority, :observe) |> parse_authority()',
        @c_cp
      ),
      m(
        "PK-06",
        @cp,
        ~S'version: Map.get(attrs, :version, "0.0.0"),',
        ~S'version: Map.get(attrs, :version, "0.0.1"),',
        @c_cp
      ),
      m(
        "PK-07",
        @cp,
        ~S'if Enum.all?(attrs, &match?({_k, _v}, &1)) do',
        ~S'if Enum.any?(attrs, &match?({_k, _v}, &1)) do',
        @c_cp
      ),
      m(
        "PK-08",
        @cp,
        ~S'if match?({:error, _}, Capability.parse(cap)), do: {:bad, cap}',
        ~S'if match?({:error, :never}, Capability.parse(cap)), do: {:bad, cap}',
        @c_cp
      ),
      m(
        "PK-09",
        @cp,
        ~S'authority: p.authority, max: :construct}}',
        ~S'authority: p.authority, max: :do}}',
        @c_cp
      ),
      # --- manufacture targets ----------------------------------------------------------------
      m("MT-01", @mt, ~S'~w(a2a domain durability', ~S'~w(domain durability', @c_mt),
      m("MT-02", @mt, ~S'"lib/ash_pplan/catalog",', ~S'', @c_mt),
      m(
        "MT-03",
        @mt,
        ~S'out: "lib/ash_pplan/catalog/plan_catalog.ex",',
        ~S'out: "lib/ash_pplan/catalog/plan_catalog2.ex",',
        @c_mt
      ),
      m(
        "MT-04",
        @mt,
        ~S'out: "test/courts/providers/#{name}_provider_court_test.exs",',
        ~S'out: "test/courts/providers/#{name}_court_test.exs",',
        @c_mt
      ),
      m(
        "MT-05",
        @mt,
        ~S'[projection_catalog, plan_catalog, capability_catalog, provider_index] ++',
        ~S'[projection_catalog, plan_catalog, capability_catalog] ++',
        @c_mt
      ),
      m(
        "MT-06",
        @mt,
        ~S'@root Path.expand("../..", __DIR__)',
        ~S'@root Path.expand("../../..", __DIR__)',
        @c_mt
      ),
      # --- airbus turtle ----------------------------------------------------------------------
      m("AB-01", @tu, ~S'@modes ~w(strong strong_cyclic)', ~S'@modes ~w(strong)', @c_ca),
      m(
        "AB-02",
        @tu,
        ~S'when v in ~w(true 1), do: true',
        ~S'when v in ~w(true), do: true',
        @c_ca
      ),
      m(
        "AB-03",
        @tu,
        ~S'pl in @goal_subject_locals and literal_true?(o) ->',
        ~S'pl in @goal_subject_locals ->',
        @c_ca
      ),
      m(
        "AB-04",
        @tu,
        ~S'{:error, %{reason: :no_transitions_in_graph}}',
        ~S'{:error, %{reason: :no_initial_state}}',
        @c_ca
      ),
      m("AB-05", @tu, ~S'if missing == [] do', ~S'if true do', @c_ca),
      m(
        "AB-06",
        @tu,
        ~S'{:error, %{reason: :not_a_turtle_graph, value: other}}',
        ~S'{:error, %{reason: :not_a_graph, value: other}}',
        @c_ca
      ),
      m(
        "AB-07",
        @tu,
        ~S'pl == "mode" and match?({:literal, _, _, _}, o) ->',
        ~S'false ->',
        @c_ca
      ),
      m("AB-08", @tu, ~S'nil -> [name(o)]', ~S'nil -> []', @c_ca),
      # --- telemetry --------------------------------------------------------------------------
      m("TE-01", @be, ~S'seq = state.seq + 1', ~S'seq = state.seq', @c_tel),
      m(
        "TE-02",
        @be,
        ~S'%__MODULE__{max: state.max, seq: state.seq}}',
        ~S'%__MODULE__{max: state.max, seq: 0}}',
        @c_tel
      ),
      m("TE-03", @be, ~S'when buffered > max do', ~S'when buffered >= max do', @c_tel),
      m("TE-04", @be, ~S'{:ok, 1} -> Map.delete(by_type, type)', ~S'{:ok, 1} -> by_type', @c_tel),
      m(
        "TE-05",
        @be,
        ~S'evict_to_bound(buffer, buffered - 1, evicted + 1, max, by_type)',
        ~S'evict_to_bound(buffer, buffered - 1, evicted, max, by_type)',
        @c_tel
      ),
      m("TE-06", @be, ~S'@default_max 1024', ~S'@default_max 1', @c_em),
      m("TE-07", @br, ~S'@max_queue_len 256', ~S'@max_queue_len 0', @c_br),
      m(
        "TE-08",
        @br,
        ~S'{:message_queue_len, len} -> len <= @max_queue_len',
        ~S'{:message_queue_len, len} -> len < @max_queue_len',
        @c_br,
        "Boundary at exactly @max_queue_len queued messages; survives unless a court parks " <>
          "a subscriber at precisely 256 queued messages."
      ),
      m("TE-09", @br, ~S'seq = topic_state.seq + 1', ~S'seq = topic_state.seq + 2', @c_br),
      m(
        "TE-10",
        @br,
        ~S'dropped: topic_state.dropped + dropped_now',
        ~S'dropped: topic_state.dropped',
        @c_br
      ),
      m(
        "TE-11",
        @br,
        "if MapSet.member?(topic_state.subscribers, pid) do\n        {:reply, :ok, state}",
        "if false do\n        {:reply, :ok, state}",
        @c_br
      ),
      m(
        "TE-12",
        @te,
        ~S'def type_of(%LeaseExpired{}), do: :lease_expired',
        ~S'def type_of(%LeaseExpired{}), do: :lease_expiry',
        @c_ev
      ),
      m(
        "TE-13",
        @te,
        ~S'when is_integer(seq) and seq >= 1 do',
        ~S'when is_integer(seq) and seq >= 0 do',
        @c_ev
      ),
      m(
        "TE-14",
        @ee,
        ~S'def type_of(%WalIntegrity{}), do: :wal_integrity',
        ~S'def type_of(%WalIntegrity{}), do: :wal',
        @c_em
      ),
      m(
        "TE-15",
        @ee,
        ~S'def type_of(%LeaseReleased{}), do: :lease_released',
        ~S'def type_of(%LeaseReleased{}), do: :lease_expired',
        @c_em
      ),
      m(
        "TE-16",
        @ee,
        ~S'granted_at: opts[:granted_at] || AshPPlan.Reactor.Durable.Clock.now(),',
        ~S'granted_at: opts[:granted_at],',
        @c_em
      ),
      m(
        "TE-17",
        @ee,
        ~S'released_at: opts[:released_at] || AshPPlan.Reactor.Durable.Clock.now(),',
        ~S'released_at: opts[:released_at],',
        @c_em,
        "Survives emit_integration_test.exs because it passes released_at: now; " <>
          "killed by any court calling lease_released/1 without :released_at."
      ),
      m("TE-18", @ee, ~S'step_count: opts[:step_count],', ~S'step_count: nil,', @c_em),
      # --- process evidence -------------------------------------------------------------------
      m("PE-01", @pe, ~S'ok? = r.status == :succeeded', ~S'ok? = true', @c_pe),
      m(
        "PE-02",
        @pe,
        ~S'failed_here? = failed != nil and to_string(failed) == id',
        ~S'failed_here? = failed != nil',
        @c_pe
      ),
      m(
        "PE-03",
        @pe,
        "if dead? do\n          {acc, true}",
        "if dead? do\n          {acc, false}",
        @c_pe
      ),
      m("PE-04", @pe, ~S'"unrealized:" <> id', ~S'"unrealised:" <> id', @c_pe),
      m(
        "PE-05",
        @pe,
        ~S'if legacy?, do: objects, else: Enum.sort(objects ++ subjects)',
        ~S'if legacy?, do: objects, else: objects ++ subjects',
        @c_pe
      ),
      m(
        "PE-06",
        @pe,
        ~S'{:error, %{reason: :invalid_timestamp, event: id}}',
        ~S'{:error, %{reason: :invalid_timestamp, event: nil}}',
        @c_pe
      ),
      m(
        "PE-07",
        @pe,
        ~S'defp valid_timestamp?(%Event{timestamp: %DateTime{}}), do: true',
        ~S'defp valid_timestamp?(%Event{}), do: true',
        @c_pe
      ),
      m(
        "PE-08",
        @pe,
        ~S'defp attr_type(v) when is_integer(v), do: "integer"',
        ~S'defp attr_type(v) when is_integer(v), do: "string"',
        @c_pe
      ),
      m(
        "PE-09",
        @pe,
        ~S'defp attr_type(%DateTime{}), do: "date-time"',
        ~S'defp attr_type(%DateTime{}), do: "string"',
        @c_pe
      ),
      m(
        "PE-10",
        @pe,
        ~S'if(legacy?, do: Enum.concat(&1,',
        ~S'if(not legacy?, do: Enum.concat(&1,',
        @c_pe
      ),
      m(
        "PE-11",
        @pe,
        ~S'defp maybe_subject_rel(e, true), do: e.objects',
        ~S'defp maybe_subject_rel(e, true), do: []',
        @c_pe
      ),
      m(
        "PE-12",
        @pe,
        ~S'defp json_value(%DateTime{} = dt), do: DateTime.to_iso8601(dt)',
        ~S'defp json_value(%DateTime{} = dt), do: inspect(dt)',
        @c_pe
      ),
      m(
        "PE-13",
        @pe,
        ~S'def export(_events, format), do: {:error, %{reason: :unsupported_format, format: format}}',
        ~S'def export(_events, format), do: {:error, %{reason: :unsupported, format: format}}',
        @c_pe
      ),
      # --- ex4pm adapter ----------------------------------------------------------------------
      m(
        "EX-01",
        @ex,
        ~S'Enum.uniq_by(fn {_t, id, _q} -> id end)',
        ~S'Enum.uniq_by(fn {t, _id, _q} -> t end)',
        @c_ex
      ),
      m(
        "EX-02",
        @ex,
        ~S'attributes: Map.put(e.attributes, :subject_id, e.subject_id)',
        ~S'attributes: e.attributes',
        @c_ex
      ),
      m(
        "EX-03",
        @ex,
        ~S'defp ok?(opts), do: Keyword.get_lazy(opts, :available?, &available?/0)',
        ~S'defp ok?(_opts), do: true',
        @c_ex
      ),
      m(
        "EX-04",
        @ex,
        ~S'{:error, %{reason: :ex4pm_refused, detail: reason}}',
        ~S'{:error, %{reason: :ex4pm_refused, detail: :opaque}}',
        @c_ex
      ),
      m(
        "EX-05",
        @ex,
        ~S'def events(_run), do: @unsupported',
        ~S'def events(_run), do: {:ok, []}',
        @c_ex
      ),
      m("EX-06", @ex, ~S'event_count: length(evs)', ~S'event_count: 0', @c_ex),
      m(
        "EX-07",
        @ex,
        ~S'timestamp: e.timestamp,',
        ~S'timestamp: nil,',
        @c_ex
      ),
      # --- xaas adapter -----------------------------------------------------------------------
      m("XA-01", @xa, ~S'not is_struct(e.timestamp, DateTime) ->', ~S'false ->', @c_xa),
      m(
        "XA-02",
        @xa,
        ~S'not is_binary(e.activity) or e.activity == "" ->',
        ~S'not is_binary(e.activity) ->',
        @c_xa
      ),
      m("XA-03", @xa, ~S'if is_binary(oid) and oid != "" do', ~S'if is_binary(oid) do', @c_xa),
      m(
        "XA-04",
        @xa,
        "dt\n    |> DateTime.to_unix(:microsecond)\n    |> DateTime.from_unix!(:microsecond, \"Etc/UTC\")",
        "dt",
        @c_xa,
        "Equivalent when every court timestamp is already UTC; killed only by a non-UTC " <>
          "DateTime fixture asserted at offset 0."
      ),
      m("XA-05", @xa, ~S'|> Enum.concat(subject_triples(events))', ~S'|> Enum.concat([])', @c_xa),
      m(
        "XA-06",
        @xa,
        ~S'defp subject_rel(%Event{subject_id: nil}), do: []',
        ~S'defp subject_rel(%Event{subject_id: nil}), do: [{"Subject", "subject:", "subject"}]',
        @c_xa
      ),
      m(
        "XA-07",
        @xa,
        ~S'{:error, %{reason: :missing_identifier, field: :id, event: nil, value: other}}',
        ~S'{:error, %{reason: :invalid_timestamp, field: :id, event: nil, value: other}}',
        @c_xa
      ),
      m("XA-08", @xa, ~S'Jason.encode!(row) <> "\n"', ~S'Jason.encode!(row)', @c_xa),
      # --- generated example providers --------------------------------------------------------
      m(
        "PV-01",
        "lib/ash_pplan/providers/file.ex",
        ~S'@authorities [:none, :observe, :select, :plan, :construct]',
        ~S'@authorities [:none, :observe, :select, :plan, :construct, :do]',
        @c_pv
      ),
      m(
        "PV-02",
        "lib/ash_pplan/providers/file.ex",
        ~S'"File.Write" => {:reactor_file, :file_write, [revert_on_undo?: true]}',
        ~S'"File.Write" => {:reactor_file, :file_write, []}',
        @c_pv
      ),
      m(
        "PV-03",
        "lib/ash_pplan/providers/file.ex",
        ~S'@properties [:compensable]',
        ~S'@properties []',
        @c_pv
      ),
      m(
        "PV-04",
        "lib/ash_pplan/providers/domain.ex",
        ~S'@properties [:policy_checked, :transactional]',
        ~S'@properties [:policy_checked]',
        @c_pv
      ),
      m(
        "PV-05",
        "lib/ash_pplan/providers/network.ex",
        ~S'"Network.Get" => {:reactor_req, :network_get, [fun: :get]},',
        ~S'"Network.Get" => {:reactor_req, :network_get, [fun: :post]},',
        @c_pv
      ),
      m(
        "PV-06",
        "lib/ash_pplan/providers/network.ex",
        ~S'@evidence [:http_response]',
        ~S'@evidence []',
        @c_pv
      ),
      m(
        "PV-07",
        "lib/ash_pplan/providers/scheduling.ex",
        ~S'"Scheduling.Wakeup" => {:local, :scheduling_wakeup, []}',
        ~S'"Scheduling.Wakeup" => {:durable, :scheduling_wakeup, []}',
        @c_pv
      ),
      m(
        "PV-08",
        "lib/ash_pplan/providers/remote.ex",
        ~S'"Remote.Read" => {:reactor_req, :remote_read, [fun: :get]}',
        ~S'"Remote.Read" => {:reactor_req, :remote_read, [fun: :head]}',
        @c_pv
      ),
      m(
        "PV-09",
        "lib/ash_pplan/providers/process.ex",
        ~S'"Process.Terminate" => {:reactor_process, :process_terminate, []}',
        ~S'"Process.Terminate" => {:reactor_process, :process_start, []}',
        @c_pv
      ),
      m(
        "PV-10",
        "lib/ash_pplan/providers/domain.ex",
        ~S'"Domain.Destroy" => {:ash_reactor, :domain_destroy, [kind: :destroy]},',
        ~S'"Domain.Destroy" => {:ash_reactor, :domain_destroy, [kind: :update]},',
        @c_pv
      ),
      m(
        "PV-11",
        "lib/ash_pplan/providers/network.ex",
        ~S'def cost, do: 3',
        ~S'def cost, do: 0',
        @c_pv
      ),
      m(
        "PV-12",
        "lib/ash_pplan/providers/scheduling.ex",
        ~S'def cost, do: 2',
        ~S'def cost, do: 0',
        @c_pv
      ),
      m(
        "PV-13",
        "lib/ash_pplan/providers/remote.ex",
        ~S'def cost, do: 3',
        ~S'def cost, do: 0',
        @c_pv
      ),
      m(
        "PV-14",
        "lib/ash_pplan/providers/process.ex",
        ~S'@evidence [:process_result]',
        ~S'@evidence []',
        @c_pv
      )
    ]
  end

  @doc "Apply one mutant to `source`. Refuses (raises) unless the anchor occurs exactly once."
  @spec apply_mutant(String.t(), map()) :: String.t()
  def apply_mutant(source, %{anchor: anchor, replacement: repl, id: id}) do
    case occurrences(source, anchor) do
      1 -> String.replace(source, anchor, repl, global: false)
      n -> raise ArgumentError, "mutant #{id}: anchor occurs #{n} times (need exactly 1)"
    end
  end

  @spec occurrences(String.t(), String.t()) :: non_neg_integer()
  def occurrences(source, anchor), do: length(:binary.matches(source, anchor))

  @doc "Check every anchor against the real files under `root` (read-only)."
  @spec verify_anchors(Path.t()) :: [{String.t(), non_neg_integer()}]
  def verify_anchors(root \\ File.cwd!()) do
    for %{id: id, file: file, anchor: anchor} <- catalog() do
      n =
        case File.read(Path.join(root, file)) do
          {:ok, src} -> occurrences(src, anchor)
          {:error, _} -> 0
        end

      {id, n}
    end
  end

  defp m(id, file, anchor, replacement, court, equivalent \\ nil) do
    %{
      id: id,
      file: file,
      anchor: anchor,
      replacement: replacement,
      court: court,
      equivalent: equivalent
    }
  end
end
