#!/usr/bin/env python3
"""macAgency 설치기.

  install.py setup     [--agent A|all] [--dry-run] [--statusline]   빌드부터 점검까지 한 번에
  install.py install   [--agent A|all] [--dry-run] [--replace-claudebar] [--hook agent/module]
  install.py uninstall [--agent A|all] [--dry-run]
  install.py status
  install.py doctor
  install.py app install|uninstall [--dry-run]          메뉴 막대 앱 로그인 시 자동 실행
  install.py statusline install|uninstall [--dry-run]   Claude 사용량을 상태표시줄에서 기록
  install.py bundle    [--statusline]                    내려받은 앱(MacAgency.app) 안에서: 설치·업데이트
  install.py bundle-uninstall                            내려받은 앱 안에서: 훅·MCP·상태표시줄·앱 제거

install은 에이전트의 현재 버전(<cmd> --version)을 읽어 그 버전 범위를 다루는 훅 변환기를 고르고,
훅 명령에 변환기 이름을 고정해 등록한다(--hook codex/v0_172). 맞는 변환기가 없으면 설치를 거부한다.
설정을 바꾸기 전 원본을 <파일>.<시각>.bak 으로 남기고, 다른 훅은 건드리지 않는다.
"""

import argparse
import datetime
import json
import os
import plistlib
import shlex
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
sys.dont_write_bytecode = "/Contents/Resources/" in str(ROOT)  # 내려받은 앱 안에 __pycache__를 만들면 서명이 깨진다

from macagency import __version__, hooks, manifest, notifier, protocol, versions  # noqa: E402

# 내려받은 앱: 이 파일이 MacAgency.app/Contents/Resources/runtime/install.py에 있다 (app/package.sh가 만든다)
BUNDLED = ROOT.parent.name == "Resources" and ROOT.parents[1].name == "Contents"
# 훅 실행 파일: Swift(core/, 빠르고 Python이 필요 없다)를 쓰고, 빌드돼 있지 않으면 Python 구현을 쓴다
SWIFT_HOOK = ROOT.parents[1] / "MacOS/macagency-hook" if BUNDLED else ROOT / "core/.build/macagency-hook"
PYTHON_HOOK = ROOT / "bin/macagency-hook"


def hook_path() -> str:
    """설치할 때 정한다 (setup이 core/build.sh로 빌드한 뒤에 부르므로 import 시점에 고정하지 않는다)."""
    return str((SWIFT_HOOK if SWIFT_HOOK.exists() else PYTHON_HOOK).resolve())
MCP = str((ROOT / "bin/macagency-mcp").resolve())
MCP_NAME = "macagency"
MCP_AGENTS = ("claude", "codex", "copilot")  # 상태 훅이 있어 세션을 찾을 수 있는 에이전트 (pin_session)
MARKER = "macagency-hook"  # 이 문자열이 든 명령은 macAgency 훅으로 보고 교체·제거한다
CLAUDEBAR = "claudebar/permission_hook.py"
SECTION = {"grouped": "hooks", "flat": "hooks", "named": "macagency-notifications"}


class ConfigurationError(Exception):
    pass


# ---------------------------------------------------------------- 설정 파일 편집

def command(module, event: str) -> str:
    return "%s --hook %s --event %s" % (shlex.quote(hook_path()), module.NAME, event)


def _handler(layout: str, cmd: str, spec: Dict[str, Any]) -> Dict[str, Any]:
    if layout == "flat":
        return {"type": "command", "command": cmd, "timeoutSec": spec["timeout"]}
    return {"type": "command", "command": cmd, "timeout": spec["timeout"]}


def _entry(layout: str, cmd: str, spec: Dict[str, Any]) -> Dict[str, Any]:
    if layout == "flat":
        return _handler(layout, cmd, spec)
    group: Dict[str, Any] = {}
    if spec.get("matcher") is not None:
        group["matcher"] = spec["matcher"]
    group["hooks"] = [_handler(layout, cmd, spec)]
    return group


def _is_ours(handler: Any, fragment: str = MARKER) -> bool:
    return isinstance(handler, dict) and fragment in str(handler.get("command", ""))


def remove_commands(data: Dict[str, Any], section_key: str, fragment: str) -> List[str]:
    """section의 모든 이벤트에서 fragment가 든 명령을 지운다. 지운 이벤트 이름 목록을 돌려준다."""
    section = data.get(section_key)
    removed: List[str] = []
    if not isinstance(section, dict):
        return removed
    for event in list(section):
        groups = section[event]
        if not isinstance(groups, list):
            continue
        kept = []
        for group in groups:
            if isinstance(group, dict) and isinstance(group.get("hooks"), list):
                handlers = [h for h in group["hooks"] if not _is_ours(h, fragment)]
                if len(handlers) != len(group["hooks"]):
                    removed.append(event)
                if handlers:
                    kept.append(dict(group, hooks=handlers))
            elif _is_ours(group, fragment):
                removed.append(event)
            else:
                kept.append(group)
        if kept:
            section[event] = kept
        else:
            del section[event]
    if not section:
        del data[section_key]
    return removed


