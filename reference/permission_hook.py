#!/usr/bin/env python3
"""Claude Code 알림 훅: 권한 요청(PermissionRequest)과 작업 완료(Stop)를 macOS 알림으로 띄운다.

권한 요청:
- [승인]/[거부] -> 결정을 돌려줘 창 전환 없이 처리
- [항상 허용] -> Claude Code가 제안한 허용 규칙(permission_suggestions)을 함께 저장. 제안이 있을 때만 보인다
- 알림 본문 클릭 -> 해당 프로젝트 창을 앞으로 가져오고 결정 없이 끝냄 (터미널 프롬프트에서 응답)
- 질문·플랜 승인처럼 예/아니오가 아닌 도구는 버튼 없이 알림만 띄운다

작업 완료: 마지막 응답을 알림으로 띄우고, 클릭하면 창으로 이동. 새 메시지를 보내면 알림을 지운다.
어느 쪽이든 Claude Code가 떠 있는 앱을 보고 있으면 알림을 띄우지 않는다.
- 터미널/auto 모드 분류기가 먼저 처리하면 -> 알림을 지우고 끝냄

터미널 프롬프트는 훅과 동시에 뜨고, 다른 곳에서 응답해도 훅은 끝나지 않는다.
그래서 transcript에 해당 tool_use의 결과가 기록되는지 지켜보다 정리한다.
표준 라이브러리만 사용 (Python 3.9+).
"""
import json
import os
import signal
import subprocess
import sys
import time
import uuid
from pathlib import Path

NOTIFIER = Path(__file__).resolve().parent / "notifier/ClaudeNotifier.app/Contents/MacOS/ClaudeNotifier"
POLL_SECONDS = 0.3
AUTO_MODE_GRACE = 2.0  # auto 모드: 분류기가 먼저 허용하면 알림을 띄우지 않는다
MAX_WAIT = 1800
TAIL_BYTES = 256 * 1024
BODY_LIMIT = 200
LOG_FILE = Path.home() / "Library/Logs/claudebar/permission_hook.log"
# 터미널 프롬프트가 예/아니오인 게 확실한 도구만 알림에서 승인·거부할 수 있게 한다 (mcp__* 포함)
YES_NO_TOOLS = {"Bash", "Edit", "MultiEdit", "Write", "NotebookEdit", "Read", "Glob", "Grep", "WebFetch", "WebSearch"}


def clip(s, n=BODY_LIMIT):
    s = " ".join(str(s).split())
    return s if len(s) <= n else s[: n - 1] + "…"


def summarize(tool, inp):
    """(부제목, 본문)"""
    if tool == "Bash":
        return inp.get("description") or "명령 실행", "$ " + clip(inp.get("command", ""))
    if tool in ("Edit", "MultiEdit", "Write", "NotebookEdit", "Read"):
        path = inp.get("file_path") or inp.get("notebook_path") or ""
        verb = {"Read": "파일 읽기", "Write": "파일 쓰기"}.get(tool, "파일 수정")
        return verb, clip(path.replace(str(Path.home()), "~"))
    if tool == "WebFetch":
        return "웹 페이지 가져오기", clip(inp.get("url", ""))
    if tool == "WebSearch":
        return "웹 검색", clip(inp.get("query", ""))
    if tool.startswith("mcp__"):
        _, server, name = (tool.split("__", 2) + ["", ""])[:3]
        return "MCP %s · %s" % (server, name), clip(json.dumps(inp, ensure_ascii=False))
    if tool == "AskUserQuestion":
        questions = inp.get("questions") or [{}]
        return "질문에 답해주세요 (클릭해서 이동)", clip(questions[0].get("question", ""))
    if tool == "ExitPlanMode":
        return "플랜 승인 요청 (클릭해서 이동)", clip(inp.get("plan", ""))
    return tool + " (클릭해서 이동)", clip(json.dumps(inp, ensure_ascii=False))


def buttons_for(tool, suggestions):
    if tool not in YES_NO_TOOLS and not tool.startswith("mcp__"):
        return "none"
    return "always" if suggestions else "yesno"


def suggestion_text(suggestions):
    """[항상 허용] 시 추가될 규칙, 예: Bash(git push:*)"""
    rules = []
    for s in suggestions:
        for r in s.get("rules") or ():
            rules.append("%s(%s)" % (r.get("toolName"), r["ruleContent"]) if r.get("ruleContent") else r.get("toolName"))
    return ", ".join(r for r in rules if r)


