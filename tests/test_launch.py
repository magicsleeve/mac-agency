import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from macagency import launch, menu, pins, sessions, settings
from tests.helpers import ROOT, sandbox


class LaunchTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.folder.cleanup()

    def test_launch_runs_terminal_command_and_links_session(self):
        with sandbox() as base:
            marker = base / "ran.txt"
            # 터미널 대신 자리표시자 값을 파일에 적는 명령
            settings.set_value("launch.terminal", "printf '%s|%s|%s' {script} {agent} {folder} > " + str(marker))
            settings.set_value("launch.claude.command", "claude --model opus")
            record = launch.launch("claude", self.folder.name)
            for _ in range(50):
                if marker.exists() and marker.read_text():
                    break
                import time; time.sleep(0.05)
            script, agent, folder = marker.read_text().split("|")
            self.assertEqual((agent, folder), ("claude", self.folder.name))
            body = Path(script).read_text()
            self.assertIn("export MACAGENCY_LAUNCH=%s" % record["id"], body)
            self.assertIn("claude --model opus", body)
            claude = next(a for a in menu.build()["agents"] if a["id"] == "claude")
            self.assertEqual([s["id"] for s in claude["starting"]], [record["id"]])
            self.assertIn(self.folder.name, menu.build()["recent_folders"])

            # 세션 시작 훅: 실행 기록과 연결해 고정하고 '!'로
            hook = subprocess.run([sys.executable, str(ROOT / "bin/macagency-hook"), "--hook", "claude/v2_1",
                                   "--event", "SessionStart"], input=json.dumps({"session_id": "new-1", "source": "startup"}),
                                  capture_output=True, text=True, timeout=10,
                                  env=dict(os.environ, MACAGENCY_LAUNCH=record["id"]))
            self.assertEqual((hook.returncode, hook.stdout), (0, ""))
            claude = next(a for a in menu.build()["agents"] if a["id"] == "claude")
            self.assertEqual(claude["starting"], [])
            self.assertEqual([(p["session"], p["status"], p["project"]) for p in claude["pins"]],
                             [("new-1", "stop", Path(self.folder.name).name)])
            # /clear 등으로 같은 터미널에서 새 세션이 시작돼도 다시 고정된다
            with patch.dict(os.environ, {"MACAGENCY_LAUNCH": record["id"]}):
                self.assertTrue(launch.link("claude", "new-2", None))
                self.assertFalse(launch.link("codex", "new-3", None))  # 다른 에이전트는 아님
            self.assertEqual([p["session"] for p in pins.load()], ["new-1", "new-2"])

    def test_session_start_without_launch_does_nothing(self):
        with sandbox():
            with patch.dict(os.environ, {"MACAGENCY_LAUNCH": ""}):
                self.assertFalse(launch.link("claude", "x", None))
            self.assertEqual(pins.load(), [])

    def test_rejects_unknown_agent_and_folder(self):
        with sandbox():
            with self.assertRaises(ValueError):
                launch.launch("antigravity", self.folder.name)
            with self.assertRaises(ValueError):
                launch.launch("claude", "/nonexistent/folder")
            with self.assertRaises(ValueError):
                settings.set_value("launch.terminal", "  ")


if __name__ == "__main__":
    unittest.main()
