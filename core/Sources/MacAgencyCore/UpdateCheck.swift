import Foundation

/// 새 버전 확인: GitHub 공개 저장소의 최신 릴리즈를 읽어 지금 버전보다 높으면 메뉴에 알린다(설정 app.update_check).
/// 인증 없이 공개 API 한 번(6시간마다, 실패하면 1시간 뒤 다시). 보내는 정보는 일반 User-Agent뿐이다.
/// 캐시: <state_home>/update-check.json {"fetched_at", "latest", "url"} 또는 {"fetched_at", "error"}
public enum UpdateCheck {
    public static let repository = "magicsleeve/mac-agency"
    public static let releasesURL = "https://github.com/\(repository)/releases/latest"
    static let apiURL = "https://api.github.com/repos/\(repository)/releases/latest"
    static let refreshSeconds = 6 * 3600.0
    static let retrySeconds = 3600.0

    static func cachePath(_ ctx: Context) -> String { ctx.stateHome + "/update-check.json" }
    static func lockPath(_ ctx: Context) -> String { ctx.stateHome + "/update-check.lock" }

    /// "v0.0.4" → [0, 0, 4]. 숫자가 아닌 꼬리(-beta 등)는 버린다
    static func components(_ version: String) -> [Int] {
        var text = version.pyStrip
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        return text.split(separator: ".").map { part in Int(part.prefix { $0.isNumber }) ?? 0 }
    }

    /// latest가 current보다 높은가 (모자란 자리는 0)
    public static func isNewer(_ latest: String, than current: String) -> Bool {
        let a = components(latest), b = components(current)
        guard !a.isEmpty else { return false }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// 릴리즈 페이지 주소는 이 저장소 것만 연다 (응답이 이상하면 최신 릴리즈 페이지)
    static func safeURL(_ value: String?) -> String {
        guard let value, value.hasPrefix("https://github.com/\(repository)/") else { return releasesURL }
        return value
    }

    /// 테스트에서 바꾼다: (상태 코드, 본문)
    static var fetcher: () -> (Int, Data?) = {
        guard let url = URL(string: apiURL) else { return (0, nil) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacAgency", forHTTPHeaderField: "User-Agent")
        let done = DispatchSemaphore(value: 0)
        var result: (Int, Data?) = (0, nil)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            result = ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 20)
        return result
    }

    static func fetch() -> JSONObject {
        let (status, data) = fetcher()
        guard status == 200, let data, let release = (try? JSON.parse(data))?.object,
              let tag = release["tag_name"]?.string, !components(tag).isEmpty else {
            return ["error": .string(status == 0 ? "network" : "http-\(status)")]
        }
        return ["latest": .string(tag), "url": .string(safeURL(release["html_url"]?.string))]
    }

    @discardableResult
    public static func refresh(_ ctx: Context) -> JSONObject {
        var record = fetch()
        record["fetched_at"] = .double(Files.now)
        try? Files.atomicWrite(cachePath(ctx), JSON.object(record).dumps() + "\n")
        Files.remove(lockPath(ctx))
        return record
    }

    static func startRefresh(now: Double, _ ctx: Context) {
        if ctx.environment["MACAGENCY_OFFLINE"] == "1" { return }  // 테스트: 네트워크에 나가지 않는다
        let lock = lockPath(ctx)
        if let mtime = modificationTime(lock), now - mtime < 60 { return }  // 이미 확인하는 중
        try? FileManager.default.createDirectory(atPath: ctx.stateHome, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lock, contents: Data(String(getpid()).utf8))
        Background.run { refresh(ctx) }
    }

    /// menu-state용: 새 버전이 있으면 {"version", "url"}, 없거나 설정을 껐으면 null.
    /// 캐시가 오래됐으면 뒤에서 다시 확인하고, 그동안은 지난 결과를 쓴다
    public static func state(now: Double? = nil, current: String = Pending.version, _ ctx: Context) -> JSON {
        let now = now ?? Files.now
        guard UserSettings.load(ctx)["app.update_check"]?.bool != false else { return .null }
        let record = Files.readJSON(cachePath(ctx))?.object
        let age = now - (record?["fetched_at"]?.double ?? 0)
        if record == nil || age >= ((record?["error"]?.truthy ?? false) ? retrySeconds : refreshSeconds) {
            startRefresh(now: now, ctx)
        }
        guard let latest = record?["latest"]?.string, isNewer(latest, than: current) else { return .null }
        var version = latest
        if version.hasPrefix("v") { version.removeFirst() }
        return ["version": .string(version), "url": .string(safeURL(record?["url"]?.string))]
    }
}

/// 설정의 [버그 리포트]: GitHub 새 이슈 화면을 미리 채워 연다. 사용자가 직접 제출해야 올라간다.
/// 이슈는 공개되므로 환경 정보(버전)만 넣고 로그 내용은 넣지 않는다. 로그는 [로그 파일 열기]로 사용자가 골라 붙인다
public enum BugReport {
    public static let newIssueURL = "https://github.com/\(UpdateCheck.repository)/issues/new"

    static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    /// 설치 기록에 남은 에이전트 버전과 변환기 (에이전트 명령은 실행하지 않는다)
    static func agentLines(_ ctx: Context) -> [String] {
        Manifest.agents(ctx).pairs.sorted { $0.0 < $1.0 }.map { agent, value in
            let info = value.object ?? [:]
            let version = info["agent_version"]?.string ?? "?"
            let hook = info["hook"]?.string ?? "?"
            return "- \(agent) \(version) · hook \(hook)"
        }
    }

    public static func body(_ ctx: Context) -> String {
        var lines = [
            "**What happened**", "", "",
            "**What you expected**", "", "",
            "**Steps to reproduce**", "", "",
            "**When** (approximate time, to find it in the log):", "", "",
            "---",
            "**Environment**",
            "- MacAgency \(Pending.version)",
            "- macOS \(ProcessInfo.processInfo.operatingSystemVersionString) (\(architecture))",
        ]
        lines += agentLines(ctx)
        lines += ["",
                  "**Log:** Settings → Open log file shows hook.log in Finder. If it helps, paste only the lines around the time above. "
                  + "The log has project folder names and short session ids; remove anything you don't want public."]
        return lines.joined(separator: "\n")
    }

    public static func url(_ ctx: Context) -> URL? {
        var components = URLComponents(string: newIssueURL)
        components?.queryItems = [URLQueryItem(name: "labels", value: "bug"), URLQueryItem(name: "body", value: body(ctx))]
        return components?.url
    }
}
