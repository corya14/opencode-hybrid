# opencode-hybrid

Cross-platform installer for a hybrid OpenCode V2 setup: a trusted local
OpenAI-compatible model (e.g. Qwen4 via LM Studio-style endpoint) for
workers, plus a separately authenticated primary model (e.g. Astra) for
orchestration. Everything ships as templates and one Python script; the
installer wires them into your OpenCode config directory.

## Requirements

- Python 3.10+ (stdlib only — no pip installs)
- Git
- OpenCode V2, installed and authenticated **separately** (this repo does not
  handle credentials)
- A trusted local OpenAI-compatible endpoint reachable at the URL you put in
  `machine.json`
- Model discovery (every run, previews included): a version 1 offering JSON
  from the sibling **bapepper** checkout — its client inherits
  `BAPEPPER_HOST` / `BAPEPPER_PORT` / `BAPEPPER_TOKEN` from your environment
  — or a saved file via `offering_file` / `--offering`; see section 4
- Optional, for the automatic refresh after `./bapepper load` (section 5):
  an **upgraded bapepper wrapper** running on the Basalt box — this repo
  never deploys or upgrades the server itself — and the two checkouts as
  siblings (or `BAPEPPER_HYBRID_DIR` overriding the default sibling path)

## 1. Configure

Copy the example machine config and edit it. `machine.json` is git-ignored;
never commit it or any backups.

```sh
cp machine.example.json machine.json   # macOS/Linux
```

```powershell
Copy-Item machine.example.json machine.json   # Windows
```

**Existing users:** if this setup (or a compatible one) is already installed,
edit `machine.json` so it matches what is live — the `endpoint` your local
server actually serves, the optional `model` pin, the optional
`dashboard_script` you use, and the `worker_variant` / `verifier_variant`
variants you want. A legacy `basalt_contexts` list is ignored — remove it:
context sizes are now discovered from the bapepper offering (section 4), and
`limits` reads only `output`. After migrating, set `model` and `batch_model`
to empty strings once: normal install and update runs then auto-select the
single loaded offered model (section 4), so a later profile switch never
needs a `machine.json` edit. Then preview with `--dry-run` and apply with the
normal installer; it merges incrementally and never demands a fresh install
(see next section).

Keys in `machine.example.json`:

| Key | Meaning |
| --- | --- |
| `endpoint` | Base URL of your local OpenAI-compatible server, e.g. `http://127.0.0.1:1235/v1` |
| `provider` | Provider id used for the local endpoint (e.g. `basalt`) |
| `model` | Optional pin: the exact inference alias that must be loaded on the Basalt box; empty auto-selects the single loaded offered model — see section 4 |
| `batch_model` | Short alias used only by the batch runner (default model in `runner.py`); empty defaults to the selected model alias |
| `primary` | Your primary model string (e.g. `openai/gpt-6.3-astra#medium`) |
| `worker_variant`, `verifier_variant` | Reasoning-effort variants; an **empty string means default** |
| `limits` | `{output: N}` — the client-side output budget for the local model; optional `context`/`input` keys are ignored, sizes are discovered — see section 4 |
| `offering_file` | Optional path to a saved version 1 offering JSON, used instead of the bapepper client — see section 4 |
| `bapepper` | Optional path to a trusted `bapepper` client script; empty = the sibling `../bapepper/bapepper` |
| `config_dir` | OpenCode config dir; empty = default (see below) |
| `opencode` | `opencode` executable name/path |
| `dashboard_script` | Optional path to an external HybridEye `ensure.py`; empty disables it |
| `dashboard_url` | Optional URL the dashboard script serves |

Default config dir: `$XDG_CONFIG_HOME/opencode`, falling back to
`~/.config/opencode`.

## 2. Install

Preview, then apply. Re-running the installer on an existing install is an
incremental merge — it does not uninstall or reset anything:

```sh
./install.sh --dry-run    # macOS/Linux: show what would change
./install.sh              # apply
```

```powershell
.\install.ps1 --dry-run   # Windows
.\install.ps1             # apply
```

Options:

- `--dry-run` — report planned changes only, write nothing
- `--settings PATH` — target a specific settings file
- `--config-dir PATH` — target a specific OpenCode config directory
- `--offering PATH` — read the version 1 offering JSON from PATH instead of
  running the bapepper client (overrides `offering_file`); see section 4