def apply_install(data: Dict[str, Any], module) -> Dict[str, Any]:
    result = json.loads(json.dumps(data))
    key = SECTION[module.LAYOUT]
    if key in result and not isinstance(result[key], dict):
        raise ConfigurationError("%s의 %s 항목이 객체가 아닙니다" % (module.CONFIG_PATH, key))
    remove_commands(result, key, MARKER)
    section = result.setdefault(key, {})
    for event, spec in hooks.installed_events(module).items():
        if not isinstance(section.setdefault(event, []), list):
            raise ConfigurationError("%s.%s가 배열이 아닙니다" % (key, event))
        section[event].append(_entry(module.LAYOUT, command(module, event), spec))
    if module.LAYOUT == "flat":
        result.setdefault("version", 1)
    return result


def installed_commands(data: Dict[str, Any], layout: str) -> List[str]:
    found = []

    def walk(value):
        if isinstance(value, dict):
            if _is_ours(value):
                found.append(value["command"])
            for child in value.values():
                walk(child)
        elif isinstance(value, list):
            for child in value:
                walk(child)

    walk(data.get(SECTION[layout]))
    return found


def read_json(path: Path) -> Dict[str, Any]:
    if not path.exists():
        return {}
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise ConfigurationError("%s 읽기 실패: %s" % (path, error))
    if not isinstance(value, dict):
        raise ConfigurationError("%s 최상위 값이 객체가 아닙니다" % path)
    return value


def write_json(path: Path, data: Dict[str, Any], dry_run: bool) -> str:
    encoded = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    old = path.read_text(encoding="utf-8") if path.exists() else None
    if old is not None:
        try:
            if json.loads(old) == data:
                return "unchanged"
        except ValueError:
            pass
    if dry_run:
        return "would-write"
    path.parent.mkdir(parents=True, exist_ok=True)
    if old is not None:
        stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        path.with_name("%s.%s.bak" % (path.name, stamp)).write_text(old, encoding="utf-8")
    path.write_text(encoded, encoding="utf-8")
    return "written"


def config_path(module) -> Path:
    return Path(os.path.expanduser(module.CONFIG_PATH))


# ---------------------------------------------------------------- MCP 서버 등록

def _mcp_cli(agent: str, binary: str, action: str) -> List[str]:
    """에이전트 자체 CLI로 MCP 설정을 바꾼다 (설정 파일 형식을 직접 다루지 않는다). Claude는 사용자 범위."""
    scope = ["--scope", "user"] if agent == "claude" else []
    if action == "add":
        return [binary, "mcp", "add"] + scope + [MCP_NAME, "--", MCP, "--agent", agent]
    if action == "remove":
        return [binary, "mcp", "remove"] + scope + [MCP_NAME]
    return [binary, "mcp", "get", MCP_NAME]


def _mcp_run(args: List[str]) -> subprocess.CompletedProcess:
    return subprocess.run(args, capture_output=True, text=True, timeout=60, check=False, stdin=subprocess.DEVNULL)


def register_mcp(agent: str, binary: Optional[str], dry_run: bool) -> str:
    """pin_session MCP 서버를 등록한다. 이미 같은 명령으로 등록돼 있으면 unchanged."""
    if agent not in MCP_AGENTS or not binary:
        return "skipped"
    try:
        current = _mcp_run(_mcp_cli(agent, binary, "get"))
        if current.returncode == 0 and MCP in current.stdout:
            return "unchanged"
        if dry_run:
            return "would-register"
        if current.returncode == 0:  # 같은 이름이 다른 경로로 등록돼 있다 (저장소를 옮김)
            _mcp_run(_mcp_cli(agent, binary, "remove"))
        added = _mcp_run(_mcp_cli(agent, binary, "add"))
    except (OSError, subprocess.TimeoutExpired) as error:
        return "failed: %s" % error
    if added.returncode != 0:
        return "failed: %s" % _tail(added.stderr or added.stdout, 3)
    return "registered"


def unregister_mcp(agent: str, binary: Optional[str], dry_run: bool) -> str:
    if agent not in MCP_AGENTS or not binary:
        return "skipped"
    try:
        current = _mcp_run(_mcp_cli(agent, binary, "get"))
        if current.returncode != 0 or MCP not in current.stdout:
            return "absent"  # 등록돼 있지 않거나 사용자가 같은 이름으로 다른 서버를 등록함: 건드리지 않는다
        if dry_run:
            return "would-remove"
        removed = _mcp_run(_mcp_cli(agent, binary, "remove"))
    except (OSError, subprocess.TimeoutExpired) as error:
        return "failed: %s" % error
    return "removed" if removed.returncode == 0 else "failed: %s" % _tail(removed.stderr or removed.stdout, 3)


