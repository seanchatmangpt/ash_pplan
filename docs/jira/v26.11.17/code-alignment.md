# code-alignment — ash_pplan v26.11.17

Standing: PASS

## Identity
- Path: `/Users/sac/ash_pplan`
- Branch at generation: main
- HEAD: 69fd0bc123ad8bacdf3d8aac3215c7774803aed7
- Tracked files: 2042
- Tracked docs markdown: 152

## Build manifests (tracked at the commit above)
- `mix.exs`
- `ggen.toml`
- `.tool-versions`
- `AGENTS.md`
- `README.md`

## Top-level layout (tracked file counts)
- `.`: 13
- `.claude`: 5
- `.github`: 2
- `.sa2a`: 1
- `bench`: 119
- `bin`: 38
- `checkpoints`: 1
- `config`: 2
- `docker`: 2
- `docs`: 174
- `examples`: 2
- `lib`: 178
- `notes`: 34
- `ontology`: 8
- `planning`: 17
- `priv`: 635
- `receipts`: 181
- `scripts`: 7
- `test`: 583
- `vendor`: 40

## Prior doc waves
- `docs/jira/v26.11.12`
- `docs/jira/v26.11.15`
- `docs/jira/v26.11.16`

## Falsifiers
- Any tracked path above absent at HEAD, or a count differing from `git ls-files`.
- HEAD sha not equal to or an ancestor of the live HEAD.

## Acceptance
```bash
python3 ~/zcode-cli/scripts/docs_v261117.py validate /Users/sac/ash_pplan
```
Expected: exit 0 and `PASS`.

## See Also
- `~/zcode-cli/scripts/docs_v261117.py`
