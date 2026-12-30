# ifr-sovereign-modeling-v27-1-1

Standing: PARTIAL — the audit is grounded in measured cycle-1-to-3 evidence; the design
formulation is unchecked by execution (no code changed under this note).

## Scope

IFR-first sovereign modeling audit + design note for the v27.1.1 Knowledge Hook surface
(`/Users/sac/ash_pplan`, HEAD 7219a51) and for the coordination loop that cycles 1-3
exercised. Companion to: `docs/knowledge_hook_orchestration_prd_ard.md` (PRD/ARD),
`docs/knowledge_hook_aporia_register.md` (aporia register), `priv/ontology/knowledge_hooks.ttl`
(overlay ontology). Zero `lib/` changes under this note.

## 1. Sunk-cost leak audit

Surfaces audited: `priv/ontology/knowledge_hooks.ttl`, the PRD/ARD, the aporia register
(md + TriG), `bin/hook-court`, `scripts/hook_court_static.exs`, and the receipts.

Result: the core surfaces are CLEAN.

- The overlay ontology is pure first-principles: urn:oid IRIs, OWL/PROV-O/P-PLAN/SKOS
  only, six pairwise-disjoint trust graphs, three-valued admission, five enforcement
  modes. G_QUARANTINE is the perimeter write-sink with a read prohibition (0xE409) —
  an uncontrolled outside modeled as a quarantine graph, exactly the IFR membrane shape,
  not a portal concept.
- The PRD/ARD carries no form numbers, portal steps, vendor stages, or session
  identifiers in the core spec.
- Session-environment concepts (Antigravity CLI paths, ps-grep patterns, toolchain pins)
  appear only in receipts — the G_TELEMETRY-class observation layer. That placement is
  correct: observations about uncontrolled actors are perimeter telemetry, never TBox
  concepts. (The 2027 hidden-failure mode "compaction-boundary drift" would flag a
  session name minted into the ontology; none exists.)

The one real leak found is NOT institutional — it is temporal. The cycle-3 [P0]: the
aporia receipt pinned `sha512:3344cdae…` for a file whose bytes changed before the pin
was ever valid. A receipt that certifies content without certifying freshness imports
uncontrolled-world entropy into the trust root. Legacy bureaucracy compensates for
unverified trust with forms; an unpinned-freshness receipt compensates for a mutating
world with a stale claim — the same defect class in different clothes.

## 2. Control boundary

Core controllable plane (endogenous):

- `ontology.ttl` (canonical), the overlay `knowledge_hooks.ttl` (SHA-512-pinned in
  `priv/manifests/hook_dispatch.toml`), hooks pipeline/enforcement/manifest/quarantine/
  pccfv2 law, `AshPPlan.Action.EvaluateHook` (authorized boundary), the courts, the
  runner, and gate-emitted receipts.
- Coordination rules THIS session owns: watcher cadence, gate sequencing, receipt
  vocabulary, fix-cycle budget.

Uncontrolled perimeter (exogenous):

- The foreign session's writes to the shared checkout (uncontrolled actor, private lock
  invisible to this session, active while porcelain looks stable — "quiet mutation").
- The shared `_build/test` (any actor's build dirties every other actor's next compile).
- Toolchain installs and PATH shims; the absent CI (no exact-head ALIVE standing);
  operator sign-off (`SAC_MANUAL_PUSH_ACK=1`).

The cycle-3 digest-pin defect was a boundary violation, not just a bookkeeping error:
an observation taken inside the exogenous zone (during the 23:14-23:18 window) was
promoted into a core-plane receipt without freshness binding. The SELECT/CONSTRUCT/DO
fence governs actuation authority; the same fence needs a temporal analogue: an
observation grants no authority over the future state of the observed bytes.

## 3. Perimeter membrane contract (formalized from measured practice)

Cycles 2-3 ran this pattern ad hoc; the contract makes it law:

1. **Immutable evidence capture.** Gate outputs (exit codes, digest pins, porcelain
   snapshots, mtimes) are sealed content-addressed at observation time. Never narrate
   an observation that could be a receipt.
2. **Untrusted transduction.** Reader lanes and auditors are stochastic transducers.
   Measured witness: cycle-3 lane L5 claimed "no bare cargo binary exists" — refuted by
   one deterministic probe (`command -v cargo` exit 0; `~/.cargo/bin/cargo` is a
   rustup-proxy symlink). Lane verdicts are candidate deltas, never admitted truth.
