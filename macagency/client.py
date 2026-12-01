"""훅 변환기가 엔진을 부르는 유일한 입구: wire 요청(dict) → wire 결과(dict)."""

from typing import Any, Dict

from macagency import engine, protocol


def ask(wire_request: Dict[str, Any]) -> Dict[str, Any]:
    request, version = protocol.decode_request(wire_request)
    result = engine.ask(request)
    return protocol.encode_result(result, version)
