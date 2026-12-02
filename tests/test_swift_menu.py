"""Swift 메뉴 쪽(core/, macagency 명령)이 Python bin/macagency와 같은 결과를 내는지 실제로 실행해 비교한다.

Swift로 옮기는 동안만 쓰는 비교 테스트. Swift 바이너리가 없으면 건너뛴다: cd core && swift build
"""

import json
import os
import re
import subprocess
import sys
import time
import unittest
from pathlib import Path

from tests.helpers import ROOT, sandbox

PYTHON = [sys.executable, str(ROOT / "bin/macagency")]
PYTHON_RESPOND = [sys.executable, str(ROOT / "bin/macagency-respond")]
SWIFT = Path(os.environ.get("MACAGENCY_SWIFT_CLI", str(ROOT / "core/.build/debug/macagency")))
HEX = re.compile(r"[0-9a-f]{32}")
KNOWN_IDS = {c * 32 for c in "abc"}  # populate가 만든 실행 기록 (새로 만든 id만 <id>로 바꾼다)


def ids(text):
    return HEX.sub(lambda m: m.group(0) if m.group(0) in KNOWN_IDS else "<id>", text)


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(data if isinstance(data, str) else json.dumps(data, ensure_ascii=False), encoding="utf-8")


def populate(base):
    """메뉴가 읽는 상태를 골고루 만든다."""
    home = base / "home"
    now = time.time()
    alive = os.getpid()
    pending = base / "pending"
    entry = {"schema": 1, "macagency": "2.0.0", "agent": "claude", "kind": "permission", "cwd": "/w/proj",
             "project": "proj", "title": "Claude · proj", "subtitle": "명령 실행", "body": "$ ls", "detail": "$ ls -la",
             "actions": ["allow", "deny"], "pid": alive, "target_bundle": "com.test.terminal"}
    write(pending / "aaa1.json", dict(entry, id="aaa1", session="s-pinned", created=now - 30))
    write(pending / "aaa2.json", dict(entry, id="aaa2", session="s-pinned", kind="stop", actions=["reply"], created=now - 60))
    write(pending / "aaa3.json", dict(entry, id="aaa3", session="s-other", created=now - 5, subtitle="", target_bundle=None))
    write(pending / "aaa4.json", dict(entry, id="aaa4", session="s-new", schema=2, agent="codex", created=now - 1))
    write(pending / "dead.json", dict(entry, id="dead", session="s-dead", pid=999999, created=now))
    write(pending / "dead.response", {"schema": 1, "action": "allow"})
    write(pending / "bad.json", "not json")
    write(pending / "badid.json", dict(entry, id="../x"))
    write(home / "pins.json", {"schema": 1, "pins": [
        {"agent": "claude", "session": "s-pinned", "project": "proj", "cwd": "/w/proj", "target_bundle": "com.test.terminal",
         "pinned_at": now - 100},
        {"agent": "claude", "session": "s-idle", "project": "idle", "cwd": "/w/idle", "target_bundle": None, "pinned_at": now},
        {"agent": "codex", "session": "s-none", "project": "", "cwd": "", "target_bundle": None, "pinned_at": now},
        {"agent": "", "session": "broken"}]})
    import hashlib

    def session_file(agent, session, data):
        digest = hashlib.sha1(session.encode()).hexdigest()[:16]
        write(home / "sessions" / ("%s-%s.json" % (agent, digest)),
              dict({"schema": 1, "agent": agent, "session": session, "updated": now, "transcript": None, "offset": None,
                    "agent_pid": None}, **data))
    expired = {"kind": "permission", "title": "명령 실행", "body": "$ rm", "detail": "$ rm -rf x", "actions": ["allow", "deny"],
               "cwd": "/w/e", "project": "e", "target_bundle": "com.test.terminal"}
    session_file("claude", "s-idle", {"status": "stop"})
    session_file("claude", "s-expired", {"status": "permission", "expired": dict(expired, at=now - 10)})
    session_file("claude", "s-expired2", {"status": "stop", "expired": dict(expired, kind="stop", at=now - 20)})
    session_file("claude", "s-pinned", {"status": "permission", "expired": dict(expired, at=now - 5)})  # 기다리는 중: 빠진다
    session_file("claude", "s-old", {"status": "stop", "updated": now - 8 * 86400, "expired": dict(expired, at=now)})
    session_file("claude", "s-gone", {"status": "stop", "agent_pid": 999999, "expired": dict(expired, at=now)})
    session_file("codex", "s-done", {"status": "working", "expired": dict(expired, at=now)})
    old = home / "sessions" / "claude-0000000000000000.json"
    write(old, {"schema": 1})
    os.utime(old, (now - 9 * 86400, now - 9 * 86400))
    launches = home / "launches"
    write(launches / ("a" * 32 + ".json"), {"schema": 1, "id": "a" * 32, "agent": "codex", "folder": "/w/new",
                                           "project": "new", "created": now - 10, "session": None})
    write(launches / ("b" * 32 + ".json"), {"schema": 1, "id": "b" * 32, "agent": "codex", "folder": "/w/new",
                                           "project": "new", "created": now - 10, "session": "linked"})
    write(launches / ("c" * 32 + ".json"), {"schema": 1, "id": "c" * 32, "agent": "claude", "folder": "/w/late",
                                           "project": "late", "created": now - 500, "session": None})
    stale = launches / "stale.command"
    write(stale, "#!/bin/sh")
    os.utime(stale, (now - 8 * 86400, now - 8 * 86400))
    write(home / "installed.json", {"schema": 1, "macagency": "1.0.0", "agents": {
        "claude": {"hook": "claude/v2_1", "binary": "/nonexistent/claude", "fingerprint": "x"},
        "codex": {"hook": "codex/v9_9", "binary": None},
        "copilot": {"hook": "copilot/v1_0", "binary": sys.executable, "fingerprint": "old"}}})
    write(home / "agent-versions.json", {"copilot": {"fingerprint": "set-below", "version": "9.0.0"}})
    write(base / "hook.log", "\n".join(json.dumps(e, ensure_ascii=False) for e in [
        {"time": "2026-12-01 10:00:00", "agent": "claude", "outcome": "error", "reason": "hook-error"},
        {"time": "2026-12-01 10:00:01", "agent": "codex", "outcome": "error", "reason": "unrecognized-payload"},
        {"time": "2026-12-01 10:00:02", "hook": "x/v1", "outcome": "error", "reason": "hook-missing"},
        {"time": "2026-12-01 10:00:03", "agent": "antigravity", "outcome": "error", "reason": "no-notifier"},
        {"time": "2026-12-01 10:00:04", "agent": "antigravity", "outcome": "allow", "reason": ""},
    ]) + "\nbroken line\n")
    write(home / "cleared-warnings.json", {"codex": "2026-12-01 10:00:01"})
    write(home / "usage/claude.json", {"captured_at": 1796100000, "rate_limits": {
        "five_hour": {"used_percentage": 12.5, "resets_at": 1796110000},
        "seven_day": {"used_percentage": 40, "resets_at": "2026-12-05T00:00:00Z"}}})
    write(base / "codex-home/sessions/2026/12/01/rollout-1.jsonl", json.dumps({
        "timestamp": "2026-12-01T09:00:00.123Z",
        "payload": {"rate_limits": {"primary": {"used_percent": 7.0, "window_minutes": 300, "resets_at": 1796120000},
                                    "secondary": {"used_percent": 33, "window_minutes": 600}}}}) + "\n")
    copilot = base / "copilot-home/session-state"
    write(copilot / "one/events.jsonl", "\n".join([
        json.dumps({"type": "x", "data": {"totalPremiumRequestCost": 3}}),
        json.dumps({"type": "x", "data": {"accountingSnapshot": {"totalPremiumRequests": 5.5}}})]) + "\n")
    write(copilot / "two/events.jsonl", json.dumps({"type": "x", "data": {"totalPremiumRequestCost": 2}}) + "\n")
    write(home / "recent_folders.json", {"schema": 1, "folders": [str(base), "/nonexistent", str(ROOT)]})
    write(home / "settings.json", {"schema": 1, "values": {"usage.copilot_github": False, "app.width": 460,
                                                          "focus.return_delay_seconds": 1.5, "language": "bad"}})


