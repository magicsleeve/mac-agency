"""메뉴 막대 앱이 그릴 화면 상태(JSON). 앱은 판단하지 않고 이것만 그린다.

schema 1:
  {"schema": 1, "generated_at": epoch, "pending_count": int, "warnings": [str],
   "agents": [{"id", "label", "installed": bool, "pending_count": int,
               "usage": [usage 행 (usage.py 참고)],
               "pending": [{"id", "kind", "title", "subtitle", "body", "actions", "created", "project",
                            "can_answer": bool}]}],
   "language": "ko" | "en",  (나중에 추가된 필드)
   "settings": {"schema": 1, "values": {"<키>": 값}, "timeout_choices": [분]}}  (settings.py 참고, 나중에 추가된 필드)
"""

import time
from typing import Any, Dict, List

from macagency import health, i18n, manifest, pending, settings, usage, versions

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
        "actions": entry.get("actions", []) if known else [],
        "created": entry.get("created"),
        "project": entry.get("project") or "",
        "can_answer": known,
    }


def build() -> Dict[str, Any]:
    entries = pending.load_pending()
    installed = manifest.load().get("agents", {})
    agents: List[Dict[str, Any]] = []
    for agent, label in AGENTS:
        mine = [_pending_item(e) for e in entries if e.get("agent") == agent]
        if not (mine or agent in installed or versions.find_binary(agent)):
            continue
        agents.append({
            "id": agent,
            "label": label,
            "installed": agent in installed,
            "pending_count": len(mine),
            "usage": usage.for_agent(agent),
            "pending": mine,
        })
    return {
        "schema": SCHEMA,
        "generated_at": time.time(),
        "pending_count": len(entries),
        "warnings": health.warnings(),
        "agents": agents,
        "language": i18n.language(),
        "settings": settings.state(),
    }
