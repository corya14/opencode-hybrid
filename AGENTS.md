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
  the default model `openai/gpt-6.2-sol` and the `basalt` provider (six Qwen4
  variants — `qwen4-35b-a3b-nvfp4` and `atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4`
  at 64k/128k/256k contexts — with `baseURL` from `{env:OPENAI_API_URL}`).
  Provider and model only: no MCP definitions and no permission rules. No
  literal secrets: private values are `{env:...}` placeholders. The installer
  writes it to the target as `opencode.json` — byte-exact on a fresh target,
  merged via a repo-root merge helper (`merge-opencode.rb`, or
  `merge-opencode.py` on the Windows fallback) over an existing customized
  config, left in place when an existing config is already byte-identical to
  the baseline.
- It is named `baseline.json` in the repo because every shipped agent denies
  `read`/`edit` on `*opencode.json*` — the live config can hold native
  additions and secrets — and the repo name keeps the source itself editable
  by agents. Provider and model definitions ship here; literal secrets and
  native private keys never do. Never rename it to `opencode.json` in the
  repo.
- The config merge helpers at the repo root are `merge-opencode.rb`
  (Ruby 2.6+, stdlib JSON) and `merge-opencode.py` (Python 3.10+, stdlib),
  with the same strict merge contract: the installers call them only when
  the target already has an `opencode.json` that differs from the baseline
  — a fresh target gets `baseline.json` copied byte-exact, and an existing
  config already byte-identical to the baseline is left in place; neither
  path uses either helper. `install.sh`, and `install.ps1` on a Unix
  platform, stay Ruby-only; Windows `install.ps1` tries a usable Ruby 2.6+
  first, then `python`, then `python3`, stopping at the first usable
  interpreter — a refused merge from the selected helper is never retried
  through another one. Neither helper is a shipped file and neither is ever
  copied into the target. Their merge semantics are part of the installer
  contract below.
- Mail and its companion unsubscribe integration are not bundled: no MCP
  definitions ship in the baseline, neither `gmail` nor `unsubscribe` is a
  shipped agent, and no install path probes for an executable. A machine's
  mail routing is a private addition living in the target's config and agent
  files. The `gmail_*` and `unsubscribe_*` denials left in the shipped agents
  are defensive, not evidence that either integration ships: do not resurrect
  either agent or MCP definition from them.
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
  them. Unrelated files at the target are left alone; nothing is deleted.
  No Python in the sh install path; Windows `install.ps1` probes `python`
  and `python3` only for the differing-config merge below. A target inside
  the checkout is refused.
- Of `agents/local-{mac,lin,win}.md`, exactly the one matching the current
  platform is installed as `agents/local.md` (`mode: all`; `/local` uses it
  directly and hybrid/qybrid and coordinator allow it as a subagent). The
  other platform files stay in the repo.
- The target's `opencode.json` is never replaced wholesale. A fresh target
  gets `baseline.json` copied byte-exact — no merge helper involved. An
  existing config byte-identical to the baseline is already up to date: it
  is left in place — bytes and mtime untouched, no merge helper involved.
  An existing, customized `opencode.json` is merged through the repo-root
  helpers above: `install.sh` and `install.ps1` on a Unix platform go
  through `merge-opencode.rb` (Ruby 2.6+), and Windows `install.ps1` tries
  a usable Ruby 2.6+ first, then `python`, then `python3` (Python 3.10+,
  stdlib) — the first usable interpreter runs its helper, and a merge that
  helper refuses is never retried through another. A helper is needed only
  for the actual parse and merge. Either helper expects a strict UTF-8
  JSON object — an optional BOM is allowed — and refuses a malformed
  document, duplicate keys, a managed provider container of the wrong shape
  or an unsafe managed path: the merge fails without replacing the config,
  leaving the existing file in place. That is the helper's document
  validation, separate from the installers' link guard below — which fails
  closed on an unsafe managed destination path. A `.jsonc` companion is
  neither read nor written. The
  merge overwrites the three baseline defaults — `$schema`, `default_agent`
  and `model` — and preserves everything else except the baseline's shipped
  model definitions, which are replaced wholesale at their exact matching
  IDs: the other top-level settings and provider blocks, including the
  legacy singular form, stay unchanged; for a managed provider (currently
  `basalt`) missing metadata and settings are filled in recursively while
  existing values such as `baseURL` are preserved; model IDs the baseline
  does not ship are kept. Key names are case-sensitive, unmanaged JSON
  values are preserved (no variable expansion); formatting may change as
  the file is re-emitted.
