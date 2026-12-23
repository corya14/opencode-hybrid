# opencode-hybrid

Portable baseline for a hybrid OpenCode V2 setup: a trusted local
OpenAI-compatible model (e.g. Qwen4 on an LM Studio-style endpoint) for
workers, plus separately authenticated frontier models — a primary (e.g.
Sol) for orchestration and final review, and an expert (e.g. Astra) for
initial planning, hard decisions and independent review. The repository
root **is** the shipped configuration —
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
  `default_agent: "hybrid"`, the default model `openai/gpt-6.2-sol`, the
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
- The config directory's `AGENTS.md` is created or merged with the repo's
  scratch guidance — one block wrapped in standalone
  `<!-- opencode-hybrid:scratch:begin -->` / `<!-- opencode-hybrid:scratch:end -->`
  marker lines, taken from `user/AGENTS.md` by a platform merge helper —
  `merge-user-agents.sh` for `install.sh`, `merge-user-agents.ps1` for
  `install.ps1`: the file is created when absent, the block appended when
  it has no markers, and the existing block replaced in place when there
  is one. Unrelated guidance is preserved; malformed markers and a
  destination that is a symlink or not a regular file fail the merge. The
  destructive `opencode.json` overwrite below is unchanged.

Both also refuse a config directory inside the checkout, and warn — then
continue — when `unsubscribe.py` is not executable on PATH. Both also fail
closed on a symlink or non-directory component below the destination — the
link guard covers managed destinations only, the outputs each installer
writes (`AGENTS.md`, `opencode.json`, `agents/local.md` and the shipped
files) — and never inspect unrelated destination paths.

**Back up first.** The copy overwrites `opencode.json` wholesale: whatever
the old config holds — native providers, MCP servers and any other keys — is
replaced by the baseline, which now carries its own provider and MCP blocks.
Nothing is merged. Set the old config aside and re-add anything native the
baseline does not carry.

### What lands where

```
<config dir>/
  opencode.json        copied from the repo's baseline.json (overwritten)
  AGENTS.md            user guidance — created or merged with exactly one
                       opencode-hybrid scratch block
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

Same prompt (the config directory), then you are prompted for the primary
model ID and the expert model ID — pressing Enter accepts the defaults
below, and each entry must be `provider/model` or `provider/model#variant` —
and the model lines of the installed agents are re-pinned:

| Agent | `model:` line |
| --- | --- |
| `hybrid` | primary — default `openai/gpt-6.2-sol#medium` |
| `expert` | expert — default `openai/gpt-6.3-astra#medium` |
| every other shipped agent | local — default `basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k` |
| `worker`, `verifier` | the local model with `#high`, unless the entered local model already contains a `#variant` |

Right after the expert prompt, the updaters ask: `Use GPT-6 Luna (OpenAI)
for local agents, including Gmail and unsubscribe? [y/N]`. Yes re-pins every
local agent — including `gmail` and `unsubscribe` — to `openai/gpt-6-luna`
and skips the local model prompt; the default No retains prior behavior and
prompts for the local model. Luna is cloud inference for the normally-local
agents: yes moves them to OpenAI-hosted models. That is a pin, not a runtime
authorization — the `gmail` agent still requires the active model to verify
as the local model pinned in its frontmatter and stops before accessing mail
otherwise — so a Luna pin does not imply Gmail will operate on the cloud.

Only the `model:` lines of already-installed agent files are touched — no
other content changes, and no agent is created. An update never touches
`opencode.json`: only an install overwrites it. A plain reinstall resets
the pins to the repo baseline. An update also never refreshes an agent
body: the refreshed workflow bodies — expert-first planning, verifier
checks, reconsult rules — ship in the agent files, but the updaters leave
bodies in place, so an existing install needs the refreshed `hybrid`,
`qybrid` and `expert` agent files copied over for the workflow. No
destructive reinstall required: back up the installed `agents/` directory,
copy the repo's `agents/hybrid.md`, `agents/qybrid.md` and
`agents/expert.md` into it, then re-pin with the updaters if the target
uses non-default models. The config directory's `AGENTS.md` is the one
other file an update touches: the same single marked scratch block is
created or merged there through the platform merge helper (created when
absent, appended without markers, replaced in place when already marked;
malformed markers or a symlink/nonregular destination fail), and nothing
else in it changes. The updater's link guard is for managed destinations
only — the `AGENTS.md` and the `agents/` directory it writes through — and
no other destination path is inspected.

