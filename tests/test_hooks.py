import json
import os
import tempfile
from pathlib import Path
from unittest.mock import patch
import unittest

from macagency import hooks, protocol, versions
from macagency.model import PayloadError
from macagency.hooks.antigravity import v1_5 as antigravity
from macagency.hooks.claude import v2_1 as claude
from macagency.hooks.codex import v0_172 as codex
from macagency.hooks.copilot import v1_0 as copilot
from tests.helpers import fixture


def result(outcome, text=""):
    return {"protocol": 1, "outcome": outcome, "text": text, "source": "notification", "reason": ""}


class RegistryTests(unittest.TestCase):
    def test_every_module_declares_contract_and_handles_its_samples(self):
        for agent in hooks.AGENTS:
            for module in hooks.modules(agent):
                for attribute in hooks.REQUIRED:
                    self.assertTrue(hasattr(module, attribute), "%s.%s" % (module.NAME, attribute))
                short = module.__name__.rsplit(".", 1)[1]
                self.assertEqual(module.NAME, "%s/%s" % (agent, short))
                self.assertIn(module.PROTOCOL, protocol.CODECS)
                self.assertTrue(versions.in_range(versions.parse(module.VERIFIED), module.MIN_VERSION, module.MAX_VERSION))
                for event in module.EVENTS:
                    wire = module.to_request(event, fixture(agent, short, event))
                    self.assertIsNotNone(wire, "%s %s" % (module.NAME, event))
                    request, _ = protocol.decode_request(wire)  # 변환기 출력이 프로토콜에 맞는지
                    self.assertEqual(request.agent, agent)

    def test_version_ranges_do_not_overlap(self):
        for agent in hooks.AGENTS:
            spans = sorted((versions.parse(m.MIN_VERSION), versions.parse(m.MAX_VERSION) if m.MAX_VERSION else (10 ** 9,))
                           for m in hooks.modules(agent))
            for (_, end), (start, _) in zip(spans, spans[1:]):
                self.assertLessEqual(end, start, agent)

    def test_resolve_by_version(self):
        self.assertIs(hooks.resolve("codex", "codex-cli 0.172.0"), codex)
        self.assertIs(hooks.resolve("claude", "2.1.333 (Claude Code)"), claude)
        self.assertIsNone(hooks.resolve("claude", "1.0.0"))
        self.assertIsNone(hooks.resolve("codex", "1.2.0"))
        self.assertIsNone(hooks.resolve("codex", None))
        with self.assertRaises(LookupError):
            hooks.load("codex/v9_9")


class ClaudeTests(unittest.TestCase):
    def test_permission_request(self):
        wire = claude.to_request("PermissionRequest", fixture("claude", "v2_1", "PermissionRequest"))
        self.assertEqual(wire["actions"], ["allow", "always", "deny"])
        self.assertEqual(wire["focus"], "defer")
        self.assertFalse(wire["cancel_on_focus"])
        self.assertEqual(wire["watch"]["mode"], "tool")
        self.assertIn("항상 허용: Bash(git status:*)", wire["body"])

    def test_auto_mode_waits_for_classifier(self):
        payload = dict(fixture("claude", "v2_1", "PermissionRequest"), permission_mode="auto")
        self.assertEqual(claude.to_request("PermissionRequest", payload)["grace"], 2.0)

    def test_question_tools_have_no_buttons(self):
        payload = dict(fixture("claude", "v2_1", "PermissionRequest"), tool_name="AskUserQuestion",
                       tool_input={"questions": [{"question": "어느 쪽?"}]})
        self.assertEqual(claude.to_request("PermissionRequest", payload)["actions"], [])

    def test_outputs(self):
        payload = fixture("claude", "v2_1", "PermissionRequest")
        self.assertEqual(claude.to_output("PermissionRequest", payload, result("always"))["hookSpecificOutput"]["decision"],
                         {"behavior": "allow", "updatedPermissions": payload["permission_suggestions"]})
        self.assertEqual(claude.to_output("PermissionRequest", payload, result("deny"))["hookSpecificOutput"]["decision"]["behavior"], "deny")
        self.assertIsNone(claude.to_output("PermissionRequest", payload, result("click")))
        self.assertEqual(claude.to_output("Stop", {}, result("reply", " 테스트도 돌려 ")),
                         {"decision": "block", "reason": "테스트도 돌려"})
        self.assertIsNone(claude.to_output("Stop", {}, result("dismissed")))

    def test_malformed_payload(self):
        with self.assertRaises(PayloadError):
            claude.to_request("PermissionRequest", {"tool": "Bash"})
        self.assertIsNone(claude.to_request("PreCompact", {}))


