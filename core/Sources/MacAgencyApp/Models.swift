import Foundation

// MARK: - menu-state schema 1

let supportedSchema = 1

struct SchemaProbe: Decodable { let schema: Int }

struct MenuState: Decodable {
    let schema: Int
    let generated_at: Double
    let pending_count: Int
    let warnings: [String]
    let dismissable_warnings: [DismissableWarning]?  // ✕로 지우는 경고: 훅 오류·에이전트 업데이트 (나중에 추가된 필드)
    let agents: [AgentState]
    let settings: SettingsState?  // 나중에 추가된 필드 (없으면 설정 화면을 숨긴다)
    let language: String?  // 나중에 추가된 필드
    let recent_folders: [String]?
    let update: UpdateInfo?  // 새 버전 (나중에 추가된 필드)
    let apps: [AppRow]?  // 에이전트를 띄운 앱과 앱별 알림 방식 (나중에 추가된 필드)
    let app_defaults: AppDefaults?
}

/// 앱별 방식을 고르지 않은 앱이 따르는 값: notify | menu | ignore
struct AppDefaults: Decodable {
    let permission: String
    let stop: String
    let message: String?  // 다른 프로그램이 직접 보낸 메시지: notify | ignore (나중에 추가된 필드)
}

/// permission·stop·message: default(기본값을 따름) | notify | menu | ignore
struct AppRow: Decodable, Identifiable {
    let id: String
    let name: String
    let path: String
    let permission: String
    let stop: String
    let message: String?
}

/// GitHub에 지금보다 높은 버전의 릴리즈가 있다
struct UpdateInfo: Decodable {
    let version: String
    let url: String
}

enum SettingValue: Decodable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Int.self) { self = .int(value); return }
        if let value = try? container.decode(Double.self) { self = .double(value); return }
        self = .string(try container.decode(String.self))
    }

    var arg: String {
        switch self {
        case .bool(let value): return value ? "true" : "false"
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .string(let value): return value
        }
    }

    /// 숫자 설정 값 (2.0처럼 정수로 읽힌 값도 포함)
    var number: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }
}

// MARK: - 언어 (한국어·영어)

/// 화면 언어. 화면 상태의 "language"(설정·시스템 언어로 정한 값)를 따른다. 읽기 전엔 시스템 언어.
var appLanguage: String = Locale.preferredLanguages.first(where: { $0.hasPrefix("ko") || $0.hasPrefix("en") })
    .map { $0.hasPrefix("ko") ? "ko" : "en" } ?? "en"

func L(_ ko: String, _ en: String) -> String { appLanguage == "ko" ? ko : en }

let supportedSettingsSchema = 1

struct DismissableWarning: Decodable, Hashable {
    let key: String
    let value: String
    let text: String
}

struct SettingsState: Decodable {
    let schema: Int
    let values: [String: SettingValue]
    let timeout_choices: [Int]
    let language_choices: [String]?
    let choices: [String: [Int]]?  // 숫자 선택지만 (language는 문자열이라 위 필드를 쓴다)

    enum CodingKeys: String, CodingKey { case schema, values, timeout_choices, language_choices, choices }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        values = try container.decode([String: SettingValue].self, forKey: .values)
        timeout_choices = try container.decode([Int].self, forKey: .timeout_choices)
        language_choices = try? container.decode([String].self, forKey: .language_choices)
        // choices에는 문자열 선택지(language)도 섞여 있다: 숫자 목록만 받는다
        let raw = (try? container.decode([String: [SettingValue]].self, forKey: .choices)) ?? [:]
        choices = raw.compactMapValues { list in
            let numbers = list.compactMap { value -> Int? in if case .int(let n) = value { return n } else { return nil } }
            return numbers.count == list.count ? numbers : nil
        }
    }
}

struct AgentState: Decodable, Identifiable {
    let id: String
    let label: String
    let installed: Bool
    let pending_count: Int
    let usage: [UsageRow]
    let pending: [PendingItem]
    let pins: [PinState]?  // 나중에 추가된 필드
    let can_launch: Bool?  // + 버튼 (나중에 추가된 필드)
    let starting: [StartingState]?
    let expired: [ExpiredItem]?  // 응답 시간이 지난 요청 (나중에 추가된 필드)
}

/// 응답 시간이 지나 훅이 끝났지만 세션은 아직 기다리는 요청. 입력은 막고 시간 초과를 표시한다
struct ExpiredItem: Decodable {
    let session: String
    let kind: String
    let title: String
    let body: String
    let actions: [String]
    let project: String
    let target_bundle: String?
    let at: Double
    let pinned: Bool
    let detail: String?
    /// timeout: 응답 시간이 지났다, handoff: 터미널에 있어서 에이전트 자체 프롬프트로 넘겼다 (없으면 timeout)
    let reason: String?
}

/// + 버튼으로 실행했지만 아직 세션 시작 훅이 오지 않은 것
struct StartingState: Decodable, Identifiable {
    let id: String
    let project: String
}

struct UsageRow: Decodable, Hashable {
    let label: String
    let percent: Double?
    let value: String
    let resets_at: Double?
    let as_of: Double?
    let note: String
}

struct PendingItem: Decodable, Identifiable {
    let id: String
    let kind: String
    let title: String
    let subtitle: String
    let body: String
    let actions: [String]
    let created: Double?
    let project: String
    let can_answer: Bool
    let session: String?  // 나중에 추가된 필드
    let pinned: Bool?
    let target_bundle: String?  // 나중에 추가된 필드
    let detail: String?  // 펼치면 보이는 전체 내용 (나중에 추가된 필드)
    let app: String?  // 에이전트를 띄운 앱 이름 (나중에 추가된 필드)
}

/// 고정(핀)한 세션. status: permission(?) | stop(!) | none(-)
struct PinState: Decodable, Identifiable {
    let session: String
    let project: String
    let cwd: String
    let target_bundle: String?
    let status: String
    let pending_id: String?
    let progress: ProgressState?  // 에이전트가 update_progress로 알린 진행 상황 (나중에 추가된 필드)
    var id: String { "pin:" + session }
}

/// state: running | done | stopped (완료 표시 없이 작업이 끝났거나 새 지시를 받음)
struct ProgressState: Decodable {
    let task: String
    let step: Int?
    let total_steps: Int?
    let state: String
    let at: Double?
}
