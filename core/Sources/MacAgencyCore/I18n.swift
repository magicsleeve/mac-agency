import Foundation

/// 표시 문구. 1단계는 훅·엔진이 쓰는 문구만 옮겼다.
public enum I18n {
    static let languages = ["ko", "en"]
    static let fallback = "en"

    static let messages: [String: [String: String]] = [
        "permission_request": ["ko": "권한 요청", "en": "Permission request"],
        "task_done": ["ko": "작업 완료", "en": "Task complete"],
        "finished": ["ko": "응답을 마쳤어요.", "en": "Finished responding."],
        "click_to_open": ["ko": " (클릭해서 이동)", "en": " (click to open)"],
        "subagent": ["ko": "서브에이전트", "en": "Subagent"],
        "launch_greeting": ["ko": "MacAgency 메뉴 막대에서 연 세션입니다. 아직 아무 작업도 하지 말고 '준비됐어요'라고만 답한 뒤 다음 지시를 기다리세요.",
                            "en": "This session was opened from the MacAgency menu bar. Don't do anything yet: reply only \"Ready\" and wait for my next instruction."],
        "answer_question": ["ko": "질문에 답해주세요", "en": "Answer the question"],
        "plan_approval": ["ko": "플랜 승인 요청", "en": "Plan approval request"],
        "always_allow_rule": ["ko": "항상 허용: ", "en": "Always allow: "],
        "denied_by_user": ["ko": "사용자가 알림에서 거부했습니다.", "en": "The user denied this from the notification."],
        "run_command": ["ko": "명령 실행", "en": "Run command"],
        "read_file": ["ko": "파일 읽기", "en": "Read file"],
        "write_file": ["ko": "파일 쓰기", "en": "Write file"],
        "edit_file": ["ko": "파일 수정", "en": "Edit file"],
        "web_fetch": ["ko": "웹 페이지 가져오기", "en": "Fetch web page"],
        "web_search": ["ko": "웹 검색", "en": "Web search"],
        // 사용량
        "usage": ["ko": "사용량", "en": "Usage"],
        "window_session": ["ko": "세션", "en": "Session"],
        "window_weekly": ["ko": "주간", "en": "Weekly"],
        "window_daily": ["ko": "일간", "en": "Daily"],
        "agy_quota_loading": ["ko": "agy로 한도를 가져오는 중", "en": "Getting the limit from agy"],
        "agy_quota_agy_missing": ["ko": "agy를 찾지 못했어요", "en": "agy not found"],
        "agy_quota_login_needed": ["ko": "agy 로그인이 필요해요", "en": "Sign in to agy"],
        "agy_quota_failed": ["ko": "한도를 가져오지 못했어요", "en": "Couldn't get the limit"],
        "grok_limit_hit": ["ko": "사용 한도에 도달했어요", "en": "Usage limit reached"],
        "grok_agent_limit": ["ko": "에이전트 한도", "en": "Agent limit"],
        "grok_plan_usage": ["ko": "요금제", "en": "Plan"],
        "grok_quota_loading": ["ko": "grok으로 한도를 가져오는 중", "en": "Getting the limit from grok"],
        "grok_quota_grok_missing": ["ko": "grok을 찾지 못했어요", "en": "grok not found"],
        "grok_quota_login_needed": ["ko": "grok 로그인이 필요해요", "en": "Sign in to grok"],
        "grok_quota_failed": ["ko": "한도를 가져오지 못했어요", "en": "Couldn't get the limit"],
        "window_30d": ["ko": "30일", "en": "30 days"],
        "window_hours": ["ko": "{hours}시간", "en": "{hours}h"],
        "premium_requests": ["ko": "프리미엄 요청", "en": "Premium requests"],
        "this_month": ["ko": "이번 달 {count}회", "en": "{count} this month"],
        "no_local_limit": ["ko": "한도는 로컬 기록에 없어요", "en": "The limit isn't recorded locally"],
        "credits": ["ko": "크레딧", "en": "Credits"],
        "credits_this_month": ["ko": "이번 달 {count} 크레딧", "en": "{count} credits this month"],
        "kiro_limit_in_app": ["ko": "한도는 Kiro에서 /usage로 확인하세요", "en": "Check the limit with /usage in Kiro"],
        "credits_of": ["ko": "{used} / {total} 크레딧", "en": "{used} of {total} credits"],
        "kiro_quota_loading": ["ko": "kiro-cli로 한도를 가져오는 중", "en": "Getting the limit from kiro-cli"],
        "kiro_quota_kiro_missing": ["ko": "kiro-cli를 찾지 못해 이번 달 합계만 보여요", "en": "kiro-cli not found — showing this month's total"],
        "kiro_quota_login_needed": ["ko": "kiro-cli login이 필요해요", "en": "Run kiro-cli login"],
        "kiro_quota_failed": ["ko": "한도를 가져오지 못해 이번 달 합계만 보여요", "en": "Couldn't get the limit — showing this month's total"],
        "chat_quota": ["ko": "채팅", "en": "Chat"],
        "quota_left": ["ko": "{remaining}/{total} 남음", "en": "{remaining} of {total} left"],
        "gh_quota_loading": ["ko": "GitHub에서 한도를 가져오는 중…", "en": "Fetching limits from GitHub…"],
        "gh_quota_gh_missing": ["ko": "gh(GitHub CLI)가 없어 한도를 가져올 수 없어요", "en": "Install gh (GitHub CLI) to show limits"],
        "gh_quota_login_needed": ["ko": "gh에 github.com 로그인이 필요해요 (gh auth login)", "en": "Log in to github.com in gh (gh auth login)"],
        "gh_quota_failed": ["ko": "GitHub에서 한도를 가져오지 못했어요", "en": "Couldn't fetch limits from GitHub"],
        "statusline_needed": ["ko": "상태표시줄 연결 필요 (설치할 때 'Claude Code 사용량 표시' 선택)",
                              "en": "Status line not connected (choose 'Show Claude Code usage' when installing)"],
        "no_usage_yet": ["ko": "아직 사용량 정보가 없어요", "en": "No usage data yet"],
        "no_codex_sessions": ["ko": "Codex 세션 기록이 없어요", "en": "No Codex session logs"],
        "usage_unavailable": ["ko": "로컬 기록에 사용량이 없어 표시할 수 없어요", "en": "Usage isn't available from local files"],
        "read_failed": ["ko": "읽기 실패: {error}", "en": "Failed to read: {error}"],
        // 상태 점검
        "notifier_missing": ["ko": "알림 앱이 없습니다 — MacAgency를 다시 설치하세요", "en": "Notifier app missing — reinstall MacAgency"],
        "manifest_unknown": ["ko": "설치 기록 형식을 모릅니다 — MacAgency를 다시 설치하세요",
                             "en": "Unknown install record format — reinstall MacAgency"],
        "hook_missing": ["ko": "{agent}: 변환기 {hook}가 없습니다 — MacAgency를 다시 설치하세요",
                         "en": "{agent}: hook module {hook} is missing — reinstall MacAgency"],
        "protocol_unsupported": ["ko": "{agent}: 변환기가 쓰는 프로토콜 v{version}를 지원하지 않습니다",
                                 "en": "{agent}: protocol v{version} used by the hook module is not supported"],
        "binary_missing": ["ko": "{agent}: 실행 파일이 없어졌습니다", "en": "{agent}: executable is gone"],
        "agent_update_out_of_range": ["ko": "{agent} {version}로 업데이트됨 — 변환기 {hook} 범위 밖, MacAgency 업데이트 필요",
                                      "en": "{agent} updated to {version}, outside {hook}'s range — update MacAgency"],
        "installed_by_other_version": ["ko": "MacAgency {version} 기준으로 설치됨 — MacAgency를 다시 설치하세요",
                                       "en": "Installed by MacAgency {version} — reinstall MacAgency"],
    ]