- The installer still warns — back up first: the merge preserves the config,
  but the copy overwrites the shipped `agents/`, `commands/` and `skills/`
  files, and customizations inside them are replaced.
- Both installers also handle the target's `AGENTS.md` through their
  platform merge helper — `merge-user-agents.sh` for `install.sh`,
  `merge-user-agents.ps1` for `install.ps1`: absent → created from
  `user/AGENTS.md`; present without markers → the block is appended; one
  complete block → only the block is replaced. Exactly one marked block
  exists afterward and unrelated guidance is preserved. Malformed markers
  — a reserved line that is not exactly a marker, duplicates, orphans,
  reversed order — and a destination that is a symlink or not a regular
  file fail the merge. The `opencode.json` merge or fresh copy above is
  staged privately before this merge and the shipped copies, and published
  after they succeed — the swap is atomic per file, not a whole-installer
  transaction.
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
  - `worker`, `verifier`, `coordinator` → the entered local model with
    `#high`, unless it already contains a `#variant`
- Right after the expert prompt, the updaters ask: `Use GPT-6 Luna (OpenAI)
  for local agents? [y/N]`. Yes re-pins every shipped local agent to
  `openai/gpt-6-luna` and skips the local model prompt; the default No
  retains prior behavior and prompts for the local model. The `#high` rule
  is unchanged. Luna is cloud inference for the normally-local agents, so
  yes moves them to OpenAI-hosted models.
- Only the model lines of already-installed shipped agent files are touched —
  no other content, and no agent is created. Missing files, symlinks and
  files without exactly one frontmatter `model:` line are skipped, as is any
  local-only agent the repo does not ship: private agent files are never
  re-pinned. A plain reinstall resets the pins to the repo baseline.
- The updaters run the same `AGENTS.md` merge — create when absent, keep
  exactly one marked block, unrelated guidance preserved, same
  malformed-marker and symlink/nonregular-destination failures — through
  their platform helper (`merge-user-agents.sh` / `merge-user-agents.ps1`)
  — and nothing else beyond the agent `model:` lines. The updater's link
  guard is for managed destinations only: `AGENTS.md` and the `agents/`
  directory the re-pins write through; no other destination path is
  inspected.
- An update never touches `opencode.json` — only an install writes it: the
  exact baseline on a fresh target, a merge over an existing customized
  config, or left in place when an existing config is already byte-identical
  to the baseline — and never refreshes an agent body: the workflow itself
  (expert-first planning, verifier checks, reconsult rules) lives in the
  agent file bodies, which an update leaves in place, so an existing
  install needs the refreshed `hybrid`, `qybrid`, `expert` and `coordinator`
  agent files copied over for the workflow. For an installation already
  using the current expert workflow, copy `agents/coordinator.md` and
  refresh `agents/hybrid.md` and `agents/qybrid.md`. Updating model pins
  alone does not install the coordinator or grant access to it. No
  destructive reinstall required: back up the installed `agents/` directory,
  copy the repo's `agents/hybrid.md`, `agents/qybrid.md`,
  `agents/coordinator.md` and `agents/expert.md` into it, then re-pin with
  the updaters if the target uses non-default models. Re-pinning is the
  non-destructive path: it changes the shipped agents' `model:` lines and
  nothing else within the agent files, leaving the config, the agent bodies
  and any private unshipped agent file in place. A reinstall instead writes
  `opencode.json` — the exact baseline when the target has none or already
  matches it, a merge when it differs — and replaces the matching shipped
  agent bodies, and copying the shared primary agent bodies over an
  installed copy replaces only those bodies — a machine's private additions
  to a shipped-named agent, mail routing included. Both updaters identify
  shipped agents by filename: `coordinator.md` is reserved, so a pre-existing
  private file with that name would be re-pinned by updates and overwritten
  by a reinstall — and refreshing the primaries would also grant it
  delegation access. Check for a private `coordinator.md` and rename or back
  it up before updating, reinstalling, or refreshing the primaries; the
  private-file preservation applies only to names outside the shipped set.
  Neither deletes unshipped local files: back up before overwriting and
  reapply your customizations after.

