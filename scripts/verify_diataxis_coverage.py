#!/usr/bin/env python3
"""Verify Diataxis documentation coverage and link integrity for Planlaw integration."""

from __future__ import annotations

import pathlib
import re
import sys
from typing import Iterable

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent

REQUIRED_DOCS = [
    REPO_ROOT / "docs/diataxis/tutorials/planlaw_integration.md",
    REPO_ROOT / "docs/diataxis/how-to/planlaw_integration.md",
    REPO_ROOT / "docs/diataxis/reference/planlaw_integration.md",
    REPO_ROOT / "docs/diataxis/explanation/planlaw_integration.md",
]

EXPECTED_OPCODES = [f"0x{op:04X}" for op in range(0x0301, 0x0321)]
EXPECTED_RED_WITNESSES = [f"RW-APPL-{idx:02d}" for idx in range(1, 25)]

EXTERNAL_SCHEMES = ("http://", "https://", "mailto:", "ni://", "urn:")
PLACEHOLDER_RE = re.compile(r"\b(?:TODO|TBD|FIXME|XXX)\b")
FENCED_CODE_RE = re.compile(r"```[\s\S]*?```", re.MULTILINE)
INLINE_CODE_RE = re.compile(r"`[^`\n]+`")
MD_LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
HEADING_RE = re.compile(r"^\s{0,3}#{1,6}\s+(.+?)\s*$", re.MULTILINE)
EXPLICIT_ANCHOR_RE = re.compile(r"(?:\{:\s*#([A-Za-z0-9_-]+)\s*\}|<a\s+[^>]*(?:id|name)=[\"']([^\"']+)[\"'])")


def strip_code(text: str) -> str:
    text = FENCED_CODE_RE.sub("", text)
    return INLINE_CODE_RE.sub("", text)


def slugify_heading(heading: str) -> str:
    cleaned = re.sub(r"\{:\s*#[^}]+\}", "", heading)
    cleaned = re.sub(r"`([^`]*)`", r"\1", cleaned)
    cleaned = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", cleaned)
    cleaned = cleaned.strip().lower()
    cleaned = re.sub(r"[^\w\s-]", "", cleaned)
    cleaned = re.sub(r"\s+", "-", cleaned)
    return cleaned.strip("-")


def collect_anchors(text: str) -> set[str]:
    anchors: set[str] = set()
    stripped = FENCED_CODE_RE.sub("", text)
    counts: dict[str, int] = {}
    for match in HEADING_RE.finditer(stripped):
        slug = slugify_heading(match.group(1))
        if not slug:
            continue
        idx = counts.get(slug, 0)
        anchors.add(slug if idx == 0 else f"{slug}-{idx}")
        counts[slug] = idx + 1
    for match in EXPLICIT_ANCHOR_RE.finditer(stripped):
        explicit = match.group(1) or match.group(2)
        if explicit:
            anchors.add(explicit.lower())
    return anchors


def check_links(doc_path: pathlib.Path, text: str, anchor_cache: dict[pathlib.Path, set[str]]) -> list[str]:
    errors: list[str] = []
    scan_text = strip_code(text)
    for match in MD_LINK_RE.finditer(scan_text):
        raw_target = match.group(1).strip()
        if not raw_target or raw_target.startswith(EXTERNAL_SCHEMES):
            continue

        if raw_target.startswith("#"):
            anchor = raw_target[1:].lower()
            anchors = anchor_cache.setdefault(doc_path, collect_anchors(text))
            if anchor not in anchors:
                errors.append(f"{doc_path.relative_to(REPO_ROOT)}: broken self-anchor '{raw_target}'")
            continue

        if "#" in raw_target:
            rel_part, anchor_part = raw_target.split("#", 1)
        else:
            rel_part, anchor_part = raw_target, None

        # Strip optional line range suffix (#L10-L20) on source files when checking file existence
        target_path = (doc_path.parent / rel_part).resolve()
        if not target_path.exists():
            errors.append(
                f"{doc_path.relative_to(REPO_ROOT)}: broken link '{raw_target}' -> {target_path}"
            )
            continue

        if anchor_part and target_path.suffix.lower() == ".md":
            target_text = target_path.read_text(encoding="utf-8")
            anchors = anchor_cache.setdefault(target_path, collect_anchors(target_text))
            if anchor_part.lower() not in anchors:
                errors.append(
                    f"{doc_path.relative_to(REPO_ROOT)}: broken anchor '{raw_target}' in {target_path.relative_to(REPO_ROOT)}"
                )

    return errors


def missing_tokens(expected: Iterable[str], corpus: str) -> list[str]:
    upper = corpus.upper()
    return [tok for tok in expected if tok.upper() not in upper]


def main() -> int:
    errors: list[str] = []
    texts: dict[pathlib.Path, str] = {}

    for doc in REQUIRED_DOCS:
        rel = doc.relative_to(REPO_ROOT)
        if not doc.exists():
            errors.append(f"missing required Diataxis document: {rel}")
            continue
        content = doc.read_text(encoding="utf-8")
        if not content.strip():
            errors.append(f"empty required Diataxis document: {rel}")
            continue
        if PLACEHOLDER_RE.search(content):
            errors.append(f"unresolved placeholder marker in {rel}")
        texts[doc] = content

    combined = "\n".join(texts.values())

    missing_ops = missing_tokens(EXPECTED_OPCODES, combined)
    if missing_ops:
        errors.append(f"missing opcodes in Diataxis docs ({len(missing_ops)}): {', '.join(missing_ops)}")

    missing_rws = missing_tokens(EXPECTED_RED_WITNESSES, combined)
    if missing_rws:
        errors.append(
            f"missing Red Witnesses in Diataxis docs ({len(missing_rws)}): {', '.join(missing_rws)}"
        )

    anchor_cache: dict[pathlib.Path, set[str]] = {}
    link_count = 0
    for doc, content in texts.items():
        scan_text = strip_code(content)
        link_count += len(MD_LINK_RE.findall(scan_text))
        errors.extend(check_links(doc, content, anchor_cache))

    covered_ops = len(EXPECTED_OPCODES) - len(missing_ops)
    covered_rws = len(EXPECTED_RED_WITNESSES) - len(missing_rws)

    print(f"docs={len(texts)}/{len(REQUIRED_DOCS)}")
    print(f"opcodes={covered_ops}/{len(EXPECTED_OPCODES)}")
    print(f"red_witnesses={covered_rws}/{len(EXPECTED_RED_WITNESSES)}")
    print(f"links_checked={link_count}")

    if errors:
        print("STATUS=FAIL")
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print("broken_links=0")
    print("STATUS=PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
