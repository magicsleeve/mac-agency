import json
import unittest

from macagency import engine, menu, pending, pins, sessions
from macagency.model import Request, Result, Watch
from tests.helpers import sandbox
from tests.test_engine import respond_when_pending


def stop_request(base, session="s1"):
    transcript = base / "t.jsonl"
    if not transcript.exists():
        transcript.write_text("", encoding="utf-8")
    return Request(kind="stop", agent="claude", title="t", body="b", cwd="/x/demo", session=session,
                   actions=["reply"], timeout=20,
                   watch=Watch("claude-transcript", {"path": str(transcript), "mode": "prompt"})), transcript


class SessionTests(unittest.TestCase):
    def test_status_after(self):
        permission = Request(kind="permission", agent="claude", title="t", body="b")
        stop = Request(kind="stop", agent="claude", title="t", body="b")
        self.assertEqual(sessions.status_after(permission, Result("allow")), "working")
        self.assertEqual(sessions.status_after(permission, Result("cancelled", reason="resolved-elsewhere")), "working")
        self.assertEqual(sessions.status_after(permission, Result("timeout")), "permission")
        self.assertEqual(sessions.status_after(stop, Result("dismissed")), "stop")
        self.assertEqual(sessions.status_after(stop, Result("cancelled", reason="returned-to-app")), "stop")
        self.assertEqual(sessions.status_after(stop, Result("cancelled", reason="prompted")), "working")
        self.assertEqual(sessions.status_after(stop, Result("reply", text="x")), "working")

    def test_dismissed_stop_keeps_waiting_until_new_activity(self):
        with sandbox(output="", delay="30") as base:
            request, transcript = stop_request(base)
            respond_when_pending("dismiss")
            self.assertEqual(engine.ask(request).outcome, "dismissed")
            self.assertEqual(sessions.current("claude", "s1"), "stop")
            # Stop 훅 뒤에 transcript에 줄이 더 써져도 '!'를 유지한다 (진행 여부는 상태 이벤트만 바꾼다)
            with transcript.open("a", encoding="utf-8") as stream:
                stream.write(json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": "끝"}]}}) + "\n")
            self.assertEqual(sessions.current("claude", "s1"), "stop")
            sessions.set_status("claude", "s1", "working")
            self.assertEqual(sessions.current("claude", "s1"), "working")

    def test_pinned_session_shows_waiting_after_request_ends(self):
        with sandbox(output="", delay="30") as base:
            request, _ = stop_request(base)
            with pending.PendingRequest(request) as entry:
                pins.add_from_request(entry.request_id)
            sessions.record(request, "stop")
            claude = next(a for a in menu.build()["agents"] if a["id"] == "claude")
            self.assertEqual((claude["pins"][0]["status"], claude["pins"][0]["pending_id"]), ("stop", None))
            sessions.record(request, "working")
            claude = next(a for a in menu.build()["agents"] if a["id"] == "claude")
            self.assertEqual(claude["pins"][0]["status"], "none")


class StatusEventTests(unittest.TestCase):
    def run_hook(self, hook, event, payload):
        import subprocess, sys, os
        from tests.helpers import ROOT
        return subprocess.run([sys.executable, str(ROOT / "bin/macagency-hook"), "--hook", hook, "--event", event],
                              input=json.dumps(payload), capture_output=True, text=True, timeout=10, env=dict(os.environ))

    def test_status_events_update_session_and_end_unpins(self):
        with sandbox() as base:
            request, _ = stop_request(base, session="live")
            with pending.PendingRequest(request) as entry:
                pins.add_from_request(entry.request_id)
            sessions.record(Request(kind="stop", agent="claude", title="t", body="b", session="live"), "stop")
            self.assertEqual(sessions.current("claude", "live"), "stop")
            result = self.run_hook("claude/v2_1", "UserPromptSubmit", {"session_id": "live", "prompt": "다음"})
            self.assertEqual((result.returncode, result.stdout), (0, ""))
            self.assertEqual(sessions.current("claude", "live"), "working")
            sessions.record(Request(kind="permission", agent="claude", title="t", body="b", session="live"), "permission")
            self.run_hook("claude/v2_1", "PostToolUse", {"session_id": "live", "tool_name": "Bash"})
            self.assertEqual(sessions.current("claude", "live"), "working")
            self.assertEqual(len(pins.load()), 1)
            self.run_hook("claude/v2_1", "SessionEnd", {"session_id": "live", "reason": "exit"})
            self.assertEqual(pins.load(), [])

    def test_copilot_and_codex_status_events(self):
        from macagency.hooks.codex import v0_172 as codex
        from macagency.hooks.copilot import v1_0 as copilot
        self.assertEqual(copilot.to_status("sessionEnd", {"sessionId": "c1"}), ("c1", "ended"))
        self.assertEqual(copilot.to_status("postToolUse", {"sessionId": "c1"}), ("c1", "working"))
        self.assertEqual(codex.to_status("UserPromptSubmit", {"session_id": "x"}), ("x", "working"))
        self.assertIsNone(codex.to_status("PostToolUse", {}))
        self.assertNotIn("SessionEnd", codex.STATUS_EVENTS)  # Codex에는 세션 종료 이벤트가 없다


if __name__ == "__main__":
    unittest.main()
