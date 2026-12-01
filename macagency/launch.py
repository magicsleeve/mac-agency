"""새 세션(+): 터미널에서 에이전트를 실행하고, 시작되면 그 세션을 메뉴에 고정한다.

1. launch(agent, folder): 실행 기록(launches/<id>.json)과 실행 스크립트(launches/<id>.command)를 만들고
   설정의 터미널 명령(launch.terminal)을 실행한다. 스크립트는 폴더로 이동해 MACAGENCY_LAUNCH=<id>를 넣고
   로그인 셸에서 에이전트 명령(launch.<agent>.command)을 실행한다.
2. 에이전트가 켜지면 세션 시작 훅이 MACAGENCY_LAUNCH를 보고 link()를 불러 세션을 고정하고 상태를 '!'(첫 지시 대기)로 둔다.
   같은 터미널에서 /clear 등으로 새 세션이 시작돼도 같은 실행 기록으로 다시 고정된다.

터미널 명령의 자리표시자(값은 셸에 맞게 따옴표 처리된다): {script} {folder} {agent} {command} {launch}
"""

import json
import os
import re
import shlex
import subprocess
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional

from macagency import paths, pins, sessions, settings
from macagency.pending import atomic_write

SCHEMA = 1
AGENTS = ("claude", "codex", "copilot")  # 세션 시작 훅이 있는 에이전트만 (Antigravity는 없음)
STARTING_SECONDS = 120  # 이 시간 안에 시작 훅이 오지 않으면 "시작 중" 표시를 거둔다
KEEP_SECONDS = 7 * 86400
RECENT_LIMIT = 10
_ID = re.compile(r"^[0-9a-f]{32}$")


def _directory() -> Path:
    return paths.state_home() / "launches"


def _record_path(launch_id: str) -> Path:
    return _directory() / (launch_id + ".json")


def _load(launch_id: str) -> Optional[Dict[str, Any]]:
    if not _ID.fullmatch(launch_id or ""):
        return None
    try:
        data = json.loads(_record_path(launch_id).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) and data.get("schema") == SCHEMA else None


def _script(folder: str, launch_id: str, command: str) -> str:
    return "\n".join([
        "#!/bin/sh",
        "# MacAgency 새 세션. 실행 기록: %s" % _record_path(launch_id),
        "cd %s || exit 1" % shlex.quote(folder),
        "export MACAGENCY_LAUNCH=%s" % launch_id,
        # 로그인·대화형 셸이어야 사용자의 PATH(nvm, brew 등)가 잡힌다
        'exec "${SHELL:-/bin/zsh}" -lic %s' % shlex.quote(command),
        "",
    ])


def launch(agent: str, folder: str) -> Dict[str, Any]:
    if agent not in AGENTS:
        raise ValueError("새 세션을 지원하지 않는 에이전트: %s" % agent)
    folder = os.path.expanduser(folder)
    if not os.path.isdir(folder):
        raise ValueError("폴더가 없습니다: %s" % folder)
    values = settings.load()
    command = values["launch.%s.command" % agent]
    launch_id = uuid.uuid4().hex
    script = _directory() / (launch_id + ".command")
    atomic_write(script, _script(folder, launch_id, command))
    script.chmod(0o700)
    record = {"schema": SCHEMA, "id": launch_id, "agent": agent, "folder": folder,
              "project": Path(folder).name, "created": time.time(), "session": None}
    atomic_write(_record_path(launch_id), json.dumps(record, ensure_ascii=False) + "\n")
    remember_folder(folder)
    fields = {"script": str(script), "folder": folder, "agent": agent, "command": command, "launch": launch_id}
    terminal = values["launch.terminal"]
    line = re.sub(r"\{(script|folder|agent|command|launch)\}", lambda m: shlex.quote(fields[m.group(1)]), terminal)
    subprocess.Popen(["/bin/sh", "-c", line], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True, cwd=folder)
    return record


def link(agent: str, session: str, target_bundle: Optional[str]) -> bool:
    """세션 시작 훅: MACAGENCY_LAUNCH가 가리키는 실행 기록이 있으면 세션을 고정하고 '!'로 둔다."""
    record = _load(os.environ.get("MACAGENCY_LAUNCH", ""))
    if record is None or record.get("agent") != agent or not session:
        return False
    pins.add(agent, session, record.get("project") or "", record.get("folder") or "", target_bundle,
             launch=record["id"])
    from macagency.apps import terminal_address

    sessions.set_status(agent, session, "stop", terminal_address())
    record["session"] = session
    record["linked"] = time.time()
    atomic_write(_record_path(record["id"]), json.dumps(record, ensure_ascii=False) + "\n")
    return True


def starting(agent: str, now: Optional[float] = None) -> List[Dict[str, Any]]:
    """아직 세션 시작 훅이 오지 않은 실행 (메뉴의 '…' 아이콘)."""
    now = time.time() if now is None else now
    found = []
    for path in sorted(_directory().glob("*.json")):
        record = _load(path.stem)
        if record and record.get("agent") == agent and not record.get("session") \
                and now - (record.get("created") or 0) < STARTING_SECONDS:
            found.append({"id": record["id"], "project": record.get("project") or "", "folder": record.get("folder"),
                          "created": record.get("created")})
    return found


def prune(now: Optional[float] = None) -> None:
    now = time.time() if now is None else now
    try:
        for path in _directory().iterdir():
            if now - path.stat().st_mtime > KEEP_SECONDS:
                path.unlink()
    except OSError:
        pass


# ---- 최근 폴더 (+ 버튼의 목록)

def _recent_path() -> Path:
    return paths.state_home() / "recent_folders.json"


def recent_folders() -> List[str]:
    try:
        data = json.loads(_recent_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    folders = data.get("folders") if isinstance(data, dict) else None
    return [f for f in folders or [] if isinstance(f, str) and os.path.isdir(f)][:RECENT_LIMIT]


def remember_folder(folder: str) -> None:
    if not folder or not os.path.isdir(folder):
        return
    current = recent_folders()
    if current[:1] == [folder]:
        return
    folders = [folder] + [f for f in current if f != folder]
    try:
        atomic_write(_recent_path(), json.dumps({"schema": SCHEMA, "folders": folders[:RECENT_LIMIT]},
                                                ensure_ascii=False) + "\n")
    except OSError:
        pass
