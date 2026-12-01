"""GitHub Copilot CLI 1.0.x 훅 변환기 (알림 전용).

형식 근거: `copilot help hooks`, `copilot help config` (1.0.117). permissionRequest·agentStop은 camelCase
필드(sessionId, cwd, toolName, toolArgs)를 받는다. 도움말에 문서화된 결정 응답은 preToolUse의
deny/ask뿐이고 permissionRequest 승인이나 agentStop 이어가기 형식은 없어서, 알림만 띄우고 기다리지 않는다.
"""

import json
from typing import Any, Dict, Optional

from macagency.i18n import t
from macagency.model import PayloadError
from macagency.protocol import v1
from macagency.text import clip, summarize_tool, title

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


def _args(value: Any) -> Any:
    if isinstance(value, str):  # toolArgs가 JSON 문자열로 올 수 있다
        try:
            return json.loads(value)
        except ValueError:
            return value
    return value


def to_request(event: str, payload: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    cwd = payload.get("cwd") or ""
    common = dict(cwd=cwd, session=payload.get("sessionId") or "", focus="skip", wait=False)
    if event == "permissionRequest":
        tool = payload.get("toolName")
        if not isinstance(tool, str) or not tool:
            raise PayloadError("permissionRequest에 toolName이 없습니다")
        subtitle, body = summarize_tool(tool, _args(payload.get("toolArgs")))
        return v1.request("permission", AGENT, title(LABEL, cwd, t("permission_request")), body,
                          subtitle=subtitle + t("click_to_open"), log={"hook": NAME, "tool": tool}, **common)
    if event == "agentStop":
        message = payload.get("lastAssistantMessage") or t("finished")
        return v1.request("stop", AGENT, title(LABEL, cwd, t("task_done")), clip(message), subtitle=t("task_done"),
                          log={"hook": NAME}, **common)
    return None


def to_output(event: str, payload: Dict[str, Any], result: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    return None
