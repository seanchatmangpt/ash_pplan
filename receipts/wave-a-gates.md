# wave-a-gates

Standing: UNVERIFIED

Edited by reading only; no gate was run (coordinator owns execution).

- bin/zero-markup-gate: added tokens `<p `, `<a `, `<script`, `<svg`, `<img` (`<ul`, `<li`, `<table` already present); an existing scanned dir with zero files exits 2; selfcheck adds `<script` and `<svg` positives plus an empty-dir refusal case.
- ash_surface/bin/conform-falsify: removed unbacked `zero_interpolation=true`; final line reports `ast_court=PASS|NOT_RUN`; a court failure now exits 1 REFUSED.
- ash_surface/ARCHITECTURE.md line 229: stale `templates/heex` mention replaced.

UNVERIFIED: `bin/zero-markup-gate --selfcheck` exit code, `bin/conform-falsify` run. The `<a ` token may match existing lib code, which would flip the default gate to exit 1.
