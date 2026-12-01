"""사용자 설정 (메뉴 막대 앱의 설정 화면에서 바꾼다).

파일: <state_home>/settings.json  {"schema": 1, "values": {"<키>": 값}}
모르는 키나 형식이 틀린 값은 무시하고 기본값을 쓴다. 엔진이 요청마다 읽어 적용하므로 바꾸면 다음 요청부터 반영된다.
"""

import json
from typing import Any, Dict, Optional

from macagency import hooks, paths
from macagency.model import Request
from macagency.pending import atomic_write

SCHEMA = 1
TIMEOUT_CHOICES = (5, 10, 15, 30)  # 분. 훅 timeout(약 31분)을 넘길 수 없다
LANGUAGE_CHOICES = ("auto", "ko", "en")

DEFAULTS: Dict[str, Any] = {
    "language": "auto",
    # 승인 요청
    "permission.timeout_minutes": 30,
    "permission.banner": True,
    # 작업 완료
    "stop.timeout_minutes": 30,
    "stop.banner": True,
    "stop.dismiss_on_return": True,
    "stop.queue_when_focused": False,
}
DEFAULTS.update({"agents.%s.enabled" % agent: True for agent in hooks.REGISTRY})


def path():
    return paths.state_home() / "settings.json"


def _valid(key: str, value: Any) -> bool:
    if key not in DEFAULTS:
        return False
    if key.endswith(".timeout_minutes"):
        return type(value) is int and value in TIMEOUT_CHOICES
    if key == "language":
        return value in LANGUAGE_CHOICES
    return type(value) is bool


def load() -> Dict[str, Any]:
    values = dict(DEFAULTS)
    try:
        data = json.loads(path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return values
    if not isinstance(data, dict) or data.get("schema") != SCHEMA or not isinstance(data.get("values"), dict):
        return values
    values.update({k: v for k, v in data["values"].items() if _valid(k, v)})
    return values


def parse_value(key: str, text: str) -> Any:
    if key not in DEFAULTS:
        raise ValueError("모르는 설정: %s" % key)
    if key.endswith(".timeout_minutes"):
        try:
            value = int(text)
        except ValueError:
            raise ValueError("%s는 숫자여야 합니다" % key)
    elif key == "language":
        value = text
    elif text in ("true", "false"):
        value = text == "true"
    else:
        raise ValueError("%s는 true 또는 false여야 합니다" % key)
    if not _valid(key, value):
        choices = LANGUAGE_CHOICES if key == "language" else TIMEOUT_CHOICES
        raise ValueError("%s에 쓸 수 없는 값: %s (가능: %s)" % (key, text, ", ".join(map(str, choices))))
    return value


def set_value(key: str, text: str) -> Dict[str, Any]:
    values = load()
    values[key] = parse_value(key, text)
    changed = {k: v for k, v in values.items() if v != DEFAULTS[k]}
    atomic_write(path(), json.dumps({"schema": SCHEMA, "values": changed}, ensure_ascii=False, indent=2))
    return values


def reset() -> Dict[str, Any]:
    atomic_write(path(), json.dumps({"schema": SCHEMA, "values": {}}))
    return dict(DEFAULTS)


def state() -> Dict[str, Any]:
    """menu-state에 싣는 형태."""
    return {"schema": SCHEMA, "values": load(), "timeout_choices": list(TIMEOUT_CHOICES),
            "language_choices": list(LANGUAGE_CHOICES)}


def apply(request: Request, values: Optional[Dict[str, Any]] = None) -> Optional[str]:
    """요청에 설정을 반영한다. 요청을 처리하지 않아야 하면 그 이유를 돌려준다."""
    values = values if values is not None else load()
    if not values.get("agents.%s.enabled" % request.agent, True):
        return "disabled"
    if request.kind not in ("permission", "stop"):
        return None
    prefix = request.kind + "."
    request.timeout = min(request.timeout, values[prefix + "timeout_minutes"] * 60)
    request.banner = values[prefix + "banner"]
    if request.kind == "stop":
        request.cancel_on_focus = values["stop.dismiss_on_return"]
        if values["stop.queue_when_focused"] and request.focus == "skip":
            request.focus = "defer"
    return None
