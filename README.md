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
server actually serves, the `model` it serves, the optional `dashboard_script`
you use, and the `worker_variant` / `verifier_variant` variants you want.
Then preview with `--dry-run` and apply with the normal installer; it merges
incrementally and never demands a fresh install (see next section).

Keys in `machine.example.json`:

| Key | Meaning |
| --- | --- |
| `endpoint` | Base URL of your local OpenAI-compatible server, e.g. `http://127.0.0.1:1235/v1` |
| `provider` | Provider id used for the local endpoint (e.g. `basalt`) |
| `model` | Local model id for worker/verifier agents |
| `batch_model` | Short alias used only by the batch runner (default model in `runner.py`) |
| `primary` | Your primary model string (e.g. `openai/gpt-6.3-astra#medium`) |
| `worker_variant`, `verifier_variant` | Reasoning-effort variants; an **empty string means default** |
| `limits` | `{context, input, output}` token limits for the local model |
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
config contents. If `endpoint` or `model` in `machine.json` differs from the
installed config, the updater refuses to run and cannot override the
`--allow-endpoint-change` guard; review that change and run the installer
manually. The agent review flow only works with the **default**
config dir.

## Scope and privacy

- No credentials are stored or requested by this repo; OpenCode auth and any
  MCP servers are configured separately.
- The optional Gmail and unsubscribe agents assume separately configured
  Gmail and unsubscribe MCPs; nothing here bundles or provisions external
  services.
- Templates under `templates/` (agents, commands, skills) are the source of
  truth for sharing this setup. Never commit local settings (`machine.json`,
  generated `opencode.json*`, `service.json`) or `hybrid-backups/` — they are
  git-ignored.

## Repository layout

```
machine.example.json   Template machine config — copy to machine.json
install.sh / install.ps1  Thin wrappers around hybrid.py
update.py              Review-then-apply update flow via local hybrid-update agent
templates/agents/      Agent definitions (hybrid, worker, verifier, scout, local, …)
templates/commands/    Slash commands (hybrid, local, batch, scout, review-hybrid)
templates/skills/      hybrid-orchestration skill + runner
```
