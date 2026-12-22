# opencode-hybrid

Cross-platform installer for a hybrid OpenCode V2 setup: a trusted local
OpenAI-compatible model (e.g. Qwen4 on an LM Studio-style endpoint) for
workers, plus a separately authenticated primary model (e.g. Astra) for
orchestration. Everything ships as templates and one offline Python script;
the installer wires them into your OpenCode config directory. There is no
machine config file, no discovery and no network access at install time: you
supply the trusted local ID and the batch endpoint as flags, and the
installer never probes, never installs providers, dashboards or credentials.

## Requirements

- Python 3.10+ (stdlib only — no pip installs)
- OpenCode V2, installed and authenticated **separately** (this repo handles no
  credentials)
- Optional: a trusted local OpenAI-compatible endpoint you vouch for, passed
  with `--endpoint` — or a local provider already registered in your config
  whose `baseURL` the installer can read. The installer never installs the
  provider; whatever tooling registers it (native config or a sibling provider
  repo) is that repo's business.

## 1. Install

Preview, then apply:

```sh
./install.sh --dry-run    # macOS/Linux: show what would change
./install.sh --local basalt/qwen4-35b-a3b --endpoint http://127.0.0.1:1235/v1
./install.sh              # apply
```

```powershell
.\install.ps1 --dry-run   # Windows
.\install.ps1 --local basalt/qwen4-35b-a3b --endpoint http://127.0.0.1:1235/v1
```

Both wrappers honor the `PYTHON` env var if set (otherwise `install.sh` uses
`python3`; `install.ps1` tries `py -3`, then `python`).

Options:

| Flag | Meaning |
| --- | --- |
| `--dry-run` | Report planned changes only, write nothing — a preview does not even create the config directory |
| `--config-dir PATH` | Target config directory; a leading `~` is expanded. Default: `$XDG_CONFIG_HOME/opencode`, else `~/.config/opencode`. Must be outside the repository ("Keep live configuration outside the repository.") |
| `--primary provider/model[#variant]` | The orchestration model. Optional `#variant`; the top-level `model` entry gets the id without the variant |
| `--local provider/model` | The trusted local ID for the local agents — a bare id, no `#variant` (one here is rejected). No flag: the installed `local` agent's pin (a variant, if any, is stripped), else the unconfigured placeholder (below) |
| `--endpoint URL` | Plain HTTP(S) batch URL for the runner and the Qybrid doc; no userinfo, query, fragment, whitespace or shell/quoting metacharacters. Default: the local provider's existing `baseURL` in your config |
| `--replace-templates` | Replace shipped files including customizations; existing agent pins are kept unless `--primary`/`--local` are given |

Both `--local` and `--endpoint` are trust declarations: the installer checks
their shape only, never reachability, never a model catalog. On an existing
install, `--primary`/`--local`/`--endpoint` alone only affect files being
created or replaced; the installer warns: `Model and endpoint options apply to
new files only. Preview --replace-templates to reset shipped files.`

### Defaults the installer applies

Each managed config entry is added only when missing — an existing value
always wins:

- `opencode.json` is created with `$schema` when absent. An existing config
  must be strict JSON (a leading BOM is tolerated); an `opencode.jsonc` in
  the config dir is refused outright: `JSONC detected; merge manually or
  convert to strict JSON.`
- `default_agent: "hybrid"` and the top-level `model` (the primary without
  its `#variant`) are set with setdefault semantics.
- One permission rule is appended to `permissions` when absent:
  `{"action": "unsubscribe_*", "resource": "*", "effect": "deny"}`.
- **Primary resolution order:** `--primary` → the installed
  `agents/hybrid.md` `model:` line → the config's `model` →
  `openai/gpt-6.3-astra#medium` (the built-in fallback).
- **Local resolution order:** `--local` (bare id) → the installed
  `agents/local.md` `model:` line (a `#variant` is stripped) →
  `local/unconfigured`.
