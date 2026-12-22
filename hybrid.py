"""Install a portable subset of OpenCode configuration, or review an update."""
import argparse
import difflib
from http.client import HTTPConnection, HTTPException, HTTPSConnection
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
AGENT = Path("agents/hybrid-update.md")


def load(path):
    value = json.loads(path.read_text(encoding="utf-8-sig"))
    if not isinstance(value, dict):
        raise ValueError(f"Expected an object in {path}")
    return value


def settings(path, *, no_dashboard=False):
    defaults = load(ROOT / "machine.example.json")
    overrides = load(path)
    overrides.pop("basalt_contexts", None)  # Legacy lists never substitute for discovery.
    if overrides.keys() - defaults.keys():
        raise ValueError("Unknown machine settings: " + ", ".join(overrides.keys() - defaults.keys()))
    s = defaults | overrides
    if no_dashboard:
        s["dashboard_script"] = ""
        s["dashboard_url"] = ""
    for key, value in s.items():
        if key != "limits" and (not isinstance(value, str) or not value.isprintable()):
            raise ValueError(f"Invalid {key}")
    for key in ("endpoint", "dashboard_url"):
        if key == "dashboard_url" and not s["dashboard_script"]:
            continue
        url = urlsplit(s[key])
        if (url.scheme not in ("http", "https") or not url.hostname or url.username is not None
                or url.query or url.fragment or re.search(r'[\s"\\`$;{}]', s[key])):
            raise ValueError(f"Expected an HTTP(S) {key} without credentials, query or fragment")
        s[key] = s[key].rstrip("/")
    for key, pattern in {
        "provider": r"[\w.-]+", "model": r"[\w./:-]*", "batch_model": r"[\w./:-]*",
        "primary": r"[\w.-]+/[\w./:-]+(#[\w.-]+)?",
        "worker_variant": r"[\w.-]*", "verifier_variant": r"[\w.-]*",
    }.items():
        if not re.fullmatch(pattern, s[key]):
            raise ValueError(f"Invalid {key}")
    limits = s["limits"]
    if (not isinstance(limits, dict) or "output" not in limits or limits.keys() - {"context", "input", "output"}
            or not all(type(v) is int and v > 0 for v in limits.values())):
        raise ValueError("Expected positive integer limits including output")
    s["limits"] = {"output": limits["output"]}
    if not s["opencode"]:
        raise ValueError("Set opencode to an executable name or path")
    for key in ("config_dir", "dashboard_script", "opencode", "offering_file", "bapepper"):
        if s[key] and (key != "opencode" or os.path.dirname(s[key])):
            s[key] = str((path.resolve().parent / Path(s[key]).expanduser()).resolve())
    return s


def command(*args):
    if os.name == "nt":
        return "& " + " ".join("'" + str(a).replace("'", "''") + "'" for a in args)
    return shlex.join(map(str, args))


def render(s, target):
    local = s["provider"] + "/" + s["model"]
    runner = target / "skills/hybrid-orchestration/runner.py"
    tokens = dict(LOCAL=local, PRIMARY=s["primary"], ENDPOINT=s["endpoint"],
                  BATCH=s["batch_model"], RUNNER=command(sys.executable, "-X", "utf8", runner),
                  PYTHON="python" if os.name == "nt" else "python3", DASHBOARD="")
    for role in ("worker", "verifier"):
        variant = s[role + "_variant"]
        tokens[role.upper()] = local + ("#" + variant if variant else "")
    if s["dashboard_script"]:
        script = Path(s["dashboard_script"]).expanduser().resolve(strict=True)
        launch = command(sys.executable, "-I", script)
        tokens["DASHBOARD"] = (
            f"HybridEye: Once at session start run `{launch}` unless the user opts out, "
            "is stopping the dashboard or disallows commands or background processes. "
            f"Respect approvals. If newly started, link [HybridEye]({s['dashboard_url']}). "
            "If already running stay silent. On failure briefly report it and proceed. "
            "Do not retry, open a browser, change ports or stop other processes.")
    for path in sorted(TEMPLATES.rglob("*")):
        if path.suffix not in {".md", ".json", ".jsonl", ".py"} or not path.is_file():
            continue
        text = re.sub(r"@([A-Z]+)@", lambda m: tokens[m[1]], path.read_text(encoding="utf-8"))
        yield path.relative_to(TEMPLATES), text.encode()


