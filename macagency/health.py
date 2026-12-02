"""메뉴 막대용 빠른 상태 점검 (파일 몇 개와 stat만, 에이전트 명령은 실행하지 않음)."""

import json
import os
from typing import Dict, List

from macagency import __version__, hooks, logs, manifest, notifier, paths, protocol, versions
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
    if data.get("agents") and data.get("macagency") and data.get("macagency").split(".")[0] != __version__.split(".")[0]:
        found.append(t("installed_by_other_version", lang, version=data["macagency"]))
    return found


def _cleared_path():
    return paths.state_home() / "cleared-warnings.json"


def _cleared() -> Dict[str, str]:
    try:
        data = json.loads(_cleared_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return {k: v for k, v in data.items() if isinstance(k, str) and isinstance(v, str)} if isinstance(data, dict) else {}


def dismissable_warnings() -> List[Dict[str, str]]:
    """메뉴에서 ✕로 지울 수 있는 경고: {"key", "value", "text"}. clear_warning(key, value)로 지운다.

    - 에이전트 업데이트("update:<agent>"): 설치 뒤 실행 파일이 바뀌었고, 새 버전이 설치한 변환기의 범위를 벗어났다.
      범위 안이면 알리지 않는다(자동 업데이트가 잦은 에이전트의 소음을 막는다). 버전은 지문이 바뀔 때 뒤에서 한 번 읽는다.
      지우면 지금 실행 파일 지문을 기억해 두고, 다시 바뀌면 또 확인한다.
    - 훅 오류("<agent>"): 에이전트(또는 훅)별 마지막 기록이 오류일 때만 알린다. 오류 뒤에 정상 처리된 기록이 있으면
      이미 회복된 것으로 본다. 지우면 그 시각까지의 오류를 숨기고, 그 뒤 새 오류는 다시 보인다. 로그 파일은 그대로 둔다.
    """
    cleared = _cleared()
    found = []
    lang = language()
    for agent, info in sorted(manifest.load().get("agents", {}).items()):
        binary = info.get("binary")
        current = versions.fingerprint(binary) if binary and os.path.exists(binary) else None
        key = "update:" + agent
        if not current or current == info.get("fingerprint") or cleared.get(key) == current:
            continue
        version = versions.cached_version(agent, current)
        if version is None:
            versions.check_later(agent)  # 몇 초 뒤 메뉴가 다시 그릴 때 결과가 반영된다
            continue
        try:
            module = hooks.load(info.get("hook", ""))
        except (LookupError, ImportError):
            continue  # 변환기 없음은 위의 hook_missing 경고가 알린다
        parsed = versions.parse(version)
        if parsed and versions.in_range(parsed, module.MIN_VERSION, module.MAX_VERSION):
            continue
        found.append({"key": key, "value": current,
                      "text": t("agent_update_out_of_range", lang, agent=agent, version=version or "?", hook=module.NAME)})
    latest = {}
    for entry in logs.tail(80):
        latest[str(entry.get("agent") or entry.get("hook") or "?")] = entry
    for name, entry in sorted(latest.items()):
        when = str(entry.get("time", ""))
        if entry.get("reason") in ALERT_REASONS and not (name in cleared and when <= cleared[name]):
            found.append({"key": name, "value": when, "text": "%s: %s (%s)" % (name, entry["reason"], when)})
    return found


def clear_warning(key: str, value: str) -> None:
    """메뉴의 ✕. 업데이트 경고는 지금 지문을, 훅 오류 경고는 그 시각을 기억한다."""
    from macagency.pending import atomic_write

    cleared = _cleared()
    cleared[key] = value if key.startswith("update:") else max(value, cleared.get(key, ""))
    atomic_write(_cleared_path(), json.dumps(cleared, ensure_ascii=False) + "\n")
