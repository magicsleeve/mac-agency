"""Claude Code 2.1.x 훅 변환기.

PermissionRequest: 터미널 프롬프트가 훅과 동시에 뜨고, 다른 곳에서 응답해도 훅은 끝나지 않는다
  (claudebar에서 실험으로 확인). 그래서 transcript를 감시해 응답되면 알림을 거둔다.
Stop: {"decision":"block","reason":...}를 내면 멈추지 않고 reason을 다음 지시로 이어간다.
"""

import json
import os
from typing import Any, Dict, Optional, Tuple

from macagency.apps import agent_pid
from macagency.i18n import t
from macagency.model import PayloadError
from macagency.protocol import v1
from macagency.text import clip, full_text, headline, summarize_message, summarize_tool, title, tool_detail

AGENT = "claude"
NAME = "claude/v2_1"
MIN_VERSION = "2.1"
MAX_VERSION = "3.0"
VERIFIED = "2.1.333"
PROTOCOL = 1
SOURCES = (
    "claudebar/permission_hook.py (2026-11 실사용 검증된 입력·출력)",
    "https://code.claude.com/docs/en/hooks",
)
CONFIG_PATH = "~/.claude/settings.json"
LAYOUT = "grouped"
EVENTS = {
    "PermissionRequest": {"timeout": 1900},
    "Stop": {"timeout": 1900},
}
LABEL = "Claude"

# 알림 없이 세션 상태만 기록하는 이벤트: 세션 시작 → + 버튼으로 연 세션이면 고정, 사용자 지시·도구 실행 끝 → 진행 중, 세션 종료 → 기록·고정 삭제
STATUS_EVENTS = {
    "SessionStart": {"timeout": 10},  # + 버튼으로 연 세션을 고정 (launch.py)
    "UserPromptSubmit": {"timeout": 10},
    "PostToolUse": {"timeout": 10},
    "SessionEnd": {"timeout": 10},
}


def to_status(event: str, payload: Dict[str, Any]) -> Optional[Tuple[str, str]]:
    session = payload.get("session_id")
    if not isinstance(session, str) or not session:
        return None
    if event == "SessionStart":
        return session, "started"
    return session, "ended" if event == "SessionEnd" else "working"
# 터미널 프롬프트가 예/아니오인 게 확실한 도구만 알림에서 승인·거부한다 (mcp__* 포함)
YES_NO_TOOLS = {"Bash", "Edit", "MultiEdit", "Write", "NotebookEdit", "Read", "Glob", "Grep", "WebFetch", "WebSearch"}
TAIL_BYTES = 256 * 1024


def _wait_seconds(event: str) -> float:
    return EVENTS[event]["timeout"] - 60  # 훅 timeout(SIGTERM) 전에 스스로 정리한다


def _summary(tool: str, inp: Dict[str, Any]):
    if tool == "AskUserQuestion":
        questions = inp.get("questions") or [{}]
        return t("answer_question") + t("click_to_open"), clip(questions[0].get("question", ""))
    if tool == "ExitPlanMode":
        return t("plan_approval") + t("click_to_open"), clip(inp.get("plan", ""))
    subtitle, body = summarize_tool(tool, inp)
    if tool not in YES_NO_TOOLS and not tool.startswith("mcp__"):
        subtitle += t("click_to_open")
    return subtitle, body


def suggestion_text(suggestions) -> str:
    rules = []
    for suggestion in suggestions:
        for rule in (suggestion.get("rules") or ()) if isinstance(suggestion, dict) else ():
            content = rule.get("ruleContent")
            rules.append("%s(%s)" % (rule.get("toolName"), content) if content else str(rule.get("toolName", "")))
    return ", ".join(rule for rule in rules if rule)


def last_assistant_text(path: str) -> str:
    try:
        with open(path, "rb") as stream:
            stream.seek(0, os.SEEK_END)
            stream.seek(max(0, stream.tell() - TAIL_BYTES))
            lines = stream.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return ""
    for line in reversed(lines):
        if '"assistant"' not in line:
            continue
        try:
            record = json.loads(line)
        except ValueError:
            continue
        blocks = (record.get("message") or {}).get("content") or ()
        texts = [b.get("text", "") for b in blocks if isinstance(b, dict) and b.get("type") == "text"]
        if record.get("type") == "assistant" and any(texts):
            return "\n".join(texts)
    return ""


