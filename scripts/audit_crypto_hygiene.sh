#!/bin/sh
# 0xE820 Crypto Hygiene Guillotine:
# Refuses active banned legacy cryptography (SHA-256, BLAKE3, MD5, ML-DSA-65,
# ML-KEM-768, RSA, ECDSA-P256) across lib/, priv/, ontology.ttl, ontology/,
# and IMPLEMENTATION_EXECUTION_ORDER.toml. SHA-384 and SHA-512 are permitted
# under CNSA 2.0 FAQ v2.2 profile 0x0014.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
export PATH

PATTERN='BLAKE3|SHA-?256|ML-DSA-65|ML-KEM-768|ECDSA-P256|\bRSA\b|:sha256|:md5|"sha256"|"blake3"|sha256:|ni:///sha-256'

# Scan active Elixir source files in lib/, masking ONLY the explicit refusal ban-list
# module attributes (@banned_algs in chronon/gate.ex, @banned_primitives in chronon/dflss_dmedi.ex).
LIB_HITS="$(
  python3 - "$ROOT" "$PATTERN" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
pat = re.compile(sys.argv[2], re.IGNORECASE)
ban_block_re = re.compile(
    r'(?m)^[ \t]*@(?:banned_algs|banned_primitives)\b.*?(?:\]\)|\])$',
    re.DOTALL,
)

for path in sorted((root / "lib").rglob("*")):
    if path.suffix not in (".ex", ".exs") or not path.is_file():
        continue
    text = path.read_text(encoding="utf-8")
    # Preserve line numbers when masking ban-list attribute blocks
    masked = ban_block_re.sub(
        lambda m: "\n" * m.group(0).count("\n"),
        text,
    )
    for lineno, line in enumerate(masked.splitlines(), 1):
        if pat.search(line):
            print(f"{path}:{lineno}:{line}")
PY
)"

# Scan active schemas, receipts, bridge ontologies, manifests, standing/tokyo packs, and root ontology.
ACTIVE_TARGETS=""
for p in \
  "$ROOT/ontology.ttl" \
  "$ROOT/IMPLEMENTATION_EXECUTION_ORDER.toml" \
  "$ROOT/ontology" \
  "$ROOT/priv/schemas" \
  "$ROOT/priv/courts" \
  "$ROOT/priv/ontology" \
  "$ROOT/priv/manifests" \
  "$ROOT/priv/ggen/vendor/tokyo-depeg-burn-in-pack"
do
  if [ -e "$p" ]; then
    ACTIVE_TARGETS="$ACTIVE_TARGETS
$p"
  fi
done

PRIV_HITS="$(
  printf '%s\n' "$ACTIVE_TARGETS" | sed '/^$/d' | while IFS= read -r target; do
    if [ -d "$target" ]; then
      find "$target" -type f ! -name '._*' -print
    else
      printf '%s\n' "$target"
    fi
  done | sort | xargs grep -niE "$PATTERN" 2>/dev/null || true
)"

# Also verify standing-pack ontology & templates have no active sha256/blake3 selection.
STANDING_HITS="$(
  find "$ROOT/priv/ggen/ash-pplan-standing-pack" -type f ! -name '._*' -print | sort \
    | xargs grep -niE "$PATTERN" 2>/dev/null || true
)"

ALL_HITS="$(printf '%s\n%s\n%s\n' "$LIB_HITS" "$PRIV_HITS" "$STANDING_HITS" | sed '/^$/d')"

if [ -n "$ALL_HITS" ]; then
  printf '[0xE820] REFUSED: active banned-crypto hit(s) detected:\n%s\n' "$ALL_HITS" >&2
  exit 1
fi

printf 'PASS audit_crypto_hygiene [0xE820]: 0 active banned-crypto hits repo-wide\n'
