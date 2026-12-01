import contextlib
import json
import os
import stat
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = Path(__file__).parent / "fixtures"
TERMINAL = "com.test.terminal"

FAKE_NOTIFIER = """#!/bin/sh
[ -n "$FAKE_NOTIFIER_ARGS" ] && printf '%s\\n' "$@" > "$FAKE_NOTIFIER_ARGS"
trap 'exit 0' TERM
sleep "${FAKE_NOTIFIER_DELAY:-0}" &
wait $!
printf '%s\\n' "$FAKE_NOTIFIER_OUTPUT"
"""


def fixture(agent, module, event):
    return json.loads((FIXTURES / agent / module / (event + ".json")).read_text(encoding="utf-8"))


@contextlib.contextmanager
def sandbox(output="", delay="0", frontmost="", **extra):
    """임시 상태 폴더 + 가짜 알림 앱. 가짜 앱은 delay초 뒤 output을 출력한다."""
    with tempfile.TemporaryDirectory() as directory:
        base = Path(directory)
        notifier = base / "fake-notifier"
        notifier.write_text(FAKE_NOTIFIER, encoding="utf-8")
        notifier.chmod(notifier.stat().st_mode | stat.S_IEXEC)
        env = {
            "MACAGENCY_HOME": str(base / "home"),
            "MACAGENCY_STATE_DIR": str(base / "pending"),
            "MACAGENCY_LOG_FILE": str(base / "hook.log"),
            "MACAGENCY_NOTIFIER": str(notifier),
            "MACAGENCY_NO_SWIFTBAR_REFRESH": "1",
            "MACAGENCY_FRONTMOST": frontmost,
            "FAKE_NOTIFIER_OUTPUT": output,
            "FAKE_NOTIFIER_DELAY": delay,
            "FAKE_NOTIFIER_ARGS": str(base / "notifier-args"),
            "__CFBundleIdentifier": TERMINAL,
        }
        env.update(extra)
        with patch.dict(os.environ, env):
            yield base


def log_entries(base):
    path = Path(base) / "hook.log"
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
