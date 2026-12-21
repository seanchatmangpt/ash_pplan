#!/usr/bin/env python3
"""Stage 2 + W0 Rubric & [projection_seal] Validator (zero file mutations)."""

from __future__ import annotations

import argparse
import base64
import datetime
import hashlib
import os
import re
import shutil
import stat
import subprocess
import sys
from pathlib import Path
from zoneinfo import ZoneInfo

try:
    import tomllib
except ModuleNotFoundError:
    for _cand in (
        "/Users/sac/ash_pplan/scripts/.venv/bin/python3",
        "/opt/homebrew/bin/python3",
        "/opt/homebrew/bin/python3.15",
        "/opt/homebrew/bin/python3.14",
        "/opt/homebrew/bin/python3.13",
        "/opt/homebrew/bin/python3.12",
    ):
        if os.path.exists(_cand) and os.path.realpath(sys.executable) != os.path.realpath(_cand):
            os.execv(_cand, [_cand, __file__, *sys.argv[1:]])
    raise

ROOT = Path(__file__).resolve().parent.parent

EXPECTED_WASM_PATH = ROOT / "priv" / "wasm" / "planlaw_wasm.wasm"
EXPECTED_BRIDGE_TTL = ROOT / "priv" / "ontology" / "planlaw_bridge.ttl"
EXPECTED_MANIFEST_TOML = ROOT / "priv" / "manifests" / "planlaw_integration.toml"
EXPECTED_EXEC_ORDER_TOML = ROOT / "IMPLEMENTATION_EXECUTION_ORDER.toml"
EXPECTED_ROOT_ONTOLOGY = ROOT / "ontology.ttl"

REQUIRED_WASM_EXPORTS = (
    "memory",
    "planlaw_abi_version",
    "planlaw_alloc",
    "planlaw_alloc_aod",
    "planlaw_exec",
    "planlaw_execute_aod",
    "planlaw_free",
    "planlaw_free_aod",
    "planlaw_seal",
    "planlaw_set_seed",
    "planlaw_set_tick",
)

ALLOWED_PUBLIC_VOCAB_PREFIXES = (
    "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
    "http://www.w3.org/2000/01/rdf-schema#",
    "http://www.w3.org/2001/XMLSchema#",
    "http://www.w3.org/2004/02/skos/core#",
    "http://purl.org/net/p-plan#",
    "http://www.w3.org/ns/prov#",
    "http://open-services.net/ns/cm#",
    "http://www.w3.org/2006/time#",
    "http://www.w3.org/ns/odrl/2/",
    "http://www.w3.org/ns/earl#",
    "http://www.w3.org/ns/shacl#",
    "http://qudt.org/schema/qudt/",
)

REQUIRED_PUBLIC_VOCABS = (
    "http://purl.org/net/p-plan#",
    "http://www.w3.org/ns/prov#",
    "http://open-services.net/ns/cm#",
    "http://www.w3.org/2006/time#",
    "http://www.w3.org/ns/odrl/2/",
    "http://www.w3.org/ns/earl#",
    "http://www.w3.org/ns/shacl#",
    "http://qudt.org/schema/qudt/",
)

BANNED_CRYPTO_RE = re.compile(
    r"\b(BLAKE3|SHA-?256|SHA-?384|ML-DSA-65|ML-KEM-768|ECDSA-P256)\b",
    re.IGNORECASE,
)
NI_SHA512_RE = re.compile(r"ni:///sha-512;([A-Za-z0-9_-]+)")
HEX128_RE = re.compile(r"\b[0-9a-fA-F]{128}\b")


