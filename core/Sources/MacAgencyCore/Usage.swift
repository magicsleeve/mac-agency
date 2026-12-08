import Foundation

/// 요금제 사용량. 키체인 없이 에이전트가 남긴 로컬 파일을 읽는다.
/// 예외: Copilot 한도는 설정(usage.copilot_github)을 켰을 때만 gh로 GitHub에서 가져온다 (GithubQuota).
/// 행: {"label", "percent": 숫자|null, "value", "resets_at": epoch초|null, "as_of": epoch초|null, "note"}
public enum Usage {
    static let tailBytes = 512 * 1024
    static let windowLabels = [300: "window_session", 10080: "window_weekly", 43200: "window_30d"]

    static func row(_ label: String, percent: Double? = nil, value: String = "", resetsAt: JSON = .null, asOf: JSON = .null,
                    note: String = "") -> JSON {
        ["label": .string(label), "percent": percent.map { .double($0) } ?? .null, "value": .string(value),
         "resets_at": resetsAt, "as_of": asOf, "note": .string(note)]
    }

    /// 초·밀리초 숫자나 ISO 8601 문자열 → epoch초
    static func epoch(_ value: JSON?) -> JSON {
        guard let value else { return .null }
        switch value {
        case .number:
            guard let number = value.double else { return .null }
            return .double(number > 1e12 ? number / 1000 : number)
        case .string(let text):
            return parseDate(text.replacingOccurrences(of: "Z", with: "+00:00")).map { .double($0) } ?? .null
        default:
            return .null
        }
    }

    /// Python datetime.fromisoformat (시간대가 없으면 로컬 시각)
    static func parseDate(_ text: String) -> Double? {
        let formats = ["yyyy-MM-dd'T'HH:mm:ss.SSSSSSxxx", "yyyy-MM-dd'T'HH:mm:ss.SSSxxx", "yyyy-MM-dd'T'HH:mm:ssxxx",
                       "yyyy-MM-dd'T'HH:mmxxx", "yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss.SSS",
                       "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date.timeIntervalSince1970 }
        }
        return nil
    }

    static func claude(_ ctx: Context) -> [JSON] {
        guard let data = Files.readJSON(ctx.stateHome + "/usage/claude.json")?.object else {
            return [row(I18n.t("usage", ctx), note: I18n.t("statusline_needed", ctx))]
        }
        let limits = data["rate_limits"].flatMap { $0.truthy ? $0.object : nil } ?? [:]
        var rows: [JSON] = []
        for (key, label) in [("five_hour", "window_session"), ("seven_day", "window_weekly")] {
            if let window = limits[key]?.object, let used = window["used_percentage"]?.double {
                rows.append(row(I18n.t(label, ctx), percent: used, resetsAt: epoch(window["resets_at"]),
                                asOf: data["captured_at"] ?? .null))
            }
        }
        return rows.isEmpty ? [row(I18n.t("usage", ctx), asOf: data["captured_at"] ?? .null, note: I18n.t("no_usage_yet", ctx))] : rows
    }

