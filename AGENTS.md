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
  Share through `machine.example.json`, `offering.example.json` and
  `templates/` only.

## Basalt context discovery — sync contract

There is no `basalt_contexts` key anymore: `hybrid.py` pops a legacy list
from `machine.json` (ignored, never substituted for discovery — remove it),
and `limits` keeps only `output`, the client-side budget. Every installer
run — `--dry-run` included, and `update.py` too — discovers the contexts and
verifies them live, failing closed: any mismatch stops the run with no
writes at all. The server side lives in the sibling repo
**corya14/bapepper** (github.com/corya14/bapepper).

- The offering is exactly `{"version": 1, "models": [{"id": "test",
  "contexts": [65536, 106496]}]}` (sample: `offering.example.json`): unique
  ids matching `[\w./:-]+` that never collide with a generated
  `<id>-<n // 1024>k` picker key, and distinct positive contexts in
  multiples of 1024. Sources, in order: `--offering FILE`, `offering_file`
  in `machine.json`, else the sibling client `../bapepper/bapepper list
  --json` (overridable with the trusted-script `bapepper` key), run as
  `sys.executable -I <script>` with stdin closed and a 15 s timeout.
- The bapepper client inherits `BAPEPPER_HOST` / `BAPEPPER_PORT` /
  `BAPEPPER_TOKEN` from the environment and performs an authenticated,
  read-only `GET /profiles`; `hybrid.py` never prints, stores or passes the
  token, and never calls `/load` / `/unload`. Upgraded servers add
  `offering` to the `profiles` + `loaded` reply; a legacy server fails
  `list --json` with a hint.
- `profiles.example.json` defines model entries: the pack filename in the
  outer `models/` folder (referenced as `../models/<filename>` from
  `basalt/`), the entry `alias`, and profiles whose settings merge over the
  entry `defaults`. Profile names on the wire are
  `"<model alias> / <profile alias>"`; the OpenAI-compatible API `model`
  field is the entry alias only.
- Keep the two repos compatible: the server derives the offering from the
  same catalog — per model alias, the distinct effective max-context sizes
  (a profile's `max-context`, else the entry default), ascending — and
  picker suffixes are derived from the size — `<context // 1024>k`, e.g.
  65536 → `-64k`, 106496 → `-104k`, 135168 → `-132k`, 262144 → `-256k` —
  **not** from profile aliases. Change one side only together with the
  other.
- The installer also reads the unauthenticated `GET <endpoint>/models`
  (endpoint + `/models`): exactly one row may match — an offered id with
  status `loaded`, equal to the optional `model` pin when set — the alias
  must appear once in the response, its `context_length` must be offered,
  and every offered context must exceed `limits.output`. `model` resolves
  to that alias and `batch_model` defaults to it.
- Picker entries are budget aliases only (`modelID` → base alias, shared
  `limits.output` as a client-side budget, 32768 recommended starting
  point); pinned agents keep the unsuffixed id, whose limits reflect the
  detected size only as of the last install. The Basalt server itself is
  never modified.

## Automatic refresh — sync contract

The bapepper client and `hybrid.py --refresh-loaded` are one contract;
change one side only together with the other.

- The upgraded server confirms `POST /load` with `message` plus structured
  `alias` and `context_length` taken from the chosen flattened entry — the
  client never parses text. The installer never deploys, starts, stops or
  upgrades the Basalt server; the box must already run the upgraded
  wrapper, or the client gets no confirmation and reports a partial
  failure instead of refreshing.
- Only `./bapepper load` refreshes, and only after a confirmed load: the
  client runs the trusted sibling as `sys.executable -I <hybrid-dir>/hybrid.py
  --refresh-loaded ALIAS CONTEXT` — no shell, closed stdin, inherited
  environment, one bounded 60 s attempt — but only when `<hybrid-dir>` has
  a `machine.json`; otherwise it prints a skip notice and exits 0.
  `<hybrid-dir>` defaults to the sibling `../opencode-hybrid`;
  `BAPEPPER_HYBRID_DIR` overrides it (empty or a missing directory is an
  error). `load --no-refresh` opts out entirely.
- `list`, `unload`, a cancelled menu pick and any failed load never
  refresh, and nothing ever reloads or unloads automatically. A failed
  refresh is a partial failure: the model stays loaded, the client exits
  non-zero and names the cause — fix it, then retry only the installer
  step (`hybrid.py --refresh-loaded ALIAS CONTEXT`). Other client machines
  re-run the installer; `/reload` in OpenCode if stale.
- `--refresh-loaded` semantics: the live-verified alias/context supersede
  the `model` / `batch_model` pins for that run only — `machine.json` is
  never rewritten — and the offering + live `/models` checks re-run and
  must still match the confirmation; the endpoint may not change
  (`--allow-endpoint-change` is refused with it). Existing agent/command
  `model:` lines and the batch runner's `DEFAULT_MODEL` are retargeted
  exactly once per file (an unexpected line count fails closed before any
  write, the Gmail guard text included); the current `default_agent` and
  top-level `model`, agent customizations, variants and paths are
  preserved; missing templates are created; nothing is deleted or pruned.

## Qybrid

Qybrid is the local-first mirror of the setup: `agents/qybrid.md` runs the local
model as primary and consults `agents/expert.md` — pinned to `primary`, the cloud
model — for difficult decisions. It ships from `templates/` like everything else;
`hybrid.py` carries no Qybrid-specific logic. Sync contract: `agents/qybrid.md` and
`commands/qybrid.md` carry `model: "@LOCAL@"` and follow the refresh retarget rule;
`agents/expert.md` and `commands/expert.md` carry `model: "@PRIMARY@"` and are
preserved across refreshes like `hybrid.md`. The expert is read-only and advisory;
`default_agent` stays `hybrid` — Qybrid is opt-in per session. `QYBRID.md` and
`qybrid-setup.py` ship as templates at the config root (usage doc + routing probe;
the probe derives the expert's expected model and variant from the `primary` pin).
Refresh preserves both — they sit outside the agents/commands retarget rule; a
profile switch needs a full installer run to refresh the probe's local constant.

## Tests

From the repo root (Windows: `py -3`):

```sh
python3 -m unittest test_hybrid
python3 -m unittest discover -s templates/skills/hybrid-orchestration/tests
```

Tests stay offline: mock the endpoint; never touch the real `machine.json`
or the user's OpenCode config.