def turn_intent(path: str) -> str:
    """이번 턴에서 도구를 부르기 직전 Claude가 쓴 문장 (예: "설정 파일의 timeout을 고칠게요").

    사용자의 새 메시지를 만나면 멈춘다: 이전 턴의 문장을 이번 요청의 설명으로 쓰지 않는다.
    """
    try:
        with open(path, "rb") as stream:
            stream.seek(0, os.SEEK_END)
            stream.seek(max(0, stream.tell() - TAIL_BYTES))
            lines = stream.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return ""
    for line in reversed(lines):
        try:
            record = json.loads(line)
        except ValueError:
            continue
        if not isinstance(record, dict):
            continue
        content = (record.get("message") or {}).get("content")
        if record.get("type") == "user":
            if isinstance(content, str) or any(isinstance(b, dict) and b.get("type") == "text" for b in content or ()):
                return ""  # 사용자 메시지: 이번 턴의 시작
            continue  # tool_result
        if record.get("type") == "assistant" and isinstance(content, list):
            texts = [b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text"]
            if any(text.strip() for text in texts):
                return headline("\n".join(texts), 100)
    return ""


def _tool_watch(transcript: str, tool: str, inp: Dict[str, Any]) -> Dict[str, Any]:
    watch = {"type": "claude-transcript", "path": transcript, "mode": "tool", "tool": tool, "input": inp}
    pid = agent_pid() if tool == "Bash" else None
    if pid:
        watch["agent_pid"] = pid  # 터미널에서 승인해 명령이 시작되면 바로 알아채도록 (watchers.ClaudeTranscript)
    return watch


def to_request(event: str, payload: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    cwd = payload.get("cwd") or ""
    transcript = payload.get("transcript_path") or ""
    common = dict(cwd=cwd, session=payload.get("session_id") or "")
    if event == "PermissionRequest":
        tool, inp = payload.get("tool_name"), payload.get("tool_input")
        if not isinstance(tool, str) or not tool or not isinstance(inp, dict):
            raise PayloadError("PermissionRequest에 tool_name/tool_input이 없습니다")
        suggestions = payload.get("permission_suggestions") or []
        subtitle, body = _summary(tool, inp)
        if transcript and not (tool == "Bash" and inp.get("description")):
            intent = turn_intent(transcript)  # Bash 외 도구엔 설명이 없어, 직전에 Claude가 쓴 문장을 붙인다
            if intent:
                body = intent + "\n" + body
        actions = []
        if tool in YES_NO_TOOLS or tool.startswith("mcp__"):
            actions = ["allow", "always", "deny"] if suggestions else ["allow", "deny"]
            if suggestions:
                body += "\n" + t("always_allow_rule") + clip(suggestion_text(suggestions), 80)
        return v1.request(
            "permission", AGENT, title(LABEL, cwd, t("permission_request")), body, subtitle=subtitle, actions=actions,
            detail=tool_detail(tool, inp),
            # 터미널 프롬프트가 같이 떠 있으니, 보고 있는 동안엔 대기열에만 올리고 기다린다
            focus="defer", cancel_on_focus=False,
            # auto 모드: 분류기가 먼저 허용하면 알림을 띄우지 않는다
            grace=2.0 if payload.get("permission_mode") == "auto" else 0.0,
            timeout=_wait_seconds(event),
            watch=_tool_watch(transcript, tool, inp) if transcript else None,
            log={"hook": NAME, "tool": tool}, **common,
        )
    if event == "Stop":
        message = payload.get("last_assistant_message") or last_assistant_text(transcript) or t("finished")
        return v1.request(
            "stop", AGENT, title(LABEL, cwd, t("task_done")), summarize_message(message), subtitle=t("task_done"), actions=["reply"],
            detail=full_text(message), focus="skip", cancel_on_focus=True, timeout=_wait_seconds(event),
            watch={"type": "claude-transcript", "path": transcript, "mode": "prompt"} if transcript else None,
            log={"hook": NAME, "stop_hook_active": bool(payload.get("stop_hook_active"))}, **common,
        )
    return None


def to_output(event: str, payload: Dict[str, Any], result: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    outcome = result.get("outcome")
    if event == "PermissionRequest" and outcome in ("allow", "always", "deny"):
        decision: Dict[str, Any] = {"behavior": "deny" if outcome == "deny" else "allow"}
        if outcome == "always" and payload.get("permission_suggestions"):
            decision["updatedPermissions"] = payload["permission_suggestions"]
        if outcome == "deny":
            decision["message"] = t("denied_by_user")
        return {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": decision}}
    if event == "Stop" and outcome == "reply" and (result.get("text") or "").strip():
        return {"decision": "block", "reason": result["text"].strip()}
    # click·dismissed·cancelled 등: 결정 없이 끝내 터미널 프롬프트에서 답하게 한다
    return None
