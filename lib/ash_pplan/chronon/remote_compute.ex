defmodule AshPPlan.Chronon.RemoteCompute.StepSupport do
  @moduledoc false

  @spec execute_leg(map(), map()) :: {:ok, term()} | {:error, term()}
  def execute_leg(leg, context) when is_map(leg) do
    runner = Map.get(leg, :run) || Map.get(leg, :execute) || Map.get(leg, "run") || Map.get(leg, "execute")

    cond do
      is_function(runner, 0) ->
        normalize_step_result(runner.())

      is_function(runner, 1) ->
        normalize_step_result(runner.(context))

      Map.has_key?(leg, :outcome) or Map.has_key?(leg, "outcome") ->
        outcome = Map.get(leg, :outcome, Map.get(leg, "outcome"))
        normalize_step_result(outcome)

      true ->
        {:error, {:"0xE302", %{reason: :missing_leg_executor}}}
    end
  rescue
    exception ->
      {:error, Exception.message(exception)}
  end

  @spec invoke_compensator(map(), :compensate | :undo, term(), map()) :: term()
  def invoke_compensator(leg, phase, payload, context) when is_map(leg) do
    comp =
      if phase == :undo do
        Map.get(leg, :undo) || Map.get(leg, "undo") ||
          Map.get(leg, :compensator) || Map.get(leg, :compensate) ||
          Map.get(leg, "compensator") || Map.get(leg, "compensate")
      else
        Map.get(leg, :compensator) || Map.get(leg, :compensate) ||
          Map.get(leg, "compensator") || Map.get(leg, "compensate")
      end

    case comp do
      fun when is_function(fun, 0) -> fun.()
      fun when is_function(fun, 1) -> fun.(payload)
      fun when is_function(fun, 2) -> fun.(payload, context)
      {m, f, a} when is_atom(m) and is_atom(f) and is_list(a) -> apply(m, f, a ++ [payload])
      _missing -> {:error, {:"0xE302", %{reason: :missing_leg_compensator}}}
    end
  rescue
    exception ->
      {:error, Exception.message(exception)}
  end

  defp normalize_step_result(:ok), do: {:ok, :ok}
  defp normalize_step_result({:ok, val}), do: {:ok, val}
  defp normalize_step_result({:error, _reason} = err), do: err
  defp normalize_step_result(other), do: {:ok, other}
end

defmodule AshPPlan.Chronon.RemoteCompute.LocalLegStep do
  @moduledoc false
  use Reactor.Step

  alias AshPPlan.Chronon.RemoteCompute.StepSupport

  @impl true
  def run(%{leg: leg, collector: collector, ref: ref}, context, _options) do
    case StepSupport.execute_leg(leg, context) do
      {:ok, val} ->
        {:ok, %{leg: :local, result: val}}

      {:error, reason} ->
        send(collector, {ref, {:leg_failed, :local, reason}})
        {:error, reason}
    end
  end

  @impl true
  def compensate(reason, %{leg: leg, collector: collector, ref: ref}, context, _options) do
    comp_res = StepSupport.invoke_compensator(leg, :compensate, reason, context)
    send(collector, {ref, {:compensation, :local, :compensate, reason, comp_res}})

    case comp_res do
      {:error, comp_err} -> {:error, comp_err}
      _ -> :ok
    end
  end

  @impl true
  def undo(value, %{leg: leg, collector: collector, ref: ref}, context, _options) do
    comp_res = StepSupport.invoke_compensator(leg, :undo, value, context)
    send(collector, {ref, {:compensation, :local, :undo, value, comp_res}})

    case comp_res do
      {:error, comp_err} -> {:error, comp_err}
      _ -> :ok
    end
  end
end

defmodule AshPPlan.Chronon.RemoteCompute.RemoteLegStep do
  @moduledoc false
  use Reactor.Step

  alias AshPPlan.Chronon.RemoteCompute.StepSupport

  @impl true
  def run(%{leg: leg, local_result: local_result, collector: collector, ref: ref}, context, _options) do
    enriched_context = Map.put(context, :local_result, local_result)

    case StepSupport.execute_leg(leg, enriched_context) do
      {:ok, val} ->
        {:ok, %{local: local_result, remote: %{leg: :remote, result: val}}}

      {:error, reason} ->
        send(collector, {ref, {:leg_failed, :remote, reason}})
        {:error, reason}
    end
  end

  @impl true
  def compensate(reason, %{leg: leg, collector: collector, ref: ref}, context, _options) do
    comp_res = StepSupport.invoke_compensator(leg, :compensate, reason, context)
    send(collector, {ref, {:compensation, :remote, :compensate, reason, comp_res}})

    case comp_res do
      {:error, comp_err} -> {:error, comp_err}
      _ -> :ok
    end
  end

  @impl true
  def undo(value, %{leg: leg, collector: collector, ref: ref}, context, _options) do
    comp_res = StepSupport.invoke_compensator(leg, :undo, value, context)
    send(collector, {ref, {:compensation, :remote, :undo, value, comp_res}})

    case comp_res do
      {:error, comp_err} -> {:error, comp_err}
      _ -> :ok
    end
  end
end

defmodule AshPPlan.Chronon.RemoteCompute.DualWitnessReactor do
  @moduledoc false
  use Reactor

  input :local_leg
  input :remote_leg
  input :collector
  input :ref

  step :local_witness, AshPPlan.Chronon.RemoteCompute.LocalLegStep do
    argument :leg, input(:local_leg)
    argument :collector, input(:collector)
    argument :ref, input(:ref)
  end

  step :remote_witness, AshPPlan.Chronon.RemoteCompute.RemoteLegStep do
    argument :leg, input(:remote_leg)
    argument :local_result, result(:local_witness)
    argument :collector, input(:collector)
    argument :ref, input(:ref)
  end

  return :remote_witness
end

