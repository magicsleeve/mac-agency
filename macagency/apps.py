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


# 에이전트와 훅·MCP 서버 사이에 끼는 프로세스: 셸, env, python 실행기. 이것들을 건너뛴 첫 조상이 에이전트다
_PASS_THROUGH = {"sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "env", "login"}


def _passes_through(name: str) -> bool:
    base = os.path.basename(name.strip()).lstrip("-")
    return base in _PASS_THROUGH or base.startswith("python")


def agent_pid() -> Optional[int]:
    """이 프로세스(훅 또는 MCP 서버)를 실행한 에이전트 프로세스의 PID.

    훅과 MCP 서버는 같은 에이전트 프로세스 아래에서 돈다. 훅이 세션 ID와 이 PID를 함께 기록해 두면,
    세션 ID를 모르는 MCP 서버도 PID로 자기 세션을 찾을 수 있다(pins.pin_current).
    """
    if os.environ.get("MACAGENCY_FRONTMOST") is not None:  # 테스트: 실제 프로세스를 뒤지지 않는다
        return None
    pid = os.getppid()
    for _ in range(6):
        try:
            output = subprocess.run(["/bin/ps", "-o", "ppid=,comm=", "-p", str(pid)], capture_output=True, text=True,
                                    check=False, timeout=2).stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            return None
        parent, _, name = output.partition(" ")
        if not parent.isdigit() or not name:
            return None
        if not _passes_through(name):
            return pid
        if int(parent) <= 1:
            return None
        pid = int(parent)
    return None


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
