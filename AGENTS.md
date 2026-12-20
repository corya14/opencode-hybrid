# AGENTS.md

Repo-level contract for coding agents and maintainers. This file is guidance
for working on this repository — it is **not** a template and is never
installed into an OpenCode config. `templates/` remains the source of truth
for what ships.

## Compatibility and privacy

- Python standard library only (3.10+); `hybrid.py` is the single engine and
  `install.sh` / `install.ps1` stay thin wrappers.
- Re-running the installer on an existing install stays an incremental
  merge: strict JSON only, unrelated keys preserved, nothing deleted,
  backups before replacing, and no writes when a check fails.
- Local configs are private: `machine.json`, generated `opencode.json*`,
  `service.json` and `hybrid-backups/` are git-ignored — never commit them
  and never echo their contents into logs, summaries, prompts or tests.
  Share through `machine.example.json` and `templates/` only.

## Basalt context sizes — sync contract

`basalt_contexts` in `machine.json` (`[]` = off) enables the multi-context
picker; validation requires unique multiples of 1024 greater than
`limits.output`. The server side lives in the sibling repo
**corya14/bapepper** (github.com/corya14/bapepper):

- `profiles.example.json` defines model entries: the pack filename in the
  outer `models/` folder (referenced as `../models/<filename>` from
  `basalt/`), the entry `alias`, and profiles whose settings merge over the
  entry `defaults`. Profile names on the wire are
  `"<model alias> / <profile alias>"`; the OpenAI-compatible API `model`
  field is the entry alias only.
- Keep the two repos compatible: `basalt_contexts` lists the distinct
  effective max-context sizes (a profile's `max-context`, else the entry
  default), and picker suffixes are derived from the size —
  `<context // 1024>k`, e.g. 65536 → `-64k`, 106496 → `-104k`, 135168 →
  `-132k`, 262144 → `-256k` — **not** from profile aliases. Change one
  side only together with the other.
- The installer only reads the unauthenticated `GET <endpoint>/models`
  (endpoint + `/models`) to verify the exact alias is loaded with a
  supported `context_length`; it never calls the token-protected bapepper
  controls (`/profiles`, `/load`, `/unload`) and never needs a token.
- Picker entries are budget aliases only (`modelID` → base alias, shared
  `limits.output` as a client-side budget, 32768 recommended starting
  point); pinned agents keep the unsuffixed id, whose limits reflect the
  detected size only as of the last install. The Basalt server itself is
  never modified.

## Tests

From the repo root (Windows: `py -3`):

```sh
python3 -m unittest test_hybrid
python3 -m unittest discover -s templates/skills/hybrid-orchestration/tests
```

Tests stay offline: mock the endpoint; never touch the real `machine.json`
or the user's OpenCode config.