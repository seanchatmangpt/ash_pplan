defmodule AshPPlan.Reactor.Durable.StatutoryGate.Engine do
  @moduledoc """
  Behaviour for the engine behind `AshPPlan.Reactor.Durable.StatutoryGate`.

  Two capabilities, both content-addressed by the (ontology.ttl, shapes.ttl)
  content digests so a verdict or bound table can never outlive the bytes it
  was computed from:

  * `conformance/1` - the executable `ontology/shapes.ttl` profile verdict.
  * `bounds/1` - the pinned statutory clock bounds extracted from `ontology.ttl`.
  """

  @callback conformance(String.t()) ::
              :ok | {:error, {:nonconformant, String.t()}} | {:error, {:unreachable, term()}}

  @callback bounds(String.t()) ::
              {:ok, %{optional(String.t()) => [{String.t(), term()}]}}
              | {:error, {:unreachable, term()}}
end

defmodule AshPPlan.Reactor.Durable.StatutoryGate.ConformEngine do
  @moduledoc """
  Default engine: reuse the repo's admitted conformance machinery, do not
  re-implement it.

  * `conformance/1` runs `ggen law validate` over the configured ontology dir
    - the same [law] surface `bin/conform` has run since ERRC E1 phase 2
    (2026-10-04; 13/13 parity court,
    `test/courts/law_validate_parity_court_test.exs`). Measured on the
    authoring host: ~0.9 s wall for the full profile, ~135 ms ggen busy
    time. The verdict is cached in `:persistent_term` under the content
    digests, so the cost is paid once per process per ontology/shapes
    content change - never per step.
  * `bounds/1` reads the pinned clock bounds via `/Users/sac/.local/bin/glaw rdf query`
    over `ontology.ttl` and caches the result per digest.
  """

  @behaviour AshPPlan.Reactor.Durable.StatutoryGate.Engine

  @glaw "/Users/sac/.local/bin/glaw"
  @bound_props ~w(maxDuration minDuration durationWorkingDays extensionMax chargeAmount chargeFreeFrom)

  @impl true
  def conformance(dir) do
    with {:ok, digest} <- digests(dir) do
      cached_verdict(dir, digest)
    end
  end

  @impl true
  def bounds(dir) do
    with {:ok, digest} <- digests(dir) do
      cached_bounds(dir, digest)
    end
  end

  # ---- conformance ----

  defp cached_verdict(dir, digest) do
    key = {__MODULE__, :conformance, digest}

    case :persistent_term.get(key, :missing) do
      :missing ->
        verdict = run_ggen(dir)

        case verdict do
          {:error, {:unreachable, _}} -> :ok
          _ -> :persistent_term.put(key, verdict)
        end

        verdict

      verdict ->
        verdict
    end
  end

  # The repo's admitted invocation, byte-identical to bin/conform's
  # ggen_law_validate(): restricted PATH and resolved binary included.
  # The ambient shell ggen (asdf/~/.local/bin, 26.11.5) exits [FM-LAW-009]
  # on this ontology, while the admitted identity bin/conform resolves
  # (first hit on the restricted PATH, observed: /opt/homebrew/bin/ggen)
  # exits 0. System.cmd resolves via the parent process PATH, so the
  # restricted lookup is done here explicitly - mirroring, not re-inventing.
  @admitted_path "/usr/local/bin:/usr/bin:/bin:/opt/homebrew/bin"

  defp run_ggen(dir) do
    with {:ok, ggen} <- ggen_bin() do
      try do
        {out, code} =
          System.cmd(ggen, ["law", "validate"],
            cd: dir,
            stderr_to_stdout: true,
            env: %{"NO_COLOR" => "1", "PATH" => @admitted_path}
          )

        case code do
          0 -> :ok
          _ -> {:error, {:nonconformant, out}}
        end
      rescue
        e -> {:error, {:unreachable, Exception.message(e)}}
      end
    end
  end

  defp ggen_bin do
    case @admitted_path
         |> String.split(":")
         |> Enum.map(&Path.join(&1, "ggen"))
         |> Enum.find(:__missing__, &File.exists?/1) do
      :__missing__ -> {:error, {:unreachable, {:ggen_not_found, @admitted_path}}}
      path -> {:ok, path}
    end
  end

  # ---- bounds ----

  defp cached_bounds(dir, digest) do
    key = {__MODULE__, :bounds, digest}

    case :persistent_term.get(key, :missing) do
      :missing ->
        bounds = read_bounds(dir)

        case bounds do
          {:error, {:unreachable, _}} -> :ok
          _ -> :persistent_term.put(key, bounds)
        end

        bounds

      bounds ->
        bounds
    end
  end

  defp read_bounds(dir) do
    path = Path.join(dir, "ontology.ttl")
    props_filter = Enum.map_join(@bound_props, ", ", &("ap:" <> &1))

    query = """
    PREFIX ap: <https://w3id.org/ash-pplan#>
    SELECT ?s ?p ?o WHERE {
      ?s ?p ?o .
      FILTER(?p IN (#{props_filter}))
    }
    """

    if File.exists?(@glaw) do
      args = [
        "rdf",
        "query",
        "--input",
        path,
        "--dialect",
        "turtle",
        "--query",
        query,
        "--format",
        "json"
      ]

      case System.cmd(@glaw, args) do
        {out, 0} ->
          decode_bounds_response(out)

        {out, code} ->
          {:error, {:unreachable, {:glaw_exit, code, out}}}
      end
    else
      {:error, {:unreachable, {:optional_capability, :glaw_rdf_query}}}
    end
  end

  defp decode_bounds_response(out) do
    case Jason.decode(out) do
      {:ok, %{"ok" => true, "rows" => rows}} ->
        bounds =
          rows
          |> Enum.map(fn [s, p, o] ->
            {term_value(s), {prop_name(term_value(p)), literal_value(o)}}
          end)
          |> Enum.group_by(fn {clock, _pair} -> clock end, fn {_clock, pair} -> pair end)

        {:ok, bounds}

      {:error, reason} ->
        {:error, {:unreachable, reason}}

      {:ok, other} ->
        {:error, {:unreachable, {:glaw_unexpected_response, other}}}
    end
  end

  defp term_value(%{"value" => v}), do: v
  defp term_value(v), do: to_string(v)

  defp literal_value(%{"datatype" => "http://www.w3.org/2001/XMLSchema#integer", "value" => v}) do
    case Integer.parse(v) do
      {int, ""} -> int
      _ -> v
    end
  end

  defp literal_value(%{"value" => v}), do: v
  defp literal_value(v), do: to_string(v)

  defp prop_name(p), do: p |> to_string() |> String.split("#") |> List.last()

  # ---- content identity ----

  defp digests(dir) do
    ontology = Path.join(dir, "ontology.ttl")
    shapes = Path.join(dir, "ontology/shapes.ttl")

    with {:ok, o} <- read(ontology),
         {:ok, s} <- read(shapes) do
      {:ok, {:crypto.hash(:sha512, o), :crypto.hash(:sha512, s)}}
    end
  end

  defp read(path) do
    case File.read(path) do
      {:ok, bytes} -> {:ok, bytes}
      {:error, reason} -> {:error, {:unreachable, {path, reason}}}
    end
  end
