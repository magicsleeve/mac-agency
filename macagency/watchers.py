"""알림이 떠 있는 동안 '다른 곳에서 이미 응답했는지' 감시한다.

v1 프로토콜의 watch.type 별 구현. 새 type을 추가하면 protocol/v1.py의 WATCH_TYPES에도 등록한다.
"""

import json
from typing import Any, Dict, Optional, Set

from macagency.model import ProtocolError, Watch


class ClaudeTranscript:
    """Claude Code transcript(jsonl)를 따라 읽는다.

    mode=tool: 이름·입력이 같은 tool_use에 결과(tool_result)가 기록되면 터미널 등에서 응답한 것이다.
      PermissionRequest 입력엔 tool_use_id가 없어서 이름·입력으로 찾는다. 시작 시점에 이미 결과가 있는
      같은 명령(반복 실행)은 이번 요청일 수 없으므로 제외한다.
    mode=prompt: 사용자가 새 메시지를 보내면 돌아온 것이다.
    """

    def __init__(self, params: Dict[str, Any]):
        self.path = params["path"]
        self.mode = params["mode"]
        self.tool = params.get("tool")
        self.tool_input = params.get("input")
        self.pos = 0
        self.candidates: Set[str] = set()
        self.done: Set[str] = set()
        self.prompted = False
        self._scan()
        self.stale = self.candidates & self.done
        self.prompted = False

    def _scan(self) -> None:
        try:
            with open(self.path, encoding="utf-8") as stream:
                stream.seek(self.pos)
                chunk = stream.read()
        except OSError:
            return
        complete = chunk[: chunk.rfind("\n") + 1]  # 마지막 줄은 아직 쓰는 중일 수 있다
        self.pos += len(complete.encode("utf-8"))
        for line in complete.splitlines():
            if '"tool_use"' not in line and '"tool_result"' not in line and '"user"' not in line:
                continue
            try:
                record = json.loads(line)
            except ValueError:
                continue
            content = (record.get("message") or {}).get("content")
            if record.get("type") == "user" and (
                isinstance(content, str)
                or any(isinstance(block, dict) and block.get("type") == "text" for block in content or ())
            ):
                self.prompted = True
            for block in content if isinstance(content, list) else ():
                if not isinstance(block, dict):
                    continue
                if (block.get("type") == "tool_use" and block.get("name") == self.tool
                        and block.get("input") == self.tool_input):
                    self.candidates.add(block.get("id"))
                elif block.get("type") == "tool_result":
                    self.done.add(block.get("tool_use_id"))

    def poll(self) -> Optional[str]:
        self._scan()
        if self.mode == "prompt":
            return "prompted" if self.prompted else None
        current = self.candidates - self.stale
        return "resolved-elsewhere" if current and current <= self.done else None


TYPES = {"claude-transcript": ClaudeTranscript}


def create(watch: Optional[Watch]):
    if watch is None:
        return None
    if watch.type not in TYPES:
        raise ProtocolError("알 수 없는 watch.type: %s" % watch.type)
    return TYPES[watch.type](watch.params)