def offering(s):
    if s["offering_file"]:
        data = load(Path(s["offering_file"]))
    else:
        client = Path(s["bapepper"]) if s["bapepper"] else ROOT.parent / "bapepper" / "bapepper"
        try:
            result = subprocess.run([sys.executable, "-I", str(client), "list", "--json"],
                                    stdin=subprocess.DEVNULL, capture_output=True, timeout=15, check=True)
        except (OSError, subprocess.SubprocessError) as exc:
            raise ValueError("Cannot get bapepper list --json. Check client/server versions, "
                             "BAPEPPER_HOST, BAPEPPER_PORT and BAPEPPER_TOKEN, or supply --offering FILE.") from exc
        data = json.loads(result.stdout)
    if (not isinstance(data, dict) or data.keys() != {"version", "models"}
            or type(data["version"]) is not int or data["version"] != 1
            or not isinstance(data["models"], list) or not data["models"]):
        raise ValueError("Expected a version 1 offering with a nonempty models array")
    catalog = {}
    for row in data["models"]:
        if not isinstance(row, dict) or row.keys() != {"id", "contexts"}:
            raise ValueError("Expected offering model with id and contexts")
        alias, sizes = row["id"], row["contexts"]
        if not isinstance(alias, str) or not re.fullmatch(r"[\w./:-]+", alias) or alias in catalog:
            raise ValueError("Invalid or duplicate offering model id")
        if (not isinstance(sizes, list) or not sizes
                or any(type(n) is not int or n <= 0 or n % 1024 for n in sizes)
                or len(set(sizes)) != len(sizes)):
            raise ValueError("Expected distinct positive context sizes in multiples of 1024")
        catalog[alias] = sorted(sizes)
    if any(f"{alias}-{n // 1024}k" in catalog for alias, sizes in catalog.items() for n in sizes):
        raise ValueError("Offering model id collides with a context alias")
    return catalog


def basalt_context(s, catalog):
    """Match the offered catalog against the inference endpoint, without changing it."""
    url = urlsplit(s["endpoint"])
    connection = HTTPSConnection if url.scheme == "https" else HTTPConnection
    conn = connection(url.hostname, url.port, timeout=5)
    try:
        conn.request("GET", url.path + "/models", headers={"Accept": "application/json"})
        response = conn.getresponse()
        if response.status != 200:
            raise ValueError(f"Basalt /models returned HTTP {response.status}")
        body = response.read(1024 * 1024 + 1)
        if len(body) > 1024 * 1024:
            raise ValueError("Basalt /models response exceeds 1 MiB")
        data = json.loads(body)
    except (HTTPException, OSError, json.JSONDecodeError, UnicodeError) as exc:
        raise ValueError("Cannot read Basalt /models. Check the endpoint and load a profile first.") from exc
    finally:
        conn.close()
    rows = data.get("data") if isinstance(data, dict) else None
    if not isinstance(rows, list):
        raise ValueError("Invalid Basalt /models response")
    matches = [r for r in rows if isinstance(r, dict) and isinstance(r.get("id"), str)
               and r["id"] in catalog and (not s["model"] or r["id"] == s["model"])
               and isinstance(r.get("status"), dict) and r["status"].get("value") == "loaded"]
    if len(matches) != 1:
        raise ValueError("Expected exactly one loaded offered model matching the optional model pin")
    alias = matches[0]["id"]
    if sum(isinstance(r, dict) and r.get("id") == alias for r in rows) != 1:
        raise ValueError("Duplicate inference model id")
    context = matches[0].get("context_length")
    if type(context) is not int or context not in catalog[alias]:
        raise ValueError("Basalt context_length missing or not in offering")
    if catalog[alias][0] <= s["limits"]["output"]:
        raise ValueError("All selected model contexts must exceed limits.output")
    return alias, context


