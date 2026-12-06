# ash-6

Standing: UNVERIFIED

Files changed: lib/ash_pplan/vsm/viable_system.ex (states, initial :dark_nominal, 6 transitions/actions:
attenuate, quarantine, settle, recover, light_t0, darken; authority_ceiling :do kept).
Verified by reading only; no compile/test run. Old actions raise_algedonic/restore removed; tests
referencing them may break. Ontology also lists extra transitions (attenuating>t0_lit,
quarantined_dark>t0_lit) not in contract. NEEDS ash.codegen (state attribute values).