## 3. Roles

The shipped baseline carries these pins. Here "primary" means
`openai/gpt-6.2-sol#medium`, "expert" means `openai/gpt-6.3-astra#medium`
and "local" means `basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k`.

| Entry point | Agent | Model |
| --- | --- | --- |
| default, `/hybrid` | `hybrid` — cloud orchestrator: decomposition, delegation, integration and final review | primary |
| `/qybrid` | `qybrid` — local planner and strategic coordinator; the same workflow as `hybrid` with the local model as primary lead | local |
| `/expert`, `/scout` | `expert` — read-only advisor: initial plan, hard decisions, independent review; `scout` — read-only local discovery | expert; local |
| `/local` | `local` — the local model directly, no delegation | local |
| `/batch` | `hybrid` + the hybrid-orchestration skill | local inference |
| `/review-hybrid` | `hybrid` — review without editing | primary |
| subagents | `worker` (local `#high`), `verifier` (local `#high`), `gmail`, `unsubscribe` | local |

`default_agent` stays `hybrid`, and the baseline's top-level `model` is
`openai/gpt-6.2-sol` — the default for anything no agent pin covers. Qybrid
is opt-in per session and runs the identical workflow with the local primary
pin by default: the local lead owns decisions, delegation and final review,
and the same mandatory sanitized expert plan — with its exclusions and
escalation rules — applies to substantive engineering tasks.

The hybrid workflow: `hybrid` (primary) owns decomposition, delegation,
integration and final review. Each substantive engineering task starts with
a fresh expert consultation — a short plan, risks and testable acceptance
criteria — before implementation; trivial, low-risk tasks skip it. Mail,
local documentation and private batch work never reach the expert at any
stage, including retries and final review: every consultation is a
sanitized brief covering only the separable engineering decision. Local
workers implement; `verifier` (local `#high`) checks the result
independently against the agreed criteria. Reconsult the expert when the
plan materially changes or a new architectural decision arises, after two
failed attempts, or when verification is contradictory or inconclusive;
changes affecting security, permissions, privacy or potential data loss get
an independent final review in a fresh expert context.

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
  MCP definitions with `{env:...}` placeholders; the frontier provider auth
  for the primary and expert models, the local base URL (`OPENAI_API_URL`),
  the Gmail OAuth client credentials and the `/mcps` sign-in are configured
  privately outside the repo.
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
  expert subagent is pinned to the cloud expert model and sees only the
  sanitized consultation brief — the separable engineering decision — plus
  whatever files it reads itself. Mail, local documentation and private
  batch work never reach the expert at any stage. The same holds in the
  hybrid workflow.
- Luna is cloud inference for the normally-local agents: the updater's Luna
  option re-pins their `model:` lines, `gmail` and `unsubscribe` included.
  Pinning is not runtime authorization — the `gmail` agent stops before
  accessing mail unless the active model verifies as the local model pinned
  in its frontmatter — so a Luna pin does not by itself put Gmail operations
  on the cloud.

## Tests

From the repo root, offline — no network, no live config:

```sh
sh tests/test-merge-user-agents.sh
pwsh -NoProfile -File tests/test-install-ps1.ps1
```

## Repository layout

```
baseline.json            Portable config baseline — installed as opencode.json
install.sh / install.ps1 Prompt for the config dir; recursive overwrite copy;
                         platform local-*.md selected as local.md
update.sh  / update.ps1  Same prompt; merge the scratch block; re-pin the
                         installed agents' model lines
agents/                  hybrid, qybrid, expert, worker, verifier, scout, gmail,
                         unsubscribe, local-mac.md, local-lin.md, local-win.md
commands/                hybrid, qybrid, expert, local, batch, scout, review-hybrid
skills/                  complain, hybrid-orchestration (SKILL.md each;
                         hybrid-orchestration adds runner.py, tests/, examples/)
merge-user-agents.sh     Scratch-block merge helper — install.sh/update.sh call
merge-user-agents.ps1    it; install.ps1/update.ps1 call the .ps1 twin
tests/                   Offline tests: test-merge-user-agents.sh,
                         test-install-ps1.ps1
user/AGENTS.md           Scratch guidance block — the installers and updaters
                         create or merge it into the config dir's AGENTS.md
                         (created when absent, never blindly copied over)
AGENTS.md                Maintainer contract for coding agents — never installed
```