defmodule AshPPlan.Chronon.RemoteCompute do
  @moduledoc """
  Axis 2 HFP2 control-plane planner, deterministic 1-prompt envelope builder,
  pure-Elixir `[receipt_meta]` TOML parser/verifier, dual-witness `Reactor` saga
  (`DualWitnessReactor`), and 5-stage `AshPPlan.AutonomicLoop` + `AshPPlan.Loop0xAuto`
  validator (`0xE546 -> 0xE10C`, `0xE547 -> 0xE201`).

  Contains ZERO PTY execution (`Port.open` / `script`) and ZERO `:os.cmd` calls;
  all remote PTY execution routes exclusively to `~/zcode-cli/bin/zcode-remote-agent.ts`.
  """

  alias AshPPlan.AutonomicLoop
  alias AshPPlan.Chronon.RemoteCompute.DualWitnessReactor
  alias AshPPlan.Loop0xAuto

  @default_schema "sjira-remote-compute-receipt/v26.12.31"
  @default_calver "v26.12.31"
  @default_target_repo "/Users/sac/ash_pplan"
  @default_script "env -i HOME=/Users/sac LANG=C.UTF-8 LC_ALL=C.UTF-8 PATH=/opt/homebrew/opt/elixir/bin:/opt/homebrew/opt/erlang/bin:/Users/sac/.local/bin:/Users/sac/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin /bin/echo OK"
  @default_agy_bin "/Users/sac/.local/bin/agy"
  @default_bun_bin "/opt/homebrew/bin/bun"
  @canonical_zcode_entrypoint "/Users/sac/zcode-cli/bin/zcode-remote-agent.ts"
  @default_max_tau_ms 900_000
  @kingman_max_utilization 0.80

  @sha512_regex ~r/\Asha512:[0-9a-f]{128}\z/
  @sha1_hex_regex ~r/\A[0-9a-f]{40}\z/i
  @guarded_code_regex ~r/\b0x(?:E549|E605|E546|E547)\b/i
  @anti_cheat_pass_regex ~r/(?:0\s+blocking|blocking\s*=\s*0)/i
  @anti_cheat_fail_regex ~r/\b(?:FAIL|FAILED|ERROR|REFUSED|BLOCKED|NONZERO|VIOLATION)\b/i
  @allowed_standings ["PARTIAL_ALIVE", "REFUSED", "BLOCKED"]

  @forbidden_exec_tokens [
    ":" <> "os.cmd",
    "os." <> "cmd",
    ":" <> "erlang.open_port",
    "erlang." <> "open_port",
    "Port." <> "open",
    "/usr/bin/" <> "script"
  ]

  @allowed_leg_keys MapSet.new([
                      :name,
                      :kind,
                      :run,
                      :execute,
                      :outcome,
                      :compensate,
                      :compensator,
                      :undo,
                      :shacl_closed,
                      :target_repo,
                      :script,
                      :prompt,
                      :sha512,
                      :tau_ms,
                      :gamma_ep,
                      :explore,
                      :req_gamma,
                      :metadata,
                      :id,
                      :description,
                      "name",
                      "kind",
                      "run",
                      "execute",
                      "outcome",
                      "compensate",
                      "compensator",
                      "undo",
                      "shacl_closed",
                      "target_repo",
                      "script",
                      "prompt",
                      "sha512",
                      "tau_ms",
                      "gamma_ep",
                      "explore",
                      "req_gamma",
                      "metadata",
                      "id",
                      "description"
                    ])

  @doc """
  Builds a minimal 1-prompt envelope instructing execution of 1 deterministic `env -i`
  command (`opts[:script]` or `opts[:command]`) and emitting ONLY pure-TOML `[receipt_meta]`.
  """
  @spec build_prompt(keyword() | map()) :: String.t()
  def build_prompt(opts \\ []) when is_list(opts) or is_map(opts) do
    script = get_opt(opts, :script, nil) || get_opt(opts, :command, @default_script)
    target_repo = get_opt(opts, :target_repo, nil) || get_opt(opts, :repo, @default_target_repo)
    schema = get_opt(opts, :schema, @default_schema)
    calver = get_opt(opts, :calver, @default_calver)

    """
    Execute strictly one deterministic env -i command in #{target_repo}:
    #{script}

    Emit ONLY a single fenced ```toml block containing [receipt_meta] (and optional [gates.*] sub-tables using gate_status).
    Rules:
    - Required [receipt_meta] schema="#{schema}", calver="#{calver}", ga_eligible=false, pushed=false, dcat=false, seal_type="SHA-512-CHAIN-PHASE0", crypto_mode="SHA-512-CHAIN-PHASE0", extraction_mode="PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT".
    - Include receipt_id, timestamp_utc, target_repo, baseline_head (40-hex), status/standing ("PARTIAL_ALIVE"|"REFUSED"|"BLOCKED"), verifier_script, pos_passed, rw_passed, anti_cheat_scan, storage_durability_note, and full 128-hex sha512: artifact_sha512.
    - Never place status or standing keys in sub-tables outside [receipt_meta].
    - Never emit a projection_seal table, prose narrative, or reserved codes.
    """
    |> String.trim()
  end

  @doc """
  Plans an Axis 2 HFP2 compute-routing envelope (`gamma_ep == 0`, `explore == false`,
  `req_gamma == 0`, bounded `tau_ms`, Kingman `utilization <= 0.80`, zero ad-hoc
  `:os.cmd` / `open_port`), routing the remote leg strictly to the canonical
  `~/zcode-cli/bin/zcode-remote-agent.ts` PTY seam.
  """
  @spec route_compute_plan(keyword() | map()) :: {:ok, map()} | {:error, {atom(), map()}}
  def route_compute_plan(plan \\ [])

  def route_compute_plan(plan) when (is_list(plan) or is_map(plan)) and not is_struct(plan) do
    if is_list(plan) and not Keyword.keyword?(plan) do
      {:error, {:"0xE101", %{reason: :invalid_compute_plan}}}
    else
      with :ok <- check_zero_explore_constraints(plan),
           :ok <- check_quarantine_graph(plan),
           :ok <- check_no_adhoc_exec(plan),
           {:ok, tau_ms, max_tau_ms, utilization} <- check_tau_and_kingman(plan),
           {:ok, prompt} <- resolve_plan_prompt(plan),
           {:ok, remote_argv} <- build_remote_agent_argv(prompt, plan),
           {:ok, entrypoint} <- resolve_canonical_entrypoint(plan) do
        legs = get_opt(plan, :legs, [])
        bun_bin = get_opt(plan, :bun_bin, @default_bun_bin)
        zcode_argv = [bun_bin, entrypoint, "--exec", "--prompt", prompt]

        {:ok,
         %{
           axis: :axis_2_hfp2_control_plane,
           pty_transport_owner: :zcode_cli,
           canonical_entrypoint: entrypoint,
           bun_bin: bun_bin,
           gamma_ep: 0,
           explore: false,
           req_gamma: 0,
           tau_ms: tau_ms,
           max_tau_ms: max_tau_ms,
           utilization: utilization,
           legs: legs,
           prompt: prompt,
           remote_argv: remote_argv,
           zcode_argv: zcode_argv,
           standing: "PARTIAL_ALIVE",
           ga_eligible: false
         }}
      end
    end
  end

  def route_compute_plan(_plan) do
    {:error, {:"0xE101", %{reason: :invalid_compute_plan}}}
  end

  @doc """
  Executes a dual-witness `Reactor` saga (`DualWitnessReactor` with `LocalLegStep` and
  `RemoteLegStep`) over `local_leg` and `remote_leg`.

  Enforces closed-world SHACL leg contracts and required compensators pre-run (`0xE302`),
  invokes `Reactor.run/2`, and triggers reverse compensation (`compensate/4` + `undo/4`)
  when either leg fails.
  """
  @spec run_dual_witness_saga(keyword() | map()) :: {:ok, map()} | {:error, {atom(), map()}}
  def run_dual_witness_saga(spec \\ %{})

  def run_dual_witness_saga(spec) when (is_list(spec) or is_map(spec)) and not is_struct(spec) do
    if is_list(spec) and not Keyword.keyword?(spec) do
      {:error, {:"0xE101", %{reason: :invalid_saga_spec}}}
    else
      with :ok <- check_zero_explore_constraints(spec),
           :ok <- check_quarantine_graph(spec),
           :ok <- check_no_adhoc_exec(spec),
           {:ok, _tau_ms, _max_tau_ms, _util} <- check_tau_and_kingman(spec),
           {:ok, local_leg} <- validate_witness_leg(spec, :local),
           {:ok, remote_leg} <- validate_witness_leg(spec, :remote) do
        ref = make_ref()

        inputs = %{
          local_leg: local_leg,
          remote_leg: remote_leg,
          collector: self(),
          ref: ref
        }

        {:ok, _} = Application.ensure_all_started(:reactor)
        reactor_result = Reactor.run(DualWitnessReactor, inputs, %{}, async?: false)
        events = drain_reactor_events(ref, [])

        compensations =
          Enum.flat_map(events, fn
            {:compensation, leg, phase, payload, comp_res} ->
              [%{leg: leg, phase: phase, payload: payload, result: comp_res}]

            _other ->
              []
          end)

        failure_info =
          Enum.find_value(events, fn
            {:leg_failed, leg, reason} -> {leg, reason}
            _other -> nil
          end)

        case reactor_result do
          {:ok, %{local: local_res, remote: remote_res}} ->
            {:ok,
             %{
               status: :admitted,
               local: local_res,
               remote: remote_res,
               compensations: compensations,
               standing: "PARTIAL_ALIVE",
               ga_eligible: false
             }}

          {:error, reactor_error} ->
            {failed_leg, failure_reason} = failure_info || {:unknown, reactor_error}

            {:error,
             {:"0xE845",
              %{
                reason: :dual_witness_leg_failed,
                failed_leg: failed_leg,
                failure_reason: failure_reason,
                compensations: compensations,
                compensated: compensations != []
              }}}

          {:halted, _halted_reactor} ->
            {:error,
             {:"0xE845",
              %{
                reason: :dual_witness_saga_halted,
                compensations: compensations
              }}}
        end
      end
    end
  end

  def run_dual_witness_saga(_spec) do
    {:error, {:"0xE101", %{reason: :invalid_saga_spec}}}
  end

  @doc """
  Parses and fail-closed verifies a pure-TOML `[receipt_meta]` payload (raw or fenced
  ` ```toml ... ``` `).
  """
  @spec parse_and_verify_receipt(term(), keyword() | map()) ::
          {:ok, %{receipt_meta: map(), gates: map(), tables: map()}}
          | {:error, {atom(), map()}}
  def parse_and_verify_receipt(text, opts \\ [])

  def parse_and_verify_receipt(text, opts)
      when is_binary(text) and (is_list(opts) or is_map(opts)) do
    normalized = normalize_output(text)
    toml_text = extract_toml_block(normalized)

    with :ok <- reject_projection_seal_text(normalized),
         :ok <- reject_projection_seal_text(toml_text),
         :ok <- reject_guarded_codes(toml_text),
         {:ok, tables, table_paths} <- parse_toml(toml_text),
         :ok <- reject_projection_seal_table(tables, table_paths),
         {:ok, receipt_meta} <- fetch_receipt_meta(tables),
         :ok <- check_subtable_hygiene(tables, table_paths),
         :ok <- verify_receipt_meta(receipt_meta),
         :ok <- verify_all_sha512_fields(tables) do
      gates = Map.get(tables, "gates", %{})
      {:ok, %{receipt_meta: receipt_meta, gates: gates, tables: tables}}
    end
  end

  def parse_and_verify_receipt(_text, _opts) do
    {:error, {:"0xE101", %{reason: :invalid_receipt_input}}}
  end

  @doc """
  Runs deterministic 5-stage loop validation (`1..5`) using
  `AshPPlan.AutonomicLoop.validate_transition/5` and `AshPPlan.Loop0xAuto`, mapping
  internal `0xE546` / `0xE547` refusals to `0xE10C` / `0xE201` at the `sjira` boundary.
  """
  @spec plan_loop(keyword() | map()) :: {:ok, map()} | {:error, {atom(), map()}}
  def plan_loop(opts \\ [])

  def plan_loop(opts) when (is_list(opts) or is_map(opts)) and not is_struct(opts) do
    epoch = get_opt(opts, :epoch, 1)
    next_epoch = get_opt(opts, :next_epoch, if(is_integer(epoch), do: epoch + 1, else: 2))
    kappa = get_opt(opts, :kappa, AutonomicLoop.kappa_verdicts().admit)
    wip = get_opt(opts, :wip, Loop0xAuto.wip_ceiling())
    replan_depth = get_opt(opts, :replan_depth, 0)
    genesis_digest = get_opt(opts, :genesis_digest, Loop0xAuto.genesis_digest())

    from_stage = get_opt(opts, :from_stage, nil)
    to_stage = get_opt(opts, :to_stage, nil)

    default_transitions =
      if has_opt?(opts, :from_stage) or has_opt?(opts, :to_stage) do
        probe_from_epoch = get_opt(opts, :from_epoch, epoch)

        probe_to_epoch =
          get_opt(
            opts,
            :to_epoch,
            if(from_stage == 5 and to_stage == 1, do: next_epoch, else: probe_from_epoch)
          )

        [{from_stage, to_stage, probe_from_epoch, probe_to_epoch, kappa}]
      else
        [
          {1, 2, epoch, epoch, kappa},
          {2, 3, epoch, epoch, kappa},
          {3, 4, epoch, epoch, kappa},
          {4, 5, epoch, epoch, kappa},
          {5, 1, epoch, next_epoch, kappa}
        ]
      end

    transitions = get_opt(opts, :transitions, default_transitions)
    prompt = build_prompt(opts)

    with :ok <- validate_autonomic_transitions(transitions),
         {:ok, chain_entries} <-
           build_loop_0xauto_chain(epoch, next_epoch, wip, replan_depth, genesis_digest),
         {:ok, chain_summary} <- verify_loop_0xauto_chain(chain_entries, genesis_digest),
         {:ok, argv} <- build_remote_agent_argv(prompt, opts) do
      {:ok,
       %{
         contract_version: AutonomicLoop.contract_version(),
         loop_version: Loop0xAuto.version(),
         stages: [1, 2, 3, 4, 5],
         transitions: transitions,
         epoch: epoch,
         next_epoch: next_epoch,
         kappa: kappa,
         wip_ceiling: Loop0xAuto.wip_ceiling(),
         chain_summary: chain_summary,
         head_digest: chain_summary.head_digest,
         prompt: prompt,
         argv: argv,
         canonical_entrypoint: @canonical_zcode_entrypoint,
         standing: "PARTIAL_ALIVE",
         ga_eligible: false
       }}
    end
  end

  def plan_loop(_opts) do
    {:error, {:"0xE101", %{reason: :invalid_options}}}
  end

  # --- HFP2 routing & SHACL closed-world guards ---

  defp check_zero_explore_constraints(opts) do
    gamma_ep = get_opt(opts, :gamma_ep, 0)
    explore = get_opt(opts, :explore, false)
    req_gamma = get_opt(opts, :req_gamma, 0)

    if gamma_ep == 0 and explore == false and req_gamma == 0 do
      :ok
    else
      {:error,
       {:"0xE550",
        %{
          reason: :explore_hold_gamma_ep_zero,
          gamma_ep: gamma_ep,
          explore: explore,
          req_gamma: req_gamma
        }}}
    end
  end

  defp check_quarantine_graph(opts) do
    source_graph = get_opt(opts, :source_graph, nil)

    if source_graph in [:g_quarantine, "G_QUARANTINE", "g_quarantine"] do
      {:error,
       {:"0xE409",
        %{
          reason: :quarantine_graph_forbidden,
          source_graph: source_graph
        }}}
    else
      :ok
    end
  end

  defp check_tau_and_kingman(opts) do
    raw_max_tau = get_opt(opts, :max_tau_ms, @default_max_tau_ms)

    if not is_integer(raw_max_tau) or raw_max_tau <= 0 do
      {:error, {:"0xE210", %{reason: :unbounded_tau_or_kingman_exceeded, max_tau_ms: raw_max_tau}}}
    else
      raw_tau =
        if has_opt?(opts, :tau_ms) do
          get_opt(opts, :tau_ms, nil)
        else
          if has_opt?(opts, :tau) do
            get_opt(opts, :tau, nil)
          else
            min(@default_max_tau_ms, raw_max_tau)
          end
        end

      utilization = get_opt(opts, :utilization, nil)

      cond do
        not is_integer(raw_tau) or raw_tau <= 0 or raw_tau > raw_max_tau ->
          {:error,
           {:"0xE210",
            %{
              reason: :unbounded_tau_or_kingman_exceeded,
              tau_ms: raw_tau,
              max_tau_ms: raw_max_tau
            }}}

        not is_nil(utilization) and
            (not is_number(utilization) or utilization < 0 or utilization > @kingman_max_utilization) ->
          {:error,
           {:"0xE210",
            %{
              reason: :unbounded_tau_or_kingman_exceeded,
              utilization: utilization,
              max_utilization: @kingman_max_utilization
            }}}

        true ->
          {:ok, raw_tau, raw_max_tau, utilization}
      end
    end
  end

  defp check_no_adhoc_exec(term) do
    case find_forbidden_exec(term) do
      :ok ->
        :ok

      {:forbidden, match_desc} ->
        {:error, {:"0xE302", %{reason: :ad_hoc_os_cmd_forbidden, match: match_desc}}}
    end
  end

  defp find_forbidden_exec(val) when is_function(val) do
    info = Function.info(val)
    mod = Keyword.get(info, :module)
    name = Keyword.get(info, :name)

    if (mod == :os and name == :cmd) or (mod == :erlang and name == :open_port) do
      {:forbidden, "#{mod}.#{name}"}
    else
      :ok
    end
  end

  defp find_forbidden_exec(val) when is_binary(val) do
    if Enum.any?(@forbidden_exec_tokens, &String.contains?(val, &1)) do
      {:forbidden, val}
    else
      :ok
    end
  end

  defp find_forbidden_exec(val) when is_atom(val) do
    s = Atom.to_string(val)

    if Enum.any?(@forbidden_exec_tokens, &String.contains?(s, &1)) or val == :os_cmd do
      {:forbidden, s}
    else
      :ok
    end
  end

  defp find_forbidden_exec({:os, :cmd}), do: {:forbidden, "os.cmd"}
  defp find_forbidden_exec({:os, :cmd, _}), do: {:forbidden, "os.cmd"}
  defp find_forbidden_exec({:erlang, :open_port}), do: {:forbidden, "erlang.open_port"}
  defp find_forbidden_exec({:erlang, :open_port, _}), do: {:forbidden, "erlang.open_port"}
  defp find_forbidden_exec({:., _, [:os, :cmd]}), do: {:forbidden, "os.cmd"}
  defp find_forbidden_exec({:., _, [:erlang, :open_port]}), do: {:forbidden, "erlang.open_port"}

  defp find_forbidden_exec(val) when is_tuple(val) do
    val |> Tuple.to_list() |> find_forbidden_exec_in_enum()
  end

  defp find_forbidden_exec(val) when is_list(val) do
    find_forbidden_exec_in_enum(val)
  end

  defp find_forbidden_exec(val) when is_map(val) and not is_struct(val) do
    val
    |> Map.to_list()
    |> find_forbidden_exec_in_enum()
  end

  defp find_forbidden_exec(_other), do: :ok

  defp find_forbidden_exec_in_enum(items) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case find_forbidden_exec(item) do
        :ok -> {:cont, :ok}
        {:forbidden, _} = hit -> {:halt, hit}
      end
    end)
  end

  defp resolve_plan_prompt(plan) do
    if has_opt?(plan, :prompt) do
      case get_opt(plan, :prompt, nil) do
        p when is_binary(p) ->
          if String.trim(p) != "" do
            {:ok, p}
          else
            {:error, {:"0xE845", %{reason: :invalid_prompt}}}
          end

        _other ->
          {:error, {:"0xE845", %{reason: :invalid_prompt}}}
      end
    else
      {:ok, build_prompt(plan)}
    end
  end

  defp resolve_canonical_entrypoint(plan) do
    entrypoint =
      get_opt(plan, :canonical_entrypoint, nil) ||
        get_opt(plan, :zcode_remote_bin, @canonical_zcode_entrypoint)

    if is_binary(entrypoint) and String.ends_with?(entrypoint, "zcode-remote-agent.ts") do
      {:ok, entrypoint}
    else
      {:error, {:"0xE864", %{reason: :non_canonical_pty_entrypoint, entrypoint: entrypoint}}}
    end
  end

  defp build_remote_agent_argv(prompt, opts)
       when is_binary(prompt) and (is_list(opts) or is_map(opts)) do
    if String.trim(prompt) == "" do
      {:error, {:"0xE845", %{reason: :invalid_prompt}}}
    else
      agy_bin = get_opt(opts, :agy_bin, @default_agy_bin)
      print_flag = get_opt(opts, :print, false)
      extra_args = get_opt(opts, :extra_args, [])

      cond do
        not is_binary(agy_bin) or String.trim(agy_bin) == "" ->
          {:error, {:"0xE845", %{reason: :invalid_agy_bin}}}

        print_flag == true ->
          {:error, {:"0xE845", %{reason: :remote_agent_print_unsupported}}}

        not is_list(extra_args) or not Enum.all?(extra_args, &is_binary/1) ->
          {:error, {:"0xE845", %{reason: :invalid_extra_args}}}

        Enum.any?(extra_args, &print_arg?/1) ->
          {:error, {:"0xE845", %{reason: :remote_agent_print_unsupported}}}

        true ->
          optional_flags =
            []
            |> maybe_append_flag("--project", get_opt(opts, :project, nil))
            |> maybe_append_flag("--agent", get_opt(opts, :agent, nil))
            |> maybe_append_flag("--effort", get_opt(opts, :effort, nil))

          {:ok, [agy_bin, "--remote-agent", "-i", prompt | optional_flags ++ extra_args]}
      end
    end
  end

  defp print_arg?("-p"), do: true
  defp print_arg?("--print"), do: true

  defp print_arg?(arg) when is_binary(arg),
    do: String.starts_with?(arg, "--print=") or String.starts_with?(arg, "-p=")

  defp print_arg?(_), do: false

  defp maybe_append_flag(acc, _flag, nil), do: acc

  defp maybe_append_flag(acc, flag, value)
       when is_binary(value) or is_atom(value) or is_integer(value) do
    str = to_string(value)
    if str == "", do: acc, else: acc ++ [flag, str]
  end

  defp maybe_append_flag(acc, _flag, _other), do: acc

  defp validate_witness_leg(spec, side) do
    leg =
      case side do
        :local -> get_opt(spec, :local_leg, nil) || get_opt(spec, :local, nil)
        :remote -> get_opt(spec, :remote_leg, nil) || get_opt(spec, :remote, nil)
      end

    cond do
      not is_map(leg) or is_struct(leg) ->
        {:error, {:"0xE302", %{reason: :closed_world_shacl_violation, leg: side, detail: :missing_or_invalid_leg}}}

      Map.get(leg, :shacl_closed) == false or Map.get(leg, "shacl_closed") == false ->
        {:error, {:"0xE302", %{reason: :closed_world_shacl_violation, leg: side, detail: :open_world_forbidden}}}

      true ->
        unknown_keys =
          leg
          |> Map.keys()
          |> Enum.reject(&MapSet.member?(@allowed_leg_keys, &1))

        has_executor =
          Map.has_key?(leg, :run) or Map.has_key?(leg, :execute) or Map.has_key?(leg, :outcome) or
            Map.has_key?(leg, "run") or Map.has_key?(leg, "execute") or Map.has_key?(leg, "outcome")

        comp =
          Map.get(leg, :compensator) || Map.get(leg, :compensate) ||
            Map.get(leg, "compensator") || Map.get(leg, "compensate")

        sha512_val = Map.get(leg, :sha512) || Map.get(leg, "sha512")

        cond do
          unknown_keys != [] ->
            {:error,
             {:"0xE302",
              %{
                reason: :closed_world_shacl_violation,
                leg: side,
                unknown_keys: unknown_keys
              }}}

          not has_executor ->
            {:error,
             {:"0xE302",
              %{
                reason: :closed_world_shacl_violation,
                leg: side,
                missing: :run_or_outcome
              }}}

          not valid_compensator?(comp) ->
            {:error, {:"0xE302", %{reason: :missing_leg_compensator, leg: side}}}

          not is_nil(sha512_val) and not (is_binary(sha512_val) and Regex.match?(@sha512_regex, sha512_val)) ->
            {:error, {:"0xE820", %{reason: :invalid_sha512_digest, leg: side, value: sha512_val}}}

          true ->
            {:ok, leg}
        end
    end
  end

  defp valid_compensator?(comp)
       when is_function(comp, 0) or is_function(comp, 1) or is_function(comp, 2),
       do: true

  defp valid_compensator?({m, f, a}) when is_atom(m) and is_atom(f) and is_list(a), do: true
  defp valid_compensator?(_), do: false

  defp drain_reactor_events(ref, acc) do
    receive do
      {^ref, event} -> drain_reactor_events(ref, [event | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # --- 5-stage AutonomicLoop & Loop0xAuto ---

  defp validate_autonomic_transitions(transitions) when is_list(transitions) and transitions != [] do
    Enum.reduce_while(transitions, :ok, fn
      {from_stage, to_stage, from_epoch, to_epoch, kappa}, :ok ->
        case AutonomicLoop.validate_transition(from_stage, to_stage, from_epoch, to_epoch, kappa) do
          :ok ->
            {:cont, :ok}

          {:error, code} ->
            {:halt,
             {:error,
              map_autonomic_refusal(code, %{
                from_stage: from_stage,
                to_stage: to_stage,
                from_epoch: from_epoch,
                to_epoch: to_epoch,
                kappa: kappa
              })}}
        end

      _malformed, :ok ->
        {:halt, {:error, {:"0xE101", %{reason: :malformed_transition_tuple}}}}
    end)
  end

  defp validate_autonomic_transitions(_invalid) do
    {:error, {:"0xE101", %{reason: :invalid_transitions}}}
  end

  defp map_autonomic_refusal(0xE546, ctx),
    do: {:"0xE10C", Map.put(ctx, :reason, :epoch_replay_or_zero)}

  defp map_autonomic_refusal(0xE547, ctx),
    do: {:"0xE201", Map.put(ctx, :reason, :broken_causal_link)}

  defp map_autonomic_refusal(0xE501, ctx),
    do: {:"0xE101", Map.put(ctx, :reason, :invalid_loop_envelope)}

  defp map_autonomic_refusal(0xE812, ctx),
    do: {:"0xE812", Map.put(ctx, :reason, :kappa_admit_required)}

  defp build_loop_0xauto_chain(epoch, next_epoch, wip, replan_depth, genesis_digest)
       when is_integer(epoch) and epoch >= 0 and is_integer(next_epoch) and next_epoch >= 0 and
              is_integer(wip) and wip >= 0 and is_integer(replan_depth) and replan_depth >= 0 do
    steps = [
      {:sense, :ingest, epoch},
      {:ingest, :validate, epoch},
      {:validate, :mutate, epoch},
      {:mutate, :verify, epoch},
      {:verify, :commit, epoch},
      {:commit, :sense, next_epoch}
    ]

    Enum.reduce_while(steps, {:ok, {genesis_digest, []}}, fn {from, to, step_epoch},
                                                             {:ok, {prev, acc}} ->
      base_entry = %{
        from: from,
        to: to,
        wip: wip,
        replan_depth: replan_depth,
        epoch: step_epoch,
        prev_digest: prev
      }

      case Loop0xAuto.compute_digest(base_entry, prev) do
        {:ok, digest} ->
          entry = Map.put(base_entry, :digest, digest)
          {:cont, {:ok, {digest, [entry | acc]}}}

        {:error, reason} ->
          {:halt, {:error, map_loop0xauto_refusal(reason)}}
      end
    end)
    |> case do
      {:ok, {_head, rev_entries}} -> {:ok, Enum.reverse(rev_entries)}
      error -> error
    end
  end

  defp build_loop_0xauto_chain(_epoch, _next_epoch, _wip, _replan_depth, _genesis_digest) do
    {:error, {:"0xE101", %{reason: :invalid_loop_parameters}}}
  end

  defp verify_loop_0xauto_chain(entries, genesis_digest) do
    case Loop0xAuto.verify_chain(entries, genesis_digest: genesis_digest) do
      {:ok, summary} -> {:ok, summary}
      {:error, reason} -> {:error, map_loop0xauto_refusal(reason)}
    end
  end

  defp map_loop0xauto_refusal(:wip_ceiling_exceeded),
    do: {:"0xE817", %{reason: :wip_ceiling_exceeded}}

  defp map_loop0xauto_refusal(:replan_depth_exceeded),
    do: {:"0xE817", %{reason: :replan_depth_exceeded}}

  defp map_loop0xauto_refusal(:epoch_regression),
    do: {:"0xE10C", %{reason: :epoch_regression}}

  defp map_loop0xauto_refusal(:illegal_transition),
    do: {:"0xE201", %{reason: :illegal_transition}}

  defp map_loop0xauto_refusal(reason) when reason in [:broken_chain, :digest_mismatch],
    do: {:"0xE811", %{reason: reason}}

  defp map_loop0xauto_refusal(reason),
    do: {:"0xE101", %{reason: reason}}

  # --- Output normalization & receipt verification ---

  defp normalize_output(raw_binary) when is_binary(raw_binary) do
    raw_binary
    |> strip_leading_eot_echo()
    |> String.replace(<<0x5E, 0x44, 0x08, 0x08>>, "")
    |> then(&Regex.replace(~r/\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)/, &1, ""))
    |> then(&Regex.replace(~r/\x1B\[[0-?]*[ -\/]*[@-~]/, &1, ""))
    |> then(&Regex.replace(~r/\x1B\([0-9A-Za-z]/, &1, ""))
    |> then(&Regex.replace(~r/\x1B[@-Z\\^_-]/, &1, ""))
    |> then(&Regex.replace(~r/\r+\n/, &1, "\n"))
  end

  defp strip_leading_eot_echo(<<0x5E, 0x44, 0x08, 0x08, rest::binary>>),
    do: strip_leading_eot_echo(rest)

  defp strip_leading_eot_echo(other), do: other

  defp extract_toml_block(text) do
    toml_fences =
      Regex.scan(~r/```toml[ \t]*\n(.*?)```/s, text, capture: :all_but_first)
      |> Enum.map(&hd/1)

    case Enum.find(toml_fences, &String.contains?(&1, "[receipt_meta]")) ||
           List.first(toml_fences) do
      nil ->
        generic_fences =
          Regex.scan(~r/```[a-zA-Z0-9_-]*[ \t]*\n(.*?)```/s, text, capture: :all_but_first)
          |> Enum.map(&hd/1)

        Enum.find(generic_fences, &String.contains?(&1, "[receipt_meta]")) ||
          slice_from_receipt_meta(text)

      found ->
        found
    end
  end

  defp slice_from_receipt_meta(text) do
    case :binary.match(text, "[receipt_meta]") do
      {idx, _len} -> binary_part(text, idx, byte_size(text) - idx)
      :nomatch -> text
    end
  end

  defp reject_projection_seal_text(toml_text) do
    if Regex.match?(~r/^\s*\[projection_seal(?:\]|\s*\])/m, toml_text) or
         Regex.match?(~r/^\s*\[projection_seal\./m, toml_text) do
      {:error, {:"0xE811", %{reason: :projection_seal_forbidden}}}
    else
      :ok
    end
  end

  defp reject_projection_seal_table(tables, table_paths) do
    if Map.has_key?(tables, "projection_seal") or
         Enum.any?(table_paths, &(&1 == ["projection_seal"] or hd(&1) == "projection_seal")) do
      {:error, {:"0xE811", %{reason: :projection_seal_forbidden}}}
    else
      :ok
    end
  end

  defp reject_guarded_codes(toml_text) do
    case Regex.scan(@guarded_code_regex, toml_text) do
      [] ->
        :ok

      matches ->
        codes = matches |> List.flatten() |> Enum.uniq()
        {:error, {:"0xE620", %{reason: :guarded_code_leak, codes: codes}}}
    end
  end

  defp fetch_receipt_meta(tables) do
    case Map.fetch(tables, "receipt_meta") do
      {:ok, meta} when is_map(meta) -> {:ok, meta}
      _ -> {:error, {:"0xE812", %{reason: :missing_receipt_meta}}}
    end
  end

  defp check_subtable_hygiene(tables, table_paths) do
    Enum.reduce_while(table_paths, :ok, fn path, :ok ->
      if path == ["receipt_meta"] do
        {:cont, :ok}
      else
        sub = get_in(tables, path)

        case find_subtable_standing_key(sub, Enum.join(path, ".")) do
          :ok -> {:cont, :ok}
          err -> {:halt, err}
        end
      end
    end)
  end

  defp find_subtable_standing_key(map, table_name) when is_map(map) do
    cond do
      Map.has_key?(map, "status") ->
        {:error, {:"0xE101", %{reason: :ac_claim_023_subtable_key, table: table_name, key: "status"}}}

      Map.has_key?(map, "standing") ->
        {:error,
         {:"0xE101", %{reason: :ac_claim_023_subtable_key, table: table_name, key: "standing"}}}

      true ->
        Enum.reduce_while(map, :ok, fn
          {k, v}, :ok when is_map(v) ->
            case find_subtable_standing_key(v, "#{table_name}.#{k}") do
              :ok -> {:cont, :ok}
              err -> {:halt, err}
            end

          _, :ok ->
            {:cont, :ok}
        end)
    end
  end

  defp find_subtable_standing_key(_, _), do: :ok

  defp verify_receipt_meta(meta) do
    with :ok <-
           require_non_empty_strings(meta, [
             "receipt_id",
             "schema",
             "calver",
             "timestamp_utc",
             "target_repo",
             "baseline_head",
             "verifier_script",
             "anti_cheat_scan",
             "storage_durability_note"
           ]),
         :ok <- verify_baseline_head(meta["baseline_head"]),
         :ok <- verify_standing(meta),
         :ok <- verify_exact_string_field(meta, "seal_type", "SHA-512-CHAIN-PHASE0"),
         :ok <- verify_exact_string_field(meta, "crypto_mode", "SHA-512-CHAIN-PHASE0"),
         :ok <-
           verify_exact_string_field(
             meta,
             "extraction_mode",
             "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"
           ),
         :ok <- verify_bool_false(meta, "ga_eligible"),
         :ok <- verify_bool_false(meta, "pushed"),
         :ok <- verify_bool_false(meta, "dcat"),
         :ok <- verify_bool_true(meta, "pos_passed"),
         :ok <- verify_bool_true(meta, "rw_passed"),
         :ok <- verify_anti_cheat_scan(meta["anti_cheat_scan"]),
         :ok <- require_at_least_one_sha512(meta) do
      :ok
    end
  end

  defp require_non_empty_strings(meta, keys) do
    Enum.reduce_while(keys, :ok, fn key, :ok ->
      case Map.fetch(meta, key) do
        {:ok, val} when is_binary(val) ->
          if String.trim(val) != "" do
            {:cont, :ok}
          else
            {:halt, {:error, {:"0xE101", %{reason: :empty_required_key, key: key}}}}
          end

        {:ok, _wrong_type} ->
          {:halt, {:error, {:"0xE101", %{reason: :mistyped_required_key, key: key}}}}

        :error ->
          {:halt, {:error, {:"0xE101", %{reason: :missing_required_key, key: key}}}}
      end
    end)
  end

  defp verify_baseline_head(head) when is_binary(head) do
    if Regex.match?(@sha1_hex_regex, head) do
      :ok
    else
      {:error, {:"0xE101", %{reason: :invalid_baseline_head, baseline_head: head}}}
    end
  end

  defp verify_standing(meta) do
    status = Map.get(meta, "status")
    standing = Map.get(meta, "standing")

    cond do
      is_nil(status) and is_nil(standing) ->
        {:error, {:"0xE101", %{reason: :missing_required_key, key: "standing"}}}

      (not is_nil(status) and not is_binary(status)) or
          (not is_nil(standing) and not is_binary(standing)) ->
        {:error, {:"0xE101", %{reason: :mistyped_required_key, key: "standing"}}}

      status == "ALIVE" or standing == "ALIVE" ->
        {:error, {:"0xE620", %{reason: :ungrounded_alive_claim}}}

      (is_binary(status) and status not in @allowed_standings) or
          (is_binary(standing) and standing not in @allowed_standings) ->
        {:error, {:"0xE101", %{reason: :invalid_standing, status: status, standing: standing}}}

      true ->
        :ok
    end
  end

  defp verify_exact_string_field(meta, key, expected) do
    case Map.fetch(meta, key) do
      {:ok, ^expected} ->
        :ok

      {:ok, val} when is_binary(val) ->
        {:error, {:"0xE620", %{reason: :invalid_mode_value, key: key, value: val}}}

      {:ok, _other} ->
        {:error, {:"0xE101", %{reason: :mistyped_required_key, key: key}}}

      :error ->
        {:error, {:"0xE101", %{reason: :missing_required_key, key: key}}}
    end
  end

  defp verify_bool_false(meta, key) do
    case Map.fetch(meta, key) do
      {:ok, false} -> :ok
      {:ok, true} -> {:error, {:"0xE620", %{reason: :honest_standing_violation, key: key}}}
      {:ok, _other} -> {:error, {:"0xE101", %{reason: :mistyped_required_key, key: key}}}
      :error -> {:error, {:"0xE101", %{reason: :missing_required_key, key: key}}}
    end
  end

  defp verify_bool_true(meta, key) do
    case Map.fetch(meta, key) do
      {:ok, true} -> :ok
      {:ok, false} -> {:error, {:"0xE620", %{reason: :vacuous_or_failed_gate, key: key}}}
      {:ok, _other} -> {:error, {:"0xE101", %{reason: :mistyped_required_key, key: key}}}
      :error -> {:error, {:"0xE101", %{reason: :missing_required_key, key: key}}}
    end
  end

  defp verify_anti_cheat_scan(scan) when is_binary(scan) do
    if Regex.match?(@anti_cheat_pass_regex, scan) and
         not Regex.match?(@anti_cheat_fail_regex, scan) do
      :ok
    else
      {:error, {:"0xE620", %{reason: :invalid_anti_cheat_scan, anti_cheat_scan: scan}}}
    end
  end

  defp require_at_least_one_sha512(meta) do
    if Enum.any?(Map.keys(meta), &String.ends_with?(&1, "_sha512")) do
      :ok
    else
      {:error, {:"0xE101", %{reason: :missing_required_key, key: "artifact_sha512"}}}
    end
  end

  defp verify_all_sha512_fields(map) when is_map(map) do
    Enum.reduce_while(map, :ok, fn {k, v}, :ok ->
      cond do
        is_binary(k) and String.ends_with?(k, "_sha512") ->
          if is_binary(v) and Regex.match?(@sha512_regex, v) do
            {:cont, :ok}
          else
            {:halt, {:error, {:"0xE820", %{reason: :invalid_sha512_digest, key: k, value: v}}}}
          end

        is_map(v) ->
          case verify_all_sha512_fields(v) do
            :ok -> {:cont, :ok}
            err -> {:halt, err}
          end

        true ->
          {:cont, :ok}
      end
    end)
  end

  # --- Pure-Elixir TOML subset parser ---

  defp parse_toml(toml_text) do
    lines = String.split(toml_text, "\n")

    with {:ok, logical_lines} <- join_multiline_lines(lines) do
      parse_toml_lines(logical_lines, [], %{}, MapSet.new(), [])
    end
  end

  defp join_multiline_lines(lines) do
    lines
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, nil, 0, []}, fn {line, line_no}, {:ok, pending, bracket_depth, acc} ->
      cleaned = strip_toml_comment(line) |> String.trim()

      cond do
        pending != nil ->
          combined = pending <> " " <> cleaned
          new_depth = bracket_depth + bracket_delta(cleaned)

          if new_depth <= 0 do
            {:cont, {:ok, nil, 0, [{combined, line_no} | acc]}}
          else
            {:cont, {:ok, combined, new_depth, acc}}
          end

        cleaned == "" ->
          {:cont, {:ok, nil, 0, acc}}

        true ->
          delta = bracket_delta(cleaned)

          if delta > 0 and not String.starts_with?(cleaned, "[") do
            {:cont, {:ok, cleaned, delta, acc}}
          else
            {:cont, {:ok, nil, 0, [{cleaned, line_no} | acc]}}
          end
      end
    end)
    |> case do
      {:ok, nil, _depth, rev} -> {:ok, Enum.reverse(rev)}
      {:ok, _unclosed, _depth, _rev} -> {:error, {:"0xE811", %{reason: :unclosed_toml_array}}}
    end
  end

  defp parse_toml_lines([], _current_path, tables, _seen_tables, table_paths) do
    {:ok, tables, Enum.reverse(table_paths)}
  end

  defp parse_toml_lines([{line, line_no} | rest], current_path, tables, seen_tables, table_paths) do
    cond do
      String.starts_with?(line, "[[") ->
        {:error, {:"0xE811", %{reason: :unsupported_array_of_tables, line: line_no}}}

      String.starts_with?(line, "[") ->
        with {:ok, path} <- parse_table_header(line, line_no) do
          if MapSet.member?(seen_tables, path) do
            {:error, {:"0xE811", %{reason: :duplicate_toml_table, table: Enum.join(path, ".")}}}
          else
            new_tables = ensure_table_path(tables, path)
            new_seen = MapSet.put(seen_tables, path)
            parse_toml_lines(rest, path, new_tables, new_seen, [path | table_paths])
          end
        end

      true ->
        with {:ok, key, val} <- parse_key_value(line, line_no) do
          if current_path == [] do
            if Map.has_key?(tables, key) do
              {:error, {:"0xE811", %{reason: :duplicate_toml_key, key: key, line: line_no}}}
            else
              parse_toml_lines(
                rest,
                current_path,
                Map.put(tables, key, val),
                seen_tables,
                table_paths
              )
            end
          else
            existing = get_in(tables, current_path) || %{}

            if Map.has_key?(existing, key) do
              {:error, {:"0xE811", %{reason: :duplicate_toml_key, key: key, line: line_no}}}
            else
              new_tables = put_in(tables, current_path, Map.put(existing, key, val))
              parse_toml_lines(rest, current_path, new_tables, seen_tables, table_paths)
            end
          end
        end
    end
  end

  defp parse_table_header(line, line_no) do
    if String.ends_with?(line, "]") do
      inner = line |> String.slice(1..-2//1) |> String.trim()

      case split_dotted_key(inner) do
        {:ok, [_ | _] = segments} -> {:ok, segments}
        _ -> {:error, {:"0xE811", %{reason: :invalid_toml_header, line: line_no}}}
      end
    else
      {:error, {:"0xE811", %{reason: :invalid_toml_header, line: line_no}}}
    end
  end

  defp ensure_table_path(tables, [seg]) do
    Map.put_new(tables, seg, %{})
  end

  defp ensure_table_path(tables, [seg | rest]) do
    sub = Map.get(tables, seg, %{})
    Map.put(tables, seg, ensure_table_path(sub, rest))
  end

  defp parse_key_value(line, line_no) do
    case split_first_equals(line) do
      {:ok, raw_key, raw_val} ->
        with {:ok, key} <- parse_single_key(String.trim(raw_key), line_no),
             {:ok, val} <- parse_toml_value(String.trim(raw_val), line_no) do
          {:ok, key, val}
        end

      :error ->
        {:error, {:"0xE811", %{reason: :invalid_toml_assignment, line: line_no}}}
    end
  end

  defp parse_single_key(raw, line_no) do
    cond do
      Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, raw) ->
        {:ok, raw}

      String.starts_with?(raw, "\"") and String.ends_with?(raw, "\"") and byte_size(raw) >= 2 ->
        parse_double_quoted(raw, line_no)

      String.starts_with?(raw, "'") and String.ends_with?(raw, "'") and byte_size(raw) >= 2 ->
        parse_single_quoted(raw, line_no)

      true ->
        {:error, {:"0xE811", %{reason: :invalid_toml_key, line: line_no}}}
    end
  end

  defp parse_toml_value("true", _line_no), do: {:ok, true}
  defp parse_toml_value("false", _line_no), do: {:ok, false}

  defp parse_toml_value(raw, line_no) do
    cond do
      String.starts_with?(raw, "\"") and String.ends_with?(raw, "\"") and byte_size(raw) >= 2 ->
        parse_double_quoted(raw, line_no)

      String.starts_with?(raw, "'") and String.ends_with?(raw, "'") and byte_size(raw) >= 2 ->
        parse_single_quoted(raw, line_no)

      String.starts_with?(raw, "[") and String.ends_with?(raw, "]") ->
        parse_toml_array(String.slice(raw, 1..-2//1), line_no)

      Regex.match?(~r/\A[+-]?\d(?:_?\d)*\z/, raw) ->
        {:ok, raw |> String.replace("_", "") |> String.to_integer()}

      Regex.match?(~r/\A[+-]?\d(?:_?\d)*\.\d(?:_?\d)*\z/, raw) ->
        {:ok, raw |> String.replace("_", "") |> String.to_float()}

      true ->
        {:error, {:"0xE811", %{reason: :invalid_toml_value, line: line_no, value: raw}}}
    end
  end

  defp parse_toml_array(inner, line_no) do
    trimmed = String.trim(inner)

    if trimmed == "" do
      {:ok, []}
    else
      with {:ok, items} <- split_comma_items(trimmed, line_no) do
        Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
          t = String.trim(item)

          if t == "" do
            {:cont, {:ok, acc}}
          else
            case parse_toml_value(t, line_no) do
              {:ok, val} -> {:cont, {:ok, [val | acc]}}
              err -> {:halt, err}
            end
          end
        end)
        |> case do
          {:ok, rev} -> {:ok, Enum.reverse(rev)}
          err -> err
        end
      end
    end
  end

  defp parse_single_quoted(raw, line_no) do
    inner = String.slice(raw, 1..-2//1)

    if String.contains?(inner, "'") do
      {:error, {:"0xE811", %{reason: :unescaped_quote, line: line_no}}}
    else
      {:ok, inner}
    end
  end

  defp parse_double_quoted(raw, line_no) do
    inner = String.slice(raw, 1..-2//1)
    unescape_string(inner, [], line_no)
  end

  defp unescape_string(<<>>, acc, _line_no),
    do: {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}

  defp unescape_string(<<"\\\"", rest::binary>>, acc, line_no),
    do: unescape_string(rest, [?" | acc], line_no)

  defp unescape_string(<<"\\\\", rest::binary>>, acc, line_no),
    do: unescape_string(rest, [?\\ | acc], line_no)

  defp unescape_string(<<"\\n", rest::binary>>, acc, line_no),
    do: unescape_string(rest, [?\n | acc], line_no)

  defp unescape_string(<<"\\r", rest::binary>>, acc, line_no),
    do: unescape_string(rest, [?\r | acc], line_no)

  defp unescape_string(<<"\\t", rest::binary>>, acc, line_no),
    do: unescape_string(rest, [?\t | acc], line_no)

  defp unescape_string(<<"\\", _rest::binary>>, _acc, line_no),
    do: {:error, {:"0xE811", %{reason: :invalid_toml_escape, line: line_no}}}

  defp unescape_string(<<"\"", _rest::binary>>, _acc, line_no),
    do: {:error, {:"0xE811", %{reason: :unescaped_quote, line: line_no}}}

  defp unescape_string(<<c::utf8, rest::binary>>, acc, line_no),
    do: unescape_string(rest, [<<c::utf8>> | acc], line_no)

  defp strip_toml_comment(line), do: do_strip_comment(line, false, false, false, [])

  defp do_strip_comment(<<>>, _dq, _sq, _esc, acc),
    do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp do_strip_comment(<<c::utf8, rest::binary>>, true, sq, true, acc),
    do: do_strip_comment(rest, true, sq, false, [<<c::utf8>> | acc])

  defp do_strip_comment(<<"\\", rest::binary>>, true, sq, false, acc),
    do: do_strip_comment(rest, true, sq, true, ["\\" | acc])

  defp do_strip_comment(<<"\"", rest::binary>>, dq, false, false, acc),
    do: do_strip_comment(rest, not dq, false, false, ["\"" | acc])

  defp do_strip_comment(<<"'", rest::binary>>, false, sq, false, acc),
    do: do_strip_comment(rest, false, not sq, false, ["'" | acc])

  defp do_strip_comment(<<"#", _rest::binary>>, false, false, false, acc),
    do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp do_strip_comment(<<c::utf8, rest::binary>>, dq, sq, _esc, acc),
    do: do_strip_comment(rest, dq, sq, false, [<<c::utf8>> | acc])

  defp bracket_delta(line), do: do_bracket_delta(line, false, false, false, 0)

  defp do_bracket_delta(<<>>, _dq, _sq, _esc, delta), do: delta

  defp do_bracket_delta(<<_c::utf8, rest::binary>>, true, sq, true, delta),
    do: do_bracket_delta(rest, true, sq, false, delta)

  defp do_bracket_delta(<<"\\", rest::binary>>, true, sq, false, delta),
    do: do_bracket_delta(rest, true, sq, true, delta)

  defp do_bracket_delta(<<"\"", rest::binary>>, dq, false, false, delta),
    do: do_bracket_delta(rest, not dq, false, false, delta)

  defp do_bracket_delta(<<"'", rest::binary>>, false, sq, false, delta),
    do: do_bracket_delta(rest, false, not sq, false, delta)

  defp do_bracket_delta(<<"[", rest::binary>>, false, false, false, delta),
    do: do_bracket_delta(rest, false, false, false, delta + 1)

  defp do_bracket_delta(<<"]", rest::binary>>, false, false, false, delta),
    do: do_bracket_delta(rest, false, false, false, delta - 1)

  defp do_bracket_delta(<<_c::utf8, rest::binary>>, dq, sq, _esc, delta),
    do: do_bracket_delta(rest, dq, sq, false, delta)

  defp split_first_equals(line), do: do_split_equals(line, false, false, false, [])

  defp do_split_equals(<<>>, _dq, _sq, _esc, _acc), do: :error

  defp do_split_equals(<<c::utf8, rest::binary>>, true, sq, true, acc),
    do: do_split_equals(rest, true, sq, false, [<<c::utf8>> | acc])

  defp do_split_equals(<<"\\", rest::binary>>, true, sq, false, acc),
    do: do_split_equals(rest, true, sq, true, ["\\" | acc])

  defp do_split_equals(<<"\"", rest::binary>>, dq, false, false, acc),
    do: do_split_equals(rest, not dq, false, false, ["\"" | acc])

  defp do_split_equals(<<"'", rest::binary>>, false, sq, false, acc),
    do: do_split_equals(rest, false, not sq, false, ["'" | acc])

  defp do_split_equals(<<"=", rest::binary>>, false, false, false, acc),
    do: {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}

  defp do_split_equals(<<c::utf8, rest::binary>>, dq, sq, _esc, acc),
    do: do_split_equals(rest, dq, sq, false, [<<c::utf8>> | acc])

  defp split_dotted_key(raw), do: do_split_dotted(raw, false, false, false, [], [])

  defp do_split_dotted(<<>>, false, false, false, cur, acc) do
    seg = cur |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim()
    segments = Enum.reverse([seg | acc])

    if Enum.any?(segments, &(&1 == "")) do
      :error
    else
      Enum.reduce_while(segments, {:ok, []}, fn s, {:ok, res} ->
        case parse_single_key(s, 0) do
          {:ok, parsed} -> {:cont, {:ok, [parsed | res]}}
          _ -> {:halt, :error}
        end
      end)
      |> case do
        {:ok, rev} -> {:ok, Enum.reverse(rev)}
        :error -> :error
      end
    end
  end

  defp do_split_dotted(<<>>, _, _, _, _, _), do: :error

  defp do_split_dotted(<<c::utf8, rest::binary>>, true, sq, true, cur, acc),
    do: do_split_dotted(rest, true, sq, false, [<<c::utf8>> | cur], acc)

  defp do_split_dotted(<<"\\", rest::binary>>, true, sq, false, cur, acc),
    do: do_split_dotted(rest, true, sq, true, ["\\" | cur], acc)

  defp do_split_dotted(<<"\"", rest::binary>>, dq, false, false, cur, acc),
    do: do_split_dotted(rest, not dq, false, false, ["\"" | cur], acc)

  defp do_split_dotted(<<"'", rest::binary>>, false, sq, false, cur, acc),
    do: do_split_dotted(rest, false, not sq, false, ["'" | cur], acc)

  defp do_split_dotted(<<".", rest::binary>>, false, false, false, cur, acc) do
    seg = cur |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim()
    do_split_dotted(rest, false, false, false, [], [seg | acc])
  end

  defp do_split_dotted(<<c::utf8, rest::binary>>, dq, sq, _esc, cur, acc),
    do: do_split_dotted(rest, dq, sq, false, [<<c::utf8>> | cur], acc)

  defp split_comma_items(raw, line_no),
    do: do_split_comma(raw, false, false, false, 0, [], [], line_no)

  defp do_split_comma(<<>>, false, false, false, 0, cur, acc, _line_no) do
    last = cur |> Enum.reverse() |> IO.iodata_to_binary()
    {:ok, Enum.reverse([last | acc])}
  end

  defp do_split_comma(<<>>, _dq, _sq, _esc, _depth, _cur, _acc, line_no),
    do: {:error, {:"0xE811", %{reason: :unclosed_toml_array, line: line_no}}}

  defp do_split_comma(<<c::utf8, rest::binary>>, true, sq, true, depth, cur, acc, line_no),
    do: do_split_comma(rest, true, sq, false, depth, [<<c::utf8>> | cur], acc, line_no)

  defp do_split_comma(<<"\\", rest::binary>>, true, sq, false, depth, cur, acc, line_no),
    do: do_split_comma(rest, true, sq, true, depth, ["\\" | cur], acc, line_no)

  defp do_split_comma(<<"\"", rest::binary>>, dq, false, false, depth, cur, acc, line_no),
    do: do_split_comma(rest, not dq, false, false, depth, ["\"" | cur], acc, line_no)

  defp do_split_comma(<<"'", rest::binary>>, false, sq, false, depth, cur, acc, line_no),
    do: do_split_comma(rest, false, not sq, false, depth, ["'" | cur], acc, line_no)

  defp do_split_comma(<<"[", rest::binary>>, false, false, false, depth, cur, acc, line_no),
    do: do_split_comma(rest, false, false, false, depth + 1, ["[" | cur], acc, line_no)

  defp do_split_comma(<<"]", rest::binary>>, false, false, false, depth, cur, acc, line_no),
    do: do_split_comma(rest, false, false, false, depth - 1, ["]" | cur], acc, line_no)

  defp do_split_comma(<<",", rest::binary>>, false, false, false, 0, cur, acc, line_no) do
    item = cur |> Enum.reverse() |> IO.iodata_to_binary()
    do_split_comma(rest, false, false, false, 0, [], [item | acc], line_no)
  end

  defp do_split_comma(<<c::utf8, rest::binary>>, dq, sq, _esc, depth, cur, acc, line_no),
    do: do_split_comma(rest, dq, sq, false, depth, [<<c::utf8>> | cur], acc, line_no)

  defp get_opt(opts, key, default) when is_list(opts), do: Keyword.get(opts, key, default)
  defp get_opt(opts, key, default) when is_map(opts), do: Map.get(opts, key, default)

  defp has_opt?(opts, key) when is_list(opts), do: Keyword.has_key?(opts, key)
  defp has_opt?(opts, key) when is_map(opts), do: Map.has_key?(opts, key)
end
