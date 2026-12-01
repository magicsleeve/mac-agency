"""메뉴에 고정(핀)한 세션.

핀을 꽂은 세션은 대기 요청이 없어도 메뉴의 에이전트 줄에 아이콘이 남는다:
승인 대기 ?, 답장(다음 지시) 대기 !, 진행 중 -. 요청이 끝난 뒤의 상태는 sessions.py가 기억한다.
파일: <state_home>/pins.json  {"schema": 1, "pins": [{"agent", "session", "project", "cwd", "target_bundle", "pinned_at"}]}
"""

import json
import os
import time
from typing import Any, Dict, List

from macagency import paths, pending, sessions
from macagency.pending import atomic_write

SCHEMA = 1


def path():
    return paths.state_home() / "pins.json"


def load() -> List[Dict[str, Any]]:
    try:
        data = json.loads(path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    if not isinstance(data, dict) or data.get("schema") != SCHEMA or not isinstance(data.get("pins"), list):
        return []
    return [p for p in data["pins"] if isinstance(p, dict) and p.get("agent") and p.get("session")]


def _save(pins: List[Dict[str, Any]]) -> None:
    atomic_write(path(), json.dumps({"schema": SCHEMA, "pins": pins}, ensure_ascii=False, indent=2) + "\n")


def add(agent: str, session: str, project: str, cwd: str, target_bundle, launch=None) -> Dict[str, Any]:
    pins = load()
    for pin in pins:
        if (pin["agent"], pin["session"]) == (agent, session):
            return pin
    pin = {"agent": agent, "session": session, "project": project, "cwd": cwd, "target_bundle": target_bundle,
           "pinned_at": time.time()}
    if launch:
        pin["launch"] = launch
    _save(pins + [pin])
    return pin


def add_from_request(request_id: str) -> Dict[str, Any]:
    """대기 요청이 속한 세션을 고정한다."""
    entry = pending.find(request_id)
    if entry is None:
        raise ValueError("대기 중인 요청을 찾을 수 없습니다.")
    if not entry.get("session"):
        raise ValueError("세션 정보가 없는 요청입니다 (이전 버전 훅).")
    return add(entry["agent"], entry["session"], entry.get("project") or "", entry.get("cwd") or "",
               entry.get("target_bundle"))


def add_from_expired(agent: str, session: str) -> Dict[str, Any]:
    """시간이 지난 요청 카드에서 그 세션을 고정한다."""
    found = next((e for e in sessions.expired_requests(agent) if e["session"] == session), None)
    if found is None:
        raise ValueError("시간이 지난 요청을 찾을 수 없습니다.")
    return add(agent, session, found.get("project") or "", found.get("cwd") or "", found.get("target_bundle"))


def _current_session(agent: str) -> str:
    """이 프로세스를 실행한 에이전트의 지금 세션 (MCP 서버·pin this 명령에서 부른다)."""
    from macagency.apps import agent_pid

    process = agent_pid()
    if process is None:
        raise ValueError("Couldn't find the %s process that started this command." % agent)
    session = sessions.find_by_process(agent, process)
    if session is None:
        raise ValueError("Mac Agency hasn't seen this %s session yet. Its hooks record a session when you send a "
                         "message; if Mac Agency was installed after this session started, restart the session." % agent)
    return session


def pin_current(agent: str, cwd: str, target_bundle) -> Dict[str, Any]:
    """에이전트가 자기 세션을 고정한다 (MCP pin_session)."""
    session = _current_session(agent)
    return add(agent, session, os.path.basename(cwd.rstrip("/")) if cwd else "", cwd, target_bundle)


def unpin_current(agent: str) -> bool:
    return remove(agent, _current_session(agent))


def remove(agent: str, session: str) -> bool:
    pins = load()
    kept = [p for p in pins if (p["agent"], p["session"]) != (agent, session)]
    if len(kept) != len(pins):
        _save(kept)
    return len(kept) != len(pins)


def for_agent(agent: str, entries: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """menu-state용: 고정한 세션과 지금 상태. 승인 대기가 있으면 그것을, 없으면 답장 대기를 가리킨다."""
    result = []
    for pin in load():
        if pin["agent"] != agent:
            continue
        mine = sorted((e for e in entries if e.get("agent") == agent and e.get("session") == pin["session"]),
                      key=lambda e: (e.get("kind") != "permission", e.get("created") or 0))
        if mine:
            status = mine[0].get("kind")
        else:
            # 요청이 끝났어도 세션은 여전히 기다릴 수 있다 (예: 완료 알림을 답장 없이 닫음 → 다음 지시 대기)
            status = {"permission": "permission", "stop": "stop"}.get(sessions.current(agent, pin["session"]), "none")
        result.append({"session": pin["session"], "project": pin.get("project") or "", "cwd": pin.get("cwd") or "",
                       "target_bundle": pin.get("target_bundle"), "status": status,
                       "pending_id": mine[0].get("id") if mine else None})
    return result
