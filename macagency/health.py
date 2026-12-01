"""메뉴 막대용 빠른 상태 점검 (파일 몇 개와 stat만, 에이전트 명령은 실행하지 않음)."""

import os
from typing import List

from macagency import __version__, hooks, logs, manifest, notifier, protocol, versions
from macagency.i18n import language, t

ALERT_REASONS = ("unrecognized-payload", "protocol-error", "hook-error", "hook-missing", "no-notifier", "unauthorized",
                 "unsupported-protocol")


def warnings() -> List[str]:
    found = []
    lang = language()
    if not notifier.available():
        found.append(t("notifier_missing", lang))
    data = manifest.load()
    if data.get("unreadable_schema") is not None:
        found.append(t("manifest_unknown", lang))
    for agent, info in sorted(data.get("agents", {}).items()):
        hook = info.get("hook", "")
        try:
            module = hooks.load(hook)
        except (LookupError, ImportError):
            found.append(t("hook_missing", lang, agent=agent, hook=hook))
            continue
        if module.PROTOCOL not in protocol.CODECS:
            found.append(t("protocol_unsupported", lang, agent=agent, version=module.PROTOCOL))
        binary = info.get("binary")
        if binary and not os.path.exists(binary):
            found.append(t("binary_missing", lang, agent=agent))
        elif binary and versions.fingerprint(binary) != info.get("fingerprint"):
            found.append(t("agent_updated", lang, agent=agent, version=info.get("agent_version")))
    if data.get("agents") and data.get("macagency") and data.get("macagency").split(".")[0] != __version__.split(".")[0]:
        found.append(t("installed_by_other_version", lang, version=data["macagency"]))
    seen = set()
    for entry in reversed(logs.tail(80)):
        reason = entry.get("reason")
        key = (entry.get("agent") or entry.get("hook"), reason)
        if reason in ALERT_REASONS and key not in seen:
            seen.add(key)
            found.append("%s: %s (%s)" % (key[0] or "?", reason, entry.get("time", "")))
    return found
