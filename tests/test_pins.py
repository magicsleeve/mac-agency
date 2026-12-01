import json
import subprocess
import sys
import unittest

from macagency import menu, pending, pins
from macagency.model import Request
from tests.helpers import ROOT, sandbox


def req(kind, session="s1", agent="claude"):
    return Request(kind=kind, agent=agent, title="t", body="b", cwd="/x/demo", session=session,
                   actions=["allow", "deny"] if kind == "permission" else ["reply"])


def claude(state):
    return next(a for a in state["agents"] if a["id"] == "claude")


class PinTests(unittest.TestCase):
    def test_pin_follows_session_status(self):
        with sandbox():
            with pending.PendingRequest(req("stop")) as stop:
                pins.add_from_request(stop.request_id)
                pins.add_from_request(stop.request_id)  # 두 번 꽂아도 하나
                state = claude(menu.build())
                self.assertEqual([(p["session"], p["status"], p["pending_id"]) for p in state["pins"]],
                                 [("s1", "stop", stop.request_id)])
                self.assertTrue(state["pending"][0]["pinned"])
                with pending.PendingRequest(req("permission")) as permission:
                    self.assertEqual(claude(menu.build())["pins"][0]["pending_id"], permission.request_id)
            state = claude(menu.build())
            self.assertEqual((state["pins"][0]["status"], state["pins"][0]["pending_id"]), ("none", None))
            self.assertEqual(state["pins"][0]["project"], "demo")
            self.assertTrue(pins.remove("claude", "s1"))
            self.assertFalse(pins.remove("claude", "s1"))
            self.assertEqual(claude(menu.build())["pins"], [])

    def test_cli(self):
        with sandbox():
            with pending.PendingRequest(req("stop", session="")) as no_session:
                run = lambda *a: subprocess.run([sys.executable, str(ROOT / "bin/macagency"), "pin", *a],
                                                capture_output=True, text=True, timeout=10)
                self.assertEqual(run("add", no_session.request_id).returncode, 1)
                with pending.PendingRequest(req("stop", session="abc")) as entry:
                    self.assertEqual(json.loads(run("add", entry.request_id).stdout)["session"], "abc")
                self.assertEqual(json.loads(run("remove", "claude", "abc").stdout), {"removed": True})


if __name__ == "__main__":
    unittest.main()