    /// 가장 최근 세션 기록(rollout-*.jsonl)의 마지막 rate_limits
    static func codex(_ ctx: Context) -> [JSON] {
        let home = ctx.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? ctx.home + "/.codex"
        var files: [(String, Double)] = []
        let sessions = home + "/sessions"
        for year in listDirectory(sessions) {
            for month in listDirectory(sessions + "/" + year) {
                for day in listDirectory(sessions + "/\(year)/\(month)") {
                    let folder = sessions + "/\(year)/\(month)/\(day)"
                    for name in listDirectory(folder) where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") {
                        let path = folder + "/" + name
                        files.append((path, modificationTime(path) ?? 0))
                    }
                }
            }
        }
        files.sort { $0.1 < $1.1 }
        for (path, mtime) in files.suffix(5).reversed() {
            for line in (Files.tailLines(path, maxBytes: tailBytes) ?? []).reversed() where line.contains("\"rate_limits\"") {
                guard let record = (try? JSON.parse(line))?.object,
                      let limits = record["payload"].flatMap({ $0.truthy ? $0.object : nil })?["rate_limits"]?.object else { continue }
                var asOf = epoch(record["timestamp"])
                if !asOf.truthy { asOf = .double(mtime) }
                var rows: [JSON] = []
                for key in ["primary", "secondary"] {
                    guard let window = limits[key]?.object, let used = window["used_percent"]?.double else { continue }
                    let minutes = window["window_minutes"]
                    let label: String
                    if let whole = minutes?.int, let name = windowLabels[whole] {
                        label = I18n.t(name, ctx)
                    } else if let minutes, minutes.truthy, let value = minutes.double {
                        let hours = minutes.isInteger ? String(Int(value) / 60) : pythonFloat((value / 60).rounded(.down))
                        label = I18n.t("window_hours", ctx, ["hours": hours])
                    } else {
                        label = key
                    }
                    rows.append(row(label, percent: used, resetsAt: epoch(window["resets_at"]), asOf: asOf))
                }
                if !rows.isEmpty { return rows }
            }
        }
        return [row(I18n.t("usage", ctx), note: I18n.t("no_codex_sessions", ctx))]
    }

    static func utcMonth(_ now: Double, offset: Int) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: now))
        var start = DateComponents()
        start.year = parts.year
        start.month = (parts.month ?? 1) + offset
        start.day = 1
        return calendar.date(from: start)?.timeIntervalSince1970 ?? now
    }

    static func copilotQuotaRows(_ record: JSONObject, _ ctx: Context) -> [JSON] {
        let data = record["data"]?.object ?? [:]
        let resetsAt = epoch(data["reset"])
        var rows: [JSON] = []
        for (key, label) in [("premium_interactions", "premium_requests"), ("chat", "chat_quota")] {
            let quota = data["quotas"].flatMap { $0.truthy ? $0[key]?.object : nil } ?? [:]
            guard !(quota["unlimited"]?.truthy ?? false), let total = quota["entitlement"]?.double, total > 0 else { continue }
            let percent = quota["percent_remaining"]?.double.map { ((100 - $0) * 10).rounded() / 10 }
            let remaining = quota["remaining"].flatMap { $0.truthy ? $0.double : nil } ?? 0
            rows.append(row(I18n.t(label, ctx), percent: percent, resetsAt: resetsAt, asOf: record["fetched_at"] ?? .null,
                            note: I18n.t("quota_left", ctx, ["remaining": pyG(remaining), "total": pyG(total)])))
        }
        return rows
    }

    /// 설정을 켰으면 GitHub에서 가져온 한도, 아니면(또는 가져오지 못하면) 이번 달 프리미엄 요청 수
    static func copilot(now: Double? = nil, _ ctx: Context) -> [JSON] {
        let now = now ?? Files.now
        guard UserSettings.load(ctx)["usage.copilot_github"]?.truthy == true else { return copilotLocal(now: now, ctx) }
        let record = GithubQuota.cached(now: now, ctx)
        if let record, record["data"]?.truthy == true {
            let rows = copilotQuotaRows(record, ctx)
            if !rows.isEmpty { return rows }
        }
        let note: String
        if let error = record?["error"]?.string, !error.isEmpty {
            note = I18n.t("gh_quota_" + error.replacingOccurrences(of: "-", with: "_"), ctx)
        } else {
            note = I18n.t("gh_quota_loading", ctx)
        }
        var local = copilotLocal(now: now, ctx)
        if case .object(var first) = local[0] { first["note"] = .string(note); local[0] = .object(first) }
        return local
    }

    /// 이번 달(UTC) 세션들의 프리미엄 요청 수 합계. 한도는 로컬에 없어 %는 표시하지 않는다
    static func copilotLocal(now: Double? = nil, _ ctx: Context) -> [JSON] {
        let now = now ?? Files.now
        let home = ctx.environment["COPILOT_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? ctx.home + "/.copilot"
        let start = utcMonth(now, offset: 0)
        var total = 0.0
        var latest: Double?
        for session in listDirectory(home + "/session-state") {
            let path = home + "/session-state/\(session)/events.jsonl"
            guard let mtime = modificationTime(path), mtime >= start else { continue }
            var sessionTotal: Double?
            for line in Files.tailLines(path, maxBytes: tailBytes) ?? [] where line.contains("totalPremiumRequest") {
                guard let record = (try? JSON.parse(line))?.object else { continue }
                let data = record["data"].flatMap { $0.truthy ? $0.object : nil } ?? [:]
                let snapshot = data["accountingSnapshot"].flatMap { $0.truthy ? $0.object : nil } ?? data
                let value = snapshot["totalPremiumRequestCost"] ?? snapshot["totalPremiumRequests"]
                if let number = value?.double, value?.bool == nil { sessionTotal = number }  // 세션 안의 누적값
            }
            if let sessionTotal {
                total += sessionTotal
                latest = max(latest ?? 0, mtime)
            }
        }
        return [row(I18n.t("premium_requests", ctx), value: I18n.t("this_month", ctx, ["count": pyG(total)]),
                    resetsAt: .int(Int(utcMonth(now, offset: 1))), asOf: latest.map { .double($0) } ?? .null,
                    note: I18n.t("no_local_limit", ctx))]
    }

    /// Kiro 세션 기록 합계 캐시: 경로 → (수정 시각, 크기, [(시각, 크레딧)]). 메뉴가 열릴 때마다 전체 기록을 다시 읽지 않게
    private static var kiroCache: [String: (Double, Int, [(Double, Double)])] = [:]
    private static let kiroLock = NSLock()

    /// 한 세션 기록의 턴별 크레딧: {"payload": {"type": "usage_summary", "promptTurnSummaries": [{"unit": "credit", "usage": …}]}}
    /// 서브에이전트 세션엔 usage_summary가 없고 그 크레딧은 메인 세션의 합계에 들어 있다(creditSplit.delegated)
    static func kiroTurns(_ path: String) -> [(Double, Double)] {
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        let mtime = modificationTime(path) ?? 0
        kiroLock.lock()
        let cached = kiroCache[path]
        kiroLock.unlock()
        if let cached, cached.0 == mtime, cached.1 == size { return cached.2 }
        var turns: [(Double, Double)] = []
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        for line in text.split(separator: "\n") where line.contains("\"usage_summary\"") {
            guard let record = (try? JSON.parse(String(line)))?.object, let payload = record["payload"]?.object,
                  payload["type"]?.string == "usage_summary" else { continue }
            let when = epoch(record["timestamp"]).double ?? mtime
            let credits = (payload["promptTurnSummaries"]?.array ?? [])
                .filter { ($0["unit"]?.string ?? "credit") == "credit" }
                .compactMap { $0["usage"]?.double }.reduce(0, +)
            turns.append((when, credits))
        }
        kiroLock.lock()
        kiroCache[path] = (mtime, size, turns)
        kiroLock.unlock()
        return turns
    }

    /// 이번 달(UTC) Kiro 크레딧 합계. 한도·초기화일은 Kiro 서버에만 있어(로그인 토큰 필요) %는 표시하지 않는다
    static func kiro(now: Double? = nil, _ ctx: Context) -> [JSON] {
        let now = now ?? Files.now
        let start = utcMonth(now, offset: 0)
        let root = ctx.home + "/.kiro/sessions"
        var total = 0.0
        var latest: Double?
        for workspace in listDirectory(root) where workspace != "cli" {
            for session in listDirectory(root + "/" + workspace) where session.hasPrefix("sess_") {
                let path = root + "/\(workspace)/\(session)/messages.jsonl"
                guard let mtime = modificationTime(path), mtime >= start else { continue }
                for (when, credits) in kiroTurns(path) where when >= start {
                    total += credits
                    latest = max(latest ?? when, when)
                }
            }
        }
        let value = I18n.t("credits_this_month", ctx, ["count": String(format: "%.2f", total)])
        return [row(I18n.t("credits", ctx), value: value, asOf: latest.map { .double($0) } ?? .null,
                    note: I18n.t("kiro_limit_in_app", ctx))]
    }

    public static func forAgent(_ agent: String, _ ctx: Context) -> [JSON] {
        switch agent {
        case "claude": return claude(ctx)
        case "codex": return codex(ctx)
        case "copilot": return copilot(ctx)
        case "kiro": return kiro(ctx)
        default: return [row(I18n.t("usage", ctx), note: I18n.t("usage_unavailable", ctx))]
        }
    }
}