def resolve_model(s, expected=None):
    if expected:
        if not re.fullmatch(r"[\w./:-]+", expected[0]) or not re.fullmatch(r"[1-9][0-9]*", expected[1]):
            raise ValueError("Expected a model alias and positive token count for --refresh-loaded")
        # A deliberate profile selection supersedes legacy pins for this refresh only.
        s = dict(s, model=expected[0], batch_model=expected[0])
    catalog = offering(s)
    alias, active = basalt_context(s, catalog)
    if expected and (alias != expected[0] or str(active) != expected[1]):
        raise ValueError("Loaded model or context changed since bapepper confirmed the load")
    return dict(s, model=alias, batch_model=s["batch_model"] or alias,
                contexts=catalog[alias], limits=dict(s["limits"], context=active, input=active))


def merge(config, s, *, refresh=False):
    provider = config.setdefault("providers", {}).setdefault(s["provider"], {})
    provider.setdefault("name", s["provider"])
    provider["package"] = "@opencode/ai/providers/openai-compatible"
    provider.setdefault("settings", {})["baseURL"] = s["endpoint"]
    models = provider.setdefault("models", {})
    model = models.setdefault(s["model"], {})
    model.setdefault("name", s["model"])
    limits = s["limits"]
    if model.get("modelID", s["model"]) != s["model"]:
        raise ValueError("Configured modelID does not match the offered model")
    # Keep agent references stable. Picker entries are aliases, not server-side switches.
    for context in s["contexts"]:
        label = f"{context // 1024}k"
        key = f"{s['model']}-{label}"
        entry = models.setdefault(key, {"modelID": s["model"]})
        if entry.get("modelID") != s["model"]:
            raise ValueError(f"Existing OpenCode model {key} has a different mapping")
        entry.setdefault("name", f"{model['name']} · {label}")
        entry.setdefault("limit", {}).update(limits, context=context, input=context)
    model.setdefault("limit", {}).update(limits)
    if refresh:
        config.setdefault("default_agent", "hybrid")
        config.setdefault("model", s["primary"].split("#")[0])
    else:
        config.update(default_agent="hybrid", model=s["primary"].split("#")[0])
    deny = dict(action="unsubscribe_*", resource="*", effect="deny")
    permissions = config.setdefault("permissions", [])
    if deny not in permissions:
        permissions.append(deny)
    return config


def refresh_binding(rel, before, s):
    """Retarget existing local bindings without reinstalling prompts or machine paths."""
    if rel == Path("skills/hybrid-orchestration/runner.py"):
        text = before.decode("utf-8")
        if f'DEFAULT_ENDPOINT = "{s["endpoint"]}"' not in text.splitlines():
            raise ValueError("Batch endpoint differs; review and run the installer manually")
        text, count = re.subn(r'^DEFAULT_MODEL = "[\w./:-]+"(?=\r?$)',
                              f'DEFAULT_MODEL = "{s["model"]}"', text, flags=re.M)
        if count != 1:
            raise ValueError("Cannot safely refresh the batch model")
        return text.encode()
    if rel.parent.name not in {"agents", "commands"}:
        return before
    template = (TEMPLATES / rel).read_text(encoding="utf-8")
    if not re.search(r'^model: "@(?:LOCAL|WORKER|VERIFIER)@"$', template, re.M):
        return before
    text = before.decode("utf-8")
    pattern = rf'^model: "({re.escape(s["provider"])}/[\w./:-]+)(?:#[\w.-]+)?"(?=\r?$)'
    frontmatter = re.match(r"\A---\r?\n(.*?)^---\r?$", text, re.M | re.S)
    if not frontmatter:
        raise ValueError(f"Missing frontmatter in {rel}")
    matches = list(re.finditer(pattern, frontmatter[1], re.M))
    if len(matches) != 1 or len(re.findall(r"^model:", frontmatter[1], re.M)) != 1:
        raise ValueError(f"Cannot safely refresh local model in {rel}")
    match = matches[0]
    new = f"{s['provider']}/{s['model']}"
    offset = frontmatter.start(1)
    text = text[:offset + match.start(1)] + new + text[offset + match.end(1):]
    if rel == Path("agents/gmail.md"):
        guard = f"active model is not {match[1]}, stop before accessing mail."
        if guard not in text:
            raise ValueError("Cannot safely refresh the Gmail model guard")
        text = text.replace(guard, f"active model is not {new}, stop before accessing mail.")
    return text.encode()


