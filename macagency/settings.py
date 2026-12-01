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
WIDTH_CHOICES = (380, 460, 560)  # 메뉴 창 너비(pt)
HEIGHT_CHOICES = (480, 620, 800, 1000)  # 목록 최대 높이(pt). 내용이 적으면 그보다 작다

DEFAULTS: Dict[str, Any] = {
    "language": "auto",
    # 메뉴 막대 창
    "app.width": 380,
    "app.max_height": 620,
    # 승인 요청
    "permission.timeout_minutes": 30,
    "permission.banner": True,
    # 작업 완료
    "stop.timeout_minutes": 30,
    "stop.banner": True,
    "stop.dismiss_on_return": True,
    "stop.queue_when_focused": False,
    # 터미널로 돌아왔다고 볼 시간(초): 그동안 계속 맨 앞에 있어야 한다. 0이면 바로
    "focus.return_delay_seconds": 2.0,
    # Copilot 한도를 gh로 GitHub에서 가져온다 (네트워크). github_quota.py. gh가 없거나 로그인 안 돼 있으면 이번 달 횟수만
    "usage.copilot_github": True,
}
DEFAULTS.update({"agents.%s.enabled" % agent: True for agent in hooks.REGISTRY})
# 새 세션(+): 터미널을 여는 명령과 에이전트별 실행 명령. launch.py 참고
DEFAULTS.update({
    "launch.terminal": "open -a Terminal {script}",
    "launch.claude.command": "claude",
    "launch.codex.command": "codex",
    "launch.copilot.command": "copilot",
})
# 소수 설정: (최솟값, 최댓값)
NUMBER_RANGES: Dict[str, tuple] = {"focus.return_delay_seconds": (0.0, 30.0)}
TEXT_KEYS = ("launch.terminal", "launch.claude.command", "launch.codex.command", "launch.copilot.command")

# 고를 수 있는 값이 정해진 설정 (나머지는 true/false)
CHOICES: Dict[str, tuple] = {
    "language": LANGUAGE_CHOICES,
    "permission.timeout_minutes": TIMEOUT_CHOICES,
    "stop.timeout_minutes": TIMEOUT_CHOICES,
    "app.width": WIDTH_CHOICES,
    "app.max_height": HEIGHT_CHOICES,
}


def path():
    return paths.state_home() / "settings.json"


def _valid(key: str, value: Any) -> bool:
    if key not in DEFAULTS:
        return False
    if key in CHOICES:
        return type(value) is type(CHOICES[key][0]) and value in CHOICES[key]
    if key in TEXT_KEYS:
        return isinstance(value, str) and 0 < len(value.strip()) <= 2000
    if key in NUMBER_RANGES:
        low, high = NUMBER_RANGES[key]
        return type(value) in (int, float) and low <= value <= high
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
    if key in CHOICES and isinstance(CHOICES[key][0], int):
        try:
            value = int(text)
        except ValueError:
            raise ValueError("%s는 숫자여야 합니다" % key)
    elif key in NUMBER_RANGES:
        try:
            value = round(float(text), 2)
        except ValueError:
            raise ValueError("%s는 숫자여야 합니다 (예: 2.0)" % key)
    elif key in CHOICES or key in TEXT_KEYS:
        value = text
    elif text in ("true", "false"):
        value = text == "true"
    else:
        raise ValueError("%s는 true 또는 false여야 합니다" % key)
    if not _valid(key, value):
        if key in TEXT_KEYS:
            raise ValueError("%s는 비어 있지 않은 명령이어야 합니다" % key)
        if key in NUMBER_RANGES:
            raise ValueError("%s는 %s~%s 사이여야 합니다" % ((key,) + NUMBER_RANGES[key]))
        raise ValueError("%s에 쓸 수 없는 값: %s (가능: %s)" % (key, text, ", ".join(map(str, CHOICES[key]))))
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
            "language_choices": list(LANGUAGE_CHOICES),
            "choices": {k: list(v) for k, v in CHOICES.items() if isinstance(v[0], int)},
            "ranges": {k: list(v) for k, v in NUMBER_RANGES.items()}}


def apply(request: Request, values: Optional[Dict[str, Any]] = None) -> Optional[str]:
    """요청에 설정을 반영한다. 요청을 처리하지 않아야 하면 그 이유를 돌려준다."""
    values = values if values is not None else load()
    if not values.get("agents.%s.enabled" % request.agent, True):
        return "disabled"
    request.focus_delay = float(values["focus.return_delay_seconds"])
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
