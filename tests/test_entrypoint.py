import json
import os
import subprocess
import sys
import tempfile
import unittest

from macagency import pending
from tests.helpers import ROOT, fixture, log_entries, sandbox

HOOK = ROOT / "bin/macagency-hook"


def run(hook, event, payload, timeout=20):
    with tempfile.TemporaryDirectory() as cwd:  # 에이전트가 정한 임의 cwd에서 실행된다
        return subprocess.run([sys.executable, str(HOOK), "--hook", hook, "--event", event], cwd=cwd,
                              input=json.dumps(payload) if not isinstance(payload, str) else payload,
                              text=True, capture_output=True, timeout=timeout, env=dict(os.environ))


class EntrypointTests(unittest.TestCase):
    def test_claude_permission_end_to_end(self):
        with sandbox(output="always") as base:
            payload = fixture("claude", "v2_1", "PermissionRequest")
            payload["transcript_path"] = str(base / "none.jsonl")
            result = run("claude/v2_1", "PermissionRequest", payload)
            self.assertEqual(result.returncode, 0, result.stderr)
            decision = json.loads(result.stdout)["hookSpecificOutput"]["decision"]
            self.assertEqual(decision["updatedPermissions"], payload["permission_suggestions"])
            entry = log_entries(base)[-1]
            self.assertEqual((entry["hook"], entry["outcome"], entry["tool"]), ("claude/v2_1", "always", "Bash"))

    def test_codex_stop_reply(self):
        with sandbox(output="reply:다음 작업") as base:
            result = run("codex/v0_172", "Stop", fixture("codex", "v0_172", "Stop"))
            self.assertEqual(json.loads(result.stdout), {"decision": "block", "reason": "다음 작업"})

    def test_fail_open_paths_are_logged(self):
        with sandbox(output="allow") as base:
            cases = [
                ("codex/v9_9", "Stop", {}, "hook-missing"),
                ("codex/v0_172", "Stop", "not json", "invalid-json"),
                ("codex/v0_172", "PermissionRequest", {"session_id": "s", "toolName": "Bash"}, "unrecognized-payload"),
            ]
            for hook, event, payload, reason in cases:
                result = run(hook, event, payload)
                self.assertEqual((result.returncode, result.stdout), (0, ""), result.stderr)
                self.assertEqual(log_entries(base)[-1]["reason"], reason)
            self.assertEqual(log_entries(base)[-1]["keys"], ["session_id", "toolName"])

    def test_unknown_event_is_ignored(self):
        with sandbox() as base:
            result = run("claude/v2_1", "PreCompact", {"hook_event_name": "PreCompact"})
            self.assertEqual((result.returncode, result.stdout), (0, ""))
            self.assertEqual(log_entries(base), [])

    def test_capture_saves_real_payloads(self):
        with sandbox(output="dismissed") as base:
            capture_flag = base / "home" / "capture"
            capture_flag.parent.mkdir(parents=True)
            capture_flag.write_text("", encoding="utf-8")
            run("codex/v0_172", "Stop", fixture("codex", "v0_172", "Stop"))
            saved = list((base / "home" / "captures" / "codex-v0_172").glob("Stop-*.json"))
            self.assertEqual(len(saved), 1)


if __name__ == "__main__":
    unittest.main()
