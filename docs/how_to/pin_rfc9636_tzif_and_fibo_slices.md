# How-To: Pin RFC 9636 TZif Snapshots and FIBO Business-Center Slices

This guide pins offline timezone files and financial business-center holiday calendars under `CHRONON-FIBO-RFC-0001`.

## Procedure

1. Copy the target RFC 9636 binary TZif v2 or v3 files into `priv/tzif/`.
2. Compute the canonical 86-character unpadded Base64url `ni:///sha-512;` digest for each file.
3. Record the bundle digest in `priv/ontology/time.ttl` and `CHRONON_SAGA_BUNDLE.ttl`.
4. Project `ontology_pins.toml`, `chronon_dispatch.toml`, and `test_policy.toml` without manual edits (`0xE811`).
5. Run the 10,000,000-vector cross-DST parity court to prove bit-exact agreement across runtimes (`0xE88A`).

<!-- v26.12.18 audit: 2026-12-18 -->
