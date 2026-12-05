# Boot script for the Tactical COP Playground serving endpoint (bin/playground).
# Starts Broadcaster + supervised Store.Wal + PubSub + HiveSimulator + Endpoint, then idles.
port =
  "PLAYGROUND_PORT"
  |> System.get_env("4200")
  |> String.to_integer()

wal_path =
  System.get_env("PLAYGROUND_WAL_PATH") ||
    Path.join(System.tmp_dir!(), "ash_pplan_playground_#{port}.wal")

Application.put_env(:ash_pplan, :emit_impl, AshPPlan.Telemetry.Emit.Broadcaster)
Application.put_env(:ash_pplan, :playground_wal_path, wal_path)

Application.put_env(:ash_pplan, AshPPlan.Playground.Endpoint,
  server: true,
  http: [ip: {127, 0, 0, 1}, port: port],
  secret_key_base: String.duplicate("p", 64),
  pubsub_server: AshPPlan.Playground.PubSub,
  adapter: Bandit.PhoenixAdapter,
  render_errors: [view: AshPPlan.Playground.ErrorView, accepts: ~w(html json)],
  live_view: [signing_salt: "cop_play_salt"]
)

{:ok, _} =
  Supervisor.start_link(
    [
      AshPPlan.Telemetry.Broadcaster,
      {AshPPlan.Playground.WalStore, path: wal_path},
      {Phoenix.PubSub, name: AshPPlan.Playground.PubSub},
      {AshPPlan.Playground.HiveSimulator, []},
      AshPPlan.Playground.Endpoint
    ],
    strategy: :one_for_one,
    name: AshPPlan.Playground.Supervisor
  )

IO.puts(
  "Tactical COP Playground listening on http://127.0.0.1:#{port}/ (COP Flight Deck, WAL: #{wal_path})"
)

Process.sleep(:infinity)
