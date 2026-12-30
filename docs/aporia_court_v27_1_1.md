# Aporia Court `v27.1.1` — TRIZ / ARIZ-85AS Contradiction Register (`AP-01`..`AP-05`)

**Repository:** `/Users/sac/ash_pplan` (`v26.12.29`, `HEAD` `81526bd4e73f3330d21b96a8959011b15caaccd47`)
**Protocol Mode:** `DRY_RUN_INTENT_ONLY`, `AUTONOMOUS_PUSH_FORBIDDEN`, `build_ceiling = 1`, `operator_wip_ceiling = 1`
**Standing Target:** `PARTIAL_ALIVE` (`ga_eligible = false`, `pushed = false`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`)
**Declarative TriG Surface:** [`priv/ontology/aporia_resolutions.trig`](../priv/ontology/aporia_resolutions.trig) (`DCAT = false`, `0` blank nodes, `<urn:oid:1.3.6.1.4.1.0.20.41.*>`, named graphs `G_TBOX`..`G_VERDICT`)

All five Aporia entries follow the project-agnostic `v27.1.1` `ARIZ-85AS` `APO-FA-XX` 7-step
dialectic format (Steps 0–7). Structural alignment references the `APO-FA-01..07` FIBO/ACTUS
template (`C_custody = 0`, `gamma_ep = 0`, `0xE607` 768 B `PccfV2`, `0x2612_2100` 192 B wire
prefix) solely as the canonical register schema without introducing unrequested FIBO/ACTUS
runtime code or ontology bloat.

---

## `AP-01` — Projection Drift (`0xE811` / `0xE812`): `priv/manifests/planlaw_integration.toml` vs `/Users/sac/.local/bin/glaw`

- **Step 0 — Classification & Scope:** Projection / Manifest Drift (`0xE811` / `0xE812`); frozen `0444` Stage 2 manifest `priv/manifests/planlaw_integration.toml` vs host binary `/Users/sac/.local/bin/glaw`.
- **Step 1 — Mini-Problem & Disk Elenchus:**
  - `priv/manifests/planlaw_integration.toml` (`chmod 0444`, lines 28–31 & 115–116) seals `graphlaw_main_cli_present = false`, `graphlaw_main_cli_status = "MISSING_LOCAL"`, `git_head_at_seal = "521faf3e8789bee174597bc1af4f1393667a019b"`.
  - `scripts/validate_stage2_rubric.py:307` enforces `0444` mode; lines 346–347 fail-closed with `0xE812` if `graphlaw_main_cli_present` is not `false`.
  - `receipts/wave_W0_seal.toml:24`, `receipts/wave_v26_12_18_A_seal.toml:77`, and `IMPLEMENTATION_EXECUTION_ORDER.toml:10` (`0444`) pin `manifest_sha512`.
  - On the `v26.12.29` host, `/Users/sac/.local/bin/glaw` now exists on disk (`76,599,536 B`, `cli 26.9.1`).
  - *AC/TC:* Mutating the `0444` manifest breaks historical seals (`0xE811`) and the Stage 2 rubric (`0xE812`); leaving host `glaw` unrecorded hides current host capability.
- **Step 2 — RDF 1.2 Su-Field Conflict Model:** `S1` (`planlaw_integration.toml` `0444` `v26.12.18` seal in `G_TBOX`) --(`0xE811`/`0xE812` drift)--> `S2` (`validate_stage2_rubric.py` & `wave_W0_seal.toml`) <--(current host observation)-- `F` (`glaw` binary presence on `v26.12.29` host).
- **Step 3 — Local Resource Audit & Chesterton's Fence (`0xE864`):** `scripts/validate_stage2_rubric.py:346` intentionally pins `graphlaw_main_cli_present == false` at `521faf3e...` so historical Stage 2 seals cannot be retroactively rewritten.
- **Step 4 — Formal IFR (`G_DESIGN`):** `priv/manifests/planlaw_integration.toml` remains byte-immutable (`0444`), while `bin/hook-court` probes `/Users/sac/.local/bin/glaw` dynamically at runtime into `[receipt_meta]` (`glaw_present`, `glaw_path`, `glaw_sha512`) and `G_DESIGN` (`priv/ontology/aporia_resolutions.trig`).
- **Step 5 — TRIZ Trimming & 4-Axis Separation:** **Separation in Time + System Level** — freeze the `v26.12.18` `0444` seal at `521faf3e...`; record `v26.12.29` live host observation in `[receipt_meta]`.
- **Step 6 — Executable Knowledge-Hook & HFP2 Binding:**
  - Leave `priv/manifests/planlaw_integration.toml`, `IMPLEMENTATION_EXECUTION_ORDER.toml`, and `scripts/validate_stage2_rubric.py` untouched.
  - `bin/hook-court` dynamically probes `/Users/sac/.local/bin/glaw` via `shasum -a 512` and records `glaw_present`, `glaw_path`, `glaw_sha512` inside `[receipt_meta]`.
  - Encoded in `priv/ontology/aporia_resolutions.trig` (`G_TELEMETRY` `.41.201`, `G_DESIGN` `.41.301`, `G_VERDICT` `.41.401`).
- **Step 7 — Independent Red Witness Court (`env -i`, `verifier != actuator`):**
  - Positive: `validate_stage2_rubric.py` passes (`7/7 PASS`), `Manifest.verify/0` passes, and `receipts/knowledge_hook_court_phase0.toml` records `glaw_present = true` + 128-hex `glaw_sha512`.
  - Red Witness: `Manifest.verify_content/2` / `validate_stage2_rubric.py` R7 refuses 1-byte tamper of `planlaw_integration.toml` with `0xE811`.

---

## `AP-02` — Receipt Seal Contamination (`0xE811`): `[projection_seal]` in 3 Historical Receipts

- **Step 0 — Classification & Scope:** Receipt Schema & Seal Boundary (`0xE811`); 3 historical `v26.12.18` receipts vs live `v26.12.29+` `[receipt_meta]` law.
- **Step 1 — Mini-Problem & Disk Elenchus:**
  - Exactly 3 tracked files in `receipts/` carry `[projection_seal]`: `wave_v26_12_18_A_seal.toml`, `release_v26_12_18_phase0.toml`, and `wave_W0_seal.toml` (cited by `IMPLEMENTATION_EXECUTION_ORDER.toml:42` and outreach signals).
  - Live `v26.12.29+` receipts forbid `[projection_seal]` (`0xE811`) and must carry `[receipt_meta]`, `[execution_discipline]`, `[aporia_court_summary]`, and `[[receipt_meta.gates]]`.
  - The original `parse_toml/1` in `scripts/hook_court_static.exs` raised `ArgumentError` on `[[table.array]]`, multiline arrays, and escaped `\"` strings across `receipts/*.toml`.
- **Step 2 — RDF 1.2 Su-Field Conflict Model:** `S1` (3 frozen `v26.12.18` receipts) vs `S2` (live `[receipt_meta]`-only court) under `F` (recursive TOML receipt hygiene verification).
- **Step 3 — Local Resource Audit & Chesterton's Fence (`0xE864`):** `IMPLEMENTATION_EXECUTION_ORDER.toml:42` (`0444`) and historical signals pin the 3 exact `v26.12.18` filenames; mutating them destroys historical chain-of-custody.
- **Step 4 — Formal IFR (`G_DESIGN`):** Preserve the 3 frozen `v26.12.18` receipts byte-identical, upgrade `scripts/hook_court_static.exs` to parse full receipt TOML cleanly, enforce the exact 3-file `[projection_seal]` allowlist via `receipts` / `receipt_flip`, and validate newly emitted receipts post-emit via `verify_receipt "$tmp"` before atomic rename.
- **Step 5 — TRIZ Trimming & 4-Axis Separation:** **Separation in Time (3-file `v26.12.18` Allowlist vs `v26.12.29+` Live Law) + Separation in Space (`receipts/README.md`) + Post-Emit Order (`$tmp` `verify_receipt` before `mv -f`).**
- **Step 6 — Executable Knowledge-Hook & HFP2 Binding:**
  - `scripts/hook_court_static.exs`: comment/string-aware TOML parser (`[[table.array]]`, multiline `[ ... ]`, escaped `\"`, floats); `receipts`, `receipt_flip`, and `verify_receipt <path>` modes.
  - `bin/hook-court`: runs `receipts`/`receipt_flip` gates, writes `$tmp`, validates `$tmp` via `verify_receipt`, and atomically moves to `receipts/knowledge_hook_court_phase0.toml`.
  - `receipts/README.md`: documents the 3-file `v26.12.18` allowlist vs `v26.12.29+` `[receipt_meta]` law.
- **Step 7 — Independent Red Witness Court (`env -i`, `verifier != actuator`):**
  - Positive: `hook_court_static.exs receipts` exits `0`, `verify_receipt` exits `0`, and `git diff` on the 3 frozen files is empty.
  - Red Witness: `hook_court_static.exs receipt_flip` (and ExUnit negative control) injects `[projection_seal]` into a non-allowlisted receipt and refuses `0xE811` (exit `1`).

---

## `AP-03` — Refusal Sense Drift (`0xE102` vs `0xE301`, plus `0xE801`)

- **Step 0 — Classification & Scope:** Refusal Registry Sense Alignment (`0xE301` `ONTOLOGY_HYGIENE`, `0xE102`/`0xE103` ACRD wire-lattice, `0xE801` `REFUSAL_UNANCHORED_INTERNAL_SYNTAX`).
- **Step 1 — Mini-Problem & Disk Elenchus:**
  - `~/sjira/rules/graphlaw/refusal_registry.toml` (210 `[[code]]` entries, D-i 2026-12-13) assigns `ONTOLOGY_HYGIENE` to `0xE301`, reserves `0xE102`/`0xE103` for ACRD wire-lattice refusals, and assigns `REFUSAL_UNANCHORED_INTERNAL_SYNTAX` to `0xE801`.
  - `lib/ash_pplan/chronon/domain_packs.ex:781,784` emitted `:"0xE103"` (`:dcat_disallowed`) and `:"0xE102"` (`:private_http_namespace`).
  - `lib/ash_pplan/planlaw/codec.ex:126` mapped `{0xE801, :ontology_hygiene}` and lacked `{0xE301, :ontology_hygiene}`.
  - `docs/knowledge-hook-defcon-indictment.md:18` carried stale `0xE101/0xE102` ontology purity wording.
- **Step 2 — RDF 1.2 Su-Field Conflict Model:** `S1` (`domain_packs.ex` + `codec.ex` pre-D-i codes) vs `S2` (`sjira` D-i registry + `hooks/pipeline.ex` `0xE301`) producing split refusal codes for identical DCAT / private-HTTP inputs.
- **Step 3 — Local Resource Audit & Chesterton's Fence (`0xE864`):** `lib/ash_pplan/chronon/gate.ex:283,292` intentionally retains `:"0xE881"` per `CHRONON-FIBO-RFC-0001` (`RW-APPL-17` in `planlaw_integration_court_test.exs`) and must NOT be modified. Historical `"49-code"` notes in `docs/outreach/*` remain frozen snapshots.
- **Step 4 — Formal IFR (`G_DESIGN`):** `DomainPacks.run_define_phase/3` emits `:"0xE301"` for both `:dcat_disallowed` and `:private_http_namespace`, `Codec` maps `0xE301 -> :ontology_hygiene` and `0xE801 -> :unanchored_internal_syntax` (66 entries), while `gate.ex` `0xE881` remains intact.
- **Step 5 — TRIZ Trimming & 4-Axis Separation:** **Separation by Semantic Domain** (`0xE301` `ONTOLOGY_HYGIENE` vs `0xE102`/`0xE103` ACRD vs `0xE801` unanchored syntax vs `0xE881` Chronon FIBO RFC-0001).
- **Step 6 — Executable Knowledge-Hook & HFP2 Binding:**
  - `lib/ash_pplan/chronon/domain_packs.ex`: migrated `dcat_iri?` and `priv_http?` to `:"0xE301"`.
  - `lib/ash_pplan/planlaw/codec.ex`: added `{0xE301, :ontology_hygiene}`, updated `{0xE801, :unanchored_internal_syntax}`.
  - `docs/knowledge-hook-defcon-indictment.md:18`: updated to `0xE301 (ONTOLOGY_HYGIENE, D-i 2026-12-13)`.
- **Step 7 — Independent Red Witness Court (`env -i`, `verifier != actuator`):**
  - Positive & Red Witness in `test/courts/knowledge_hook_court_test.exs`: `DomainPacks.run_define_phase/3` refuses `dcat:` and private HTTP IRIs with `:"0xE301"` (paired with an admitting control); `Codec.refusal_name(0xE301) == :ontology_hygiene` and `Codec.refusal_name(0xE801) == :unanchored_internal_syntax`; `RW-APPL-17` passes unchanged.

---

## `AP-04` — Compile Gate Drift: `lib/ash_pplan/compiler.ex:307` (`validate_inverses/2`)

- **Step 0 — Classification & Scope:** Compile Gate / Dead Clause (`lib/ash_pplan/compiler.ex:307`).
- **Step 1 — Mini-Problem & Disk Elenchus:** `validate_steps([])` returned `{:error, error(:empty_plan, %{})}` before `validate_inverses/2` could ever be called with `[]`, causing Elixir 1.20 `--warnings-as-errors` to fail on the shadowed `validate_inverses([], _handlers)` clause.
- **Step 2 — RDF 1.2 Su-Field Conflict Model:** `S1` (upstream `validate_steps([])` guard) renders `S2` (`validate_inverses([], _)`) unreachable under `F` (Elixir 1.20 type/pattern analysis).
- **Step 3 — Local Resource Audit & Chesterton's Fence (`0xE864`):** `Enum.find_value([], ...)` in the general `validate_inverses(steps, handlers)` clause returns `nil -> :ok`, preserving runtime behavior and `:empty_plan` ordering.
- **Step 4 — Formal IFR (`G_DESIGN`):** Keep only the general `validate_inverses(steps, handlers) when is_list(steps) and is_map(handlers)` clause so `MIX_ENV=test mix compile --warnings-as-errors` passes with 0 warnings while empty plans refuse `:empty_plan`.
- **Step 5 — TRIZ Trimming & 4-Axis Separation:** **TRIZ Principle #2 (Trimming Redundant Part) + Principle #3 (Local Quality).**
- **Step 6 — Executable Knowledge-Hook & HFP2 Binding:** Shadowed clause trimmed in `lib/ash_pplan/compiler.ex`; resolution recorded in `priv/ontology/aporia_resolutions.trig` (`G_DESIGN` `.41.304`).
- **Step 7 — Independent Red Witness Court (`env -i`, `verifier != actuator`):**
  - Positive: `MIX_ENV=test mix compile --warnings-as-errors` exits `0` with 0 warnings.
  - Red Witness: `AshPPlan.Compiler.compile_spec(%{iri: "urn:plan:empty", steps: []}, %{})` refuses `{:error, %AshPPlan.Compiler.Error{reason: :empty_plan}}`.

---

## `AP-05` — Durability Gap (`0xE308`): `_build/<env>/lib/ash_pplan/darwin_fullfsync` vs `priv/darwin_fullfsync`, Linux `O_DIRECT` + FUA

- **Step 0 — Classification & Scope:** Storage Durability Boundary (`0xE308` `DARWIN_APFS_FSYNC_ONLY`); `AshPPlan.Reactor.Durable.Store.Wal`, `Mix.Tasks.Compile.DarwinFullfsync`, `c_src/darwin_fullfsync.c`.
- **Step 1 — Mini-Problem & Disk Elenchus:**
  - `Mix.Tasks.Compile.DarwinFullfsync` compiles `c_src/darwin_fullfsync.c` into `_build/<env>/lib/ash_pplan/darwin_fullfsync` (never `priv/`), matching `mix.exs:260` Hex package exclusion of `priv/darwin_fullfsync`.
  - `lib/ash_pplan/reactor/durable/store/wal.ex` carried stale docstrings referencing `priv/darwin_fullfsync` and claiming no native `F_FULLFSYNC` helper was wired, while `Writer` batch commit still uses `:file.datasync/1` (`:apfs_fsync_only_0xe308`) and Linux `O_DIRECT` + FUA remains unverified (`ga_eligible = false`).
- **Step 2 — RDF 1.2 Su-Field Conflict Model:** `S1` (build-dir binary `_build/<env>/lib/ash_pplan/darwin_fullfsync`) vs `S2` (stale `wal.ex` docstrings + `Writer` `:file.datasync/1`) under `F` (Hex package purity and OS portability).
- **Step 3 — Local Resource Audit & Chesterton's Fence (`0xE864`):** `mix.exs:260` and `DarwinFullfsync` keep compiled Mach-O binaries out of `priv/` intentionally; placing binaries in `priv/` breaks Hex package hygiene.
- **Step 4 — Formal IFR (`G_DESIGN`):** Keep `darwin_fullfsync` strictly in `_build/<env>/lib/ash_pplan/darwin_fullfsync` (zero `priv/darwin_fullfsync`), align `wal.ex` moduledoc/docstrings with build-dir placement vs `Writer` `:file.datasync/1`, and preserve `ga_eligible = false`.
- **Step 5 — TRIZ Trimming & 4-Axis Separation:** **Separation in Space (Build artifact `_build/<env>/...` vs clean `priv/`) + Separation in Condition (Explicit `fullfsync_path/1` vs hot-path `Writer` `:file.datasync/1` with honest `0xE308`).**
- **Step 6 — Executable Knowledge-Hook & HFP2 Binding:**
  - `lib/ash_pplan/reactor/durable/store/wal.ex`: updated moduledoc and `durability_mode/0` / `fullfsync_path/1` docstrings while keeping runtime return values and error tuples intact.
  - `docs/knowledge_hook_orchestration_prd_ard.md` & `priv/ontology/aporia_resolutions.trig` (`G_DESIGN` `.41.305`): record build-dir placement and unverified Linux `O_DIRECT` + FUA (`ga_eligible = false`).
- **Step 7 — Independent Red Witness Court (`env -i`, `verifier != actuator`):**
  - Positive (`ASH_PPLAN_TIER=full`): `store_hardening_test.exs` asserts `!File.exists?("priv/darwin_fullfsync")`, `Wal.darwin_fullfsync_path/0` resolves inside `_build/`, and `Wal.fullfsync_path/1` succeeds on Darwin.
  - Red Witness: `Wal.fullfsync_path/1` on a nonexistent file refuses `{:error, {:darwin_fullfsync_failed, _, _}}` (or `:apfs_fsync_only_0xe308` if helper unavailable).
