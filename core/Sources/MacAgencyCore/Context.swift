import Foundation

/// 환경: 파일 위치와 테스트용 덮어쓰기 (MACAGENCY_HOME, MACAGENCY_STATE_DIR, MACAGENCY_LOG_FILE, MACAGENCY_NOTIFIER 등).
/// 전역 상태 대신 값으로 넘겨서, 테스트가 병렬로 돌아도 서로 섞이지 않는다.
public struct Context {
    public var environment: [String: String]
    public var home: String
    /// 실행 파일 경로 (알림 앱 위치를 찾는 데 쓴다)
    public var executable: String
    /// 저장소 또는 내려받은 앱의 runtime 폴더 (메뉴 막대 앱이 안다). 알림 앱을 여기서 먼저 찾는다
    public var root: String?

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                home: String? = nil,
                executable: String = CommandLine.arguments.first ?? "",
                root: String? = nil) {
        self.environment = environment
        // Python os.path.expanduser처럼 HOME을 따른다
        self.home = home ?? environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        self.executable = executable
        self.root = root
    }

    func expand(_ path: String) -> String {
        path.hasPrefix("~") ? home + path.dropFirst() : path
    }

    public var stateHome: String {
        if let configured = environment["MACAGENCY_HOME"], !configured.isEmpty { return expand(configured) }
        return home + "/Library/Application Support/macagency"
    }

    public var pendingDirectory: String {
        if let configured = environment["MACAGENCY_STATE_DIR"], !configured.isEmpty { return expand(configured) }
        return stateHome + "/pending"
    }

    public var logFile: String {
        if let configured = environment["MACAGENCY_LOG_FILE"], !configured.isEmpty { return expand(configured) }
        return home + "/Library/Logs/macagency/hook.log"
    }

    /// 테스트: 맨 앞 앱을 정해 두고, 실제 프로세스를 뒤지지 않는다 (Python과 같은 규칙)
    public var frontmostOverride: String? { environment["MACAGENCY_FRONTMOST"] }
}
