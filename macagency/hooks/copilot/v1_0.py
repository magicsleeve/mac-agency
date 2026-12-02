"""GitHub Copilot CLI 1.0.x 훅 변환기 (알림 전용).

형식 근거: `copilot help hooks`, `copilot help config`, 실제 입력(capture, 1.0.117).
permissionRequest: {hookName, sessionId, timestamp, cwd, toolName, toolInput, permissionSuggestions}.
  toolInput엔 설명이 없지만, 훅보다 먼저 세션 기록(events.jsonl)의 tool.execution_start에 description이 남는다.
agentStop: {sessionId, timestamp, cwd, transcriptPath, stopReason, stop_hook_active}. 마지막 메시지는 없어서
  transcriptPath(events.jsonl)의 마지막 assistant.message에서 읽는다. 도움말에 문서화된 결정 응답은 preToolUse의
deny/ask뿐이고 permissionRequest 승인이나 agentStop 이어가기 형식은 없어서, 알림만 띄우고 기다리지 않는다.
"""

import json
import os
from typing import Any, Dict, Optional, Tuple

from macagency.i18n import t
from macagency.model import PayloadError
from macagency.protocol import v1
from macagency.text import full_text, summarize_message, summarize_tool, title, tool_detail

AGENT = "copilot"
NAME = "copilot/v1_0"
MIN_VERSION = "1.0"
MAX_VERSION = "2.0"
VERIFIED = "1.0.117"
PROTOCOL = 1
SOURCES = ("copilot help hooks (1.0.117)", "copilot help config (1.0.117)")
CONFIG_PATH = "~/.copilot/hooks/macagency.json"
LAYOUT = "flat"
EVENTS = {
    "permissionRequest": {"timeout": 30},
    "agentStop": {"timeout": 30},
}
LABEL = "Copilot"

# 알림 없이 세션 상태만 기록하는 이벤트: 세션 시작 → + 버튼으로 연 세션이면 고정, 사용자 지시·도구 실행 끝 → 진행 중, 세션 종료 → 기록·고정 삭제
STATUS_EVENTS = {
    "sessionStart": {"timeout": 10},  # + 버튼으로 연 세션을 고정 (launch.py)
    "userPromptSubmitted": {"timeout": 10},
    "postToolUse": {"timeout": 10},
    "sessionEnd": {"timeout": 10},
}


def to_status(event: str, payload: Dict[str, Any]) -> Optional[Tuple[str, str]]:
    session = payload.get("sessionId")
    if not isinstance(session, str) or not session:
        return None
    if event == "sessionStart":
        return session, "started"
    return session, "ended" if event == "sessionEnd" else "working"
TAIL_BYTES = 256 * 1024


def _args(value: Any) -> Any:
    if isinstance(value, str):  # toolArgs가 JSON 문자열로 올 수 있다
        try:
            return json.loads(value)
        except ValueError:
            return value
    return value


def events_path(payload: Dict[str, Any]) -> str:
    path = payload.get("transcriptPath")
    if isinstance(path, str) and path:
        return path
    session = payload.get("sessionId")
    if not isinstance(session, str) or not session or "/" in session or session.startswith("."):
        return ""
    home = os.environ.get("COPILOT_HOME") or os.path.expanduser("~/.copilot")
    return os.path.join(home, "session-state", session, "events.jsonl")


def _this_turn(path: str):
    """이번 사용자 메시지 이후의 기록을 최근 것부터. 파일이 없으면 빈 목록."""
    try:
        with open(path, "rb") as stream:
            stream.seek(0, os.SEEK_END)
            stream.seek(max(0, stream.tell() - TAIL_BYTES))
            lines = stream.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return
    for line in reversed(lines):
        try:
            record = json.loads(line)
        except ValueError:
            continue
        if not isinstance(record, dict):
            continue
        if record.get("type") == "user.message":
            return
        yield record.get("type"), record.get("data") or {}


def tool_description(path: str, tool: str, tool_input: Any) -> str:
    """같은 도구·같은 입력으로 시작된 실행 기록의 description."""
    if not path or not isinstance(tool_input, dict):
        return ""
    for kind, data in _this_turn(path):
        arguments = data.get("arguments")
        if kind != "tool.execution_start" or data.get("toolName") != tool or not isinstance(arguments, dict):
            continue
        if all(arguments.get(key) == value for key, value in tool_input.items()):
            return str(arguments.get("description") or "")
    return ""


def last_message(path: str) -> str:
    for kind, data in _this_turn(path) if path else ():
        content = data.get("content")
        if kind == "assistant.message" and isinstance(content, str) and content.strip():
            return content
    return ""


def to_request(event: str, payload: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    cwd = payload.get("cwd") or ""
    common = dict(cwd=cwd, session=payload.get("sessionId") or "", focus="skip", wait=False)
    if event == "permissionRequest":
        tool = payload.get("toolName")
        if not isinstance(tool, str) or not tool:
            raise PayloadError("permissionRequest에 toolName이 없습니다")
        # 실제 입력은 toolInput. 문서의 toolArgs(JSON 문자열일 수 있음)도 받는다
        tool_input = payload.get("toolInput") if "toolInput" in payload else _args(payload.get("toolArgs"))
        if not isinstance(tool_input, dict):
            raise PayloadError("permissionRequest에 toolInput이 없습니다")
        if not tool_input.get("description"):
            description = tool_description(events_path(payload), tool, tool_input)
            if description:
                tool_input = dict(tool_input, description=description)
        subtitle, body = summarize_tool(tool, tool_input)
        return v1.request("permission", AGENT, title(LABEL, cwd, t("permission_request")), body,
                          subtitle=subtitle + t("click_to_open"), detail=tool_detail(tool, tool_input),
                          log={"hook": NAME, "tool": tool}, **common)
    if event == "agentStop":
        message = payload.get("lastAssistantMessage") or last_message(events_path(payload)) or t("finished")
        return v1.request("stop", AGENT, title(LABEL, cwd, t("task_done")), summarize_message(message), subtitle=t("task_done"),
                          detail=full_text(message), log={"hook": NAME}, **common)
    return None


def to_output(event: str, payload: Dict[str, Any], result: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    return None
