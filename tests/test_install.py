import json
import os
import plistlib
import tempfile
import unittest
import unittest.mock
from pathlib import Path
from unittest.mock import patch

import install
from macagency import hooks, manifest
from macagency.hooks.copilot import v1_0 as copilot
from tests.helpers import sandbox

CLAUDEBAR = "/usr/bin/python3 /Users/x/claudebar/permission_hook.py"


def fake_detect(version):
    return lambda agent: {"binary": "/usr/bin/true", "version": version, "fingerprint": "fp-" + str(version)}


class InstallTests(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.env = patch.dict(os.environ, {"HOME": self.home.name})
        self.env.start()
        self.sandbox = sandbox()
        self.base = self.sandbox.__enter__()

    def tearDown(self):
        self.sandbox.__exit__(None, None, None)
        self.env.stop()
        self.home.cleanup()

    def settings(self, relative):
        return Path(self.home.name) / relative

    def write(self, relative, data):
        path = self.settings(relative)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data), encoding="utf-8")

    def read(self, relative):
        return json.loads(self.settings(relative).read_text(encoding="utf-8"))

    def test_install_pins_version_specific_hook_and_preserves_others(self):
        self.write(".codex/hooks.json", {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "other"}]}]},
                                         "keep": True})
        with patch("macagency.versions.detect", fake_detect("0.172.0")):
            [result] = [install.install_agent("codex", False, False, None)]
            again = install.install_agent("codex", False, False, None)
        self.assertEqual((result["status"], result["hook"]), ("written", "codex/v0_172"))
        self.assertEqual(again["status"], "unchanged")
        data = self.read(".codex/hooks.json")
        self.assertTrue(data["keep"])
        commands = [h["command"] for g in data["hooks"]["Stop"] for h in g["hooks"]]
        self.assertEqual(commands[0], "other")
        self.assertTrue(commands[1].endswith("--hook codex/v0_172 --event Stop"))
        self.assertEqual(len(list(self.settings(".codex").glob("hooks.json.*.bak"))), 1)
        record = manifest.load()["agents"]["codex"]
        self.assertEqual((record["hook"], record["agent_version"], record["fingerprint"]),
                         ("codex/v0_172", "0.172.0", "fp-0.172.0"))

    def test_reinstall_replaces_older_macagency_commands(self):
        self.write(".codex/hooks.json", {"hooks": {"Stop": [{"hooks": [
            {"type": "command", "command": "/old/bin/macagency-hook --agent codex --event Stop"}]}]}})
        with patch("macagency.versions.detect", fake_detect("0.172.0")):
            install.install_agent("codex", False, False, None)
        commands = install.installed_commands(self.read(".codex/hooks.json"), "grouped")
        self.assertEqual(len(commands), len(hooks.installed_events(hooks.load("codex/v0_172"))))
        self.assertTrue(all("--hook codex/v0_172" in c for c in commands))

    def test_unsupported_version_is_refused(self):
        with patch("macagency.versions.detect", fake_detect("9.0.0")):
            result = install.install_agent("codex", False, False, None)
        self.assertEqual(result["status"], "unsupported-version")
        self.assertFalse(self.settings(".codex/hooks.json").exists())

    def test_claudebar_refused_then_replaced(self):
        self.write(".claude/settings.json", {"model": "x", "hooks": {
            "PermissionRequest": [{"hooks": [{"type": "command", "command": CLAUDEBAR, "timeout": 1900}]}],
            "Stop": [{"hooks": [{"type": "command", "command": CLAUDEBAR, "async": True}]}],
        }})
        with patch("macagency.versions.detect", fake_detect("2.1.333")):
            refused = install.install_agent("claude", False, False, None)
            replaced = install.install_agent("claude", False, True, None)
        self.assertEqual(refused["status"], "refused")
        self.assertEqual(replaced["removed"], ["claudebar:PermissionRequest", "claudebar:Stop"])
        data = self.read(".claude/settings.json")
        self.assertNotIn("claudebar", json.dumps(data))
        self.assertEqual(data["model"], "x")
        self.assertEqual(len(install.installed_commands(data, "grouped")),
                         len(hooks.installed_events(hooks.load("claude/v2_1"))))

    def test_flat_and_named_layouts_round_trip(self):
        with patch("macagency.versions.detect", fake_detect("1.0.117")):
            install.install_agent("copilot", False, False, None)
        data = self.read(".copilot/hooks/macagency.json")
        self.assertEqual(data["version"], 1)
        self.assertEqual(data["hooks"]["agentStop"][0]["timeoutSec"], copilot.EVENTS["agentStop"]["timeout"])
        self.write(".gemini/config/hooks.json", {"other-hooks": {"Stop": [{"hooks": [{"command": "x"}]}]}})
        with patch("macagency.versions.detect", fake_detect("1.5.18")):
            install.install_agent("antigravity", False, False, None)
        self.assertIn("macagency-notifications", self.read(".gemini/config/hooks.json"))
        install.uninstall_agent("antigravity", False)
        install.uninstall_agent("copilot", False)
        self.assertEqual(self.read(".gemini/config/hooks.json"), {"other-hooks": {"Stop": [{"hooks": [{"command": "x"}]}]}})
        self.assertEqual(self.read(".copilot/hooks/macagency.json"), {})
        self.assertEqual(manifest.load()["agents"], {})

    def test_dry_run_changes_nothing(self):
        with patch("macagency.versions.detect", fake_detect("0.172.0")):
            result = install.install_agent("codex", True, False, None)
        self.assertEqual(result["status"], "would-write")
        self.assertFalse(self.settings(".codex/hooks.json").exists())
        self.assertEqual(manifest.load()["agents"], {})

    def test_explicit_hook_must_match_agent(self):
        with patch("macagency.versions.detect", fake_detect("0.172.0")):
            with self.assertRaises(install.ConfigurationError):
                install.install_agent("claude", True, False, "codex/v0_172")

    def test_statusline_install_respects_existing(self):
        self.write(".claude/settings.json", {"model": "x"})
        self.assertEqual(install.statusline("install", False)["status"], "written")
        data = self.read(".claude/settings.json")
        self.assertIn("macagency-statusline", data["statusLine"]["command"])
        self.assertEqual(install.statusline("install", False)["status"], "unchanged")
        self.assertEqual(install.statusline("uninstall", False)["status"], "written")
        self.assertEqual(self.read(".claude/settings.json"), {"model": "x"})
        self.write(".claude/settings.json", {"statusLine": {"type": "command", "command": "my-line"}})
        with self.assertRaises(install.ConfigurationError):
            install.statusline("install", False)
        self.assertEqual(install.statusline("uninstall", False)["status"], "not-installed")

    def test_app_launch_agent(self):
        with patch.object(install, "APP", Path(self.home.name) / "MacAgency.app"):
            with self.assertRaises(install.ConfigurationError):
                install.app("install", True)
            binary = install.APP / "Contents/MacOS/MacAgency"
            binary.parent.mkdir(parents=True)
            binary.write_text("", encoding="utf-8")
            def fake_ditto(args, **_):  # ditto 대신 복사본 자리만 만든다
                if args[0] == "/usr/bin/ditto":
                    Path(args[2], "Contents").mkdir(parents=True, exist_ok=True)
                    Path(args[2], "Contents/Info.plist").write_bytes(
                        plistlib.dumps({"CFBundleIdentifier": install.APP_LABEL}))
                return unittest.mock.DEFAULT
            with patch.object(install.subprocess, "run", side_effect=fake_ditto) as run:
                self.assertEqual(install.app("install", True)["status"], "would-write")
                self.assertEqual(install.app("install", False)["status"], "installed")
                self.assertEqual(install.app("install", False)["status"], "unchanged")
                run.return_value.returncode = 0
                self.assertEqual(install.app("restart", False)["status"], "restarted")
                # LaunchAgent는 ~/Applications에 복사한 앱을 실행한다 (Spotlight·Launchpad에서도 다시 켤 수 있게)
                self.assertIn(str(install.installed_app() / "Contents/MacOS/MacAgency"),
                              install.launch_agent_path().read_text(encoding="utf-8"))
                self.assertIn(["/usr/bin/ditto", str(install.APP), str(install.installed_app())],
                              [call.args[0] for call in run.call_args_list])
                self.assertEqual(install.app("uninstall", False)["status"], "removed")
                self.assertFalse(install.launch_agent_path().exists())
                self.assertFalse(install.installed_app().exists())  # 복사한 앱도 지운다
                self.assertEqual(install.app("restart", False)["status"], "not-installed")
                commands = [call.args[0][1] for call in run.call_args_list]
                self.assertIn("bootstrap", commands)


if __name__ == "__main__":
    unittest.main()