class RubricFailure(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(f"[{code}] {detail}")
        self.code = code
        self.detail = detail


def find_tool(name: str) -> str | None:
    found = shutil.which(name)
    if found:
        return found
    for prefix in ("/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"):
        cand = os.path.join(prefix, name)
        if os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    return None


def compute_ni_sha512(data: bytes) -> str:
    digest = hashlib.sha512(data).digest()
    b64 = base64.urlsafe_b64encode(digest).decode("ascii").rstrip("=")
    return f"ni:///sha-512;{b64}"


def verify_ni_sha512_bytes(data: bytes, expected_ni: str, label: str) -> str:
    if not expected_ni.startswith("ni:///sha-512;"):
        raise RubricFailure("0xE882", f"{label}: invalid ni:///sha-512; URI: {expected_ni}")
    payload = expected_ni[len("ni:///sha-512;") :]
    if len(payload) != 86 or "=" in payload:
        raise RubricFailure("0xE882", f"{label}: digest must be 86-char unpadded base64url, got len={len(payload)}")
    actual = compute_ni_sha512(data)
    if actual != expected_ni:
        raise RubricFailure("0xE811", f"{label}: SHA-512 drift detected (expected {expected_ni}, got {actual})")
    return actual


def _read_leb128_u32(buf: bytes, pos: int) -> tuple[int, int]:
    result = 0
    shift = 0
    while True:
        b = buf[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        if (b & 0x80) == 0:
            return result, pos
        shift += 7


def inspect_wasm_sections(wasm_bytes: bytes) -> tuple[bool, list[str], int | None]:
    if len(wasm_bytes) < 8 or wasm_bytes[:8] != b"\x00asm\x01\x00\x00\x00":
        raise RubricFailure("0xE811", "planlaw_wasm.wasm has invalid WebAssembly magic/version header")
    pos = 8
    has_import_section = False
    exports: list[str] = []
    initial_pages: int | None = None
    while pos < len(wasm_bytes):
        sec_id = wasm_bytes[pos]
        pos += 1
        sec_size, pos = _read_leb128_u32(wasm_bytes, pos)
        sec_end = pos + sec_size
        if sec_end > len(wasm_bytes):
            raise RubricFailure("0xE811", f"planlaw_wasm.wasm truncated section {sec_id}")
        if sec_id == 2:
            cnt, _ = _read_leb128_u32(wasm_bytes, pos)
            if cnt > 0:
                has_import_section = True
        elif sec_id == 5:
            cnt, p = _read_leb128_u32(wasm_bytes, pos)
            if cnt > 0:
                _flags = wasm_bytes[p]
                p += 1
                initial_pages, _ = _read_leb128_u32(wasm_bytes, p)
        elif sec_id == 7:
            cnt, p = _read_leb128_u32(wasm_bytes, pos)
            for _ in range(cnt):
                nlen, p = _read_leb128_u32(wasm_bytes, p)
                name = wasm_bytes[p : p + nlen].decode("utf-8")
                p += nlen
                _kind = wasm_bytes[p]
                p += 1
                _idx, p = _read_leb128_u32(wasm_bytes, p)
                exports.append(name)
        pos = sec_end
    return has_import_section, exports, initial_pages


VALID_ACTORS = ("autonomous", "llm", "human")


def resolve_actor_kind(actor_arg: str | None = None) -> str:
    raw = actor_arg if actor_arg is not None else os.environ.get("ACTOR_KIND", "autonomous")
    actor = raw.strip().lower() or "autonomous"
    if actor not in VALID_ACTORS:
        raise ValueError(f"Invalid actor kind {actor!r}; expected one of {', '.join(VALID_ACTORS)}")
    return actor


def check_r1_temporal_and_vcs(
    actor_kind: str | None = None,
    now_la: datetime.datetime | None = None,
) -> str:
    actor = resolve_actor_kind(actor_kind)
    pt_tz = ZoneInfo("America/Los_Angeles")
    current_la = now_la if now_la is not None else datetime.datetime.now(pt_tz)
    if current_la.tzinfo is None:
        current_la = current_la.replace(tzinfo=pt_tz)
    else:
        current_la = current_la.astimezone(pt_tz)
    iso_weekday = current_la.isoweekday()
    if iso_weekday in (6, 7):
        # C180: Sat-Sun PT blackout is human-only; autonomous/LLM execution runs every day.
        # 0xE550 is strictly reserved for REFUSAL_SYSTEM5_EXPLORE_HOLD_VIOLATION.
        if actor == "human":
            raise RubricFailure(
                "0xE550",
                "REFUSAL_SYSTEM5_EXPLORE_HOLD_VIOLATION: "
                f"human-only America/Los_Angeles weekend blackout (weekday={iso_weekday}, actor=human)",
            )
        window_note = f"weekend_blackout=human_only_bypassed(actor={actor})"
    else:
        window_note = f"actor={actor}"
    git = find_tool("git") or "git"
    head = subprocess.check_output([git, "-C", str(ROOT), "rev-parse", "HEAD"], text=True).strip()
    manifest = tomllib.loads(EXPECTED_MANIFEST_TOML.read_text(encoding="utf-8"))
    pinned_head = manifest["projection_seal"]["git_head_at_seal"]
    subprocess.check_call(
        [git, "-C", str(ROOT), "merge-base", "--is-ancestor", pinned_head, head],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return f"PT weekday={iso_weekday}, {window_note}, HEAD={head[:12]} (descends from {pinned_head[:12]})"


def check_r2_wasm_wafer() -> str:
    if not EXPECTED_WASM_PATH.is_file():
        raise RubricFailure("0xE811", f"missing {EXPECTED_WASM_PATH}")
    wasm_bytes = EXPECTED_WASM_PATH.read_bytes()
    if len(wasm_bytes) > 524_288:
        raise RubricFailure("0xE811", f"WASM size {len(wasm_bytes)} exceeds 524,288 bytes")
    manifest = tomllib.loads(EXPECTED_MANIFEST_TOML.read_text(encoding="utf-8"))
    pinned_ni = manifest["projection_seal"]["wasm_artifact_sha512"]
    verify_ni_sha512_bytes(wasm_bytes, pinned_ni, "priv/wasm/planlaw_wasm.wasm")
    has_imports, exports, initial_pages = inspect_wasm_sections(wasm_bytes)
    if has_imports:
        raise RubricFailure("0xE811", "planlaw_wasm.wasm contains Section 2 imports (expected 0)")
    if initial_pages is None or initial_pages > 192:
        raise RubricFailure("0xE811", f"WASM initial pages {initial_pages} exceeds 192")
    if tuple(sorted(exports)) != tuple(sorted(REQUIRED_WASM_EXPORTS)):
        raise RubricFailure("0xE811", f"WASM export mismatch: got {exports}")
    wasm_objdump = find_tool("wasm-objdump")
    extra_note = f"initial_pages={initial_pages}<=192"
    if wasm_objdump:
        imp_out = subprocess.check_output([wasm_objdump, "-h", str(EXPECTED_WASM_PATH)], text=True)
        if re.search(r"^\s*Import\s", imp_out, re.MULTILINE):
            raise RubricFailure("0xE811", "wasm-objdump reports non-empty Import section")
        dis_out = subprocess.check_output([wasm_objdump, "-d", str(EXPECTED_WASM_PATH)], text=True)
        unreach_cnt = len(re.findall(r"\bunreachable\b", dis_out))
        if unreach_cnt > 64:
            raise RubricFailure("0xE811", f"WASM unreachable traps {unreach_cnt} exceeds 64")
        if re.search(r"\b(?:f32|f64|v128|i8x16|i16x8|i32x4|i64x2|f32x4|f64x2)\.[a-z0-9_]+\b", dis_out):
            raise RubricFailure("0xE811", "WASM contains forbidden float/SIMD opcodes")
        extra_note = f"{extra_note}, unreachable={unreach_cnt}<=64, float_simd=0"
    return f"{len(wasm_bytes)} B, 0 imports, 11/11 exports, {extra_note}, {pinned_ni}"


def check_r3_bridge_ontology() -> str:
    if not EXPECTED_BRIDGE_TTL.is_file():
        raise RubricFailure("0xE811", f"missing {EXPECTED_BRIDGE_TTL}")
    ttl_text = EXPECTED_BRIDGE_TTL.read_text(encoding="utf-8")
    non_comment_lines = [ln for ln in ttl_text.splitlines() if not ln.lstrip().startswith("#")]
    non_comment = "\n".join(non_comment_lines)

    if re.search(r"\bdcat:", non_comment, re.IGNORECASE):
        raise RubricFailure("0xE881", "DCAT prefix/term detected in planlaw_bridge.ttl (DCAT = false)")
    if re.search(r"(?:^|\s)_:[A-Za-z0-9_-]+", non_comment) or "[" in non_comment or "]" in non_comment:
        raise RubricFailure("0xE880", "Blank node (_: or [...]) detected in planlaw_bridge.ttl")

    http_iris = re.findall(r"<(https?://[^>]+)>", non_comment)
    for iri in http_iris:
        if iri not in ALLOWED_PUBLIC_VOCAB_PREFIXES:
            raise RubricFailure("0xE881", f"Private/unlisted HTTP(S) ontology IRI: {iri}")
    for req_vocab in REQUIRED_PUBLIC_VOCABS:
        if req_vocab not in http_iris:
            raise RubricFailure("0xE881", f"Missing required public vocabulary: {req_vocab}")

    if "urn:oid:1.3.6.1.4.1.0.20.20261218.20" not in non_comment:
        raise RubricFailure("0xE811", "Missing bridge OID urn:oid:1.3.6.1.4.1.0.20.20261218.20")
    for op in range(0x0301, 0x0321):
        code_str = f"0x{op:04X}"
        if code_str not in non_comment:
            raise RubricFailure("0xE811", f"Missing opcode binding {code_str} in planlaw_bridge.ttl")

    wasm_ni = compute_ni_sha512(EXPECTED_WASM_PATH.read_bytes())
    if wasm_ni not in non_comment:
        raise RubricFailure("0xE811", "planlaw_bridge.ttl missing exact planlaw_wasm.wasm ni:///sha-512; pin")

    rapper = find_tool("rapper")
    triples_note = "rapper=not_installed"
    if rapper:
        res = subprocess.run(
            [rapper, "-i", "turtle", "-o", "ntriples", str(EXPECTED_BRIDGE_TTL)],
            capture_output=True,
            text=True,
            check=False,
        )
        if res.returncode != 0:
            raise RubricFailure("0xE880", f"rapper failed on planlaw_bridge.ttl: {res.stderr.strip()}")
        nt_lines = [ln for ln in res.stdout.splitlines() if ln.strip()]
        if any(re.search(r"(?:^|\s)_:", ln) for ln in nt_lines):
            raise RubricFailure("0xE880", "rapper ntriples contains blank node in planlaw_bridge.ttl")
        triples_note = f"rapper=PASS({len(nt_lines)} triples, 0 bnodes)"
    return f"0 blank nodes, 0 private HTTP IRIs, DCAT=false, 32 opcodes, {triples_note}"


def _verify_projection_seal_table(path: Path, data: dict) -> dict:
    mode = stat.S_IMODE(path.stat().st_mode)
    if mode != 0o444:
        raise RubricFailure("0xE811", f"{path.relative_to(ROOT)} mode must be 0444, got {oct(mode)}")
    seal = data.get("projection_seal")
    if not isinstance(seal, dict):
        raise RubricFailure("0xE811", f"{path.relative_to(ROOT)} missing [projection_seal]")

    expected_fields = {
        "read_only": True,
        "source_graph_oid": "urn:oid:1.3.6.1.4.1.0.20.20261218.20",
        "canonicalization": "SHA-512-FILE",
        "receipt_phase": "SHA-512-CHAIN-PHASE0",
        "standing_target": "PARTIAL_ALIVE",
        "ga_eligible": False,
        "dcat_enabled": False,
        "blank_nodes": 0,
        "crypto_profile_oid": "urn:oid:1.3.6.1.4.1.0.20.2",
        "drift_refusal": "0xE811",
        "ifr_refusal": "0xE812",
    }
    for k, v in expected_fields.items():
        if seal.get(k) != v:
            raise RubricFailure("0xE811", f"{path.name} [projection_seal].{k}={seal.get(k)!r} != {v!r}")

    verify_ni_sha512_bytes(EXPECTED_BRIDGE_TTL.read_bytes(), seal["source_graph_sha512"], f"{path.name}:source_graph_sha512")
    verify_ni_sha512_bytes(EXPECTED_ROOT_ONTOLOGY.read_bytes(), seal["root_ontology_sha512"], f"{path.name}:root_ontology_sha512")
    verify_ni_sha512_bytes(EXPECTED_WASM_PATH.read_bytes(), seal["wasm_artifact_sha512"], f"{path.name}:wasm_artifact_sha512")
    if "manifest_sha512" in seal:
        verify_ni_sha512_bytes(EXPECTED_MANIFEST_TOML.read_bytes(), seal["manifest_sha512"], f"{path.name}:manifest_sha512")
    return seal


def check_r4_sealed_manifests() -> str:
    manifest = tomllib.loads(EXPECTED_MANIFEST_TOML.read_text(encoding="utf-8"))
    exec_order = tomllib.loads(EXPECTED_EXEC_ORDER_TOML.read_text(encoding="utf-8"))

    m_seal = _verify_projection_seal_table(EXPECTED_MANIFEST_TOML, manifest)
    _verify_projection_seal_table(EXPECTED_EXEC_ORDER_TOML, exec_order)

    if not m_seal.get("ifr_converged", False):
        raise RubricFailure("0xE812", "IFR status not converged in manifest")
    if m_seal.get("graphlaw_main_cli_present") is not False:
        raise RubricFailure("0xE812", "manifest must honestly record graphlaw_main_cli_present = false")

    op_codes = manifest.get("opcodes", {}).get("codes", [])
    if len(op_codes) != 32:
        raise RubricFailure("0xE811", f"manifest opcodes count {len(op_codes)} != 32")

    wafer = manifest.get("wasm_wafer", {})
    if wafer.get("max_bytes") != 524_288:
        raise RubricFailure("0xE811", f"wasm_wafer.max_bytes={wafer.get('max_bytes')!r} != 524288")
    if wafer.get("hot_path_worker_recycle") is not False:
        raise RubricFailure("0xE811", "wasm_wafer.hot_path_worker_recycle must be false")
    if wafer.get("precompile_shared_wasm_module") is not True:
        raise RubricFailure("0xE811", "wasm_wafer.precompile_shared_wasm_module must be true")
    if wafer.get("wasm_soak_max_page_growth") != 0:
        raise RubricFailure("0xE811", "wasm_wafer.wasm_soak_max_page_growth must be 0")
    if wafer.get("measured_initial_pages") != 169 or wafer.get("max_initial_pages") != 192:
        raise RubricFailure("0xE811", "wasm_wafer initial page bounds mismatch (169 / 192)")

    ifr = manifest.get("ifr_status", {})
    if ifr.get("ggen_version") != "ggen 26.11.5":
        raise RubricFailure("0xE811", f"ifr_status.ggen_version={ifr.get('ggen_version')!r} != 'ggen 26.11.5'")
    ggen_bin = os.path.expanduser(ifr.get("ggen_bin", ""))
    if ggen_bin and os.path.isfile(ggen_bin) and os.access(ggen_bin, os.X_OK):
        ggen_ver = subprocess.check_output([ggen_bin, "--version"], text=True).strip().splitlines()[0]
        if ggen_ver != "ggen 26.11.5":
            raise RubricFailure("0xE811", f"ggen binary version mismatch: {ggen_ver!r}")

    return "0444 mode verified, [projection_seal] + v26.12.18 bounds + ggen 26.11.5 verified"


def check_r5_gap_and_wave_mapping() -> str:
    exec_order = tomllib.loads(EXPECTED_EXEC_ORDER_TOML.read_text(encoding="utf-8"))
    wave_ids = {w["id"] for w in exec_order.get("waves", [])}
    required_waves = {"W0", "W1", "W2", "W3", "W4", "HORIZON_2_QUARANTINED"}
    if not required_waves.issubset(wave_ids):
        raise RubricFailure("0xE811", f"Missing waves: {sorted(required_waves - wave_ids)}")

    gaps = exec_order.get("gaps", [])
    seen_ids: list[str] = []
    for g in gaps:
        gid = g["id"]
        seen_ids.append(gid)
        if g.get("assigned_wave") not in required_waves:
            raise RubricFailure("0xE811", f"{gid} assigned to unknown wave {g.get('assigned_wave')}")
    expected_gaps = [f"GAP-APPL-{i:02d}" for i in range(1, 15)]
    if sorted(seen_ids) != expected_gaps or len(seen_ids) != 14:
        raise RubricFailure("0xE811", f"Gap mapping mismatch: got {seen_ids}")
    return "14/14 GAP-APPL-01..14 mapped across W0..W4 + HORIZON_2_QUARANTINED"


def check_r6_crypto_and_digest_hygiene() -> str:
    checked = 0
    for path in (EXPECTED_BRIDGE_TTL, EXPECTED_MANIFEST_TOML, EXPECTED_EXEC_ORDER_TOML):
        txt = path.read_text(encoding="utf-8")
        if BANNED_CRYPTO_RE.search(txt):
            raise RubricFailure("0xE820", f"Banned crypto string found in {path.name}")
        if "99999.0.20." in txt:
            raise RubricFailure("0xE881", f"Test OID 99999.0.20.* found in {path.name}")
        if HEX128_RE.search(txt):
            # Allow sha512_hex field only in [wasm_wafer] when explicitly labeled sha512_hex
            for line in txt.splitlines():
                if HEX128_RE.search(line) and not line.strip().startswith("sha512_hex"):
                    raise RubricFailure("0xE882", f"Unlabeled hex-128 digest in {path.name}: {line}")
        for match in NI_SHA512_RE.finditer(txt):
            b64 = match.group(1)
            if len(b64) != 86:
                raise RubricFailure("0xE882", f"Non-86-char ni:///sha-512; in {path.name}: len={len(b64)}")
            checked += 1
    return f"0 banned crypto/OID hits, {checked} ni:///sha-512; URIs verified 86-char Base64url"


def check_r7_one_byte_drift_falsification() -> str:
    manifest = tomllib.loads(EXPECTED_MANIFEST_TOML.read_text(encoding="utf-8"))
    wasm_pin = manifest["projection_seal"]["wasm_artifact_sha512"]
    ttl_pin = manifest["projection_seal"]["source_graph_sha512"]

    mutated_wasm = bytearray(EXPECTED_WASM_PATH.read_bytes())
    mutated_wasm[0] ^= 0x01
    try:
        verify_ni_sha512_bytes(bytes(mutated_wasm), wasm_pin, "mutated_wasm")
        raise RubricFailure("0xE811", "Vacuous seal: 1-byte mutated WASM was NOT refused")
    except RubricFailure as exc:
        if exc.code != "0xE811":
            raise

    mutated_ttl = bytearray(EXPECTED_BRIDGE_TTL.read_bytes())
    mutated_ttl[-1] ^= 0x01
    try:
        verify_ni_sha512_bytes(bytes(mutated_ttl), ttl_pin, "mutated_ttl")
        raise RubricFailure("0xE811", "Vacuous seal: 1-byte mutated TTL was NOT refused")
    except RubricFailure as exc:
        if exc.code != "0xE811":
            raise

    return "1-byte WASM & TTL drift both refused with 0xE811 (non-vacuous, zero disk mutations)"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Stage 2 + W0 Rubric & [projection_seal] Validator (zero file mutations)."
    )
    parser.add_argument(
        "--actor",
        choices=VALID_ACTORS,
        default=None,
        help="Execution actor plane (overrides ACTOR_KIND; default: autonomous). "
        "Sat-Sun PT blackout (0xE550 REFUSAL_SYSTEM5_EXPLORE_HOLD_VIOLATION) applies only to actor=human.",
    )
    args = parser.parse_args(argv)
    try:
        actor = resolve_actor_kind(args.actor)
    except ValueError as exc:
        parser.error(str(exc))

    checks = [
        ("R1_TEMPORAL_VCS", lambda: check_r1_temporal_and_vcs(actor_kind=actor)),
        ("R2_WASM_WAFER", check_r2_wasm_wafer),
        ("R3_BRIDGE_ONTOLOGY", check_r3_bridge_ontology),
        ("R4_SEALED_MANIFESTS", check_r4_sealed_manifests),
        ("R5_GAP_WAVE_MAP", check_r5_gap_and_wave_mapping),
        ("R6_CRYPTO_HYGIENE", check_r6_crypto_and_digest_hygiene),
        ("R7_DRIFT_FALSIFY", check_r7_one_byte_drift_falsification),
    ]
    passed = 0
    for name, fn in checks:
        try:
            detail = fn()
            passed += 1
            print(f"PASS {name}: {detail}")
        except RubricFailure as exc:
            print(f"FAIL {name}: {exc}")
            return 1
        except Exception as exc:
            print(f"FAIL {name}: [UNEXPECTED] {exc}")
            return 1
    print(f"{passed}/{len(checks)} PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
