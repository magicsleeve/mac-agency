"""훅(엔진)과 메뉴 막대가 공유하는 대기열.

대기 항목 <id>.json 과 응답 <id>.response 는 모두 "schema" 번호를 가진다. 메뉴 막대나 응답 도구는
자기가 아는 schema만 다루고, 모르는 schema 항목은 '업데이트 필요'로 표시한다(업그레이드 직후 아직
돌고 있는 이전 버전 훅이 남아 있을 수 있음).
"""

import json
import os
import re
import signal
import tempfile
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional

from macagency import __version__
from macagency.model import Request
from macagency.paths import pending_directory

SCHEMA = 1
RESPONSES = ("allow", "always", "deny", "click", "reply", "dismiss")
# 요청의 actions와 상관없이 언제나 쓸 수 있는 응답: 창으로 이동, 결정 없이 닫기
ALWAYS_ALLOWED = ("click", "dismiss")
_REQUEST_ID = re.compile(r"^[A-Za-z0-9_-]+$")


def atomic_write(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix="." + path.name + ".", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write(content)
        os.replace(temporary, path)
    except BaseException:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        raise


def _unlink(path: Path) -> None:
    try:
        path.unlink()
    except OSError:
        pass


def _process_alive(pid: Any) -> bool:
    try:
        process_id = int(pid)
        if process_id <= 0:
            return False
        os.kill(process_id, 0)
        return True
    except (TypeError, ValueError, ProcessLookupError):
        return False
    except PermissionError:
        return True


def load_pending() -> List[Dict[str, Any]]:
    """살아 있는 대기 항목. 주인 프로세스가 죽은 항목은 지운다."""
    directory = pending_directory()
    try:
        paths = sorted(directory.glob("*.json"))
    except OSError:
        return []
    entries = []
    for path in paths:
        try:
            entry = json.loads(path.read_text(encoding="utf-8"))
            request_id = entry.get("id")
            if not isinstance(request_id, str) or not _REQUEST_ID.fullmatch(request_id):
                raise ValueError("잘못된 id")
        except (OSError, ValueError, AttributeError):
            _unlink(path)
            continue
        if not _process_alive(entry.get("pid")):
            _unlink(path)
            _unlink(directory / (request_id + ".response"))
            continue
        entries.append(entry)
    return sorted(entries, key=lambda entry: entry.get("created", 0))


def find(request_id: str) -> Optional[Dict[str, Any]]:
    return next((entry for entry in load_pending() if entry.get("id") == request_id), None)


def write_response(request_id: str, action: str, text: str = "") -> Path:
    if not _REQUEST_ID.fullmatch(request_id or ""):
        raise ValueError("유효하지 않은 대기 요청 ID입니다.")
    entry = find(request_id)
    if entry is None:
        raise ValueError("대기 중인 요청을 찾을 수 없습니다.")
    if entry.get("schema") != SCHEMA:
        raise ValueError("이 요청은 다른 버전의 MacAgency가 만들었습니다 (schema %r)." % entry.get("schema"))
    if action not in ALWAYS_ALLOWED and action not in entry.get("actions", []):
        raise ValueError("이 요청에서 쓸 수 없는 응답입니다: %s" % action)
    if action == "reply" and not text.strip():
        raise ValueError("답장 내용이 비어 있습니다.")
    path = pending_directory() / (request_id + ".response")
    if path.exists():
        raise FileExistsError("이미 응답한 요청입니다.")
    response = {"schema": SCHEMA, "action": action}
    if action == "reply":
        response["text"] = text
    atomic_write(path, json.dumps(response, ensure_ascii=False) + "\n")
    return path


class PendingRequest:
    """요청을 기다리는 동안 대기열에 올려두고, 어떤 경로로 끝나든 지운다."""

    def __init__(self, request: Request):
        self.request_id = uuid.uuid4().hex
        directory = pending_directory()
        self.path = directory / (self.request_id + ".json")
        self.response_path = directory / (self.request_id + ".response")
        self.entry = {
            "schema": SCHEMA,
            "macagency": __version__,
            "id": self.request_id,
            "agent": request.agent,
            "session": request.session,  # 핀(세션 고정)에 쓴다. 이전 항목엔 없다
            "kind": request.kind,
            "created": time.time(),
            "cwd": request.cwd,
            "project": Path(request.cwd).name if request.cwd else "",
            "title": request.title,
            "subtitle": request.subtitle,
            "body": request.body,
            "detail": request.detail,  # 메뉴 카드를 펼치면 보이는 전체 내용 (나중에 추가된 필드)
            "actions": list(request.actions),
            "pid": os.getpid(),
            "target_bundle": request.target_bundle,
        }
        self._old_sigterm = None

    def __enter__(self) -> "PendingRequest":
        atomic_write(self.path, json.dumps(self.entry, ensure_ascii=False) + "\n")
        try:
            # SIGTERM(훅 timeout)에서도 __exit__가 돌도록 예외로 바꾼다
            self._old_sigterm = signal.signal(signal.SIGTERM, lambda signum, _: _raise_exit(signum))
        except ValueError:
            self._old_sigterm = None
        return self

    def take_response(self) -> Optional[Dict[str, str]]:
        try:
            response = json.loads(self.response_path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            return None
        except (OSError, ValueError):
            _unlink(self.response_path)
            return None
        _unlink(self.response_path)
        if not isinstance(response, dict) or response.get("schema") != SCHEMA:
            return None
        action = response.get("action")
        text = response.get("text", "")
        if action not in RESPONSES or not isinstance(text, str):
            return None
        if action not in ALWAYS_ALLOWED and action not in self.entry["actions"]:
            return None
        return {"action": action, "text": text}

    def __exit__(self, *_: Any) -> None:
        _unlink(self.path)
        _unlink(self.response_path)
        if self._old_sigterm is not None:
            signal.signal(signal.SIGTERM, self._old_sigterm)


def _raise_exit(signum: int) -> None:
    raise SystemExit(128 + signum)
