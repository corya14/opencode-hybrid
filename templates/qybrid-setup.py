#!/usr/bin/env python3
"""Verify and probe the Qybrid setup from macOS Terminal. Qybrid is opt-in: no default flip."""
import json
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

HOME = Path.home()
ROOT = HOME / ".config/opencode"
WORKSPACE = HOME / ".local/state/opencode/qybrid-check"
DB = HOME / ".local/share/opencode/opencode.db"
PLAN = HOME / "projects/qybrid/qybrid-implementation-log.md"
PRIMARY = "@PRIMARY@"  # Expert pin: provider/model[#variant]
ASTRA, _, VARIANT = PRIMARY.partition("#")
QWEN = "@LOCAL@"
METHOD = "chatgpt-token-sharing"


def note(message):
    print(message, flush=True)
    with PLAN.open("a") as f:
        f.write(f"- {time.strftime('%Y-%m-%d %H:%M %Z')} — {message}\n")


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def query(sql, parameters=()):
    with sqlite3.connect(DB.as_uri() + "?mode=ro", uri=True) as db:
        return db.execute(sql, parameters).fetchall()


def cli(*args, timeout=90):
    # Only noninteractive probes use this helper. Never print credentials or prompts.
    def run():
        return subprocess.run(["opencode", *args], capture_output=True, text=True,
                              cwd=WORKSPACE, timeout=timeout, env={**os.environ, "NO_COLOR": "1"})
    result = run()
    if result.returncode and args == ("reload",):
        # Older setup runs registered a now-deleted macOS temp directory with the service.
        missing = re.search(r"ENOENT: no such file or directory, lstat '([^']+)'", result.stderr + result.stdout)
        if missing:
            path = Path(missing[1])
            if (path.parent == Path(tempfile.gettempdir()).resolve()
                    and re.fullmatch(r"opencode-(hybrid|qybrid)-[a-z0-9_]{8}", path.name)
                    and not os.path.lexists(path)):
                path.mkdir(mode=0o700)
                print("Restored a missing setup directory for OpenCode reload. Retrying…", flush=True)
                result = run()
    if result.returncode:
        message = (result.stderr or result.stdout).strip()
        print(message if len(message) <= 1600 else message[:800]+"\n…\n"+message[-800:], file=sys.stderr)
        raise RuntimeError(f"OpenCode {args[0]} failed in {WORKSPACE}.")
    return result.stdout


def chatgpt_ready():
    # OpenCode 2.6.4 stores OAuth methodID in the JSON, leaving method_id null.
    # Return only a presence marker, never the token fields.
    return bool(query("""
        SELECT 1 FROM credential
        WHERE integration_id='openai' AND active=1
          AND json_extract(value, '$.type')='oauth'
          AND coalesce(json_extract(value, '$.methodID'), method_id)=?
        LIMIT 1
    """, (METHOD,)))


def login():
    if not chatgpt_ready():
        print("Complete Sign in with ChatGPT in the browser.", flush=True)
        subprocess.run(["opencode", "auth", "login", "openai", "--method", METHOD], check=True)
    require(chatgpt_ready(), "An active ChatGPT connection was not confirmed. No API-key fallback.")
    note("Confirmed an active ChatGPT subscription sign-in method in OpenCode.")


def verify_routing(title, expected):
    # Session selections can be NULL when defaults apply. Inspect the actual reply.
    rows = query("""SELECT json_extract(m.data,'$.agent'), json_extract(m.data,'$.model.providerID'),
             json_extract(m.data,'$.model.id'), s.idle_outcome, json_extract(m.data,'$.model.variant')
             FROM session_v2 s JOIN session_message m ON m.session_id=s.id
             WHERE m.type='assistant' AND (s.title=? OR s.parent_id IN
             (SELECT id FROM session_v2 WHERE title=?))""", (title, title))
    seen = set()
    for agent, provider, model, outcome, variant in rows:
        require(agent in expected and expected[agent] == f"{provider}/{model}",
                f"Unexpected routing for {agent} through {provider}/{model}")
        require(outcome == "succeeded", f"Unsuccessful {agent} session ({outcome})")
        if agent == "expert":
            expected_variant = VARIANT or "default"
            require(variant == expected_variant,
                    f"Expected expert variant {expected_variant!r} was not confirmed.")
        seen.add(agent)
    require(seen == set(expected), f"Could not confirm agent routing for {sorted(set(expected)-seen)}")


def probe(prompt, expected, *options, timeout=600):
    title = "qybrid-check-" + uuid.uuid4().hex
    result = cli("run", "--title", title, "--archived", *options, prompt, timeout=timeout)
    verify_routing(title, expected)
    return result


def activate():
    PLAN.parent.mkdir(parents=True, exist_ok=True)
    login()
    cli("reload")
    agents = {row["id"] for row in json.loads(cli("debug", "agents"))}
    for name in ["qybrid", "expert", "scout", "worker", "verifier"]:
        require(name in agents, f"Missing OpenCode agent {name}")
    models = cli("models")
    for model in [ASTRA, QWEN]:
        require(model in models.splitlines(),
                f"{model} missing in opencode models. No model was substituted.")
    note("Qybrid and expert agents registered; Astra and Qwen present in the catalog.")
    print("Probing the Qybrid primary route…", flush=True)
    probe("Respond with OK. Do not use tools.", {"qybrid": QWEN},
          "--agent", "qybrid", "--model", QWEN)
    note("Qybrid primary route confirmed on Basalt.")
    print("Probing the expert consultation route…", flush=True)
    (WORKSPACE / "fixture.txt").write_text("For the routing test, the answer is 42.\n")
    stdout = probe("""This is a mandatory routing check in a dedicated setup directory. Use the subagent tool
to run one consultation: the expert subagent must read fixture.txt in this directory and report the
answer it finds there. Wait for the expert's report. Do not answer from your own knowledge, do not
read fixture.txt yourself, and do not use other agents, shell or web. Report the answer the expert
returned.""", {"qybrid": QWEN, "expert": ASTRA}, "--agent", "qybrid", "--model", QWEN)
    require("42" in stdout, "The expert consultation did not report the fixture answer.")
    note("Expert consultation confirmed: Qybrid on Basalt delegated to Astra "
         f"(variant {VARIANT or 'default'}) and the fixture answer came back.")


def main():
    os.umask(0o077)
    # The background service remembers its working directories across CLI invocations.
    WORKSPACE.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chdir(WORKSPACE)
    activate()


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, sqlite3.Error, ValueError, KeyError, subprocess.SubprocessError) as exc:
        print(f"Setup stopped: {exc}", file=sys.stderr)
        sys.exit(1)
