# AGENTS.md

Repo-level contract for coding agents and maintainers. This file is guidance
for working on this repository — it is **not** a template and is never
installed into an OpenCode config.

## Commits and pushes

- Commit and push small, verified, focused changes as you go — no separate
  request needed unless instructed otherwise. Keep unrelated edits out of the
  commit, push normally (no force), and revert if a push turns out to be
  wrong.

## Repo shape

- The repo root **is** the shipped baseline: `agents/`, `commands/`,
  `skills/` and `baseline.json`. There is no `hybrid.py` engine, no
  `templates/` tree and no `@TOKEN@` substitution — the root files are the
  shipped files, pins included.
- `baseline.json` is the config source: `$schema`, `default_agent: "hybrid"`,
  the default model `openai/gpt-6.2-sol`, the `basalt` provider (six Qwen4
  variants — `qwen4-35b-a3b-nvfp4` and `atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4`
  at 64k/128k/256k contexts — with `baseURL` from `{env:OPENAI_API_URL}`),
  the `gmail` (remote, OAuth) and `unsubscribe` (local `unsubscribe.py`) MCP
  servers, and one `unsubscribe_*` deny permission rule. No literal secrets:
  private values are `{env:...}` placeholders. The installer copies it to the
  target as `opencode.json`.
- It is named `baseline.json` in the repo because every shipped agent denies
  `read`/`edit` on `*opencode.json*` — the live config can hold native
  additions and secrets — and the repo name keeps the source itself editable
  by agents. Provider and MCP definitions ship here; literal secrets and
  native private keys never do. Never rename it to `opencode.json` in the
  repo.
- `opencode.json*`, backup directories, `service.json`, `machine.json`,
  `offering.json` and `.env*` are git-ignored: the repo never ships a live
  config.
- `user/AGENTS.md` is the payload for the user-guidance merge, not a second
  template tree: its first line is the standalone begin marker
  `<!-- opencode-hybrid:scratch:begin -->` and its last line the end marker
  `<!-- opencode-hybrid:scratch:end -->`, wrapping exactly one scratch
  directive. The installers and updaters create or merge the config
  directory's `AGENTS.md` from it via a platform merge helper —
  `merge-user-agents.sh` for the sh entrypoints, `merge-user-agents.ps1`
  for the ps1 entrypoints (see below); it is never blindly copied over an
  existing file.

## Installer contract

- `install.sh` / `install.ps1` prompt for the config directory (default
  `~/.config/opencode`) and recursively copy the shipped files, overwriting
  them. Unrelated files at the target are left alone; nothing is deleted. No
  Python in the install path. A target inside the checkout is refused.
- Both installers check that `unsubscribe.py` is executable on OpenCode's
  PATH and warn — then continue — when it is missing: the unsubscribe MCP
  will be unavailable, nothing else is affected.
- Of `agents/local-{mac,lin,win}.md`, exactly the one matching the current
  platform is installed as `agents/local.md` (`mode: all`; `/local` uses it
  directly and hybrid/qybrid allow it as a subagent). The other platform
  files stay in the repo.
- Overwriting the target's `opencode.json` is destructive by design: the
  installer warns, and whatever the old config holds — native providers, MCP
  servers and keys — is replaced wholesale by the baseline, which now ships
  its own provider and MCP blocks. Nothing is merged; the user backs up first
  and re-adds anything native the baseline does not carry.
- Both installers also handle the target's `AGENTS.md` through their
  platform merge helper — `merge-user-agents.sh` for `install.sh`,
  `merge-user-agents.ps1` for `install.ps1`: absent → created from
  `user/AGENTS.md`; present without markers → the block is appended; one
  complete block → only the block is replaced. Exactly one marked block
  exists afterward and unrelated guidance is preserved. Malformed markers
  — a reserved line that is not exactly a marker, duplicates, orphans,
  reversed order — and a destination that is a symlink or not a regular
  file fail the merge. The destructive `opencode.json` overwrite above is
  unchanged.
