"""macAgency 프로토콜 v1.

요청:
  {"protocol": 1, "kind": "permission"|"stop", "agent": str, "title": str, "body": str,
   "subtitle"?: str, "cwd"?: str, "session"?: str,
   "actions"?: ["allow","always","deny","reply"의 부분집합],
   "focus"?: "defer"|"skip", "cancel_on_focus"?: bool, "wait"?: bool,
   "grace"?: 초, "timeout"?: 초,
   "watch"?: {"type": "claude-transcript", "path": str, "mode": "tool"|"prompt", "tool"?: str, "input"?: any},
   "log"?: {로그에 덧붙일 값}}
결과:
  {"protocol": 1, "outcome": "allow"|"always"|"deny"|"reply"|"click"|"dismissed"|"timeout"|"cancelled"|"skipped"|"error",
   "text": str, "source": str, "reason": str}
"""

from typing import Any, Dict, List, Optional

from macagency.model import ACTIONS, FOCUS_POLICIES, KINDS, OUTCOMES, ProtocolError, Request, Result, Watch

VERSION = 1
WATCH_TYPES = {"claude-transcript": ("tool", "prompt")}


def request(kind: str, agent: str, title: str, body: str, **fields: Any) -> Dict[str, Any]:
    """훅 변환기용 v1 요청 생성기. 알 수 없는 필드는 decode 단계에서 거부된다."""
    data = {"protocol": VERSION, "kind": kind, "agent": agent, "title": title, "body": body}
    data.update({key: value for key, value in fields.items() if value is not None})
    return data


_FIELDS = {
    "protocol", "kind", "agent", "title", "body", "subtitle", "detail", "cwd", "session", "actions", "focus",
    "cancel_on_focus", "wait", "grace", "timeout", "watch", "log",
}


def _str(data: Dict[str, Any], key: str, required: bool = False) -> str:
    value = data.get(key, "")
    if value is None:
        value = ""
    if not isinstance(value, str) or (required and not value):
        raise ProtocolError("v1 요청의 %s는 %s 문자열이어야 합니다" % (key, "비어 있지 않은" if required else ""))
    return value


def _number(data: Dict[str, Any], key: str, default: float) -> float:
    value = data.get(key, default)
    if isinstance(value, bool) or not isinstance(value, (int, float)) or value < 0:
        raise ProtocolError("v1 요청의 %s는 0 이상의 숫자여야 합니다" % key)
    return float(value)


def _bool(data: Dict[str, Any], key: str, default: bool) -> bool:
    value = data.get(key, default)
    if not isinstance(value, bool):
        raise ProtocolError("v1 요청의 %s는 true/false여야 합니다" % key)
    return value


def _actions(data: Dict[str, Any]) -> List[str]:
    actions = data.get("actions", [])
    if not isinstance(actions, list) or any(action not in ACTIONS for action in actions):
        raise ProtocolError("v1 요청의 actions는 %s 중에서 골라야 합니다" % (ACTIONS,))
    return [action for action in ACTIONS if action in actions]


def _watch(data: Dict[str, Any]) -> Optional[Watch]:
    watch = data.get("watch")
    if watch is None:
        return None
    if not isinstance(watch, dict) or watch.get("type") not in WATCH_TYPES:
        raise ProtocolError("v1 요청의 watch.type은 %s 중 하나여야 합니다" % sorted(WATCH_TYPES))
    if watch.get("mode") not in WATCH_TYPES[watch["type"]]:
        raise ProtocolError("watch.mode가 올바르지 않습니다: %r" % watch.get("mode"))
    if not isinstance(watch.get("path"), str) or not watch["path"]:
        raise ProtocolError("watch.path가 필요합니다")
    params = {key: value for key, value in watch.items() if key != "type"}
    return Watch(watch["type"], params)


def decode_request(data: Dict[str, Any]) -> Request:
    unknown = set(data) - _FIELDS
    if unknown:
        raise ProtocolError("v1 요청에 알 수 없는 필드: %s" % ", ".join(sorted(unknown)))
    kind = data.get("kind")
    if kind not in KINDS:
        raise ProtocolError("v1 요청의 kind는 %s 중 하나여야 합니다" % (KINDS,))
    focus = data.get("focus", "skip")
    if focus not in FOCUS_POLICIES:
        raise ProtocolError("v1 요청의 focus는 %s 중 하나여야 합니다" % (FOCUS_POLICIES,))
    log = data.get("log", {})
    if not isinstance(log, dict):
        raise ProtocolError("v1 요청의 log는 객체여야 합니다")
    return Request(
        kind=kind,
        agent=_str(data, "agent", required=True),
        title=_str(data, "title", required=True),
        body=_str(data, "body"),
        subtitle=_str(data, "subtitle"),
        detail=_str(data, "detail"),
        cwd=_str(data, "cwd"),
        session=_str(data, "session"),
        actions=_actions(data),
        focus=focus,
        cancel_on_focus=_bool(data, "cancel_on_focus", True),
        wait=_bool(data, "wait", True),
        grace=_number(data, "grace", 0.0),
        timeout=_number(data, "timeout", 1800.0),
        watch=_watch(data),
        log=dict(log),
    )


def encode_result(result: Result) -> Dict[str, Any]:
    if result.outcome not in OUTCOMES:
        raise ProtocolError("알 수 없는 결과: %r" % result.outcome)
    return {
        "protocol": VERSION,
        "outcome": result.outcome,
        "text": result.text,
        "source": result.source,
        "reason": result.reason,
    }
