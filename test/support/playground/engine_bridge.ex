defmodule AshPPlan.Playground.EngineBridge do
  @moduledoc """
  Translates Tactical COP LiveView/CAD events into addressed operations on the
  `AshPPlan.Reactor.Durable` engine and store.

  All mutations respect the formal boundary:
  - Resumptions are point-to-point addressed by `run_id` + `waiter_label`.
  - Financial adjustments (`bump_nte/5`) enforce the 22% gross margin invariant,
    failing closed with structured refusals when breached.
  - Checkpoint tapes are read directly from the persistent store.
  """

  alias AshPPlan.Reactor.Durable.Engine
  alias AshPPlan.Reactor.Durable.Store.Wal

  @doc """
  Initiates a scenario run in the durable WAL store.
  """
  @spec start_scenario(Wal.t(), atom(), String.t()) ::
          {:ok, AshPPlan.Reactor.Durable.Record.t()} | {:error, term()}
  def start_scenario(store, scenario_type \\ :nominal, run_id \\ "rel-1") do
    now = DateTime.utc_now()

    attrs = %{
      id: run_id,
      status: :waiting,
      scenario: scenario_type,
      started_at: now
    }

    case Wal.start_run(store, attrs) do
      {:ok, record} ->
        # Pre-seed initial committed checkpoint
        _ =
          Wal.record(
            store,
            run_id,
            "step-1-intake",
            "intake_validated",
            %{status: :admitted, timestamp: now},
            %{actor: "DispatcherAgent", seq: 1}
          )

        # Park on the approval gate
        _ =
          Wal.park(
            store,
            run_id,
            "gate_approved",
            :signal,
            DateTime.add(now, 3600, :second),
            []
          )

        {:ok, record}

      {:error, :exists} ->
        {:ok, Wal.get_run(store, run_id)}
    end
  end

  @doc """
  Delivers an addressed resumption signal to a paused gate.
  """
  @spec resume_gate(Wal.t(), String.t(), atom() | String.t(), map()) ::
          {:ok, map()} | {:error, term()}
  def resume_gate(store, run_id, label, payload) do
    label_str = to_string(label)

    with {:ok, _signal} <- Wal.deliver_signal(store, run_id, label_str, payload) do
      case Wal.get_run(store, run_id) do
        %{model: nil, status: status} ->
          # Synthetic scenario without a compiled Reactor model: keep run non-terminal
          # while persisting the signal frame in Store.Wal.
          {:ok, %{status: status, signal: label_str}}

        nil ->
          {:ok, %{status: :waiting, signal: label_str}}

        _record ->
          case Engine.attempt(store, run_id, store_module: Wal) do
            {:completed, res} -> {:ok, %{status: :completed, result: res}}
            {:parked, next_gate} -> {:ok, %{status: :parked, gate: next_gate}}
            {:refused, reason} -> {:error, {:refusal, reason}}
            :ended -> {:ok, %{status: :ended}}
            :taken -> {:ok, %{status: :claimed_by_other}}
            other -> {:ok, %{status: :advanced, outcome: other}}
          end
      end
    end
  end

  @doc """
  Adjusts the Not-To-Exceed (NTE) financial ceiling while enforcing the gross margin floor.
  Fails closed if `margin < floor_pct`.
  """
  @spec bump_nte(Wal.t(), String.t(), number(), number(), float()) ::
          {:ok, map()} | {:error, {:refusal, :margin_invariant_breach, map()}}
  def bump_nte(store, run_id, nte_amount, quote_amount, floor_pct \\ 22.0) do
    nte = nte_amount * 1.0
    quote_val = quote_amount * 1.0

    margin_pct =
      if nte > 0 do
        (nte - quote_val) / nte * 100.0
      else
        0.0
      end

    if margin_pct >= floor_pct do
      payload = %{
        nte: nte,
        quote: quote_val,
        margin: Float.round(margin_pct, 2),
        approved: true
      }

      # Record checkpoint confirming the financial envelope admission
      _ =
        Wal.record(
          store,
          run_id,
          "step-nte-adjustment",
          "financial_envelope_admitted",
          payload,
          %{seq: System.unique_integer([:positive])}
        )

      resume_gate(store, run_id, :gate_approved, payload)
    else
      {:error,
       {:refusal, :margin_invariant_breach,
        %{
          computed_margin: Float.round(margin_pct, 2),
          required_floor: floor_pct,
          nte: nte,
          quote: quote_val
        }}}
    end
  end

  @doc """
  Synthesizes a FOND contingency detour to route around an abandoned or declined task.
  """
  @spec synthesize_detour(Wal.t(), String.t(), map()) :: {:ok, map()}
  def synthesize_detour(store, run_id, params \\ %{}) do
    now = DateTime.utc_now()
    detour_payload = Map.merge(%{tier: 2, action: :detour_activated, timestamp: now}, params)

    _ =
      Wal.record(
        store,
        run_id,
        "step-detour-synthesis",
        "contingency_detour_admitted",
        detour_payload,
        %{seq: System.unique_integer([:positive])}
      )

    resume_gate(store, run_id, :gate_approved, %{detour: detour_payload})
  end

  @doc """
  Reads standing checkpoints for a run from the WAL store.
  """
  @spec get_run_tape(Wal.t(), String.t()) :: [map()]
  def get_run_tape(store, run_id) do
    case Wal.checkpoints(store, run_id) do
      checkpoints when is_map(checkpoints) ->
        checkpoints
        |> Map.values()
        |> Enum.sort_by(& &1.seq)
        |> Enum.map(fn cp ->
          %{
            id: cp.step_key,
            label: cp.label,
            output: cp.output,
            seq: cp.seq
          }
        end)

      _ ->
        []
    end
  end