3. **Deterministic admission gate.** Every lane finding is admitted only after
   re-derivation on disk (shasum/tomllib/glaw/bash -n/command -v), with un-piped exits.
   A refuted finding is journaled as refuted, not silently dropped.
4. **Proof-carrying receipt dispatch.** Emitted receipts carry `[receipt_meta]` pins
   that a consumer can re-derive. Standing stays in the closed vocabulary;
   `AUTONOMOUS_PUSH_FORBIDDEN` until `SAC_MANUAL_PUSH_ACK=1`.

Contract addition forced by the cycle-3 defect — **freshness law**:

- A digest pin in a receipt is valid only if the pin's re-derivation at consume time
  equals the pin AND the referent's mtime does not postdate the gate that produced the
  pin. Equivalently: `receipt-valid ⟺ digest-match ∧ mtime ≤ gate-time`.
- The general rule this instantiates: receipt-cited values are re-read from the receipt
  at use time; receipt-cited *referents* are re-derived from the referent at use time.
- Until the freshness law has a mechanical gate, it is prose. Candidate mechanism: the
  runner records the referent mtime beside every digest pin (one `stat` per pin), and
  `verify_receipt` refuses a pin whose recorded mtime postdates the pinned gate.

## 4. Zero-rewrite falsification

Falsifier: if every coordination artifact this design does not control disappeared
tomorrow — the foreign session, its lockfiles, the shared `_build/test` — and were
replaced by a receipt queue (composition catalog C21 out-of-subject receipts; sessions
coordinate by consuming each other's sealed drift receipts, not by sharing a mutable
checkout), how many core lines change?

- `priv/ontology/knowledge_hooks.ttl`, the hooks law, `EvaluateHook`, the courts, the
  runner law: **zero lines**. They already speak only in content addresses and closed
  vocabularies.
- Deleted as disposable edge projections: the ps-grep watcher, the porcelain sampling,
  the private-lock contention. Those are the π_legacy(O*) of session coordination —
  rendered at the edge, never imported into the core.
- The one line the falsifier retires: any consumer that treats "another session's lock
  exists" as authority. Locks are uncontrolled-perimeter signals; the only core-plane
  authority is a sealed observation receipt bound to observed bytes.

Corollary for the open 0xE54B question: ownership of the shared checkout is an
operator-level authority decision, not a technical one. The IFR design neither needs nor
tolerates a second writer on the canonical checkout: concurrent sessions take worktree
lanes (primitive H, coordinator-owned git) or coordinate through receipts (C21/C26);
the canonical checkout stays single-writer.

## 5. Candidate work orders (WO-IFR-1 EXECUTED 2026-12-30 13:00-13:10 PST; WO-IFR-2/3 registered)

- WO-IFR-1 (freshness law gate) — **EXECUTED** (cycle 4, Stage 2-3): the runner records
  `emitted_at` + `porcelain_count` + four `[[receipt_meta.pin_freshness]]` rows
  (sha512 + mtime_epoch beside every digest pin); `verify_receipt` re-derives each pin
  against disk and refuses on digest drift or `mtime > emitted_at` (typed 0xE811,
  row-naming). Falsifier witnessed: the receipt_flip red witness's pin segment mutates a
  hex-still-valid digest byte and is refused by re-derivation, not by shape (RW-HP-003,
  runner run 2026-12-30T20:55:48Z, exit 0, 10/10).
- WO-IFR-2 (fixture consolidation): one `test/support` fixture derived from the gate's
  required-input contract, consumed by all three courts; the planlaw court's copy stays
  foreign-owned until its session yields. Falsifier: mutating the shared fixture must
  flip all consuming courts together. Standing: cycle-4 parity check found the three
  copies byte-identical (map literal), so the risk is currently latent, not live.
- WO-IFR-3 (drift-receipt observation): the quiescence watcher emits a sealed snapshot
  receipt (porcelain count + ps digest + mtimes) instead of narrated status, so BLOCKED
  windows are receipted evidence. Falsifier: a BLOCKED window with no snapshot receipt
  is a vacuous claim. Partially absorbed: the court receipt now carries `porcelain_count`.

## See Also

`docs/knowledge_hook_orchestration_prd_ard.md` · `docs/knowledge_hook_aporia_register.md`
· `receipts/aporia_register_phase0.toml` · `~/.claude/rules/zero-trusted-disk.md`
