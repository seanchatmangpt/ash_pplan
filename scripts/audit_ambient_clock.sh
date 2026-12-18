#!/bin/sh
# 0xE895 Ambient Clock Guillotine:
# Refuses any unguarded DateTime.utc_now, NaiveDateTime.utc_now,
# System.system_time, System.os_time, or :os.timestamp in lib/ outside
# lib/ash_pplan/reactor/durable/clock.ex.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
export PATH

PATTERN='DateTime\.utc_now|NaiveDateTime\.utc_now|System\.system_time|System\.os_time|:os\.timestamp'

HITS="$(
  find "$ROOT/lib" -type f \( -name '*.ex' -o -name '*.exs' -o -name '*.erl' \) \
    ! -path "$ROOT/lib/ash_pplan/reactor/durable/clock.ex" \
    -print | sort | xargs grep -nE "$PATTERN" 2>/dev/null || true
)"

if [ -n "$HITS" ]; then
  printf '[0xE895] REFUSED: unguarded ambient clock hit(s) outside lib/ash_pplan/reactor/durable/clock.ex:\n%s\n' "$HITS" >&2
  exit 1
fi

printf 'PASS audit_ambient_clock [0xE895]: 0 unguarded ambient clock hits in lib/ outside clock.ex\n'
