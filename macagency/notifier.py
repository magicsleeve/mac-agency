"""Swift 알림 앱(AgentNotifier.app) 호출과 출력 해석.

알림 앱 출력도 버전이 있다: `--protocol 1` 을 넘기면 앱은 v1 형식으로 한 줄을 출력하고,
모르는 버전이면 `unsupported-protocol` 을 출력한다.
v1 출력: allow | always | deny | click | dismissed | timeout | unauthorized | reply:<텍스트(줄바꿈은 \\n)>
"""

import os
import subprocess
import uuid
from pathlib import Path
from typing import List, Optional

from macagency.i18n import language
from macagency.model import Request, Result
from macagency.paths import ROOT

PROTOCOL = 1
DEFAULT_NOTIFIER = ROOT / "notifier/AgentNotifier.app/Contents/MacOS/AgentNotifier"
# 알림 앱에 미리 등록된 버튼 묶음
CATEGORIES = {
    (): "none",
    ("allow", "deny"): "yesno",
    ("allow", "always", "deny"): "always",
    ("reply",): "reply",
}


def notifier_path() -> Path:
    return Path(os.environ.get("MACAGENCY_NOTIFIER", str(DEFAULT_NOTIFIER))).expanduser()


def available() -> bool:
    return os.access(str(notifier_path()), os.X_OK)


def category(actions: List[str]) -> str:
    key = tuple(action for action in ("allow", "always", "deny", "reply") if action in actions)
    if key in CATEGORIES:
        return CATEGORIES[key]
    if "always" in key:
        return "always"
    if "allow" in key:
        return "yesno"
    return "reply" if "reply" in key else "none"


def show(request: Request, timeout: float, detached: bool = False) -> subprocess.Popen:
    args = [
        str(notifier_path()), "--protocol", str(PROTOCOL), "--id", uuid.uuid4().hex,
        "--title", request.title, "--subtitle", request.subtitle, "--body", request.body,
        "--buttons", category(request.actions), "--timeout", str(max(1, int(timeout))),
        "--lang", language(),  # 버튼 이름 언어. 모르는 인자는 이전 알림 앱이 무시하므로 v1 그대로
    ]
    if request.target_bundle:
        args += ["--activate", request.target_bundle]
    return subprocess.Popen(
        args, stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL if detached else subprocess.PIPE,
        stderr=subprocess.DEVNULL, text=True, start_new_session=detached,
    )


def parse(output: Optional[str]) -> Result:
    line = (output or "").strip().splitlines()[-1:] or [""]
    action, _, text = line[0].partition(":")
    if action in ("allow", "always", "deny", "click", "dismissed", "timeout"):
        return Result(action, source="notification")
    if action == "reply":
        text = text.replace("\\n", "\n").strip()
        return Result("reply", text=text, source="notification") if text else Result("dismissed", source="notification")
    if action in ("unauthorized", "unsupported-protocol"):
        return Result("error", source="notification", reason=action)
    if not action:
        return Result("cancelled", source="notification", reason="no-output")
    return Result("error", source="notification", reason="unknown-output:" + action[:40])
