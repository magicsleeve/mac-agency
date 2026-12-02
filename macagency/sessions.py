"""세션별 마지막 상태 (고정한 세션의 아이콘에 쓴다).

대기 요청은 훅이 끝나면 사라지지만, 세션은 여전히 사용자를 기다릴 수 있다. 예: 작업 완료 알림을 답장 없이
닫으면 에이전트는 다음 지시를 기다리는 채로 남는다(!). 그래서 요청이 끝날 때의 상태를 따로 남긴다.

  permission: 승인 대기 (알림에서 답하지 않아 터미널 프롬프트가 남음)
  stop: 다음 지시 대기
  working: 진행 중
상태 이벤트 훅(UserPromptSubmit·PostToolUse → working, SessionEnd → 기록·고정 삭제)이 있으면 그것이 가장 정확하다.

파일: <state_home>/sessions/<agent>-<세션 해시>.json (세션마다 따로 써서 동시에 끝나는 훅끼리 덮어쓰지 않는다)
"""

import hashlib
import json
import os
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

from macagency import paths
from macagency.model import Request, Result
from macagency.pending import atomic_write

SCHEMA = 1
KEEP_SECONDS = 7 * 86400


def _path(agent: str, session: str):
    digest = hashlib.sha1(session.encode("utf-8")).hexdigest()[:16]
    return paths.state_home() / "sessions" / ("%s-%s.json" % (agent, digest))


def _transcript(request: Request) -> Optional[str]:
    watch = request.watch
    if watch is not None and watch.type == "claude-transcript":
        return watch.params.get("path") or None
    return None


def status_after(request: Request, result: Result) -> str:
    """요청이 끝난 뒤 세션이 무엇을 기다리는지."""
    if not request.wait:  # 알림만 띄운 경우(Copilot): 응답을 모르니 요청 종류 그대로. 상태 이벤트가 이어서 바꾼다
        return request.kind if request.kind in ("permission", "stop") else "working"
    if request.kind == "permission":
        answered = result.outcome in ("allow", "always", "deny") or result.reason == "resolved-elsewhere"
        return "working" if answered else "permission"
    if request.kind == "stop":
        continued = result.outcome == "reply" or result.reason == "prompted"
        return "working" if continued else "stop"
    return "working"


def record(request: Request, status: str, expired: bool = False) -> None:
    """요청이 끝난 뒤의 세션 상태를 남긴다.

    expired: 응답을 기다리다 시간이 지났다. 세션이 아직 기다리면(permission·stop) 그 요청을 남겨 두어, 메뉴가
    입력을 막고 "시간 초과"를 보여 준다. 세션이 다음으로 넘어가면(상태 훅이 기록을 새로 쓰면) 사라진다.
    """
    if not request.session:
        return
    transcript = _transcript(request)
    try:
        offset = os.path.getsize(transcript) if transcript else None
    except OSError:
        offset = None
    from macagency.apps import agent_pid

    previous = _read(request.agent, request.session)
    data = {"schema": SCHEMA, "agent": request.agent, "session": request.session, "status": status,
            "updated": time.time(), "transcript": transcript, "offset": offset,
            "agent_pid": agent_pid() or previous.get("agent_pid")}
    if expired and status in ("permission", "stop"):
        data["expired"] = {"kind": request.kind, "title": request.subtitle or request.title, "body": request.body,
                           "detail": request.detail,
                           "actions": list(request.actions), "cwd": request.cwd,
                           "project": Path(request.cwd).name if request.cwd else "",
                           "target_bundle": request.target_bundle, "at": time.time()}
    try:
        atomic_write(_path(request.agent, request.session), json.dumps(data, ensure_ascii=False) + "\n")
    except OSError:
        pass  # 상태 기록이 실패해도 요청 처리에는 영향이 없어야 한다


def _read(agent: str, session: str) -> Dict[str, Any]:
    try:
        data = json.loads(_path(agent, session).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) and data.get("schema") == SCHEMA else {}


