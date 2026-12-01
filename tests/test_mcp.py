import io
import json
import unittest
from unittest.mock import patch

from macagency import apps, mcp, pins, sessions
from tests.helpers import TERMINAL, sandbox


def rpc(agent, *messages):
    out = io.StringIO()
    mcp.serve(agent, io.StringIO("".join(json.dumps(m) + "\n" for m in messages)), out)
    return [json.loads(line) for line in out.getvalue().splitlines()]


class McpTests(unittest.TestCase):
    def test_handshake_and_tool_list(self):
        with sandbox():
            replies = rpc("claude",
                          {"jsonrpc": "2.0", "id": 1, "method": "initialize",
                           "params": {"protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "t"}}},
                          {"jsonrpc": "2.0", "method": "notifications/initialized"},
                          {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                          {"jsonrpc": "2.0", "id": 3, "method": "nope"})
        self.assertEqual([r["id"] for r in replies], [1, 2, 3])  # 알림에는 답하지 않는다
        self.assertEqual(replies[0]["result"]["protocolVersion"], "2025-03-26")
        self.assertIn("tools", replies[0]["result"]["capabilities"])
        self.assertEqual([t["name"] for t in replies[1]["result"]["tools"]], ["pin_session", "unpin_session"])
        self.assertEqual(replies[2]["error"]["code"], -32601)

    def test_unknown_protocol_version_gets_latest(self):
        with sandbox():
            [reply] = rpc("codex", {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "1999"}})
        self.assertEqual(reply["result"]["protocolVersion"], mcp.SUPPORTED_VERSIONS[0])

    def test_pin_finds_the_session_by_agent_process(self):
        with sandbox():
            sessions.set_status("claude", "old", "working", process=4242)
            sessions.set_status("claude", "other-process", "working", process=999)
            sessions.set_status("claude", "new", "stop", process=4242)  # /clear 뒤 같은 프로세스의 새 세션
            with patch.object(apps, "agent_pid", return_value=4242), patch("os.getcwd", return_value="/code/blog"):
                [pinned] = rpc("claude", {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                          "params": {"name": "pin_session", "arguments": {}}})
                self.assertNotIn("isError", pinned["result"])
                self.assertEqual([(p["session"], p["project"], p["target_bundle"]) for p in pins.load()],
                                 [("new", "blog", TERMINAL)])
                [unpinned] = rpc("claude", {"jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                            "params": {"name": "unpin_session", "arguments": {}}})
            self.assertIn("Unpinned", unpinned["result"]["content"][0]["text"])
            self.assertEqual(pins.load(), [])

    def test_pin_reports_unknown_session(self):
        with sandbox():
            with patch.object(apps, "agent_pid", return_value=4242):
                [reply] = rpc("codex", {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                        "params": {"name": "pin_session", "arguments": {}}})
        self.assertTrue(reply["result"]["isError"])
        self.assertIn("hasn't seen", reply["result"]["content"][0]["text"])

    def test_menu_bar_status_change_keeps_agent_process(self):
        with sandbox():
            sessions.set_status("claude", "s", "stop", process=4242)
            sessions.set_status("claude", "s", "working")  # 메뉴 막대처럼 다른 프로세스가 PID 없이 부를 때
            self.assertEqual(sessions.find_by_process("claude", 4242), "s")

    def test_agent_pid_skips_shells_and_python(self):
        tree = {100: ("200", "/bin/zsh"), 200: ("300", "-zsh"), 300: ("1", "claude")}

        def ps(args, **_):
            parent, name = tree[int(args[-1])]
            return apps.subprocess.CompletedProcess(args, 0, "%s %s\n" % (parent, name), "")

        with patch.dict("os.environ", {}, clear=False) as env, patch("os.getppid", return_value=100), \
                patch.object(apps.subprocess, "run", side_effect=ps):
            env.pop("MACAGENCY_FRONTMOST", None)
            self.assertEqual(apps.agent_pid(), 300)
        self.assertTrue(apps._passes_through("/Library/Developer/CommandLineTools/usr/bin/python3"))
        self.assertFalse(apps._passes_through("node"))


if __name__ == "__main__":
    unittest.main()
