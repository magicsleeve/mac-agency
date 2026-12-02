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


    # ------------------------------------------------------------ 내려받은 앱 (bundle)

    def test_hook_command_prefers_swift_binary(self):
        module = hooks.load("codex/v0_172")
        with patch.object(install, "SWIFT_HOOK", Path(self.home.name) / "missing"):
            self.assertIn("bin/macagency-hook --hook codex/v0_172", install.command(module, "Stop"))
        swift = Path(self.home.name) / "core/.build/macagency-hook"
        swift.parent.mkdir(parents=True)
        swift.write_text("", encoding="utf-8")
        with patch.object(install, "SWIFT_HOOK", swift):
            self.assertIn(".build/macagency-hook --hook codex/v0_172 --event Stop", install.command(module, "Stop"))

    def test_bundle_refused_in_repository(self):
        with self.assertRaises(install.ConfigurationError):
            install.bundle_setup(False, emit=lambda line: None)

    def test_bundle_copies_app_then_installs_from_the_copy(self):
        downloaded = Path(self.home.name) / "Downloads/MacAgency.app"
        (downloaded / "Contents").mkdir(parents=True)
        calls = []

        def fake_run(args, **_):
            calls.append(list(args))
            if args[0] == "/usr/bin/ditto":
                Path(args[2], "Contents").mkdir(parents=True, exist_ok=True)
            return install.subprocess.CompletedProcess(args, 0, stdout="✓ claude 설치함\n", stderr="")
        lines = []
        with patch.object(install, "BUNDLED", True), patch.object(install, "APP", downloaded), \
                patch.object(install.subprocess, "run", side_effect=fake_run):
            self.assertTrue(install.bundle_setup(True, emit=lines.append))
        target = install.installed_app()
        self.assertEqual(calls[0], ["/usr/bin/ditto", str(downloaded), str(target)])
        self.assertEqual(calls[1], ["/usr/bin/xattr", "-dr", "com.apple.quarantine", str(target)])
        # 훅이 복사본 안의 경로를 가리키도록 복사본의 install.py로 2단계를 돌린다
        self.assertEqual(calls[2][1:], [str(target / "Contents/Resources/runtime/install.py"), "bundle", "--statusline"])
        self.assertIn("✓ claude 설치함", lines)

    def test_bundle_in_installed_copy_restarts_existing_login_item(self):
        installed = install.installed_app()
        installed.mkdir(parents=True)
        install.launch_agent_path().parent.mkdir(parents=True)
        install.launch_agent_path().write_text("old", encoding="utf-8")
        with patch.object(install, "BUNDLED", True), patch.object(install, "APP", installed.resolve()), \
                patch.object(install, "_login_path"), \
                patch.object(install.subprocess, "run"), \
                patch.object(install, "_install_steps", return_value=True) as steps:
            self.assertTrue(install.bundle_setup(False, emit=lambda line: None))
        self.assertEqual(steps.call_args.kwargs["app_operation"], "restart")  # 업데이트: 새 앱으로 다시 시작
        self.assertFalse(steps.call_args.kwargs["statusline_required"])

    # ------------------------------------------------------------ setup

    def run_setup(self, *, tools=True, build_code=0, dry_run=False, statusline=False):
        lines = []
        done = install.subprocess.CompletedProcess([], build_code, stdout="build output", stderr="")
        with patch.object(install, "developer_tools", return_value=tools), \
                patch.object(install.subprocess, "run") as run, \
                patch.object(install, "_run", return_value=done) as build, \
                patch.object(install, "app", return_value={"status": "installed"}) as app, \
                patch.object(install, "doctor", return_value=[]), \
                patch.object(install, "register_mcp", return_value="registered"), \
                patch.object(install, "APP", Path(self.home.name) / "MacAgency.app"), \
                patch("macagency.versions.detect", fake_detect("0.172.0")):
            ok = install.setup(("codex",), dry_run, statusline, emit=lines.append)
        return ok, "\n".join(lines), run, build, app

    def test_setup_without_developer_tools_opens_installer_and_stops(self):
        ok, out, run, build, app = self.run_setup(tools=False)
        self.assertFalse(ok)
        self.assertIn("Command Line Tools", out)
        self.assertEqual(run.call_args.args[0], ["/usr/bin/xcode-select", "--install"])
        build.assert_not_called()
        app.assert_not_called()
        self.assertFalse(self.settings(".codex/hooks.json").exists())

    def test_setup_stops_when_build_fails(self):
        ok, out, _, build, app = self.run_setup(build_code=1)
        self.assertFalse(ok)
        self.assertIn("core/build.sh 실패", out)  # 첫 빌드(Swift 훅)에서 멈춘다
        self.assertIn("build output", out)
        self.assertEqual(build.call_count, 1)
        app.assert_not_called()
        self.assertFalse(self.settings(".codex/hooks.json").exists())

    def test_setup_builds_tests_and_installs(self):
        ok, out, _, build, app = self.run_setup()
        self.assertTrue(ok, out)
        scripts = [call.args[0][0] for call in build.call_args_list]
        self.assertEqual([s.rsplit("/", 2)[-2] + "/" + s.rsplit("/", 1)[-1] for s in scripts[:3]],
                         ["core/build.sh", "app/build.sh", "notifier/build.sh"])
        self.assertEqual(build.call_args_list[3].args[0][1:], ["-m", "unittest", "-q"])
        self.assertTrue(install.installed_commands(self.read(".codex/hooks.json"), "grouped"))
        app.assert_called_once_with("install", False)
        self.assertIn("AgentNotifier", out)
        self.assertFalse(self.settings(".claude/settings.json").exists())  # --statusline 없이는 건드리지 않는다

    def test_setup_dry_run_builds_and_writes_nothing(self):
        ok, out, run, build, app = self.run_setup(dry_run=True, statusline=True)
        self.assertTrue(ok, out)
        build.assert_not_called()
        run.assert_not_called()
        app.assert_not_called()  # 아직 빌드되지 않은 앱
        self.assertFalse(self.settings(".codex/hooks.json").exists())
        self.assertFalse(self.settings(".claude/settings.json").exists())
        self.assertEqual(manifest.load()["agents"], {})

    def test_setup_reports_existing_statusline_without_overwriting(self):
        self.write(".claude/settings.json", {"statusLine": {"type": "command", "command": "my-line"}})
        ok, out, *_ = self.run_setup(statusline=True)
        self.assertFalse(ok)
        self.assertIn("이미 다른 상태표시줄", out)
        self.assertEqual(self.read(".claude/settings.json")["statusLine"]["command"], "my-line")


    # ------------------------------------------------------------ MCP 등록

    def test_install_registers_mcp_and_uninstall_removes_it(self):
        calls = []

        def fake(args, **_):
            calls.append(args)
            registered = any(c[2] == "add" for c in calls)
            out = install.MCP if args[2] == "get" and registered else ""
            return install.subprocess.CompletedProcess(args, 0 if (args[2] != "get" or registered) else 1, out, "")

        with patch("macagency.versions.detect", fake_detect("0.172.0")), patch.object(install, "_mcp_run", side_effect=fake):
            first = install.install_agent("codex", False, False, None)
            again = install.install_agent("codex", False, False, None)
            self.assertEqual((first["mcp"], again["mcp"]), ("registered", "unchanged"))
            self.assertIn(["/usr/bin/true", "mcp", "add", "macagency", "--", install.MCP, "--agent", "codex"], calls)
            self.assertEqual(manifest.load()["agents"]["codex"]["mcp"], "unchanged")
            self.assertEqual(install.uninstall_agent("codex", False)["mcp"], "removed")
            self.assertIn(["/usr/bin/true", "mcp", "remove", "macagency"], calls)

    def test_mcp_uses_user_scope_for_claude_and_skips_antigravity(self):
        self.assertEqual(install._mcp_cli("claude", "claude", "add")[:6], ["claude", "mcp", "add", "--scope", "user", "macagency"])
        self.assertEqual(install.register_mcp("antigravity", "/usr/bin/true", False), "skipped")

    def test_uninstall_leaves_foreign_mcp_server_alone(self):
        manifest_record = manifest.load()
        manifest_record["agents"]["codex"] = {"binary": "/usr/bin/true", "config": str(self.settings(".codex/hooks.json"))}
        manifest.save(manifest_record)
        done = install.subprocess.CompletedProcess([], 0, "command: someone-else", "")
        with patch.object(install, "_mcp_run", return_value=done) as run:
            self.assertEqual(install.uninstall_agent("codex", False)["mcp"], "absent")
        self.assertNotIn("remove", [call.args[0][2] for call in run.call_args_list])


if __name__ == "__main__":
    unittest.main()
