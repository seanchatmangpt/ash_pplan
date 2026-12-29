# CHRONON-FIBO-RFC-0001: Discrete Temporal Governance, Bitmask Schedules, and Statutory Clocks

- **Status:** Standards Track (`v1.0.0`, 2026-12-16; audited current for `v26.12.18` on 2026-12-18, normative body preserved)
- **Constitutional Anchor:** `GENESIS.ttl` (`urn:oid:1.3.6.1.4.1.0.20.0`)
- **Digest Canon:** `ni:///sha-512;od6LOOvr_0tYyu95IBo04FmFiiq1_GfHoDwHCjROzhZ7nXktIGHeiMjqbpKMYri5UudFMmPuncOqowviHjGDUw`
- **IPR Posture:** BCP 79 (RFC 8179) royalty-free, non-assert open specification.

## 1. Scope and Normative Conventions

The key words `MUST`, `MUST NOT`, `SHALL`, `SHALL NOT`, and `MAY` follow BCP 14 (RFC 2119 and RFC 8174).

This specification defines a language-neutral wire contract for discrete temporal scheduling, statutory filing clocks, and financial business-day rolls.

Every admitted transition SHALL anchor to SHA-512-pinned public standards with `DCAT = false`, zero blank nodes (`0xE880`), and zero private HTTP IRIs (`0xE881`).

## 2. Bitmask Schedule Wire Layouts (`0xE887`, `0xE88B`, `0xE88F`)

Implementations MUST NOT accept 16-byte lossy bitmask descriptors. Any 16-byte schedule frame SHALL fail closed with `0xE887`.

```cddl
cron-mask-5 = {
  minutes: uint .size 8,      ; bits 0..59
  hours: uint .size 4,        ; bits 0..23
  dom: uint .size 4,          ; bits 1..31
  months: uint .size 2,       ; bits 1..12
  dow: uint .size 1,          ; bits 0..6
  dom_dow_op: 1..2,           ; 1 = UNION, 2 = INTERSECT (0 => 0xE887)
  dst_policy: 1..4,           ; explicit gap/fold policy (0 => 0xE888/0xE889)
  flags: uint .size 1,        ; RSCALE / SKIP flags
  reserved: 0,                ; 2 bytes, MUST equal 0
} ; total binary layout = 24 bytes

cron-mask-6 = {
  seconds: uint .size 8,      ; bits 0..59 (bit 60 refused >= 2027-05-20: 0xE88B)
  minutes: uint .size 8,
  hours: uint .size 4,
  dom: uint .size 4,
  months: uint .size 2,
  dow: uint .size 1,
  dom_dow_op: 1..2,
  dst_policy: 1..4,
  flags: uint .size 1,
  reserved: 0,
} ; total binary layout = 32 bytes (2 per 64-byte cache line)
```

1. Validate that `CronMask5` equals 24 bytes and `CronMask6` equals 32 bytes.
2. Refuse impossible calendar masks, `SKIP` without `RSCALE`, and undeclared `dom_dow_op` with `0xE887`.
3. Refuse second `:60` leap-second predictions on or after `2027-05-20T00:00:00Z` with `0xE88B`.
4. Bound every recurrence search to `K_max = 400` years and refuse exhaustion with `0xE88F`.

## 3. Pinned Timezone Snapshots and DST Torture Laws (`0xE886`, `0xE888`–`0xE88A`)

Every timezone lookup SHALL read an offline RFC 9636 binary TZif snapshot verified by an 86-character Base64url `ni:///sha-512;` digest.

1. Refuse drifted or unpinned TZif digests with `0xE88A`.
2. Refuse critical RFC 9557 IXDTF annotation mismatches with `0xE886`.
3. Refuse non-existent spring-forward local times without an explicit gap policy with `0xE888`.
4. Refuse repeated fall-back local times without an explicit fold policy with `0xE889`.

## 4. Three-Valued Kappa Gate and Biological Oversight (`0xE884`, `0xE892`)

Every temporal transition passes the blocking three-valued Kappa Gate returning `ADMIT`, `REFUSE`, or `PARTIAL`.

`ADMIT` requires all seven admissibility bits (`0x7F`) and at most eight ground N-Quad triples (`CONSTRUCT8`).

Silent coercion of `PARTIAL` or a delta larger than eight triples SHALL fail closed with `0xE892`.

Execution-time human oversight SHALL verify active ODRL 2.2 delegation, circadian sleep intervals, meal blackouts, and two-hour cognitive decision caps (`0xE884`).

Behavioral profiling attributes are forbidden under EU AI Act Article 6(3).

## 5. Statutory Clocks and Financial Business-Day Conventions (`0xE883`, `0xE893`, `0xE550`)

Statutory evaluators SHALL use exact integer arithmetic and pinned business-center calendars.

1. Apply United States Title 26 rules for IRC 7503, 7502, Tax Court Rule 22, 83(b), 1362, 170(f)(8), and P.L. 119-21.
2. Enforce EU CRA Article 14 cascades (`24h`, `72h`, `14d`, `1m`) including legacy products.
3. Enforce EU AI Act Article 73 deadlines (`2d`, `10d`, `15d`) and the Article 73(6) preserve-before-change lock (`0xE883`).
4. Separate FIBO and ACTUS `Shift/Calculate` (`SC`) from `Calculate/Shift` (`CS`) conventions (`0xE893`).
5. Enforce Pacific weekend quiet windows on System-5 exploration (`0xE550`).

## 6. Disjoint Refusal Code Table (`0xE201`–`0xE898`)

The authoritative refusal registry is `/Users/sac/sjira/rules/graphlaw/refusal_registry.toml`. Codes `0xE546` (lines 554–558) and `0xE547` (lines 560–564) are `reserved_no_emit` (`UNREGISTERED`). Do not emit `0xE546` or `0xE547`. Use active code `0xE201` (`ERR_DFLSS_LEASE_EXPIRED_OR_REPLAYED`, `S086`, lines 1799–1804) for stale or replayed fencing leases.

| Code | Condition |
| --- | --- |
| `0xE201` | Expired, stale, or replayed fencing lease epoch or nonce (`ERR_DFLSS_LEASE_EXPIRED_OR_REPLAYED`, `S086`) |
| `0xE547` | `reserved_no_emit` (`UNREGISTERED`, lines 560–564). Do not emit for a vector-clock or HLC causality order break. |
| `0xE550` | Pacific weekend blackout hold |
| `0xE592` | Forbidden software-agent fund custody |
| `0xE593` | Floating-point drift or unbalanced minor-unit ledger |
| `0xE594` | Missing statutory charitable substantiation |
| `0xE811` | Projection seal drift on read-only TOML manifest |
| `0xE812` | Unsatisfied formal IFR precondition |
| `0xE820`–`0xE824` | Banned cryptographic primitive or mutually exclusive profile violation |
| `0xE880`–`0xE882` | Blank node, private HTTP IRI, or non-canonical SHA-512 digest |
| `0xE883`–`0xE88F` | Statutory, Article 14, IXDTF, bitmask, DST, TZif, UTC, MITL, TFD, stratification, or horizon violation |
| `0xE892`–`0xE895` | Kappa Gate overflow, FIBO/ACTUS drift, OCEL round-trip mismatch, or burst-passivity / ambient-clock violation |

<!-- v26.12.18 audit: 2026-12-18 -->
