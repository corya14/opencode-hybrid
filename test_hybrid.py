import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import hybrid


class InstallerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.target = self.root / "config with spaces" / "opencode"
        self.settings = self.root / "settings.json"
        self.settings.write_text('{"provider":"edge","model":"test","worker_variant":""}')
        self.args = ["install", "--settings", str(self.settings)]

    def run_cli(self, *args, assist=False):
        with patch.dict(os.environ, XDG_CONFIG_HOME=str(self.target.parent)), \
                patch("sys.argv", self.args + list(args)), \
                contextlib.redirect_stdout(io.StringIO()) as output, contextlib.redirect_stderr(io.StringIO()):
            hybrid.main(assist)
            return output.getvalue()

    def test_preview_and_repeat(self):
        self.run_cli("--dry-run")
        self.assertFalse(self.target.exists())
        self.run_cli()
        for name, suffix in [("worker", ""), ("verifier", "#high"), ("local", "")]:
            text = (self.target / "agents" / (name + ".md")).read_text()
            self.assertIn(f'model: "edge/test{suffix}"', text)
        self.run_cli()
        self.assertFalse((self.target.parent / "hybrid-backups").exists())

    def configure_basalt(self, contexts):
        settings = hybrid.load(self.settings)
        settings.update(endpoint="http://localhost:1235/v1", basalt_contexts=contexts)
        self.settings.write_text(json.dumps(settings))

    @patch("hybrid.HTTPConnection")
    def test_basalt_picker_and_active_limits(self, connection):
        contexts = [65536, 106496, 135168, 262144]
        self.configure_basalt(contexts)
        response = connection.return_value.getresponse.return_value
        response.status = 200
        row = {"id": "test", "status": {"value": "loaded"}, "context_length": 135168}
        response.read.return_value = json.dumps({"data": [row]}).encode()
        self.assertIn("132k", self.run_cli("--dry-run"))
        connection.return_value.request.assert_called_once_with(
            "GET", "/v1/models", headers={"Accept": "application/json"})
        self.assertFalse(self.target.exists())
        self.run_cli()
        path = self.target / hybrid.CONFIG
        config = hybrid.load(path)
        models = config["providers"]["edge"]["models"]
        self.assertEqual(len(models), 5)
        for size in contexts:
            entry = models[f"test-{size // 1024}k"]
            self.assertEqual(entry["modelID"], "test")
            self.assertEqual(entry["limit"], dict(context=size, input=size, output=32768))
        self.assertEqual(models["test"]["limit"], models["test-132k"]["limit"])
        self.assertIn('model: "edge/test"', (self.target / "agents/worker.md").read_text())
        self.run_cli()
        self.assertFalse((self.target.parent / "hybrid-backups").exists())
        row["context_length"] = 65536
        response.read.return_value = json.dumps({"data": [row]}).encode()
        self.run_cli()
        models["test"]["limit"] = models["test-64k"]["limit"]
        self.assertEqual(hybrid.load(path), config)

    @patch("hybrid.HTTPConnection")
    def test_basalt_fails_closed(self, connection):
        self.configure_basalt([65536])
        response = connection.return_value.getresponse.return_value
        response.status = 200
        row = {"id": "test", "status": {"value": "loaded"}, "context_length": 65536}
        for rows in ([], [row, row], [dict(row, id="other")], [dict(row, status={"value": "loading"})],
                     [dict(row, context_length=8192)], [dict(row, context_length=None)]):
            response.read.return_value = json.dumps({"data": rows}).encode()
            with self.assertRaises(SystemExit):
                self.run_cli()
        connection.return_value.request.side_effect = ConnectionRefusedError
        with self.assertRaises(SystemExit):
            self.run_cli()
        self.assertFalse(self.target.exists())

    @patch("hybrid.HTTPConnection")
    def test_basalt_opt_in_validation(self, connection):
        for invalid in ("64k", [65536, 65536], [32768], [65537], [True]):
            self.configure_basalt(invalid)
            with self.assertRaises(SystemExit):
                self.run_cli()
        self.configure_basalt([])
        self.run_cli()
        connection.assert_not_called()
        models = hybrid.load(self.target / hybrid.CONFIG)["providers"]["edge"]["models"]
        self.assertEqual(list(models), ["test"])

    @patch("hybrid.basalt_context", return_value=65536)
    def test_basalt_existing_mapping_not_overwritten(self, detect):
        self.configure_basalt([65536])
        self.target.mkdir(parents=True)
        path = self.target / hybrid.CONFIG
        original = b'{"providers":{"edge":{"models":{"test-64k":{"modelID":"other"}}}}}'
        path.write_bytes(original)
        with self.assertRaises(SystemExit):
            self.run_cli()
        self.assertEqual(path.read_bytes(), original)
        self.assertFalse((self.target / hybrid.AGENT).exists())

    def test_existing_endpoint_requires_explicit_installer_override(self):
        self.target.mkdir(parents=True)
        path = self.target / hybrid.CONFIG
        original = b'{"providers":{"edge":{"settings":{"baseURL":"http://private.example/v1"}}}}'
        path.write_bytes(original)
        preview = self.run_cli("--dry-run")
        self.assertIn("--allow-endpoint-change", preview)
        self.assertNotIn("private.example", preview)
        with patch("hybrid.subprocess.run") as run:
            for assist in (True, False):
                with self.assertRaises(SystemExit):
                    self.run_cli(assist=assist)
            with self.assertRaises(SystemExit):
                self.run_cli("--allow-endpoint-change", assist=True)
            run.assert_not_called()
        self.assertEqual(path.read_bytes(), original)
        self.assertFalse((self.target / hybrid.AGENT).exists())
        self.run_cli("--allow-endpoint-change")
        endpoint = hybrid.settings(self.settings)["endpoint"]
        self.assertEqual(hybrid.load(path)["providers"]["edge"]["settings"]["baseURL"], endpoint)
        path.write_text(path.read_text().replace(endpoint, endpoint + "/"))
        self.run_cli()

    def test_platform_commands(self):
        self.run_cli()
        verifier = (self.target / "agents/verifier.md").read_text()
        python = "python" if os.name == "nt" else "python3"
        self.assertIn(f'resource: "{python} -m unittest discover"', verifier)
        skill = (self.target / "skills/hybrid-orchestration/SKILL.md").read_text(encoding="utf-8")
        self.assertIn(hybrid.command(sys.executable, "-X", "utf8"), skill)

    def test_backup_and_merge(self):
        self.target.mkdir(parents=True)
        path = self.target / hybrid.CONFIG
        original = b'{"mcp":{"servers":{}},"providers":{"edge":{"settings":{"extra":true}}}}'
        path.write_bytes(original)
        self.run_cli()
        data = hybrid.load(path)
        self.assertTrue(data["providers"]["edge"]["settings"]["extra"])
        self.assertEqual(data["mcp"], {"servers": {}})
        backup, = (self.target.parent / "hybrid-backups").glob("*/opencode.json")
        self.assertEqual(backup.read_bytes(), original)

    def test_refuse_jsonc_and_invalid_json(self):
        self.target.mkdir(parents=True)
        for filename in ("opencode.json", "opencode.jsonc"):
            path = self.target / filename
            path.write_text("{ // comment\n}")
            with self.assertRaises(SystemExit):
                self.run_cli()
            self.assertFalse((self.target / hybrid.AGENT).exists())
            path.unlink()

    @patch("hybrid.subprocess.run")
    def test_review(self, run):
        self.run_cli()
        path = self.target / "agents/scout.md"
        original = path.read_bytes()
        path.write_bytes(original + b"private-local-note")
        with patch("builtins.input", return_value="no"):
            self.run_cli(assist=True)
        args = run.call_args.args[0]
        self.assertIn("edge/test", args)
        self.assertNotIn("private-local-note", str(args))
        self.assertNotEqual(path.read_bytes(), original)
        run.side_effect = subprocess.CalledProcessError(1, "opencode")
        with self.assertRaises(SystemExit):
            self.run_cli(assist=True)
        self.assertNotEqual(path.read_bytes(), original)
        run.side_effect = None
        with patch("builtins.input", return_value="yes"):
            self.run_cli(assist=True)
        self.assertEqual(path.read_bytes(), original)
