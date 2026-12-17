# J2-ash_pplan lane module — converts the v26.12.15 FM wave's hand-executed bash to just.
# Session wave on record: v26.12.15 FM burn-in wave (receipt:
# /Users/sac/receipts/v26.12.15/FM_BURNIN_8H/FM_BURNIN_8H_RECEIPT.toml, verdict
# BURNIN_PASS_8H, finished 2026-12-16T15:01:08Z). All recipes use the hermetic env
# prefix verbatim; variables carry the unique FMB_ prefix (bare ROOT := in two
# imported modules collides at parse — fleet Justfile law).

# Root of the ash_a2a checkout the burn-in driver executes in. run.exs calls
# Application.ensure_all_started(:ash_a2a) and AshA2A.BurnIn.Soak.run/1
# (lib/ash_a2a/burnin/soak.ex); ash_pplan's mix.exs has no :ash_a2a dep, so the
# hand-run 8h driver cwd was the ash_a2a project root, not ash_pplan.
FMB_A2A_ROOT := '/Users/sac/ash_a2a'

# Receipt/checkpoint dir pinned inside run.exs (checkpoint_dir). STARTED,
# FINISHED and checkpoints.toml are digest-pinned in the receipt TOML, so a
# soak re-run into this dir overwrites/appends the sealed artifacts; for a
# future soak round copy run.exs (it hardcodes checkpoint_dir) to a NEW
# receipts dir and aim this recipe at it.
FMB_BURN_DIR := '/Users/sac/receipts/v26.12.15/FM_BURNIN_8H'

# converge — v26.12.15 FM wave hand-run: plain `mix deps.get` before every gate.
converge:
    env -i HOME="$HOME" LANG=C.UTF-8 PATH="$HOME/.asdf/installs/elixir/1.20.4-otp-29/bin:$HOME/.asdf/installs/erlang/29.1.1/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin" mix deps.get

# gate-cron — v26.12.15 FM burn-in wave hand-run (WA-L2/L3/L4 rode the unfrozen
# ash_pplan trunk): cron projector + lease + exclusion + breaker gates.
gate-cron:
    env -i HOME="$HOME" LANG=C.UTF-8 PATH="$HOME/.asdf/installs/elixir/1.20.4-otp-29/bin:$HOME/.asdf/installs/erlang/29.1.1/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin" MIX_ENV=test mix test test/ash_pplan/cron/projector_test.exs test/ash_pplan/cron/lease_test.exs test/ash_pplan/cron/exclusion_test.exs test/ash_pplan/breaker_test.exs

# gate-schedule — v26.12.15 FM burn-in wave hand-run: cron schedule + FOND policy gates.
gate-schedule:
    env -i HOME="$HOME" LANG=C.UTF-8 PATH="$HOME/.asdf/installs/elixir/1.20.4-otp-29/bin:$HOME/.asdf/installs/erlang/29.1.1/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin" MIX_ENV=test mix test test/ash_pplan/cron/schedule_test.exs test/ash_pplan/cron/fond_policy_test.exs

# gate-full — v26.12.15 FM burn-in wave hand-run: whole fast-tier suite. Plain
# `mix test` IS the fast tier (ASH_PPLAN_TIER unset; test/test_helper.exs:27-38 —
# `ASH_PPLAN_TIER=full mix test` is the full tier).
gate-full:
    env -i HOME="$HOME" LANG=C.UTF-8 PATH="$HOME/.asdf/installs/elixir/1.20.4-otp-29/bin:$HOME/.asdf/installs/erlang/29.1.1/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin" MIX_ENV=test mix test

# burnin-launch — v26.12.15 FM burn-in wave hand-run: the nohup 8h soak driver.
# RE-RUN PROCEDURE ONLY: the 8h burn-in ALREADY COMPLETED (BURNIN_PASS_8H,
# 1,270,428 iterations / 0 failures, receipt above). Verbatim re-run: execs in
# the ash_a2a root (see FMB_A2A_ROOT), appends stdout/stderr to burnin.log,
# records the background pid in PID.txt (STARTED/FINISHED/PID.txt are
# overwritten; checkpoints.toml appends — see FMB_BURN_DIR note).
burnin-launch:
    #!/bin/bash
    set -euo pipefail
    cd {{FMB_A2A_ROOT}}
    nohup env -i HOME="$HOME" LANG=C.UTF-8 PATH="$HOME/.asdf/installs/elixir/1.20.4-otp-29/bin:$HOME/.asdf/installs/erlang/29.1.1/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/bin:/bin" MIX_ENV=test mix run --no-halt {{FMB_BURN_DIR}}/run.exs >> {{FMB_BURN_DIR}}/burnin.log 2>&1 &
    echo $! > {{FMB_BURN_DIR}}/PID.txt
    echo "burn-in launched, pid $(cat {{FMB_BURN_DIR}}/PID.txt), log {{FMB_BURN_DIR}}/burnin.log"

# burnin-audit — v26.12.15 FM burn-in wave hand-run: checkpoint count + FAIL
# count + FINISHED verdict check over the on-disk artifacts (real files, no
# mocks). Exits 1 on missing artifacts, nonzero FAIL stanzas, or a non-PASS
# verdict — fail-closed, an in-flight run (no FINISHED yet) is an audit FAIL.
burnin-audit:
    #!/bin/bash
    set -euo pipefail
    DIR="{{FMB_BURN_DIR}}"
    CKPT="$DIR/checkpoints.toml"
    [ -f "$CKPT" ] || { echo "AUDIT REFUSED: $CKPT missing"; exit 1; }
    ckpts=$(grep -c '^\[\[checkpoints\]\]' "$CKPT" || true)
    fails=$(grep -c '^FAIL = ' "$CKPT" || true)
    leaky=$(grep -c '^leak_free = false' "$CKPT" || true)
    echo "checkpoints      = $ckpts"
    echo "FAIL stanzas     = $fails"
    echo "leak_free=false  = $leaky"
    if [ ! -f "$DIR/FINISHED" ]; then
        echo "AUDIT FAIL: $DIR/FINISHED missing — run did not finish"
        exit 1
    fi
    verdict=$(grep '^verdict = ' "$DIR/FINISHED") || {
        echo "AUDIT FAIL: $DIR/FINISHED carries no verdict line"
        exit 1
    }
    echo "verdict          = $verdict"
    if [ "$fails" -ne 0 ]; then
        echo "AUDIT FAIL: $fails FAIL checkpoint stanza(s)"
        exit 1
    fi
    grep -q '^verdict = "BURNIN_PASS_8H"$' "$DIR/FINISHED" || {
        echo "AUDIT FAIL: verdict is not BURNIN_PASS_8H"
        exit 1
    }
    echo "AUDIT PASS: $ckpts checkpoints, 0 FAIL stanzas, verdict BURNIN_PASS_8H"