def plan(target, s, *, allow_endpoint_change=False, preview=False, refresh=False):
    if (target / "opencode.jsonc").exists():
        raise ValueError("JSONC detected. Merge manually or convert to strict opencode.json first.")
    changes = {}
    active = s["limits"]["context"]
    summary = [f"Basalt: {s['model']} loaded at {active // 1024}k ({active} tokens); "
               f"output cap {s['limits']['output']}. Offered contexts: "
               + ", ".join(f"{n // 1024}k" for n in s["contexts"])]
    for rel, data in [*render(s, target), (CONFIG, None)]:
        path = target / rel
        if path.is_symlink() or path.resolve() != path:
            raise ValueError(f"Refusing symlink: {path}")
        before = path.read_bytes() if path.exists() else None
        if rel == CONFIG:
            config = json.loads(before) if before is not None else {"$schema": "https://opencode.ai/config.json"}
            provider = config.get("providers", {}).get(s["provider"], {})
            current = provider.get("settings", {}).get("baseURL", "")
            if current and current.rstrip("/") != s["endpoint"] and not allow_endpoint_change:
                if refresh:
                    raise ValueError("Refresh cannot switch endpoints. Match machine.json to the installed endpoint.")
                warning = (f"Existing {s['provider']} endpoint differs. Match machine.json to the "
                           "installed endpoint or run the installer with --allow-endpoint-change.")
                if not preview:
                    raise ValueError(warning)
                summary.append("WARNING: " + warning)
            original = json.dumps(config)
            merge(config, s, refresh=refresh)
            if original == json.dumps(config):
                continue
            data = (json.dumps(config, indent=2, ensure_ascii=False) + "\n").encode()
            summary.append("Managed settings: default agent/model, local provider package, "
                           "endpoint, model limits and unsubscribe denial. Other keys retained.")
        elif refresh and before is not None:
            data = refresh_binding(rel, before, s)
        if before != data:
            changes[rel] = before, data
            summary.append(("Create " if before is None else "Replace ") + rel.as_posix())
            if before and rel != CONFIG:
                counts = {"-": 0, "+": 0}
                for line in difflib.ndiff(before.decode(errors="replace").splitlines(),
                                         data.decode().splitlines()):
                    if line[0] in counts:
                        counts[line[0]] += 1
                summary[-1] += f" (+{counts['+']} -{counts['-']})"
            if rel.parent.name in {"agents", "commands"}:
                model = re.search(r'^model: "([^"]+)"', data.decode(), re.M)
                if model:
                    summary.append("  Target model: " + model[1])
    return changes, "\n".join(summary)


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
    # Review may take time. Reject stale plans before creating any backups.
    for rel, (old, _) in changes.items():
        check_target(target / rel, old)
    if any(old is not None for old, new in changes.values()):
        from datetime import datetime
        base = target.parent / "hybrid-backups"
        base.mkdir(mode=0o700, parents=True, exist_ok=True)
        backup = Path(tempfile.mkdtemp(prefix=datetime.now().strftime("%Y%m%d-%H%M%S-"), dir=base))
        print("Backup:", backup)
        for rel, (old, new) in changes.items():
            if old is not None:
                write(backup / rel, old)
    for rel, (old, new) in changes.items():
        path = target / rel
        check_target(path, old)
    for rel, (old, new) in changes.items():
        write(target / rel, new)
    print(f"Installed {len(changes)} files.")


