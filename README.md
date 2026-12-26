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
provider registration but no secrets: every private value is interpolated
from the environment at runtime.

## Requirements

- OpenCode V2 with the frontier provider installed and authenticated
  **separately** (this repo handles no credentials).
- A trusted local OpenAI-compatible server for the Basalt models, exported
  as `OPENAI_API_URL` — the base URL **including `/v1`** (see Runtime
  environment below).
- Python 3.10+ (stdlib only) — the batch runner and its tests, plus the
  Windows installer's config-merge fallback when no usable Ruby is on PATH.
- Ruby 2.6+ (stdlib JSON) on PATH — only when an existing, customized
  `opencode.json` is actually parsed and merged at install: `install.sh`
  (and `install.ps1` on a Unix platform) require it, and Windows
  `install.ps1` tries it first before falling back to Python. A fresh
  target and a config already byte-identical to the baseline need neither.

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
- `opencode.json` is written from `baseline.json`: `$schema`,
  `default_agent: "hybrid"`, the default model `openai/gpt-6.2-sol` and the
  `basalt` provider — six Qwen4 variants (`qwen4-35b-a3b-nvfp4` and
  `atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4` at 64k/128k/256k contexts)
  with `baseURL` from `{env:OPENAI_API_URL}`. Provider and model only: no MCP
  definitions. No literal secrets: private values are `{env:...}` placeholders
  resolved at runtime.
  - A fresh target (no `opencode.json` yet) gets `baseline.json` copied
    byte-exact as `opencode.json` — no merge helper involved.
  - An existing config byte-identical to the baseline is already up to
    date: it is left in place — bytes and mtime untouched, no merge
    helper involved.
  - An existing, customized `opencode.json` is merged through a repo-root
    merge helper — `merge-opencode.rb` (Ruby 2.6+, stdlib JSON) or
    `merge-opencode.py` (Python 3.10+, stdlib) — needed only for the actual
    parse and merge. `install.sh`, and `install.ps1` on a Unix platform,
    stay Ruby-only; the Windows `install.ps1` tries a usable Ruby 2.6+
    first, then `python`, then `python3`, and stops at the first usable
    interpreter — a merge that the selected helper refuses is never retried
    through another one. Neither helper is a shipped file and neither is
    ever copied into the target. A helper expects a strict UTF-8 JSON
    object — an optional BOM is allowed — and refuses a malformed document,
    duplicate keys, a managed provider container of the wrong shape, or an
    unsafe managed path, leaving the existing config in place rather than
    replacing it. That is the helper's document validation, separate from
    the installers' link guard below — which fails closed on an unsafe
    managed destination path. A `.jsonc` companion is
    neither read nor written. The merge overwrites `$schema`,
    `default_agent` and `model` from the baseline and preserves everything
    else except the shipped model definitions, which are replaced wholesale
    at their exact matching IDs: the other top-level settings and provider
    blocks — including the legacy singular form — stay unchanged. For a
    managed provider (currently `basalt`), missing metadata and settings are
    filled in recursively while existing values such as `baseURL` are
    preserved; model IDs the baseline does not ship are kept. Key names are
    case-sensitive, unmanaged JSON values are preserved (no variable
    expansion); formatting may change as the file is re-emitted.
- Of `agents/local-mac.md`, `agents/local-lin.md` and `agents/local-win.md`,
  the one matching the current platform is installed as `agents/local.md`.
  It carries `mode: all`, so it works directly via `/local` and
  hybrid/qybrid and coordinator can launch it as a subagent.
- The config directory's `AGENTS.md` is created or merged with the repo's
  scratch guidance — one block wrapped in standalone
  `<!-- opencode-hybrid:scratch:begin -->` / `<!-- opencode-hybrid:scratch:end -->`
  marker lines, taken from `user/AGENTS.md` by a platform merge helper —
  `merge-user-agents.sh` for `install.sh`, `merge-user-agents.ps1` for
  `install.ps1`: the file is created when absent, the block appended when
  it has no markers, and the existing block replaced in place when there
  is one. Unrelated guidance is preserved; malformed markers and a
  destination that is a symlink or not a regular file fail the merge. The
  `opencode.json` handling above is staged privately before this merge and
  the shipped copies, and published after they succeed — a per-file swap,
  not a whole-install transaction.

Both also refuse a config directory inside the checkout, and both fail
closed on a symlink or non-directory component below the destination — the
link guard covers managed destinations only, the outputs each installer
writes (`AGENTS.md`, `opencode.json`, `agents/local.md` and the shipped
files) — and never inspect unrelated destination paths.

