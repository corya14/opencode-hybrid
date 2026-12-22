#!/usr/bin/env python3
"""Deterministic, resumable JSONL batch runner for an OpenAI-compatible local endpoint."""
from __future__ import annotations

import argparse
import concurrent.futures
import http.client
import hashlib
import json
import math
import os
import re
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

DEFAULT_ENDPOINT = "@ENDPOINT@"
DEFAULT_MODEL = "@BATCH@"


class RunnerError(Exception):
    pass


def read_jsonl(path: Path) -> list[dict[str, Any]]:
    rows = []
    for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError as e:
            raise RunnerError(f"{path}:{n}: invalid JSON: {e}") from e
        if not isinstance(row, dict) or "id" not in row or "input" not in row:
            raise RunnerError(f"{path}:{n}: each row must be an object with id and input")
        rows.append(row)
    ids = [str(r["id"]) for r in rows]
    if len(ids) != len(set(ids)):
        raise RunnerError("input item ids must be unique")
    return rows


def request(endpoint: str, model: str, messages: list[dict], timeout: float) -> str:
    url = endpoint.rstrip("/") + "/chat/completions"
    body = json.dumps({"model": model, "messages": messages, "temperature": 0}).encode()
    req = urllib.request.Request(url, data=body, headers={"Content-Type": "application/json"})
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            return None
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)
    try:
        with opener.open(req, timeout=timeout) as response:
            payload = json.loads(response.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, OSError, UnicodeDecodeError, json.JSONDecodeError) as e:
        raise RunnerError(f"local endpoint request failed ({url}): {e}") from e
    try:
        return payload["choices"][0]["message"]["content"]
    except (KeyError, IndexError, TypeError) as e:
        raise RunnerError("endpoint response lacks choices[0].message.content") from e


def parse_result(text: str, expect_json: bool) -> Any:
    if not expect_json:
        return text
    try:
        return json.loads(text)
    except json.JSONDecodeError as e:
        raise ValueError(f"response is not valid JSON: {e}") from e


