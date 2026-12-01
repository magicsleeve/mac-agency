"""에이전트가 떠 있는 앱(터미널/IDE)을 찾고, 맨 앞 앱을 확인한다."""

import os
import subprocess
from typing import Optional

TERMINAL_BUNDLES = {
    "apple_terminal": "com.apple.Terminal",
    "iterm.app": "com.googlecode.iterm2",
    "vscode": "com.microsoft.VSCode",
    "cursor": "com.todesktop.230313mzl4w4u92",
    "ghostty": "com.mitchellh.ghostty",
    "wezterm": "com.github.wez.wezterm",
}


def guess_target_bundle() -> Optional[str]:
    explicit = os.environ.get("__CFBundleIdentifier")
    if explicit:
        return explicit
    terminal = os.environ.get("TERM_PROGRAM", "").lower()
    for name, bundle in TERMINAL_BUNDLES.items():
        if terminal == name or terminal.startswith(name):
            return bundle
    if os.environ.get("VSCODE_IPC_HOOK_CLI"):
        return TERMINAL_BUNDLES["vscode"]
    return None


def _agent_tty() -> Optional[str]:
    """훅을 부른 에이전트가 붙어 있는 터미널(tty). 부모 프로세스를 거슬러 올라가며 찾는다."""
    pid = os.getppid()
    for _ in range(6):
        try:
            output = subprocess.run(["/bin/ps", "-o", "tty=,ppid=", "-p", str(pid)], capture_output=True, text=True,
                                    check=False, timeout=2).stdout.split()
        except (OSError, subprocess.TimeoutExpired):
            return None
        if len(output) != 2:
            return None
        tty, parent = output
        if tty not in ("??", "-"):
            return tty if tty.startswith("/dev/") else "/dev/" + tty
        if not parent.isdigit() or int(parent) <= 1:
            return None
        pid = int(parent)
    return None


def terminal_address() -> dict:
    """훅이 끝난 뒤에도 그 세션에 글을 보낼 수 있는 주소: herdr 터미널, 또는 터미널 앱 + tty."""
    if os.environ.get("MACAGENCY_FRONTMOST") is not None:  # 테스트: 실제 프로세스를 뒤지지 않는다
        return {}
    address = {}
    if os.environ.get("HC_TERMINAL_ID"):
        address["herdr"] = os.environ["HC_TERMINAL_ID"]
    tty = _agent_tty()
    if tty:
        address["tty"] = tty
    bundle = guess_target_bundle()
    if bundle:
        address["bundle"] = bundle
    return address


def frontmost_bundle() -> Optional[str]:
    if os.environ.get("MACAGENCY_FRONTMOST") is not None:  # 테스트용
        return os.environ["MACAGENCY_FRONTMOST"] or None
    try:
        run = lambda *args: subprocess.run(
            ["/usr/bin/lsappinfo", *args], capture_output=True, text=True, check=False, timeout=3
        ).stdout
        front = run("front").strip()
        if not front:
            return None
        output = run("info", "-only", "bundleid", front)
    except (OSError, subprocess.TimeoutExpired):
        return None
    # "CFBundleIdentifier"="com.jetbrains.pycharm"
    return output.rpartition("=")[2].strip().strip('"') or None