**Back up first.** An existing `opencode.json` is merged, not replaced —
other top-level settings, native providers, MCP servers and other keys are
preserved, except the baseline's shipped model definitions, replaced
wholesale at their exact matching IDs — and a refused merge leaves the file
untouched. But the copy still overwrites the shipped `agents/`,
`commands/` and `skills/` files: customizations inside them are replaced,
so set the old copies aside and reapply them after. The installer warns.

Mail and its companion unsubscribe integration are not bundled: the baseline
carries no MCP definitions, neither agent is shipped, and nothing probes for
an executable. A machine's mail routing is your own addition to the target's
config and agent files. The `gmail_*` and `unsubscribe_*` deny rules in the
shipped agents are defensive, not a sign either integration ships.

### What lands where

```
<config dir>/
  opencode.json        fresh target: byte-exact baseline.json; existing
                       config byte-identical to it: left in place;
                       customized config: merged via a repo-root merge
                       helper — merge-opencode.rb, or merge-opencode.py
                       on Windows without a usable Ruby
  AGENTS.md            user guidance — created or merged with exactly one
                       opencode-hybrid scratch block
  agents/              hybrid, qybrid, expert, coordinator, worker, verifier,
                       scout, local (the platform variant)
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
  it — the `{env:OPENAI_API_URL}` default applies only when the target's
  Basalt provider has no `baseURL` of its own, since a merge preserves an
  existing value (no variable expansion) — and the batch runner sends its
  requests to it, appending `/chat/completions`. It replaces the former
  `HYBRID_BATCH_ENDPOINT`.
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
| `worker`, `verifier`, `coordinator` | the local model with `#high`, unless the entered local model already contains a `#variant` |

Right after the expert prompt, the updaters ask: `Use GPT-6 Luna (OpenAI)
for local agents? [y/N]`. Yes re-pins every shipped local agent to
`openai/gpt-6-luna` and skips the local model prompt; the default No retains
prior behavior and prompts for the local model. Luna is cloud inference for
the normally-local agents: yes moves them to OpenAI-hosted models.

Only the `model:` lines of already-installed shipped agent files are touched
— no other content changes, and no agent is created. An update never touches
`opencode.json`: only an install writes it — the exact baseline on a fresh
target, a merge over an existing customized config, left in place when an
existing config is already byte-identical to the baseline. A plain reinstall
resets the pins to the repo baseline. An update also never refreshes an agent
body: the refreshed workflow bodies — expert-first planning, verifier
checks, reconsult rules — ship in the agent files, but the updaters leave
bodies in place, so an existing install needs the refreshed `hybrid`,
`qybrid`, `expert` and `coordinator` agent files copied over for the
workflow. For an installation already using the current expert workflow,
copy `agents/coordinator.md` and refresh `agents/hybrid.md` and
`agents/qybrid.md`. Updating model pins alone does not install the
coordinator or grant access to it. No destructive reinstall required: back
up the installed `agents/` directory, copy the repo's `agents/hybrid.md`,
`agents/qybrid.md`, `agents/coordinator.md` and `agents/expert.md` into it,
then re-pin with the updaters if the target uses non-default models.
Re-pinning is the non-destructive path: it changes the shipped agents' pins
and nothing else within the agent files, leaving your config, the agent
bodies and any private agent file the repo does not ship in place. A
reinstall instead writes `opencode.json` — the exact baseline when the
target has none or already matches it, a merge when it differs — and
replaces the matching shipped agent bodies, and copying those shared
primary agent bodies over an installed copy replaces only those bodies —
private additions to a shipped-named agent, mail routing included. The
updaters identify shipped agents by filename, so `coordinator.md` is a
reserved name: before updating, reinstalling, or refreshing the primaries,
check for an existing private `coordinator.md` and rename or back it up — a
same-named private file would be re-pinned by updates and overwritten by a
reinstall, and refreshing the primaries would also grant it delegation
access. The preservation applies only to names outside the shipped set.
Neither deletes unshipped local files: back up before overwriting and
reapply your customizations after.
The config directory's `AGENTS.md` is the one other file an update touches:
the same single marked scratch block is created or merged there through the
platform merge helper (created when absent, appended without markers,
replaced in place when already marked; malformed markers or a
symlink/nonregular destination fail), and nothing else in it changes. The
updater's link guard is for managed destinations only — the `AGENTS.md` and
the `agents/` directory it writes through — and no other destination path is
inspected.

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
| subagents | `coordinator` (subtask orchestration), `worker` (implementation), `verifier` (independent checks) | local `#high` |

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
an independent final review in a fresh expert context. The shared primary
agents do not delegate mail; the mail exclusion stays as defense in depth for
a machine that adds mail routing locally.

