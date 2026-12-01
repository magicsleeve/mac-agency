"""Copilot 한도: GitHub에서 가져온다 (선택 기능, 설정 usage.copilot_github).

Copilot은 한도를 로컬 파일에 남기지 않는다. 사용자의 gh(GitHub CLI)에 로그인된 github.com 계정으로
`gh api --hostname github.com /copilot_internal/user`를 실행해 받는다. 인증은 gh가 하고 MacAgency는 응답만 읽는다
(토큰을 보거나 키체인에 접근하지 않는다). 네트워크 요청이라 메뉴를 막지 않도록 뒤에서 가져와 캐시한다.
"""

import json
import os
import shutil
import subprocess
import sys
import time
from typing import Any, Dict, Optional

from macagency.paths import ROOT, state_home

REFRESH_SECONDS = 600  # 이만큼 지나면 다시 가져온다
RETRY_SECONDS = 120  # 실패했을 때 다시 시도하기까지
GH_CANDIDATES = ("/opt/homebrew/bin/gh", "/usr/local/bin/gh")  # 메뉴 막대 앱의 PATH에는 Homebrew가 없을 수 있다


def cache_path():
    return state_home() / "usage" / "copilot-github.json"


def _lock_path():
    return state_home() / "usage" / "copilot-github.lock"


def gh_binary() -> Optional[str]:
    found = shutil.which("gh")
    if found:
        return found
    return next((path for path in GH_CANDIDATES if os.access(path, os.X_OK)), None)


def parse(data: Dict[str, Any]) -> Dict[str, Any]:
    quotas = {}
    for key, quota in (data.get("quota_snapshots") or {}).items():
        if isinstance(quota, dict):
            quotas[key] = {name: quota.get(name) for name in ("entitlement", "remaining", "percent_remaining", "unlimited")}
    return {"login": data.get("login"), "plan": data.get("access_type_sku") or data.get("copilot_plan"),
            "reset": data.get("quota_reset_date_utc") or data.get("quota_reset_date"), "quotas": quotas}


def fetch() -> Dict[str, Any]:
    """gh로 가져온다. {"data": ...} 또는 {"error": "gh-missing" | "login-needed" | "failed", "detail": str}."""
    gh = gh_binary()
    if gh is None:
        return {"error": "gh-missing"}
    try:
        result = subprocess.run([gh, "api", "--hostname", "github.com", "/copilot_internal/user"], capture_output=True,
                                text=True, timeout=30, check=False, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired) as error:
        return {"error": "failed", "detail": str(error)[:200]}
    if result.returncode != 0:
        output = (result.stderr or result.stdout).strip()
        login = "401" in output or "auth login" in output or "not logged" in output.lower()
        return {"error": "login-needed" if login else "failed", "detail": output[:200]}
    try:
        return {"data": parse(json.loads(result.stdout))}
    except (ValueError, AttributeError) as error:
        return {"error": "failed", "detail": str(error)[:200]}


def refresh() -> Dict[str, Any]:
    """가져와서 캐시에 쓴다 (뒤에서 실행되는 `macagency usage refresh-copilot`)."""
    from macagency.pending import atomic_write

    record = dict(fetch(), fetched_at=time.time())
    atomic_write(cache_path(), json.dumps(record, ensure_ascii=False) + "\n")
    try:
        _lock_path().unlink()
    except OSError:
        pass
    return record


def _start_refresh(now: float) -> None:
    lock = _lock_path()
    try:
        if now - lock.stat().st_mtime < 60:
            return  # 이미 가져오는 중
    except OSError:
        pass
    try:
        lock.parent.mkdir(parents=True, exist_ok=True)
        lock.write_text(str(os.getpid()), encoding="utf-8")
        subprocess.Popen([sys.executable, str(ROOT / "bin/macagency"), "usage", "refresh-copilot"],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)
    except OSError:
        pass


def cached(now: Optional[float] = None) -> Optional[Dict[str, Any]]:
    """캐시된 결과. 오래됐으면 뒤에서 새로 가져오게 하고, 그동안은 지난 결과를 돌려준다 (없으면 None)."""
    now = time.time() if now is None else now
    try:
        record = json.loads(cache_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        record = None
    age = now - (record.get("fetched_at") or 0) if isinstance(record, dict) else None
    if age is None or age >= (RETRY_SECONDS if record.get("error") else REFRESH_SECONDS):
        _start_refresh(now)
    return record if isinstance(record, dict) else None
