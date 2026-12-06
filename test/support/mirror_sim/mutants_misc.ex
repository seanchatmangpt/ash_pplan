defmodule AshPPlan.MirrorSim.MutantsMisc do
  @moduledoc """
  Mutant catalog E (misc side) as data: Oban projection, Action.Run, Capability / CapabilityPack,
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

  @ob "lib/ash_pplan/oban.ex"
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

  @c_ob "test/mirror_sim/oban_test.exs"
  @c_ar "test/action_run_test.exs"
  @c_ca "test/mirror_sim/capability_test.exs"
  @c_cp "test/workflow/capability_pack_test.exs"
  @c_mt "test/manufacture_test.exs"
  @c_tel "test/mirror_sim/telemetry_test.exs"
  @c_br "test/telemetry/broadcaster_test.exs"
  @c_ev "test/telemetry/event_test.exs"
  @c_em "test/telemetry/emit_test.exs"
  @c_pe "test/workflow/process_evidence_test.exs"
  @c_ex "test/workflow/process_evidence_ex4pm_test.exs"
  @c_xa "test/workflow/process_evidence_xaas_test.exs"
  @c_pv "test/mirror_sim/providers_test.exs"

  @spec catalog() :: [map()]
  def catalog do
    [
      # --- oban -------------------------------------------------------------------------------
      m(
        "OB-01",
        @ob,
        ~S'defp active_state?(state), do: state in [nil, :active]',
        ~S'defp active_state?(state), do: state in [nil]',
        @c_ob
      ),
      m(
        "OB-02",
        @ob,
        ~S'Map.get(activation, :scheduler_cron) not in [nil, false]',
        ~S'Map.get(activation, :scheduler_cron) not in [nil]',
        @c_ob
      ),
      m(
        "OB-03",
        @ob,
        ~S'worker_attempts > 1 || scheduler_attempts > 1',
        ~S'worker_attempts > 1 && scheduler_attempts > 1',
        @c_ob
      ),
      m("OB-04", @ob, ~S'persister not in [nil, :none]', ~S'persister not in [nil]', @c_ob),
      m("OB-05", @ob, ~S'      [nil] -> false', ~S'      [nil] -> true', @c_ob),
      m(
        "OB-06",
        @ob,
        ~S'Map.get(activation.authority, :shared_context) not in [nil, false, []]',
        ~S'Map.get(activation.authority, :shared_context) not in [nil]',
        @c_ob
      ),
      m(
        "OB-07",
        @ob,
        ~S'retryable?: false, reason: reason}',
        ~S'retryable?: true, reason: reason}',
        @c_ob
      ),
      m(
        "OB-08",
        @ob,
        ~S'def observation(:ok), do: %{state: :succeeded, terminal?: true}',
        ~S'def observation(:ok), do: %{state: :succeeded, terminal?: false}',
        @c_ob
      ),
      m(
        "OB-09",
        @ob,
        ~S'%{state: :snoozed, terminal?: false, retryable?: true, snooze_for: seconds}',
        ~S'%{state: :snoozed, terminal?: true, retryable?: true, snooze_for: seconds}',
        @c_ob
      ),
      m(
        "OB-10",
        @ob,
        ~S'when is_integer(seconds) and seconds >= 0 do',
        ~S'when is_integer(seconds) and seconds > 0 do',
        @c_ob
      ),
      m(
        "OB-11",
        @ob,
        ~S'nil -> %{state: :failed, terminal?: false, retryable?: true, error: error}',
        ~S'nil -> %{state: :failed, terminal?: false, retryable?: false, error: error}',
        @c_ob
      ),
      m(
        "OB-12",
        @ob,
        ~S'nil -> %{state: :unknown, terminal?: false, value: error}',
        ~S'nil -> %{state: :failed, terminal?: false, value: error}',
        @c_ob
      ),
      m("OB-13", @ob, ~S'      reason: :discard,', ~S'      reason: :cancel,', @c_ob),
      m("OB-14", @ob, ~S'if AshOban in Spark.extensions(resource) do', ~S'if true do', @c_ob),
      m("OB-15", @ob, ~S'if Spark.Dsl.is?(resource, Ash.Resource) do', ~S'if true do', @c_ob),
      m(
        "OB-16",
        @ob,
        ~S'if trigger in AshOban.Info.oban_triggers(resource) do',
        ~S'if true do',
        @c_ob
      ),
      m(
        "OB-17",
        @ob,
        ~S'|> Enum.sort_by(&{&1.kind, &1.name})',
        ~S'|> Enum.sort_by(&{&1.name, &1.kind})',
        @c_ob
      ),
      m(
        "OB-18",
        @ob,
        ~S'Enum.any?(all_activations, &(not active?(&1)))',
        ~S'Enum.any?(activations, &(not active?(&1)))',
        @c_ob
      ),
      m(
        "OB-19",
        @ob,
        ~S'all_triggers != [] && Enum.all?(all_triggers, &scheduler_identity_stable?/1)',
        ~S'Enum.all?(all_triggers, &scheduler_identity_stable?/1)',
        @c_ob
      ),
      m(
        "OB-20",
        @ob,
        ~S'chunk_processing_available?: pro?,',
        ~S'chunk_processing_available?: true,',
        @c_ob,
        "Equivalent when the installed AshOban reports pro?() == true; a kill requires a " <>
          "non-Pro environment and a court asserting chunk_processing_available? false."
      ),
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
      m("CP-01", @cp, ~S'p.capabilities != Enum.uniq(p.capabilities) ->', ~S'false ->', @c_cp),
      m("CP-02", @cp, ~S'p.capabilities == [] ->', ~S'false ->', @c_cp),
      m("CP-03", @cp, ~S'p.id in [nil, ""] ->', ~S'p.id in [nil] ->', @c_cp),
      m(
        "CP-04",
        @cp,
        ~S'match?({:error, _}, AuthorityCeiling.admit(p.authority)) ->',
        ~S'false ->',
        @c_cp
      ),
      m(
        "CP-05",
        @cp,
        ~S'attrs |> Map.get(:authority, :construct) |> safe_to_atom()',
        ~S'attrs |> Map.get(:authority, :observe) |> safe_to_atom()',
        @c_cp
      ),
      m(
        "CP-06",
        @cp,
        ~S'version: Map.get(attrs, :version, "0.0.0"),',
        ~S'version: Map.get(attrs, :version, "0.0.1"),',
        @c_cp
      ),
      m(
        "CP-07",
        @cp,
        ~S'when is_list(attrs) and is_tuple(hd(attrs)) do',
        ~S'when is_list(attrs) do',
        @c_cp
      ),
      m(
        "CP-08",
        @cp,
        ~S'&match?({:error, _}, Capability.parse(&1))',
        ~S'&match?({:error, :never}, Capability.parse(&1))',
        @c_cp
      ),
      m(
        "CP-09",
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
        ~S'topic_state.dropped + (map_size(topic_state.subscribers) - map_size(subscribers))',
        ~S'topic_state.dropped',
        @c_br
      ),
      m("TE-11", @br, ~S'Map.has_key?(topic_state.subscribers, pid) ->', ~S'false ->', @c_br),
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
        ~S'def run_id_of(%LeaseGranted{}), do: nil',
        ~S'def run_id_of(%LeaseGranted{}), do: :none',
        @c_em
      ),
      m(
        "TE-16",
        @ee,
        ~S'granted_at: opts[:granted_at] || DateTime.utc_now(),',
        ~S'granted_at: opts[:granted_at],',
        @c_em
      ),
      m(
        "TE-17",
        @ee,
        "  def run_id_of(%WalIntegrity{run_id: run_id}), do: run_id\n",
        "",
        @c_em,
        "Equivalent: deleting the specific clause falls through to the generic " <>
          "run_id_of(%{run_id: run_id}) clause, which returns the same value for WalIntegrity."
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
        ~S'"time" => DateTime.to_iso8601(e.timestamp),',
        ~S'"time" => to_string(e.timestamp),',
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
        ~S'case DateTime.shift_zone(dt, "Etc/UTC") do',
        ~S'case {:ok, dt} do',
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
