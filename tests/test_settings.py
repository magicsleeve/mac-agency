import json
import subprocess
import sys
import time
import unittest

from macagency import engine, menu, pending, settings
from macagency.model import Request
from tests.helpers import ROOT, TERMINAL, sandbox
from tests.test_engine import request, respond_when_pending


class SettingsTests(unittest.TestCase):
    def test_defaults_and_invalid_file(self):
        with sandbox():
            self.assertEqual(settings.load(), settings.DEFAULTS)
            settings.path().parent.mkdir(parents=True, exist_ok=True)
            settings.path().write_text(json.dumps({"schema": 1, "values": {
                "stop.timeout_minutes": 7, "stop.banner": False, "unknown": 1}}), encoding="utf-8")
            values = settings.load()
            self.assertEqual(values["stop.timeout_minutes"], 30)  # 고를 수 없는 값은 무시
            self.assertFalse(values["stop.banner"])
            settings.path().write_text(json.dumps({"schema": 99, "values": {"stop.banner": False}}), encoding="utf-8")
            self.assertTrue(settings.load()["stop.banner"])  # 모르는 schema는 기본값

    def test_set_validates_and_stores_only_changes(self):
        with sandbox():
            settings.set_value("stop.timeout_minutes", "10")
            settings.set_value("agents.codex.enabled", "false")
            with self.assertRaises(ValueError):
                settings.set_value("stop.timeout_minutes", "45")
            with self.assertRaises(ValueError):
                settings.set_value("stop.banner", "yes")
            with self.assertRaises(ValueError):
                settings.set_value("nope", "true")
            stored = json.loads(settings.path().read_text(encoding="utf-8"))
            self.assertEqual(stored, {"schema": 1, "values": {"stop.timeout_minutes": 10, "agents.codex.enabled": False}})
            settings.set_value("app.width", "460")
            with self.assertRaises(ValueError):
                settings.set_value("app.width", "500")
            self.assertEqual(settings.load()["app.width"], 460)
            self.assertEqual(settings.state()["choices"]["app.max_height"], list(settings.HEIGHT_CHOICES))
            self.assertEqual(settings.reset(), settings.DEFAULTS)

    def test_apply(self):
        values = dict(settings.DEFAULTS, **{"stop.timeout_minutes": 5, "stop.dismiss_on_return": False,
                                            "stop.queue_when_focused": True, "stop.banner": False})
        stop = Request(kind="stop", agent="claude", title="t", body="", timeout=1840)
        self.assertIsNone(settings.apply(stop, values))
        self.assertEqual((stop.timeout, stop.cancel_on_focus, stop.focus, stop.banner), (300, False, "defer", False))
        permission = Request(kind="permission", agent="claude", title="t", body="", focus="defer",
                             cancel_on_focus=False, timeout=100)
        settings.apply(permission, values)
        self.assertEqual((permission.timeout, permission.focus, permission.cancel_on_focus, permission.banner),
                         (100, "defer", False, True))  # 승인 요청의 포커스 동작은 변환기 값을 그대로 쓴다
        values["agents.claude.enabled"] = False
        self.assertEqual(settings.apply(stop, values), "disabled")

    def test_engine_respects_settings(self):
        with sandbox(output="allow") as base:
            settings.set_value("agents.codex.enabled", "false")
            result = engine.ask(request())
            self.assertEqual((result.outcome, result.reason), ("skipped", "disabled"))
            self.assertFalse((base / "notifier-args").exists())
        with sandbox(output="allow") as base:
            settings.set_value("permission.banner", "false")
            respond_when_pending("deny")
            result = engine.ask(request())
            self.assertEqual((result.outcome, result.source), ("deny", "menu"))
            self.assertFalse((base / "notifier-args").exists())  # 배너 없이 메뉴로만
        with sandbox(output="", frontmost=TERMINAL):
            settings.set_value("stop.queue_when_focused", "true")
            respond_when_pending("reply", "계속")
            result = engine.ask(request(kind="stop", actions=["reply"]))
            self.assertEqual((result.outcome, result.text), ("reply", "계속"))

    def test_cli_and_menu_state(self):
        with sandbox():
            run = lambda *args: subprocess.run([sys.executable, str(ROOT / "bin/macagency"), "settings", *args],
                                               capture_output=True, text=True, timeout=10)
            self.assertEqual(json.loads(run("set", "stop.banner", "false").stdout)["stop.banner"], False)
            self.assertEqual(run("set", "stop.banner", "maybe").returncode, 2)
            state = menu.build()["settings"]
            self.assertEqual((state["schema"], state["values"]["stop.banner"]), (1, False))
            self.assertEqual(state["timeout_choices"], list(settings.TIMEOUT_CHOICES))


class ReturnDelayTests(unittest.TestCase):
    def test_decimal_seconds(self):
        with sandbox():
            self.assertEqual(settings.load()["focus.return_delay_seconds"], 2.0)
            self.assertEqual(settings.set_value("focus.return_delay_seconds", "1.5")["focus.return_delay_seconds"], 1.5)
            self.assertEqual(settings.set_value("focus.return_delay_seconds", "0")["focus.return_delay_seconds"], 0.0)
            for bad in ("-1", "31", "abc"):
                with self.assertRaises(ValueError):
                    settings.set_value("focus.return_delay_seconds", bad)
            request = Request(kind="stop", agent="claude", title="t", body="b")
            settings.set_value("focus.return_delay_seconds", "2.5")
            settings.apply(request)
            self.assertEqual(request.focus_delay, 2.5)


if __name__ == "__main__":
    unittest.main()
