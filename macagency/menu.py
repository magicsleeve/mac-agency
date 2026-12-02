"""메뉴 막대 앱이 그릴 화면 상태(JSON). 앱은 판단하지 않고 이것만 그린다.

schema 1:
  {"schema": 1, "generated_at": epoch, "pending_count": int, "warnings": [str],
   "dismissable_warnings": [{"key", "value", "text"}],  (✕로 지우는 경고: 훅 오류·에이전트 업데이트. 나중에 추가된 필드)
   "agents": [{"id", "label", "installed": bool, "pending_count": int,
               "usage": [usage 행 (usage.py 참고)],
               "pending": [{"id", "kind", "title", "subtitle", "body", "detail", "actions", "created", "project",
                            "can_answer": bool, "session", "pinned": bool, "target_bundle"}],
               "pins": [{"session", "project", "cwd", "target_bundle", "status": "permission"|"stop"|"none",
                         "pending_id"}],
               "expired": [{"session", "kind", "title", "body", "actions", "project", "cwd", "target_bundle",
                            "at", "pinned"}]}],   (session·pinned·pins·expired는 나중에 추가된 필드)
   expired: 응답 시간이 지나 끝난 요청 중 세션이 아직 기다리는 것. 메뉴는 입력을 막고 시간 초과를 표시한다.
   "language": "ko" | "en", "recent_folders": [경로],  (나중에 추가된 필드)
   에이전트마다 "can_launch": bool, "starting": [{"id", "project", "folder", "created"}] (+ 버튼, 나중에 추가)
   "settings": {"schema": 1, "values": {"<키>": 값}, "timeout_choices": [분]}}  (settings.py 참고, 나중에 추가된 필드)
"""

import time
from typing import Any, Dict, List

from macagency import health, i18n, launch, manifest, pending, pins, sessions, settings, usage, versions

SCHEMA = 1
AGENTS = (("claude", "Claude"), ("codex", "Codex"), ("copilot", "Copilot"), ("antigravity", "Antigravity"))


def _pending_item(entry: Dict[str, Any]) -> Dict[str, Any]:
    known = entry.get("schema") == pending.SCHEMA
    return {
        "id": entry.get("id"),
        "kind": entry.get("kind", ""),
        "title": entry.get("subtitle") or entry.get("title") or "",
        "subtitle": entry.get("title") or "",
        "body": entry.get("body") or "",
        "detail": entry.get("detail") or "",
        "actions": entry.get("actions", []) if known else [],
        "created": entry.get("created"),
        "project": entry.get("project") or "",
        "can_answer": known,
        "session": entry.get("session") or "",
        "pinned": False,
        "target_bundle": entry.get("target_bundle"),
    }


def build() -> Dict[str, Any]:
    entries = pending.load_pending()
    sessions.prune()
    launch.prune()
    installed = manifest.load().get("agents", {})
    agents: List[Dict[str, Any]] = []
    for agent, label in AGENTS:
        mine = [_pending_item(e) for e in entries if e.get("agent") == agent]
        pinned = pins.for_agent(agent, entries)
        pinned_sessions = {p["session"] for p in pinned}
        for item in mine:
            item["pinned"] = bool(item["session"]) and item["session"] in pinned_sessions
        waiting = {item["session"] for item in mine}
        expired = [dict(e, pinned=e["session"] in pinned_sessions) for e in sessions.expired_requests(agent)
                   if e["session"] not in waiting]
        if not (mine or pinned or agent in installed or versions.find_binary(agent)):
            continue
        agents.append({
            "id": agent,
            "label": label,
            "installed": agent in installed,
            "pending_count": len(mine),
            "usage": usage.for_agent(agent),
            "pending": mine,
            "pins": pinned,
            "expired": expired,
            "can_launch": agent in launch.AGENTS,
            "starting": launch.starting(agent) if agent in launch.AGENTS else [],
        })
    return {
        "schema": SCHEMA,
        "generated_at": time.time(),
        "pending_count": len(entries),
        "warnings": health.warnings(),
        "dismissable_warnings": health.dismissable_warnings(),
        "agents": agents,
        "language": i18n.language(),
        "settings": settings.state(),
        "recent_folders": launch.recent_folders(),
    }