def check_target(path, old):
    if path.resolve() != path or (path.read_bytes() if path.exists() else None) != old:
        raise ValueError(f"Target changed during review: {path}. Re-run the installer.")


def review(target, s, summary):
    if not (target / AGENT).is_file():
        raise ValueError("Run the installer first to register hybrid-update.")
    config = load(target / CONFIG)
    provider = config["providers"][s["provider"]]
    installed = (target / AGENT).read_text(encoding="utf-8")
    expected = f'model: "{s["provider"]}/{s["model"]}"'
    if (provider["settings"]["baseURL"].rstrip("/") != s["endpoint"]
            or s["model"] not in provider["models"] or expected not in installed.splitlines()):
        raise ValueError("Local endpoint or model changed. Review and run the installer manually.")
    prompt = ("In under 120 words, explain this proposed update and what to verify. "
              "Replace means overwrite the whole file. Counts show lines added/removed; "
              "target models are from the proposed files. Do not infer unseen contents.\n" + summary)
    with tempfile.TemporaryDirectory() as directory:
        subprocess.run([s["opencode"], "--standalone", "run", "--agent", "hybrid-update",
                        "--title", "Hybrid configuration review", "--model",
                        s["provider"] + "/" + s["model"], prompt], cwd=directory,
                       stdin=subprocess.DEVNULL, check=True, timeout=300)


def main(assist=False):
    parser = argparse.ArgumentParser(description=__doc__)
    if sys.version_info < (3, 10):
        parser.error("Python 3.10 or newer required")
    parser.add_argument("--settings", type=Path, default=ROOT / "machine.json")
    parser.add_argument("--config-dir")
    parser.add_argument("--offering", type=Path, help="Read a version 1 JSON offering instead of bapepper")
    parser.add_argument("--dry-run", action="store_true")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--no-dashboard", action="store_true",
                      help="Omit HybridEye startup instructions for this run")
    if not assist:
        mode.add_argument("--refresh-loaded", nargs=2, metavar=("ALIAS", "CONTEXT"),
                          help="Refresh local bindings after a confirmed bapepper load")
        parser.add_argument("--allow-endpoint-change", action="store_true",
                            help="Allow replacing an existing provider's base URL")
    args = parser.parse_args()
    try:
        s = settings(args.settings.expanduser(), no_dashboard=args.no_dashboard)
        if args.offering:
            s["offering_file"] = str(args.offering.expanduser().resolve())
        default = (Path(os.getenv("XDG_CONFIG_HOME") or Path.home() / ".config") / "opencode").resolve()
        target = Path(args.config_dir or s["config_dir"] or default).expanduser().resolve()
        if target.is_relative_to(ROOT):
            raise ValueError("Keep live configuration outside the repository.")
        print("Target:", target)
        expected = getattr(args, "refresh_loaded", None)
        if expected and args.allow_endpoint_change:
            raise ValueError("Automatic refresh cannot change the inference endpoint")
        s = resolve_model(s, expected)
        changes, summary = plan(target, s, preview=args.dry_run,
                                refresh=bool(expected),
                                allow_endpoint_change=not assist and args.allow_endpoint_change)
        if summary:
            print(summary, flush=True)
        if not changes:
            print("Already up to date.", flush=True)
        if not changes or args.dry_run:
            return
        if assist:
            if target != default:
                raise ValueError("Agent review requires the default OpenCode config directory.")
            review(target, s, summary)
            if input("Apply these changes? Type yes: ").strip().lower() != "yes":
                return
        apply(target, changes)
    except (OSError, ValueError, TypeError, AttributeError, KeyError, subprocess.SubprocessError, EOFError) as e:
        parser.exit(1, f"Stopped: {e}\n")


if __name__ == "__main__":
    main()
