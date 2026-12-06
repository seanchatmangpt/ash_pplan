# Lane B VSM ontology and pack receipt

Standing: UNVERIFIED

- Written: ontology/vsm.ttl, ontology/genesis.ttl (real paths).
- priv/ggen/vsm-pack denied (EACCES stat on priv/ggen); pack staged at
  /Users/sac/ash_pplan/ggen-staging/vsm-pack/ (pack.toml, ontology.ttl overlay, shapes/, gates/,
  queries/, templates/, ggen.toml.fragment).
- Query vars: attrs {module, table, attr_name, attr_type, ord}; steps {module, ord}.
- Gates via [law].gates (ASK/SELECT), not [law].shapes (refused at sync.rs:1003).
- Open: copy vsm.ttl/genesis.ttl into pack ontology/ (byte-equal, provenance header), register
  overlay sha256 in bin/conform, move staging to priv/ggen. Templates write under
  lib/ash_pplan/vsm/generated/ (disjoint from Lane A). Nothing run; no ggen/conform.
