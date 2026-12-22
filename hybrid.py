"""Install the offline OpenCode base, preserving existing files by default."""
import argparse
import ast
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent
TEMPLATES = ROOT / "templates"
CONFIG = Path("opencode.json")
MODEL = r"[\w.-]+/[\w./:-]+"


def command(*args):
    if os.name == "nt":
        return "& " + " ".join("'" + str(a).replace("'", "''") + "'" for a in args)
    return shlex.join(map(str, args))


def read(path):
    if path.is_symlink() or path.resolve() != path:
        raise ValueError(f"Refusing symlink: {path}")
    return path.read_bytes() if path.exists() else None


def binding(target, name):
    data = read(target / "agents" / (name + ".md"))
    if not data:
        return None
    header = data.decode().splitlines()
    if header and header[0] == "---" and "---" in header[1:]:
        for line in header[1:header.index("---", 1)]:
            match = re.fullmatch(r"""model:\s*["']?(""" + MODEL + r"""(?:#[\w.-]+)?)["']?""", line)
            if match:
                return match[1]
    return None


def plan(target, args):
    if (target / "opencode.jsonc").exists():
        raise ValueError("JSONC detected; merge manually or convert to strict JSON.")
    old = read(target / CONFIG)
    config = json.loads(old.decode("utf-8-sig")) if old is not None else {
        "$schema": "https://opencode.ai/config.json"}
    original = json.dumps(config)
    primary = args.primary or binding(target, "hybrid") or config.get("model") or "openai/gpt-6.3-astra#medium"
    local = args.local or (binding(target, "local") or "local/unconfigured").split("#")[0]
    if not re.fullmatch(MODEL + r"(?:#[\w.-]+)?", primary) or not re.fullmatch(MODEL, local):
        raise ValueError("Use provider/model IDs, with an optional #variant for --primary.")
    provider, batch = local.split("/", 1)
    if local == "local/unconfigured":
        batch = ""
    settings = config.get("providers", {}).get(provider, {}).get("settings", {})
    endpoint = args.endpoint or settings.get("baseURL", "")
    if endpoint:
        url = urlsplit(endpoint)
        if (url.scheme not in ("http", "https") or not url.hostname or url.username is not None
                or url.query or url.fragment or re.search(r'[\s"\\`$;{}]', endpoint)):
            raise ValueError("Supply a plain HTTP(S) --endpoint for the batch runner.")
    if local == "local/unconfigured":
        print("Local agents need a provider/model before use; configure their bindings separately.")
    if not args.replace_templates and (args.primary or args.local or args.endpoint) and target.exists():
        print("Model and endpoint options apply to new files only. Preview --replace-templates to reset shipped files.")
    config.setdefault("default_agent", "hybrid")
    config.setdefault("model", primary.split("#")[0])
    deny = dict(action="unsubscribe_*", resource="*", effect="deny")
    rules = config.setdefault("permissions", [])
    if not isinstance(rules, list):
        raise ValueError("Expected OpenCode V2 permissions to be an array.")
    if deny not in rules:
        rules.append(deny)
    changes = {}
    if old is None or original != json.dumps(config):
        changes[CONFIG] = old, (json.dumps(config, indent=2, ensure_ascii=False) + "\n").encode()
    runner = target / "skills/hybrid-orchestration/runner.py"
    tokens = dict(PRIMARY=primary, LOCAL=local, WORKER=local + "#high", VERIFIER=local + "#high",
                  ENDPOINT=endpoint.rstrip("/"), BATCH=batch,
                  PYTHON="python" if os.name == "nt" else "python3",
                  RUNNER=command(sys.executable, "-X", "utf8", runner))
    for path in sorted(TEMPLATES.rglob("*")):
        if path.suffix not in {".md", ".json", ".jsonl", ".py"} or not path.is_file():
            continue
        rel = path.relative_to(TEMPLATES)
        before = read(target / rel)
        if before is not None and not args.replace_templates:
            continue
        text = path.read_text(encoding="utf-8")
        values = tokens
        if target / rel == runner and before is not None and args.endpoint is None:
            # A template upgrade must not silently redirect private batch data.
            declarations = re.findall(r"^DEFAULT_ENDPOINT = (.+)$", before.decode(), re.M)
            if len(declarations) != 1:
                raise ValueError("Cannot verify the existing batch endpoint; supply --endpoint.")
            previous = ast.literal_eval(declarations[0])
            if previous and previous != tokens["ENDPOINT"]:
                raise ValueError("Batch endpoint changed; explicitly supply the trusted --endpoint.")
        if rel.parent == Path("agents") and before is not None:
            key = re.search(r'^model: "@(\w+)@"$', text, re.M)[1]
            if not (args.primary if key == "PRIMARY" else args.local):
                existing = binding(target, rel.stem)
                if not existing:
                    raise ValueError(f"Cannot preserve model in {rel}; specify the binding explicitly.")
                values = {**tokens, key: existing}
                if rel.stem == "gmail":
                    text = text.replace("not @LOCAL@,", "not @GUARD@,")
                    values["GUARD"] = existing.split("#")[0]
        data = re.sub(r"@([A-Z]+)@", lambda m: values[m[1]], text).encode()
        if before != data:
            changes[rel] = before, data
    return changes


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        f.write(data)
    try:
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def apply(target, changes):
    for rel, (old, _) in changes.items():
        if read(target / rel) != old:
            raise ValueError(f"Target changed during review: {rel}")
    if any(old is not None for old, _ in changes.values()):
        base = target.parent / "hybrid-backups"
        if base.is_symlink():
            raise ValueError("Refusing symlinked backup directory.")
        base.mkdir(mode=0o700, parents=True, exist_ok=True)
        backup = Path(tempfile.mkdtemp(dir=base))
        print("Backup:", backup)
        for rel, (old, _) in changes.items():
            if old is not None:
                write(backup / rel, old)
    for rel, (old, _) in changes.items():
        if read(target / rel) != old:
            raise ValueError(f"Target changed during backup: {rel}")
    for rel, (_, data) in changes.items():
        write(target / rel, data)