# ---------------------------------------------------------------- 명령

def install_agent(agent: str, dry_run: bool, replace_claudebar: bool, hook: Optional[str]) -> Dict[str, Any]:
    info = versions.detect(agent)
    if hook:
        module = hooks.load(hook)
        if module.AGENT != agent:
            raise ConfigurationError("--hook %s는 %s용이 아닙니다" % (hook, agent))
    else:
        if not info["binary"]:
            return {"agent": agent, "status": "not-found", "message": "%s 실행 파일을 찾지 못했습니다" % versions.BINARIES[agent]}
        module = hooks.resolve(agent, info["version"])
        if module is None:
            ranges = ", ".join("%s: %s 이상 %s 미만" % (m.NAME, m.MIN_VERSION, m.MAX_VERSION) for m in hooks.modules(agent))
            return {"agent": agent, "status": "unsupported-version", "version": info["version"],
                    "message": "이 버전을 다루는 변환기가 없습니다 (%s). 형식을 확인한 뒤 변환기를 추가하거나 --hook으로 지정하세요" % ranges}
    path = config_path(module)
    data = read_json(path)
    removed: List[str] = []
    if agent == "claude":
        claudebar = [e for e in ("PermissionRequest", "Stop") if CLAUDEBAR in json.dumps((data.get("hooks") or {}).get(e))]
        if claudebar and not replace_claudebar:
            return {"agent": agent, "status": "refused", "path": str(path),
                    "message": "claudebar 훅(%s)과 알림이 겹칩니다. --replace-claudebar로 교체하세요" % ", ".join(claudebar)}
        if claudebar:
            data = json.loads(json.dumps(data))
            removed = ["claudebar:" + e for e in remove_commands(data, "hooks", CLAUDEBAR)]
    updated = apply_install(data, module)
    status = write_json(path, updated, dry_run)
    if not dry_run:
        record = manifest.load()
        record["macagency"] = __version__
        record["protocol"] = protocol.CURRENT
        record["agents"][agent] = {
            "hook": module.NAME, "protocol": module.PROTOCOL, "config": str(path),
            "events": sorted(hooks.installed_events(module)), "agent_version": info["version"], "binary": info["binary"],
            "fingerprint": info["fingerprint"], "installed_at": datetime.datetime.now().isoformat(timespec="seconds"),
        }
        manifest.save(record)
    mcp_status = register_mcp(agent, info["binary"], dry_run)
    if not dry_run and agent in record["agents"]:
        record["agents"][agent]["mcp"] = mcp_status
        manifest.save(record)
    return {"agent": agent, "status": status, "path": str(path), "hook": module.NAME, "version": info["version"],
            "verified": module.VERIFIED, "events": sorted(hooks.installed_events(module)), "removed": removed,
            "mcp": mcp_status}


def uninstall_agent(agent: str, dry_run: bool) -> Dict[str, Any]:
    paths = {config_path(module) for module in hooks.modules(agent)}
    record = manifest.load()
    if agent in record["agents"]:
        paths.add(Path(record["agents"][agent]["config"]))
    results = []
    for path in sorted(paths):
        data = read_json(path)
        updated = json.loads(json.dumps(data))
        for key in set(SECTION.values()):
            remove_commands(updated, key, MARKER)
        if updated == {"version": 1} and path.name == "macagency.json":
            updated = {}
        results.append({"path": str(path), "status": write_json(path, updated, dry_run) if path.exists() else "absent"})
    # 설치할 때 기록한 실행 파일로 MCP 등록을 지운다 (설치 기록이 없으면 건드리지 않는다)
    entry = record["agents"].get(agent) or {}
    mcp_status = unregister_mcp(agent, entry.get("binary"), dry_run)
    if not dry_run and agent in record["agents"]:
        del record["agents"][agent]
        manifest.save(record)
    return {"agent": agent, "results": results, "mcp": mcp_status}


