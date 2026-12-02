import Foundation

/// 표시 문구 (Python macagency/i18n.py). 1단계는 훅·엔진이 쓰는 문구만 옮겼다.
public enum I18n {
    static let languages = ["ko", "en"]
    static let fallback = "en"

    static let messages: [String: [String: String]] = [
        "permission_request": ["ko": "권한 요청", "en": "Permission request"],
        "task_done": ["ko": "작업 완료", "en": "Task complete"],
        "finished": ["ko": "응답을 마쳤어요.", "en": "Finished responding."],
        "click_to_open": ["ko": " (클릭해서 이동)", "en": " (click to open)"],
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
        let chosen = (settings ?? Settings.load(ctx))["language"]?.string ?? "auto"
        return languages.contains(chosen) ? chosen : systemLanguage(ctx)
    }

    public static func t(_ key: String, _ ctx: Context) -> String {
        guard let entry = messages[key] else { return key }
        return entry[language(ctx)] ?? entry[fallback] ?? key
    }
}
