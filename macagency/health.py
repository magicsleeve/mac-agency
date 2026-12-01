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
    # 에이전트(또는 훅)별 마지막 기록이 오류일 때만 알린다. 오류 뒤에 정상 처리된 기록이 있으면 이미 회복된 것으로 본다
    latest = {}
    for entry in logs.tail(80):
        latest[entry.get("agent") or entry.get("hook")] = entry
    for name, entry in sorted(latest.items(), key=lambda item: str(item[0])):
        if entry.get("reason") in ALERT_REASONS:
            found.append("%s: %s (%s)" % (name or "?", entry["reason"], entry.get("time", "")))
    return found
