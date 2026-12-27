import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PY = "/usr/bin/python3"
OBSERVE = ROOT / "tools/probe/observe.py"
HOOKS = ROOT / "tools/probe/hooks.py"


class ProbeTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)

    def observe(self, data, log=None):
        log = log or self.dir / "log.jsonl"
        run = subprocess.run([PY, OBSERVE], input=data, capture_output=True,
                             env={**os.environ, "DESKBAR_PROBE_LOG": str(log)})
        self.assertEqual((run.returncode, run.stdout, run.stderr), (0, b"", b""))
        return log

    def hooks(self, action, path, *extra):
        return subprocess.run([PY, HOOKS, action, "--settings", path, *extra],
                              capture_output=True, text=True)

    def test_records_metadata_without_content(self):
        log = self.observe(json.dumps({
            "hook_event_name": "PermissionRequest", "session_id": "s1",
            "tool_name": "Bash", "tool_input": {"command": "echo SECRET"},
            "prompt": "SECRET", "tool_response": "SECRET", "error": "SECRET",
            "cwd": "/SECRET/project", "transcript_path": "/SECRET/t",
        }).encode())
        text = log.read_text()
        self.assertNotIn("SECRET", text)
        entry = json.loads(text)
        self.assertEqual(entry["session_id"], "s1")
        self.assertEqual(entry["tool_input_keys"], ["command"])
        self.assertEqual(log.stat().st_mode & 0o777, 0o600)

    def test_bad_input_and_unwritable_log_are_silent(self):
        for data in (b"", b"not json", b"[]", b"\xff"):
            self.observe(data)
        self.observe(b"{}", log=Path("/dev/null/nope"))

    def test_install_and_uninstall_preserve_other_settings(self):
        path = self.dir / "settings.json"
        original = {"other": 1, "hooks": {
            "Stop": [{"hooks": [{"type": "command", "command": "mine"}]}],
            "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "guard"}]}],
        }}
        path.write_text(json.dumps(original))
        self.hooks("install", path)
        self.assertEqual(json.loads(path.read_text()), original)  # preview only
        self.assertEqual(self.hooks("install", path, "--apply").returncode, 0)
        once = json.loads(path.read_text())
        self.assertEqual(once["hooks"]["Stop"][0], original["hooks"]["Stop"][0])
        self.assertEqual(len(once["hooks"]["Stop"]), 2)
        self.assertIn("No change", self.hooks("install", path, "--apply").stdout)
        self.hooks("uninstall", path, "--apply")
        self.assertEqual(json.loads(path.read_text()), original)

    def test_malformed_settings_are_left_alone(self):
        path = self.dir / "settings.json"
        for text in ("{broken", "[]", '{"hooks": []}'):
            path.write_text(text)
            result = self.hooks("install", path, "--apply")
            self.assertNotEqual(result.returncode, 0, text)
            self.assertEqual(path.read_text(), text)


if __name__ == "__main__":
    unittest.main()