def doctor() -> List[Dict[str, str]]:
    checks: List[Dict[str, str]] = []

    def add(level: str, subject: str, message: str) -> None:
        checks.append({"level": level, "subject": subject, "message": message})

    if notifier.available():
        try:
            out = subprocess.run([str(notifier.notifier_path()), "--protocol-info"], capture_output=True, text=True,
                                 timeout=5, check=False).stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            out = ""
        if out == str(notifier.PROTOCOL):
            add("ok", "알림 앱", "프로토콜 v%s" % out)
        else:
            add("error", "알림 앱", "프로토콜이 맞지 않습니다(%r, 필요 v%s) — notifier/build.sh 다시 실행" % (out, notifier.PROTOCOL))
    else:
        add("error", "알림 앱", "없음 — notifier/build.sh 실행")
    record = manifest.load()
    if record.get("macagency") and record["macagency"] != __version__:
        add("warn", "macAgency", "설치 기록은 %s, 현재 %s — install 다시 실행 권장" % (record["macagency"], __version__))
    for agent in hooks.AGENTS:
        entry = record["agents"].get(agent)
        info = versions.detect(agent)
        if not entry:
            if info["binary"]:
                module = hooks.resolve(agent, info["version"])
                add("info", agent, "미설치 (현재 %s, 맞는 변환기: %s)" % (info["version"], module.NAME if module else "없음"))
            continue
        try:
            module = hooks.load(entry["hook"])
        except (LookupError, ImportError):
            add("error", agent, "변환기 %s가 없습니다 — install 다시 실행" % entry["hook"])
            continue
        if module.PROTOCOL not in protocol.CODECS:
            add("error", agent, "변환기가 쓰는 프로토콜 v%s를 엔진이 지원하지 않습니다" % module.PROTOCOL)
        commands = installed_commands(read_json(Path(entry["config"])), module.LAYOUT)
        missing = [event for event in hooks.installed_events(module) if command(module, event) not in commands]
        if missing:
            add("error", agent, "설정에 훅이 없습니다: %s — install 다시 실행" % ", ".join(missing))
        if not info["binary"]:
            add("warn", agent, "실행 파일을 찾지 못했습니다")
            continue
        parsed = versions.parse(info["version"])
        if parsed is None:
            add("warn", agent, "버전을 읽지 못했습니다")
        elif not versions.in_range(parsed, module.MIN_VERSION, module.MAX_VERSION):
            better = hooks.resolve(agent, info["version"])
            add("error", agent, "현재 %s는 %s 범위(%s 이상 %s 미만) 밖입니다 — %s" % (
                info["version"], module.NAME, module.MIN_VERSION, module.MAX_VERSION,
                "install 다시 실행하면 %s로 바뀝니다" % better.NAME if better else "형식 확인 후 새 변환기 추가 필요"))
        elif info["version"] != module.VERIFIED:
            add("warn", agent, "현재 %s, 변환기는 %s에서 확인됨 — 범위 안이지만 실제 동작 확인 권장" % (info["version"], module.VERIFIED))
        else:
            add("ok", agent, "%s, 변환기 %s (확인된 버전)" % (info["version"], module.NAME))
        if info["fingerprint"] != entry.get("fingerprint") and info["version"] == entry.get("agent_version"):
            add("info", agent, "실행 파일이 바뀌었지만 버전은 같습니다 — install 다시 실행하면 경고가 사라집니다")
    if launch_agent_path().exists():
        add("ok", "메뉴 막대", "로그인 시 자동 실행 등록됨")
    else:
        add("info", "메뉴 막대", "미설치 — app/build.sh 후 install.py app install")
    status_line = read_json(Path(os.path.expanduser("~/.claude/settings.json"))).get("statusLine")
    if isinstance(status_line, dict) and "macagency-statusline" in str(status_line.get("command", "")):
        add("ok", "Claude 사용량", "상태표시줄 연결됨")
    else:
        add("info", "Claude 사용량", "미연결 — install.py statusline install")
    return checks


# ---------------------------------------------------------------- 메뉴 막대 앱 · 상태표시줄

APP = ROOT.parents[2] if BUNDLED else (ROOT / "app/MacAgency.app").resolve()
APP_LABEL = "com.emuggie.macagency.menubar"
STATUSLINE = str((ROOT / "bin/macagency-statusline").resolve())


def installed_app() -> Path:
    """Spotlight·Launchpad·Finder에서 찾아 실행할 수 있게 앱을 복사해 두는 곳."""
    return Path(os.path.expanduser("~/Applications/MacAgency.app"))


def _is_our_app(bundle: Path) -> bool:
    try:
        with open(str(bundle / "Contents/Info.plist"), "rb") as stream:
            return plistlib.load(stream).get("CFBundleIdentifier") == APP_LABEL
    except (OSError, ValueError, plistlib.InvalidFileException):
        return False


def _copy_app() -> None:
    """빌드한 앱을 ~/Applications로 복사한다. 그 자리에 다른 앱이 있으면 덮어쓰지 않는다."""
    target = installed_app()
    if APP == target.resolve():  # 설치된 앱 안에서 실행 중 (내려받은 앱의 설치 2단계)
        return
    if target.exists() and not _is_our_app(target):
        raise ConfigurationError("%s에 다른 앱이 있습니다 — 옮긴 뒤 다시 실행" % target)
    if target.exists():
        shutil.rmtree(str(target))
    target.parent.mkdir(parents=True, exist_ok=True)
    # ditto: 코드 서명·확장 속성을 그대로 복사한다
    subprocess.run(["/usr/bin/ditto", str(APP), str(target)], capture_output=True, check=True)


