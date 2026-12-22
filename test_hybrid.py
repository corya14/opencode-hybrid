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
        self.file = self.root / "offering.json"
        self.configure_basalt([65536])
        http = patch("hybrid.HTTPConnection")
        self.addCleanup(http.stop)
        self.response = http.start().return_value.getresponse.return_value
        self.response.status = 200
        self.row = {"id": "test", "status": {"value": "loaded"}, "context_length": 65536}
        self.response.read.return_value = json.dumps({"data": [self.row]}).encode()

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
        for name, suffix in [("worker", ""), ("verifier", "#high"), ("local", ""), ("qybrid", "")]:
            text = (self.target / "agents" / (name + ".md")).read_text()
            self.assertIn(f'model: "edge/test{suffix}"', text)
        for name in ("agents/expert", "commands/expert"):
            text = (self.target / f"{name}.md").read_text()
            self.assertIn('model: "openai/gpt-6.3-astra#medium"', text)
        self.assertIn('model: "edge/test"', (self.target / "commands/qybrid.md").read_text())
        script = (self.target / "qybrid-setup.py").read_text()
        self.assertIn('QWEN = "edge/test"', script)
        self.assertIn('PRIMARY = "openai/gpt-6.3-astra#medium"', script)
        self.assertTrue((self.target / "QYBRID.md").is_file())
        self.run_cli()
        self.assertFalse((self.target.parent / "hybrid-backups").exists())

    def test_no_dashboard(self):
        script = self.root / "ensure.py"
        script.touch()
        self.settings.write_text(json.dumps(dict(hybrid.load(self.settings), dashboard_script=str(script))))
        agents = [self.target / f"agents/{name}.md" for name in ("hybrid", "qybrid")]
        self.run_cli()
        for agent in agents:
            self.assertIn("HybridEye:", agent.read_text())

        script.unlink()
        self.settings.write_text(json.dumps(dict(hybrid.load(self.settings), dashboard_url="invalid")))
        before = self.settings.read_bytes()
        self.run_cli("--no-dashboard", "--dry-run", assist=True)
        for agent in agents:
            self.assertIn("HybridEye:", agent.read_text())
        self.run_cli("--no-dashboard")
        for agent in agents:
            self.assertNotIn("HybridEye", agent.read_text())
        self.assertEqual(self.settings.read_bytes(), before)

    def test_portable_example(self):
        example = hybrid.ROOT / "offering.example.json"
        catalog = hybrid.offering({"offering_file": str(example)})
        self.assertEqual(catalog, {
            "atomicchat-qwen4-35b-a3b-uncensored-iq4-xs": [65536, 106496, 135168, 262144],
            "qwen4-35b-a3b-nvfp4": [65536, 106496, 135168, 262144],
        })

    def test_refresh_after_alias_and_context_switch(self):
        self.settings.write_text(json.dumps(dict(hybrid.load(self.settings), batch_model="old")))
        machine = self.settings.read_bytes()
        self.run_cli()
        path = self.target / hybrid.CONFIG
        config = hybrid.load(path)
        config.update(model="custom/primary", default_agent="other")
        path.write_text(json.dumps(config))
        worker = self.target / "agents/worker.md"
        note = b'custom example:\r\nmodel: "edge/test"\r\n'
        worker.write_bytes(worker.read_bytes().replace(b'edge/test"', b'edge/test#medium"') + note)
        primary = self.target / "agents/hybrid.md"
        original = primary.read_bytes() + b"custom primary\n"
        primary.write_bytes(original)
        expert = self.target / "agents/expert.md"
        expert_original = expert.read_bytes() + b"custom expert note\n"
        expert.write_bytes(expert_original)
        self.file.write_text(json.dumps({"version": 1, "models": [
            {"id": "next", "contexts": [65536, 135168]}]}))
        self.response.read.return_value = json.dumps({"data": [
            dict(self.row, id="next", context_length=135168)]}).encode()
        args = ("--refresh-loaded", "next", "135168")
        self.run_cli(*args)
        self.assertEqual(self.settings.read_bytes(), machine)
        self.assertEqual(primary.read_bytes(), original)
        self.assertEqual(expert.read_bytes(), expert_original)
        self.assertIn(b'model: "openai/gpt-6.3-astra#medium"', expert.read_bytes())
        self.assertIn(b'QWEN = "edge/test"', (self.target / "qybrid-setup.py").read_bytes())
        self.assertIn(b'edge/next#medium"', worker.read_bytes())
        self.assertTrue(worker.read_bytes().endswith(note))
        for name in ("agents/local", "agents/scout", "agents/verifier", "agents/gmail",
                     "agents/unsubscribe", "agents/hybrid-update", "agents/qybrid",
                     "commands/local", "commands/scout", "commands/qybrid"):
            data = (self.target / f"{name}.md").read_bytes()
            self.assertIn(b'model: "edge/next', data)
            self.assertNotIn(b"edge/test", data)
        runner = self.target / "skills/hybrid-orchestration/runner.py"
        self.assertIn(b'DEFAULT_MODEL = "next"', runner.read_bytes())
        config = hybrid.load(path)
        self.assertEqual((config["model"], config["default_agent"]), ("custom/primary", "other"))
        models = config["providers"]["edge"]["models"]
        self.assertEqual(models["next"]["limit"]["context"], 135168)
        self.assertEqual(models["next-64k"]["modelID"], "next")
        self.assertIn("test", models)
        self.assertIn("Already up to date.", self.run_cli(*args))
        self.response.read.return_value = json.dumps({"data": [dict(self.row, id="next")]}).encode()
        self.run_cli("--refresh-loaded", "next", "65536")
        self.assertEqual(hybrid.load(path)["providers"]["edge"]["models"]["next"]["limit"]["input"], 65536)

    def test_refresh_stale_load_or_custom_guard_fails_before_writes(self):
        for alias, size in (("wrong", "65536"), ("test", "135168"), ("", "65536")):
            with self.assertRaises(SystemExit):
                self.run_cli("--refresh-loaded", alias, size)
        self.assertFalse(self.target.exists())
        self.run_cli("--refresh-loaded", "test", "65536")
        gmail = self.target / "agents/gmail.md"
        gmail.write_bytes(gmail.read_bytes().replace(b"active model", b"modified guard"))
        with self.assertRaises(SystemExit):
            self.run_cli("--refresh-loaded", "test", "65536")
        self.assertFalse((self.target.parent / "hybrid-backups").exists())

    def test_refresh_cannot_change_endpoints(self):
        args = ("--refresh-loaded", "test", "65536")
        with self.assertRaises(SystemExit):
            self.run_cli(*args, "--allow-endpoint-change")
        self.run_cli(*args)
        runner = self.target / "skills/hybrid-orchestration/runner.py"
        original = runner.read_bytes()
        for key in (b"DEFAULT_ENDPOINT", b"DEFAULT_MODEL"):
            custom = original.replace(key, b"CUSTOM")
            runner.write_bytes(custom)
            with self.assertRaises(SystemExit):
                self.run_cli(*args)
            self.assertEqual(runner.read_bytes(), custom)
        runner.write_bytes(original)
        path = self.target / hybrid.CONFIG
        before = path.read_bytes().replace(b"localhost", b"another-host")
        path.write_bytes(before)
        with self.assertRaises(SystemExit):
            self.run_cli(*args)
        self.assertEqual(path.read_bytes(), before)
        self.assertFalse((self.target.parent / "hybrid-backups").exists())

    def configure_basalt(self, contexts):
        settings = hybrid.load(self.settings)
        settings.update(endpoint="http://localhost:1235/v1", offering_file=self.file.name)
        self.file.write_text(json.dumps({"version": 1, "models": [{"id": "test", "contexts": contexts}]}))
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
    def test_offering_validation(self, connection):
        for invalid in ("64k", [], [65536, 65536], [65537], [True]):
            self.configure_basalt(invalid)
            with self.assertRaises(SystemExit):
                self.run_cli()
        row = {"id": "test", "contexts": [65536]}
        for data in ({}, {"version": True, "models": [row]}, {"version": 2, "models": [row]},
                     {"version": 1, "models": []}, {"version": 1, "models": [row, row]},
                     {"version": 1, "models": [row, dict(row, id="test-64k")]},
                     {"version": 1, "models": [dict(row, id='bad"alias')]}):
            self.file.write_text(json.dumps(data))
            with self.assertRaises(SystemExit):
                self.run_cli("--dry-run")
        connection.assert_not_called()
        self.assertFalse(self.target.exists())

    @patch("hybrid.subprocess.run")
    def test_live_required_even_for_legacy_settings(self, run):
        self.settings.write_text('{"basalt_contexts":[65536]}')
        run.side_effect = subprocess.TimeoutExpired("client", 15)
        for assist in (True, False):
            with self.assertRaises(SystemExit):
                self.run_cli(assist=assist)
        self.assertFalse(self.target.exists())
        run.side_effect = None
        run.return_value.stdout = b'{"profiles":["fake / 64k"]}'
        with self.assertRaises(SystemExit):
            self.run_cli("--dry-run")
        run.return_value.stdout = self.file.read_bytes()
        self.run_cli()
        self.assertEqual(run.call_args.args[0], [sys.executable, "-I",
                         str(hybrid.ROOT.parent / "bapepper" / "bapepper"), "list", "--json"])
        self.assertIn('"basalt/test"', (self.target / "agents/local.md").read_text())
        run.reset_mock()
        self.run_cli("--offering", str(self.file))
        run.assert_not_called()

    def test_auto_selection_and_pin(self):
        self.configure_basalt([32768, 65536])
        with self.assertRaises(SystemExit):
            self.run_cli()
        self.file.write_text(json.dumps({"version": 1, "models": [
            {"id": alias, "contexts": [65536]} for alias in ("test", "other")]}))
        self.response.read.return_value = json.dumps({"data": [self.row, dict(self.row, id="other")]}).encode()
        settings = hybrid.load(self.settings)
        self.settings.write_text(json.dumps(dict(settings, model="")))
        with self.assertRaises(SystemExit):
            self.run_cli()
        self.assertFalse(self.target.exists())
        self.settings.write_text(json.dumps(settings))
        self.run_cli()
        models = hybrid.load(self.target / hybrid.CONFIG)["providers"]["edge"]["models"]
        self.assertEqual(set(models), {"test", "test-64k"})

    def test_client_script_refresh_and_failure(self):
        client = self.root / "test client"
        client.write_text(
            "import pathlib, sys\n"
            "assert sys.argv[1:] == ['list', '--json']\n"
            "print(pathlib.Path(__file__).with_name('offering.json').read_text())\n")
        self.settings.write_text(json.dumps({"bapepper": client.name}))
        self.run_cli()
        config = self.target / hybrid.CONFIG
        runner = self.target / "skills/hybrid-orchestration/runner.py"
        self.assertIn('DEFAULT_MODEL = "test"', runner.read_text(encoding="utf-8"))
        self.file.write_text(json.dumps({"version": 1, "models": [
            {"id": "test", "contexts": [106496, 65536]}]}))
        self.run_cli()
        models = hybrid.load(config)["providers"]["basalt"]["models"]
        self.assertEqual(models["test-104k"]["name"], "test · 104k")
        before = config.read_bytes()
        self.file.unlink()
        for assist in (True, False):
            with self.assertRaises(SystemExit):
                self.run_cli(assist=assist)
        self.assertEqual(config.read_bytes(), before)

    def test_basalt_existing_mapping_not_overwritten(self):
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

    def test_stale_review_writes_nothing(self):
        self.target.mkdir(parents=True)
        path = self.target / hybrid.CONFIG
        path.write_bytes(b'{"changed":true}')
        with self.assertRaisesRegex(ValueError, "Target changed"):
            hybrid.apply(self.target, {hybrid.CONFIG: (b'{}', b'{"new":true}')})
        self.assertEqual(path.read_bytes(), b'{"changed":true}')
        self.assertFalse((self.target.parent / "hybrid-backups").exists())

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
