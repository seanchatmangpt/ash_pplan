defmodule AshPPlan.MirrorSim.MutantsRuntime do
  @moduledoc """
  Mutant catalog B (runtime side) as data: durable policy driver / status / poll / dispatch / clock,
  FOND validation, POWL, providers registry, runtime_contract, SA2A.

  Each mutant is `%{id, file, anchor, replacement, court, equivalent}`:

    * `file`        path relative to the repo root (a file under `lib/`)
    * `anchor`      substring that occurs EXACTLY ONCE in `file`
    * `replacement` text substituted for `anchor`
    * `court`       test file that must fail on the mutated source (existing, or a
                    `test/mirror_sim/` court that the mirror lanes own)
    * `equivalent`  nil, or a note that the mutant is expected to SURVIVE and why

  This module never writes `lib/`. `apply_mutant/2` is pure (binary in, binary out); callers
  mutate a scratch copy only.
  """

  @rc "test/mirror_sim/standing_test.exs"

  @spec catalog() :: [map()]
  def catalog do
    [
      # --- runtime_contract -------------------------------------------------------------------
      m(
        "RC-01",
        "lib/ash_pplan/runtime_contract/authority_gate.ex",
        ~s|@allowed_action "CONSTRUCT"|,
        ~s|@allowed_action "DO"|,
        @rc
      ),
      m(
        "RC-02",
        "lib/ash_pplan/runtime_contract/authority_gate.ex",
        "when not is_nil(policy), do: :ok",
        "when true, do: :ok",
        @rc
      ),
      m(
        "RC-03",
        "lib/ash_pplan/runtime_contract/exact_subject.ex",
        "def exact?(%{repo: @repo, base: @base, head: @head}), do: true",
        "def exact?(%{repo: @repo, base: @base}), do: true",
        @rc
      ),
      m(
        "RC-04",
        "lib/ash_pplan/runtime_contract/exact_subject.ex",
        "def exact?(_), do: false",
        "def exact?(_), do: true",
        @rc
      ),
      m(
        "RC-05",
        "lib/ash_pplan/runtime_contract/replay.ex",
        "{:ok, key} when not is_nil(key) -> fun.(key)",
        "{:ok, key} -> fun.(key)",
        @rc
      ),
      m(
        "RC-06",
        "lib/ash_pplan/runtime_contract/replay.ex",
        "_ -> {:error, {:refused, :missing_replay_key}}",
        "_ -> fun.(nil)",
        @rc
      ),
      m(
        "RC-07",
        "lib/ash_pplan/runtime_contract/authority_gate.ex",
        "def authorize(_), do: {:error, {:refused, :authority, :missing_action}}",
        "def authorize(_), do: :ok",
        @rc
      ),
      m(
        "RC-08",
        "lib/ash_pplan/runtime_contract/receipt.ex",
        "replay_key: replay_key,",
        "replay_key: nil,",
        @rc
      ),
      # --- sa2a -------------------------------------------------------------------------------
      m(
        "SA-01",
        "lib/ash_pplan/sa2a/subject_guard.ex",
        ~s|if String.trim(subject) != "",|,
        "if true,",
        "test/mirror_sim/kill_sa2a_test.exs"
      ),
      m(
        "SA-02",
        "lib/ash_pplan/sa2a/subject_guard.ex",
        "when is_atom(subject) and not is_nil(subject) and not is_boolean(subject),",
        "when is_atom(subject) and not is_boolean(subject),",
        "test/mirror_sim/kill_sa2a_test.exs"
      ),
      m(
        "SA-03",
        "lib/ash_pplan/sa2a/subject_guard.ex",
        "def preserve(subject, %{subject: subject} = candidate), do: {:ok, candidate}",
        "def preserve(_subject, candidate) when is_map(candidate), do: {:ok, candidate}",
        "test/hardening/sa2a_refusal_fuzz_test.exs"
      ),
      m(
        "SA-04",
        "lib/ash_pplan/sa2a/subject_guard.ex",
        "Refusal.new(:planner_refused, {:subject_drift, subject, Map.get(candidate, :subject)})",
        "Map.put(Refusal.new(:planner_refused, {:subject_drift, subject, Map.get(candidate, :subject)}), :authority, :construct)",
        "test/mirror_sim/kill_sa2a_test.exs"
      ),
      m(
        "SA-05",
        "lib/ash_pplan/sa2a/refusal.ex",
        "do: %{code: code, detail: detail, authority: :none}",
        "do: %{code: code, detail: detail, authority: :construct}",
        "test/hardening/sa2a_refusal_fuzz_test.exs"
      ),
      m(
        "SA-06",
        "lib/ash_pplan/sa2a/refusal.ex",
        "    :unsupported_formalism,\n",
        "",
        "test/hardening/sa2a_refusal_fuzz_test.exs"
      ),
      m(
        "SA-07",
        "lib/ash_pplan/sa2a/replay.ex",
        "authority: :none,",
        "authority: :construct,",
        "test/hardening/sa2a_refusal_fuzz_test.exs"
      ),
      m(
        "SA-08",
        "lib/ash_pplan/sa2a/replay.ex",
        "standing: :candidate,",
        "standing: :admitted,",
        "test/hardening/sa2a_refusal_fuzz_test.exs"
      ),
      m(
        "SA-09",
        "lib/ash_pplan/sa2a/replay.ex",
        "mode not in [:strong, :strong_cyclic]",
        "mode not in [:strong]",
        "test/hardening/sa2a_refusal_fuzz_test.exs"
      ),
      m(
        "SA-10",
        "lib/ash_pplan/sa2a/replay.ex",
        "^subject -> :ok",
        "_ -> :ok",
        "test/mirror_sim/kill_sa2a_test.exs"
      ),
      m(
        "SA-11",
        "lib/ash_pplan/sa2a/replay.ex",
        "if Keyword.keyword?(opts), do: :ok, else: {:error, {:invalid_opts, opts}}",
        "if Keyword.keyword?(opts), do: :ok, else: :ok",
        "test/mirror_sim/kill_sa2a_test.exs"
      ),
      # --- durable policy driver --------------------------------------------------------------
      m(
        "PD-01",
        "lib/ash_pplan/reactor/durable/policy_driver.ex",
        "if observed in admitted do",
        "if true do",
        "test/durable/mutations/policy_driver_admit_mutation_test.exs"
      ),
      m(
        "PD-02",
        "lib/ash_pplan/reactor/durable/policy_driver.ex",
        "{:ok, _report} -> :ok",
        "{:ok, _report} -> :ok\n      {:error, _} -> :ok",
        "test/durable/policy_driver_test.exs"
      ),
      m(
        "PD-03",
        "lib/ash_pplan/reactor/durable/policy_driver.ex",
        "goal?(driver, state) ->",
        "false ->",
        "test/durable/policy_driver_test.exs"
      ),
      m(
        "PD-04",
        "lib/ash_pplan/reactor/durable/policy_driver.ex",
        "Map.has_key?(driver.policy, state) ->",
        "true ->",
        "test/durable/policy_driver_test.exs"
      ),
      m(
        "PD-05",
        "lib/ash_pplan/reactor/durable/policy_driver.ex",
        "authority: :none, ceiling: :construct]",
        "authority: :none, ceiling: :do]",
        "test/durable/policy_driver_test.exs"
      ),
      m(
        "PD-06",
        "lib/ash_pplan/reactor/durable/policy_driver.ex",
        "[:deterministic, minor_version: 2]",
        "[]",
        "test/durable/policy_driver_test.exs",
        "Equivalent unless a court pins a fingerprint across term_to_binary encodings; " <>
          "expected to survive within one OTP."
      ),
      # --- durable status ---------------------------------------------------------------------
      m(
        "ST-01",
        "lib/ash_pplan/reactor/durable/status.ex",
        "@terminal ~w(completed failed cancelled)a",
        "@terminal ~w(completed failed)a",
        "test/hardening/status_fuzz_test.exs"
      ),
      m(
        "ST-02",
        "lib/ash_pplan/reactor/durable/status.ex",
        "completed: [],",
        "completed: ~w(failed)a,",
        "test/hardening/status_fuzz_test.exs"
      ),
      m(
        "ST-03",
        "lib/ash_pplan/reactor/durable/status.ex",
        "def cancellable?(s), do: s in [:pending, :waiting, :polling]",
        "def cancellable?(s), do: s in [:pending, :waiting, :polling, :completed]",
        "test/hardening/status_fuzz_test.exs"
      ),
      m(
        "ST-04",
        "lib/ash_pplan/reactor/durable/status.ex",
        "unwinding: ~w(failed unwind_blocked)a,",
        "unwinding: ~w(failed unwind_blocked completed)a,",
        "test/hardening/status_fuzz_test.exs"
      ),
      m(
        "ST-05",
        "lib/ash_pplan/reactor/durable/status.ex",
        "@parked ~w(waiting polling)a",
        "@parked ~w(waiting)a",
        "test/hardening/status_fuzz_test.exs"
      ),
      # --- durable steps / clock --------------------------------------------------------------
      m(
        "DS-01",
        "lib/ash_pplan/reactor/durable/steps/poll.ex",
        ":ok = mod.release(store, run_id, name)",
        ":ok",
        "test/durable/extra_await_test.exs"
      ),
      m(
        "DS-02",
        "lib/ash_pplan/reactor/durable/steps/poll.ex",
        "every = max(Keyword.get(options, :every, @default_every), 1)",
        "every = Keyword.get(options, :every, @default_every)",
        "test/durable/extra_await_test.exs",
        "Survives unless a court polls with every: 0 and asserts a strictly future deadline."
      ),
      m(
        "DS-03",
        "lib/ash_pplan/reactor/durable/steps/poll.ex",
        "overwrite: true",
        "overwrite: false",
        "test/durable/extra_await_test.exs"
      ),
      m(
        "DS-04",
        "lib/ash_pplan/reactor/durable/steps/dispatch.ex",
        "if Keyword.get(options, :async?, false) do",
        "if true do",
        "test/durable/dispatch_test.exs"
      ),
      m(
        "DS-05",
        "lib/ash_pplan/reactor/durable/steps/dispatch.ex",
        "do: if(Status.terminal?(child.status), do: {:ended, child}, else: {:live, child})",
        "do: {:live, child}",
        "test/mirror_sim/kill_durable_test.exs"
      ),
      m(
        "DS-06",
        "lib/ash_pplan/reactor/durable/steps/dispatch.ex",
        "child_id = Key.child_id(parent_id, name)",
        "child_id = Key.child_id(parent_id, :fixed)",
        "test/mirror_sim/kill_durable_test.exs"
      ),
      m(
        "DS-07",
        "lib/ash_pplan/reactor/durable/clock.ex",
        "def add(%DateTime{} = t, ms), do: DateTime.add(t, ms, :millisecond)",
        "def add(%DateTime{} = t, ms), do: DateTime.add(t, ms, :second)",
        "test/durable/extra_await_test.exs"
      ),
      m(
        "DS-08",
        "lib/ash_pplan/reactor/durable/clock.ex",
        "n = DateTime.add(t, ms, :millisecond)",
        "n = t",
        "test/mirror_sim/kill_durable_test.exs"
      ),
      # --- providers registry -----------------------------------------------------------------
      m(
        "PR-01",
        "lib/ash_pplan/providers/registry.ex",
        "sealed: Map.put(reg.sealed, module, reason),",
        "sealed: reg.sealed,",
        "test/workflow/registry_test.exs"
      ),
      m(
        "PR-02",
        "lib/ash_pplan/providers/registry.ex",
        "providers: List.delete(reg.providers, module),",
        "providers: reg.providers,",
        "test/workflow/registry_test.exs"
      ),
      m(
        "PR-03",
        "lib/ash_pplan/providers/registry.ex",
        "providers: Enum.uniq(reg.providers ++ [module]),",
        "providers: reg.providers ++ [module],",
        "test/workflow/registry_test.exs",
        "Survives unless a court registers an already-present module and asserts uniqueness."
      ),
      m(
        "PR-04",
        "lib/ash_pplan/providers/registry.ex",
        "if module in reg.providers do",
        "if true do",
        "test/workflow/registry_test.exs"
      ),
      m(
        "PR-05",
        "lib/ash_pplan/providers/registry.ex",
        "detail: :invalid_requirement_or_context}}",
        "detail: :other}}",
        "test/hardening/providers_action_hardening_test.exs"
      ),
      # --- FOND -------------------------------------------------------------------------------
      m(
        "FO-01",
        "lib/ash_pplan/fond.ex",
        "not MapSet.subset?(collect_states(transitions, goals), states) ->",
        "false ->",
        "test/fond_hardening_test.exs"
      ),
      m(
        "FO-02",
        "lib/ash_pplan/fond.ex",
        "if MapSet.subset?(reachable, winning) do",
        "if true do",
        "test/fond_hardening_test.exs"
      ),
      m(
        "FO-03",
        "lib/ash_pplan/fond.ex",
        "if MapSet.subset?(reachable, goal_reachable) do",
        "if true do",
        "test/fond_hardening_test.exs"
      ),
      m(
        "FO-04",
        "lib/ash_pplan/fond.ex",
        "if remaining == 0,",
        "if remaining <= 0,",
        "test/fond_hardening_test.exs",
        "Equivalent: normalized outcome lists are duplicate-free, so each predecessor edge " <>
          "decrements pending exactly once and it never goes below 0."
      ),
      m(
        "FO-05",
        "lib/ash_pplan/fond.ex",
        "MapSet.member?(domain.goals, state) ->",
        "false ->",
        "test/fond_hardening_test.exs"
      ),
      m(
        "FO-06",
        "lib/ash_pplan/fond.ex",
        ":error -> {:error, %{reason: :missing_policy_action, state: state}}",
        ":error -> {:ok, nil}",
        "test/fond_hardening_test.exs"
      ),
      m(
        "FO-07",
        "lib/ash_pplan/fond.ex",
        "reason: :unavailable_policy_action,",
        "reason: :missing_policy_action,",
        "test/fond_hardening_test.exs"
      ),
      # --- POWL -------------------------------------------------------------------------------
      m(
        "PW-01",
        "lib/ash_pplan/powl.ex",
        "defp to_endpoint(i) when is_integer(i) and i >= 0, do: {:child, i}",
        "defp to_endpoint(i) when is_integer(i) and i > 0, do: {:child, i}",
        "test/mirror_sim/kill_registry_powl_test.exs"
      ),
      m(
        "PW-02",
        "lib/ash_pplan/powl.ex",
        "def normalize(_other), do: {:error, %{reason: :unsupported_powl_shape}}",
        "def normalize(_other), do: {:ok, activity(\"x\")}",
        "test/powl/verifier_test.exs"
      ),
      m(
        "PW-03",
        "lib/ash_pplan/powl.ex",
        "not MapSet.member?(ids, s) or not MapSet.member?(ids, t)",
        "not MapSet.member?(ids, s) and not MapSet.member?(ids, t)",
        "test/mirror_sim/kill_registry_powl_test.exs"
      ),
      m(
        "PW-04",
        "lib/ash_pplan/powl.ex",
        ~s|defp root_suffix([]), do: "empty"|,
        ~s|defp root_suffix([]), do: "none"|,
        "test/powl/verifier_test.exs",
        "Survives unless a court pins the root id of an empty-steps catalog plan."
      ),
      m(
        "PW-05",
        "lib/ash_pplan/powl.ex",
        "%Node{id: to_id(id), operator: :loop, children: [body, redo]}",
        "%Node{id: to_id(id), operator: :loop, children: [redo, body]}",
        "test/powl/verifier_test.exs"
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

defmodule AshPPlan.MirrorSim.MutantsWorkflow do
  @moduledoc """
  Mutant catalog D (workflow side) as data: StateMachine projection, Realization binding
  validation, ControlPlane closure, Config seam, Workflow model resolution.

  Each mutant is `%{id, file, anchor, replacement, court, equivalent}` (same shape as
  `AshPPlan.MirrorSim.MutantsRuntime`):

    * `file`        path relative to the repo root (a file under `lib/`)
    * `anchor`      substring that occurs EXACTLY ONCE in `file`
    * `replacement` text substituted for `anchor`
    * `court`       existing test file expected to fail on the mutated source
    * `equivalent`  nil, or a note that the mutant is expected to SURVIVE and why

  This module never writes `lib/`. `apply_mutant/2` is pure (binary in, binary out).
  """

  @sm "lib/ash_pplan/state_machine.ex"
  @re "lib/ash_pplan/realization.ex"
  @cp "lib/ash_pplan/control_plane.ex"
  @cf "lib/ash_pplan/config.ex"
  @wf "lib/ash_pplan/workflow.ex"

  @sm_court "test/hardening/state_machine_hardening_test.exs"
  @sm_state "test/mirror_sim/state_test.exs"
  @cp_court "test/hardening/control_plane_fuzz_test.exs"
  @re_court "test/workflow/realization_test.exs"
  @cf_court "test/hardening/config_failclosed_test.exs"
  @wf_court "test/mirror_sim/dsl_test.exs"

  @spec catalog() :: [map()]
  def catalog do
    [
      # --- StateMachine -----------------------------------------------------------------------
      m("SM-01", @sm, "if Spark.Dsl.is?(resource, Ash.Resource) do", "if true do", @sm_court),
      m(
        "SM-02",
        @sm,
        "if AshStateMachine in Spark.extensions(resource) do",
        "if true do",
        @sm_court
      ),
      m(
        "SM-03",
        @sm,
        "if Ash.Resource.Info.action(resource, action) do",
        "if true do",
        @sm_court
      ),
      m(
        "SM-04",
        @sm,
        "|> Enum.filter(&(&1.type == :update))",
        "|> Enum.filter(&(&1.type == :create))",
        @sm_state
      ),
      m(
        "SM-05",
        @sm,
        ~s|{:ok, version} -> Version.compare(version, "0.2.14") != :lt|,
        ~s|{:ok, version} -> Version.compare(version, "0.2.14") == :gt|,
        @sm_court,
        "Survives unless the installed ash_state_machine is exactly 0.2.14."
      ),
      m(
        "SM-06",
        @sm,
        "defp validate_state_set([]), do: {:error, %{reason: :empty_state_machine}}",
        "defp validate_state_set([]), do: :ok",
        @sm_court
      ),
      m("SM-07", @sm, "[] -> {:ok, goals}", "_ -> {:ok, goals}", @sm_court),
      m("SM-08", @sm, "if :* in wildcard_actions do", "if false do", @sm_court),
      m("SM-09", @sm, "if :* in actions do", "if false do", @sm_court),
      m(
        "SM-10",
        @sm,
        "defp expand_actions(:*, wildcard_actions), do: wildcard_actions",
        "defp expand_actions(:*, _wildcard_actions), do: []",
        @sm_state
      ),
      m(
        "SM-11",
        @sm,
        "defp expand_states(:*, wildcard_states), do: wildcard_states",
        "defp expand_states(:*, _wildcard_states), do: []",
        @sm_state
      ),
      m(
        "SM-12",
        @sm,
        ":* -> List.wrap(wildcard_states)",
        ":* -> [:*]",
        @sm_state
      ),
      m("SM-13", @sm, "actions == [] ->", "false ->", @sm_court),
      m("SM-14", @sm, "unknown != [] ->", "false ->", @sm_court),
      m(
        "SM-15",
        @sm,
        "Map.put(state_actions, action, normalize_terms(existing ++ to_states))",
        "Map.put(state_actions, action, to_states)",
        @sm_state
      ),
      m(
        "SM-16",
        @sm,
        "possible_next_states?: transitions != [],",
        "possible_next_states?: true,",
        @sm_court
      ),
      m("SM-17", @sm, "diagrams?: transitions != []", "diagrams?: true", @sm_court),
      m(
        "SM-18",
        @sm,
        "wildcard_transitions?: MapSet.member?(transition_actions, :*),",
        "wildcard_transitions?: false,",
        @sm_court
      ),
      m(
        "SM-19",
        @sm,
        "deprecated_states_configured?: deprecated_states != [],",
        "deprecated_states_configured?: true,",
        @sm_court
      ),
      m("SM-20", @sm, "e in ArgumentError ->", "e in RuntimeError ->", @sm_court),
      m(
        "SM-21",
        @sm,
        "states: normalize_terms(wildcard_states ++ deprecated_states),",
        "states: wildcard_states,",
        @sm_court
      ),
      m(
        "SM-22",
        @sm,
        "Enum.reject(from_states ++ to_states, &(&1 in states))",
        "Enum.reject(from_states, &(&1 in states))",
        @sm_court
      ),
      m(
        "SM-23",
        @sm,
        "unknown = Enum.reject(wildcard_states, &(&1 in states))",
        "unknown = []",
        @sm_court
      ),
      m(
        "SM-24",
        @sm,
        "attribute in List.wrap(opts[:ensure_selected])",
        "true",
        @sm_court
      ),
      # --- Realization ------------------------------------------------------------------------
      m("RE-01", @re, "{:ok, ^op} -> :ok", "{:ok, _} -> :ok", @re_court),
      m("RE-02", @re, "adapter not in adapters() ->", "false ->", @re_court),
      m(
        "RE-03",
        @re,
        ~s/|> String.replace(".", "_")/,
        ~s/|> String.replace(".", "")/,
        @re_court
      ),
      m(
        "RE-04",
        @re,
        "%{adapter: a, operation: o} -> %{adapter: a, op: o}",
        "%{adapter: a, operation: o} -> nil",
        @re_court
      ),
      m("RE-05", @re, "options: Map.get(map, :options, []),", "options: [],", @re_court),
      m(
        "RE-06",
        @re,
        "properties: Map.get(map, :properties, [])",
        "properties: []",
        @re_court,
        "Survives unless a court builds a realization with non-empty properties from a map."
      ),
      # --- ControlPlane -----------------------------------------------------------------------
      m(
        "CP-01",
        @cp,
        "if Spark.Dsl.is?(resource, Ash.Resource) do\n      actions = action_catalog(resource)",
        "if true do\n      actions = action_catalog(resource)",
        @cp_court
      ),
      m(
        "CP-02",
        @cp,
        "|> Enum.sort_by(&{&1.type, &1.name})",
        "|> Enum.sort_by(&{&1.name, &1.type})",
        @cp_court
      ),
      m(
        "CP-03",
        @cp,
        "public?: Map.get(action, :public?, false),",
        "public?: true,",
        @cp_court
      ),
      m(
        "CP-04",
        @cp,
        "primary?: Map.get(action, :primary?, false),",
        "primary?: true,",
        @cp_court
      ),
      m(
        "CP-05",
        @cp,
        "%{action: :*} -> lifecycle.wildcard_actions",
        "%{action: :*} -> []",
        @cp_court
      ),
      m(
        "CP-07",
        @cp,
        "persistent_resource_lifecycle?: state_machine.available?,",
        "persistent_resource_lifecycle?: true,",
        @cp_court
      ),
      m(
        "CP-10",
        @cp,
        "lifecycle_legality: surface_owner(state_machine, AshStateMachine),",
        "lifecycle_legality: surface_owner(state_machine, Ash),",
        @cp_court
      ),
      m(
        "CP-11",
        @cp,
        "surface |> surface_capabilities() |> Map.get(:configured, %{})",
        "surface |> surface_capabilities() |> Map.get(:supported, %{})",
        @cp_court
      ),
      m(
        "CP-12",
        @cp,
        "universal_continuation_store?: false,",
        "universal_continuation_store?: true,",
        @cp_court
      ),
      m(
        "CP-14",
        @cp,
        "def describe(resource), do: {:error, %{reason: :invalid_resource, resource: resource}}",
        "def describe(resource), do: {:error, %{reason: :not_an_ash_resource, resource: resource}}",
        @cp_court
      ),
      # --- Config -----------------------------------------------------------------------------
      m(
        "CF-01",
        @cf,
        ~s|other -> raise ArgumentError, "invalid :standing_flight_timeout_ms: \#{inspect(other)}"|,
        "other -> other",
        @cf_court
      ),
      m(
        "CF-02",
        @cf,
        "nil -> {:error, %{reason: :durable_store_unconfigured}}",
        "nil -> {:ok, AshPPlan.Reactor.Durable.Store.Ets}",
        @cf_court
      ),
      m(
        "CF-03",
        @cf,
        ~s|nil -> raise ArgumentError, ":digest_module explicitly set to nil is a misconfiguration"|,
        "nil -> @default_digest_module",
        @cf_court
      ),
      m(
        "CF-04",
        @cf,
        ~s|other -> raise ArgumentError, "invalid :durable_halt_timeout: \#{inspect(other)}"|,
        "other -> @default_durable_halt_timeout",
        @cf_court
      ),
      m(
        "CF-05",
        @cf,
        "do: Map.new(Application.get_env(:ash_pplan, :extra_adapters, %{}))",
        "do: %{}",
        @cf_court
      ),
      m(
        "CF-06",
        @cf,
        "do: Application.get_env(:ash_pplan, :extra_capability_families, [])",
        "do: []",
        @cf_court
      ),
      # --- Workflow ---------------------------------------------------------------------------
      m(
        "WF-01",
        @wf,
        "{:error, %{reason: :not_a_workflow, module: module}}",
        "{:error, %{reason: :not_a_workflow, module: nil}}",
        @wf_court
      ),
      m(
        "WF-02",
        @wf,
        "if Code.ensure_loaded?(module) and function_exported?(module, :__ash_pplan_workflow__, 0) do",
        "if Code.ensure_loaded?(module) do",
        @wf_court
      ),
      m("WF-03", @wf, "tasks: model.tasks,", "tasks: [],", @wf_court),
      m("WF-04", @wf, "goal: model.goal,", "goal: nil,", @wf_court),
      m(
        "WF-05",
        @wf,
        "methods: model.methods",
        "methods: []",
        @wf_court,
        "Survives unless a court revalidates a hand-built Model whose invalid methods only " <>
          "Model.new/1 would reject."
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

defmodule AshPPlan.MirrorSim.Mutation do
  @moduledoc """
  Mutation engine for the mirror simulation (shim-court protocol).

  Mutations are applied ONLY to a scratch copy of `lib/` (`mktemp -d`); the real
  source tree is read, hashed, and never written. Protocol per mutant:

      BASELINE (sha512 of scratch tree) -> BEFORE (court must pass)
      -> SHIM (mutation, marked `# SHIM-COURT: <op>`) -> AFTER (court outcome)
      -> RESTORE (scratch tree sha512 byte-exact, fail-closed)

  A mutant is `:killed` when the court passes BEFORE and fails AFTER, `:survived`
  when the court still passes (a court that cannot flip is FAIL), and `:skip`
  when the protocol could not start (court red before the shim, no mutation
  site, bad spec). A restore mismatch yields `:fail`.

  Mounted at `/mutation/*`: `GET /mutants`, `POST /run`, `GET /report`.
  """

  use Plug.Router

  @repo_lib Path.expand("../../../lib", __DIR__)
  @script Path.expand("../../../scripts/mirror_sim/mutate.sh", __DIR__)

  @operators [:flip_comparison, :drop_clause, :swap_atom, :remove_guard, :nil_return]
  @compile_error ~r/\*\* \((CompileError|SyntaxError|TokenMissingError)\)|== Compilation error/

  plug(:match)
  plug(:dispatch)

  @type spec :: %{file: String.t(), operator: atom(), index: non_neg_integer()}

  @doc "Operator catalog."
  @spec operators() :: [atom()]
  def operators, do: @operators

  @doc "Route surfaces for the L01 router."
  @spec surfaces() :: [map()]
  def surfaces do
    [
      %{module: __MODULE__, fun: :mutants, arity: 1, route: "/mutation/mutants"},
      %{module: __MODULE__, fun: :run, arity: 3, route: "/mutation/run"},
      %{module: __MODULE__, fun: :report, arity: 0, route: "/mutation/report"}
    ]
  end

  # ---------------------------------------------------------------- operators

  defp pattern(:flip_comparison), do: ~r/(?<![=!<>])(?:==|!=|>=|<=)(?![=>])/
  defp pattern(:drop_clause), do: ~r/^[ \t]*defp?[ \t][^\n]*,[ \t]*do:[ \t][^\n]*$/m
  defp pattern(:swap_atom), do: ~r/(?<![\w:]):(?:ok|error)\b/
  defp pattern(:remove_guard), do: ~r/[ \t]when [^\n]*?(?=,[ \t]*do:|[ \t]do\b|[ \t]*->)/
  defp pattern(:nil_return), do: ~r/(?<=, do: )(?!nil\b)[^\n]+$/m

  defp replacement(:flip_comparison, "=="), do: "!="
  defp replacement(:flip_comparison, "!="), do: "=="
  defp replacement(:flip_comparison, ">="), do: "<"
  defp replacement(:flip_comparison, "<="), do: ">"
  defp replacement(:swap_atom, ":ok"), do: ":error"
  defp replacement(:swap_atom, ":error"), do: ":ok"
  defp replacement(:drop_clause, _), do: ""
  defp replacement(:remove_guard, _), do: ""
  defp replacement(:nil_return, _), do: "nil"

  @doc """
  Mutation sites of `operator` in `source`: `[{byte_start, byte_len, replacement}]`.

      iex> AshPPlan.MirrorSim.Mutation.sites("a == b", :flip_comparison)
      [{2, 2, "!="}]
  """
  @spec sites(binary(), atom()) :: [{non_neg_integer(), non_neg_integer(), binary()}]
  def sites(source, operator) when operator in @operators do
    operator
    |> pattern()
    |> Regex.scan(source, return: :index)
    |> Enum.map(fn [{s, l} | _] -> {s, l, replacement(operator, binary_part(source, s, l))} end)
  end

  @doc """
  Apply the `index`-th site of `operator`, marking the line `# SHIM-COURT: <op>`.
  Returns `{:ok, mutated_source, line}` or `:no_site`.

      iex> {:ok, out, 1} = AshPPlan.MirrorSim.Mutation.apply_site("a == b\\n", :flip_comparison, 0)
      iex> out
      "a != b # SHIM-COURT: flip_comparison\\n"
  """
  @spec apply_site(binary(), atom(), non_neg_integer()) ::
          {:ok, binary(), pos_integer()} | :no_site
  def apply_site(source, operator, index) when operator in @operators and index >= 0 do
    case Enum.at(sites(source, operator), index) do
      nil ->
        :no_site

      {s, l, rep} ->
        head = binary_part(source, 0, s)
        tail = binary_part(source, s + l, byte_size(source) - s - l)

        {line_tail, rest} =
          case :binary.split(tail, "\n") do
            [a, b] -> {a, "\n" <> b}
            [a] -> {a, ""}
          end

        line = length(:binary.matches(head, "\n")) + 1
        {:ok, head <> rep <> line_tail <> " # SHIM-COURT: #{operator}" <> rest, line}
    end
  end

  # ---------------------------------------------------------------- listing

  @doc "Enumerate mutants over `lib_dir` (read-only). Opts: `:lib_dir, :file, :operator, :limit`."
  @spec mutants(keyword()) :: [map()]
  def mutants(opts \\ []) do
    lib = Keyword.get(opts, :lib_dir, @repo_lib)
    only_file = Keyword.get(opts, :file)
    only_op = Keyword.get(opts, :operator)
    limit = Keyword.get(opts, :limit, :infinity)

    lib
    |> Path.join("**/*.ex")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(&Path.relative_to(&1, lib))
    |> Enum.filter(&(only_file in [nil, &1]))
    |> Stream.flat_map(fn rel ->
      source = File.read!(Path.join(lib, rel))

      for op <- @operators,
          only_op in [nil, op],
          {{s, _l, _r}, i} <- Enum.with_index(sites(source, op)) do
        line = length(:binary.matches(binary_part(source, 0, s), "\n")) + 1
        %{id: "#{rel}|#{op}|#{i}", file: rel, operator: op, index: i, line: line}
      end
    end)
    |> take(limit)
  end

  defp take(stream, :infinity), do: Enum.to_list(stream)
  defp take(stream, n), do: Enum.take(stream, n)

  # ---------------------------------------------------------------- hashing

  @doc "sha512 (hex) of one file."
  @spec sha(Path.t()) :: String.t()
  def sha(path), do: :crypto.hash(:sha512, File.read!(path)) |> Base.encode16(case: :lower)

  @doc "Map of relative path => sha512 for every regular file under `dir`."
  @spec tree_hashes(Path.t()) :: %{String.t() => String.t()}
  def tree_hashes(dir) do
    dir
    |> Path.join("**/*")
    |> Path.wildcard(match_dot: true)
    |> Enum.filter(&File.regular?/1)
    |> Map.new(&{Path.relative_to(&1, dir), sha(&1)})
  end

  @doc "Fail-closed restore check: current tree must equal `baseline` byte-for-byte."
  @spec restore_check(Path.t(), map()) :: :ok | {:error, :restore_mismatch}
  def restore_check(dir, baseline) do
    if tree_hashes(dir) == baseline, do: :ok, else: {:error, :restore_mismatch}
  end

  @doc """
  Prove restore detection is not vacuous: on a temp copy, a byte-exact restore must
  pass and a corrupted restore must be refused.
  """
  @spec self_check() :: :ok | {:error, term()}
  def self_check do
    dir = mktemp()

    try do
      file = Path.join(dir, "f.ex")
      original = "def a(x), do: x == 1\n"
      File.write!(file, original)
      baseline = tree_hashes(dir)

      {:ok, mutated, _} = apply_site(original, :flip_comparison, 0)
      File.write!(file, mutated)
      mutated_detected = restore_check(dir, baseline) == {:error, :restore_mismatch}

      File.write!(file, original <> " ")
      corrupt_detected = restore_check(dir, baseline) == {:error, :restore_mismatch}

      File.write!(file, original)
      exact_ok = restore_check(dir, baseline) == :ok

      if mutated_detected and corrupt_detected and exact_ok,
        do: :ok,
        else: {:error, {:self_check_vacuous, mutated_detected, corrupt_detected, exact_ok}}
    after
      File.rm_rf(dir)
    end
  end

  # ---------------------------------------------------------------- engine

  @doc """
  Court command for a repo test file, run in the scratch root (see
  `scripts/mirror_sim/mutate.sh`). Returns `{:ok, cmd}` or `:error`.
  """
  @spec court_cmd(String.t()) :: {:ok, String.t()} | :error
  def court_cmd(test_path) when is_binary(test_path) do
    if test_path =~ ~r/\Atest\/[\w\/.\-]+_test\.exs\z/ and not String.contains?(test_path, "..") and
         not String.starts_with?(test_path, "test/mirror_sim/mutation") do
      {:ok, "sh #{@script} court #{test_path}"}
    else
      :error
    end
  end

  @doc """
  Run the shim-court protocol for one mutant against `court_cmd` (a shell command
  executed with cwd = scratch root, env `MIRROR_SCRATCH_LIB`, `MIRROR_REPO_ROOT`).
  Opts: `:lib_dir` (source lib, default repo lib/).
  """
  @spec run(map(), String.t(), keyword()) :: map()
  def run(spec, court_cmd, opts \\ [])

  def run(%{anchor: anchor, replacement: repl} = spec, court_cmd, opts)
      when is_binary(anchor) and is_binary(repl) do
    lib = Keyword.get(opts, :lib_dir, @repo_lib)
    file = Map.get(spec, :file)
    base = %{status: :skip, operator: :anchor, file: file, index: 0, id: Map.get(spec, :id)}

    with {:file, {:ok, rel}} <- {:file, safe_rel(file, lib)},
         {:self, :ok} <- {:self, self_check()} do
      mutate = fn original -> apply_anchor(original, anchor, repl) end
      protocol(%{base | file: rel}, lib, rel, mutate, court_cmd)
    else
      {:file, _} -> Map.put(base, :reason, :bad_file)
      {:self, err} -> %{base | status: :fail} |> Map.put(:reason, inspect(err))
    end
  end

  def run(spec, court_cmd, opts) do
    lib = Keyword.get(opts, :lib_dir, @repo_lib)
    index = Map.get(spec, :index, 0)
    file = Map.get(spec, :file)
    op = Map.get(spec, :operator)
    base = %{status: :skip, operator: op, file: file, index: index}

    with {:op, true} <- {:op, op in @operators},
         {:idx, true} <- {:idx, is_integer(index) and index >= 0},
         {:file, {:ok, rel}} <- {:file, safe_rel(file, lib)},
         {:self, :ok} <- {:self, self_check()} do
      mutate = fn original -> apply_site(original, op, index) end
      protocol(%{base | file: rel}, lib, rel, mutate, court_cmd)
    else
      {:op, _} -> Map.put(base, :reason, :unknown_operator)
      {:idx, _} -> Map.put(base, :reason, :bad_index)
      {:file, _} -> Map.put(base, :reason, :bad_file)
      {:self, err} -> %{base | status: :fail} |> Map.put(:reason, inspect(err))
    end
  end

  defp safe_rel(file, lib) when is_binary(file) do
    with {:ok, rel} <- Path.safe_relative(file),
         true <- File.regular?(Path.join(lib, rel)) do
      {:ok, rel}
    else
      _ -> :error
    end
  end

  defp safe_rel(_, _), do: :error

  defp protocol(base, lib, rel, mutate, court_cmd) do
    scratch = mktemp()
    real_file = Path.join(lib, rel)
    real_sha = sha(real_file)

    try do
      File.cp_r!(lib, Path.join(scratch, "lib"))
      scratch_lib = Path.join(scratch, "lib")
      scratch_file = Path.join(scratch_lib, rel)
      original = File.read!(scratch_file)
      baseline = tree_hashes(scratch_lib)

      {before_code, before_out} = exec(court_cmd, scratch, lib)

      cond do
        before_code != 0 ->
          Map.merge(base, %{
            reason: :court_red_before_shim,
            before_exit: before_code,
            output: tail(before_out)
          })

        true ->
          case mutate.(original) do
            :no_site ->
              Map.merge(base, %{reason: :no_site, before_exit: 0})

            {:ok, mutated, line} ->
              File.write!(scratch_file, mutated)
              shim_sha = sha(scratch_file)
              {after_code, after_out} = exec(court_cmd, scratch, lib)

              File.write!(scratch_file, original)
              restore = restore_check(scratch_lib, baseline)
              real_unchanged = sha(real_file) == real_sha

              status =
                cond do
                  restore != :ok or not real_unchanged -> :fail
                  after_code != 0 -> :killed
                  true -> :survived
                end

              Map.merge(base, %{
                status: status,
                line: line,
                before_exit: 0,
                after_exit: after_code,
                kill_kind: kill_kind(status, after_out),
                failing_tests: failing_tests(status, after_out),
                baseline_sha: real_sha,
                shim_sha: shim_sha,
                restore: restore,
                real_unchanged: real_unchanged,
                verdict: if(status == :survived, do: :FAIL, else: :PASS),
                output: tail(after_out)
              })
          end
      end
    after
      File.rm_rf(scratch)
    end
  end

  # Anchor mutation: the anchor must occur exactly once (ambiguous/absent => :no_site).
  defp apply_anchor(source, anchor, repl) do
    case :binary.matches(source, anchor) do
      [{start, len}] ->
        mutated =
          binary_part(source, 0, start) <>
            repl <> binary_part(source, start + len, byte_size(source) - start - len)

        line = source |> binary_part(0, start) |> String.split("\n") |> length()
        {:ok, mutated, line}

      _ ->
        :no_site
    end
  end

  # Names of the ExUnit tests that failed under the shim (attribution: which test killed it).
  defp failing_tests(:killed, out) do
    ~r/^\s+\d+\) test (.+?) \(/m
    |> Regex.scan(out, capture: :all_but_first)
    |> List.flatten()
    |> Enum.take(8)
  end

  defp failing_tests(_, _), do: []

  defp kill_kind(:killed, out),
    do: if(out =~ @compile_error, do: :compile_error, else: :test_failure)

  defp kill_kind(_, _), do: nil

  # Returns {exit_code, output}. System.cmd/3 returns {output, exit_code}; swapped here.
  # A court exceeding @court_timeout is shut down and reported as exit 124.
  @court_timeout 900_000

  defp exec(cmd, scratch, lib) do
    task =
      Task.async(fn ->
        System.cmd("sh", ["-c", cmd],
          cd: scratch,
          stderr_to_stdout: true,
          env: [
            {"MIRROR_SCRATCH_LIB", Path.join(scratch, "lib")},
            {"MIRROR_REPO_ROOT", Path.dirname(lib)}
          ]
        )
      end)

    case Task.yield(task, @court_timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {out, code}} -> {code, out}
      _ -> {124, "court timeout after #{@court_timeout}ms"}
    end
  end

  @doc """
  One-line summary parsed by the runner.

      iex> AshPPlan.MirrorSim.Mutation.summary_line(%{killed: 3, survived: 1})
      "MUTANTS killed=3 survived=1"
  """
  @spec summary_line(map()) :: String.t()
  def summary_line(%{killed: k, survived: s}), do: "MUTANTS killed=#{k} survived=#{s}"

  defp tail(out) when byte_size(out) > 2000, do: binary_part(out, byte_size(out) - 2000, 2000)
  defp tail(out), do: out

  defp mktemp do
    {out, 0} = System.cmd("mktemp", ["-d", "-t", "mirror_mut"])
    String.trim(out)
  end

  # ---------------------------------------------------------------- report

  @doc "Aggregate recorded results."
  @spec report() :: map()
  def report do
    results = :persistent_term.get({__MODULE__, :results}, [])
    count = fn s -> Enum.count(results, &(&1.status == s)) end
    decided = count.(:killed) + count.(:survived)

    %{
      total: length(results),
      killed: count.(:killed),
      survived: count.(:survived),
      skipped: count.(:skip),
      failed: count.(:fail),
      kill_rate: if(decided == 0, do: nil, else: count.(:killed) / decided),
      verdict: if(count.(:survived) + count.(:fail) == 0, do: :PASS, else: :FAIL),
      results: Enum.map(results, &Map.drop(&1, [:output]))
    }
  end

  @doc "Record a result for `report/0`."
  @spec record(map()) :: :ok
  def record(result) do
    :persistent_term.put({__MODULE__, :results}, [
      result | :persistent_term.get({__MODULE__, :results}, [])
    ])
  end

  @doc "Clear recorded results."
  @spec reset() :: :ok
  def reset do
    :persistent_term.put({__MODULE__, :results}, [])
  end

  # ---------------------------------------------------------------- routes

  get "/mutants" do
    conn = fetch_query_params(conn)
    q = conn.query_params

    opts =
      [file: q["file"], limit: parse_limit(q["limit"])]
      |> Keyword.put(:operator, find_op(q["operator"]))

    if q["operator"] != nil and opts[:operator] == nil do
      refuse(conn, "unknown_operator", "operator must be one of #{inspect(@operators)}")
    else
      list = mutants(opts)
      json(conn, 200, %{operators: @operators, count: length(list), mutants: list})
    end
  end

  post "/run" do
    with {:ok, body} <- body(conn),
         {:op, op} when op != nil <- {:op, find_op(body["operator"])},
         {:idx, idx} when is_integer(idx) and idx >= 0 <- {:idx, Map.get(body, "index", 0)},
         {:court, {:ok, cmd}} <- {:court, court_cmd(body["court"] || "")} do
      result = run(%{file: body["file"], operator: op, index: idx}, cmd)
      record(result)
      json(conn, 200, result)
    else
      {:error, reason} ->
        refuse(conn, "bad_body", reason)

      {:op, _} ->
        refuse(conn, "unknown_operator", "operator must be one of #{inspect(@operators)}")

      {:idx, _} ->
        refuse(conn, "bad_index", "index must be a non-negative integer")

      {:court, _} ->
        refuse(conn, "bad_court", "court must be a repo test path matching test/**/*_test.exs")
    end
  end

  get "/report" do
    r = report()

    if conn |> fetch_query_params() |> Map.get(:query_params) |> Map.get("format") == "text" do
      conn
      |> put_resp_content_type("text/plain")
      |> send_resp(200, summary_line(r) <> "\n")
    else
      json(conn, 200, Map.put(r, :summary, summary_line(r)))
    end
  end

  match _ do
    conn
    |> json(404, %{refused: true, broken_term: "unknown_route", reason: "no such mutation route"})
  end

  defp find_op(nil), do: nil
  defp find_op(s) when is_binary(s), do: Enum.find(@operators, &(Atom.to_string(&1) == s))
  defp find_op(_), do: nil

  defp parse_limit(nil), do: :infinity

  defp parse_limit(s) do
    case Integer.parse(s) do
      {n, ""} when n > 0 -> n
      _ -> :infinity
    end
  end

  defp body(conn) do
    case conn.body_params do
      %Plug.Conn.Unfetched{} ->
        with {:ok, raw, _conn} <- read_body(conn),
             {:ok, %{} = map} <- Jason.decode(raw) do
          {:ok, map}
        else
          _ -> {:error, "body must be a JSON object"}
        end

      %{} = map ->
        {:ok, map}
    end
  end

  defp refuse(conn, term, reason),
    do: json(conn, 422, %{refused: true, broken_term: term, reason: reason})

  defp json(conn, status, data) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(data))
  end
end