def _remove_app() -> None:
    target = installed_app()
    if target.exists() and _is_our_app(target):
        shutil.rmtree(str(target))


def launch_agent_path() -> Path:
    return Path(os.path.expanduser("~/Library/LaunchAgents/%s.plist" % APP_LABEL))


def _launch_agent_plist() -> str:
    binary = installed_app() / "Contents/MacOS/MacAgency"
    return """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>%s</string>
    <key>ProgramArguments</key><array><string>%s</string></array>
    <key>RunAtLoad</key><true/>
    <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict>
</plist>
""" % (APP_LABEL, binary)


def _reload(domain: str, path: Path) -> bool:
    """LaunchAgent를 내렸다가 다시 올린다(앱 재시작).

    kickstart -k로 재시작하면 안 된다: launchd는 등록 때의 코드 서명(ad-hoc이면 cdhash)을 기억하고 있어,
    app/build.sh로 다시 빌드한 바이너리는 첫 실행이 Launch Constraint Violation(OS_REASON_CODESIGNING)으로 막힌다.
    bootout → bootstrap으로 다시 등록하면 새 서명을 기준으로 실행된다.
    """
    subprocess.run(["/bin/launchctl", "bootout", "%s/%s" % (domain, APP_LABEL)], capture_output=True, check=False)
    for _ in range(10):  # bootout이 끝나기 전엔 bootstrap이 실패할 수 있다
        if subprocess.run(["/bin/launchctl", "bootstrap", domain, str(path)], capture_output=True,
                          check=False).returncode == 0:
            return True
        time.sleep(0.3)
    return False


def app(operation: str, dry_run: bool) -> Dict[str, str]:
    """메뉴 막대 앱을 ~/Applications에 복사하고, 로그인 시 자동 실행(LaunchAgent)하고, 지금 실행한다.

    restart: 다시 빌드한 앱을 복사하고 재시작한다 (app/build.sh가 부른다).
    종료한 앱은 Spotlight·Launchpad·Finder의 응용 프로그램에서 MacAgency를 열면 다시 켜진다.
    """
    path = launch_agent_path()
    domain = "gui/%d" % os.getuid()
    if operation == "restart":
        if not path.exists():
            return {"operation": operation, "status": "not-installed", "path": str(path)}
        if dry_run:
            return {"operation": operation, "status": "would-restart", "path": str(path)}
        _copy_app()
        return {"operation": operation, "status": "restarted" if _reload(domain, path) else "failed", "path": str(path)}
    if operation == "install":
        if not (APP / "Contents/MacOS/MacAgency").exists():
            raise ConfigurationError("앱이 없습니다 — app/build.sh 먼저 실행")
        content = _launch_agent_plist()
        if path.exists() and path.read_text(encoding="utf-8") == content and installed_app().exists():
            return {"operation": operation, "status": "unchanged", "path": str(path)}
        if dry_run:
            return {"operation": operation, "status": "would-write", "path": str(path)}
        _copy_app()
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        _reload(domain, path)
        return {"operation": operation, "status": "installed", "path": str(path)}
    if not path.exists():
        return {"operation": operation, "status": "not-installed", "path": str(path)}
    if dry_run:
        return {"operation": operation, "status": "would-remove", "path": str(path)}
    subprocess.run(["/bin/launchctl", "bootout", "%s/%s" % (domain, APP_LABEL)], capture_output=True, check=False)
    path.unlink()
    _remove_app()
    return {"operation": operation, "status": "removed", "path": str(path)}


def statusline(operation: str, dry_run: bool) -> Dict[str, str]:
    """Claude Code 상태표시줄에 사용량 기록 명령을 연결한다. 다른 상태표시줄이 있으면 덮어쓰지 않는다."""
    path = Path(os.path.expanduser("~/.claude/settings.json"))
    data = read_json(path)
    current = data.get("statusLine")
    ours = isinstance(current, dict) and "macagency-statusline" in str(current.get("command", ""))
    if operation == "install":
        if current and not ours:
            raise ConfigurationError("이미 다른 상태표시줄이 있습니다: %s" % json.dumps(current, ensure_ascii=False))
        updated = dict(data, statusLine={"type": "command", "command": shlex.quote(STATUSLINE)})
    else:
        if not ours:
            return {"operation": operation, "status": "not-installed", "path": str(path)}
        updated = {key: value for key, value in data.items() if key != "statusLine"}
    return {"operation": operation, "status": write_json(path, updated, dry_run), "path": str(path)}


# ---------------------------------------------------------------- 한 번에 설치 (setup)