- The fail-closed link guard is for managed destinations only: before
  anything is written, each installer preflights the destination children
  it writes — `AGENTS.md`, `opencode.json`, `agents/local.md` and every
  shipped file — for a symlinked or non-directory component. Unrelated
  destination paths are never inspected.

## Update contract

- `update.sh` / `update.ps1` prompt for the same config directory, then for
  the primary and expert model IDs — the values below are the defaults when
  Enter is pressed — and rewrite the `model:` lines of the installed agents:
  - `hybrid` → the entered primary model, default
    `openai/gpt-6.2-sol#medium`
  - `expert` → the entered expert model, default
    `openai/gpt-6.3-astra#medium`
  - every other shipped agent → the entered local model, default
    `basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k`
  - `worker`, `verifier` → the entered local model with `#high`, unless it
    already contains a `#variant`
- Right after the expert prompt, the updaters ask: `Use GPT-6 Luna (OpenAI)
  for local agents, including Gmail and unsubscribe? [y/N]`. Yes re-pins
  every local agent — including `gmail` and `unsubscribe` — to
  `openai/gpt-6-luna` and skips the local model prompt; the default No
  retains prior behavior and prompts for the local model. The `#high` rule
  is unchanged. Luna is cloud inference for the normally-local agents, so
  yes moves them to OpenAI-hosted models. That is a pin, not a runtime
  authorization: the `gmail` agent's own policy requires the active model to
  verify as the local model pinned in its frontmatter and stops before
  accessing mail otherwise — keep pinning and runtime policies distinct when
  editing either; a Luna pin does not imply Gmail will operate on the cloud.
- Only the model lines of already-installed agent files are touched — no
  other content, and no agent is created. Missing files, symlinks and files
  without exactly one frontmatter `model:` line are skipped. A plain
  reinstall resets the pins to the repo baseline.
- The updaters run the same `AGENTS.md` merge — create when absent, keep
  exactly one marked block, unrelated guidance preserved, same
  malformed-marker and symlink/nonregular-destination failures — through
  their platform helper (`merge-user-agents.sh` / `merge-user-agents.ps1`)
  — and nothing else beyond the agent `model:` lines. The updater's link
  guard is for managed destinations only: `AGENTS.md` and the `agents/`
  directory the re-pins write through; no other destination path is
  inspected.
- An update never touches `opencode.json` — only an install overwrites it
  — and never refreshes an agent body: the workflow itself (expert-first
  planning, verifier checks, reconsult rules) lives in the agent file
  bodies, which an update leaves in place, so an existing install needs
  the refreshed `hybrid`, `qybrid` and `expert` agent files copied over
  for the workflow. No destructive reinstall required: back up the
  installed `agents/` directory, copy the repo's `agents/hybrid.md`,
  `agents/qybrid.md` and `agents/expert.md` into it, then re-pin with the
  updaters if the target uses non-default models.

## Ownership and pins

- `agents/*.md` and `commands/*.md` are shipped and owned: overwritten on
  install. Commands carry **no** `model:` lines — only `agent:` and
  `subagent:` frontmatter; the agents hold the pins.
- The target's `opencode.json` is native/private once the user adds
  providers, MCPs, `instructions` or `agents` blocks: install overwrites it,
  so anything native is re-added or restored from the user's backup.
- Pins as shipped: `hybrid` primary — `openai/gpt-6.2-sol#medium`; `expert` —
  `openai/gpt-6.3-astra#medium`; `qybrid`, `local` (any platform variant),
  `scout`, `gmail`, `unsubscribe` local; `worker`/`verifier` local with
  `#high`. Modes: `hybrid`/`qybrid` primary; `local` and `gmail` all; the
  rest subagents. The baseline's top-level `model` is `openai/gpt-6.2-sol` —
  the default for anything no agent pin covers.
