import os
import stat
import unittest
from unittest.mock import patch

from macagency import menu, pending, pins, send, sessions
from macagency.model import Request
from tests.helpers import sandbox

FAKE_HC = """#!/bin/sh
printf '%s\\n' "$@" > "$FAKE_HC_ARGS"
"""


class SendTests(unittest.TestCase):
    def make_hc(self, base):
        hc = base / "bin" / "hc"
        hc.parent.mkdir()
        hc.write_text(FAKE_HC, encoding="utf-8")
        hc.chmod(hc.stat().st_mode | stat.S_IEXEC)
        return hc

    def test_send_to_herdr_and_mark_working(self):
        with sandbox() as base:
            self.make_hc(base)
            with patch.dict(os.environ, {"PATH": str(base / "bin") + ":" + os.environ["PATH"],
                                         "FAKE_HC_ARGS": str(base / "hc-args")}):
                sessions.set_status("claude", "s1", "stop", {"herdr": "t1t"})
                self.assertTrue(send.can_send("claude", "s1"))
                self.assertEqual(send.send("claude", "s1", "다음 거 해줘"), "herdr")
                self.assertEqual((base / "hc-args").read_text().splitlines(), ["send", "t1t", "다음 거 해줘", "--if", "idle"])
                self.assertEqual(sessions.current("claude", "s1"), "working")
                # 상태 이벤트가 와도 주소는 유지된다
                sessions.set_status("claude", "s1", "stop")
                self.assertEqual(sessions.address("claude", "s1"), {"herdr": "t1t"})

    def test_terminal_app_uses_tty_and_single_line(self):
        with sandbox():
            sessions.set_status("claude", "s2", "stop", {"tty": "/dev/ttys009", "bundle": send.TERMINAL})
            with patch.object(send.subprocess, "run") as run:
                run.return_value.returncode = 0
                run.return_value.stdout = "ok\n"
                self.assertEqual(send.send("claude", "s2", "첫 줄\n둘째 줄"), "terminal")
            args = run.call_args.args[0]
            self.assertEqual(args[-2:], ["/dev/ttys009", "첫 줄 둘째 줄"])

    def test_no_address(self):
        with sandbox():
            sessions.set_status("claude", "s3", "stop")
            self.assertFalse(send.can_send("claude", "s3"))
            with self.assertRaises(ValueError):
                send.send("claude", "s3", "x")
            sessions.set_status("claude", "s4", "stop", {"tty": "/dev/ttys001", "bundle": "com.other.app"})
            self.assertFalse(send.can_send("claude", "s4"))

    def test_menu_offers_send_only_for_waiting_pinned_session(self):
        with sandbox():
            request = Request(kind="stop", agent="claude", title="t", body="b", session="s5", actions=["reply"])
            with pending.PendingRequest(request) as entry:
                pins.add_from_request(entry.request_id)
                sessions.set_status("claude", "s5", "stop", {"tty": "/dev/ttys002", "bundle": send.TERMINAL})
                claude = next(a for a in menu.build()["agents"] if a["id"] == "claude")
                self.assertFalse(claude["pins"][0]["can_send"])  # 답장 창이 열려 있으면 그쪽으로
            claude = next(a for a in menu.build()["agents"] if a["id"] == "claude")
            self.assertTrue(claude["pins"][0]["can_send"])


if __name__ == "__main__":
    unittest.main()
