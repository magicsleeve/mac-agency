"""Antigravity CLI(agy) 1.5.x 훅 변환기.

형식 근거: https://antigravity.google/docs/hooks (공통 입력 conversationId·workspacePaths·transcriptPath,
PreToolUse 입력 toolCall.name/args와 decision 응답, Stop 응답 {"decision":"continue","reason":...}).
미확인: agy CLI가 문서의 전역 경로 ~/.gemini/config/hooks.json을 실제로 읽는지.
PreToolUse는 권한이 필요 없는 호출에도 매번 실행돼 등록하지 않는다(EVENTS에 없음). 변환만 지원한다.
"""

from typing import Any, Dict, Optional

from macagency.i18n import t
from macagency.model import PayloadError
from macagency.protocol import v1
from macagency.text import summarize_tool, title, tool_detail

AGENT = "antigravity"
NAME = "antigravity/v1_5"
MIN_VERSION = "1.5"
MAX_VERSION = "2.0"
VERIFIED = "1.5.18"
PROTOCOL = 1
SOURCES = ("https://antigravity.google/docs/hooks",)
CONFIG_PATH = "~/.gemini/config/hooks.json"
LAYOUT = "named"
EVENTS = {
    "Stop": {"timeout": 1800},
}
LABEL = "Antigravity"


def _cwd(payload: Dict[str, Any]) -> str:
    paths = payload.get("workspacePaths") or [""]
    return paths[0] if isinstance(paths, list) and paths and isinstance(paths[0], str) else ""


def to_request(event: str, payload: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    cwd = _cwd(payload)
    common = dict(cwd=cwd, session=payload.get("conversationId") or "", focus="skip", cancel_on_focus=True)
    if event == "PreToolUse":
        call = payload.get("toolCall")
        if not isinstance(call, dict) or not isinstance(call.get("name"), str):
            raise PayloadError("PreToolUse에 toolCall.name이 없습니다")
        subtitle, body = summarize_tool(call["name"], call.get("args") or {})
        return v1.request("permission", AGENT, title(LABEL, cwd, t("permission_request")), body, subtitle=subtitle,
                          actions=["allow", "deny"], timeout=1740, detail=tool_detail(call["name"], call.get("args") or {}),
                          log={"hook": NAME, "tool": call["name"]}, **common)
    if event == "Stop":
        return v1.request("stop", AGENT, title(LABEL, cwd, t("task_done")), t("finished"), subtitle=t("task_done"),
                          actions=["reply"], timeout=EVENTS[event]["timeout"] - 60, log={"hook": NAME}, **common)
    return None


def to_output(event: str, payload: Dict[str, Any], result: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    outcome = result.get("outcome")
    if event == "PreToolUse" and outcome == "allow":
        return {"decision": "auto_approve"}
    if event == "PreToolUse" and outcome == "deny":
        return {"decision": "deny", "reason": t("denied_by_user")}
    if event == "Stop" and outcome == "reply" and (result.get("text") or "").strip():
        return {"decision": "continue", "reason": result["text"].strip()}
    return None