- The workflow the pins serve: `hybrid` owns orchestration and final review;
  the expert gives the mandatory initial plan and acceptance criteria for
  substantive engineering tasks — trivial tasks are exempt — and is
  reconsulted on plan drift or new architecture, after two failed attempts,
  or on contradictory or inconclusive checks; high-risk changes (security,
  permissions, privacy or potential data loss) get an independent final
  review in a fresh expert context; `verifier` (local `#high`) runs the
  independent checks. Mail, local documentation and private batch work never
  reach the expert at any stage, including retries and final review:
  every consultation is a sanitized brief covering only the separable
  engineering decision. Qybrid runs the identical workflow with the local
  primary pin by default: the local lead owns decisions, delegation and
  final review, and the same mandatory expert plan — with its exclusions
  (mail, local documentation, private batch work) and escalation rules —
  applies; it is no longer optional or limited to hard decisions.

## Runner contract

- `skills/hybrid-orchestration/runner.py` — plus its tests — is the only
  Python in this design. Stdlib 3.10+ only.
- Endpoint and model come from the environment: `OPENAI_API_URL` — the
  trusted local base URL including `/v1`, the same variable the `basalt`
  provider's `baseURL` resolves from; the runner appends `/chat/completions`
  — and `HYBRID_BATCH_MODEL`, which only the runner reads. No frozen defaults,
  no token substitution and no manifest overrides; real jobs are refused while
  either variable is missing (`--dry-run` is exempt).
- Checkpoint fingerprints cover manifest, input, endpoint and model; the
  primary-facing report is `astra-report.json` only — aggregate counts and
  opaque IDs, never raw data.
  Keep it that way when editing: the report file must stay the only artifact
  the primary model reads.

## Tests

From the repo root (Windows: `py -3`):

```sh
python3 -m unittest discover -s skills/hybrid-orchestration/tests
```

Tests stay offline: temporary config directories, patched
`sys.argv`/`print`/`subprocess.run`/`input`, no network. Never touch the real
`~/.config/opencode`, the real config directory or a real endpoint. Tests for
the install/update scripts follow the same rules.

## Privacy

- No credentials are stored by this repo. The baseline ships provider and MCP
  definitions with `{env:...}` placeholders; OpenCode auth, the local base URL
  (`OPENAI_API_URL`), the Gmail MCP OAuth client
  (`GMAIL_MCP_CLIENT_ID`/`GMAIL_MCP_CLIENT_SECRET` plus the `/mcps` sign-in)
  and the unsubscribe executable are configured privately.
- Local configs are private: the target's `opencode.json*`, backup directories
  and any generated state are never committed and never echoed into logs,
  summaries, prompts or tests. Share through the repo baseline only — no
  private config in the repo.
- The shipped agents' deny rules (`*opencode.json*`, `.env*`, `.git`,
  ssh/aws/codex credential stores, databases, backup directories) are the
  runtime half of the same contract; keep them in sync when editing agents.
- The Gmail and unsubscribe MCP definitions ship in the baseline; the Gmail
  MCP still needs the user's OAuth client credentials and a `/mcps` sign-in,
  and the unsubscribe MCP needs `unsubscribe.py` executable on OpenCode's
  PATH. Nothing here bundles or provisions the external services.
- In a Qybrid session the local agent decides what leaves the machine: the
  expert subagent is pinned to the cloud expert model and sees only the
  consultation brief plus whatever files it reads itself and its own tool
  output — not the whole session. Keep private data out of the brief: every
  consultation is sanitized to the separable engineering decision, and mail,
  local documentation and private batch work never reach the expert at any
  stage. The same holds in the hybrid workflow.
- Luna is cloud inference for the normally-local agents: the updater's Luna
  option re-pins their `model:` lines, `gmail` and `unsubscribe` included.
  Pinning is not runtime authorization — the `gmail` agent stops before
  accessing mail unless the active model verifies as the local model pinned
  in its frontmatter — so a Luna pin does not by itself put Gmail operations
  on the cloud.
