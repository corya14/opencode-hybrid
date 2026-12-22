import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import hybrid


class InstallTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve() / "config"
        self.config = self.root / "opencode.json"

    def install(self, *args):
        with patch("sys.argv", ["hybrid", "--config-dir", str(self.root), *args]), patch("builtins.print"):
            hybrid.main()

    def test_standalone(self):
        self.install("--dry-run")
        self.assertFalse(self.root.exists())
        self.install()
        self.assertEqual(json.loads(self.config.read_text())["default_agent"], "hybrid")
        self.assertIn("local/unconfigured", (self.root / "agents/worker.md").read_text())
        self.assertNotIn("model:", (self.root / "commands/scout.md").read_text())
        with patch.object(hybrid, "apply") as apply:
            self.install()
            apply.assert_not_called()

    def test_extensions_survive(self):
        self.root.mkdir()
        config = {"agents": {"custom": {"model": "example/test"}},
                  "instructions": ["extra.md"], "model": "other/cloud", "default_agent": "custom",
                  "providers": {"example": {"settings": {"baseURL": "http://localhost:1234/v1"}}}}
        self.config.write_text(json.dumps(config))
        self.install("--local", "example/test")
        updated = json.loads(self.config.read_text())
        for key, value in config.items():
            self.assertEqual(updated[key], value)
        self.assertEqual(len(updated["permissions"]), 1)
        runner = self.root / "skills/hybrid-orchestration/runner.py"
        self.assertIn('DEFAULT_ENDPOINT = "http://localhost:1234/v1"', runner.read_text())
        self.assertIn('DEFAULT_MODEL = "test"', runner.read_text())
        scout = self.root / "agents/scout.md"
        changed = scout.read_bytes().replace(b"example/test", b"new/agent") + b"custom"
        scout.write_bytes(changed)
        self.install()
        self.assertEqual(scout.read_bytes(), changed)
        self.install("--replace-templates")
        self.assertIn(b"new/agent", scout.read_bytes())
        self.assertNotIn(b"custom", scout.read_bytes())
        self.assertIn(changed, [p.read_bytes() for p in self.root.parent.glob("hybrid-backups/*/agents/scout.md")])

    def test_no_writes_on_error(self):
        for args in [("--primary", "bad"), ("--endpoint", "http://user:pass@localhost")]:
            with self.assertRaises(SystemExit):
                self.install(*args)
        self.assertFalse(self.root.exists())
        self.root.mkdir()
        self.config.with_suffix(".jsonc").touch()
        with self.assertRaises(SystemExit):
            self.install()
        self.assertFalse(self.config.exists())

    def test_reject_symlink(self):
        self.root.mkdir()
        self.config.symlink_to(self.root.parent / "elsewhere")
        with self.assertRaises(SystemExit):
            self.install()
        self.assertFalse((self.root.parent / "elsewhere").exists())

    def test_stale_plan(self):
        self.root.mkdir()
        self.config.write_bytes(b"{}")
        with self.assertRaises(ValueError):
            hybrid.apply(self.root, {hybrid.CONFIG: (None, b"replace")})
        self.assertEqual(self.config.read_bytes(), b"{}")

    def test_template_upgrade_cannot_redirect_batch_implicitly(self):
        self.install("--local", "edge/test", "--endpoint", "http://localhost:8000/v1")
        config = json.loads(self.config.read_bytes())
        config["providers"] = {"edge": {"settings": {"baseURL": "http://localhost:8001/v1"}}}
        self.config.write_text(json.dumps(config))
        with self.assertRaises(SystemExit):
            self.install("--replace-templates")
        self.install("--replace-templates", "--endpoint", "http://localhost:8001/v1")
        self.assertIn("http://localhost:8001/v1",
                      (self.root / "skills/hybrid-orchestration/runner.py").read_text())

    def test_platform_and_role_bindings(self):
        self.install("--primary", "cloud/main#medium", "--local", "edge/test")
        for name, expected in {"expert": "cloud/main#medium", "worker": "edge/test#high",
                               "verifier": "edge/test#high", "gmail": "edge/test"}.items():
            self.assertEqual(hybrid.binding(self.root, name), expected)
        self.assertIn("active model is not edge/test,", (self.root / "agents/gmail.md").read_text())
        interpreter = "python" if os.name == "nt" else "python3"
        self.assertIn(f'resource: "{interpreter} -m unittest discover"',
                      (self.root / "agents/verifier.md").read_text())
        self.assertIn(hybrid.command(sys.executable, "-X", "utf8"),
                      (self.root / "skills/hybrid-orchestration/SKILL.md").read_text(encoding="utf-8"))

    def test_review_only_sends_summary_and_requires_consent(self):
        self.root = self.root.parent / "opencode"
        self.install("--local", "edge/test")
        scout = self.root / "agents/scout.md"
        scout.write_bytes(scout.read_bytes() + b"private-local-note")
        with patch.dict(os.environ, XDG_CONFIG_HOME=str(self.root.parent)), \
                patch("sys.argv", ["update", "--replace-templates"]), \
                patch("hybrid.subprocess.run") as run, patch("builtins.print"), \
                patch("builtins.input", side_effect=["no", "yes"]):
            hybrid.main(assist=True)
            self.assertIn("edge/test", run.call_args.args[0])
            self.assertNotIn("private-local-note", str(run.call_args))
            self.assertIn(b"private-local-note", scout.read_bytes())
            hybrid.main(assist=True)
            self.assertNotIn(b"private-local-note", scout.read_bytes())


if __name__ == "__main__":
    unittest.main()
