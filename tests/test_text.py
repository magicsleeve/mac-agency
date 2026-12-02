import json
import tempfile
import unittest
from pathlib import Path

from macagency.hooks.claude import v2_1 as claude
from macagency.hooks.codex import v0_172 as codex
from macagency.text import headline, summarize_message
from tests.helpers import fixture, sandbox


def transcript(records):
    path = Path(tempfile.mkdtemp()) / "t.jsonl"
    path.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")
    return str(path)


def said(text):
    return {"type": "assistant", "message": {"content": [{"type": "text", "text": text}]}}


def tool_use(name):
    return {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "x", "name": name, "input": {}}]}}


def user(text):
    return {"type": "user", "message": {"content": text}}


class TextTests(unittest.TestCase):
    def test_headline(self):
        self.assertEqual(headline("## **설정** 화면을 추가했어요\n자세한 내용"), "설정 화면을 추가했어요")
        self.assertEqual(headline("```\ncode\n```\n| a | b |\n- 결과: 통과"), "결과: 통과")
        long = "첫 문장입니다. " + "가" * 200
        self.assertEqual(headline(long), "첫 문장입니다.")
        self.assertEqual(headline(""), "")

    def test_summarize_message_puts_headline_first(self):
        body = summarize_message("테스트를 고쳤어요.\n\n- 원인: 경합\n- 수정: 잠금 추가")
        self.assertEqual(body.splitlines()[0], "테스트를 고쳤어요.")
        self.assertIn("원인: 경합", body)
        self.assertLessEqual(len(body), 200)


class IntentTests(unittest.TestCase):
    def test_turn_intent_uses_text_before_tool_in_this_turn(self):
        path = transcript([user("고쳐줘"), said("설정 파일의 timeout을 고칠게요.\n자세히는..."), tool_use("Edit")])
        self.assertEqual(claude.turn_intent(path), "설정 파일의 timeout을 고칠게요.")

    def test_turn_intent_ignores_previous_turn(self):
        path = transcript([said("이전 답변"), user("다음 거 해줘"), tool_use("Edit")])
        self.assertEqual(claude.turn_intent(path), "")

    def test_permission_body_gets_intent(self):
        with sandbox():
            path = transcript([user("x"), said("README를 정리할게요."), tool_use("Edit")])
            payload = dict(fixture("claude", "v2_1", "PermissionRequest"), transcript_path=path,
                           tool_name="Edit", tool_input={"file_path": "/tmp/README.md"})
            request = claude.to_request("PermissionRequest", payload)
            self.assertEqual(request["body"].splitlines()[0], "README를 정리할게요.")
            bash = claude.to_request("PermissionRequest", dict(fixture("claude", "v2_1", "PermissionRequest"),
                                                               transcript_path=path))
            self.assertTrue(bash["body"].startswith("$ "))  # Bash는 description이 있어 붙이지 않는다

    def test_codex_justification_as_subtitle(self):
        with sandbox():
            payload = dict(fixture("codex", "v0_172", "PermissionRequest"), tool_name="Bash",
                           tool_input={"command": "rm -rf build", "justification": "빌드 폴더를 지워 다시 빌드"})
            request = codex.to_request("PermissionRequest", payload)
            self.assertEqual(request["subtitle"], "빌드 폴더를 지워 다시 빌드")


class DetailTests(unittest.TestCase):
    def test_full_text_and_tool_detail(self):
        from macagency.text import DETAIL_LIMIT, full_text, tool_detail

        message = "첫 줄 요약\n\n" + "\n".join("줄 %d" % i for i in range(300))
        self.assertEqual(full_text(message), message.strip())  # 줄바꿈 그대로, 요약처럼 자르지 않는다
        self.assertEqual(len(full_text("x" * (DETAIL_LIMIT + 50))), DETAIL_LIMIT)
        long_command = "echo " + "a" * 500
        self.assertEqual(tool_detail("Bash", {"command": long_command, "description": "d"}), "$ " + long_command)
        self.assertIn('"file_path": "/x"', tool_detail("Write", {"file_path": "/x", "content": "c"}))


if __name__ == "__main__":
    unittest.main()
