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
  @cp_court "test/control_plane_test.exs"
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
        "CP-06",
        @cp,
        "&(&1.active? and &1.kind == :trigger)",
        "&(&1.kind == :trigger)",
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
        "CP-08",
        @cp,
        "defp temporal_activation?(%{kind: :scheduled_action}), do: true",
        "defp temporal_activation?(%{kind: :scheduled_action}), do: false",
        @cp_court
      ),
      m(
        "CP-09",
        @cp,
        "Map.get(activation, :scheduler_cron) not in [nil, false]",
        "Map.get(activation, :scheduler_cron) in [nil, false]",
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
        "CP-13",
        @cp,
        "Map.get(delivery, :stable_worker_identity?, false) &&",
        "Map.get(delivery, :stable_worker_identity?, false) ||",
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
        "nil -> {:ok, @default_durable_store_module}",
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
