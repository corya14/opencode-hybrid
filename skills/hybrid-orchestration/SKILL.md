---
name: hybrid-orchestration
description: Plan and run mechanically validated local batches through local inference, then summarize exceptions for review.
---

# Hybrid orchestration batch runner

Use this skill only for repetitive jobs with stable, deterministic acceptance checks. The primary model designs the prompt, schema and validation rules once. The Python runner sends items to local inference, retries each invalid item once with the error, checkpoints accepted outputs, and reports remaining failures. Local model output never changes its own acceptance criteria.

## Workflow

1. Design the prompt, schema, and deterministic checks from the task description and synthetic examples only. Do not send private samples or exception rows to the primary model.
2. Create a manifest JSON and an input JSONL file. Each input line must be an object with a unique `id` and an `input` value. Copy and adapt `examples/classify.json` and `examples/items.jsonl`.
3. Choose a new, isolated output directory for the batch. Preview with `--dry-run`; it makes no model requests.
4. Set `OPENAI_API_URL` and `HYBRID_BATCH_MODEL` in the environment (see Manifest), then run the installed runner: `python3 "<config dir>/skills/hybrid-orchestration/runner.py" --manifest job.json --input items.jsonl --output-dir ./batch-output`. The runner ships next to this skill under the OpenCode configuration directory; on Windows, use `py -3` in place of `python3`.
5. The primary model may read only `astra-report.json`, which contains aggregate counts and opaque IDs. Never paste raw inputs, accepted outputs, checkpoints, or exception rows into the primary model. Match the opaque IDs to the local report_id field in exceptions.jsonl and review them locally. Mechanical checks do not establish semantic correctness; sample accepted rows locally when appropriate.

## Manifest

`prompt` is required. Endpoint and model are not manifest fields: they come from the environment, and you set `OPENAI_API_URL` to the base URL of a trusted local OpenAI-compatible server including `/v1` — the same variable the `basalt` provider's `baseURL` resolves from — and `HYBRID_BATCH_MODEL`, read only by the runner, to the model ID before any non-dry run. Never guess or derive them from the job, and manifest `endpoint`/`model` overrides are rejected. Other fields: positive `timeout_seconds` (default 120), `concurrency` (default 1, maximum 32), `response_format` (`json` by default, or `text`), and `validation`. A validation type is required. Validation supports `type` (`object` or `string`), `required_keys`, per-key `allowed_values`, full-match regular expressions, and `matches_input` mappings that require an output object field to equal the named input object field. Any object field constraint requires `type: object`. Keep concurrency at one unless the local server is known to handle parallel requests reliably.

The runner has no cloud fallback. Transport/endpoint errors abort the batch immediately; they are not retried or escalated as model failures. Invalid model outputs receive one retry, for a maximum of two attempts. A failed batch can be resumed with the same manifest, input, route, and output directory; accepted and escalated items are not repeated. The resume fingerprint covers manifest, input, and route (endpoint and model); a mismatch requires a fresh output directory. Do not reuse an output directory for a different job. Output directories and generated files rely on platform default access controls: owner-only permissions on POSIX systems, inherited ACLs on Windows.

## Safety and limits

Run potentially destructive transformations against copies in an isolated directory and validate with explicit file assertions or tests before applying results. The runner treats model responses as data; it does not write to source files or execute generated code. Avoid placing secrets or complete sensitive records in prompts. The runner persists inputs/results in its checkpoint and JSONL outputs, so protect the output directory accordingly. Network inference requires the configured local endpoint to be reachable. Python standard library only.
