"""Codex CLI 0.172 훅 변환기.

형식 근거: Codex Hooks 문서. PermissionRequest 출력은 hookSpecificOutput.decision.behavior,
Stop은 {"decision":"block","reason":...}로 다음 지시를 이어간다.
transcript 형식은 안정 인터페이스가 아니라고 문서에 있으므로 감시하지 않는다.
PermissionRequest가 Codex 자체 승인 프롬프트보다 먼저 실행되는지(동시에 뜨는지) 확인되지 않아,
대상 앱을 보고 있으면 알림 없이 바로 넘기고(skip), 알림 중 돌아오면 거둔다.
"""

from typing import Any, Dict, Optional, Tuple

from macagency.i18n import t
from macagency.model import PayloadError
from macagency.protocol import v1
from macagency.text import full_text, summarize_message, summarize_tool, title, tool_detail

AGENT = "codex"
NAME = "codex/v0_172"
MIN_VERSION = "0.172"
MAX_VERSION = "1.0"
VERIFIED = "0.172.0"
PROTOCOL = 1
SOURCES = ("https://developers.openai.com/codex/hooks", "codex features list: hooks stable")
CONFIG_PATH = "~/.codex/hooks.json"
LAYOUT = "grouped"
EVENTS = {
    "PermissionRequest": {"timeout": 1800, "matcher": "*"},
    "Stop": {"timeout": 1800, "matcher": "*"},
}
LABEL = "Codex"

# 알림 없이 세션 상태만 기록하는 이벤트: 세션 시작 → + 버튼으로 연 세션이면 고정, 사용자 지시·도구 실행 끝 → 진행 중
STATUS_EVENTS = {
    "SessionStart": {"timeout": 10, "matcher": "*"},  # + 버튼으로 연 세션을 고정 (launch.py)
    "UserPromptSubmit": {"timeout": 10},
    "PostToolUse": {"timeout": 10, "matcher": "*"},
}


def to_status(event: str, payload: Dict[str, Any]) -> Optional[Tuple[str, str]]:
    session = payload.get("session_id")
    if not isinstance(session, str) or not session:
        return None
    if event == "SessionStart":
        return session, "started"
    return session, "working"
DECIDABLE = ("Bash", "apply_patch")


def to_request(event: str, payload: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    cwd = payload.get("cwd") or ""
    common = dict(cwd=cwd, session=payload.get("session_id") or "", log={"hook": NAME})
    if event == "PermissionRequest":
        tool = payload.get("tool_name")
        if not isinstance(tool, str) or not tool or "tool_input" not in payload:
            raise PayloadError("PermissionRequest에 tool_name/tool_input이 없습니다")
        subtitle, body = summarize_tool(tool, payload["tool_input"])
        actions = ["allow", "deny"] if tool in DECIDABLE or tool.startswith("mcp__") else []
        common["log"]["tool"] = tool
        return v1.request(
            "permission", AGENT, title(LABEL, cwd, t("permission_request")), body, subtitle=subtitle, actions=actions,
            detail=tool_detail(tool, payload["tool_input"]),
            focus="skip", cancel_on_focus=True, timeout=EVENTS[event]["timeout"] - 60, **common,
        )
    if event == "Stop":
        message = payload.get("last_assistant_message") or t("finished")
        return v1.request(
            "stop", AGENT, title(LABEL, cwd, t("task_done")), summarize_message(message), subtitle=t("task_done"), actions=["reply"],
            detail=full_text(message), focus="skip", cancel_on_focus=True, timeout=EVENTS[event]["timeout"] - 60, **common,
        )
    return None


def to_output(event: str, payload: Dict[str, Any], result: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    outcome = result.get("outcome")
    if event == "PermissionRequest" and outcome in ("allow", "deny"):
        decision: Dict[str, Any] = {"behavior": outcome}
        if outcome == "deny":
            decision["message"] = t("denied_by_user")
        return {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": decision}}
    if event == "Stop" and outcome == "reply" and (result.get("text") or "").strip():
        return {"decision": "block", "reason": result["text"].strip()}
    return None
