"""설치 기록(installed.json): 어떤 에이전트에 어떤 변환기를, 어떤 에이전트 버전 기준으로 설치했는지.

메뉴 막대는 이 기록의 실행 파일 지문과 현재 지문을 비교해 에이전트 업데이트를 알아챈다.
"""

import json
from typing import Any, Dict

from macagency.paths import manifest_path
from macagency.pending import atomic_write

SCHEMA = 1


def load() -> Dict[str, Any]:
    try:
        data = json.loads(manifest_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"schema": SCHEMA, "agents": {}}
    if not isinstance(data, dict) or data.get("schema") != SCHEMA:
        return {"schema": SCHEMA, "agents": {}, "unreadable_schema": data.get("schema") if isinstance(data, dict) else None}
    data.setdefault("agents", {})
    return data


def save(data: Dict[str, Any]) -> None:
    data["schema"] = SCHEMA
    data.pop("unreadable_schema", None)
    atomic_write(manifest_path(), json.dumps(data, ensure_ascii=False, indent=2) + "\n")