MCP_TEXT = {"registered": "등록함", "unchanged": "이미 등록됨", "would-register": "등록 예정"}
STATUS_TEXT = {"written": "설치함", "unchanged": "이미 설치됨", "would-write": "설치 예정", "installed": "설치하고 실행함",
               "restarted": "다시 시작함"}


def developer_tools() -> bool:
    """Command Line Tools(swiftc 등)가 있는지. 없으면 앱을 빌드할 수 없다."""
    try:
        selected = subprocess.run(["/usr/bin/xcode-select", "-p"], capture_output=True, text=True, check=False)
        swiftc = subprocess.run(["/usr/bin/xcrun", "--find", "swiftc"], capture_output=True, text=True, check=False)
    except OSError:
        return False
    return selected.returncode == 0 and swiftc.returncode == 0


def _run(args: List[str]) -> subprocess.CompletedProcess:
    return subprocess.run(args, cwd=str(ROOT), capture_output=True, text=True, check=False)


def _tail(text: str, count: int = 20) -> str:
    return "\n".join(text.strip().splitlines()[-count:])


def setup(agents, dry_run: bool, with_statusline: bool, emit=print) -> bool:
    """개발 도구 확인 → 빌드 → 테스트 → 훅 설치 → 메뉴 막대 앱 → (Claude 사용량) → 점검.

    빌드·테스트가 실패하면 그 자리에서 멈춘다. 사용자 판단이 필요한 충돌(claudebar, 다른 상태표시줄)은
    덮어쓰지 않고 실패로 알린다. 모두 성공하면 True.
    """
    def step(mark: str, subject: str, message: str) -> None:
        emit("%s %-10s %s" % (mark, subject, message))

    if not developer_tools():
        if not dry_run:
            subprocess.run(["/usr/bin/xcode-select", "--install"], capture_output=True, check=False)  # 설치 창을 띄운다
        step("✗", "개발 도구", "Command Line Tools가 없습니다. 설치 창에서 [설치]를 누르고, 끝나면 다시 실행하세요 "
                           "(창이 안 뜨면: xcode-select --install)")
        return False
    step("✓", "개발 도구", "Command Line Tools")

    if dry_run:
        step("·", "빌드", "app/build.sh, notifier/build.sh — 미리보기라 건너뜀")
        step("·", "테스트", "미리보기라 건너뜀")
    else:
        # 순서를 지킨다: 알림 앱이 메뉴 막대 앱의 아이콘을 가져다 쓴다.
        # app/build.sh는 앱이 이미 설치돼 있으면 새 빌드로 다시 시작한다(업데이트). core/build.sh는 Swift 훅.
        for script in ("core/build.sh", "app/build.sh", "notifier/build.sh"):
            result = _run([str(ROOT / script)])
            if result.returncode != 0:
                step("✗", "빌드", "%s 실패\n%s" % (script, _tail(result.stdout + result.stderr)))
                return False
            step("✓", "빌드", script)
        result = _run([sys.executable, "-m", "unittest", "-q"])
        if result.returncode != 0:
            step("✗", "테스트", "실패\n%s" % _tail(result.stdout + result.stderr))
            return False
        step("✓", "테스트", "통과")

    return _install_steps(agents, dry_run, with_statusline, step, emit, statusline_required=True)


def _install_steps(agents, dry_run: bool, with_statusline: bool, step, emit, statusline_required: bool,
                   app_operation: str = "install") -> bool:
    """훅 설치 → 메뉴 막대 앱 → (Claude 사용량) → 점검. setup과 bundle이 함께 쓴다."""
    ok = True
    found = False
    for agent in agents:
        try:
            result = install_agent(agent, dry_run, False, None)
        except ConfigurationError as error:
            ok = False
            step("✗", agent, str(error))
            continue
        status = result["status"]
        if status == "not-found":
            step("·", agent, "설치돼 있지 않아 건너뜀")
            continue
        found = True
        if status in ("refused", "unsupported-version"):
            ok = False
            step("✗", agent, result["message"])
            continue
        step("✓", agent, "%s, 변환기 %s — %s" % (result["version"], result["hook"], STATUS_TEXT.get(status, status)))
        mcp_status = result.get("mcp", "skipped")
        if mcp_status.startswith("failed"):
            step("⚠", agent, "MCP 서버(세션 고정) 등록 실패 — %s" % mcp_status[len("failed: "):])
        elif mcp_status != "skipped":
            step("✓", agent, "MCP 서버(세션 고정) — %s" % MCP_TEXT.get(mcp_status, mcp_status))
    if not found:
        ok = False
        step("✗", "에이전트", "지원하는 에이전트를 찾지 못했습니다 (Claude Code, Codex CLI, Copilot CLI, Antigravity CLI)")

    if dry_run and not (APP / "Contents/MacOS/MacAgency").exists():
        step("·", "메뉴 막대", "빌드 후 ~/Applications에 설치 예정")
    else:
        try:
            status = app(app_operation, dry_run)["status"]
            step("✓", "메뉴 막대", STATUS_TEXT.get(status, status))
        except (ConfigurationError, subprocess.CalledProcessError) as error:
            ok = False
            step("✗", "메뉴 막대", str(error))

    if with_statusline:
        try:
            status = statusline("install", dry_run)["status"]
            step("✓", "Claude 사용량", "상태표시줄 " + STATUS_TEXT.get(status, status))
        except ConfigurationError as error:
            ok = ok and not statusline_required
            step("✗" if statusline_required else "⚠", "Claude 사용량", str(error))
    else:
        step("·", "Claude 사용량", "건너뜀 (--statusline으로 켤 수 있음)")

    if not dry_run:
        marks = {"ok": "✓", "info": "·", "warn": "⚠", "error": "✗"}
        for check in doctor():
            if check["level"] in ("warn", "error"):
                step(marks[check["level"]], check["subject"], check["message"])
            ok = ok and check["level"] != "error"
        if ok:
            emit("")
            emit("끝났습니다. 첫 알림이 뜨면 AgentNotifier 알림을 허용하고, 시스템 설정 → 알림 → AgentNotifier에서")
            emit("스타일을 '알림'으로 바꾸세요. 이미 실행 중인 에이전트 세션은 다시 시작해야 적용됩니다.")
    return ok


