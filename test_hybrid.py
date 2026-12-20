import contextlib
import io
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
