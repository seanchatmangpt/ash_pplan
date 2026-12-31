#!/opt/homebrew/bin/python3.13 -I -B
"""APO-AP-105 markdown receipt standing-line lint gate.

Law (docs/knowledge_hook_aporia_register.md APO-AP-105 + receipt-standing-law):

- Every markdown receipt carries exactly one standing line, placed after the H1
  (blank lines between the H1 and the line are allowed).
- Accepted keys: Standing | Status | verdict | Result | Exit code.
- The value, after annotation-stripping, must be in the closed vocabulary
  ALIVE | PARTIAL_ALIVE | PASS | BLOCKED | UNVERIFIED | PARTIAL.
  Annotation-stripping removes parenthetical annotations (VERIFIED(9/9) ->
  VERIFIED). VERIFIED itself stays admitted: receipt-standing-law rule 4
  requires the lint never re-flag an annotation-stripped backfill.
- README.md is directory documentation, not a receipt; the register's receipt
  universe (eleven files) excludes receipts/README.md, so the gate skips it.
- Refuse law: exit 1 naming file:line for a minted, missing, duplicated,
  misplaced, or unreadable standing-line subject (an unreadable file is an
  UNREADABLE_FILE violation, never a silent pass). Exit 2 is a loud refusal
  (missing path, zero receipt files in the subject set). A zero-file scan
  never passes: a gate that cannot refuse is not evidence.

Markdown is scanned as plain text; no TOML is parsed by this gate.
"""

import re
import sys
from pathlib import Path

STANDING_KEYS = ("Standing", "Status", "verdict", "Result", "Exit code")
CLOSED_VOCABULARY = (
    "ALIVE",
    "PARTIAL_ALIVE",
    "PASS",
    "BLOCKED",
    "UNVERIFIED",
    "PARTIAL",
)
ANNOTATION_STRIPPED = ("VERIFIED",)
ACCEPTED_VALUES = frozenset(CLOSED_VOCABULARY) | frozenset(ANNOTATION_STRIPPED)

STANDING_LINE_RE = re.compile(r"^(Standing|Status|verdict|Result|Exit code):\s*(.*)$")
ANNOTATION_RE = re.compile(r"\([^)]*\)")


def strip_annotation(value):
    return ANNOTATION_RE.sub("", value).strip()


def lint_file(path):
    violations = []
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        return [f"{path}:0: UNREADABLE_FILE: {exc}"]
    lines = text.splitlines()
    h1_index = None
    for index, line in enumerate(lines):
        if line.startswith("# "):
            h1_index = index
            break
    if h1_index is None:
        violations.append(f"{path}:0: MISSING_H1: no '# ' heading found")
        return violations
    matches = []
    for index, line in enumerate(lines):
        found = STANDING_LINE_RE.match(line)
        if found is not None:
            matches.append((index, found))
    top_index = None
    for index in range(h1_index + 1, len(lines)):
        if lines[index].strip():
            top_index = index
            break
    if top_index is None or not STANDING_LINE_RE.match(lines[top_index]):
        if matches:
            where = matches[0][0] + 1
            violations.append(
                f"{path}:{where}: STANDING_NOT_AFTER_H1: first standing line sits "
                f"below intervening prose; it must follow the H1 directly"
            )
        else:
            violations.append(
                f"{path}:{h1_index + 1}: MISSING_STANDING_LINE: no "
                f"Standing|Status|verdict|Result|Exit code line after the H1"
            )
        return violations
    if len(matches) > 1:
        extra = ", ".join(str(index + 1) for index, _ in matches[1:])
        violations.append(
            f"{path}:{top_index + 1}: MULTIPLE_STANDING_LINES: extra line(s) at {extra}"
        )
    raw_value = matches[0][1].group(2)
    value = strip_annotation(raw_value)
    if value not in ACCEPTED_VALUES:
        violations.append(
            f"{path}:{top_index + 1}: MINTED_STANDING_VALUE: {raw_value!r} outside "
            f"closed vocabulary {sorted(CLOSED_VOCABULARY)} (+ annotation-stripped VERIFIED)"
        )
    return violations


def collect_targets(paths):
    targets = []
    for raw in paths:
        given = Path(raw)
        if given.is_dir():
            targets.extend(sorted(given.glob("*.md")))
        elif given.is_file():
            targets.append(given)
        else:
            print(f"refusal: no such path: {given}", file=sys.stderr)
            sys.exit(2)
    unique = []
    seen = set()
    for target in targets:
        resolved = str(target.resolve())
        if resolved not in seen:
            seen.add(resolved)
            unique.append(target)
    return sorted(unique, key=str)


def main(argv):
    if len(argv) > 1 and argv[1] in ("-h", "--help"):
        print(__doc__)
        return 0
    default_root = Path(__file__).resolve().parents[2] / "receipts"
    paths = argv[1:] or [str(default_root)]
    receipt_files = [
        target
        for target in collect_targets(paths)
        if target.name != "README.md"
    ]
    if not receipt_files:
        print(
            "refusal: zero receipt files in the subject set; a zero-file scan never passes",
            file=sys.stderr,
        )
        return 2
    per_file = {}
    for target in receipt_files:
        per_file[target] = lint_file(target)
    for target in receipt_files:
        if not per_file[target]:
            print(f"OK   {target}")
    total = sum(len(rows) for rows in per_file.values())
    if total:
        for target in receipt_files:
            for row in per_file[target]:
                print(row, file=sys.stderr)
        print(f"refusal: {total} standing-line violation(s)", file=sys.stderr)
        return 1
    print(f"pass: {len(receipt_files)} receipt file(s) carry lawful standing lines")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