def set_status(agent: str, session: str, status: str, process: Optional[int] = None) -> None:
    """상태 이벤트 훅(사용자 지시·도구 실행 끝·세션 종료)이 부른다. ended면 기록과 고정을 지운다.

    process: 에이전트 PID (apps.agent_pid). 훅만 넘긴다. 다른 프로세스가 부를 때는 이전 값을 유지한다.
    """
    if not session:
        return
    path = _path(agent, session)
    if status == "ended":
        from macagency import pins  # pins가 sessions를 불러오므로 늦게 import

        pins.remove(agent, session)
        try:
            path.unlink()
        except OSError:
            pass
        return
    previous = _read(agent, session)
    data = {"schema": SCHEMA, "agent": agent, "session": session, "status": status, "updated": time.time(),
            "transcript": None, "offset": None,
            "agent_pid": process or previous.get("agent_pid")}
    try:
        atomic_write(path, json.dumps(data, ensure_ascii=False) + "\n")
    except OSError:
        pass


def expired_requests(agent: str) -> List[Dict[str, Any]]:
    """시간이 지나 끝난 요청 중 세션이 아직 그대로 기다리는 것 (menu-state). 에이전트가 종료됐으면 뺀다."""
    from macagency.pending import _process_alive

    result = []
    try:
        files = list((paths.state_home() / "sessions").glob("%s-*.json" % agent))
    except OSError:
        return result
    for path in files:
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not (isinstance(data, dict) and data.get("schema") == SCHEMA and isinstance(data.get("expired"), dict)):
            continue
        if data.get("status") not in ("permission", "stop") or time.time() - (data.get("updated") or 0) > KEEP_SECONDS:
            continue
        if data.get("agent_pid") and not _process_alive(data["agent_pid"]):
            continue
        result.append(dict(data["expired"], session=data["session"]))
    return sorted(result, key=lambda item: item.get("at") or 0)


def clear_expired(agent: str, session: str) -> bool:
    """메뉴의 ✕: 시간 초과 표시만 지운다 (세션 상태는 그대로)."""
    data = _read(agent, session)
    if "expired" not in data:
        return False
    del data["expired"]
    try:
        atomic_write(_path(agent, session), json.dumps(data, ensure_ascii=False) + "\n")
    except OSError:
        return False
    return True


def current_or(agent: str, session: str, default: str) -> str:
    """기록된 상태, 없으면 default."""
    status = _read(agent, session).get("status")
    return status if isinstance(status, str) and status else default


def find_by_process(agent: str, process: int) -> Optional[str]:
    """그 에이전트 프로세스에서 가장 최근에 기록된 세션 ID. /clear 등으로 같은 프로세스에서 세션이 바뀌면 새 세션이 나온다."""
    best = None
    try:
        paths_ = list((paths.state_home() / "sessions").glob("%s-*.json" % agent))
    except OSError:
        return None
    for path in paths_:
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if (isinstance(data, dict) and data.get("schema") == SCHEMA and data.get("agent") == agent
                and data.get("agent_pid") == process and data.get("session")):
            if best is None or (data.get("updated") or 0) > (best.get("updated") or 0):
                best = data
    return best["session"] if best else None


def current(agent: str, session: str) -> str:
    """permission | stop | working. 기록이 없거나 오래됐으면 working."""
    try:
        data = json.loads(_path(agent, session).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return "working"
    if not isinstance(data, dict) or data.get("schema") != SCHEMA:
        return "working"
    if time.time() - (data.get("updated") or 0) > KEEP_SECONDS:
        return "working"
    # transcript 변화로 추측하지 않는다: Claude는 Stop 훅 뒤에도 마지막 답변 줄을 늦게 쓰기도 해서 '!'가 '–'로 잘못
    # 바뀌었다. 진행 여부는 상태 이벤트 훅(UserPromptSubmit·PostToolUse)만 바꾼다.
    status = data.get("status")
    return status if status in ("permission", "stop") else "working"


def prune() -> None:
    directory = paths.state_home() / "sessions"
    try:
        for path in directory.glob("*.json"):
            if time.time() - path.stat().st_mtime > KEEP_SECONDS:
                path.unlink()
    except OSError:
        pass
