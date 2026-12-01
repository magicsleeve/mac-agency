"""에이전트 실행 파일 찾기, 버전 읽기, 업데이트 감지용 지문."""

import os
import re
import shutil
import subprocess
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

BINARIES = {"claude": "claude", "codex": "codex", "copilot": "copilot", "antigravity": "agy"}
_EXTRA_PATH = ("~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin")
_VERSION = re.compile(r"(\d+(?:\.\d+)+)")

Version = Tuple[int, ...]


def parse(text: Any) -> Optional[Version]:
    match = _VERSION.search(str(text or ""))
    return tuple(int(part) for part in match.group(1).split(".")) if match else None


def text(version: Optional[Version]) -> str:
    return ".".join(map(str, version)) if version else "?"


def in_range(version: Version, minimum: str, maximum: Optional[str]) -> bool:
    """minimum 이상, maximum 미만 (maximum이 None이면 상한 없음)."""
    if version < parse(minimum):
        return False
    return maximum is None or version < parse(maximum)


def find_binary(agent: str) -> Optional[str]:
    name = BINARIES[agent]
    search = os.pathsep.join([os.path.expanduser(path) for path in _EXTRA_PATH] + [os.environ.get("PATH", "")])
    return shutil.which(name, path=search)


def fingerprint(binary: Optional[str]) -> Optional[str]:
    """실행 파일의 실제 경로·크기·수정 시각. 메뉴 막대가 버전 명령을 돌리지 않고 업데이트를 알아채는 데 쓴다."""
    if not binary:
        return None
    try:
        real = os.path.realpath(binary)
        stat = os.stat(real)
    except OSError:
        return None
    return "%s|%d|%d" % (real, stat.st_size, int(stat.st_mtime))


def detect(agent: str) -> Dict[str, Any]:
    binary = find_binary(agent)
    info: Dict[str, Any] = {"binary": binary, "version": None, "fingerprint": fingerprint(binary)}
    if not binary:
        return info
    try:
        output = subprocess.run(
            [binary, "--version"], capture_output=True, text=True, timeout=20, check=False,
            stdin=subprocess.DEVNULL,
        )
        info["version"] = text(parse(output.stdout + output.stderr)) if parse(output.stdout + output.stderr) else None
    except (OSError, subprocess.TimeoutExpired):
        pass
    return info