- `--no-dashboard` — skip HybridEye for that run: the dashboard is treated
  as disabled and `machine.json` stays unchanged. Per-run only — for a
  persistent headless install (e.g. Ubuntu) leave `dashboard_script` empty
  instead, the `machine.example.json` default. `update.py` accepts it too.
- `--refresh-loaded ALIAS CONTEXT` — adopt the profile bapepper just
  confirmed into the existing install: the live-verified alias/context
  supersede the `model` pins for this run and the local bindings are
  retargeted in place (section 5). `./bapepper load` runs this
  automatically after a confirmed load; the flag refuses
  `--allow-endpoint-change`
- `--allow-endpoint-change` — required to **apply** when the already-installed
  provider's `baseURL` differs from `endpoint` in `machine.json` (compared
  ignoring trailing slashes). `--dry-run` never requires it, so preview first.
  `update.py` cannot override this guard: when the endpoint changed, review
  the difference and run the installer with this flag yourself.

Both wrappers honor the `PYTHON` env var if set (otherwise they pick
`python3` / `py -3` / `python`).

Installer guarantees:

- **Strict JSON only** — JSONC (comments/trailing commas) is refused, never
  silently parsed or rewritten.
- Unrelated JSON keys are preserved: `merge()` in `hybrid.py` defines the
  managed settings entries, and only those entries plus files matching the
  bundled templates are overwritten.
- Existing files that change are backed up to a sibling
  `hybrid-backups/<timestamp>/` directory. Backups copy previous settings
  verbatim and may contain sensitive material, so keep that directory
  private (it is git-ignored). **Recovery is manual:** copy the backed-up
  files back over the installed ones yourself.
- No files are ever deleted.

## 3. Updating

`update.py` never pulls automatically: review upstream changes and
fast-forward the repo yourself, then run the updater:

```sh
git pull --ff-only
python3 update.py        # Windows: py -3 update.py
```

`update.py` stops early with "Already up to date." when nothing changed.
Otherwise it starts the **no-tools** local `hybrid-update` agent via
`opencode run` — the agent must already be installed by the installer — and
asks for explicit confirmation before anything is applied. The agent prompt
supplies only file names, line-change counts and target model IDs, never
config contents. The updater re-runs the same discovery and live checks
first, then refuses when the installed provider's endpoint differs from
`machine.json`, or when the live-resolved local model is missing from the
installed provider or is not the model pinned by the installed
`hybrid-update` agent — e.g. after a profile switch whose auto-refresh was
skipped or failed (section 5); run the installer (or the refresh retry)
first to bring the install back in line. It can never override the
`--allow-endpoint-change` guard: review that difference and run the
installer with the flag yourself. The agent review flow only works with
the **default** config dir.

## 4. Basalt context sizes

A Basalt/bapepper box loads one context size at a time. There is no opt-in
list anymore: every installer run — `--dry-run` included, and the
`update.py` flow too — discovers the context sizes, checks them against the
live server, and fails closed: any mismatch stops the run with no writes at
all. A legacy `basalt_contexts` key in `machine.json` is ignored; remove it.

### The offering

Discovery consumes a version 1 JSON offering — the exact schema, a copy of
which ships as [`offering.example.json`](offering.example.json) (save your own as `offering.json`;
that name is git-ignored):

```json
{"version": 1, "models": [{"id": "test", "contexts": [65536, 106496]}]}
```

- `version` must be the integer `1` and `models` a nonempty array; each
  entry is exactly `id` (unique, matching `[\w./:-]+`, never colliding with
  a generated picker key `<id>-<n // 1024>k`) and `contexts` (distinct
  positive multiples of 1024).
- Source, in order: `--offering PATH` on the command line, `offering_file`
  in `machine.json`, otherwise the sibling bapepper checkout
  (`../bapepper/bapepper`, overridable with the trusted-script `bapepper`
  key) is run as `list --json` under the same Python interpreter. That
  client performs an authenticated, read-only `GET /profiles` against the
  bapepper controls port and inherits `BAPEPPER_HOST`, `BAPEPPER_PORT` and
  `BAPEPPER_TOKEN` from your environment — export the token before running
  the installer. It prints only the offering JSON: the token is never
  echoed, stored or passed on, and `/load` / `/unload` are never called.
