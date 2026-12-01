import unittest
from unittest.mock import patch

from macagency import client, protocol
from macagency.model import ProtocolError, Result
from macagency.protocol import v1


class ProtocolTests(unittest.TestCase):
    def test_v1_request_round_trip(self):
        wire = v1.request("permission", "codex", "Codex · demo", "$ ls", actions=["deny", "allow"], focus="defer",
                          watch={"type": "claude-transcript", "path": "/tmp/t.jsonl", "mode": "tool", "tool": "Bash"})
        request, version = protocol.decode_request(wire)
        self.assertEqual(version, 1)
        self.assertEqual(request.actions, ["allow", "deny"])  # 순서는 정규화된다
        self.assertEqual(request.watch.type, "claude-transcript")
        self.assertEqual(request.watch.params["mode"], "tool")

    def test_rejects_unknown_version_and_fields(self):
        with self.assertRaises(ProtocolError):
            protocol.decode_request({"protocol": 2, "kind": "stop"})
        with self.assertRaises(ProtocolError):
            protocol.decode_request({"kind": "stop"})
        with self.assertRaises(ProtocolError):
            protocol.decode_request(dict(v1.request("stop", "a", "t", "b"), extra=1))
        with self.assertRaises(ProtocolError):
            protocol.decode_request(v1.request("stop", "a", "t", "b", actions=["approve"]))
        with self.assertRaises(ProtocolError):
            protocol.decode_request(v1.request("stop", "a", "t", "b", watch={"type": "unknown", "path": "x"}))

    def test_result_uses_request_version(self):
        with patch("macagency.engine.ask", return_value=Result("reply", text="계속", source="menu")):
            result = client.ask(v1.request("stop", "codex", "t", "b", actions=["reply"]))
        self.assertEqual(result, {"protocol": 1, "outcome": "reply", "text": "계속", "source": "menu", "reason": ""})


if __name__ == "__main__":
    unittest.main()