# ---------------------------------------------------------------- 내려받은 앱으로 설치 (bundle)

def _login_path() -> None:
    """GUI 앱에서 실행되면 PATH가 짧아 node 기반 에이전트(codex, copilot)의 --version·mcp 명령이 실패한다.
    사용자의 로그인 셸 PATH를 가져와 쓴다."""
    shell = os.environ.get("SHELL") or "/bin/zsh"
    try:
        found = subprocess.run([shell, "-lic", 'printf "__PATH__%s" "$PATH"'], capture_output=True, text=True,
                               timeout=15, check=False, stdin=subprocess.DEVNULL).stdout
    except (OSError, subprocess.TimeoutExpired):
        return
    if "__PATH__" in found:
        login = found.rsplit("__PATH__", 1)[1].strip()
        if login:
            os.environ["PATH"] = os.pathsep.join([login, os.environ.get("PATH", "")])


def bundle_setup(with_statusline: bool, emit=print) -> bool:
    """내려받은 앱(MacAgency.app)으로 설치·업데이트한다. 빌드·테스트는 하지 않는다.

    1단계(내려받은 자리에서 실행): 앱을 ~/Applications로 복사하고, "인터넷에서 받음" 표시를 지운 뒤
      (사용자가 이미 [그래도 열기]로 허용한 앱이다. 안의 알림 앱이 따로 막히지 않게) 복사본의 install.py로 2단계를 돌린다.
      훅 명령이 복사본 안의 경로를 가리키게 하려는 것이다.
    2단계(~/Applications의 앱 안에서 실행): 알림 앱 등록 → 훅·MCP → 자동 실행(이미 있으면 새 앱으로 재시작) → 점검.
    """
    def step(mark: str, subject: str, message: str) -> None:
        emit("%s %-10s %s" % (mark, subject, message))

    if not BUNDLED:
        raise ConfigurationError("bundle은 내려받은 MacAgency.app 안에서만 씁니다. 저장소에서는 setup을 쓰세요")
    target = installed_app()
    if APP != target.resolve():
        try:
            _copy_app()
        except (ConfigurationError, subprocess.CalledProcessError, OSError) as error:
            step("✗", "앱 복사", str(error))
            return False
        subprocess.run(["/usr/bin/xattr", "-dr", "com.apple.quarantine", str(target)], capture_output=True, check=False)
        step("✓", "앱 복사", str(target))
        args = [sys.executable, str(target / "Contents/Resources/runtime/install.py"), "bundle"]
        result = subprocess.run(args + (["--statusline"] if with_statusline else []), capture_output=True, text=True,
                                check=False, stdin=subprocess.DEVNULL)
        for line in (result.stdout + result.stderr).rstrip().splitlines():
            emit(line)
        return result.returncode == 0

    _login_path()
    helper = ROOT / "notifier/AgentNotifier.app"
    subprocess.run([LSREGISTER, "-f", str(helper)], capture_output=True, check=False)  # 알림 센터가 앱 이름·아이콘을 읽게
    operation = "restart" if launch_agent_path().exists() else "install"  # 업데이트면 새 앱으로 다시 시작
    return _install_steps(hooks.AGENTS, False, with_statusline, step, emit, statusline_required=False,
                          app_operation=operation)


