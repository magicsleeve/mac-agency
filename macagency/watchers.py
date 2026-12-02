"""알림이 떠 있는 동안 '다른 곳에서 이미 응답했는지' 감시한다.

v1 프로토콜의 watch.type 별 구현. 새 type을 추가하면 protocol/v1.py의 WATCH_TYPES에도 등록한다.
"""

import json
import shlex
import subprocess
import time
from typing import Any, Dict, Optional, Set

from macagency.model import ProtocolError, Watch


def evaluated(command_line: str) -> Optional[str]:
    """Claude Code가 명령을 실행하는 셸(`zsh -c ... && eval '<명령>' < /dev/null && ...`)에서 <명령>을 꺼낸다."""
    start = command_line.rfind("&& eval ")
    if start < 0:
        return None
    try:
        words = shlex.split(command_line[start + 3:])
    except ValueError:
        return None
    return words[1].strip() if len(words) > 1 and words[0] == "eval" else None


def _same_command(running: Optional[str], requested: str) -> bool:
    # 실행할 때 앞에 cd가 붙거나 빠질 수 있다 ("cd '<폴더>' && <명령>")
    return bool(running) and (running == requested or running.endswith("&& " + requested)
                              or requested.endswith("&& " + running))


class ClaudeTranscript:
    """Claude Code transcript(jsonl)를 따라 읽는다.

    mode=tool: 이름·입력이 같은 tool_use에 결과(tool_result)가 기록되면 터미널 등에서 응답한 것이다.
      PermissionRequest 입력엔 tool_use_id가 없어서 이름·입력으로 찾는다. 시작 시점에 이미 결과가 있는
      같은 명령(반복 실행)은 이번 요청일 수 없으므로 제외한다.
      transcript에는 명령이 끝나야 결과가 기록된다(REPL 안의 명령은 스크립트 전체가 끝나야 기록된다).
      그래서 Bash는 agent_pid가 있으면 그 에이전트 아래에서 같은 명령이 실행되기 시작했는지도 본다(ps).
      터미널에서 승인하자마자 메뉴 카드가 사라지게 하려는 것이다.
    mode=prompt: 사용자가 새 메시지를 보내면 돌아온 것이다.
    """

    PROCESS_INTERVAL = 1.0  # ps는 1초에 한 번만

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
        self.agent_pid = params.get("agent_pid")
        command = self.tool_input.get("command") if isinstance(self.tool_input, dict) else None
        self.command = (command.strip() if self.tool == "Bash" and isinstance(command, str) and command.strip()
                        and isinstance(self.agent_pid, int) else None)
        self.next_ps = 0.0
        self.running_before = self._running() if self.command else set()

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

    def _running(self) -> Set[int]:
        """에이전트 바로 아래에서 이 명령을 실행 중인 셸의 PID들."""
        try:
            output = subprocess.run(["/bin/ps", "-A", "-ww", "-o", "pid=,ppid=,command="], capture_output=True,
                                    text=True, check=False, timeout=2).stdout
        except (OSError, subprocess.TimeoutExpired):
            return set()
        found = set()
        for line in output.splitlines():
            parts = line.split(None, 2)
            if len(parts) == 3 and parts[1] == str(self.agent_pid) and _same_command(evaluated(parts[2]), self.command):
                found.add(int(parts[0]))
        return found

    def poll(self) -> Optional[str]:
        self._scan()
        if self.mode == "prompt":
            return "prompted" if self.prompted else None
        current = self.candidates - self.stale
        if current and current <= self.done:
            return "resolved-elsewhere"
        if self.command and time.monotonic() >= self.next_ps:
            self.next_ps = time.monotonic() + self.PROCESS_INTERVAL
            if self._running() - self.running_before:
                return "resolved-elsewhere"  # 터미널에서 승인해 명령이 실행되기 시작했다
        return None


TYPES = {"claude-transcript": ClaudeTranscript}


def create(watch: Optional[Watch]):
    if watch is None:
        return None
    if watch.type not in TYPES:
        raise ProtocolError("알 수 없는 watch.type: %s" % watch.type)
    return TYPES[watch.type](watch.params)