def validate(value: Any, rules: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    if rules.get("type") == "object" and not isinstance(value, dict):
        return ["result must be a JSON object"]
    if rules.get("type") == "string" and not isinstance(value, str):
        return ["result must be a string"]
    if isinstance(value, dict):
        for key in rules.get("required_keys", []):
            if key not in value:
                errors.append(f"missing required key: {key}")
        for key, allowed in rules.get("allowed_values", {}).items():
            if key in value and value[key] not in allowed:
                errors.append(f"{key} must be one of {allowed!r}")
        for key, pattern in rules.get("regex", {}).items():
            if key in value and (not isinstance(value[key], str) or re.fullmatch(pattern, value[key]) is None):
                errors.append(f"{key} does not match {pattern!r}")
    return errors


def atomic_jsonl(path: Path, records: list[dict[str, Any]]) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text("".join(json.dumps(x, ensure_ascii=False) + "\n" for x in records), encoding="utf-8")
    tmp.chmod(0o600)
    os.replace(tmp, path)


def run(manifest_path: Path, input_path: Path, output_dir: Path, *, dry_run=False,
        transport=request) -> dict[str, Any]:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(manifest, dict):
        raise RunnerError("manifest must be a JSON object")
    rows = read_jsonl(input_path)
    if output_dir.exists() and any(output_dir.iterdir()) and not (output_dir / "checkpoint.json").exists():
        raise RunnerError(f"output directory is not empty and has no checkpoint: {output_dir}")
    fingerprint = hashlib.sha256(manifest_path.read_bytes() + b"\0" + input_path.read_bytes()).hexdigest()
    checkpoint_path = output_dir / "checkpoint.json"
    checkpoint = {"fingerprint": fingerprint, "items": {}}
    if checkpoint_path.exists():
        checkpoint = json.loads(checkpoint_path.read_text(encoding="utf-8"))
        if not isinstance(checkpoint, dict) or not isinstance(checkpoint.get("items"), dict):
            raise RunnerError("invalid checkpoint structure")
        if checkpoint.get("fingerprint") != fingerprint:
            raise RunnerError("manifest/input differ from checkpoint; choose a fresh output directory")
    prompt = manifest.get("prompt")
    if not isinstance(prompt, str) or not prompt.strip():
        raise RunnerError("manifest requires a non-empty prompt")
    rules = manifest.get("validation", {})
    if not isinstance(rules, dict) or set(rules) - {"type", "required_keys", "allowed_values", "regex", "matches_input"}:
        raise RunnerError("validation must use only type, required_keys, allowed_values, regex, and matches_input")
    if rules.get("type") not in (None, "object", "string"):
        raise RunnerError("validation.type must be object or string")
    if (not isinstance(rules.get("required_keys", []), list)
            or any(not isinstance(k, str) for k in rules.get("required_keys", []))
            or any(not isinstance(rules.get(k, {}), dict) for k in ("allowed_values","regex","matches_input"))
            or any(not isinstance(opts, list) or not opts for opts in rules.get("allowed_values", {}).values())
            or any(not isinstance(k, str) for k in rules.get("matches_input", {}).values())):
        raise RunnerError("validation rules have invalid types")
    if (rules.get("required_keys") or rules.get("allowed_values") or rules.get("regex") or rules.get("matches_input")) and rules.get("type") != "object":
        raise RunnerError("object field constraints require validation.type='object'")
    if not rules.get("type"):
        raise RunnerError("a validation.type is required")
    if manifest.get("response_format") == "text" and rules["type"] != "string":
        raise RunnerError("text output requires string validation")
    try:
        for pattern in rules.get("regex", {}).values():
            re.compile(pattern)
    except (re.error, TypeError) as e:
        raise RunnerError(f"invalid validation regex: {e}") from e
    expect_json = bool(manifest.get("response_format", "json") == "json")
    if manifest.get("response_format", "json") not in ("json", "text"):
        raise RunnerError("response_format must be json or text")
    if "endpoint" in manifest and manifest["endpoint"] != DEFAULT_ENDPOINT:
        raise RunnerError(f"endpoint is fixed at {DEFAULT_ENDPOINT}")
    if "model" in manifest and manifest["model"] != DEFAULT_MODEL:
        raise RunnerError(f"model is fixed at {DEFAULT_MODEL}")
    endpoint, model = DEFAULT_ENDPOINT, DEFAULT_MODEL
    timeout = float(manifest.get("timeout_seconds", 120))
    if not math.isfinite(timeout) or timeout <= 0:
        raise RunnerError("timeout_seconds must be positive")
    concurrency = int(manifest.get("concurrency", 1))
    if concurrency < 1 or concurrency > 32:
        raise RunnerError("concurrency must be between 1 and 32")
    if dry_run:
        return {"dry_run": True, "items": len(rows), "pending": sum(str(r["id"]) not in checkpoint["items"] for r in rows)}
    if transport is request and (not endpoint or not model):
        raise RunnerError("Configure a trusted local model and batch endpoint before running jobs.")
    if not output_dir.exists():
        output_dir.mkdir(parents=True, mode=0o700)

    def process(row):
        ident = str(row["id"])
        prior = checkpoint["items"].get(ident)
        if prior and prior.get("status") in ("accepted", "escalated"):
            return ident, prior
        last_error = ""
        attempts = prior.get("attempts", []) if prior else []
        while len(attempts) < 2:
            msgs = [{"role": "system", "content": prompt},
                    {"role": "user", "content": json.dumps({"id": ident, "input": row["input"]}, ensure_ascii=False)}]
            if attempts:
                msgs.append({"role": "user", "content": "Your previous output failed validation: " + last_error + ". Return a corrected result."})
            started = time.monotonic()
            try:
                raw = transport(endpoint, model, msgs, timeout)
                value = parse_result(raw, expect_json)
                failures = validate(value, rules)
                if isinstance(value, dict):
                    for output_key, input_key in rules.get("matches_input", {}).items():
                        if not isinstance(row["input"], dict) or input_key not in row["input"]:
                            failures.append(f"input field missing for comparison: {input_key}")
                        elif output_key not in value or value[output_key] != row["input"][input_key]:
                            failures.append(f"{output_key} must match input field {input_key}")
                if failures:
                    raise ValueError("; ".join(failures))
                attempts.append({"latency_seconds": round(time.monotonic() - started, 4), "valid": True})
                return ident, {"status": "accepted", "input": row["input"], "result": value, "attempts": attempts}
            except RunnerError:
                raise
            except Exception as e:
                last_error = str(e)
                attempts.append({"latency_seconds": round(time.monotonic() - started, 4), "valid": False, "error": last_error})
        return ident, {"status": "escalated", "input": row["input"], "error": last_error, "attempts": attempts}

    pending = [r for r in rows if str(r["id"]) not in checkpoint["items"] or checkpoint["items"][str(r["id"])].get("status") not in ("accepted", "escalated")]
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as pool:
        futures = [pool.submit(process, r) for r in pending]
        for future in concurrent.futures.as_completed(futures):
            try:
                ident, result = future.result()
            except Exception:
                for queued in futures:
                    queued.cancel()
                raise
            checkpoint["items"][ident] = result
            tmp_checkpoint = checkpoint_path.with_suffix(".json.tmp")
            tmp_checkpoint.write_text(json.dumps(checkpoint, ensure_ascii=False, indent=2), encoding="utf-8")
            tmp_checkpoint.chmod(0o600)
            os.replace(tmp_checkpoint, checkpoint_path)

    ordered = [checkpoint["items"][str(r["id"])] | {"id": str(r["id"])} for r in rows]
    accepted = [x for x in ordered if x["status"] == "accepted"]
    escalated = [x for x in ordered if x["status"] == "escalated"]
    atomic_jsonl(output_dir / "accepted.jsonl", accepted)
    for item in escalated:
        item["report_id"] = hashlib.sha256(item["id"].encode()).hexdigest()[:12]
    atomic_jsonl(output_dir / "exceptions.jsonl", escalated)
    attempts = sum(len(x.get("attempts", [])) for x in ordered)
    failed_attempts = sum(sum(not a["valid"] for a in x.get("attempts", [])) for x in ordered)
    metrics = {"items": len(rows), "accepted": len(accepted), "escalated": len(escalated), "attempts": attempts,
               "validation_failures": failed_attempts, "escalation_rate": len(escalated) / len(rows) if rows else 0}
    (output_dir / "metrics.json").write_text(json.dumps(metrics, indent=2) + "\n", encoding="utf-8")
    (output_dir / "metrics.json").chmod(0o600)
    # Compact report for the orchestrator; deliberately omits input values and accepted data.
    report = {"metrics": metrics, "exceptions": [{"id": x["report_id"], "error": x["error"],
              "attempts": x["attempts"]} for x in escalated]}
    (output_dir / "astra-report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    (output_dir / "astra-report.json").chmod(0o600)
    return metrics


def main(argv=None) -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--manifest", required=True, type=Path)
    p.add_argument("--input", required=True, type=Path, help="JSONL rows with id and input")
    p.add_argument("--output-dir", required=True, type=Path, help="isolated directory for checkpoint and results")
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args(argv)
    os.umask(0o077)
    try:
        result = run(args.manifest, args.input, args.output_dir, dry_run=args.dry_run)
        print(json.dumps(result, indent=2))
        return 0
    except (RunnerError, OSError, ValueError, json.JSONDecodeError) as e:
        print(f"runner: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
