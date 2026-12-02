"""에이전트 실행 파일 찾기, 버전 읽기, 업데이트 감지용 지문."""

import json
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


# 메뉴는 버전 명령을 직접 돌리지 않는다(느리다). 실행 파일 지문이 바뀌면 뒤에서 한 번 --version을 돌려 지문별로 기억한다
def _cache_path() -> Path:
    from macagency.paths import state_home

    return state_home() / "agent-versions.json"


def _load_cache() -> Dict[str, Any]:
    try:
        data = json.loads(_cache_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def cached_version(agent: str, current: str) -> Optional[str]:
    """그 지문으로 확인해 둔 버전. 아직 확인하지 않았으면 None, 확인했지만 읽지 못했으면 ""."""
    entry = _load_cache().get(agent)
    if isinstance(entry, dict) and entry.get("fingerprint") == current:
        return entry.get("version") or ""
    return None


def check_later(agent: str) -> None:
    """뒤에서 `macagency versions check <agent>`를 돌린다. 1분 안에 이미 띄웠으면 다시 띄우지 않는다."""
    import sys
    import time

    from macagency.paths import ROOT, state_home

    lock = state_home() / ("agent-version-%s.lock" % agent)
    try:
        if time.time() - lock.stat().st_mtime < 60:
            return
    except OSError:
        pass
    try:
        lock.parent.mkdir(parents=True, exist_ok=True)
        lock.write_text("", encoding="utf-8")
        subprocess.Popen([sys.executable, str(ROOT / "bin/macagency"), "versions", "check", agent],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)
    except OSError:
        pass


def check(agent: str) -> Dict[str, Any]:
    """버전을 읽어 지문과 함께 기억한다."""
    from macagency.pending import atomic_write

    info = detect(agent)
    cache = _load_cache()
    cache[agent] = {"fingerprint": info["fingerprint"], "version": info["version"] or ""}
    atomic_write(_cache_path(), json.dumps(cache, ensure_ascii=False) + "\n")
    return info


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
