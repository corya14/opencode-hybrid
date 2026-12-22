# AGENTS.md

Repo-level contract for coding agents and maintainers. This file is guidance
for working on this repository — it is **not** a template and is never
installed into an OpenCode config. `templates/` remains the source of truth
for what ships.

## Compatibility and privacy

- Python standard library only (3.10+); `hybrid.py` is the single engine and
  `install.sh` / `install.ps1` stay thin wrappers (the `PYTHON` env var wins;
  otherwise `python3` for sh, `py -3` then `python` for ps1).
- The installer is fully offline: no network, no subprocesses, no sibling
  checkouts, no `machine.json`, no discovery, no dashboard. `update.py` spawns
  `opencode` only for the review run. Provider registration and dashboards
  live in other repos and are never installed, started, stopped, upgraded or
  probed here — keep the docs free of specific CLI claims for them.
- Re-running is incremental and idempotent: strict JSON only (a leading BOM
  is tolerated), `opencode.jsonc` present is refused, symlinks are refused,
  unrelated keys preserved, backups before replacing existing files, atomic
  writes, a stale-plan guard re-reads every target before backing up and again
  before writing, a symlinked backup directory is refused, and a no-op plan
  writes nothing at all (`apply` is not even called).
- Local configs are private: generated `opencode.json*`, `hybrid-backups/`
  (a sibling of the config dir), `service.json` and machine-era leftovers
  (`machine.json`, `offering.json`) are git-ignored — never commit them and
  never echo their contents into logs, summaries, prompts or tests. The
  update review prompt carries only the `Create`/`Update`/`Replace` summary
  lines and paths, never config contents. Share through `templates/` only.

## Ownership contract

What `hybrid.py` owns versus what stays native:

- **Config entries** — `$schema` (creation only), `default_agent`,
  top-level `model` (the primary without its `#variant`) and one appended
  `unsubscribe_*` deny permission rule. All are setdefault/append-only:
  an existing value always wins, and the config is rewritten only when a
  managed entry actually changed. `permissions` must be an array
  (`Expected OpenCode V2 permissions to be an array.` otherwise).
- **Native config — never written:** the `instructions` list, the config's
  `agents` block, the `providers` block and every custom key. `test_extensions_survive`
  is the guard.
- **`agents/<name>.md`** — shipped and owned: created when missing, preserved
  when present. The user's own agent files and the config `agents` block are
  untouched.
- **Providers** — never installed or written. The only read is
  `providers.<local provider>.settings.baseURL` as the endpoint default.
- **Template files** — every `.md`/`.json`/`.jsonl`/`.py` under `templates/`
  (rglob, files only): created when missing, preserved when present, replaced
  only with `--replace-templates`. The token set is the contract:
  `@PRIMARY@`, `@LOCAL@`, `@WORKER@`/`@VERIFIER@` (local + `#high`),
  `@ENDPOINT@` (trailing slash stripped), `@BATCH@` (the local model half),
  `@PYTHON@`, `@RUNNER@` (the installing interpreter plus the runner path,
  quoted per platform), plus `@GUARD@` used internally for the gmail guard on
  the pin-preservation path. Every `@TOKEN@` in a template must be in that set.
- **Flags act on created/replaced files only.** `--local` on a fully existing
  install changes nothing on disk (the config `model` entry is setdefault and
  the agent files are preserved); any of `--primary`/`--local`/`--endpoint` on
  an existing target prints `Model and endpoint options apply to new files
  only. Preview --replace-templates to reset shipped files.`; retargeting pins
  needs `--replace-templates` plus the flags. The runner's
  `DEFAULT_ENDPOINT`/`DEFAULT_MODEL`, the probe's model constants and the
  skill's runner command are frozen at install time and only re-derived when
  their file is replaced.

## Binding resolution and validation

- **Primary:** `--primary` → `binding(target, "hybrid")` → config `model` →
  `openai/gpt-6.3-astra#medium`. A `#variant` is allowed; it reaches the
  `@PRIMARY@` agents (hybrid, expert) but is stripped for the config `model`.
- **Local:** `--local` (bare `provider/model` — a `#variant` here fails the
  fullmatch) → `binding(target, "local")` → `local/unconfigured`; only the
  fallback side strips a variant (`split("#")[0]` applies to the binding or
  placeholder, never to `--local`). `provider, batch = local.split("/", 1)`,
  and `local/unconfigured` renders `batch` empty: the provider half selects
  the `providers` lookup, the batch half becomes the runner's model. IDs must
  match `[\w.-]+/[\w./:-]+` (primary optionally with `#variant`).