end

defmodule AshPPlan.Playground.ScenarioRunner do
  @moduledoc """
  Pre-loaded operational test scenarios and Digital Twin data models for the
  Tactical Common Operating Picture (COP) Playground.

  Models:
  - Incident Action Plan (IAP) target milestones vs. COP real timestamps.
  - Multi-incident fleet roster running concurrently.
  - Subcontractor Twin latency distributions (median, MAD, and hazard Z-score).
  - Force readiness roster with trade licensing and COI certification status.
  """

  @doc """
  Returns a roster of 5 concurrent active operational incidents across municipalities.
  """
  def multi_incident_roster do
    [
      default_incident(:sub_hazard_drift),
      %{
        run_id: "rel-2",
        work_order: "WO-8924",
        site: "Site #108 (Oakland, CA)",
        trade: "480V Commercial Electrical",
        hazard_z: 0.92,
        client_nte: 2500,
        sub_quote: 1800,
        floor_pct: 22.0,
        sla_runway_minutes: 114,
        technician: %{
          name: "Carlos Reyes",
          phone: "555-0812",
          vendor: "Bay Area Electric C-10",
          median_latency: 22,
          mad: 5,
          elapsed_minutes: 24
        },
        steps: [
          %{
            id: "intake",
            label: "Work Order Intake",
            baseline_t: 5,
            actual_t: 4,
            status: :completed
          },
          %{
            id: "ack",
            label: "Master Electrician Ack",
            baseline_t: 20,
            actual_t: 18,
            status: :completed
          },
          %{
            id: "arrive",
            label: "Geofence Entry",
            baseline_t: 50,
            actual_t: 46,
            status: :completed
          },
          %{
            id: "diagnose",
            label: "Transformer Isolation",
            baseline_t: 90,
            actual_t: nil,
            status: :active
          },
          %{
            id: "reconcile",
            label: "City Permit Sign-off",
            baseline_t: 140,
            actual_t: nil,
            status: :unadmitted
          }
        ]
      },
      %{
        run_id: "rel-3",
        work_order: "WO-8928",
        site: "Site #305 (Chicago, IL)",
        trade: "Commercial HVAC (10-Ton Rooftop)",
        hazard_z: 1.45,
        client_nte: 4800,
        sub_quote: 3450,
        floor_pct: 22.0,
        sla_runway_minutes: 68,
        technician: %{
          name: "Elena Rostova",
          phone: "555-0399",
          vendor: "Windy City Mechanical",
          median_latency: 30,
          mad: 8,
          elapsed_minutes: 42
        },
        steps: [
          %{
            id: "intake",
            label: "Work Order Intake",
            baseline_t: 5,
            actual_t: 5,
            status: :completed
          },
          %{
            id: "permit",
            label: "City Crane Permit Gate",
            baseline_t: 25,
            actual_t: 22,
            status: :completed
          },
          %{
            id: "arrive",
            label: "Crane On Scene",
            baseline_t: 60,
            actual_t: 58,
            status: :completed
          },
          %{
            id: "hoist",
            label: "Compressor Lift",
            baseline_t: 100,
            actual_t: nil,
            status: :active
          },
          %{
            id: "reconcile",
            label: "Structural Load Verification",
            baseline_t: 160,
            actual_t: nil,
            status: :unadmitted
          }
        ]
      },
      %{
        run_id: "rel-4",
        work_order: "WO-8931",
        site: "Site #512 (Sacramento, CA)",
        trade: "Ammonia Cold Storage Safety",
        hazard_z: 0.38,
        client_nte: 1200,
        sub_quote: 850,
        floor_pct: 22.0,
        sla_runway_minutes: 175,
        technician: %{
          name: "Mark Henderson",
          phone: "555-0721",
          vendor: "NorCal Industrial",
          median_latency: 18,
          mad: 4,
          elapsed_minutes: 16
        },
        steps: [
          %{
            id: "intake",
            label: "Emergency Telemetry Tripped",
            baseline_t: 5,
            actual_t: 3,
            status: :completed
          },
          %{
            id: "ack",
            label: "Hazmat Tech Ack",
            baseline_t: 15,
            actual_t: 12,
            status: :completed
          },
          %{
            id: "arrive",
            label: "Ventilation Air-Gap Check",
            baseline_t: 35,
            actual_t: 31,
            status: :completed
          },
          %{
            id: "diagnose",
            label: "PPM Sensor Calibration",
            baseline_t: 60,
            actual_t: 55,
            status: :completed
          },
          %{
            id: "reconcile",
            label: "EPA 608 Level 4 Clearance",
            baseline_t: 90,
            actual_t: nil,
            status: :active
          }
        ]
      },
      %{
        run_id: "rel-5",
        work_order: "WO-8935",
        site: "Site #201 (San Francisco, CA)",
        trade: "Commercial Boiler Water Tube",
        hazard_z: 1.88,
        client_nte: 1000,
        sub_quote: 890,
        floor_pct: 22.0,
        sla_runway_minutes: 28,
        technician: %{
          name: "James Kelly",
          phone: "555-0455",
          vendor: "Pacific Boiler & Steam",
          median_latency: 20,
          mad: 5,
          elapsed_minutes: 29
        },
        steps: [
          %{
            id: "intake",
            label: "Work Order Intake",
            baseline_t: 5,
            actual_t: 4,
            status: :completed
          },
          %{
            id: "ack",
            label: "Boiler Tech Dispatch",
            baseline_t: 20,
            actual_t: 19,
            status: :completed
          },
          %{
            id: "arrive",
            label: "Basement Geofence Ping",
            baseline_t: 45,
            actual_t: 42,
            status: :completed
          },
          %{
            id: "diagnose",
            label: "Pressure Vessel Hydro-Test",
            baseline_t: 80,
            actual_t: 78,
            status: :blocked
          },
          %{
            id: "reconcile",
            label: "ASME Certificate Stamp",
            baseline_t: 130,
            actual_t: nil,
            status: :unadmitted
          }
        ]
      }
    ]
  end

  @doc """
  Returns an incident model by scenario type.
  """
  def default_incident(scenario \\ :sub_hazard_drift) do
    case scenario do
      :nominal ->
        %{
          run_id: "rel-1",
          work_order: "WO-8921",
          site: "Site #402 (San Jose, CA)",
          trade: "Commercial Refrigeration",
          hazard_z: 0.8,
          client_nte: 1400,
          sub_quote: 1000,
          floor_pct: 22.0,
          sla_runway_minutes: 95,
          steps: [
            %{
              id: "intake",
              label: "Work Order Intake",
              baseline_t: 5,
              actual_t: 4,
              status: :completed
            },
            %{
              id: "ack",
              label: "Subcontractor Ack",
              baseline_t: 15,
              actual_t: 12,
              status: :completed
            },
            %{
              id: "arrive",
              label: "Geofence Arrival",
              baseline_t: 45,
              actual_t: 40,
              status: :completed
            },
            %{
              id: "diagnose",
              label: "Diagnosis & Quote",
              baseline_t: 75,
              actual_t: nil,
              status: :active
            },
            %{
              id: "reconcile",
              label: "Final Billing & Sign-off",
              baseline_t: 120,
              actual_t: nil,
              status: :unadmitted
            }
          ]
        }

      :sub_hazard_drift ->
        %{
          run_id: "rel-1",
          work_order: "WO-8921",
          site: "Site #402 (San Jose, CA)",
          trade: "Commercial Refrigeration (Walk-in Cooler)",
          hazard_z: 2.81,
          client_nte: 1000,
          sub_quote: 750,
          floor_pct: 22.0,
          sla_runway_minutes: 42,
          technician: %{
            name: "Dave Miller",
            phone: "555-0143",
            vendor: "Apex Mechanical",
            median_latency: 14,
            mad: 4,
            elapsed_minutes: 38
          },
          steps: [
            %{
              id: "intake",
              label: "Work Order Intake",
              baseline_t: 5,
              actual_t: 4,
              status: :completed
            },
            %{
              id: "ack",
              label: "Subcontractor Ack",
              baseline_t: 15,
              actual_t: 38,
              status: :drift
            },
            %{
              id: "arrive",
              label: "Geofence Arrival",
              baseline_t: 45,
              actual_t: nil,
              status: :blocked
            },
            %{
              id: "diagnose",
              label: "Diagnosis & Quote",
              baseline_t: 75,
              actual_t: nil,
              status: :unadmitted
            },
            %{
              id: "reconcile",
              label: "Final Billing & Sign-off",
              baseline_t: 120,
              actual_t: nil,
              status: :unadmitted
            }
          ]
        }

      :margin_breach ->
        %{
          run_id: "rel-1",
          work_order: "WO-8921",
          site: "Site #402 (San Jose, CA)",
          trade: "Commercial Refrigeration",
          hazard_z: 1.2,
          client_nte: 1000,
          sub_quote: 880,
          floor_pct: 22.0,
          sla_runway_minutes: 60,
          steps: [
            %{
              id: "intake",
              label: "Work Order Intake",
              baseline_t: 5,
              actual_t: 5,
              status: :completed
            },
            %{
              id: "ack",
              label: "Subcontractor Ack",
              baseline_t: 15,
              actual_t: 14,
              status: :completed
            },
            %{
              id: "arrive",
              label: "Geofence Arrival",
              baseline_t: 45,
              actual_t: 42,
              status: :completed
            },
            %{
              id: "diagnose",
              label: "Scope & Quote Exceeded",
              baseline_t: 75,
              actual_t: 70,
              status: :blocked
            },
            %{
              id: "reconcile",
              label: "Final Billing & Sign-off",
              baseline_t: 120,
              actual_t: nil,
              status: :unadmitted
            }
          ]
        }

      :contingency_detour ->
        %{
          run_id: "rel-1",
          work_order: "WO-8921",
          site: "Site #402 (San Jose, CA)",
          trade: "Commercial Refrigeration",
          hazard_z: 0.5,
          client_nte: 1450,
          sub_quote: 1050,
          floor_pct: 22.0,
          sla_runway_minutes: 80,
          steps: [
            %{
              id: "intake",
              label: "Work Order Intake",
              baseline_t: 5,
              actual_t: 4,
              status: :completed
            },
            %{
              id: "ack",
              label: "Primary Sub Declined",
              baseline_t: 15,
              actual_t: 20,
              status: :completed
            },
            %{
              id: "detour",
              label: "Tier-2 Secondary Detour",
              baseline_t: 25,
              actual_t: 24,
              status: :completed
            },
            %{
              id: "arrive",
              label: "Secondary Geofence Arrival",
              baseline_t: 55,
              actual_t: 48,
              status: :completed
            },
            %{
              id: "diagnose",
              label: "Diagnosis & Quote",
              baseline_t: 85,
              actual_t: nil,
              status: :active
            }
          ]
        }
    end
  end

  @doc """
  Returns candidate subcontractor digital twin units with readiness status.
  """
  def default_units do
    [
      %{
        id: "APEX-104",
        name: "Apex Mechanical (Dave Miller)",
        trade: "HVAC C-20",
        coi_valid?: true,
        state: :stalled,
        eta_minutes: 24,
        reliability_score: 92
      },
      %{
        id: "STRATA-201",
        name: "Strata HVAC Solutions",
        trade: "HVAC C-20 / C-36",
        coi_valid?: true,
        state: :en_route,
        eta_minutes: 18,
        reliability_score: 96
      },
      %{
        id: "BAY-305",
        name: "Bay Area Facilities & Air",
        trade: "General Handyman (No C-20)",
        coi_valid?: false,
        state: :idle,
        eta_minutes: 12,
        reliability_score: 74
      },
      %{
        id: "GRID-411",
        name: "CalGrid High-Voltage Services",
        trade: "Electrical C-10",
        coi_valid?: true,
        state: :on_scene,
        eta_minutes: 0,
        reliability_score: 98
      }
    ]
  end

  @doc """
  Computes the statistical anomaly latency score (Z-Score):
  Z = (elapsed - median) / MAD
  """
  def calculate_hazard_z(elapsed, median, mad) when mad > 0 do
    Float.round((elapsed - median) / mad, 2)
  end

  def calculate_hazard_z(_elapsed, _median, _mad), do: 0.0
