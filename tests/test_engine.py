import json
import os
import subprocess
import threading
import time
import unittest
from pathlib import Path

from macagency import engine, pending, settings
from macagency.model import Request, Watch
from tests.helpers import TERMINAL, log_entries, sandbox


def request(**fields):
    base = dict(kind="permission", agent="codex", title="Codex · demo", body="$ ls", cwd="/tmp/demo",
                actions=["allow", "deny"], timeout=20)
    base.update(fields)
    return Request(**base)


def respond_when_pending(action, text="", delay=0.2):
    def run():
        deadline = time.time() + 10
        while time.time() < deadline:
            entries = pending.load_pending()
            if entries:
                time.sleep(delay)
                pending.write_response(entries[0]["id"], action, text)
                return
            time.sleep(0.05)
    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    return thread


class EngineTests(unittest.TestCase):
    def test_notification_answer(self):
        with sandbox(output="allow") as base:
            result = engine.ask(request())
            self.assertEqual((result.outcome, result.source), ("allow", "notification"))
            args = (base / "notifier-args").read_text(encoding="utf-8").splitlines()
            self.assertEqual(args[args.index("--protocol") + 1], "1")
            self.assertEqual(args[args.index("--buttons") + 1], "yesno")
            self.assertEqual(log_entries(base)[-1]["outcome"], "allow")
            self.assertEqual(pending.load_pending(), [])  # 끝나면 대기열에서 빠진다

    def test_reply_text_is_unescaped(self):
        with sandbox(output="reply:첫 줄\\n둘째 줄"):
            result = engine.ask(request(kind="stop", actions=["reply"]))
        self.assertEqual((result.outcome, result.text), ("reply", "첫 줄\n둘째 줄"))

    def test_menu_answer_withdraws_notification(self):
        with sandbox(output="deny", delay="30"):
            respond_when_pending("allow")
            started = time.monotonic()
            result = engine.ask(request())
            self.assertEqual((result.outcome, result.source), ("allow", "menu"))
            self.assertLess(time.monotonic() - started, 10)

    def test_menu_reply(self):
        with sandbox(output="", delay="30"):
            respond_when_pending("reply", "다음 지시")
            result = engine.ask(request(kind="stop", actions=["reply"]))
        self.assertEqual((result.outcome, result.text), ("reply", "다음 지시"))

    def test_menu_dismiss(self):
        with sandbox(output="", delay="30"):
            respond_when_pending("dismiss")
            result = engine.ask(request(kind="stop", actions=["reply"]))
        self.assertEqual((result.outcome, result.source), ("dismissed", "menu"))

    def test_skip_when_target_app_focused(self):
        with sandbox(output="allow", frontmost=TERMINAL) as base:
            result = engine.ask(request(focus="skip"))
            self.assertEqual((result.outcome, result.reason), ("skipped", "target-focused"))
            self.assertFalse((base / "notifier-args").exists())

    def test_defer_while_focused_keeps_request_in_menu(self):
        with sandbox(output="allow", frontmost=TERMINAL) as base:
            respond_when_pending("deny")
            result = engine.ask(request(focus="defer", cancel_on_focus=False))
            self.assertEqual((result.outcome, result.source), ("deny", "menu"))
            self.assertFalse((base / "notifier-args").exists())  # 보고 있는 동안 알림은 띄우지 않았다

    def test_cancel_when_user_returns(self):
        with sandbox(output="", delay="30") as base:
            def focus_later():
                time.sleep(0.5)
                os.environ["MACAGENCY_FRONTMOST"] = TERMINAL
            threading.Thread(target=focus_later, daemon=True).start()
            result = engine.ask(request(cancel_on_focus=True))
            self.assertEqual((result.outcome, result.reason), ("cancelled", "returned-to-app"))

    def test_brief_focus_is_ignored(self):
        # 전체 화면을 넘기며 터미널을 잠깐 스쳐 가는 것은 돌아온 것으로 보지 않는다
        with sandbox(output="", delay="30"):
            settings.set_value("focus.return_delay_seconds", "1.5")

            def swipe_past():
                time.sleep(0.5)
                os.environ["MACAGENCY_FRONTMOST"] = TERMINAL
                time.sleep(0.4)
                os.environ["MACAGENCY_FRONTMOST"] = "com.other.app"
            threading.Thread(target=swipe_past, daemon=True).start()
            respond_when_pending("allow", delay=2.5)
            result = engine.ask(request(cancel_on_focus=True))
            self.assertEqual((result.outcome, result.source), ("allow", "menu"))

    def test_return_needs_to_last_the_delay(self):
        with sandbox(output="", delay="30", frontmost=TERMINAL):
            settings.set_value("focus.return_delay_seconds", "0.8")
            started = time.monotonic()
            result = engine.ask(request(focus="skip"))
            self.assertEqual(result.reason, "target-focused")
            self.assertGreaterEqual(time.monotonic() - started, 0.8)

    def test_notify_only_does_not_wait(self):
        with sandbox(output="", delay="30"):
            started = time.monotonic()
            result = engine.ask(request(wait=False, actions=[]))
            self.assertEqual((result.outcome, result.reason), ("skipped", "notify-only"))
            self.assertLess(time.monotonic() - started, 2)
            self.assertEqual(pending.load_pending(), [])

    def test_command_started_in_terminal_cancels(self):
        # transcript엔 아직 아무것도 없지만(REPL 명령·긴 명령) 터미널에서 승인해 명령이 실행되기 시작했다
        with sandbox(output="", delay="30") as base:
            transcript = base / "t.jsonl"
            transcript.write_text("", encoding="utf-8")
            command = "sleep 3 # it's macagency-test"
            shells = []

            def approve_in_terminal():
                time.sleep(0.5)
                quoted = command.replace("'", "'\"'\"'")  # Claude Code와 같은 이스케이프
                shells.append(subprocess.Popen(["/bin/sh", "-c", "true && eval '%s' < /dev/null && pwd -P" % quoted]))
            threading.Thread(target=approve_in_terminal, daemon=True).start()
            watch = Watch("claude-transcript", {"path": str(transcript), "mode": "tool", "tool": "Bash",
                                                "input": {"command": command}, "agent_pid": os.getpid()})
            try:
                result = engine.ask(request(watch=watch, cancel_on_focus=False))
            finally:
                for shell in shells:
                    shell.kill()
                    shell.wait()
            self.assertEqual((result.outcome, result.reason), ("cancelled", "resolved-elsewhere"))

    def test_transcript_watch_cancels(self):
        with sandbox(output="", delay="30") as base:
            transcript = base / "t.jsonl"
            transcript.write_text("", encoding="utf-8")

            def answer_in_terminal():
                time.sleep(0.5)
                with transcript.open("a", encoding="utf-8") as stream:
                    stream.write(json.dumps({"type": "assistant", "message": {"content": [
                        {"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "ls"}}]}}) + "\n")
                    stream.write(json.dumps({"type": "user", "message": {"content": [
                        {"type": "tool_result", "tool_use_id": "t1"}]}}) + "\n")
            threading.Thread(target=answer_in_terminal, daemon=True).start()
            watch = Watch("claude-transcript", {"path": str(transcript), "mode": "tool", "tool": "Bash",
                                                "input": {"command": "ls"}})
            result = engine.ask(request(watch=watch, cancel_on_focus=False))
            self.assertEqual((result.outcome, result.reason), ("cancelled", "resolved-elsewhere"))

    def test_notifier_protocol_mismatch_and_missing(self):
        with sandbox(output="unsupported-protocol"):
            result = engine.ask(request())
            self.assertEqual((result.outcome, result.reason), ("error", "unsupported-protocol"))
        with sandbox(MACAGENCY_NOTIFIER="/nonexistent"):
            self.assertEqual(engine.ask(request()).reason, "no-notifier")

    def test_timeout(self):
        with sandbox(output="", delay="30"):
            result = engine.ask(request(timeout=1))
        self.assertEqual(result.outcome, "timeout")


if __name__ == "__main__":
    unittest.main()