/// Copilot 한도: 사용자의 gh(GitHub CLI)로 GitHub에서 가져온다.
/// 인증은 gh가 하고 MacAgency는 응답만 읽는다 (토큰을 보거나 키체인에 접근하지 않는다).
public enum GithubQuota {
    static let refreshSeconds = 600.0
    static let retrySeconds = 120.0
    static let ghCandidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]  // 메뉴 막대 앱의 PATH에는 Homebrew가 없을 수 있다

    static func cachePath(_ ctx: Context) -> String { ctx.stateHome + "/usage/copilot-github.json" }
    static func lockPath(_ ctx: Context) -> String { ctx.stateHome + "/usage/copilot-github.lock" }

    static func ghBinary(_ ctx: Context) -> String? {
        for directory in (ctx.environment["PATH"] ?? "").split(separator: ":") {
            let candidate = String(directory) + "/gh"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return ghCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func parse(_ data: JSONObject) -> JSON {
        var quotas = JSONObject()
        for (key, quota) in (data["quota_snapshots"]?.object ?? [:]).pairs {
            guard let quota = quota.object else { continue }
            var picked = JSONObject()
            for name in ["entitlement", "remaining", "percent_remaining", "unlimited"] { picked[name] = quota[name] ?? .null }
            quotas[key] = .object(picked)
        }
        return ["login": data["login"] ?? .null,
                "plan": data["access_type_sku"].flatMap { $0.truthy ? $0 : nil } ?? data["copilot_plan"] ?? .null,
                "reset": data["quota_reset_date_utc"].flatMap { $0.truthy ? $0 : nil } ?? data["quota_reset_date"] ?? .null,
                "quotas": .object(quotas)]
    }

    static func fetch(_ ctx: Context) -> JSONObject {
        guard let gh = ghBinary(ctx) else { return ["error": "gh-missing"] }
        var status: Int32 = 0
        let output = Processes.output(gh, ["api", "--hostname", "github.com", "/copilot_internal/user"], timeout: 30,
                                      includeErrors: true, status: &status)
        if status != 0 {
            let text = output.pyStrip
            let login = text.contains("401") || text.contains("auth login") || text.lowercased().contains("not logged")
            return ["error": .string(login ? "login-needed" : "failed"), "detail": .string(text.scalarPrefix(200))]
        }
        guard let data = (try? JSON.parse(output))?.object else { return ["error": "failed", "detail": "invalid JSON"] }
        return ["data": parse(data)]
    }

    @discardableResult
    public static func refresh(_ ctx: Context) -> JSONObject {
        var record = fetch(ctx)
        record["fetched_at"] = .double(Files.now)
        try? Files.atomicWrite(cachePath(ctx), JSON.object(record).dumps() + "\n")
        Files.remove(lockPath(ctx))
        return record
    }

    static func startRefresh(now: Double, _ ctx: Context) {
        let lock = lockPath(ctx)
        if let mtime = modificationTime(lock), now - mtime < 60 { return }  // 이미 가져오는 중
        try? FileManager.default.createDirectory(atPath: ctx.stateHome + "/usage", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lock, contents: Data(String(getpid()).utf8))
        Background.run { refresh(ctx) }
    }

    /// 캐시된 결과. 오래됐으면 뒤에서 새로 가져오게 하고, 그동안은 지난 결과를 돌려준다
    static func cached(now: Double, _ ctx: Context) -> JSONObject? {
        let record = Files.readJSON(cachePath(ctx))?.object
        if let record {
            let age = now - (record["fetched_at"].flatMap { $0.truthy ? $0.double : nil } ?? 0)
            if age >= ((record["error"]?.truthy ?? false) ? retrySeconds : refreshSeconds) { startRefresh(now: now, ctx) }
        } else {
            startRefresh(now: now, ctx)
        }
        return record
    }
}