def log(req, buttons, result):
    try:
        LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
        with LOG_FILE.open("a", encoding="utf-8") as f:
            f.write(json.dumps({
                "time": time.strftime("%Y-%m-%d %H:%M:%S"),
                "session": req.get("session_id", "")[:8],
                "mode": req.get("permission_mode"),
                "tool": req.get("tool_name"),
                "suggestions": req.get("permission_suggestions"),
                "buttons": buttons,
                "result": result,
            }, ensure_ascii=False) + "\n")
    except OSError:
        pass


class Transcript:
    """transcript(jsonl)를 따라 읽으며 이 요청의 tool_use가 처리됐는지, 사용자가 새 메시지를 보냈는지 본다.

    PermissionRequest 입력엔 tool_use_id가 없어서 이름·입력이 같은 tool_use를 찾아 id를 얻는다.
    """

    def __init__(self, path, tool=None, inp=None):
        self.path, self.tool, self.inp = path, tool, inp
        self.pos = 0
        self.candidates = set()  # 이름·입력이 같은 tool_use id
        self.done = set()  # 결과가 기록된 tool_use id
        self.prompted = False  # 사용자가 새 메시지를 보냄
        # 같은 명령을 이전에 실행한 적이 있으면 그 tool_use도 후보로 잡힌다. 훅 시작 시점에 이미 결과가 있는
        # 후보는 이번 요청일 수 없으므로 제외한다 (안 그러면 반복 명령을 '이미 처리됨'으로 보고 알림을 건너뛴다)
        self.scan()
        self.stale = self.candidates & self.done

    def scan(self):
        try:
            with open(self.path, encoding="utf-8") as f:
                f.seek(self.pos)
                chunk = f.read()
        except OSError:
            return
        # 마지막 줄이 아직 쓰는 중일 수 있으니 완성된 줄까지만 소비한다
        complete = chunk[: chunk.rfind("\n") + 1]
        self.pos += len(complete.encode("utf-8"))
        for line in complete.splitlines():
            if '"tool_use"' not in line and '"tool_result"' not in line and '"user"' not in line:
                continue
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            content = (rec.get("message") or {}).get("content")
            if rec.get("type") == "user" and (isinstance(content, str) or
                                              any(b.get("type") == "text" for b in content or ())):
                self.prompted = True
            for block in content if isinstance(content, list) else ():
                if block.get("type") == "tool_use" and block.get("name") == self.tool and block.get("input") == self.inp:
                    self.candidates.add(block.get("id"))
                elif block.get("type") == "tool_result":
                    self.done.add(block.get("tool_use_id"))

    def resolved(self):
        self.scan()
        # 아직 기록되지 않은 tool_use가 있을 수 있으므로 결과 없는 후보가 하나도 없을 때만 처리된 것으로 본다
        current = self.candidates - self.stale
        return bool(current) and current <= self.done


def last_assistant_text(path):
    try:
        with open(path, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - TAIL_BYTES))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return ""
    for line in reversed(lines):
        if '"assistant"' not in line:
            continue
        try:
            rec = json.loads(line)
        except ValueError:
            continue
        texts = [b.get("text", "") for b in (rec.get("message") or {}).get("content") or () if b.get("type") == "text"]
        if rec.get("type") == "assistant" and any(texts):
            return "\n".join(texts)
    return ""


def frontmost_bundle():
    run = lambda *args: subprocess.run(["/usr/bin/lsappinfo", *args], capture_output=True, text=True, check=False).stdout
    out = run("info", "-only", "bundleid", run("front").strip())
    # "CFBundleIdentifier"="com.jetbrains.pycharm"
    return out.rpartition("=")[2].strip().strip('"') or None


def decide(behavior, message=None, permissions=None):
    decision = {"behavior": behavior}
    if message:
        decision["message"] = message
    if permissions:
        decision["updatedPermissions"] = permissions
    json.dump({"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": decision}}, sys.stdout)


def target_focused():
    """Claude Code가 떠 있는 앱(터미널/IDE)이 맨 앞인지.

    보고 있는 창에서 알림을 누르면 포커스가 잠깐 빠졌다 돌아오며 PyCharm UI가 통째로 깨지는 일이 있어서,
    보고 있는 동안엔 알림을 띄우지 않는다.
    """
    target = os.environ.get("__CFBundleIdentifier")
    return bool(target) and frontmost_bundle() == target


