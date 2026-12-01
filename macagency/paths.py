"""macAgency가 쓰는 파일 위치. 테스트는 환경변수로 바꾼다."""

import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def state_home() -> Path:
    configured = os.environ.get("MACAGENCY_HOME")
    if configured:
        return Path(configured).expanduser()
    return Path.home() / "Library/Application Support/macagency"


def pending_directory() -> Path:
    configured = os.environ.get("MACAGENCY_STATE_DIR")
    if configured:
        return Path(configured).expanduser()
    return state_home() / "pending"


def manifest_path() -> Path:
    return state_home() / "installed.json"


def log_file() -> Path:
    configured = os.environ.get("MACAGENCY_LOG_FILE")
    if configured:
        return Path(configured).expanduser()
    return Path.home() / "Library/Logs/macagency/hook.log"
