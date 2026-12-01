"""훅이 끝난 뒤 '!'(다음 지시 대기) 세션에 메뉴에서 지시를 보낸다.

훅(답장 창)이 열려 있으면 그쪽으로 답한다(engine). 닫힌 뒤에는 그 세션의 터미널에 직접 입력한다:
  herdr: hc send <터미널> <글> --if idle   (쉬는 중일 때만 보낸다)
  Terminal.app / iTerm2: 훅 때 기록한 tty와 같은 탭을 찾아 입력한다 (처음 한 번 자동화 권한을 묻는다)
주소는 sessions.py가 훅 때 기록한다(apps.terminal_address).
"""

import os
import shutil
import subprocess
from typing import Any, Dict

from macagency import sessions

TERMINAL = "com.apple.Terminal"
ITERM = "com.googlecode.iterm2"

_TERMINAL_SCRIPT = """
on run argv
  set theTty to item 1 of argv
  set theText to item 2 of argv
  tell application "Terminal"
    repeat with w in windows
      repeat with t in tabs of w
        if tty of t is theTty then
          do script theText in t
          return "ok"
        end if
      end repeat
    end repeat
  end tell
  return "missing"
end run
"""

_ITERM_SCRIPT = """
on run argv
  set theTty to item 1 of argv
  set theText to item 2 of argv
  tell application "iTerm2"
    repeat with w in windows
      repeat with t in tabs of w
        repeat with s in sessions of t
          if tty of s is theTty then
            tell s to write text theText
            return "ok"
          end if
        end repeat
      end repeat
    end repeat
  end tell
  return "missing"
end run
"""


def _hc() -> str:
    return shutil.which("hc") or os.path.expanduser("~/.local/bin/hc")


def method(address: Dict[str, Any]) -> str:
    """보낼 수 있는 방법. 없으면 빈 문자열."""
    if address.get("herdr") and os.access(_hc(), os.X_OK):
        return "herdr"
    if address.get("tty") and address.get("bundle") in (TERMINAL, ITERM):
        return "terminal" if address["bundle"] == TERMINAL else "iterm"
    return ""


def can_send(agent: str, session: str) -> bool:
    return bool(method(sessions.address(agent, session)))


def send(agent: str, session: str, text: str) -> str:
    text = text.strip()
    if not text:
        raise ValueError("보낼 내용이 비어 있습니다.")
    address = sessions.address(agent, session)
    how = method(address)
    if how == "herdr":
        result = subprocess.run([_hc(), "send", address["herdr"], text, "--if", "idle"], capture_output=True,
                                text=True, timeout=60, check=False)
        if result.returncode != 0:
            raise ValueError("herdr에 보내지 못했습니다: %s" % (result.stderr or result.stdout).strip()[:200])
    elif how in ("terminal", "iterm"):
        # 터미널 앱 입력은 줄바꿈마다 Enter가 되므로 한 줄로 보낸다
        line = " ".join(text.split())
        script = _TERMINAL_SCRIPT if how == "terminal" else _ITERM_SCRIPT
        result = subprocess.run(["/usr/bin/osascript", "-e", script, address["tty"], line], capture_output=True,
                                text=True, timeout=30, check=False)
        if result.returncode != 0 or result.stdout.strip() != "ok":
            raise ValueError("터미널 탭을 찾지 못했습니다: %s" % (result.stderr or result.stdout).strip()[:200])
    else:
        raise ValueError("이 세션에 보낼 방법이 없습니다 (터미널 주소를 모름).")
    sessions.set_status(agent, session, "working")
    return how
