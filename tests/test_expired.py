import json
import time
import unittest

from macagency import menu, pins, sessions
from macagency.model import Request
from tests.helpers import sandbox


def request(kind="permission", session="s1", actions=("allow", "deny")):
    return Request(agent="codex", kind=kind, title="Codex · api", body="$ docker compose up", subtitle="Run command",
                   actions=list(actions), cwd="/code/api", session=session, target_bundle="com.test.terminal")


class ExpiredTests(unittest.TestCase):
    def test_timeout_keeps_request_until_session_moves_on(self):
        with sandbox():
            sessions.record(request(), "permission", expired=True)
            [late] = sessions.expired_requests("codex")
            self.assertEqual((late["session"], late["title"], late["actions"], late["project"]),
                             ("s1", "Run command", ["allow", "deny"], "api"))
            [agent] = [a for a in menu.build()["agents"] if a["id"] == "codex"]
            self.assertEqual([e["session"] for e in agent["expired"]], ["s1"])
            self.assertFalse(agent["expired"][0]["pinned"])
            sessions.set_status("codex", "s1", "working")  # 터미널에서 답하고 진행 → 사라진다
            self.assertEqual(sessions.expired_requests("codex"), [])

    def test_answered_or_working_is_not_expired(self):
        with sandbox():
            sessions.record(request(session="a"), "permission", expired=False)
            sessions.record(request(session="b"), "working", expired=True)
            self.assertEqual(sessions.expired_requests("codex"), [])

    def test_clear_and_pin_expired(self):
        with sandbox():
            sessions.record(request(kind="stop", actions=("reply",)), "stop", expired=True)
            pin = pins.add_from_expired("codex", "s1")
            self.assertEqual((pin["project"], pin["cwd"], pin["target_bundle"]), ("api", "/code/api", "com.test.terminal"))
            [agent] = [a for a in menu.build()["agents"] if a["id"] == "codex"]
            self.assertTrue(agent["expired"][0]["pinned"])
            self.assertTrue(sessions.clear_expired("codex", "s1"))
            self.assertEqual(sessions.expired_requests("codex"), [])
            self.assertEqual(sessions.current("codex", "s1"), "stop")  # 상태는 그대로


if __name__ == "__main__":
    unittest.main()