- **Endpoint resolution order:** `--endpoint` → `providers.<local provider>.settings.baseURL`
  in your config → empty. The local ID's provider half selects the lookup;
  its model half is the batch runner's model.
- **A missing local is intentionally unconfigured.** Without `--local` (or an
  existing pin), the installer prints
  `Local agents need a provider/model before use; configure their bindings separately.`
  and continues: the local agents carry the `local/unconfigured` placeholder
  (`#high` appended for worker/verifier), the batch model renders empty so the
  runner refuses real jobs on the missing model, and the assisted update
  review refuses until a real local binding is installed. Nothing is guessed
  or silently substituted —
  configure later with `--local`/`--endpoint` plus `--replace-templates`, or
  edit the agent bindings and provider config yourself.
- **No provider installation:** nothing ever writes `providers.*`. The
  provider block is native config you own; the installer only reads a
  `baseURL` from it. Register the provider however your provider tooling
  does, and pass `--endpoint` when there is no `baseURL` to read.
- **Templates:** every shipped file that is missing at the target is created
  with its tokens substituted: `@PRIMARY@`, `@LOCAL@`, `@WORKER@`/`@VERIFIER@`
  (the local ID with `#high`), `@ENDPOINT@` (trailing slash stripped),
  `@BATCH@` (the local model half), `@PYTHON@` (`python` on Windows,
  `python3` elsewhere) and `@RUNNER@` (the installing interpreter plus the
  runner path, quoted per platform). Files that already exist are preserved.

### Ownership and extension contract

- **Native config:** `opencode.json` is yours. The installer touches only
  `$schema` (on creation), `default_agent`, `model` and the `permissions`
  append above. The `instructions` list, the config's `agents` block, the
  `providers` block and every other key are preserved verbatim — even when
  the config is rewritten, only those managed entries change.
- **Instructions list:** never read or written by the installer. If it loads
  `QYBRID.md` or a setup file at startup, those files are still shipped
  templates and follow the template rules below.
- **Agents:** the shipped `agents/*.md` files are owned files — created when
  missing, preserved when present. Your own agent files and the config's
  `agents` block are never touched.
- **Providers:** never installed or written; only read for the endpoint
  default. A provider repo or dashboard repo handles its own tooling — this
  repo makes no CLI claims about them.
- **No dependencies:** no `machine.json`, no sibling checkouts, no tokens in
  the environment. A clone of this repo is the whole install; `templates/` is
  the source of truth for what ships.

### What lands where

```
<config dir>/
  opencode.json                      created or incrementally updated
  agents/                            hybrid, qybrid, expert, worker, verifier, scout,
                                     local, gmail, unsubscribe, hybrid-update
  commands/                          hybrid, qybrid, expert, local, batch, scout,
                                     review-hybrid
  skills/hybrid-orchestration/       SKILL.md, runner.py, tests/, examples/
  QYBRID.md                          Qybrid usage/privacy doc
  qybrid-setup.py                    Qybrid routing probe
<config dir's parent>/
  hybrid-backups/                    created only when existing files change
```

### Installer guarantees

- **Strict JSON only** — JSONC (comments/trailing commas) is refused, never
  silently parsed or rewritten.
- **Symlinks refused** — `opencode.json` and any template target that is a
  symlink (or whose path resolves elsewhere) stops the run:
  `Refusing symlink: <path>`.
- **Backups before replacing** — when at least one existing file changes, the
  previous contents are copied to `hybrid-backups/<random>/` next to the
  config directory. Backups may contain sensitive material, so keep that
  directory private (git-ignored). **Recovery is manual:** copy the backed-up
  files back yourself.
- **Atomic writes with a stale-plan guard** — every file is written through a
  temporary file and `os.replace`; every target is re-read and compared to the
  reviewed contents before backing up (`Target changed during review: <path>`)
  and again before writing (`Target changed during backup: <path>`). A
  symlinked `hybrid-backups/` directory is refused.