For research-heavy or multi-artifact subtasks, Hybrid and Qybrid can launch a
`coordinator`. It dispatches independent work together, verifies completed
results and is instructed to return at most 600 tokens with evidence
locations — a prompt instruction, not an enforced cap. The shipped
delegation graph stays three levels deep: it may launch only `scout`,
`worker`, `verifier` and the platform `local` agent, and cannot launch
`expert` or another coordinator. The primary retains expert consultations,
integration across subtasks and final review. Single bounded tasks can still
go directly to their usual agent. The coordinator uses the local `#high`
model by default; the updater's Luna option moves it to cloud inference
along with the other normally-local agents.

## 4. The batch runner

`skills/hybrid-orchestration/runner.py` is a deterministic, resumable JSONL
batch runner for the local endpoint. The Python in this design is the runner
— plus its tests — and the repo-root config-merge helper `merge-opencode.py`
(stdlib 3.10+ only):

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

- No credentials are stored by this repo. The baseline ships the provider and
  model definitions with `{env:...}` placeholders; the frontier provider auth
  for the primary and expert models and the local base URL (`OPENAI_API_URL`)
  are configured privately outside the repo.
- The live `opencode.json` is private: beyond the baseline it may hold native
  additions and secrets. Every shipped agent denies `read`/`edit` on
  `*opencode.json*` (and `.env*`, `.git`, credential stores, databases and
  backups) — which is why the repo's config source is named `baseline.json`
  instead, a name agents can edit.
- Never commit or echo live config: the repo baseline is the only shareable
  form. Backups before install or reinstall are manual — the installer warns.
- Mail and unsubscribe are private per machine, not bundled here: your
  routing lives in your config and agent files. A reinstall writes
  `opencode.json` — the exact baseline when absent or already identical, a
  merge when present and customized — and replaces the matching shipped
  agent bodies; manually copying the
  primary agent bodies replaces only those bodies; neither deletes
  unshipped local files. Back up before overwriting and reapply your
  customizations after.
- In a Qybrid session the local agent decides what leaves the machine; the
  expert subagent is pinned to the cloud expert model and sees only the
  sanitized consultation brief — the separable engineering decision — plus
  whatever files it reads itself. Mail, local documentation and private
  batch work never reach the expert at any stage. The same holds in the
  hybrid workflow.
- Luna is cloud inference for the normally-local agents: the updater's Luna
  option re-pins the shipped local agents' `model:` lines. It touches pins
  only — never a config or an agent body — so a private agent file's pin is
  yours to change.

## Tests

From the repo root, offline — no network, no live config:

```sh
sh tests/test-merge-user-agents.sh
pwsh -NoProfile -File tests/test-install-ps1.ps1
python3 tests/test-merge-opencode.py   # Windows: py -3
python3 tests/test-agent-permissions.py
```

## Repository layout

```
baseline.json            Portable config baseline — installed as opencode.json
install.sh / install.ps1 Prompt for the config dir; recursive overwrite copy;
                         platform local-*.md selected as local.md
update.sh  / update.ps1  Same prompt; merge the scratch block; re-pin the
                         installed agents' model lines
agents/                  hybrid, qybrid, expert, coordinator, worker, verifier,
                         scout, local-mac.md, local-lin.md, local-win.md
commands/                hybrid, qybrid, expert, local, batch, scout, review-hybrid
skills/                  complain, hybrid-orchestration (SKILL.md each;
                         hybrid-orchestration adds runner.py, tests/, examples/)
merge-user-agents.sh     Scratch-block merge helper — install.sh/update.sh call
merge-user-agents.ps1    it; install.ps1/update.ps1 call the .ps1 twin
merge-opencode.rb        Config merge helpers — the installers call them
merge-opencode.py        when the target already has an opencode.json that
                         differs from the baseline (Windows install.ps1
                         falls back to the .py when no usable Ruby is on
                         PATH); never shipped
tests/                   Offline tests: test-merge-user-agents.sh,
                         test-install-ps1.ps1, test-merge-opencode.py,
                         test-agent-permissions.py
user/AGENTS.md           Scratch guidance block — the installers and updaters
                         create or merge it into the config dir's AGENTS.md
                         (created when absent, never blindly copied over)
AGENTS.md                Maintainer contract for coding agents — never installed
```
