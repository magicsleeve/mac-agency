"""macAgency 내부 표현.

훅 변환기와 엔진 사이의 wire 형식(protocol/v*.py)과 분리돼 있다. 프로토콜 버전이 바뀌어도
엔진은 이 클래스만 다룬다.
"""

from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional

KINDS = ("permission", "stop")
ACTIONS = ("allow", "always", "deny", "reply")
FOCUS_POLICIES = ("defer", "skip")
# 엔진이 돌려주는 결과
OUTCOMES = ("allow", "always", "deny", "reply", "click", "dismissed", "timeout", "cancelled", "skipped", "error")


class ProtocolError(ValueError):
    """wire 요청이 지원하는 프로토콜 형식이 아니다."""


class PayloadError(ValueError):
    """에이전트 훅 입력이 변환기가 아는 형식이 아니다 (에이전트 업데이트로 형식이 바뀌었을 수 있음)."""


@dataclass
class Watch:
    """알림을 띄운 동안 '다른 곳에서 이미 응답했는지' 감시하는 방법."""

    type: str
    params: Dict[str, Any] = field(default_factory=dict)


@dataclass
class Request:
    kind: str
    agent: str
    title: str
    body: str
    subtitle: str = ""
    # 메뉴 카드를 펼쳤을 때 보여 줄 전체 내용 (body는 요약). 알림에는 쓰지 않는다
    detail: str = ""
    cwd: str = ""
    session: str = ""
    actions: List[str] = field(default_factory=list)
    # defer: 대상 앱을 보고 있으면 알림 없이 대기열에만 올려두고 기다린다 / skip: 보고 있으면 바로 끝낸다
    focus: str = "skip"
    # 알림이 뜬 뒤 사용자가 대상 앱으로 돌아오면 알림을 거두고 끝낸다
    cancel_on_focus: bool = True
    # False: 알림만 띄우고 기다리지 않는다 (응답을 돌려줄 수 없는 에이전트)
    wait: bool = True
    # 알림을 띄우기 전 유예 시간(초). 자동 승인 분류기 등이 먼저 처리할 기회를 준다
    grace: float = 0.0
    timeout: float = 1800.0
    # False: 알림 배너 없이 메뉴 막대 대기열에만 올린다 (사용자 설정. wire 프로토콜에는 없다)
    banner: bool = True
    # 대상 앱이 이 시간(초) 동안 계속 맨 앞에 있어야 '돌아왔다'고 본다 (사용자 설정). 화면을 넘기며 스치는 전환을 무시한다
    focus_delay: float = 0.0
    watch: Optional[Watch] = None
    target_bundle: Optional[str] = None
    log: Dict[str, Any] = field(default_factory=dict)


@dataclass
class Result:
    outcome: str
    text: str = ""
    # notification | menu | watch | focus | engine
    source: str = ""
    reason: str = ""
