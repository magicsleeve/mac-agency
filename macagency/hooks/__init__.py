"""에이전트별·버전별 훅 변환기.

각 모듈(예: codex/v0_172.py)은 한 에이전트의 특정 버전 범위에서 확인한 훅 형식을 담당한다.
에이전트 입력 ↔ macAgency 프로토콜 요청/결과를 변환하는 것이 전부이고, 알림·대기열은 엔진이 맡는다.

모듈이 갖춰야 할 것:
  AGENT, NAME("agent/module"), MIN_VERSION(이상), MAX_VERSION(미만, None=상한 없음),
  VERIFIED(실제로 확인한 버전), PROTOCOL(쓰는 macAgency 프로토콜 버전), SOURCES(형식 근거),
  CONFIG_PATH, LAYOUT("grouped"|"flat"|"named"), EVENTS({이벤트: {"timeout": 초, "matcher"?: str}}),
  to_request(event, payload) -> dict | None   (모르는 형식이면 PayloadError)
  to_output(event, payload, result) -> dict | None

선택: STATUS_EVENTS({이벤트: {"timeout": 초, "matcher"?: str}})와 to_status(event, payload) -> (세션, 상태) | None.
  알림 없이 세션 상태만 기록하는 이벤트(사용자 지시·도구 실행 끝·세션 종료). 상태는 sessions.py 참고.

형식이 바뀐 새 에이전트 버전이 나오면 기존 모듈의 MAX_VERSION을 닫고 새 모듈을 추가한다.
형식이 같으면 MAX_VERSION만 넓히고 VERIFIED를 갱신한다.
"""

import importlib
from typing import List, Optional

from macagency import versions

REGISTRY = {
    "claude": ("v2_1",),
    "codex": ("v0_172",),
    "copilot": ("v1_0",),
    "antigravity": ("v1_5",),
}
AGENTS = tuple(REGISTRY)
REQUIRED = (
    "AGENT", "NAME", "MIN_VERSION", "MAX_VERSION", "VERIFIED", "PROTOCOL", "SOURCES",
    "CONFIG_PATH", "LAYOUT", "EVENTS", "to_request", "to_output",
)


def installed_events(module) -> dict:
    """설치할 이벤트 전체: 알림 이벤트(EVENTS) + 상태 이벤트(STATUS_EVENTS)."""
    return dict(module.EVENTS, **getattr(module, "STATUS_EVENTS", {}))


def load(name: str):
    """'codex/v0_172' 형식의 이름으로 모듈을 불러온다. 등록되지 않은 이름은 거부한다."""
    agent, _, module = name.partition("/")
    if module not in REGISTRY.get(agent, ()):
        raise LookupError("등록되지 않은 훅 변환기: %s" % name)
    return importlib.import_module("macagency.hooks.%s.%s" % (agent, module))


def modules(agent: str) -> List:
    return [load("%s/%s" % (agent, module)) for module in REGISTRY[agent]]


def resolve(agent: str, version: Optional[str]):
    """설치된 에이전트 버전을 다루는 모듈. 없으면 None."""
    parsed = versions.parse(version)
    if parsed is None:
        return None
    for module in modules(agent):
        if versions.in_range(parsed, module.MIN_VERSION, module.MAX_VERSION):
            return module
    return None
