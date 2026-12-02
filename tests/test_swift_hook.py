"""Swift 훅(core/, macagency-hook)이 Python 훅(bin/macagency-hook)과 같게 동작하는지 실제로 실행해 비교한다.

Swift로 옮기는 동안만 쓰는 비교 테스트. Swift 바이너리가 없으면 건너뛴다: cd core && swift build
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

from macagency import pending
from tests.helpers import ROOT, fixture, log_entries, sandbox

PYTHON_HOOK = [sys.executable, str(ROOT / "bin/macagency-hook")]
SWIFT_BINARY = Path(os.environ.get("MACAGENCY_SWIFT_HOOK", str(ROOT / "core/.build/debug/macagency-hook")))


def run(command, hook, event, payload, timeout=30):
    with tempfile.TemporaryDirectory() as cwd:
        return subprocess.run(command + ["--hook", hook, "--event", event], cwd=cwd,
                              input=json.dumps(payload, ensure_ascii=False) if not isinstance(payload, str) else payload,
                              text=True, capture_output=True, timeout=timeout, env=dict(os.environ))


def answer_from_menu(action, text=""):
    """대기열에 요청이 올라오면 메뉴처럼 응답한다."""
    def respond():
        deadline = time.time() + 10
        while time.time() < deadline:
            entries = pending.load_pending()
            if entries:
                pending.write_response(entries[0]["id"], action, text)
                return
            time.sleep(0.05)
    thread = threading.Thread(target=respond, daemon=True)
    thread.start()
    return thread


def state(base):
    """비교할 결과: 로그(시각 제외), 알림 앱 인자(--id 제외), 상태 파일들(시각 제외)."""
    def scrub(value):
        if isinstance(value, str):
            return value.replace(str(base), "<base>")  # 샌드박스 폴더는 실행마다 다르다
        if isinstance(value, dict):
            return {k: scrub(v) for k, v in value.items()
                    if k not in ("time", "updated", "created", "pinned_at", "linked", "at", "pid")}
        if isinstance(value, list):
            return [scrub(v) for v in value]
        return value

    args_file = base / "notifier-args"
    args = args_file.read_text(encoding="utf-8").splitlines() if args_file.exists() else []
    if "--id" in args:
        index = args.index("--id")
        del args[index:index + 2]
    files = {}
    home = base / "home"
    for path in sorted(home.rglob("*.json")) if home.exists() else []:
        files[str(path.relative_to(home))] = scrub(json.loads(path.read_text(encoding="utf-8")))
    return {"log": scrub(log_entries(base)), "notifier": args, "files": files}


@unittest.skipUnless(SWIFT_BINARY.exists(), "Swift 훅이 없습니다 (cd core && swift build)")
class SwiftHookParityTests(unittest.TestCase):
    def compare(self, hook, event, payload, output="", respond=None, frontmost="", prepare=None, ignore=(), **env):
        """같은 입력을 두 구현에 주고 stdout·종료 코드·로그·알림 인자·상태 파일을 비교한다."""
        observed = []
        for command in (PYTHON_HOOK, [str(SWIFT_BINARY)]):
            with sandbox(output=output, frontmost=frontmost, **env) as base:
                if prepare:
                    prepare(base)
                if respond:
                    answer_from_menu(*respond)
                result = run(command, hook, event, payload)
                found = {"code": result.returncode, "stdout": json.loads(result.stdout) if result.stdout else None,
                         **state(base)}
                observed.append({k: v for k, v in found.items() if k not in ignore})
        python, swift = observed
        self.maxDiff = None
        self.assertEqual(swift, python)
        return python

    def claude_permission(self):
        payload = fixture("claude", "v2_1", "PermissionRequest")
        payload["transcript_path"] = "/nonexistent/t.jsonl"
        return payload

    def test_claude_permission_from_notification(self):
        for answer in ("allow", "always", "deny", "click", "dismissed", "unauthorized", ""):
            with self.subTest(answer=answer):
                self.compare("claude/v2_1", "PermissionRequest", self.claude_permission(), output=answer)

    def test_claude_permission_from_menu(self):
        result = self.compare("claude/v2_1", "PermissionRequest", self.claude_permission(), output="",
                              respond=("deny",), FAKE_NOTIFIER_DELAY="5",
                              ignore=("notifier",))  # 알림 앱이 인자를 쓰기 전에 거둬질 수 있다 (시점 차이)
        self.assertEqual(result["log"][-1]["source"], "menu")

    def test_claude_permission_queued_while_terminal_focused(self):
        # 터미널을 보고 있으면 알림 없이 대기열에만 올리고 메뉴 응답을 기다린다
        result = self.compare("claude/v2_1", "PermissionRequest", self.claude_permission(), output="allow",
                              frontmost="com.test.terminal", respond=("allow",))
        self.assertEqual(result["notifier"], [])

    def test_stop_reply_and_dismiss(self):
        for agent, module in (("claude", "v2_1"), ("codex", "v0_172"), ("antigravity", "v1_5")):
            event = "Stop"
            for answer in ("reply:다음 작업\\n둘째 줄", "reply:   ", "dismissed", "timeout"):
                with self.subTest(agent=agent, answer=answer):
                    payload = fixture(agent, module, event)
                    payload.pop("transcript_path", None)
                    self.compare("%s/%s" % (agent, module), event, payload, output=answer)

    def test_codex_permission_skipped_when_focused(self):
        result = self.compare("codex/v0_172", "PermissionRequest", fixture("codex", "v0_172", "PermissionRequest"),
                              output="allow", frontmost="com.test.terminal", MACAGENCY_HOME_SETTINGS="")
        self.assertEqual(result["log"][-1]["reason"], "target-focused")

    def test_copilot_notify_only(self):
        for event in ("permissionRequest", "agentStop"):
            with self.subTest(event=event):
                payload = fixture("copilot", "v1_0", event)
                payload.pop("transcriptPath", None)
                self.compare("copilot/v1_0", event, payload, output="", COPILOT_HOME="/nonexistent")

    def test_settings_disable_and_banner_off(self):
        def disable(base):
            (base / "home").mkdir(parents=True, exist_ok=True)
            (base / "home/settings.json").write_text(json.dumps(
                {"schema": 1, "values": {"agents.codex.enabled": False}}), encoding="utf-8")
        self.compare("codex/v0_172", "Stop", fixture("codex", "v0_172", "Stop"), output="dismissed", prepare=disable)

        def no_banner(base):
            (base / "home").mkdir(parents=True, exist_ok=True)
            (base / "home/settings.json").write_text(json.dumps(
                {"schema": 1, "values": {"stop.banner": False, "language": "en"}}), encoding="utf-8")
        self.compare("codex/v0_172", "Stop", fixture("codex", "v0_172", "Stop"), prepare=no_banner,
                     respond=("reply", "go on"))

    def test_status_events_and_launch_link(self):
        launch_id = "0123456789abcdef0123456789abcdef"

        def launched(base):
            folder = base / "work"
            folder.mkdir()
            record = {"schema": 1, "id": launch_id, "agent": "claude", "folder": str(folder), "project": "work",
                      "created": time.time(), "session": None}
            (base / "home/launches").mkdir(parents=True)
            (base / "home/launches" / (launch_id + ".json")).write_text(json.dumps(record), encoding="utf-8")
        result = self.compare("claude/v2_1", "SessionStart", {"session_id": "abc", "cwd": "/w"}, prepare=launched,
                              MACAGENCY_LAUNCH=launch_id)
        self.assertIn("pins.json", result["files"])
        for event, payload in (("UserPromptSubmit", {"session_id": "abc"}), ("PostToolUse", {"session_id": "abc"}),
                               ("SessionEnd", {"session_id": "abc"})):
            with self.subTest(event=event):
                self.compare("claude/v2_1", event, payload)

    def test_transcript_watch(self):
        # 터미널에서 답하면(transcript에 결과·새 메시지가 기록되면) 알림을 거두고 결정 없이 끝낸다
        permission = self.claude_permission()
        command = permission["tool_input"]

        def answered_later(base, lines):
            transcript = base / "t.jsonl"
            transcript.write_text("", encoding="utf-8")

            def write():
                time.sleep(1.0)
                with transcript.open("a", encoding="utf-8") as stream:
                    for line in lines:
                        stream.write(json.dumps(line, ensure_ascii=False) + "\n")
            threading.Thread(target=write, daemon=True).start()

        tool_lines = [{"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t1", "name": "Bash",
                                                                    "input": command}]}},
                      {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1"}]}}]
        permission["transcript_path"] = "<base>"
        for event, payload, lines, reason in (
                ("PermissionRequest", permission, tool_lines, "resolved-elsewhere"),
                ("Stop", dict(fixture("claude", "v2_1", "Stop"), last_assistant_message="끝"),
                 [{"type": "user", "message": {"content": "다음"}}], "prompted")):
            with self.subTest(event=event):
                observed = []
                for command_line in (PYTHON_HOOK, [str(SWIFT_BINARY)]):
                    with sandbox(output="", delay="10") as base:
                        answered_later(base, lines)
                        result = run(command_line, "claude/v2_1", event, dict(payload, transcript_path=str(base / "t.jsonl")))
                        observed.append((result.stdout, [(e["outcome"], e["reason"]) for e in log_entries(base)]))
                self.assertEqual(observed[1], observed[0])
                self.assertEqual(observed[0][1], [("cancelled", reason)])

    def test_fail_open(self):
        for hook, event, payload in (("codex/v9_9", "Stop", {}), ("codex/v0_172", "Stop", "not json"),
                                     ("codex/v0_172", "PermissionRequest", {"session_id": "s", "toolName": "Bash"}),
                                     ("claude/v2_1", "PreCompact", {"hook_event_name": "PreCompact"})):
            with self.subTest(hook=hook, payload=payload):
                observed = []
                for command in (PYTHON_HOOK, [str(SWIFT_BINARY)]):
                    with sandbox() as base:
                        result = run(command, hook, event, payload)
                        entries = log_entries(base)
                        observed.append((result.returncode, result.stdout,
                                         [(e.get("reason"), e.get("keys")) for e in entries]))
                self.assertEqual(observed[1], observed[0])


if __name__ == "__main__":
    unittest.main()
