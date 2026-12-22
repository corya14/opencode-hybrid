# OpenCode with Qwen4 and Astra (Qybrid)

Qybrid is the local-first mirror of the Hybrid setup: the local Qwen4 model is the
primary agent — a planner and strategic coordinator that decomposes, briefs, routes,
integrates and verifies, sending discovery to scout, implementation and documentation
to worker, independent checks to verifier. The scout/worker/verifier/gmail/unsubscribe
subagents stay local; a new `expert` subagent pinned to `@PRIMARY@` is consulted for
difficult design decisions. Delegation keeps bulk material out of the local context
window, which stays available for planning and coordination. Hybrid remains the default
agent — Qybrid is opt-in via `/qybrid` or session agent selection.

## Finish setup

The batch endpoint is optional: `@ENDPOINT@` is whatever the installer recorded —
`--endpoint`, or the local provider's existing `baseURL` — and the installer never
installs a provider itself. Start the local server and make sure it serves the Qwen
model at `@ENDPOINT@`. If no endpoint was recorded (the URL above is blank), the batch
runner stays idle until you configure one: re-run the installer with `--endpoint` and
`--replace-templates`. In macOS Terminal, run

```sh
python3 ~/.config/opencode/qybrid-setup.py
```

The script checks the ChatGPT credential method, reloads OpenCode, verifies the
qybrid/expert agents are registered and both models are in the catalog, then runs two
probes in a dedicated workspace at `~/.local/state/opencode/qybrid-check` with
synthetic data: a Qybrid primary-route check, and an expert-consultation fixture (the
expert must read `fixture.txt` and report the answer; the database is checked for
routing — Qybrid on Basalt, expert on Astra with the medium variant). The probe's
model constants are frozen at install time — `--replace-templates` refreshes them —
and an unconfigured `local/unconfigured` binding fails the catalog check by design:
configure the local model first if it stops there. The script changes no
defaults. Allow time for Qwen to load and for the Astra round-trip. Keep that
directory available for future service reloads. Setup log lines are appended to
`~/projects/qybrid/qybrid-implementation-log.md`.

## Everyday use

| Example | What happens |
|---|---|
| `/qybrid Find why this test fails and fix it` | Qwen plans, delegates discovery, implementation and verification to the local subagents, stays out of the execution details, consults the expert on hard decisions and verifies the result. |
| `/expert How should the retarget adapter map deform targets?` | The Astra expert answers directly (read-only consultation; reports back to the current agent). |
| `/local Explain the code in src/main.py` | Qwen responds directly, no delegation. |
| `/hybrid Find why this test fails and fix it` | Unchanged: Astra plans, Qwen executes. |

Delegation-first: Qwen is a planner, not an executor. Multi-step work always goes to a
subagent — scout for discovery, worker for implementation and documentation, verifier
for independent checks — and inline work only for a single trivial step. Bulk output
(file dumps, logs, diffs, search results) never enters the context window: subagents read
it and report a concise summary with paths and line references, keeping the window
available for planning.

The expert is advisory: read/glob/grep only, fresh context per consultation, no edits
or shell. It recommends; the local primary owns the decision, the work and the
verification. Consult it for difficult architecture, cross-cutting design choices or
after two failed attempts — not for work a scout/worker/verifier can settle. The brief
is the whole interface: goal, paths, constraints, what was tried, the exact decision.

## Privacy and limits

A Qybrid session runs on Basalt. The expert sees only what the local agent puts in the
brief plus whatever files it reads itself and its own tool output — those reach
ChatGPT. Keep private data out of the brief unless the consultation requires it. The
expert's permissions carry the same blocklist as the local agents (`.env`, `.git`,
`opencode.json`, `service.json`, `opencode.db`, `.ssh`, `.aws`, codex auth,
hybrid-backups) and no Gmail tools. Start a fresh Qybrid session for local-first work
and check the model. The batch runner is unchanged and Basalt-direct.

## Check the runner offline

```sh
skill="$HOME/.config/opencode/skills/hybrid-orchestration"
python3 -m unittest discover -s "$skill/tests" -v
python3 "$skill/runner.py" --manifest "$skill/examples/classify.json" \
  --input "$skill/examples/items.jsonl" --output-dir "$(mktemp -d)" --dry-run
```

## Rollback

No defaults were flipped. To remove the Qybrid files, move `agents/qybrid.md`,
`agents/expert.md`, `commands/qybrid.md`, `commands/expert.md`, `QYBRID.md` and
`qybrid-setup.py` out of the OpenCode configuration directory and run
`opencode reload`.
