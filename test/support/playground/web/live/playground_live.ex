defmodule AshPPlan.Playground.PlaygroundLive do
  @moduledoc """
  Root LiveView orchestrating the Tactical Common Operating Picture (COP) Playground.

  Integrates:
  - Incident Action Plan (IAP) baseline vs. COP physical reality.
  - Client hooks mounting @xyflow/react canvas and timeline scrubber.
  - CAD command prompt with short syntax parsing.
  - Gross margin invariant envelope governor with fail-closed refusals.
  - Point-to-point resumptions via `AshPPlan.Playground.EngineBridge`.
  """

  use Phoenix.LiveView

  import AshPPlan.Playground.CopComponents,
    only: [
      plan_delta_tape: 1,
      margin_invariant_envelope: 1,
      force_readiness_gauge: 1,
      triage_incident_card: 1,
      incident_triage_queue: 1,
      telemetry_live_ticker: 1,
      tactical_radar_kpis: 1
    ]

  alias AshPPlan.Playground.{
    CadCommandBar,
    EngineBridge,
    ScenarioRunner,
    TelemetryBroadcaster,
    WalStore
  }

  alias AshPPlan.Reactor.Durable.Store.Wal
  alias AshPPlan.Telemetry.Broadcaster, as: AshBroadcaster

  @wal_telemetry_topic "wal:telemetry"
  @tape_cap 200
  @nte_max 2000
  @label_max_bytes 64
  @scenarios %{
    "nominal" => :nominal,
    "sub_hazard_drift" => :sub_hazard_drift,
    "margin_breach" => :margin_breach,
    "contingency_detour" => :contingency_detour
  }

  @impl true
  def mount(_params, _session, socket) do
    {store, wal_path, owns_store?} = open_or_attach_wal()
    scenario = :sub_hazard_drift
    incident = ScenarioRunner.default_incident(scenario)
    units = ScenarioRunner.default_units()
    incidents = ScenarioRunner.multi_incident_roster()

    # Pre-seed the scenario in the durable WAL store
    {:ok, _record} = EngineBridge.start_scenario(store, scenario, incident.run_id)
    tape = run_tape(store, incident.run_id)

    if connected?(socket) do
      # Subscribe to COP topics (:pg groups) and live Store.Wal Broadcaster
      TelemetryBroadcaster.subscribe(TelemetryBroadcaster.topic_telemetry())
      TelemetryBroadcaster.subscribe(TelemetryBroadcaster.topic_incidents())
      subscribe_wal_telemetry(incident.run_id)
    end

    initial_logs = [
      %{
        id: "INIT-1",
        timestamp: DateTime.utc_now() |> DateTime.to_iso8601(),
        level: "INFO",
        subsystem: "FLEET_MONITOR",
        message: "Tactical Common Operating Picture initialized across 5 facility nodes."
      },
      %{
        id: "INIT-2",
        timestamp: DateTime.utc_now() |> DateTime.to_iso8601(),
        level: "TELEMETRY",
        subsystem: "STORE_WAL",
        message: "Durable Store.Wal mounted at #{wal_path} (#{length(tape)} checkpoints)."
      }
    ]

    {:ok,
     socket
     |> assign(:store, store)
     |> assign(:wal_path, wal_path)
     |> assign(:owns_store?, owns_store?)
     |> assign(:selected_scenario, scenario)
     |> assign(:incident, incident)
     |> assign(:units, units)
     |> assign(:tape, tape)
     |> assign(:incidents, incidents)
     |> assign(:selected_incident_id, "INC-0921")
     |> assign(:logs, initial_logs)
     |> assign(:recent_telemetry_keys, [])
     |> assign(:tick_count, 0)
     |> assign(:last_status_msg, nil)}
  end

  @impl true
  def terminate(_reason, socket) do
    if socket.assigns[:owns_store?] do
      if store = socket.assigns[:store] do
        try do
          Wal.close(store)
        catch
          :exit, _ -> :ok
        end
      end

      if wal_path = socket.assigns[:wal_path] do
        File.rm(wal_path)
      end
    end

    :ok
  end

  # -- Render ------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-screen w-screen bg-black text-zinc-100 flex flex-col p-3 gap-2 overflow-hidden select-none font-sans">
      <!-- Top Row: Operational Status, Scenario Switcher & CAD Bar -->
      <header class="flex items-center justify-between gap-4 border-b border-zinc-850 pb-2">
        <div class="flex items-center gap-3">
          <span class="h-2.5 w-2.5 rounded-full bg-emerald-500 animate-ping" />
          <div>
            <h1 class="font-mono font-black text-xs tracking-widest text-zinc-200">
              TACTICAL COP // ASH_PPLAN FLIGHT DECK
            </h1>
            <div class="text-[10px] font-mono text-zinc-400">
              ACTIVE RUN: <strong class="text-zinc-200">{@incident.run_id}</strong> |
              SELECTED INCIDENT: <strong class="text-cyan-400">{@selected_incident_id}</strong>
            </div>
          </div>
        </div>

        <!-- Scenario Switcher Buttons -->
        <div class="flex items-center gap-1 font-mono text-[10px]">
          <button
            phx-click="select_scenario"
            phx-value-scenario="nominal"
            class={[
              "px-2 py-1 rounded border",
              @selected_scenario == :nominal && "bg-emerald-950 text-emerald-300 border-emerald-700",
              @selected_scenario != :nominal && "bg-zinc-900 text-zinc-400 border-zinc-800"
            ]}
          >
            Nominal
          </button>
          <button
            phx-click="select_scenario"
            phx-value-scenario="sub_hazard_drift"
            class={[
              "px-2 py-1 rounded border",
              @selected_scenario == :sub_hazard_drift && "bg-amber-950 text-amber-300 border-amber-700",
              @selected_scenario != :sub_hazard_drift && "bg-zinc-900 text-zinc-400 border-zinc-800"
            ]}
          >
            Hazard Drift
          </button>
          <button
            phx-click="select_scenario"
            phx-value-scenario="margin_breach"
            class={[
              "px-2 py-1 rounded border",
              @selected_scenario == :margin_breach && "bg-rose-950 text-rose-300 border-rose-700",
              @selected_scenario != :margin_breach && "bg-zinc-900 text-zinc-400 border-zinc-800"
            ]}
          >
            Margin Breach
          </button>
          <button
            phx-click="select_scenario"
            phx-value-scenario="contingency_detour"
            class={[
              "px-2 py-1 rounded border",
              @selected_scenario == :contingency_detour && "bg-cyan-950 text-cyan-300 border-cyan-700",
              @selected_scenario != :contingency_detour && "bg-zinc-900 text-zinc-400 border-zinc-800"
            ]}
          >
            FOND Detour
          </button>
        </div>

        <div class="w-1/3">
          <.live_component module={CadCommandBar} id="cad-bar" />
        </div>
      </header>

      <!-- KPI Summary Strip -->
      <.tactical_radar_kpis incidents={@incidents} tick_count={@tick_count} />

      <!-- Main Stage: Left Triage (25%) + Center Stage (50%) + Right Rail (25%) -->
      <main class="flex-1 grid grid-cols-12 gap-2 min-h-0">
        <!-- Left Rail: Multi-Incident Triage Queue (Hive Stream) -->
        <section class="col-span-3 h-full min-h-0">
          <.incident_triage_queue incidents={@incidents} selected_id={@selected_incident_id} />
        </section>

        <!-- Center Stage: Live Causal DAG + Plan Delta Tape -->
        <section class="col-span-6 flex flex-col gap-2 h-full min-h-0">
          <!-- React Flow Canvas Container (mounted via client hook) -->
          <div class="flex-1 bg-zinc-950 border border-zinc-800 rounded-lg overflow-hidden relative min-h-[220px]">
            <div class="absolute top-2 left-2 z-10 font-mono text-[10px] text-zinc-400 bg-zinc-900/90 px-2 py-1 rounded border border-zinc-800">
              CAUSAL DAG // @xyflow/react
            </div>

            <!-- React hook mount target -->
            <div
              id="react-flow-stage"
              phx-hook="ReactFlowHook"
              phx-update="ignore"
              data-run-id={@incident.run_id}
              data-steps={Jason.encode!(@incident.steps)}
              class="w-full h-full"
            >
              <!-- Static / SSR fallback when JS bundle is detached -->
              <div class="w-full h-full flex items-center justify-center font-mono text-xs text-zinc-500 p-4">
                <div class="text-center space-y-2">
                  <div class="text-zinc-400 font-bold">Interactive P-PLAN Topology Stage</div>
                  <div class="text-[11px] text-zinc-600">
                    Active Run: {@incident.run_id} | Checkpoints: {length(@tape)}
                  </div>
                </div>
              </div>
            </div>
          </div>

          <!-- Dual-track Delta Tape -->
          <.plan_delta_tape
            run_id={@incident.run_id}
            steps={@incident.steps}
            hazard_z={@incident.hazard_z}
          />

          <!-- Timeline Scrubber Container (mounted via client hook) -->
          <div
            id="forensic-scrubber-stage"
            phx-hook="ScrubberHook"
            phx-update="ignore"
            data-tape={Jason.encode!(@tape)}
            class="h-10 bg-zinc-950 border border-zinc-800 rounded-lg px-3 py-1 font-mono text-[10px] flex items-center justify-between text-zinc-400"
          >
            <span>FORENSIC TIMELINE SCRUBBER [VISX]</span>
            <span>CHECKPOINT TAPE: {length(@tape)} COMMITS</span>
          </div>
        </section>

        <!-- Right Rail: Triage Tray, Margin Envelope & Force Readiness -->
        <aside class="col-span-3 flex flex-col gap-2 overflow-y-auto pr-1">
          <%= if @incident.hazard_z >= 2.5 do %>
            <.triage_incident_card incident={@incident} />
          <% end %>

          <.margin_invariant_envelope
            client_nte={@incident.client_nte}
            sub_quote={@incident.sub_quote}
            floor_pct={@incident.floor_pct}
          />

          <!-- Parameter Invariant Slider -->
          <div class="bg-zinc-950 border border-zinc-800 rounded p-3 font-mono text-xs space-y-2">
            <div class="flex justify-between items-center text-zinc-400 text-[11px]">
              <span>ADJUST NTE CEILING:</span>
              <span class="text-zinc-200 font-bold">${@incident.client_nte}</span>
            </div>
            <input
              id="nte-slider"
              type="range"
              min="800"
              max="2000"
              step="50"
              value={@incident.client_nte}
              phx-change="adjust_nte"
              name="nte"
              class="w-full accent-emerald-500 cursor-pointer"
            />
          </div>

          <!-- Unit Force Readiness Roster -->
          <div class="space-y-2">
            <h3 class="font-mono text-xs text-zinc-400 font-bold uppercase tracking-wider">
              FORCE READINESS (UNITS)
            </h3>
            <%= for unit <- @units do %>
              <.force_readiness_gauge unit={unit} />
            <% end %>
          </div>

          <%= if @last_status_msg do %>
            <div
              id="last-status-toast"
              class="p-2 rounded font-mono text-[11px] bg-zinc-900 border border-zinc-750 text-emerald-400"
            >
              {@last_status_msg}
            </div>
          <% end %>
        </aside>
      </main>

      <!-- Bottom Stage: Live Scrolling Telemetry Ticker -->
      <footer>
        <.telemetry_live_ticker logs={@logs} tick_count={@tick_count} />
      </footer>
    </div>
    """
  end

  # -- Event Handlers ----------------------------------------------------------

  @impl true
  def handle_event(event, _params, %{assigns: %{store: nil}} = socket)
      when event in [
             "select_incident",
             "adjust_nte",
             "select_scenario",
             "quick_signal",
             "emit_engine_signal"
           ] do
    {:noreply, refuse(socket, "REFUSED: store unavailable after failed crash recovery.")}
  end

  def handle_event("select_incident", %{"incident_id" => inc_id}, socket) do
    # Find incident in roster
    selected = Enum.find(socket.assigns.incidents, fn i -> i.id == inc_id end)

    if selected do
      store = active_store(socket)

      incident = %{
        socket.assigns.incident
        | run_id: "RUN-" <> selected.id,
          work_order: selected.id,
          trade: selected.trade,
          client_nte: selected.nte_cap,
          sub_quote: selected.sub_quote,
          hazard_z: selected.z_score,
          sla_runway_minutes: selected.sla_remaining_min
      }

      if connected?(socket), do: subscribe_run_topic(incident.run_id)
      tape = run_tape(store, incident.run_id)

      {:noreply,
       socket
       |> assign(:store, store)
       |> assign(:selected_incident_id, inc_id)
       |> assign(:incident, incident)
       |> assign(:tape, tape)
       |> assign(:last_status_msg, "Switched active incident to #{inc_id} (#{selected.title})")}
    else
      {:noreply, socket}
    end
  end

  def handle_event("adjust_nte", %{"nte" => nte_str}, socket) do
    case Integer.parse(to_string(nte_str)) do
      {nte, ""} when nte >= 0 and nte <= @nte_max ->
        adjust_nte(nte, socket)

      {nte, ""} when nte > @nte_max ->
        {:noreply, refuse(socket, "REFUSED: NTE exceeds $#{@nte_max} ceiling.")}

      _ ->
        {:noreply, refuse(socket, "REFUSED: NTE must be a non-negative integer.")}
    end
  end

  def handle_event("select_scenario", %{"scenario" => scenario_str}, socket) do
    case Map.fetch(@scenarios, scenario_str) do
      {:ok, scenario} -> select_scenario(scenario, socket)
      :error -> {:noreply, refuse(socket, "REFUSED: Unknown scenario.")}
    end
  end

  def handle_event("quick_signal", %{"action" => "confirmed_driving"}, socket) do
    store = active_store(socket)
    run_id = socket.assigns.incident.run_id

    # Emit signal extending hazard timer and returning step to active
    case EngineBridge.resume_gate(store, run_id, :gate_approved, %{
           status: :confirmed_driving,
           extend_minutes: 15
         }) do
      {:ok, _} ->
        steps = advance_step_status(socket.assigns.incident.steps, "ack", :completed)
        steps = advance_step_status(steps, "arrive", :active)
        incident = %{socket.assigns.incident | hazard_z: 1.2, steps: steps}
        tape = run_tape(store, run_id)

        {:noreply,
         socket
         |> assign(:store, store)
         |> assign(:incident, incident)
         |> assign(:tape, tape)
         |> assign(:last_status_msg, "Confirmed driving. Hazard timer reset.")}

      {:error, reason} ->
        {:noreply, refuse(socket, "Signal error: #{inspect(reason)}")}
    end
  end

  def handle_event("quick_signal", %{"action" => "emergency_detour"}, socket) do
    store = active_store(socket)
    run_id = socket.assigns.incident.run_id

    case EngineBridge.synthesize_detour(store, run_id) do
      {:ok, _} ->
        incident = ScenarioRunner.default_incident(:contingency_detour)
        tape = run_tape(store, run_id)

        {:noreply,
         socket
         |> assign(:store, store)
         |> assign(:selected_scenario, :contingency_detour)
         |> assign(:incident, incident)
         |> assign(:tape, tape)
         |> assign(:last_status_msg, "FOND Detour activated. Re-routed to Tier-2 vendor.")}

      {:error, reason} ->
        {:noreply, refuse(socket, "Detour error: #{inspect(reason)}")}
    end
  end

  def handle_event("quick_signal", %{"action" => "queue_secondary"}, socket) do
    {:noreply, assign(socket, :last_status_msg, "Secondary subcontractor queued.")}
  end

  def handle_event(
        "emit_engine_signal",
        %{"run_id" => run_id, "label" => label, "payload" => payload},
        socket
      ) do
    cond do
      run_id != socket.assigns.incident.run_id ->
        {:noreply, refuse(socket, "Signal refused: run_id is not the selected incident's run.")}

      not is_binary(label) or byte_size(label) > @label_max_bytes ->
        {:noreply, refuse(socket, "Signal refused: label must be a string of at most 64 bytes.")}

      not is_map(payload) ->
        {:noreply, refuse(socket, "Signal refused: payload must be a map.")}

      true ->
        emit_engine_signal(socket, run_id, label, payload)
    end
  end

  def handle_event(event, _params, socket)
      when event in ["select_incident", "adjust_nte", "quick_signal", "emit_engine_signal"] do
    {:noreply, refuse(socket, "REFUSED: malformed parameters for #{event}.")}
  end

  defp emit_engine_signal(socket, run_id, label, payload) do
    store = active_store(socket)

    case EngineBridge.resume_gate(store, run_id, label, payload) do
      {:ok, _} ->
        steps = advance_step_status(socket.assigns.incident.steps, to_string(label), :completed)
        incident = %{socket.assigns.incident | steps: steps}
        tape = run_tape(store, run_id)

        {:noreply,
         socket
         |> assign(:store, store)
         |> assign(:incident, incident)
         |> assign(:tape, tape)
         |> assign(:last_status_msg, "Signal #{label} processed.")}

      {:error, reason} ->
        {:noreply, assign(socket, :last_status_msg, "Signal error: #{inspect(reason)}")}
    end
  end

  defp refuse(socket, msg) do
    socket
    |> put_flash(:error, msg)
    |> assign(:last_status_msg, msg)
  end

  defp run_tape(store, run_id) do
    store |> EngineBridge.get_run_tape(run_id) |> Enum.take(@tape_cap)
  end

  defp select_scenario(scenario, socket) do
    store = active_store(socket)
    incident = ScenarioRunner.default_incident(scenario)

    {:ok, _record} = EngineBridge.start_scenario(store, scenario, incident.run_id)
    if connected?(socket), do: subscribe_run_topic(incident.run_id)
    tape = run_tape(store, incident.run_id)

    {:noreply,
     socket
     |> assign(:store, store)
     |> assign(:selected_scenario, scenario)
     |> assign(:incident, incident)
     |> assign(:tape, tape)
     |> assign(:last_status_msg, "Switched scenario: #{scenario}")}
  end

  defp adjust_nte(nte, socket) do
    store = active_store(socket)
    incident = %{socket.assigns.incident | client_nte: nte}
    quote_val = incident.sub_quote

    # Evaluate margin invariant
    case EngineBridge.bump_nte(
           store,
           incident.run_id,
           nte,
           quote_val,
           incident.floor_pct
         ) do
      {:ok, _result} ->
        steps = advance_step_status(incident.steps, "diagnose", :completed)
        incident = %{incident | steps: steps}
        tape = run_tape(store, incident.run_id)

        {:noreply,
         socket
         |> assign(:store, store)
         |> assign(:incident, incident)
         |> assign(:tape, tape)
         |> assign(:last_status_msg, "NTE BUMP COMMITTED: $#{nte}")}

      {:error, {:refusal, :margin_invariant_breach, _details}} ->
        steps = advance_step_status(incident.steps, "diagnose", :blocked)
        incident = %{incident | steps: steps}

        {:noreply,
         socket
         |> assign(:store, store)
         |> assign(:incident, incident)
         |> assign(:last_status_msg, "REFUSED: Margin below 22% floor!")}

      {:error, reason} ->
        {:noreply, refuse(socket, "REFUSED: NTE bump failed: #{inspect(reason)}")}
    end
  end

  # -- CAD Actions -------------------------------------------------------------

  @impl true
  def handle_info({:cad_action, :bump_nte, _wo_id, _}, %{assigns: %{store: nil}} = socket) do
    {:noreply, refuse(socket, "REFUSED: store unavailable after failed crash recovery.")}
  end

  def handle_info({:cad_action, :bump_nte, wo_id, %{nte: amount}}, socket) do
    # Target wo_id mapped to active run_id
    store = active_store(socket)
    run_id = socket.assigns.incident.run_id
    quote_val = socket.assigns.incident.sub_quote

    case EngineBridge.bump_nte(
           store,
           run_id,
           amount,
           quote_val,
           socket.assigns.incident.floor_pct
         ) do
      {:ok, _} ->
        steps = advance_step_status(socket.assigns.incident.steps, "diagnose", :completed)
        incident = %{socket.assigns.incident | client_nte: amount, steps: steps}
        tape = run_tape(store, run_id)

        {:noreply,
         socket
         |> assign(:store, store)
         |> assign(:incident, incident)
         |> assign(:tape, tape)
         |> assign(:last_status_msg, "CAD: NTE updated to $#{amount} for #{wo_id}")}

      {:error, {:refusal, :margin_invariant_breach, _}} ->
        steps = advance_step_status(socket.assigns.incident.steps, "diagnose", :blocked)
        incident = %{socket.assigns.incident | client_nte: amount, steps: steps}

        {:noreply,
         socket
         |> assign(:store, store)
         |> assign(:incident, incident)
         |> assign(:last_status_msg, "CAD REFUSAL: NTE $#{amount} breaches 22% margin floor!")}

      {:error, reason} ->
        {:noreply, refuse(socket, "CAD REFUSAL: NTE bump failed: #{inspect(reason)}")}
    end
  end

  def handle_info({:cad_action, :dispatch, wo_id, %{vendor: vendor_id}}, socket) do
    {:noreply, assign(socket, :last_status_msg, "CAD: Dispatched #{wo_id} -> #{vendor_id}")}
  end

  def handle_info({:cad_action, :detour, _wo_id}, socket) do
    handle_event("quick_signal", %{"action" => "emergency_detour"}, socket)
  end

  def handle_info({:cad_action, :reset, _, _}, socket) do
    incident = ScenarioRunner.default_incident(:sub_hazard_drift)
    {:noreply, assign(socket, :incident, incident)}
  end

  def handle_info({:cad_action, :crash, _, _}, socket) do
    # Real WAL crash/recovery: close the store and reopen from the .wal file on disk.
    reopened =
      if socket.assigns[:owns_store?] do
        :ok = Wal.close(socket.assigns.store)
        Wal.open(socket.assigns.wal_path)
      else
        WalStore.reopen!()
      end

    case reopened do
      {:ok, reopened_store} ->
        tape = run_tape(reopened_store, socket.assigns.incident.run_id)

        {:noreply,
         socket
         |> assign(:store, reopened_store)
         |> assign(:tape, tape)
         |> assign(
           :last_status_msg,
           "CRASH RECOVERY: Store.Wal closed and reopened (#{length(tape)} checkpoints preserved)."
         )
         |> push_event("telemetry_update", %{
           event: "wal_reopened",
           wal_path: socket.assigns.wal_path,
           checkpoints: length(tape)
         })}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:store, nil)
         |> assign(:tape, [])
         |> refuse("Crash recovery failed: #{inspect(reason)}; store unavailable.")}
    end
  end

  # -- Telemetry Updates -------------------------------------------------------

  def handle_info(
        {:telemetry_tick, %{event: :hive_tick, tick: tick, incidents: incidents, log: log}},
        socket
      ) do
    # Rolling 35-item log tape
    updated_logs = [log | Enum.take(socket.assigns.logs, 34)]

    # Keep active incident updated with fresh z_score and sla countdown if matched
    active_inc =
      if selected = Enum.find(incidents, fn i -> i.id == socket.assigns.selected_incident_id end) do
        %{
          socket.assigns.incident
          | hazard_z: selected.z_score,
            sla_runway_minutes: selected.sla_remaining_min
        }
      else
        socket.assigns.incident
      end

    {:noreply,
     socket
     |> assign(:tick_count, tick)
     |> assign(:incidents, incidents)
     |> assign(:incident, active_inc)
     |> assign(:logs, updated_logs)
     |> push_event("hive_telemetry_tick", %{tick: tick, log: log})}
  end

  def handle_info(
        {:telemetry_tick, %{event: :anomaly_injected, incident_id: _inc_id, log: log}},
        socket
      ) do
    updated_logs = [log | Enum.take(socket.assigns.logs, 34)]
    {:noreply, assign(socket, :logs, updated_logs)}
  end

  def handle_info({:telemetry_tick, payload}, socket) do
    # Pushes live event to client hook
    {:noreply, push_event(socket, "telemetry_update", payload)}
  end

  def handle_info({:checkpoint_committed, cp}, socket) do
    tape = Enum.take([cp | socket.assigns.tape], @tape_cap)

    {:noreply,
     socket
     |> assign(:tape, tape)
     |> push_event("tape_append", cp)}
  end

  def handle_info({:ash_pplan_telemetry, event}, socket) do
    dedup_key = {event.type, event.data}
    recent = socket.assigns[:recent_telemetry_keys] || []

    if dedup_key in recent do
      {:noreply, socket}
    else
      updated_recent = [dedup_key | Enum.take(recent, 31)]
      log = format_wal_telemetry_log(event)
      updated_logs = [log | Enum.take(socket.assigns.logs, 34)]
      store = active_store(socket)

      tape =
        if store != nil and event.run_id == socket.assigns.incident.run_id and
             event.type in [:wal_frame_committed, :checkpoint_committed] do
          run_tape(store, socket.assigns.incident.run_id)
        else
          socket.assigns.tape
        end

      {:noreply,
       socket
       |> assign(:store, store)
       |> assign(:tape, tape)
       |> assign(:logs, updated_logs)
       |> assign(:recent_telemetry_keys, updated_recent)
       |> push_event("telemetry_update", %{
         topic: to_string(event.topic),
         type: event.type,
         run_id: event.run_id && to_string(event.run_id),
         seq: event.seq,
         log: log
       })}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # -- Helpers -----------------------------------------------------------------

  defp open_or_attach_wal do
    case WalStore.get() do
      %Wal{} = shared_wal ->
        {shared_wal, shared_wal.path, false}

      nil ->
        path =
          Path.join(
            System.tmp_dir!(),
            "ash_pplan_playground_live_#{System.unique_integer([:positive])}.wal"
          )

        {:ok, wal} = Wal.open(path)
        {wal, path, true}
    end
  end

  defp active_store(socket) do
    if socket.assigns[:owns_store?] do
      socket.assigns.store
    else
      WalStore.get() || socket.assigns.store
    end
  end

  defp subscribe_wal_telemetry(run_id) do
    if Process.whereis(AshBroadcaster) do
      AshBroadcaster.subscribe(AshBroadcaster, @wal_telemetry_topic)
      subscribe_run_topic(run_id)
    end
  end

  defp subscribe_run_topic(run_id) when is_binary(run_id) do
    if Process.whereis(AshBroadcaster) do
      AshBroadcaster.subscribe(AshBroadcaster, run_id)
    end
  end

  defp subscribe_run_topic(_), do: :ok

  defp format_wal_telemetry_log(%{
         type: type,
         run_id: run_id,
         seq: seq,
         data: data,
         emitted_at: emitted_at
       }) do
    {level, subsystem, message} =
      case data do
        %AshPPlan.Telemetry.Emit.Event.WalFrameCommitted{op: op, step_key: step_key, status: st} ->
          detail =
            [
              if(step_key, do: "step=#{step_key}"),
              if(st, do: "status=#{st}")
            ]
            |> Enum.reject(&is_nil/1)
            |> Enum.join(" ")

          {"TELEMETRY", "STORE_WAL",
           "[#{run_id}] WAL #{op} (seq=#{data.seq || seq})#{if detail != "", do: " " <> detail, else: ""}"}

        %AshPPlan.Telemetry.Emit.Event.WalIntegrity{store: path, error: err} ->
          {"ALERT", "STORE_WAL", "WAL integrity error on #{path}: #{inspect(err)}"}

        %AshPPlan.Telemetry.Emit.Event.InvariantRefused{invariant: inv, detail: detail} ->
          {"ALERT", "HEALTH_GATE",
           "[#{run_id}] Invariant refused #{inspect(inv)}: #{inspect(detail)}"}

        %AshPPlan.Telemetry.Event.HazardTripped{hazard: hazard, detail: detail} ->
          {"ALERT", "HAZARD_GUARD",
           "[#{run_id}] Hazard tripped #{inspect(hazard)}: #{inspect(detail)}"}

        %AshPPlan.Telemetry.Event.RunStatusChanged{from: from, to: to} ->
          {"TELEMETRY", "DURABLE_ENGINE", "[#{run_id}] Status #{from} -> #{to}"}

        %AshPPlan.Telemetry.Event.CheckpointCommitted{step_count: count} ->
          {"TELEMETRY", "DURABLE_ENGINE",
           "[#{run_id}] Checkpoint committed (steps=#{inspect(count)})"}

        _ ->
          {"INFO", "WAL_TELEMETRY", "[#{run_id || "fleet"}] #{type} (seq=#{seq})"}
      end

    %{
      id: "WAL-#{seq}-#{System.unique_integer([:positive])}",
      timestamp: DateTime.to_iso8601(emitted_at),
      level: level,
      subsystem: subsystem,
      message: message
    }
  end

  defp advance_step_status(steps, step_id, new_status) do
    Enum.map(steps, fn step ->
      if step.id == step_id or String.contains?(to_string(step.id), to_string(step_id)) do
        Map.put(step, :status, new_status)
      else
        step
      end
    end)
  end
end
