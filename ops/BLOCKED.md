
## B-26121-01 marketplace pin and GCP pack template (operator approval)

- [ ] Operator approval to edit /Users/sac/ggen-marketplace (outside this repo) and re-pin.
- **Purpose:** clears GcpContractCourtTest, PackGateWitnessCourtTest, ProvenanceBaselineCourtTest.
- **Root cause (GcpContractCourtTest):** marketplace commit c4728863b rewrote
  packs/gcp-marketplace-saas-pack/gates/*.rq to violation form (zero rows on a valid
  ontology), so `codegen`, `entitlement_states`, `event_transitions` bind to `[]` and
  templates/gcp_validation.ex.eex raises at `hd(codegen)`. Fix: give that template inline
  frontmatter `sparql:` queries (names vcfg, vstates, vtrans) like gcp_router.ex.eex does;
  leave the gates untouched.
- **Command (after the template edit lands in ggen-marketplace):**
  `cd /Users/sac/ash_pplan && mix test test/marketplace_sim/gcp_contract_court_test.exs`
- **Expected:** 14 tests, 0 failures.
- **Then re-pin:** set the lock `source_git_sha` and the PackGateWitness pinned sha to
  `git -C /Users/sac/ggen-marketplace rev-parse HEAD`, rerun
  `mix test test/courts/provenance_baseline_court_test.exs test/courts/pack_gate_witness_court_test.exs`.
- **Rollback:** `git -C /Users/sac/ggen-marketplace revert <commit>`.

## B-26121-02 Airbus FOND oracle daemon (environment)

- [ ] Install `unified_planning` for the python used by the daemon and start the correct
  oracle at /tmp/airbus_oracle.sock (current daemon answers `Method not found: check_po...`).
- **Command:** `mix test test/courts/airbus_fond_differential_test.exs test/courts/airbus_corpus_parity_test.exs`
- **Expected:** 0 failures, 0 invalid.
- **Rollback:** stop the daemon; the court then hard-fails (HARD_STOP), never skips.

## B-26121-02 addendum (2026-12-02): pre-validated daemon restart

Observed cause of 8 invalid tests: a process on `/tmp/airbus_oracle.sock` answered
`check_policy` with `-32601 Method not found`. Command (from `/Users/sac/ash_pplan`):

1. `lsof -t -U /tmp/airbus_oracle.sock` and kill only pids whose argv contains
   `airbus_oracle_daemon.py`; refuse (exit 3) when the holder is anything else.
2. `nohup .venv-airbus/bin/python scripts/airbus_oracle_daemon.py --serve >/tmp/airbus_oracle.log 2>&1 &`
3. Probe `check_policy` over the socket (payload as `AirbusFondOracle.ping/1`,
   `test/support/airbus_fond_oracle.ex:72-82`); expect `error: null`, `valid: true`.
4. Gate: `mix test test/courts/airbus_fond_differential_test.exs --include airbus_fond_oracle`.

Rollback: `kill $(cat /tmp/airbus_oracle.pid); rm -f /tmp/airbus_oracle.{sock,pid,log}`.
Expected result derived from daemon code, not observed.

- [ ] operator ran steps 1-4 and the court passed

## B-26121-03 (2026-12-02): GenericActionBridge has no policies (template is hash-pinned)

`lib/ash_pplan/reactor/generic_action_bridge.ex` (generated) declares no
`Ash.Policy.Authorizer`. The vendored template
`priv/ggen/vendor/ash-extension-core-pack/templates/generic_action_bridge.ex.tmpl`
is sha256-pinned against ggen-marketplace by `verify_lock.sh`
(`ProvenanceBaselineCourtTest`); editing it locally failed that gate with a MISMATCH, so the
local edit was reverted. Fix path: add `authorizers: [Ash.Policy.Authorizer]` plus an explicit
policy block in the marketplace pack template, re-pin, re-sync, then add a policy court.
Operator approval required (external repo). Expected result: policy court green, lock OK.
Rollback: revert the marketplace commit and the pin.

- [ ] operator approved the marketplace template edit and re-pin

## B-26121-04 (2026-12-02): py-fmam nullifier test needs `brotli` (dependency install denied)

`packages/py-fmam/fmam/wafer.py:27` imports `brotli`; no interpreter on this host has it, and
the in-session venv + `pip install brotli` was denied. The Python nullifier change
(`aod_quarantine.py`, `test_aod_quarantine.py`) is unrun.
Command: `/opt/homebrew/bin/python3.13 -m venv ~/.ap_tmp/pyv && ~/.ap_tmp/pyv/bin/pip install brotli
&& cd /Users/sac/fmam/packages/py-fmam && PYTHONPATH=. ~/.ap_tmp/pyv/bin/python -m unittest
tests.test_aod_quarantine`. Expected result: rc 0. Rollback: delete `~/.ap_tmp/pyv`.

- [ ] operator ran the command above

## v26.12.18 Live Blocked / External Status (2026-12-18)

1. **`mix hex.audit` advisories (explicit non-goal for `v26.12.18`)**: exit `1` — `32` OSV/EEF advisories across `10` resolved Hex packages (`mint 1.11.0`, `ash 3.39.1`, `phoenix 1.8.17`, `ash_admin 1.5.0`, `phoenix_live_view 1.2.15`, `nimble_csv 1.3.0`, `hpax 1.1.0`, `yaml_elixir 2.12.2`, `ash_phoenix 2.3.26`, `decimal 3.2.0`); `0` retired deps.
2. **Empty `test/courts/providers/` dry-run drift**: all 19 generated `lib/` and `priv/ggen/generated/protocol-court/` files are unchanged (`planned: skip`), while `MANUFACTURE_DRY_RUN=1 ./bin/manufacture` reports `planned: write` for 12 `test/courts/providers/*_provider_court_test.exs` files.
3. **Absent `tla2tools.jar` 1.7.4**: `~/.cache/autofde-lab/tla2tools/1.7.4/tla2tools.jar` is not present locally (`49` TLC tests loudly excluded via `:external_oracle`; native `tla-rs` court runs and passes).
4. **Absent `graphlaw` main CLI**: local `graphlaw` CLI is unavailable (documented as deferred in `CHANGELOG.md`).
5. **External `gcp-marketplace-saas-pack` template mismatch** (`B-26121-01` still open): `gates/030_codegen.rq` uses 0-row violation polarity while `templates/gcp_validation.ex.eex:16` calls `hd()`; that single external-pack sync test in `test/marketplace_sim/gcp_contract_court_test.exs:208` is tagged `:external_oracle`.
6. **Airbus single-file transpiler CLI** (`B-26121-02` partially resolved): differential court `test/courts/airbus_fond_differential_test.exs` passes `8/8` via `.venv-airbus/bin/python` auto-spawn; `test/courts/airbus_corpus_parity_test.exs:29` is loudly excluded via `:external_oracle` because `.venv-airbus` lacks `rdflib` and `scripts/airbus_to_pplan.py` has no single-file `.fond.pddl` -> Turtle stdout CLI mode.

<!-- v26.12.18 audit: 2026-12-18 — updated live v26.12.18 blocked/external oracle status. -->