- **No deletions, ever.** Nothing is pruned; the config is rewritten only when
  a managed entry actually changes. A second run with nothing to do prints
  `Already up to date.` and writes nothing.

## 2. Updating

`update.py` never pulls automatically: review upstream changes and
fast-forward the checkout yourself, then run the updater with the same flags
as the installer:

```sh
git pull --ff-only
python3 update.py        # Windows: py -3 update.py
```

It stops early with `Already up to date.` when nothing changed. Otherwise it
starts the **no-tools** local `hybrid-update` agent via
`opencode --standalone run` — the agent must already be installed, in the
**default** config directory, and bound to a non-placeholder local model
(`Review requires an installed local hybrid-update agent in the default
directory.` otherwise) — and passes it a review prompt containing only the
`Create`/`Update`/`Replace` summary lines and target paths, never config
contents. After the agent's explanation, applying requires typing `yes`
explicitly; anything else aborts with no writes.

## 3. Migrating an existing install

The machine.json-era contract is gone: no `machine.json`, no offering or
discovery, no dashboard script, no `--refresh-loaded` / `--offering` /
`--no-dashboard` / `--allow-endpoint-change` / `--settings` flags. Migration
is just a run of the new installer against the existing config directory:

- **Agent pins carry over automatically** — the `hybrid` and `local` agent
  `model:` lines are the primary/local resolution chain, so a flagless run
  keeps what was live.
- **Old command files keep their inline pins** — machine.json-era commands may
  carry `model:` frontmatter lines that pin the model inline at command
  startup. The new templates ship no `model:` lines in commands (the agents
  carry the pins), and existing files are preserved by default, so those
  lines survive a flagless run and keep overriding the agents. To migrate
  them away, run with `--replace-templates` (backups are taken; agent pins
  are kept), or delete the lines by hand.
- **Old inline startup paragraphs survive** — machine.json-era `hybrid`/
  `qybrid` agent files may carry inline HybridEye startup paragraphs. The new
  templates ship none and a default reinstall preserves existing agent files,
  so they stay live. Before wiring external startup instructions (an
  `instructions` list entry), remove them — `--replace-templates` replaces the
  agents with the clean templates (pins kept, backups taken) — to avoid
  duplication.
- **Native config is yours either way** — the `instructions` list, the config's
  `agents` and `providers` blocks and custom keys survive with or without
  `--replace-templates` (which replaces shipped template files only).
- **Retire the machine files** — `machine.json`, `offering.json` and
  `service.json` are git-ignored local leftovers; nothing reads them anymore.
  Drop the retired flags from any aliases, scripts or wrappers that still pass
  them; an unknown flag fails with an argparse usage error.

### The `--replace-templates` risk

`--replace-templates` replaces **every** shipped file that exists at the
target — including your customizations to them:

- The pin-preservation exception covers **`agents/` only**: when replacing an
  existing agent file, its own `model:` line wins for its token unless the
  matching flag (`--primary` for `@PRIMARY@`, `--local` otherwise) is given;
  an agent file without a `model:` line stops the run
  (`Cannot preserve model in agents/<name>.md; specify the binding
  explicitly.`). The gmail guard text is retargeted with the preserved gmail
  agent pin (variant stripped).
- **Everything else is replaced wholesale**: commands (losing any old inline
  `model:` lines), `QYBRID.md`, `qybrid-setup.py`, `SKILL.md`, `runner.py`,
  the examples and the runner tests — all re-derived from the current tokens,
  even when the `instructions` list loads some of them at startup.
- **The runner endpoint is guarded**: replacing an existing `runner.py`
  without `--endpoint` checks its recorded `DEFAULT_ENDPOINT` — a previously
  non-empty endpoint that differs from the derived one stops the run
  (`Batch endpoint changed; explicitly supply the trusted --endpoint.`), and
  an unverifiable declaration stops it too (`Cannot verify the existing batch
  endpoint; supply --endpoint.`). A template upgrade must not silently
  redirect private batch data.
- Existing files that change are backed up first, so recovery is manual
  restore from `hybrid-backups/`.

