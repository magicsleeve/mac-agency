"""결과를 JSON lines로 남긴다. 메뉴 막대가 최근 결과와 오류를 이 파일에서 읽는다."""

import json
import sys
import time
from typing import Any, Dict

from macagency.paths import log_file


def write(record: Dict[str, Any]) -> None:
    path = log_file()
    entry = {"time": time.strftime("%Y-%m-%d %H:%M:%S")}
    entry.update(record)
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a", encoding="utf-8") as stream:
            stream.write(json.dumps(entry, ensure_ascii=False, default=str) + "\n")
    except OSError as error:
        print("macagency: 로그를 기록하지 못했습니다: %s" % error, file=sys.stderr)


def tail(limit: int = 50, max_bytes: int = 32 * 1024):
    try:
        with log_file().open("rb") as stream:
            stream.seek(0, 2)
            stream.seek(max(0, stream.tell() - max_bytes))
            lines = stream.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return []
    entries = []
    for line in lines[-limit:]:
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if isinstance(entry, dict):
            entries.append(entry)
    return entries