end

defmodule AshPPlan.Reactor.Durable.StatutoryGate do
  @ns "https://w3id.org/ash-pplan#"

  @moduledoc """
  Step-entry enforcement of the statutory clocks declared in `ontology.ttl`
  and pinned by `ontology/shapes.ttl` (GAP-05; operator ruling 4, ALEPH
  OMNIBUS 27.1: "invoke shapes.ttl clock validation at step entry in
  AshPPlan so Reactor.run enforces statutory clocks at runtime").

  Every gated step in this library opens its `run/3` with `admit/3`. The
  gate is a constraint, never authority and never a runtime retry policy
  (`ap:StatutoryClock` rdfs:comment): it refuses, it never compensates.

  ## Postures (`config :ash_pplan, #{inspect(__MODULE__)}, posture:`)

  * `:disabled` (default, loud) - a step declaring `statutory_clocks:` emits
    `[:ash_pplan, :statutory_gate, :disabled]` telemetry and one Logger
    warning per process, then runs. Steps without the option are untouched:
    zero behavior change. There is no silent third state.
  * `:enforce` - a step entry that declares `statutory_clocks:` first
    requires the content-addressed `ontology/shapes.ttl` conformance
    verdict (unreachable engine or nonconformant graph refuses the step),
    then checks each declared clock against elapsed time. A step without
    the option is a true no-op under this posture: no engine call, no
    telemetry, no file read.

  A missing or unreachable engine under `:enforce` is
  `REFUSED(STATUTORY_ENGINE_UNREACHABLE)`, never a pass.

  ## Profile resolution (never CWD-dependent)

  `resolve_ontology_dir/0` resolves the conformance profile in a fixed
  order, independent of the caller's working directory:

  1. an explicit `ontology_dir` from config;
  2. the library's own root - `Path.expand("..", :code.priv_dir(:ash_pplan))` -
     accepted only when both `ontology.ttl` and `ontology/shapes.ttl` exist
     there;
  3. otherwise `{:error, {:profile_not_found, paths_tried}}` - under
     `:enforce` this refuses `REFUSED(STATUTORY_ENGINE_UNREACHABLE)` naming
     every path looked up. Under `:disabled` nothing is resolved at all.

  ## Step option (data, never a closure - repo law)

      statutory_clocks: ["Clock_Transition30Days",
                         "https://w3id.org/ash-pplan#Clock_PostIncidentReview24h"]

  Bare names resolve against `#{@ns}`.

  ## Deadline law

  Elapsed time is proven only by `context[:ash_pplan_statutory_started_at]`
  (a `DateTime.t()`), supplied by the `Reactor.run/4` caller or carried in a
  durable run record's persisted context. An in-memory `Reactor.run/4`
  without that key has no proof of elapsed time, so a clocked step under
  `:enforce` refuses `REFUSED(STATUTORY_NO_TIME_AUTHORITY)` rather than
  inventing a start time. Now comes from `Clock.now/0`, so tests cross
  deadlines with `Clock.advance/1`, never by sleeping.

  Comparisons use `DateTime.shift/2` with the bound's stdlib `Duration`, so
  `PT24H` and `P1D` project to the same instant horizon (matching the
  pinned-shape canonical-duration note in shapes.ttl):

  * `ap:maxDuration` - refused when `now > shift(started_at, bound)`
  * `ap:minDuration` - refused when `now < shift(started_at, bound)`
  * `ap:durationWorkingDays` - UNSUPPORTED: no holiday-aware business
    calendar exists in this repo or its ecosystem; refused
    `REFUSED(STATUTORY_WORKING_DAYS_UNSUPPORTED)` under `:enforce`. No
    approximation (a calendar-days reading would be a fabricated proof).
  * `ap:extensionMax`, `ap:chargeAmount`, `ap:chargeFreeFrom` are
    conformance-only: pinned by shapes.ttl (graph verdict), never converted
    into step-entry time arithmetic here.

  ## Refusal shape (mirrors `AshPPlan.Reactor.Durable.HealthGate`)

      {:error, {:refused, {:statutory_gate_violation, detail}}}

  where `detail` is a map with `code` (`"REFUSED(...): ..."`), `clock`, and
  for deadline refusals `elapsed_ms` and `bound`.

  ## Telemetry

  * `[:ash_pplan, :statutory_gate, :admitted]`
  * `[:ash_pplan, :statutory_gate, :refused]`
  * `[:ash_pplan, :statutory_gate, :disabled]` (only when clocks are
    declared while the gate is disabled)
  """

  require Logger

  alias AshPPlan.Reactor.Durable.Clock

  @postures [:enforce, :disabled]
  @disabled_key {__MODULE__, :disabled_warned}

  @doc """
  Step-entry admission. `:ok` or a typed refusal; never raises for
  domain reasons. Posture/config misuse raises `ArgumentError` loudly.
  """
  @spec admit(term(), map() | nil, keyword()) ::
          :ok | {:error, {:refused, {:statutory_gate_violation, map()}}}
  def admit(_arguments, context, options) do
    clocks = clock_iris(Keyword.get(options, :statutory_clocks, []))

    case posture() do
      :disabled ->
        unless clocks == [] do
          emit_disabled_once(clocks)
        end

        :ok

      :enforce ->
        enforce(clocks, context)
    end
  end

  @doc """
  A1 profile resolution: explicit config `ontology_dir`, then the library
  root beside `:code.priv_dir(:ash_pplan)` when it holds both
  `ontology.ttl` and `ontology/shapes.ttl`, else
  `{:error, {:profile_not_found, paths_tried}}`. Never reads the caller's
  working directory.
  """
  @spec resolve_ontology_dir() ::
          {:ok, String.t()} | {:error, {:profile_not_found, [String.t()]}}
  def resolve_ontology_dir do
    case Application.get_env(:ash_pplan, __MODULE__, [])[:ontology_dir] do
      dir when is_binary(dir) ->
        {:ok, dir}

      _ ->
        case priv_root() do
          {:ok, root} -> {:ok, root}
          :missing -> {:error, {:profile_not_found, priv_candidate_paths()}}
        end
    end
  end

  # ---- enforce path ----

  # A2: a step that declares no clocks is a true no-op under every posture -
  # no engine call, no telemetry, no warning, no file read.
  defp enforce([], _context), do: :ok

  defp enforce(clocks, context) do
    with {:ok, engine} <- engine(),
         {:ok, dir} <- ontology_dir(),
         :ok <- conformance(engine, dir),
         :ok <- deadlines(engine, clocks, context, dir) do
      :telemetry.execute(
        [:ash_pplan, :statutory_gate, :admitted],
        %{system_time: Clock.system_time()},
        %{clocks: clocks, engine: engine}
      )

      :ok
    else
      {:error, {:engine_module, mod}} ->
        refuse(%{
          code:
            "REFUSED(STATUTORY_ENGINE_UNREACHABLE): the configured statutory engine module is not loaded",
          clock: nil,
          reason: inspect(mod)
        })

      {:error, {:profile_not_found, tried}} ->
        refuse(%{
          code: "REFUSED(STATUTORY_ENGINE_UNREACHABLE): no statutory conformance profile found",
          clock: nil,
          reason: :profile_not_found,
          paths_tried: tried
        })

      {:error, _} = refused ->
        refused
    end
  end

  defp conformance(engine, dir) do
    case engine.conformance(dir) do
      :ok ->
        :ok

      {:error, {:nonconformant, out}} ->
        refuse(%{
          code:
            "REFUSED(STATUTORY_GRAPH_NONCONFORMANT): the ontology no longer conforms to ontology/shapes.ttl",
          clock: nil,
          engine_output: one_line(out)
        })

      {:error, {:unreachable, reason}} ->
        refuse(%{
          code:
            "REFUSED(STATUTORY_ENGINE_UNREACHABLE): the statutory conformance engine is not reachable",
          clock: nil,
          reason: inspect(reason)
        })
    end
  end

  defp deadlines(engine, clocks, context, dir) do
    case engine.bounds(dir) do
      {:ok, bounds} ->
        check_clocks(clocks, bounds, context)

      {:error, {:unreachable, reason}} ->
        refuse(%{
          code:
            "REFUSED(STATUTORY_ENGINE_UNREACHABLE): the statutory clock bounds are not readable",
          clock: nil,
          reason: inspect(reason)
        })
    end
  end

  defp check_clocks(clocks, bounds, context) do
    Enum.reduce_while(clocks, :ok, fn clock, :ok ->
      case Map.fetch(bounds, clock) do
        {:ok, clock_bounds} ->
          case check_clock(clock, clock_bounds, context) do
            :ok -> {:cont, :ok}
            {:error, _} = refused -> {:halt, refused}
          end

        :error ->
          {:halt, refuse(unknown_clock())}
      end
    end)
  end

  defp unknown_clock do
    %{
      code: "REFUSED(STATUTORY_CLOCK_UNKNOWN): the declared clock is not pinned in ontology.ttl",
      clock: nil
    }
  end

  defp bound(pairs, name) do
    case Enum.find(pairs, :__missing__, fn {key, _value} -> key == name end) do
      :__missing__ -> nil
      {_key, value} -> value
    end
  end

  defp check_clock(clock, bounds, context) do
    working_days = bound(bounds, "durationWorkingDays")

    cond do
      working_days != nil ->
        refuse(%{
          code:
            "REFUSED(STATUTORY_WORKING_DAYS_UNSUPPORTED): no business calendar exists to prove working-day deadlines (UNSUPPORTED, no approximation)",
          clock: clock,
          working_days: working_days
        })

      bound(bounds, "maxDuration") != nil or bound(bounds, "minDuration") != nil ->
        deadline_check(clock, bounds, context)

      true ->
        # chargeAmount / chargeFreeFrom-only clocks are conformance-pinned;
        # no step-entry time law applies to them.
        :ok
    end
  end

  defp deadline_check(clock, bounds, context) do
    now = Clock.now()
    started = context && Map.get(context, :ash_pplan_statutory_started_at)

    case started do
      %DateTime{} = started_at ->
        max_bound = bound(bounds, "maxDuration")
        min_bound = bound(bounds, "minDuration")

        with {:ok, max_duration} <- parse_duration(clock, "maxDuration", max_bound),
             {:ok, min_duration} <- parse_duration(clock, "minDuration", min_bound) do
          max_exceeded? =
            max_duration != nil and
              DateTime.compare(now, DateTime.shift(started_at, max_duration)) == :gt

          min_unmet? =
            min_duration != nil and
              DateTime.compare(now, DateTime.shift(started_at, min_duration)) == :lt

          cond do
            max_exceeded? ->
              refuse(%{
                code:
                  "REFUSED(STATUTORY_CLOCK_EXPIRED): elapsed time exceeds the pinned statutory bound",
                clock: clock,
                elapsed_ms: DateTime.diff(now, started_at, :millisecond),
                bound: max_bound
              })

            min_unmet? ->
              refuse(%{
                code:
                  "REFUSED(STATUTORY_CLOCK_NOT_YET_DUE): elapsed time is below the pinned statutory minimum",
                clock: clock,
                elapsed_ms: DateTime.diff(now, started_at, :millisecond),
                bound: min_bound
              })

            true ->
              :ok
          end
        end

      other ->
        refuse(%{
          code:
            "REFUSED(STATUTORY_NO_TIME_AUTHORITY): no proven start time is available for the elapsed-time comparison",
          clock: clock,
          started_at: other
        })
    end
  end

  defp parse_duration(_clock, _bound_name, nil), do: {:ok, nil}

  defp parse_duration(clock, bound_name, iso) when is_binary(iso) do
    case Duration.from_iso8601(iso) do
      {:ok, duration} ->
        {:ok, duration}

      {:error, reason} ->
        refuse(%{
          code:
            "REFUSED(STATUTORY_DURATION_INVALID): pinned statutory duration is not valid ISO 8601",
          clock: clock,
          bound_name: bound_name,
          bound: iso,
          reason: inspect(reason)
        })
    end
  end

  defp parse_duration(clock, bound_name, other) do
    refuse(%{
      code:
        "REFUSED(STATUTORY_DURATION_INVALID): pinned statutory duration is not valid ISO 8601",
      clock: clock,
      bound_name: bound_name,
      bound: other
    })
  end

  # ---- config ----

  defp posture do
    case Application.get_env(:ash_pplan, __MODULE__, [])[:posture] do
      nil ->
        :disabled

      p when p in @postures ->
        p

      other ->
        raise ArgumentError,
              "invalid statutory gate posture #{inspect(other)}; allowed: #{inspect(@postures)}"
    end
  end

  defp engine do
    mod =
      Application.get_env(:ash_pplan, __MODULE__, [])[:engine] ||
        AshPPlan.Reactor.Durable.StatutoryGate.ConformEngine

    if Code.ensure_loaded?(mod) do
      {:ok, mod}
    else
      {:error, {:engine_module, mod}}
    end
  end

  defp ontology_dir, do: resolve_ontology_dir()

  defp priv_root do
    case priv_candidate_root() do
      nil ->
        :missing

      root ->
        if profile_complete?(root), do: {:ok, root}, else: :missing
    end
  end

  defp priv_candidate_root do
    case :code.priv_dir(:ash_pplan) do
      dir when is_list(dir) or is_binary(dir) -> Path.expand("..", dir)
      {:error, _} -> nil
    end
  end

  defp profile_complete?(root) do
    File.exists?(Path.join([root, "ontology.ttl"])) and
      File.exists?(Path.join([root, "ontology", "shapes.ttl"]))
  end

  defp priv_candidate_paths do
    case priv_candidate_root() do
      nil ->
        [":code.priv_dir(:ash_pplan) is unavailable"]

      root ->
        [Path.join([root, "ontology.ttl"]), Path.join([root, "ontology", "shapes.ttl"])]
    end
  end

  # ---- option parsing ----

  defp clock_iris(names) do
    Enum.map(names, fn
      "http" <> _rest = iri -> iri
      name -> @ns <> name
    end)
  end

  # ---- telemetry + loud disabled ----

  defp emit_disabled_once(clocks) do
    :telemetry.execute(
      [:ash_pplan, :statutory_gate, :disabled],
      %{system_time: Clock.system_time()},
      %{clocks: clocks}
    )

    unless :persistent_term.get(@disabled_key, false) do
      :persistent_term.put(@disabled_key, true)

      Logger.warning(
        "AshPPlan.Reactor.Durable.StatutoryGate is :disabled - statutory clocks #{inspect(clocks)} are NOT enforced at step entry; " <>
          "set config :ash_pplan, AshPPlan.Reactor.Durable.StatutoryGate, posture: :enforce to enable"
      )
    end

    :ok
  end

  defp refuse(detail) do
    :telemetry.execute(
      [:ash_pplan, :statutory_gate, :refused],
      %{system_time: Clock.system_time()},
      %{gate: __MODULE__, detail: detail}
    )

    {:error, {:refused, {:statutory_gate_violation, detail}}}
  end

  defp one_line(out) do
    case out |> String.split("\n") |> Enum.find(:__missing__, &(&1 != "")) do
      :__missing__ -> ""
      line -> String.slice(line, 0, 200)
    end
  end
end