The frozen-at-install tokens (the runner's endpoint/model, the probe's model
constants, the skill's runner command) are only re-derived when the file is
replaced: after changing the local model or endpoint, retarget with
`--replace-templates` plus the flags, not a flagless run — a flagless run on
an existing install preserves the old pins.

## 4. Roles

| Entry point | Agent | Model |
| --- | --- | --- |
| default, `/hybrid` | `hybrid` — cloud planner, local executors | `@PRIMARY@` |
| `/qybrid` | `qybrid` — local planner and strategic coordinator; delegation-first, consults the expert on hard decisions | `@LOCAL@` |
| `/expert`, `/scout` | `expert` — read-only advisor (read/glob/grep); `scout` — read-only local discovery | primary; local |
| `/local` | `local` — the local model directly, no delegation | `@LOCAL@` |
| `/batch` | `hybrid` + the hybrid-orchestration skill | local inference |
| `/review-hybrid` | `hybrid` — review without editing | primary |
| subagents | `worker` (local `#high`), `verifier` (local `#high`), `gmail`, `unsubscribe`, `hybrid-update` (no tools) | local |

`default_agent` stays `hybrid` — Qybrid is opt-in per session. The local model
is primary for `qybrid` and every worker; the primary model orchestrates,
verifies and advises.

## 5. The batch runner

`skills/hybrid-orchestration/runner.py` is a deterministic, resumable JSONL
batch runner for the installed endpoint:

- `DEFAULT_ENDPOINT` and `DEFAULT_MODEL` are frozen at install time; manifest
  `endpoint`/`model` overrides are rejected.
- Jobs are refused before any request while the recorded endpoint or model is
  empty (nothing trusted was configured — the unconfigured placeholder renders
  the batch model empty): `Configure a trusted local model and batch endpoint
  before running jobs.` `--dry-run` works regardless.
- Validation gates, one retry per invalid item with the error fed back,
  checkpoint/resume with a manifest+input fingerprint, `concurrency` up to 32,
  no cloud fallback. Transport errors abort the batch; they are not escalated.
- The primary model may read only `astra-report.json` — aggregate counts and
  opaque IDs, never raw inputs, accepted outputs or exception rows.

## Scope and privacy

- No credentials are stored by this repo; OpenCode auth, the local provider
  registration and any MCP servers are configured separately. The installer
  never installs, starts, stops, upgrades or probes a provider or a dashboard,
  and never calls the endpoint — it only records what you vouch for.
- The optional Gmail and unsubscribe agents assume separately configured
  Gmail and unsubscribe MCPs; nothing here bundles or provisions external
  services.
- In a Qybrid session the local agent decides what leaves the machine: the
  expert subagent is pinned to the primary model and sees only the
  consultation brief plus whatever files it reads itself and its own tool
  output — not the whole session. Keep private data out of the brief unless
  the consultation requires it.
- Local configs are private: generated `opencode.json*`, `hybrid-backups/`,
  `service.json` and any machine-era leftovers are git-ignored — never commit
  them and never echo their contents into logs, summaries, prompts or tests.
  Share through `templates/` only.

## Repository layout

```
hybrid.py                The offline installer — the single engine
install.sh / install.ps1 Thin wrappers around hybrid.py
update.py                Review-then-apply update flow via the local hybrid-update agent
test_hybrid.py           Offline installer tests
AGENTS.md                Repo-level maintainer contract for coding agents — never installed
templates/agents/        Agent definitions (hybrid, qybrid, expert, worker, verifier, scout,
                         local, gmail, unsubscribe, hybrid-update)
templates/commands/      Slash commands (hybrid, qybrid, expert, local, batch, scout, review-hybrid)
templates/QYBRID.md      Config-root Qybrid usage/privacy doc (installed as QYBRID.md)
templates/qybrid-setup.py  Config-root Qybrid routing probe (installed as qybrid-setup.py)
templates/skills/        hybrid-orchestration skill + runner
```