class CodexTests(unittest.TestCase):
    def test_permission_and_stop(self):
        wire = codex.to_request("PermissionRequest", fixture("codex", "v0_172", "PermissionRequest"))
        self.assertEqual(wire["actions"], ["allow", "deny"])
        self.assertEqual(wire["focus"], "skip")
        self.assertEqual(codex.to_output("PermissionRequest", {}, result("allow")),
                         {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow"}}})
        self.assertEqual(codex.to_output("Stop", {}, result("reply", "계속")), {"decision": "block", "reason": "계속"})

    def test_detail_keeps_the_whole_message_and_command(self):
        message = "작업을 마쳤어요.\n\n" + "\n".join("- 바꾼 파일 %d" % i for i in range(40))
        stop = codex.to_request("Stop", dict(fixture("codex", "v0_172", "Stop"), last_assistant_message=message))
        self.assertLessEqual(len(stop["body"]), 200)  # 알림·카드 요약
        self.assertEqual(stop["detail"], message)  # 카드를 펼치면 전부
        permission = codex.to_request("PermissionRequest", fixture("codex", "v0_172", "PermissionRequest"))
        self.assertTrue(permission["detail"].startswith("$ "))
        request, _ = protocol.decode_request(stop)  # 엔진까지 그대로 전달된다
        self.assertEqual(request.detail, message)


class CopilotTests(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.env = patch.dict(os.environ, {"COPILOT_HOME": self.home.name})
        self.env.start()
        payload = fixture("copilot", "v1_0", "permissionRequest")
        self.events = Path(self.home.name) / "session-state" / payload["sessionId"] / "events.jsonl"
        self.events.parent.mkdir(parents=True)
        records = [
            {"type": "user.message", "data": {"content": "이전 요청"}},
            {"type": "assistant.message", "data": {"content": "이전 답변"}},
            {"type": "user.message", "data": {"content": "테스트 요청 보내봐"}},
            {"type": "tool.execution_start", "data": {"toolName": "bash", "arguments": dict(
                payload["toolInput"], description="Send one test HTTP request")}},
            {"type": "assistant.message", "data": {"content": "테스트 요청을 보냈어요. 응답: **HTTP 200**."}},
        ]
        self.events.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")

    def tearDown(self):
        self.env.stop()
        self.home.cleanup()

    def test_permission_from_real_payload(self):
        wire = copilot.to_request("permissionRequest", fixture("copilot", "v1_0", "permissionRequest"))
        self.assertFalse(wire["wait"])
        self.assertTrue(wire["body"].startswith("$ curl -sS"))
        self.assertTrue(wire["subtitle"].startswith("Send one test HTTP request"))  # 세션 기록의 description
        self.assertIsNone(copilot.to_output("permissionRequest", {}, result("allow")))
        with self.assertRaises(PayloadError):
            copilot.to_request("permissionRequest", {"sessionId": "x"})

    def test_documented_tool_args_still_work(self):
        wire = copilot.to_request("permissionRequest", {"sessionId": "nope", "cwd": "/tmp/p", "toolName": "bash",
                                                        "toolArgs": json.dumps({"command": "git status --short"})})
        self.assertIn("git status --short", wire["body"])

    def test_stop_reads_last_message_from_transcript(self):
        payload = dict(fixture("copilot", "v1_0", "agentStop"), transcriptPath=str(self.events))
        wire = copilot.to_request("agentStop", payload)
        self.assertEqual(wire["body"], "테스트 요청을 보냈어요. 응답: HTTP 200.")
        self.events.write_text(json.dumps({"type": "user.message", "data": {}}) + "\n", encoding="utf-8")
        self.assertEqual(copilot.to_request("agentStop", payload)["body"], "응답을 마쳤어요.")  # 이전 턴은 안 씀


class AntigravityTests(unittest.TestCase):
    def test_stop_and_pre_tool_use(self):
        self.assertNotIn("PreToolUse", antigravity.EVENTS)  # 모든 도구 호출마다 실행돼 등록하지 않는다
        wire = antigravity.to_request("PreToolUse", fixture("antigravity", "v1_5", "PreToolUse"))
        self.assertIn("git status --short", wire["body"])
        self.assertEqual(antigravity.to_output("PreToolUse", {}, result("allow")), {"decision": "auto_approve"})
        self.assertEqual(antigravity.to_output("Stop", {}, result("reply", "더")), {"decision": "continue", "reason": "더"})


if __name__ == "__main__":
    unittest.main()