- A malformed offering, an unreachable server, or a legacy server without
  `offering` support stops the run with no writes at all. Use `--offering
  PATH` with a saved file when the controls port or the token is not
  available.

### Live check against the inference endpoint

With the offering in hand, every run also reads the unauthenticated
`GET <endpoint>/models` (usually `http://<host>:1235/v1/models`) — the
Basalt inference API, not the controls port:

- exactly one row may match: an offered `id` with status `loaded`, equal to
  `model` when you set that optional pin; the chosen alias must appear only
  once in the response;
- its `context_length` must be one of the offered contexts, and every
  offered context must exceed `limits.output` (the output cap);
- any mismatch stops the run with no writes at all.

Then:

- resolves `model` to the matched alias (an empty pin is filled in) and
  defaults `batch_model` to it when empty;
- sets the unsuffixed base model's `limit.context`/`limit.input` to the
  detected size — pinned agents use that id, so they reflect the size
  only as of the last install;
- adds a picker id per offered context, `<model>-<context // 1024>k` (e.g.
  `-64k`, `-104k`), same provider and endpoint, with `modelID` pinned to
  the base alias;
- shares your `limits.output` across all entries — 32768 is a recommended
  starting point; it is only a client-side budget, so Basalt answer-room
  stays automatic and the server is never changed.

**The picker does not switch the backend** — it only sets the assumed
budget; the server keeps serving the loaded profile.

### Switching context sizes

Nothing to edit client-side — keep the LAN `endpoint` in `machine.json` as
it is. Then, only if needed, switch profiles on the Basalt box from the
separate bapepper clone:

```sh
./bapepper list      # available "<alias> / <profile>" names
./bapepper unload    # required before loading another profile
./bapepper load      # pick the profile with the target context
```

The client machine that ran `./bapepper load` refreshes this checkout
automatically — see section 5. Every **other** client machine is not
touched: re-run the installer on each after a switch
(`.\install.ps1` on Windows); `/reload` in OpenCode if needed — no
restart:

```sh
./install.sh --dry-run
./install.sh
```

## 5. Automatic refresh after `./bapepper load`

An upgraded bapepper server confirms `POST /load` with its `message` plus
the structured `alias` and `context_length` it actually loaded. The
`./bapepper` client uses that confirmation to keep this checkout aligned
without a manual installer run — but only the client that performed the
load ever triggers it:

- After a confirmed `./bapepper load`, the client runs the trusted sibling
  installer as `<same python> -I <hybrid checkout>/hybrid.py
  --refresh-loaded ALIAS CONTEXT` — no shell, stdin closed, 60 s timeout —
  but only when that checkout has a `machine.json`; without one the
  refresh is skipped with a notice and the load still stands. The sibling
  defaults to `../opencode-hybrid` next to the bapepper checkout;
  `BAPEPPER_HYBRID_DIR` overrides the path.
- `./bapepper load --no-refresh` opts out entirely (load only).
- `list`, `unload`, a cancelled menu pick (`q`) and any failed load never
  refresh. Nothing ever reloads or unloads automatically.

A failed refresh is a **partial failure**: the model stays loaded, the
client exits non-zero and names the cause. Fix the cause (wrong
`BAPEPPER_HYBRID_DIR`, unreachable endpoint, …), then retry just the
installer step from the hybrid checkout — no reload needed:

```sh
python3 hybrid.py --refresh-loaded ALIAS CONTEXT   # Windows: py -3
```

Other client machines are not touched: re-run the installer on each of
them (`.\install.ps1` on Windows) and `/reload` in OpenCode if a session
still shows the old model — no restart.

What the refresh changes (and never changes):

- The live-verified alias and context supersede the `model` /
  `batch_model` pins in `machine.json` **for that run only** — private
  settings are never rewritten. The same discovery and live checks of
  section 4 run first: if the loaded model or context changed since
  bapepper confirmed it, the refresh stops with no writes at all, and it
  can never change the inference endpoint (`--allow-endpoint-change` is
  refused with it).
- Old local pins are cleared once: the `model:` frontmatter line in the
  installed agents/commands and `DEFAULT_MODEL` in the batch runner are
  retargeted to the new alias, exactly one line per file — a file that
  does not contain exactly the expected single line is refused, not
  guessed (the Gmail model guard text is retargeted with it).
