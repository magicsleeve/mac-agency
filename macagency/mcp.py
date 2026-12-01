"""MCP 서버 (stdio): 에이전트가 자기 세션을 메뉴 막대에 고정·해제한다.

에이전트가 세션마다 이 서버를 자식 프로세스로 띄운다. 서버는 세션 ID를 모르지만, 부모(에이전트) PID를 알고
훅이 세션 ID와 그 PID를 함께 기록해 두므로(sessions.find_by_process) 자기 세션을 찾을 수 있다.

프로토콜: 줄 단위 JSON-RPC 2.0 (MCP stdio transport). 표준 라이브러리만 쓴다.
"""

import json
import os
import sys
from typing import Any, Dict, Optional

from macagency import __version__, pins
from macagency.apps import guess_target_bundle

SUPPORTED_VERSIONS = ("2025-06-18", "2025-03-26", "2024-11-05")
INSTRUCTIONS = ("Mac Agency shows coding-agent sessions in the macOS menu bar. When the user asks to pin, keep, "
                "track or show this session in the menu bar, call pin_session; to stop showing it, call unpin_session.")
_EMPTY = {"type": "object", "properties": {}, "additionalProperties": False}
TOOLS = [
    {"name": "pin_session", "title": "Pin this session to the menu bar",
     "description": "Pin the current agent session to the Mac Agency menu bar, so its state stays visible even when "
                    "nothing is waiting: ? waiting for approval, ! waiting for the user's next instruction, - working.",
     "inputSchema": _EMPTY},
    {"name": "unpin_session", "title": "Unpin this session",
     "description": "Remove the current agent session from the Mac Agency menu bar.",
     "inputSchema": _EMPTY},
]


def _call(agent: str, name: str) -> Dict[str, Any]:
    try:
        if name == "pin_session":
            pin = pins.pin_current(agent, os.getcwd(), guess_target_bundle())
            text = "Pinned this %s session (%s) to the Mac Agency menu bar." % (agent, pin.get("project") or pin["session"])
        elif name == "unpin_session":
            text = ("Unpinned this %s session." if pins.unpin_current(agent) else "This %s session wasn't pinned.") % agent
        else:
            return {"content": [{"type": "text", "text": "Unknown tool: %s" % name}], "isError": True}
    except ValueError as error:
        return {"content": [{"type": "text", "text": str(error)}], "isError": True}
    return {"content": [{"type": "text", "text": text}]}


def handle(agent: str, message: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """요청 하나에 대한 응답. 알림(id 없음)이면 None."""
    method = message.get("method")
    if "id" not in message:
        return None
    reply: Dict[str, Any] = {"jsonrpc": "2.0", "id": message["id"]}
    params = message.get("params") or {}
    if method == "initialize":
        requested = params.get("protocolVersion")
        reply["result"] = {
            "protocolVersion": requested if requested in SUPPORTED_VERSIONS else SUPPORTED_VERSIONS[0],
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "macagency", "version": __version__},
            "instructions": INSTRUCTIONS,
        }
    elif method == "ping":
        reply["result"] = {}
    elif method == "tools/list":
        reply["result"] = {"tools": TOOLS}
    elif method == "tools/call":
        reply["result"] = _call(agent, params.get("name"))
    else:
        reply["error"] = {"code": -32601, "message": "Method not found: %s" % method}
    return reply


def serve(agent: str, stdin=None, stdout=None) -> None:
    stdin = stdin or sys.stdin
    stdout = stdout or sys.stdout
    for line in stdin:
        line = line.strip()
        if not line:
            continue
        try:
            message = json.loads(line)
            if not isinstance(message, dict):
                raise ValueError("not an object")
        except ValueError:
            reply: Optional[Dict[str, Any]] = {"jsonrpc": "2.0", "id": None,
                                               "error": {"code": -32700, "message": "Parse error"}}
        else:
            reply = handle(agent, message)
        if reply is not None:
            stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
            stdout.flush()
