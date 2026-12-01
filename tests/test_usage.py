import json
import os
import subprocess
import sys
import time
import unittest
from calendar import timegm
from pathlib import Path
from unittest.mock import patch

from macagency import health, manifest, menu, pending, usage, versions
from macagency.model import Request
from tests.helpers import ROOT, sandbox


def write_json_lines(path, records):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")


class UsageTests(unittest.TestCase):
    def test_statusline_command_saves_rate_limits(self):
        with sandbox() as base:
            payload = {"model": {"display_name": "Opus"}, "rate_limits": {
                "five_hour": {"used_percentage": 42.4, "resets_at": 1796090000},
                "seven_day": {"used_percentage": 73.0, "resets_at": "2026-12-04T05:00:00Z"}}}
            result = subprocess.run([sys.executable, str(ROOT / "bin/macagency-statusline")], input=json.dumps(payload),
                                    text=True, capture_output=True, timeout=10, env=dict(os.environ))
            self.assertEqual(result.stdout.strip(), "Opus · 5h 42% · 7d 73%")
            rows = usage.claude()
            self.assertEqual([(r["label"], r["percent"]) for r in rows], [("세션", 42.4), ("주간", 73.0)])
            self.assertEqual(rows[0]["resets_at"], 1796090000)
            self.assertEqual(rows[1]["resets_at"], timegm((2026, 12, 4, 5, 0, 0)))

    def test_claude_without_statusline(self):
        with sandbox():
            self.assertIn("install.py statusline install", usage.claude()[0]["note"])

    def test_codex_reads_latest_rate_limits(self):
        with sandbox() as base, patch.dict(os.environ, {"CODEX_HOME": str(base / "codex")}):
            write_json_lines(base / "codex/sessions/2026/12/01/rollout-a.jsonl", [
                {"timestamp": "2026-12-01T00:00:00Z", "payload": {"type": "token_count", "rate_limits": {
                    "primary": {"used_percent": 10.0, "window_minutes": 300, "resets_at": 1},
                    "secondary": {"used_percent": 55.0, "window_minutes": 10080, "resets_at": 2}}}},
                {"timestamp": "2026-12-01T01:00:00Z", "payload": {"type": "token_count", "rate_limits": {
                    "primary": {"used_percent": 20.0, "window_minutes": 300, "resets_at": 3}, "secondary": None}}},
            ])
            rows = usage.codex()
            self.assertEqual([(r["label"], r["percent"], r["resets_at"]) for r in rows], [("세션", 20.0, 3.0)])

    def test_copilot_counts_this_month(self):
        now = timegm((2026, 12, 15, 0, 0, 0))
        with sandbox() as base, patch.dict(os.environ, {"COPILOT_HOME": str(base / "copilot")}):
            for name, total in (("s1", 1.0), ("s2", 2.5)):
                write_json_lines(base / "copilot/session-state" / name / "events.jsonl", [
                    {"type": "session.usage_checkpoint", "data": {"totalPremiumRequests": total - 0.5}},
                    {"type": "session.shutdown", "data": {"accountingSnapshot": {"totalPremiumRequestCost": total}}},
                ])
            old = base / "copilot/session-state/old/events.jsonl"
            write_json_lines(old, [{"type": "session.shutdown", "data": {"accountingSnapshot": {"totalPremiumRequestCost": 9}}}])
            os.utime(old, (now - 40 * 86400, now - 40 * 86400))
            for name in ("s1", "s2"):
                path = base / "copilot/session-state" / name / "events.jsonl"
                os.utime(path, (now - 3600, now - 3600))
            [row] = usage.copilot(now=now)
            self.assertEqual(row["value"], "이번 달 3.5회")
            self.assertEqual(row["resets_at"], timegm((2027, 1, 1, 0, 0, 0)))

    def test_menu_state_groups_pending_by_agent(self):
        with sandbox():
            request = Request(kind="permission", agent="codex", title="Codex · demo", subtitle="명령 실행", body="$ ls",
                              cwd="/tmp/demo", actions=["allow", "deny"])
            with pending.PendingRequest(request):
                state = menu.build()
            self.assertEqual(state["schema"], menu.SCHEMA)
            self.assertEqual(state["pending_count"], 1)
            codex = next(a for a in state["agents"] if a["id"] == "codex")
            [item] = codex["pending"]
            self.assertEqual((item["title"], item["body"], item["actions"], item["project"], item["can_answer"]),
                             ("명령 실행", "$ ls", ["allow", "deny"], "demo", True))
            self.assertTrue(codex["usage"])

    def test_health_detects_agent_update_and_hook_errors(self):
        with sandbox() as base:
            binary = base / "codex"
            binary.write_text("v1", encoding="utf-8")
            manifest.save({"macagency": "2.0.0", "agents": {"codex": {
                "hook": "codex/v0_172", "agent_version": "0.172.0", "binary": str(binary),
                "fingerprint": versions.fingerprint(str(binary))}}})
            self.assertEqual(health.warnings(), [])
            binary.write_text("v2 longer", encoding="utf-8")
            (base / "hook.log").write_text(json.dumps({"agent": "codex", "outcome": "error",
                                                       "reason": "unrecognized-payload", "time": "t"}) + "\n")
            found = health.warnings()
            self.assertTrue(any("codex 업데이트됨" in w for w in found), found)
            self.assertTrue(any("unrecognized-payload" in w for w in found), found)
            manifest.save({"agents": {"codex": {"hook": "codex/v9_9"}}})
            self.assertTrue(any("변환기 codex/v9_9가 없습니다" in w for w in health.warnings()))

    def test_recovered_hook_error_is_not_shown(self):
        with sandbox() as base:
            error = {"agent": "claude", "outcome": "error", "reason": "hook-error", "time": "t1"}
            ok = {"agent": "claude", "outcome": "allow", "reason": "", "time": "t2"}
            write_json_lines(base / "hook.log", [error, ok])
            self.assertEqual(health.warnings(), [])  # 오류 뒤에 정상 처리됨
            write_json_lines(base / "hook.log", [error, ok, dict(error, time="t3")])
            self.assertEqual(health.warnings(), ["claude: hook-error (t3)"])  # 다시 실패하면 보인다


if __name__ == "__main__":
    unittest.main()