def notify(title, subtitle, body, buttons, timeout):
    """본문을 누르면 알림 앱이 Claude Code가 떠 있는 앱(터미널/IDE)을 앞으로 가져온다 (--activate)."""
    args = [str(NOTIFIER), "--id", str(uuid.uuid4()), "--title", title, "--subtitle", subtitle, "--body", body,
            "--buttons", buttons, "--timeout", str(max(1, int(timeout)))]
    target = os.environ.get("__CFBundleIdentifier")
    if target:
        args += ["--activate", target]
    return subprocess.Popen(
        args,
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
    )


def on_stop(req):
    if not NOTIFIER.exists() or target_focused():
        return
    path, cwd = req.get("transcript_path", ""), req.get("cwd", "")
    transcript = Transcript(path)  # 생성할 때 지금까지의 기록을 읽어 둔다: 이후 새 메시지만 본다
    transcript.prompted = False
    body = req.get("last_assistant_message") or last_assistant_text(path) or "응답을 마쳤어요."
    notifier = notify("Claude · " + (Path(cwd).name or "작업 완료"), "작업 완료", clip(body), "none", MAX_WAIT)
    signal.signal(signal.SIGTERM, lambda *_: (notifier.terminate(), sys.exit(0)))
    while notifier.poll() is None:
        transcript.scan()
        if transcript.prompted:
            notifier.terminate()  # 사용자가 이미 돌아와 다음 메시지를 보냈다
            notifier.wait()
            log(req, "none", "prompted")
            return
        time.sleep(POLL_SECONDS)
    log(req, "none", notifier.stdout.read().strip())


def on_permission(req):
    started = time.time()
    tool, inp = req.get("tool_name", ""), req.get("tool_input") or {}
    suggestions = req.get("permission_suggestions") or []
    buttons = buttons_for(tool, suggestions)
    if not NOTIFIER.exists():
        log(req, buttons, "no-notifier")
        return  # 결정 없이 끝내면 터미널 프롬프트로 처리된다

    transcript = Transcript(req.get("transcript_path", ""), tool, inp)
    if req.get("permission_mode") == "auto":
        deadline = time.time() + AUTO_MODE_GRACE
        while time.time() < deadline:
            if transcript.resolved():
                log(req, buttons, "auto-resolved")
                return
            time.sleep(POLL_SECONDS)

    # 보고 있는 동안엔 띄우지 않다가, 프롬프트가 남은 채 다른 앱으로 옮기면 그때 띄운다
    while target_focused():
        if transcript.resolved():
            log(req, buttons, "resolved-while-focused")
            return
        if time.time() - started > MAX_WAIT:
            return
        time.sleep(POLL_SECONDS)

    cwd = req.get("cwd", "")
    subtitle, body = summarize(tool, inp)
    if buttons == "always":
        body += "\n항상 허용: " + clip(suggestion_text(suggestions), 80)
    notifier = notify("Claude · " + (Path(cwd).name or "권한 요청"), subtitle, body, buttons,
                      MAX_WAIT - (time.time() - started))
    # Claude Code가 훅 timeout으로 SIGTERM을 보내면 알림도 같이 정리한다
    signal.signal(signal.SIGTERM, lambda *_: (notifier.terminate(), sys.exit(0)))

    while notifier.poll() is None:
        if transcript.resolved():
            notifier.terminate()  # 알림을 지우고 끝난다
            notifier.wait()
            log(req, buttons, "resolved-elsewhere")
            return
        time.sleep(POLL_SECONDS)

    result = notifier.stdout.read().strip()
    log(req, buttons, result)
    if result == "allow":
        decide("allow")
    elif result == "always":
        decide("allow", permissions=suggestions)
    elif result == "deny":
        decide("deny", "사용자가 알림에서 거부했습니다.")
    # click: 알림 앱이 이미 창을 앞으로 가져왔다. 결정 없이 끝내 터미널 프롬프트에서 답하게 한다


def main():
    req = json.load(sys.stdin)
    if req.get("hook_event_name") == "Stop":
        on_stop(req)
    else:
        on_permission(req)


if __name__ == "__main__":
    main()