    /// macOS 선호 언어 중 처음 나오는 ko/en (없으면 en). 테스트는 MACAGENCY_LANG
    public static func systemLanguage(_ ctx: Context) -> String {
        if let configured = ctx.environment["MACAGENCY_LANG"], !configured.isEmpty {
            return languages.contains(configured) ? configured : fallback
        }
        let path = ctx.home + "/Library/Preferences/.GlobalPreferences.plist"
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let preferred = plist["AppleLanguages"] as? [String] else { return fallback }
        for code in preferred {
            let base = code.split(separator: "-").first.map { $0.lowercased() } ?? ""
            if languages.contains(base) { return base }
        }
        return fallback
    }

    public static func language(_ ctx: Context, settings: JSONObject? = nil) -> String {
        let chosen = (settings ?? UserSettings.load(ctx))["language"]?.string ?? "auto"
        return languages.contains(chosen) ? chosen : systemLanguage(ctx)
    }

    public static func t(_ key: String, _ ctx: Context, lang: String? = nil, _ params: [String: String] = [:]) -> String {
        guard let entry = messages[key] else { return key }
        var text = entry[lang ?? language(ctx)] ?? entry[fallback] ?? key
        for (name, value) in params { text = text.replacingOccurrences(of: "{\(name)}", with: value) }
        return text
    }
}
