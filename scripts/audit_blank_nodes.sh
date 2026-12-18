#!/bin/sh
# 0xE880 Blank-Node Guillotine:
# Verifies via `rapper -i turtle -o ntriples` that EVERY .ttl file in the
# repository (excluding deps/, _build/, tmp/, .git/, and macOS ._* metadata)
# parses cleanly and emits 0 blank nodes.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
export PATH

RAPPER_BIN="$(command -v rapper || true)"
if [ -z "$RAPPER_BIN" ]; then
  printf '[0xE880] REFUSED: rapper binary not found in PATH\n' >&2
  exit 1
fi

FILES="$(
  find "$ROOT" \
    \( -path "$ROOT/deps" -o -path "$ROOT/_build" -o -path "$ROOT/tmp" -o -path "$ROOT/.git" \) -prune \
    -o -type f -name '*.ttl' ! -name '._*' -print | sort
)"

if [ -z "$FILES" ]; then
  printf '[0xE880] REFUSED: no .ttl files discovered\n' >&2
  exit 1
fi

checked=0
failed=0
OLD_IFS="$IFS"
IFS='
'
for f in $FILES; do
  checked=$((checked + 1))
  nt="$("$RAPPER_BIN" -i turtle -o ntriples "$f" 2>/dev/null)" || {
    printf '[0xE880] REFUSED: rapper parse error on %s\n' "$f" >&2
    failed=$((failed + 1))
    continue
  }
  bnodes="$(printf '%s\n' "$nt" | grep -cE '(^| )_:' || true)"
  if [ "$bnodes" -gt 0 ]; then
    printf '[0xE880] REFUSED: %s contains %s blank-node triple(s)\n' "$f" "$bnodes" >&2
    failed=$((failed + 1))
  fi
done
IFS="$OLD_IFS"

if [ "$failed" -gt 0 ]; then
  exit 1
fi

printf 'PASS audit_blank_nodes [0xE880]: 0 blank nodes across %s .ttl files\n' "$checked"