end

defmodule AshPPlan.Playground.HiveSimulator do
  @moduledoc """
  Autonomous background telemetry generator and fleet clock.
  Simulates a real-time hive of activity across industrial assets:
  - 1,000ms SLA countdown decrements
  - Dynamic telemetry fluctuations (pressures, temperatures, voltages, GPS)
  - Broadcasts to the playground telemetry topics ("cop:telemetry" and "cop:incidents")
  - Generates scrolling audit events and sensor anomalies
  """
  use GenServer

  alias AshPPlan.Playground.{ScenarioRunner, TelemetryBroadcaster}

  @tick_interval_ms 1000

  @pubsub AshPPlan.Playground.PubSub

  # Client API
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def get_state do
    GenServer.call(__MODULE__, :get_state)
  end

  def inject_anomaly(incident_id, anomaly_type) do
    GenServer.cast(__MODULE__, {:inject_anomaly, incident_id, anomaly_type})
  end

  # Server Callbacks
  @impl true
  def init(_opts) do
    roster =
      ScenarioRunner.multi_incident_roster()
      |> Enum.map(&normalize_incident/1)

    timer_ref = :timer.send_interval(@tick_interval_ms, self(), :tick)

    state = %{
      incidents: roster,
      timer_ref: timer_ref,
      tick_count: 0,
      active_sensors: init_sensor_pool()
    }

    {:ok, state}
  end

  @impl true
  def handle_call(:get_state, _from, state) do
    {:reply, state, state}
  end

  @impl true
  def handle_cast({:inject_anomaly, incident_id, anomaly_type}, state) do
    updated_incidents =
      Enum.map(state.incidents, fn incident ->
        inc_id = Map.get(incident, :id) || Map.get(incident, :run_id)

        if inc_id == incident_id do
          incident
          |> Map.put(:hazard_z, 3.8)
          |> Map.put(:z_score, 3.8)
          |> Map.put(:status, "CRITICAL_ESCALATION")
        else
          incident
        end
      end)

    log_event = %{
      id: "LOG-" <> Integer.to_string(System.unique_integer([:positive])),
      timestamp: DateTime.utc_now() |> DateTime.to_iso8601(),
      level: "ALERT",
      subsystem: "SURGE_ANOMALY",
      message: "[MANUAL OVERRIDE] #{incident_id} tripped anomaly: #{anomaly_type} (Z=3.8)"
    }

    TelemetryBroadcaster.broadcast_telemetry(@pubsub, %{
      event: :anomaly_injected,
      incident_id: incident_id,
      log: log_event
    })

    {:noreply, %{state | incidents: updated_incidents}}
  end

  @impl true
  def handle_info(:tick, state) do
    new_tick = state.tick_count + 1

    # Decrement SLA, jitter telemetry, update incidents
    updated_incidents =
      Enum.map(state.incidents, fn inc ->
        decrement = if rem(new_tick, 5) == 0, do: 1, else: 0
        curr_sla = Map.get(inc, :sla_runway_minutes) || Map.get(inc, :sla_remaining_min) || 60
        new_sla = max(1, curr_sla - decrement)

        # Micro-fluctuations in z-score
        curr_z = Map.get(inc, :hazard_z) || Map.get(inc, :z_score) || 1.0
        jitter = (:rand.uniform(21) - 11) / 100.0
        new_z = Float.round(max(0.2, curr_z + jitter), 2)

        inc
        |> Map.put(:sla_runway_minutes, new_sla)
        |> Map.put(:sla_remaining_min, new_sla)
        |> Map.put(:hazard_z, new_z)
        |> Map.put(:z_score, new_z)
      end)

    # Generate streaming log event
    log_event = generate_hive_log_event(new_tick, updated_incidents)

    # Broadcast hive tick
    TelemetryBroadcaster.broadcast_telemetry(@pubsub, %{
      event: :hive_tick,
      tick: new_tick,
      incidents: updated_incidents,
      log: log_event
    })

    {:noreply, %{state | tick_count: new_tick, incidents: updated_incidents}}
  end

  # Internal Helpers
  defp normalize_incident(inc) do
    id = Map.get(inc, :run_id) || Map.get(inc, :id) || "INC-1"
    sla = Map.get(inc, :sla_runway_minutes) || Map.get(inc, :sla_remaining_min) || 60
    z = Map.get(inc, :hazard_z) || Map.get(inc, :z_score) || 1.0
    title = Map.get(inc, :work_order) || Map.get(inc, :title) || id
    asset = Map.get(inc, :site) || Map.get(inc, :asset_id) || "SITE-1"
    nte = Map.get(inc, :client_nte) || Map.get(inc, :nte_cap) || 1000

    inc
    |> Map.put(:id, id)
    |> Map.put(:run_id, id)
    |> Map.put(:sla_remaining_min, sla)
    |> Map.put(:sla_runway_minutes, sla)
    |> Map.put(:hazard_z, z)
    |> Map.put(:z_score, z)
    |> Map.put(:title, title)
    |> Map.put(:work_order, title)
    |> Map.put(:asset_id, asset)
    |> Map.put(:client_nte, nte)
    |> Map.put(:nte_cap, nte)
  end

  defp init_sensor_pool do
    [
      {"RACK-4B", :suction_psi, 42.0},
      {"SUB-02", :phase_voltage, 480.2},
      {"CRANE-01", :wind_speed_kts, 14.5},
      {"VALVE-NH3", :ambient_ppm, 8.2},
      {"BOILER-01", :firing_rate_pct, 68.0}
    ]
  end

  defp generate_hive_log_event(tick, incidents) do
    active_inc = Enum.random(incidents)
    levels = ["INFO", "TELEMETRY", "HEARTBEAT", "WARN"]
    subsystems = ["SAMSARA_GPS", "MODBUS_POLL", "HONEYWELL_BMS", "CORRIGO_SYNC", "PROV_AUDIT"]

    inc_id = Map.get(active_inc, :id) || Map.get(active_inc, :run_id) || "WO"
    asset = Map.get(active_inc, :asset_id) || Map.get(active_inc, :site) || "ASSET-1"

    sla =
      Map.get(active_inc, :sla_runway_minutes) || Map.get(active_inc, :sla_remaining_min) || 45

    nte = Map.get(active_inc, :client_nte) || Map.get(active_inc, :nte_cap) || 1000

    messages = [
      "Asset #{asset} Modbus poll OK: Delta T: +0.4°C, ΔP: 2.1 psi",
      "Worker GPS geo-fence verified: ETA #{max(2, sla - 3)}m",
      "Carrier certificate SHA-256 verified against State DB: VALID",
      "Thermal sensor drift -0.05% within allowable MIL-SPEC tolerance",
      "BMS ping response: 18ms latency across node cluster",
      "NTE check: Current committed $#{nte - 120} within limit $#{nte}"
    ]

    %{
      id: "TICK-#{tick}-" <> Integer.to_string(System.unique_integer([:positive])),
      timestamp: DateTime.utc_now() |> DateTime.to_iso8601(),
      level: Enum.at(levels, rem(tick, length(levels))),
      subsystem: Enum.at(subsystems, rem(tick, length(subsystems))),
      message: "[#{inc_id}] " <> Enum.random(messages)
    }
  end
end
