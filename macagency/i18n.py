"""표시 문구의 한국어·영어 번역.

언어: 설정 "language"(auto | ko | en). auto면 macOS 선호 언어 목록에서 처음 나오는 ko/en을 쓰고, 둘 다 없으면 영어.
시스템 설정 파일을 직접 읽으므로 명령을 실행하지 않는다. 테스트는 MACAGENCY_LANG으로 시스템 언어를 정한다.
에이전트가 보낸 내용(명령, 메시지)과 로그·설치 도구 출력은 번역하지 않는다.
"""

import os
import plistlib
from pathlib import Path
from typing import Any, Dict, Optional

LANGUAGES = ("ko", "en")
FALLBACK = "en"

MESSAGES: Dict[str, Dict[str, str]] = {
    # 알림 제목·부제
    "permission_request": {"ko": "권한 요청", "en": "Permission request"},
    "task_done": {"ko": "작업 완료", "en": "Task complete"},
    "finished": {"ko": "응답을 마쳤어요.", "en": "Finished responding."},
    "click_to_open": {"ko": " (클릭해서 이동)", "en": " (click to open)"},
    "answer_question": {"ko": "질문에 답해주세요", "en": "Answer the question"},
    "plan_approval": {"ko": "플랜 승인 요청", "en": "Plan approval request"},
    "always_allow_rule": {"ko": "항상 허용: ", "en": "Always allow: "},
    "denied_by_user": {"ko": "사용자가 알림에서 거부했습니다.", "en": "The user denied this from the notification."},
    "run_command": {"ko": "명령 실행", "en": "Run command"},
    "read_file": {"ko": "파일 읽기", "en": "Read file"},
    "write_file": {"ko": "파일 쓰기", "en": "Write file"},
    "edit_file": {"ko": "파일 수정", "en": "Edit file"},
    "web_fetch": {"ko": "웹 페이지 가져오기", "en": "Fetch web page"},
    "web_search": {"ko": "웹 검색", "en": "Web search"},
    # 사용량
    "usage": {"ko": "사용량", "en": "Usage"},
    "window_session": {"ko": "세션", "en": "Session"},
    "window_weekly": {"ko": "주간", "en": "Weekly"},
    "window_30d": {"ko": "30일", "en": "30 days"},
    "window_hours": {"ko": "{hours}시간", "en": "{hours}h"},
    "premium_requests": {"ko": "프리미엄 요청", "en": "Premium requests"},
    "this_month": {"ko": "이번 달 {count}회", "en": "{count} this month"},
    "no_local_limit": {"ko": "한도는 로컬 기록에 없어요", "en": "The limit isn't recorded locally"},
    "chat_quota": {"ko": "채팅", "en": "Chat"},
    "quota_left": {"ko": "{remaining}/{total} 남음", "en": "{remaining} of {total} left"},
    "gh_quota_loading": {"ko": "GitHub에서 한도를 가져오는 중…", "en": "Fetching limits from GitHub…"},
    "gh_quota_gh_missing": {"ko": "gh(GitHub CLI)가 없어 한도를 가져올 수 없어요", "en": "Install gh (GitHub CLI) to show limits"},
    "gh_quota_login_needed": {"ko": "gh에 github.com 로그인이 필요해요 (gh auth login)", "en": "Log in to github.com in gh (gh auth login)"},
    "gh_quota_failed": {"ko": "GitHub에서 한도를 가져오지 못했어요", "en": "Couldn't fetch limits from GitHub"},
    "statusline_needed": {"ko": "상태표시줄 연결 필요 (install.py statusline install)",
                          "en": "Status line not connected (install.py statusline install)"},
    "no_usage_yet": {"ko": "아직 사용량 정보가 없어요", "en": "No usage data yet"},
    "no_codex_sessions": {"ko": "Codex 세션 기록이 없어요", "en": "No Codex session logs"},
    "usage_unavailable": {"ko": "로컬 기록에 사용량이 없어 표시할 수 없어요", "en": "Usage isn't available from local files"},
    "read_failed": {"ko": "읽기 실패: {error}", "en": "Failed to read: {error}"},
    # 상태 점검
    "notifier_missing": {"ko": "알림 앱이 없습니다 — notifier/build.sh 실행", "en": "Notifier app missing — run notifier/build.sh"},
    "manifest_unknown": {"ko": "설치 기록 형식을 모릅니다 — install.py install 다시 실행",
                         "en": "Unknown install record format — rerun install.py install"},
    "hook_missing": {"ko": "{agent}: 변환기 {hook}가 없습니다 — install.py install 다시 실행",
                     "en": "{agent}: hook module {hook} is missing — rerun install.py install"},
    "protocol_unsupported": {"ko": "{agent}: 변환기가 쓰는 프로토콜 v{version}를 지원하지 않습니다",
                             "en": "{agent}: protocol v{version} used by the hook module is not supported"},
    "binary_missing": {"ko": "{agent}: 실행 파일이 없어졌습니다", "en": "{agent}: executable is gone"},
    "agent_update_out_of_range": {"ko": "{agent} {version}로 업데이트됨 — 변환기 {hook} 범위 밖, install.py install 다시 실행",
                                  "en": "{agent} updated to {version}, outside {hook}'s range — rerun install.py install"},
    "installed_by_other_version": {"ko": "MacAgency {version} 기준으로 설치됨 — install.py install 다시 실행",
                                   "en": "Installed by MacAgency {version} — rerun install.py install"},
    # 메뉴에서 답장 입력 창
    "dialog_prompt": {"ko": "다음 지시를 입력하세요", "en": "Enter the next instruction"},
    "cancel": {"ko": "취소", "en": "Cancel"},
    "send": {"ko": "보내기", "en": "Send"},
}

_system: Optional[str] = None


def system_language() -> str:
    global _system
    configured = os.environ.get("MACAGENCY_LANG")
    if configured:
        return configured if configured in LANGUAGES else FALLBACK
    if _system is None:
        _system = FALLBACK
        try:
            with open(str(Path.home() / "Library/Preferences/.GlobalPreferences.plist"), "rb") as stream:
                preferred = plistlib.load(stream).get("AppleLanguages") or []
        except Exception:  # noqa: BLE001 - 못 읽으면 영어
            preferred = []
        for code in preferred:
            base = str(code).split("-")[0].lower()
            if base in LANGUAGES:
                _system = base
                break
    return _system


def language(values: Optional[Dict[str, Any]] = None) -> str:
    from macagency import settings  # settings가 hooks를 불러오므로 늦게 import

    chosen = (values if values is not None else settings.load()).get("language", "auto")
    return chosen if chosen in LANGUAGES else system_language()


def t(key: str, lang: Optional[str] = None, **params: Any) -> str:
    entry = MESSAGES[key]
    text = entry.get(lang or language()) or entry[FALLBACK]
    return text.format(**params) if params else text
