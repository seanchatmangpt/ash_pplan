# LOUD_SKIP preflight (V2611-528): courts that skip when a prerequisite is absent
# must never look like a green run. Every absent prerequisite is printed to
# stderr as `LOUD_SKIP: ...`; under ASH_PPLAN_LOUD_SKIP_STRICT=1 the run
# halts with exit 3 before any test executes.
loud_skips =
  Enum.reject(
    [
      if(System.find_executable("cargo") == nil,
        do: "cargo not on PATH (protocol_court stateright witness); install a Rust toolchain"
      )
    ],
    &is_nil/1
  )

for reason <- loud_skips, do: IO.puts(:stderr, "LOUD_SKIP: " <> reason)

if loud_skips != [] and System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
  IO.puts(:stderr, "LOUD_SKIP: #{length(loud_skips)} prerequisite(s) absent, refusing (exit 3)")
  System.halt(3)
end

# Two tiers (budgets: fast <= 5s, full <= 30s wall). `mix test` is the fast tier and
# excludes `:slow` plus hardware/external-oracle tags; `ASH_PPLAN_TIER=full mix test`
# (alias: `mix test.full`) excludes `:demonstration_court`, `:hsm_hardware`, and
# `:external_oracle`. Anything tagged `:slow` must still fit the full budget.
tier_env = System.get_env("ASH_PPLAN_TIER")

if tier_env not in [nil, "full"] do
  raise ArgumentError,
        "ASH_PPLAN_TIER_INVALID: ASH_PPLAN_TIER=#{inspect(tier_env)} is not recognised; " <>
          "set it to \"full\" or leave it unset (fast tier)"
end

tier = if tier_env == "full", do: :full, else: :fast
# `:demonstration_court` runs bin/demonstrate, which re-runs this ENTIRE suite plus every court
# as a nested process (~700s), so it cannot sit inside any tier budget. It stays runnable on
# demand (`mix test --only demonstration_court`) and is named loudly on every run.
# `:hsm_hardware` and `:external_oracle` isolate external-hardware / external-daemon-only
# tests (e.g., unavailable TLC `tla2tools.jar` / `tla-rs` / HSM) when absent locally.
tier_exclude =
  if tier == :full,
    do: [:demonstration_court, :hsm_hardware, :external_oracle],
    else: [:slow, :hsm_hardware, :external_oracle]

for tag <- tier_exclude do
  detail =
    case tag do
      :demonstration_court -> "recursive whole-suite run; use bin/demonstrate"
      :slow -> "fast tier; run mix test.full to include"
      :hsm_hardware -> "requires physical HSM hardware"
      :external_oracle -> "requires external oracle daemon/tool (e.g. TLC / Airbus oracle)"
    end

  IO.puts(:stderr, "EXCLUDED: #{tag} (#{detail})")
end

ExUnit.after_suite(fn counts ->
  line =
    "total=#{counts[:total]} failures=#{counts[:failures]} " <>
      "skipped=#{counts[:skipped]} excluded=#{counts[:excluded]}"

  case tier do
    :full -> IO.puts("TIER=full " <> line)
    :fast -> IO.puts("TIER=fast " <> line)
  end
end)

ExUnit.start(exclude: tier_exclude, max_cases: System.schedulers_online() * 2)
