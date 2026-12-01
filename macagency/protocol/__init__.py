"""macAgency 공통 프로토콜: 훅 변환기 ↔ 엔진 사이의 요청/결과 wire 형식.

요청에는 항상 `"protocol": N`이 있고, 결과는 요청과 같은 버전으로 돌려준다.
새 버전을 만들 때는 v{N}.py를 추가하고 CODECS에 등록한다. 이전 버전 codec은 그 버전을 쓰는
훅 변환기가 남아 있는 동안 지우지 않는다.
"""

from typing import Any, Dict, Tuple

from macagency.model import ProtocolError, Request, Result
from macagency.protocol import v1

CODECS = {1: v1}
CURRENT = 1


def codec(version: Any):
    if isinstance(version, bool) or not isinstance(version, int) or version not in CODECS:
        raise ProtocolError("지원하지 않는 macAgency 프로토콜 버전: %r (지원: %s)" % (version, sorted(CODECS)))
    return CODECS[version]


def decode_request(data: Any) -> Tuple[Request, int]:
    if not isinstance(data, dict):
        raise ProtocolError("요청은 JSON 객체여야 합니다")
    version = data.get("protocol")
    return codec(version).decode_request(data), version


def encode_result(result: Result, version: int) -> Dict[str, Any]:
    return codec(version).encode_result(result)
