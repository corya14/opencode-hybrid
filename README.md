# opencode-hybrid

Portable baseline for a hybrid OpenCode V2 setup: a trusted local
OpenAI-compatible model (e.g. Qwen4 on an LM Studio-style endpoint) for
workers, plus a separately authenticated frontier model (e.g. Astra) for
orchestration. The repository root **is** the shipped configuration —
`agents/`, `commands/`, `skills/` and `baseline.json` — and the installer
copies it into your OpenCode config directory. There is no machine config,
no discovery and no network access at install time. The baseline ships the
provider registration and the MCP server definitions, but no secrets: every
private value is interpolated from the environment at runtime.

## Requirements

- OpenCode V2 with the frontier provider installed and authenticated
  **separately** (this repo handles no credentials).
- A trusted local OpenAI-compatible server for the Basalt models, exported
  as `OPENAI_API_URL` — the base URL **including `/v1`** (see Runtime
  environment below).
- `unsubscribe.py` executable on OpenCode's PATH for the unsubscribe MCP;
  both installers warn and continue when it is missing.
- Optional: Google OAuth client credentials for the bundled Gmail MCP
  (`GMAIL_MCP_CLIENT_ID` / `GMAIL_MCP_CLIENT_SECRET`).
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
  `default_agent: "hybrid"`, the default model `openai/gpt-6.3-astra`, the
  `basalt` provider — six Qwen4 variants (`qwen4-35b-a3b-nvfp4` and
  `atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4` at 64k/128k/256k contexts)
  with `baseURL` from `{env:OPENAI_API_URL}` — the `gmail` (OAuth) and
  `unsubscribe` (local `unsubscribe.py`) MCP definitions, and one
  `unsubscribe_*` deny rule. No literal secrets: private values are
  `{env:...}` placeholders resolved at runtime.
- Of `agents/local-mac.md`, `agents/local-lin.md` and `agents/local-win.md`,
  the one matching the current platform is installed as `agents/local.md`.
  It carries `mode: all`, so it works directly via `/local` and hybrid/qybrid
  can launch it as a subagent.

Both also refuse a config directory inside the checkout, and warn — then
continue — when `unsubscribe.py` is not executable on PATH.

**Back up first.** The copy overwrites `opencode.json` wholesale: whatever
the old config holds — native providers, MCP servers and any other keys — is
replaced by the baseline, which now carries its own provider and MCP blocks.
Nothing is merged. Set the old config aside and re-add anything native the
baseline does not carry.

### What lands where

```
<config dir>/
  opencode.json        copied from the repo's baseline.json (overwritten)
  agents/              hybrid, qybrid, expert, worker, verifier, scout,
                       local (the platform variant), gmail, unsubscribe
  commands/            hybrid, qybrid, expert, local, batch, scout, review-hybrid
  skills/              complain, hybrid-orchestration — SKILL.md per skill;
                       hybrid-orchestration adds runner.py, tests/, examples/
```

## Runtime environment

Set these privately in the shell environment before starting OpenCode (and
the batch runner); none of them is stored in the repo:

- `OPENAI_API_URL` — the trusted local OpenAI-compatible base URL
  **including `/v1`** (e.g. `http://127.0.0.1:1234/v1`). One variable, two
  consumers: the baseline's `basalt` provider resolves its `baseURL` from
  it, and the batch runner sends its requests to it, appending
  `/chat/completions`. It replaces the former `HYBRID_BATCH_ENDPOINT`.
- `GMAIL_MCP_CLIENT_ID` and `GMAIL_MCP_CLIENT_SECRET` — the Google OAuth
  client credentials for the bundled Gmail MCP. Set both, start OpenCode,
  then sign in once with `/mcps`; OpenCode keeps the tokens.
- `HYBRID_BATCH_MODEL` — read only by the batch runner: the model ID sent
  with every item. No shipped agent pins this; agents hold their own pins.

## 2. Updating

```sh
./update.sh            # macOS/Linux
```

```powershell
.\update.ps1           # Windows
```

Same prompt (the config directory), then you are prompted for the frontier
model ID and the local model ID — pressing Enter accepts the defaults below,
and each entry must be `provider/model` or `provider/model#variant` — and
the model lines of the installed agents are re-pinned:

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

`default_agent` stays `hybrid`, and the baseline's top-level `model` is
`openai/gpt-6.3-astra` — the restored Astra default for anything no agent
pin covers. Qybrid is opt-in per session. The local model is primary for
`qybrid` and every worker; the frontier model orchestrates, verifies and
advises.

## 4. The batch runner

`skills/hybrid-orchestration/runner.py` is a deterministic, resumable JSONL
batch runner for the local endpoint — the only Python in this design, besides
its tests:

- Export the trusted endpoint and model before running: `OPENAI_API_URL` —
  the same local base URL (including `/v1`) the `basalt` provider uses — and
  `HYBRID_BATCH_MODEL`, which only the runner reads. Both are required; the
  runner refuses real jobs while either is missing (`--dry-run` is exempt).
- Validation gates, one retry per invalid item with the error fed back,
  checkpoint/resume with a fingerprint over manifest, input, endpoint and
  model, `concurrency` up to 32, no cloud fallback. Transport errors abort
  the batch; they are not escalated.
- The primary model may read only `astra-report.json` — aggregate counts and
  opaque IDs, never raw inputs, accepted outputs or exception rows.

## 5. Filing complaints — `@complain`

`skills/complain/` is an OpenCode V2 skill, invoked with `@complain` in a
prompt — **not** a slash command. It files a complaint — a bug report or a
desired change — against a project hosted on GitHub.

- **Offer, not consent:** venting ("I don't like this") may prompt the skill
  to offer to file; the offer is not consent. Filing requires an explicit
  request or approval.
- **Target:** the GitHub repository is discovered from the local git remote.
- **Submission:** the GitHub CLI (`gh`), authenticated per machine with
  `gh auth login` (Windows: `winget install --id GitHub.cli -e`). Without
  `gh`, the skill writes the complaint as a draft and hands you a manual
  link when the target is known.
- No secrets: the complaint text is the payload. The skill does not require
  credentials in the shared configuration.

## Scope and privacy

- No credentials are stored by this repo. The baseline ships provider and
  MCP definitions with `{env:...}` placeholders; the frontier provider auth,
  the local base URL (`OPENAI_API_URL`), the Gmail OAuth client credentials
  and the `/mcps` sign-in are configured privately outside the repo.
- The live `opencode.json` is private: beyond the baseline it may hold native
  additions and secrets. Every shipped agent denies `read`/`edit` on
  `*opencode.json*` (and `.env*`, `.git`, credential stores, databases and
  backups) — which is why the repo's config source is named `baseline.json`
  instead, a name agents can edit.
- Never commit or echo live config: the repo baseline is the only shareable
  form. Backups before install or reinstall are manual — the installer warns.
- The Gmail and unsubscribe MCP definitions ship in the baseline, but the
  Gmail MCP needs your OAuth client credentials and a `/mcps` sign-in, and
  the unsubscribe MCP needs `unsubscribe.py` on OpenCode's PATH; nothing here
  bundles or provisions the external services or the executable.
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
skills/                  complain, hybrid-orchestration (SKILL.md each;
                         hybrid-orchestration adds runner.py, tests/, examples/)
AGENTS.md                Maintainer contract for coding agents — never installed
```