## Ownership and pins

- `agents/*.md` and `commands/*.md` are shipped and owned: overwritten on
  install. Commands carry **no** `model:` lines — only `agent:` and
  `subagent:` frontmatter; the agents hold the pins.
- The target's `opencode.json` is native/private once the user adds
  providers, MCPs, `instructions` or `agents` blocks: an install merges into
  it — the three baseline defaults overwritten, the shipped model
  definitions replaced at their exact matching IDs, everything else
  preserved — and a refused merge leaves the file untouched.
  The shipped `agents/`, `commands/` and `skills/` files are still
  overwritten: back up first and reapply customizations inside them.
- Pins as shipped: `hybrid` primary — `openai/gpt-6.2-sol#medium`; `expert` —
  `openai/gpt-6.3-astra#medium`; `qybrid`, `local` (any platform variant) and
  `scout` local; `worker`/`verifier`/`coordinator` local with `#high`. Modes:
  `hybrid` and `qybrid` primary; `local` all; the rest subagents. The
  baseline's top-level `model` is `openai/gpt-6.2-sol` — the default for
  anything no agent pin covers.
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
  applies; it is no longer optional or limited to hard decisions. The shared
  primary agents do not delegate mail either; the mail exclusion stays as
  defense in depth for a machine that adds mail routing locally.
- Only `hybrid` and `qybrid` may launch `coordinator`. It is a subagent with
  worker-style file permissions and spawn allows only for `scout`, `worker`,
  `verifier` and `local`. The shipped delegation graph stays three levels
  deep — primary, coordinator, leaf — not a runtime-wide restriction. No
  coordinator recursion or expert access from the coordinator. The primary
  retains expert consultations and final review; the coordinator is
  instructed to return at most 600 tokens with evidence locations (a prompt
  instruction, not an enforced cap). The coordinator's sensitive-file rules
  are action-scoped to read/edit like worker's — grep and glob on sensitive
  paths remain allowed, matching worker and the primaries — and `local` is
  a broader-capability leaf: shell operations, external-directory ask and
  no explicit `unsubscribe_*` rule of its own.

## Runner contract

- The Python in this design is `skills/hybrid-orchestration/runner.py` —
  plus its tests — and the repo-root `merge-opencode.py`. Stdlib 3.10+ only.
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
python3 tests/test-merge-opencode.py
python3 tests/test-agent-permissions.py
```

Tests stay offline: temporary config directories, patched
`sys.argv`/`print`/`subprocess.run`/`input`, no network. Never touch the real
`~/.config/opencode`, the real config directory or a real endpoint. Tests for
the install/update scripts follow the same rules.

## Privacy

- No credentials are stored by this repo. The baseline ships the provider and
  model definitions with `{env:...}` placeholders; OpenCode auth and the local
  base URL (`OPENAI_API_URL`) are configured privately.
- Local configs are private: the target's `opencode.json*`, backup directories
  and any generated state are never committed and never echoed into logs,
  summaries, prompts or tests. Share through the repo baseline only — no
  private config in the repo.
- The shipped agents' deny rules (`*opencode.json*`, `.env*`, `.git`,
  ssh/aws/codex credential stores, databases, backup directories) are the
  runtime half of the same contract; keep them in sync when editing agents.
  The `gmail_*` and `unsubscribe_*` denials stay for the same defensive
  reason even though neither integration ships.
- In a Qybrid session the local agent decides what leaves the machine: the
  expert subagent is pinned to the cloud expert model and sees only the
  consultation brief plus whatever files it reads itself and its own tool
  output — not the whole session. Keep private data out of the brief: every
  consultation is sanitized to the separable engineering decision, and mail,
  local documentation and private batch work never reach the expert at any
  stage. The same holds in the hybrid workflow.
- Luna is cloud inference for the normally-local agents: the updater's Luna
  option re-pins the shipped local agents' `model:` lines. It touches pins
  only — never a config or an agent body — so a private agent file's pin is
  the user's to change.
