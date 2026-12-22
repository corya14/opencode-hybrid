# opencode-hybrid

Portable baseline for a hybrid OpenCode V2 setup: a trusted local
OpenAI-compatible model (e.g. Qwen4 on an LM Studio-style endpoint) for
workers, plus a separately authenticated frontier model (e.g. Astra) for
orchestration. The repository root **is** the shipped configuration —
`agents/`, `commands/`, `skills/` and `baseline.json` — and the installer
copies it into your OpenCode config directory. There is no machine config,
no discovery and no network access at install time, and no providers or
secrets in the repo: provider registration and MCP servers are yours to
configure.

## Requirements

- OpenCode V2, installed and authenticated **separately** (this repo handles
  no credentials): a frontier provider for the primary models and a local
  OpenAI-compatible provider for the local agents.
- Optional: Gmail and unsubscribe MCP servers, configured separately.
- Python 3.10+ (stdlib only) — used only by the batch runner and its tests.

## 1. Install

```sh
./install.sh          # macOS/Linux
```

```powershell
.\install.ps1         # Windows
```

Both prompt for the target config directory — default `~/.config/opencode` —
then recursively copy the shipped files into it:

- Shipped files are **overwritten**; everything else in the directory is left
  alone and nothing is deleted.
- `baseline.json` is copied as the directory's `opencode.json`: `$schema`,
  `default_agent: "hybrid"` and one `unsubscribe_*` deny rule — no providers,
  no secrets, nothing else.
- Of `agents/local-mac.md`, `agents/local-lin.md` and `agents/local-win.md`,
  the one matching the current platform is installed as `agents/local.md`.
  It carries `mode: all`, so it works directly via `/local` and hybrid/qybrid
  can launch it as a subagent.

**Back up first.** The copy overwrites `opencode.json` wholesale, so custom
providers, MCP servers and any other native keys it holds are replaced by the
baseline. Set the old config aside and re-register providers and MCPs
separately — the installer never writes `providers.*`.

### What lands where

```
<config dir>/
  opencode.json        copied from the repo's baseline.json (overwritten)
  agents/              hybrid, qybrid, expert, worker, verifier, scout,
                       local (the platform variant), gmail, unsubscribe
  commands/            hybrid, qybrid, expert, local, batch, scout, review-hybrid
  skills/              hybrid-orchestration — SKILL.md, runner.py, tests/, examples/
```

## 2. Updating

```sh
./update.sh            # macOS/Linux
```

```powershell
.\update.ps1           # Windows
```

Same prompt (the config directory), then you are prompted for the frontier
model ID and the local model ID — pressing Enter accepts the defaults below —
and the model lines of the installed agents are re-pinned:

| Agent | `model:` line |
| --- | --- |
| `hybrid`, `expert` | frontier — default `openai/gpt-6.3-astra#medium` |
| every other shipped agent | local — default `basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k` |
| `worker`, `verifier` | the local model with `#high`, unless the entered local model already contains a `#variant` |

Only the `model:` lines of already-installed agent files are touched — no
other content changes. A plain reinstall resets them to the repo baseline.

## 3. Roles

The shipped baseline carries these pins. Here "frontier" means
`openai/gpt-6.3-astra#medium` and "local" means
`basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k`.

| Entry point | Agent | Model |
| --- | --- | --- |
| default, `/hybrid` | `hybrid` — cloud planner, local executors | frontier |
| `/qybrid` | `qybrid` — local planner and strategic coordinator; delegation-first, consults the expert on hard decisions | local |
| `/expert`, `/scout` | `expert` — read-only advisor; `scout` — read-only local discovery | frontier; local |
| `/local` | `local` — the local model directly, no delegation | local |
| `/batch` | `hybrid` + the hybrid-orchestration skill | local inference |
| `/review-hybrid` | `hybrid` — review without editing | frontier |
| subagents | `worker` (local `#high`), `verifier` (local `#high`), `gmail`, `unsubscribe` | local |

`default_agent` stays `hybrid` — Qybrid is opt-in per session. The local model
is primary for `qybrid` and every worker; the frontier model orchestrates,
verifies and advises.

## 4. The batch runner

`skills/hybrid-orchestration/runner.py` is a deterministic, resumable JSONL
batch runner for the local endpoint — the only Python in this design, besides
its tests:

- Export the trusted endpoint and model before running:
  `HYBRID_BATCH_ENDPOINT` and `HYBRID_BATCH_MODEL`. Both are required; the
  runner refuses real jobs while either is missing (`--dry-run` is exempt).
- Validation gates, one retry per invalid item with the error fed back,
  checkpoint/resume with a fingerprint over manifest, input, endpoint and
  model, `concurrency` up to 32, no cloud fallback. Transport errors abort
  the batch; they are not escalated.
- The primary model may read only `astra-report.json` — aggregate counts and
  opaque IDs, never raw inputs, accepted outputs or exception rows.

## Scope and privacy

- No credentials are stored by this repo. OpenCode auth, the frontier and
  local provider registrations and any MCP servers are configured separately.
- The live `opencode.json` is private: it may hold providers, MCP servers and
  secrets. Every shipped agent denies `read`/`edit` on `*opencode.json*` (and
  `.env*`, `.git`, credential stores, databases and backups) — which is why
  the repo's config source is named `baseline.json` instead, a name agents can
  edit.
- Never commit or echo live config: the repo baseline is the only shareable
  form. Backups before install or reinstall are manual — the installer warns.
- The optional Gmail and unsubscribe agents assume separately configured
  Gmail and unsubscribe MCPs; nothing here bundles or provisions external
  services.
- In a Qybrid session the local agent decides what leaves the machine; the
  expert is pinned to the frontier model and sees only the consultation brief
  plus whatever files it reads itself.

## Repository layout

```
baseline.json            Portable config baseline — installed as opencode.json
install.sh / install.ps1 Prompt for the config dir; recursive overwrite copy;
                         platform local-*.md selected as local.md
update.sh  / update.ps1  Same prompt; re-pin the installed agents' model lines
agents/                  hybrid, qybrid, expert, worker, verifier, scout, gmail,
                         unsubscribe, local-mac.md, local-lin.md, local-win.md
commands/                hybrid, qybrid, expert, local, batch, scout, review-hybrid
skills/                  hybrid-orchestration (SKILL.md, runner.py, tests/, examples/)
AGENTS.md                Maintainer contract for coding agents — never installed
```
