"""요금제 사용량. 키체인 없이 에이전트가 남긴 로컬 파일을 읽는다.
예외: Copilot 한도는 설정(usage.copilot_github)을 켰을 때만 gh로 GitHub에서 가져온다 (github_quota.py).

각 함수는 표시용 행 목록을 돌려준다:
  {"label": str, "percent": float|None, "value": str, "resets_at": epoch초|None, "as_of": epoch초|None, "note": str}
값은 에이전트를 마지막으로 쓴 시점 기준이다(as_of).
"""

import calendar
import glob
import json
import os
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

from macagency.i18n import t
from macagency.paths import state_home

TAIL_BYTES = 512 * 1024
WINDOW_LABELS = {300: "window_session", 10080: "window_weekly", 43200: "window_30d"}  # i18n 키


def claude_cache() -> Path:
    return state_home() / "usage" / "claude.json"


def _row(label, percent=None, value="", resets_at=None, as_of=None, note=""):
    return {"label": label, "percent": percent, "value": value, "resets_at": resets_at, "as_of": as_of, "note": note}


def _epoch(value: Any) -> Optional[float]:
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        return float(value) / 1000 if value > 1e12 else float(value)
    if isinstance(value, str):
        try:
            return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
        except ValueError:
            return None
    return None


def _tail_lines(path: str) -> List[str]:
    try:
        with open(path, "rb") as stream:
            stream.seek(0, os.SEEK_END)
            stream.seek(max(0, stream.tell() - TAIL_BYTES))
            return stream.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return []


def claude() -> List[Dict[str, Any]]:
    """Claude Code 상태표시줄 명령(bin/macagency-statusline)이 저장한 rate_limits."""
    try:
        data = json.loads(claude_cache().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return [_row(t("usage"), note=t("statusline_needed"))]
    limits = data.get("rate_limits") or {}
    rows = []
    for key, label in (("five_hour", t("window_session")), ("seven_day", t("window_weekly"))):
        window = limits.get(key)
        if isinstance(window, dict) and isinstance(window.get("used_percentage"), (int, float)):
            rows.append(_row(label, float(window["used_percentage"]), resets_at=_epoch(window.get("resets_at")),
                             as_of=data.get("captured_at")))
    return rows or [_row(t("usage"), note=t("no_usage_yet"), as_of=data.get("captured_at"))]


def codex() -> List[Dict[str, Any]]:
    """가장 최근 세션 기록(rollout-*.jsonl)의 마지막 rate_limits."""
    home = os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
    files = sorted(glob.glob(os.path.join(home, "sessions", "*", "*", "*", "rollout-*.jsonl")), key=os.path.getmtime)
    for path in reversed(files[-5:]):
        for line in reversed(_tail_lines(path)):
            if '"rate_limits"' not in line:
                continue
            try:
                record = json.loads(line)
            except ValueError:
                continue
            limits = (record.get("payload") or {}).get("rate_limits")
            if not isinstance(limits, dict):
                continue
            as_of = _epoch(record.get("timestamp")) or os.path.getmtime(path)
            rows = []
            for key in ("primary", "secondary"):
                window = limits.get(key)
                if isinstance(window, dict) and isinstance(window.get("used_percent"), (int, float)):
                    minutes = window.get("window_minutes")
                    if minutes in WINDOW_LABELS:
                        label = t(WINDOW_LABELS[minutes])
                    else:
                        label = t("window_hours", hours=minutes // 60) if minutes else key
                    rows.append(_row(label, float(window["used_percent"]), resets_at=_epoch(window.get("resets_at")),
                                     as_of=as_of))
            if rows:
                return rows
    return [_row(t("usage"), note=t("no_codex_sessions"))]


def _month_start(now: float) -> float:
    current = datetime.fromtimestamp(now, timezone.utc)
    return calendar.timegm((current.year, current.month, 1, 0, 0, 0))


def _next_month_start(now: float) -> float:
    current = datetime.fromtimestamp(now, timezone.utc)
    year, month = (current.year + 1, 1) if current.month == 12 else (current.year, current.month + 1)
    return calendar.timegm((year, month, 1, 0, 0, 0))


def _copilot_quota_rows(record: Dict[str, Any]) -> List[Dict[str, Any]]:
    data = record.get("data") or {}
    resets_at = _epoch(data.get("reset"))
    rows = []
    for key, label in (("premium_interactions", t("premium_requests")), ("chat", t("chat_quota"))):
        quota = (data.get("quotas") or {}).get(key) or {}
        total, remaining, left = quota.get("entitlement"), quota.get("remaining"), quota.get("percent_remaining")
        if quota.get("unlimited") or not isinstance(total, (int, float)) or total <= 0:
            continue  # 무제한이거나 제공되지 않는 한도(무료 플랜의 프리미엄 등)는 보이지 않는다
        percent = round(100.0 - float(left), 1) if isinstance(left, (int, float)) else None
        rows.append(_row(label, percent, resets_at=resets_at, as_of=record.get("fetched_at"),
                         note=t("quota_left", remaining="%g" % (remaining or 0), total="%g" % total)))
    return rows


def copilot(now: Optional[float] = None) -> List[Dict[str, Any]]:
    """설정을 켰으면 GitHub에서 가져온 한도, 아니면(또는 가져오지 못하면) 이번 달 프리미엄 요청 수."""
    from macagency import github_quota, settings

    if settings.load().get("usage.copilot_github"):
        record = github_quota.cached(now)
        rows = _copilot_quota_rows(record) if record and record.get("data") else []
        if rows:
            return rows
        note = t("gh_quota_" + record["error"].replace("-", "_")) if record and record.get("error") else t("gh_quota_loading")
        local = _copilot_local(now)
        local[0]["note"] = note
        return local
    return _copilot_local(now)


def _copilot_local(now: Optional[float] = None) -> List[Dict[str, Any]]:
    """이번 달(UTC) 세션들의 프리미엄 요청 수 합계. 한도는 로컬에 없어 %는 표시하지 않는다."""
    now = time.time() if now is None else now
    home = os.environ.get("COPILOT_HOME") or os.path.expanduser("~/.copilot")
    start = _month_start(now)
    total = 0.0
    latest = None
    for path in glob.glob(os.path.join(home, "session-state", "*", "events.jsonl")):
        try:
            if os.path.getmtime(path) < start:
                continue
        except OSError:
            continue
        session_total = None
        for line in _tail_lines(path):
            if "totalPremiumRequest" not in line:
                continue
            try:
                record = json.loads(line)
            except ValueError:
                continue
            data = record.get("data") or {}
            snapshot = data.get("accountingSnapshot") or data
            value = snapshot.get("totalPremiumRequestCost", snapshot.get("totalPremiumRequests"))
            if isinstance(value, (int, float)):
                session_total = float(value)  # 세션 안의 누적값: 마지막 값이 그 세션 합계
        if session_total is not None:
            total += session_total
            latest = max(latest or 0, os.path.getmtime(path))
    return [_row(t("premium_requests"), value=t("this_month", count="%g" % total), resets_at=_next_month_start(now),
                 as_of=latest, note=t("no_local_limit"))]


def antigravity() -> List[Dict[str, Any]]:
    return [_row(t("usage"), note=t("usage_unavailable"))]


SOURCES = {"claude": claude, "codex": codex, "copilot": copilot, "antigravity": antigravity}


def for_agent(agent: str) -> List[Dict[str, Any]]:
    try:
        return SOURCES[agent]()
    except Exception as error:  # noqa: BLE001 - 메뉴는 항상 그려져야 한다
        return [_row(t("usage"), note=t("read_failed", error=type(error).__name__))]