- **Endpoint:** `--endpoint` → the provider's `baseURL` → empty. Validated as
  plain http/https with a hostname, no userinfo, no query/fragment and none of
  ``[\s"\\`$;{}]`` — the value is embedded verbatim in `runner.py`'s
  `DEFAULT_ENDPOINT` literal and in `QYBRID.md` text, so anything that could
  break a string literal or a sentence is refused
  (`Supply a plain HTTP(S) --endpoint for the batch runner.`).
- **`local/unconfigured` is intentional, not an error.** The installer prints
  `Local agents need a provider/model before use; configure their bindings
  separately.` and continues: local agents get the placeholder binding
  (`#high` for worker/verifier), the batch model renders empty so the runner's
  guard fires on the missing model (or endpoint), and the assisted review
  refuses (`model.startswith("local/unconfigured")`). Nothing is ever
  substituted or guessed — keep it that way when editing.
- `--config-dir` is expanded and resolved; a target inside the repo is refused
  (`Keep live configuration outside the repository.`). `read()` refuses
  symlinks and paths that resolve elsewhere.

## Pin preservation on `--replace-templates`

Only `agents/` files are protected, and only via their own pins: when an
existing agent file is replaced, its `model:` line wins for its token unless
the matching flag is given (`--primary` for `@PRIMARY@`, `--local` for
`@LOCAL@`/`@WORKER@`/`@VERIFIER@`); a missing line stops the run
(`Cannot preserve model in agents/<name>.md; specify the binding explicitly.`).
The gmail guard text (`not @LOCAL@,`) is retargeted with the preserved gmail
pin, variant stripped (`@GUARD@`). Replacing an existing `runner.py` without
`--endpoint` also guards the recorded endpoint: its single `DEFAULT_ENDPOINT`
declaration must be verifiable (`Cannot verify the existing batch endpoint;
supply --endpoint.`), and a previously non-empty endpoint that differs from
the derived one stops the run (`Batch endpoint changed; explicitly supply the
trusted --endpoint.`) — a template upgrade must not silently redirect private
batch data. Everything else — commands, `QYBRID.md`, `qybrid-setup.py`,
`SKILL.md`, `runner.py`, examples, tests — is replaced wholesale.
Machine.json-era command files may carry inline `model:` frontmatter lines
(the old contract); the new templates ship none, and they survive a flagless
run until replaced or removed by hand.

## Migration (machine.json era → offline)

- `machine.json`, `offering.json`, `service.json`, the bapepper client, the
  dashboard script and the retired flags (`--offering`, `--refresh-loaded`,
  `--no-dashboard`, `--allow-endpoint-change`, `--settings`) are no longer
  read; anything still passing them fails with an argparse usage error.
- The `hybrid`/`local` agent pins migrate automatically through the resolution
  chains — a flagless run keeps what was live.
- Machine.json-era `agents/hybrid.md`/`agents/qybrid.md` may carry inline
  HybridEye startup paragraphs; they survive a default reinstall (existing
  files are preserved) and leave via `--replace-templates` (pins kept) or a
  manual edit. Remove them before the `instructions` list loads external
  startup instructions, or the guidance duplicates.
- The config's `default_agent`, `model`, `permissions`, the `instructions`
  list and the `agents`/`providers` blocks are native: preserved with or
  without `--replace-templates`.

## Update flow (`update.py`)

- `main(assist=True)`: same flags as the installer. Requires the **default**
  config dir (XDG-resolved) and an installed `hybrid-update` agent bound to a
  non-placeholder local model, else
  `Review requires an installed local hybrid-update agent in the default directory.`
- Review: `opencode --standalone run --agent hybrid-update --model <binding>`
  with the summary prompt, run in a temporary cwd, stdin `DEVNULL`, 300 s
  timeout, `check=True`. The prompt carries only the summary lines — no
  contents, no line counts.
- Consent: `input("Apply these changes? Type yes: ")` must be exactly `yes`
  (stripped); anything else, including EOF, aborts with no writes.

## Qybrid

Qybrid is the local-first mirror: `agents/qybrid.md` runs the local model as
primary planner and consults `agents/expert.md` — pinned to the primary — for
difficult decisions. It ships from `templates/` like everything else;
`hybrid.py` carries no Qybrid-specific logic. Sync contract:

- Pins: `agents/qybrid.md` (with `local`, `scout`, `gmail`, `unsubscribe`,
  `hybrid-update`) carry `model: "@LOCAL@"`; `agents/hybrid.md` and
  `agents/expert.md` carry `model: "@PRIMARY@"`; worker/verifier carry
  `@WORKER@`/`@VERIFIER@`. Commands carry **no** `model:` lines — only
  `agent:` and `subagent:` frontmatter; do not add them back.
- `default_agent` stays `hybrid` — Qybrid is opt-in per session. The expert is
  read-only and advisory; the local primary owns decisions and verification.
- `QYBRID.md` and `qybrid-setup.py` ship at the config root. Their
  `@PRIMARY@`/`@LOCAL@`/`@ENDPOINT@` constants are frozen at install time and
  preserved like every other shipped file — refreshing them after a model or
  endpoint change needs `--replace-templates`. The probe checks the credential
  method, the agent registrations and the model catalog (an unconfigured
  `local/unconfigured` binding fails the catalog check by design), then probes
  both routes in a dedicated workspace; the expert's expected variant derives
  from the primary pin's variant (or default). `QYBRID.md`'s "Finish setup"
  text explains the optional endpoint and the unconfigured case.

## The runner contract

`runner.py` pins `DEFAULT_ENDPOINT`/`DEFAULT_MODEL` at install time and
rejects manifest `endpoint`/`model` overrides. The pre-flight guard fires when
the recorded endpoint or model is empty — the unconfigured placeholder renders
the batch model empty (`Configure a trusted local model and batch endpoint
before running jobs.`); `--dry-run` is exempt. Checkpoint fingerprints
cover manifest+input; the primary-facing report is `astra-report.json` only —
aggregate counts and opaque IDs, never raw data. Keep it that way when editing:
the report file must stay the only artifact the primary model reads.

## Tests

From the repo root (Windows: `py -3`):

```sh
python3 -m unittest test_hybrid
python3 -m unittest discover -s templates/skills/hybrid-orchestration/tests
```

Tests stay offline: patch `sys.argv`/`print`/`subprocess.run`/`input`, use
temporary config dirs, never touch the real `opencode.json`, the real config
dir or a real endpoint.