def bundle_uninstall(emit=print) -> bool:
    """내려받은 앱으로 설치한 것을 모두 지운다: 훅·MCP, (우리 것이면) 상태표시줄, 자동 실행, ~/Applications의 앱.
    상태 폴더(설정·기록)는 남긴다."""
    _login_path()
    for agent in hooks.AGENTS:
        result = uninstall_agent(agent, False)
        changed = [r["path"] for r in result["results"] if r["status"] == "written"]
        if changed:
            emit("✓ %-10s 훅 제거 (%s)" % (agent, ", ".join(changed)))
    if statusline("uninstall", False)["status"] == "written":
        emit("✓ %-10s 상태표시줄 연결 해제" % "Claude 사용량")
    # 이 명령을 부른 메뉴 막대 앱이 자동 실행(launchd)으로 떠 있을 수 있다. bootout하면 앱과 함께 이 프로세스도
    # 끝날 수 있으니 파일을 먼저 지우고 마지막에 내린다
    path = launch_agent_path()
    if path.exists():
        path.unlink()
    _remove_app()
    emit("✓ %-10s %s" % ("메뉴 막대", "자동 실행과 ~/Applications의 앱 제거"))
    subprocess.run(["/bin/launchctl", "bootout", "gui/%d/%s" % (os.getuid(), APP_LABEL)], capture_output=True, check=False)
    return True


LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/"
              "lsregister")


# ---------------------------------------------------------------- CLI

def main(argv: Optional[List[str]] = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="operation", required=True)
    p_setup = sub.add_parser("setup")
    p_setup.add_argument("--agent", choices=hooks.AGENTS + ("all",), default="all")
    p_setup.add_argument("--dry-run", action="store_true")
    p_setup.add_argument("--statusline", action="store_true", help="Claude 사용량을 상태표시줄로 기록")
    p_install = sub.add_parser("install")
    p_install.add_argument("--agent", choices=hooks.AGENTS + ("all",), default="all")
    p_install.add_argument("--dry-run", action="store_true")
    p_install.add_argument("--replace-claudebar", action="store_true")
    p_install.add_argument("--hook", help="버전 감지 대신 쓸 변환기 (예: codex/v0_172). --agent와 함께")
    p_uninstall = sub.add_parser("uninstall")
    p_uninstall.add_argument("--agent", choices=hooks.AGENTS + ("all",), default="all")
    p_uninstall.add_argument("--dry-run", action="store_true")
    sub.add_parser("status")
    p_doctor = sub.add_parser("doctor")
    p_doctor.add_argument("--json", action="store_true")
    for name, actions in (("app", ("install", "uninstall", "restart")), ("statusline", ("install", "uninstall"))):
        p_extra = sub.add_parser(name)
        p_extra.add_argument("action", choices=actions)
        p_extra.add_argument("--dry-run", action="store_true")
    p_bundle = sub.add_parser("bundle")
    p_bundle.add_argument("--statusline", action="store_true", help="Claude 사용량을 상태표시줄로 기록")
    sub.add_parser("bundle-uninstall")
    args = parser.parse_args(argv)
    agents = hooks.AGENTS if getattr(args, "agent", "all") == "all" else (args.agent,)
    if args.operation == "setup":
        return 0 if setup(agents, args.dry_run, args.statusline) else 1
    if args.operation in ("bundle", "bundle-uninstall"):
        try:
            done = bundle_setup(args.statusline) if args.operation == "bundle" else bundle_uninstall()
        except ConfigurationError as error:
            print("install.py: %s" % error, file=sys.stderr)
            return 1
        return 0 if done else 1
    try:
        if args.operation == "install":
            if args.hook and args.agent == "all":
                parser.error("--hook은 --agent와 함께 써야 합니다")
            output: Any = [install_agent(a, args.dry_run, args.replace_claudebar, args.hook) for a in agents]
        elif args.operation == "uninstall":
            output = [uninstall_agent(a, args.dry_run) for a in agents]
        elif args.operation == "status":
            output = manifest.load()
        elif args.operation == "app":
            output = app(args.action, args.dry_run)
        elif args.operation == "statusline":
            output = statusline(args.action, args.dry_run)
        else:
            checks = doctor()
            if args.json:
                print(json.dumps(checks, ensure_ascii=False, indent=2))
            else:
                marks = {"ok": "✓", "info": "·", "warn": "⚠", "error": "✗"}
                for check in checks:
                    print("%s %-10s %s" % (marks[check["level"]], check["subject"], check["message"]))
            return 1 if any(check["level"] == "error" for check in checks) else 0
    except ConfigurationError as error:
        print("install.py: %s" % error, file=sys.stderr)
        return 1
    print(json.dumps(output, ensure_ascii=False, indent=2))
    failed = isinstance(output, list) and any(r.get("status") in ("refused", "unsupported-version") for r in output)
    return 1 if failed and not getattr(args, "dry_run", False) else 0


if __name__ == "__main__":
    raise SystemExit(main())