def main(assist=False):
    parser = argparse.ArgumentParser(description=__doc__)
    default = Path(os.getenv("XDG_CONFIG_HOME") or Path.home() / ".config") / "opencode"
    parser.add_argument("--config-dir", type=Path, default=default)
    parser.add_argument("--primary", help="Primary provider/model[#variant]")
    parser.add_argument("--local", help="Trusted local provider/model for local agents")
    parser.add_argument("--endpoint", help="OpenAI-compatible batch URL (default: local provider baseURL)")
    parser.add_argument("--replace-templates", action="store_true",
                        help="Replace shipped files including customizations; keep existing agent pins unless specified")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    try:
        target = args.config_dir.expanduser().resolve()
        if target.is_relative_to(ROOT):
            raise ValueError("Keep live configuration outside the repository.")
        changes = plan(target, args)
        summary = "\n".join(("Create " if old is None else "Update " if rel == CONFIG else "Replace ")
                            + rel.as_posix() for rel, (old, _) in changes.items())
        print("Target:", target)
        print(summary or "Already up to date.")
        if not changes or args.dry_run:
            return
        if assist:
            model = binding(target, "hybrid-update")
            if target != default.resolve() or not model or model.startswith("local/unconfigured"):
                raise ValueError("Review requires an installed local hybrid-update agent in the default directory.")
            with tempfile.TemporaryDirectory() as cwd:
                subprocess.run(["opencode", "--standalone", "run", "--agent", "hybrid-update",
                                "--model", model, "Review these planned file changes:\n" + summary],
                               cwd=cwd, stdin=subprocess.DEVNULL, check=True, timeout=300)
            if input("Apply these changes? Type yes: ").strip() != "yes":
                return
        apply(target, changes)
    except (OSError, ValueError, TypeError, AttributeError, KeyError, SyntaxError, subprocess.SubprocessError, EOFError) as exc:
        parser.exit(1, f"Stopped: {exc}\n")


if __name__ == "__main__":
    main()
