# LOUD_SKIP preflight (V2611-528): courts that skip when a prerequisite is absent
# must never look like a green run. Every absent prerequisite is printed to
# stderr as `LOUD_SKIP: ...`; under ASH_PPLAN_LOUD_SKIP_STRICT=1 the run
# halts with exit 3 before any test executes.
loud_skips =
  Enum.reject(
    [
      if(System.find_executable("cargo") == nil,
        do: "cargo not on PATH (protocol_court stateright witness); install a Rust toolchain"
      ),
      if(
        System.find_executable("id") != nil and
          String.trim(elem(System.cmd("id", ["-u"]), 0)) == "0",
        do: "running as root (dets_crash_court permission-denied court skips); run as non-root"
      )
    ],
    &is_nil/1
  )

for reason <- loud_skips, do: IO.puts(:stderr, "LOUD_SKIP: " <> reason)

if loud_skips != [] and System.get_env("ASH_PPLAN_LOUD_SKIP_STRICT") == "1" do
  IO.puts(:stderr, "LOUD_SKIP: #{length(loud_skips)} prerequisite(s) absent, refusing (exit 3)")
  System.halt(3)
end

ExUnit.start()