- Everything else is preserved: your current `default_agent` and
  top-level `model` (primary), agent customizations (including `#variant`
  suffixes and trailing notes), configured paths and reasoning-effort
  variants; missing template files are created, and nothing is deleted or
  pruned — previous model entries stay. The section 2 guarantees (strict
  JSON, backups before replacing, no writes when a check fails) apply
  unchanged.

The installer never deploys anything to the Basalt box: it never starts,
stops, upgrades or restarts the server. The refresh needs the box to
already run the **upgraded bapepper wrapper** — the structured
`alias` / `context_length` load confirmation is what makes the refresh
possible; a legacy server cannot confirm a load, so the client reports
the partial failure instead of refreshing.

## 6. Qybrid — the local-first mirror

The same templates ship a second primary agent, `qybrid`: the local model is a planner
and strategic coordinator, not an executor — it decomposes, briefs, routes, integrates
and verifies, delegating to the same scout/worker/verifier subagents and consulting a
new `expert` subagent for difficult decisions instead of running everything through the
primary cloud model. The stance is delegation-first: multi-step work always goes to a
subagent, inline work only for a single trivial step, and bulk material — file dumps,
logs, diffs, search results — is summarized by subagents so the local context window
stays available for planning. `/qybrid <task>` and `/expert <question>` are the entry
points; `default_agent` is untouched — Qybrid is opt-in per session.

- `agents/qybrid.md` and `commands/qybrid.md` pin the local model like the other
  local agents (`model: "@LOCAL@"`): a refresh retargets them with everything else.
- `agents/expert.md` and `commands/expert.md` pin the primary model
  (`model: "@PRIMARY@"`) like `hybrid.md`: the expert stays on Astra across
  refreshes. It is read-only (read/glob/grep) and advisory — it recommends, the
  local agent owns the decision and the verification.
- `QYBRID.md` and `qybrid-setup.py` ship at the config root: the usage/privacy doc
  and the routing probe. The probe derives the expert's expected provider/model and
  variant from the `primary` pin and probes both routes against the live service.
  A refresh preserves both (they sit outside the agents/commands retarget rule) —
  re-run the full installer after a profile switch to refresh the probe's local
  constant.
- The batch runner is unchanged and still Basalt-direct; Qybrid adds no engine
  logic. The `hybrid-orchestration` skill applies to Qybrid sessions as-is.

## Scope and privacy

- No credentials are stored by this repo; OpenCode auth and any MCP servers
  are configured separately. Optional bapepper discovery reads
  `BAPEPPER_TOKEN` from the environment through the sibling client and never
  prints or persists it (`--offering FILE` / `offering_file` need no token
  at all).
- The optional Gmail and unsubscribe agents assume separately configured
  Gmail and unsubscribe MCPs; nothing here bundles or provisions external
  services.
- In a Qybrid session the local agent decides what leaves the machine: the
  expert subagent is pinned to the primary model and sees only the
  consultation brief plus whatever files it reads itself and its own tool
  output — not the whole session. Keep private data out of the brief unless
  the consultation requires it (section 6).
- Templates under `templates/` (agents, commands, skills) are the source of
  truth for sharing this setup. Never commit local settings (`machine.json`,
  generated `opencode.json*`, `service.json`) or `hybrid-backups/` — they are
  git-ignored.

## Repository layout

```
machine.example.json   Template machine config — copy to machine.json
offering.example.json  Example version 1 model offering — offering.json is git-ignored
AGENTS.md              Repo-level maintainer contract for coding agents — never installed
install.sh / install.ps1  Thin wrappers around hybrid.py
update.py              Review-then-apply update flow via local hybrid-update agent
templates/agents/      Agent definitions (hybrid, qybrid, expert, worker, verifier, scout, local, …)
templates/commands/    Slash commands (hybrid, qybrid, expert, local, batch, scout, review-hybrid)
templates/QYBRID.md    Config-root Qybrid usage/privacy doc (installed as QYBRID.md)
templates/qybrid-setup.py  Config-root Qybrid routing probe (installed as qybrid-setup.py)
templates/skills/      hybrid-orchestration skill + runner
```
