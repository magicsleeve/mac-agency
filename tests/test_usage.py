import json
import os
import subprocess
import sys
import time
import unittest
from calendar import timegm
from pathlib import Path
from unittest.mock import patch

from macagency import github_quota, health, manifest, menu, pending, settings, usage, versions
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

    def test_copilot_github_quota(self):
        record = {"fetched_at": 100.0, "data": github_quota.parse({
            "login": "me", "access_type_sku": "free_limited_copilot", "quota_reset_date_utc": "2027-01-01T00:00:00.000Z",
            "quota_snapshots": {
                "chat": {"entitlement": 200, "remaining": 199, "percent_remaining": 99.5, "unlimited": False},
                "premium_interactions": {"entitlement": 0, "remaining": 0, "percent_remaining": 0, "unlimited": False},
                "completions": {"entitlement": 2000, "remaining": 2000, "percent_remaining": 100, "unlimited": False}}})}
        with sandbox():
            with patch.object(github_quota, "cached", return_value=record) as cached:
                [chat] = usage.copilot()  # 기본 켜짐. 무료 플랜의 프리미엄(한도 0)은 빼고 채팅만
                settings.set_value("usage.copilot_github", "false")
                [row] = usage.copilot()  # 끄면 GitHub에 묻지 않는다
                self.assertEqual(row["label"], "프리미엄 요청")
                self.assertEqual(cached.call_count, 1)
                settings.set_value("usage.copilot_github", "true")
            self.assertEqual((chat["label"], chat["percent"], chat["note"]), ("채팅", 0.5, "199/200 남음"))
            self.assertEqual(chat["resets_at"], timegm((2027, 1, 1, 0, 0, 0)))
            with patch.object(github_quota, "cached", return_value={"error": "login-needed", "fetched_at": 1}):
                [row] = usage.copilot()
            self.assertIn("gh auth login", row["note"])

    def test_copilot_github_cache_refreshes_in_background(self):
        with sandbox():
            with patch.object(github_quota.subprocess, "Popen") as popen:
                self.assertIsNone(github_quota.cached(now=1000.0))  # 캐시가 없으면 뒤에서 가져오게 한다
                self.assertEqual(popen.call_count, 1)
                github_quota.cached(now=1001.0)  # 가져오는 중이면 또 띄우지 않는다
                self.assertEqual(popen.call_count, 1)
            with patch.object(github_quota, "fetch", return_value={"data": {"quotas": {}}}):
                github_quota.refresh()
            with patch.object(github_quota.subprocess, "Popen") as popen:
                fresh = github_quota.cached()
                self.assertEqual(fresh["data"], {"quotas": {}})
                popen.assert_not_called()  # 10분이 지나기 전에는 다시 묻지 않는다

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
            updates = lambda: [w for w in health.dismissable_warnings() if w["key"] == "update:codex"]
            with patch.object(versions.subprocess, "Popen") as popen:
                self.assertTrue(any("unrecognized-payload" in w["text"] for w in health.dismissable_warnings()))
                self.assertEqual(updates(), [])  # 버전을 아직 모른다: 뒤에서 한 번 확인하고 그동안은 조용히
                self.assertEqual(popen.call_count, 1)  # 1분 안에는 다시 띄우지 않는다
                self.assertEqual(popen.call_args.args[0][-3:], ["versions", "check", "codex"])
            with patch.object(versions, "detect", return_value={"binary": str(binary), "version": "0.172.9",
                                                                 "fingerprint": versions.fingerprint(str(binary))}):
                versions.check("codex")
            self.assertEqual(updates(), [])  # 변환기 범위 안이면 알리지 않는다
            binary.write_text("v3 even longer", encoding="utf-8")
            with patch.object(versions, "detect", return_value={"binary": str(binary), "version": "9.0.0",
                                                                 "fingerprint": versions.fingerprint(str(binary))}):
                versions.check("codex")
            [update] = updates()  # 범위 밖이면 알린다
            self.assertIn("codex 9.0.0로 업데이트됨", update["text"])
            health.clear_warning(update["key"], update["value"])  # 써 보고 이상 없으면 ✕
            self.assertEqual(updates(), [])
            manifest.save({"agents": {"codex": {"hook": "codex/v9_9"}}})
            self.assertTrue(any("변환기 codex/v9_9가 없습니다" in w for w in health.warnings()))

    def test_recovered_hook_error_is_not_shown(self):
        with sandbox() as base:
            error = {"agent": "claude", "outcome": "error", "reason": "hook-error", "time": "t1"}
            ok = {"agent": "claude", "outcome": "allow", "reason": "", "time": "t2"}
            write_json_lines(base / "hook.log", [error, ok])
            self.assertEqual(health.dismissable_warnings(), [])  # 오류 뒤에 정상 처리됨
            write_json_lines(base / "hook.log", [error, ok, dict(error, time="t3")])
            self.assertEqual([w["text"] for w in health.dismissable_warnings()], ["claude: hook-error (t3)"])  # 다시 실패하면 보인다

    def test_clear_log_warning(self):
        with sandbox() as base:
            error = {"agent": "claude", "outcome": "error", "reason": "hook-error", "time": "2026-12-02 01:16:52"}
            write_json_lines(base / "hook.log", [error])
            [warning] = health.dismissable_warnings()
            health.clear_warning(warning["key"], warning["value"])
            self.assertEqual(health.dismissable_warnings(), [])  # ✕로 지움 (로그 파일은 그대로)
            self.assertTrue((base / "hook.log").read_text(encoding="utf-8"))
            write_json_lines(base / "hook.log", [error, dict(error, time="2026-12-02 03:00:00")])
            self.assertEqual(len(health.dismissable_warnings()), 1)  # 그 뒤 새 오류는 다시 보인다


if __name__ == "__main__":
    unittest.main()