def scrub(value, base):
    if isinstance(value, str):
        return ids(value.replace(str(base), "<base>"))
    if isinstance(value, dict):
        return {k: scrub(v, base) for k, v in value.items() if k not in ("generated_at", "created", "pinned_at", "updated", "at", "linked", "fetched_at",
                                                           "as_of")}  # 파일 수정 시각 등 실행마다 다른 값
    if isinstance(value, list):
        return [scrub(v, base) for v in value]
    if isinstance(value, float):
        return round(value, 6)
    return value


def files(base):
    found = {}
    for path in sorted(base.rglob("*")):
        relative = path.relative_to(base)
        if path.is_file() and relative.parts[0] in ("home", "pending", "launched.txt", "hook.log") \
                and "__pycache__" not in relative.parts and path.name != "copilot-github.json":  # Python은 뒤에서 gh를 부른다
            text = path.read_text(encoding="utf-8", errors="replace")
            if path.suffix == ".lock":
                text = "<lock>"  # 내용은 만든 프로세스 PID
            try:
                text = scrub(json.loads(text), base)
            except ValueError:
                text = scrub(text, base)
            found[ids(str(path.relative_to(base)))] = text
    return found


@unittest.skipUnless(SWIFT.exists(), "Swift 명령이 없습니다 (cd core && swift build)")
class SwiftMenuParityTests(unittest.TestCase):
    maxDiff = None

    def run_both(self, steps, prepare=populate, **env):
        """steps: [(인자 목록, Python 명령 종류)]. 각 구현을 새 샌드박스에서 같은 순서로 실행해 결과와 파일을 비교한다."""
        observed = []
        for swift in (False, True):
            with sandbox(**env) as base:
                extra = {"HOME": str(base / "user"), "CODEX_HOME": str(base / "codex-home"),
                         "COPILOT_HOME": str(base / "copilot-home"), "PATH": "/usr/bin:/bin",
                         "PYTHONDONTWRITEBYTECODE": "1"}
                if prepare:
                    prepare(base)
                results = []
                for args in steps:
                    if swift:
                        command = [str(SWIFT)] + args
                    elif args[0] == "respond":
                        command = PYTHON_RESPOND + args[1:]
                    else:
                        command = PYTHON + args
                    result = subprocess.run(command, capture_output=True, text=True, timeout=30,
                                            env=dict(os.environ, **extra))
                    try:
                        output = json.loads(result.stdout) if result.stdout.strip() else None
                    except ValueError:
                        output = result.stdout
                    results.append((args, result.returncode, scrub(output, base), bool(result.stderr.strip())))
                observed.append({"results": results, "files": files(base)})
        python, swift = observed
        for (args, *p), (_, *s) in zip(python["results"], swift["results"]):
            self.assertEqual(s, p, args)
        self.assertEqual(swift["files"], python["files"])
        return python

    def test_menu_state(self):
        result = self.run_both([["menu-state"]])
        state = result["results"][0][2]
        self.assertTrue(state["warnings"] and state["dismissable_warnings"])
        self.assertTrue(any(agent["expired"] for agent in state["agents"]))

    def test_menu_state_english_and_empty(self):
        self.run_both([["menu-state"]], prepare=None, MACAGENCY_LANG="en")

    def test_copilot_quota_from_cache(self):
        def cached(base):
            populate(base)
            write(base / "home/settings.json", {"schema": 1, "values": {"usage.copilot_github": True}})
            write(base / "home/usage/copilot-github.json", {"fetched_at": time.time(), "data": {
                "login": "x", "plan": "pro", "reset": "2026-12-31", "quotas": {
                    "premium_interactions": {"entitlement": 300, "remaining": 120.5, "percent_remaining": 40.17, "unlimited": False},
                    "chat": {"entitlement": 0, "remaining": 0, "unlimited": True}}}})
        self.run_both([["menu-state"]], prepare=cached)

        def failed(base):
            populate(base)
            write(base / "home/settings.json", {"schema": 1, "values": {"usage.copilot_github": True}})
            write(base / "home/usage/copilot-github.json", {"fetched_at": time.time(), "error": "login-needed"})
        self.run_both([["menu-state"]], prepare=failed)

    def test_settings(self):
        self.run_both([["settings"], ["settings", "set", "app.width", "560"], ["settings", "set", "app.width", "500"],
                       ["settings", "set", "focus.return_delay_seconds", "2.345"], ["settings", "set", "language", "en"],
                       ["settings", "set", "launch.terminal", "  "], ["settings", "set", "stop.banner", "false"],
                       ["settings", "set", "nope", "1"], ["settings", "set", "permission.timeout_minutes", "x"],
                       ["settings", "get"], ["settings", "reset"], ["menu-state"]])

    def test_pins_expired_warnings(self):
        self.run_both([["pin", "add", "aaa3"], ["pin", "add", "missing"], ["pin", "remove", "claude", "s-idle"],
                       ["pin", "remove", "claude", "nope"], ["pin", "expired", "claude", "s-expired"],
                       ["pin", "expired", "claude", "nope"], ["expired", "clear", "claude", "s-expired2"],
                       ["expired", "clear", "claude", "nope"], ["warnings", "clear", "claude", "2026-12-01 10:00:00"],
                       ["warnings", "clear", "update:copilot", "fp"], ["menu-state"]])

    def test_respond(self):
        self.run_both([["respond", "aaa1", "deny"], ["respond", "aaa1", "allow"], ["respond", "aaa2", "reply", "--text", "  "],
                       ["respond", "aaa2", "reply", "--text", "다음 작업"], ["respond", "aaa3", "always"],
                       ["respond", "aaa3", "dismiss"], ["respond", "aaa4", "allow"], ["respond", "missing", "allow"]])

    def test_launch(self):
        def terminal(base):
            populate(base)
            (base / "work dir").mkdir()
            write(base / "home/settings.json", {"schema": 1, "values": {
                "launch.terminal": "printf '%s|' {script} {folder} {agent} {command} {launch} > " + str(base / "launched.txt"),
                "launch.codex.command": "codex --model 'x y'"}})
        self.run_both([["launch", "codex", str(Path("~").expanduser())], ["launch", "antigravity", "/tmp"],
                       ["launch", "codex", "/nonexistent"]], prepare=terminal)
        observed = []
        for swift in (False, True):
            with sandbox() as base:
                terminal(base)
                command = [str(SWIFT)] if swift else PYTHON
                subprocess.run(command + ["launch", "codex", str(base / "work dir")], capture_output=True, text=True,
                               env=dict(os.environ, HOME=str(base / "user")), timeout=30)
                deadline = time.time() + 5
                while not (base / "launched.txt").exists() and time.time() < deadline:
                    time.sleep(0.05)
                time.sleep(0.2)
                observed.append(files(base))
        self.assertEqual(observed[1], observed[0])
        self.assertIn("launched.txt", observed[0])


if __name__ == "__main__":
    unittest.main()
