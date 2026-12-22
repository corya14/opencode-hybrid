import json
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import runner


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.manifest = self.root / "job.json"
        self.input = self.root / "items.jsonl"
        self.output = self.root / "output"

    def tearDown(self):
        self.temp.cleanup()

    def setup_job(self, rows, **manifest_opts):
        manifest = {"prompt": "Return a JSON object", "response_format": "json",
                    "concurrency": 1, "validation": {"type": "object", "required_keys": ["ok"]}}
        manifest.update(manifest_opts)
        self.manifest.write_text(json.dumps(manifest))
        self.input.write_text("".join(json.dumps({"id": str(i), "input": row}) + "\n" for i, row in enumerate(rows)))

    @patch.dict("os.environ", HYBRID_BATCH_ENDPOINT="", HYBRID_BATCH_MODEL="")
    def test_unconfigured(self):
        self.setup_job(["x"])
        self.assertTrue(runner.run(self.manifest, self.input, self.output, dry_run=True)["dry_run"])
        with self.assertRaisesRegex(runner.RunnerError, "HYBRID_BATCH_ENDPOINT"):
            runner.run(self.manifest, self.input, self.output)

    @patch.dict("os.environ", HYBRID_BATCH_ENDPOINT="http://localhost/v1/", HYBRID_BATCH_MODEL="test")
    def test_synthetic_twenty_item_batch(self):
        self.setup_job(range(20))
        calls = []

        def transport(endpoint, model, messages, timeout):
            calls.append((endpoint, model, messages, timeout))
            return '{"ok":true}'

        result = runner.run(self.manifest, self.input, self.output, transport=transport)
        self.assertEqual((result["accepted"], result["escalated"], result["attempts"]), (20, 0, 20))
        self.assertEqual(len(calls), 20)
        self.assertEqual(calls[0][:2], ("http://localhost/v1", "test"))
        with patch.dict("os.environ", HYBRID_BATCH_MODEL="changed"):
            with self.assertRaisesRegex(runner.RunnerError, "differ from checkpoint"):
                runner.run(self.manifest, self.input, self.output, transport=transport)
        self.assertEqual(len((self.output / "accepted.jsonl").read_text().splitlines()), 20)

    def test_invalid_once_then_valid_retries_with_error(self):
        self.setup_job(["x"])
        calls = []

        def transport(*args):
            calls.append(args[2])
            return '{"wrong":true}' if len(calls) == 1 else '{"ok":true}'

        result = runner.run(self.manifest, self.input, self.output, transport=transport)
        self.assertEqual(result["attempts"], 2)
        self.assertEqual(result["validation_failures"], 1)
        self.assertIn("missing required key", calls[1][-1]["content"])

    def test_persistent_failure_escalates_after_exactly_two_calls(self):
        self.setup_job(["x"])
        calls = []

        def transport(*args):
            calls.append(1)
            return "not json"

        result = runner.run(self.manifest, self.input, self.output, transport=transport)
        self.assertEqual((result["escalated"], result["attempts"], len(calls)), (1, 2, 2))
        exception = json.loads((self.output / "exceptions.jsonl").read_text())
        self.assertEqual(exception["status"], "escalated")

    def test_resume_skips_accepted_rows(self):
        self.setup_job(["x", "y"])
        calls = []

        def transport(*args):
            calls.append(1)
            if '"input": "y"' in args[2][1]["content"]:
                raise runner.RunnerError("simulated interruption")
            return '{"ok":true}'

        with self.assertRaises(runner.RunnerError):
            runner.run(self.manifest, self.input, self.output, transport=transport)
        checkpoint = json.loads((self.output / "checkpoint.json").read_text())
        self.assertEqual(checkpoint["items"]["0"]["status"], "accepted")

        def resumed(*args):
            calls.append(1)
            return '{"ok":true}'

        result = runner.run(self.manifest, self.input, self.output, transport=resumed)
        self.assertEqual(result["accepted"], 2)
        self.assertEqual(len(calls), 3)

    def test_dry_run_and_fingerprint_protection(self):
        self.setup_job(["x"])
        result = runner.run(self.manifest, self.input, self.output, dry_run=True)
        self.assertEqual(result, {"dry_run": True, "items": 1, "pending": 1})
        runner.run(self.manifest, self.input, self.output, transport=lambda *args: '{"ok":true}')
        self.input.write_text('{"id":"0","input":"changed"}\n')
        with self.assertRaisesRegex(runner.RunnerError, "differ from checkpoint"):
            runner.run(self.manifest, self.input, self.output, dry_run=True)

    def test_bad_rows_and_duplicate_ids_rejected(self):
        self.setup_job(["x"])
        self.input.write_text('{"id":"a","input":1}\n{"id":"a","input":2}\n')
        with self.assertRaisesRegex(runner.RunnerError, "unique"):
            runner.run(self.manifest, self.input, self.output, dry_run=True)

    def test_invalid_rules_rejected_in_dry_run(self):
        self.setup_job(["x"], validation={"required_keys": ["ok"]})
        with self.assertRaisesRegex(runner.RunnerError, "require validation.type"):
            runner.run(self.manifest, self.input, self.output, dry_run=True)
        self.setup_job(["x"], timeout_seconds=0)
        with self.assertRaisesRegex(runner.RunnerError, "positive"):
            runner.run(self.manifest, self.input, self.output, dry_run=True)

    def test_transport_error_aborts_without_retry_or_exception_record(self):
        self.setup_job(["x"])
        calls = []

        def unavailable(*args):
            calls.append(1)
            raise runner.RunnerError("endpoint unavailable")

        with self.assertRaisesRegex(runner.RunnerError, "endpoint unavailable"):
            runner.run(self.manifest, self.input, self.output, transport=unavailable)
        self.assertEqual(len(calls), 1)

    def test_output_field_must_match_input_field(self):
        self.setup_job([{"filename": "a.md", "text": "hello"}], validation={
            "type": "object", "required_keys": ["filename", "content"],
            "matches_input": {"filename": "filename"}})
        result = runner.run(self.manifest, self.input, self.output,
                            transport=lambda *args: '{"filename":"b.md","content":"rewritten"}')
        self.assertEqual((result["accepted"], result["escalated"]), (0, 1))


if __name__ == "__main__":
    unittest.main()
