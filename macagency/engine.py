"""에이전트와 무관한 처리: 대기열 등록, 포커스 감지, 알림, 응답 대기, 로그.

엔진은 model.Request만 받는다. 어느 에이전트인지, 어떤 wire 형식인지는 알지 못한다.
"""

import subprocess
import time
from pathlib import Path
from typing import Optional

from macagency import launch, logs, notifier, sessions, settings, watchers
from macagency.apps import frontmost_bundle, guess_target_bundle
from macagency.model import Request, Result
from macagency.pending import PendingRequest

POLL_SECONDS = 0.3
DETACHED_TIMEOUT = 600  # 기다리지 않는 알림이 화면에 남는 시간


def _focused(request: Request) -> bool:
    return bool(request.target_bundle) and frontmost_bundle() == request.target_bundle


class _Return:
    """사용자가 대상 앱(터미널)으로 '돌아왔는지'. 맨 앞에 focus_delay초 동안 계속 있어야 돌아온 것으로 본다.

    전체 화면 앱 사이를 트랙패드로 넘기면 지나가는 화면의 앱이 잠깐 맨 앞이 된다. 그런 스침은 무시한다.
    """

    def __init__(self, request: Request):
        self.request = request
        self.since: Optional[float] = None

    def check(self) -> bool:
        if not _focused(self.request):
            self.since = None
            return False
        now = time.monotonic()
        if self.since is None:
            self.since = now
        return now - self.since >= self.request.focus_delay

    def settle(self) -> bool:
        """지금 맨 앞이면 머무는지 끝까지 지켜본다 (최대 focus_delay초). 맨 앞이 아니면 바로 False."""
        while True:
            if self.check():
                return True
            if self.since is None:
                return False
            time.sleep(POLL_SECONDS)


def _log(request: Request, result: Result) -> Result:
    sessions.record(request, sessions.status_after(request, result), expired=result.outcome == "timeout")
    launch.remember_folder(request.cwd)  # + 버튼의 최근 폴더 목록
    record = {
        "agent": request.agent,
        "session": request.session[:8],
        "kind": request.kind,
        "project": Path(request.cwd).name if request.cwd else "",
        "actions": request.actions,
        "outcome": result.outcome,
        "source": result.source,
        "reason": result.reason,
    }
    record.update(request.log)
    logs.write(record)
    return result


def _check(pending: PendingRequest, watcher) -> Optional[Result]:
    response = pending.take_response()
    if response:
        if response["action"] == "dismiss":  # 메뉴의 ✕: 결정 없이 끝낸다 (에이전트는 그대로 멈춘다)
            return Result("dismissed", source="menu")
        return Result(response["action"], text=response["text"], source="menu")
    if watcher is not None:
        reason = watcher.poll()
        if reason:
            return Result("cancelled", source="watch", reason=reason)
    return None


def ask(request: Request) -> Result:
    disabled = settings.apply(request)
    if disabled:
        return _log(request, Result("skipped", source="settings", reason=disabled))
    if request.target_bundle is None:
        request.target_bundle = guess_target_bundle()
    if request.banner and not notifier.available():
        return _log(request, Result("error", source="engine", reason="no-notifier"))
    if request.focus == "skip" and _Return(request).settle():
        return _log(request, Result("skipped", source="focus", reason="target-focused"))
    if not request.wait:
        if not request.banner:
            return _log(request, Result("skipped", source="settings", reason="banner-off"))
        notifier.show(request, DETACHED_TIMEOUT, detached=True)
        return _log(request, Result("skipped", source="engine", reason="notify-only"))

    watcher = watchers.create(request.watch)
    started = time.monotonic()
    deadline = started + request.timeout
    with PendingRequest(request) as pending:
        # 알림 없이 대기열에만 올려둔 채 기다리는 구간: 유예 시간, 그리고 대상 앱을 보고 있는 동안(defer)
        while True:
            now = time.monotonic()
            if now >= deadline:
                return _log(request, Result("timeout", source="engine", reason="timeout-before-notification"))
            if now - started >= request.grace and not (request.focus == "defer" and _focused(request)):
                break
            result = _check(pending, watcher)
            if result:
                return _log(request, result)
            time.sleep(POLL_SECONDS)
        process = notifier.show(request, deadline - time.monotonic()) if request.banner else None
        return _log(request, _wait(process, request, pending, watcher, deadline))


def _wait(process: Optional[subprocess.Popen], request: Request, pending: PendingRequest, watcher, deadline: float) -> Result:
    returned = _Return(request)
    try:
        # 배너를 끈 경우(process 없음) 메뉴 응답·감시·포커스·시간 초과만으로 끝난다
        while process is None or process.poll() is None:
            if time.monotonic() >= deadline:
                return Result("timeout", source="engine", reason="timeout")
            result = _check(pending, watcher)
            if result:
                return result
            if request.cancel_on_focus and returned.check():
                return Result("cancelled", source="focus", reason="returned-to-app")
            time.sleep(POLL_SECONDS)
        return notifier.parse(process.stdout.read() if process.stdout else "")
    finally:
        # 알림 앱은 SIGTERM을 받으면 알림을 지우고 아무것도 출력하지 않고 끝난다
        if process is not None:
            _close(process)


def _close(process: subprocess.Popen) -> None:
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
    if process.stdout:
        process.stdout.close()
