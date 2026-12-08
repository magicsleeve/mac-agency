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

    /// 설정(usage.antigravity_cli)을 켰으면 agy /usage로 가져온 그룹별 한도. 로컬 기록은 없어 끄면 표시하지 않는다
    static func antigravity(now: Double? = nil, _ ctx: Context) -> [JSON] {
        let now = now ?? Files.now
        guard UserSettings.load(ctx)["usage.antigravity_cli"]?.truthy == true else {
            return [row(I18n.t("usage", ctx), note: I18n.t("usage_unavailable", ctx))]
        }
        let record = AntigravityQuota.cached(now: now, ctx)
        var rows: [JSON] = []
        for bucket in record?["data"]?["buckets"]?.array ?? [] {
            guard let remaining = bucket["remaining_fraction"]?.double else { continue }
            let window = bucket["window"]?.string ?? ""
            let label = window == "weekly" ? I18n.t("window_weekly", ctx) : window == "daily" ? I18n.t("window_daily", ctx)
                : bucket["name"]?.string ?? window
            rows.append(row(label, percent: ((1 - remaining) * 1000).rounded() / 10, resetsAt: epoch(bucket["reset_time"]),
                            asOf: record?["fetched_at"] ?? .null, note: bucket["group"]?.string ?? ""))
        }
        if !rows.isEmpty { return rows }
        let error = record?["error"]?.string ?? ""
        return [row(I18n.t("usage", ctx), note: I18n.t(error.isEmpty ? "agy_quota_loading" : "agy_quota_" + error.replacingOccurrences(of: "-", with: "_"), ctx))]
    }

    /// 설정(usage.grok_cli)을 켰으면 grok usage --json으로 가져온 요금제 한도. 로컬 기록은 없어 끄면 표시하지 않는다
    static func grok(now: Double? = nil, _ ctx: Context) -> [JSON] {
        let now = now ?? Files.now
        guard UserSettings.load(ctx)["usage.grok_cli"]?.truthy == true else {
            return [row(I18n.t("usage", ctx), note: I18n.t("usage_unavailable", ctx))]
        }
        // 사용 한도에 걸린 기록이 있으면 맨 위에 (요금제 %와 별개)
        var rows: [JSON] = []
        if let hit = Files.readJSON(GrokQuota.limitPath(ctx))?.object {
            rows.append(row(I18n.t("grok_agent_limit", ctx), value: I18n.t("grok_limit_hit", ctx), asOf: hit["at"] ?? .null,
                            note: hit["message"]?.string ?? ""))
        }
        let record = GrokQuota.cached(now: now, ctx)
        if let data = record?["data"]?.object, let used = data["used_percent"]?.double {
            return rows + [row(I18n.t("grok_plan_usage", ctx), percent: used, resetsAt: epoch(data["resets_at"]), asOf: record?["fetched_at"] ?? .null,
                               note: data["plan"]?.string ?? "")]
        }
        let error = record?["error"]?.string ?? ""
        return rows + [row(I18n.t("usage", ctx), note: I18n.t(error.isEmpty ? "grok_quota_loading" : "grok_quota_" + error.replacingOccurrences(of: "-", with: "_"), ctx))]
    }

    /// 설정(usage.kiro_cli)을 켰으면 kiro-cli /usage로 가져온 한도, 아니면(또는 가져오지 못하면) 이번 달 크레딧 합계
    static func kiro(now: Double? = nil, _ ctx: Context) -> [JSON] {
        let now = now ?? Files.now
        guard UserSettings.load(ctx)["usage.kiro_cli"]?.truthy == true else { return kiroLocal(now: now, ctx) }
        let record = KiroQuota.cached(now: now, ctx)
        if let data = record?["data"]?.object, let used = data["used"]?.double, let total = data["total"]?.double, total > 0 {
            let percent = data["percent"]?.double ?? (used / total * 1000).rounded() / 10
            let reset = data["reset"]?.string.flatMap { parseDate($0) }
            return [row(I18n.t("credits", ctx), percent: percent,
                        value: I18n.t("credits_of", ctx, ["used": pyG(used), "total": pyG(total)]),
                        resetsAt: reset.map { .double($0) } ?? .null, asOf: record?["fetched_at"] ?? .null,
                        note: data["plan"]?.string ?? "")]
        }
        let error = record?["error"]?.string ?? ""
        let note = I18n.t(error.isEmpty ? "kiro_quota_loading" : "kiro_quota_" + error.replacingOccurrences(of: "-", with: "_"), ctx)
        var local = kiroLocal(now: now, ctx)
        if case .object(var first) = local[0] { first["note"] = .string(note); local[0] = .object(first) }
        return local
    }

    /// 이번 달(UTC) Kiro 크레딧 합계. 한도·초기화일은 Kiro 서버에만 있어 %는 표시하지 않는다
    static func kiroLocal(now: Double? = nil, _ ctx: Context) -> [JSON] {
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
        case "antigravity": return antigravity(ctx)
        case "grok": return grok(ctx)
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

/// Kiro 한도: kiro-cli로 /usage를 실행해 가져온다(설정 usage.kiro_cli). 인증·네트워크는 kiro-cli가 한다(토큰·키체인 접근 없음).
/// V2 엔진으로 돌아 MacAgency 훅은 실행되지 않는다(3.9.0 확인). 실행마다 빈 세션 기록이 생겨 그 파일만 지운다.
/// 메뉴가 그릴 때 캐시가 10분 넘었으면 뒤에서 새로 가져온다(GithubQuota와 같은 방식)
public enum KiroQuota {

    static func group(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    /// "Estimated Usage | resets on 2027-01-01 | KIRO FREE\nCredits (1.67 of 50 covered in plan), 3.3%\n…"
    static func parse(_ text: String) -> JSONObject? {
        guard let credits = group(text, #"Credits \(([\d.,]+) of ([\d.,]+) covered in plan\)(?:,\s*([\d.]+)%)?"#),
              let used = Double(credits[0].replacingOccurrences(of: ",", with: "")),
              let total = Double(credits[1].replacingOccurrences(of: ",", with: "")) else { return nil }
        var data: JSONObject = ["used": .double(used), "total": .double(total)]
        if let percent = Double(credits[2]) { data["percent"] = .double(percent) }
        let first = text.pyLines.first ?? ""
        if let reset = group(first, #"resets on (\d{4}-\d{2}-\d{2})"#) { data["reset"] = .string(reset[0]) }
        let parts = first.components(separatedBy: "|").map { $0.pyStrip }
        if parts.count >= 3, let plan = parts.last, !plan.isEmpty { data["plan"] = .string(plan) }
        return data
    }

    /// stream-json 출력의 runFinished: (최종 문구, 세션 id)
    static func finished(_ output: String) -> (text: String, session: String)? {
        for line in output.pyLines.reversed() {
            guard let record = (try? JSON.parse(line))?.object, record["type"]?.string == "runFinished",
                  let data = record["data"]?.object else { continue }
            return (data["finalText"]?.string ?? "", data["sessionId"]?.string ?? "")
        }
        return nil
    }

    /// /usage 실행이 남긴 빈 세션 기록(~/.kiro/sessions/cli/<id>.json·.jsonl)을 지운다. 대화 기록(.jsonl)이 빈 것만
    static func cleanup(_ session: String, _ ctx: Context) {
        guard !session.isEmpty, session.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }) else { return }
        let base = ctx.home + "/.kiro/sessions/cli/" + session
        guard let size = (try? FileManager.default.attributesOfItem(atPath: base + ".jsonl"))?[.size] as? Int, size == 0 else { return }
        Files.remove(base + ".jsonl")
        Files.remove(base + ".json")
    }

    static func fetch(_ ctx: Context) -> JSONObject {
        guard let kiro = Versions.findBinary("kiro", ctx) else { return ["error": "kiro-missing"] }
        var status: Int32 = 0
        let output = Processes.output(kiro, ["chat", "--no-interactive", "--output-format", "stream-json", "/usage"],
                                      timeout: 60, includeErrors: true, status: &status)
        let result = finished(output)
        if let session = result?.session { cleanup(session, ctx) }
        guard status == 0, let text = result?.text, !text.isEmpty else {
            let lower = output.lowercased()
            let login = lower.contains("login") || lower.contains("log in") || lower.contains("not authenticated")
            return ["error": .string(login ? "login-needed" : "failed"), "detail": .string(output.pyStrip.scalarPrefix(200))]
        }
        guard let data = parse(text) else { return ["error": "failed", "detail": .string(text.scalarPrefix(200))] }
        return ["data": .object(data)]
    }

    @discardableResult
    public static func refresh(_ ctx: Context) -> JSONObject { CommandQuota.refresh("kiro-cli", fetch, ctx) }
    static func cached(now: Double, _ ctx: Context) -> JSONObject? { CommandQuota.cached("kiro-cli", fetch, now: now, ctx) }
}

/// 에이전트 CLI로 한도를 가져오는 공통 부분: 캐시(usage/<이름>.json), 10분마다 뒤에서 갱신, 실패하면 2분 뒤 다시
enum CommandQuota {
    static let refreshSeconds = 600.0
    static let retrySeconds = 120.0

    static func cachePath(_ name: String, _ ctx: Context) -> String { ctx.stateHome + "/usage/\(name).json" }
    static func lockPath(_ name: String, _ ctx: Context) -> String { ctx.stateHome + "/usage/\(name).lock" }

    @discardableResult
    static func refresh(_ name: String, _ fetch: (Context) -> JSONObject, _ ctx: Context) -> JSONObject {
        var record = fetch(ctx)
        record["fetched_at"] = .double(Files.now)
        try? Files.atomicWrite(cachePath(name, ctx), JSON.object(record).dumps() + "\n")
        Files.remove(lockPath(name, ctx))
        return record
    }

    static func startRefresh(_ name: String, _ fetch: @escaping (Context) -> JSONObject, now: Double, _ ctx: Context) {
        let lock = lockPath(name, ctx)
        if let mtime = modificationTime(lock), now - mtime < 90 { return }  // 이미 가져오는 중
        try? FileManager.default.createDirectory(atPath: ctx.stateHome + "/usage", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lock, contents: Data(String(getpid()).utf8))
        Background.run { refresh(name, fetch, ctx) }
    }

    /// 캐시된 결과. 오래됐으면 뒤에서 새로 가져오게 하고, 그동안은 지난 결과를 돌려준다
    static func cached(_ name: String, _ fetch: @escaping (Context) -> JSONObject, now: Double, _ ctx: Context) -> JSONObject? {
        let record = Files.readJSON(cachePath(name, ctx))?.object
        if let record {
            let age = now - (record["fetched_at"].flatMap { $0.truthy ? $0.double : nil } ?? 0)
            if age >= ((record["error"]?.truthy ?? false) ? retrySeconds : refreshSeconds) { startRefresh(name, fetch, now: now, ctx) }
        } else {
            startRefresh(name, fetch, now: now, ctx)
        }
        return record
    }
}

/// Antigravity 한도: agy -p "/usage" --output-format json (1.5.21 확인). 인증·네트워크는 agy가 한다(토큰·키체인 접근 없음).
/// 대화를 만들지 않고(conversation_id 빈 값) 훅도 실행되지 않는다. 한 번에 약 9초. 설정 usage.antigravity_cli
public enum AntigravityQuota {
    /// {"command": {"name": "usage", "data": {"groups": [{"name", "buckets": [{"id", "name", "window", "remaining_fraction", "reset_time"}]}]}}}
    static func parse(_ data: JSONObject) -> JSON? {
        guard let groups = data["command"]?["data"]?["groups"]?.array else { return nil }
        var buckets: [JSON] = []
        for group in groups {
            for bucket in group["buckets"]?.array ?? [] {
                guard let remaining = bucket["remaining_fraction"]?.double else { continue }
                buckets.append(["group": group["name"] ?? .null, "name": bucket["name"] ?? .null, "window": bucket["window"] ?? .null,
                                "remaining_fraction": .double(remaining), "reset_time": bucket["reset_time"] ?? .null])
            }
        }
        return buckets.isEmpty ? nil : .array(buckets)
    }

    static func fetch(_ ctx: Context) -> JSONObject {
        guard let agy = Versions.findBinary("antigravity", ctx) else { return ["error": "agy-missing"] }
        var status: Int32 = 0
        let output = Processes.output(agy, ["-p", "/usage", "--output-format", "json"], timeout: 60, includeErrors: true, status: &status)
        let line = output.pyLines.last { $0.hasPrefix("{") } ?? ""
        guard status == 0, let data = (try? JSON.parse(line))?.object, data["status"]?.string == "SUCCESS" else {
            let lower = output.lowercased()
            let login = lower.contains("sign in") || lower.contains("login") || lower.contains("signed out")
            return ["error": .string(login ? "login-needed" : "failed"), "detail": .string(output.pyStrip.scalarPrefix(200))]
        }
        guard let buckets = parse(data) else { return ["error": "failed", "detail": .string(line.scalarPrefix(200))] }
        return ["data": ["buckets": buckets]]
    }

    @discardableResult
    public static func refresh(_ ctx: Context) -> JSONObject { CommandQuota.refresh("antigravity-cli", fetch, ctx) }
    static func cached(now: Double, _ ctx: Context) -> JSONObject? { CommandQuota.cached("antigravity-cli", fetch, now: now, ctx) }
}

/// Grok 한도: grok usage --json (2.0.7 확인, 약 5초). 인증·네트워크는 grok이 한다(토큰·키체인 접근 없음).
/// {"status": "ok", "plan": "Free", "usedPercent": 60.0, "resetsAt": "2027-01-02T17:36:50Z", "payAsYouGo": {...}}
public enum GrokQuota {
    static func parse(_ data: JSONObject) -> JSONObject? {
        guard data["status"]?.string == "ok", let used = data["usedPercent"]?.double else { return nil }
        return ["used_percent": .double(used), "resets_at": data["resetsAt"] ?? .null, "plan": data["plan"] ?? .null]
    }

    static func fetch(_ ctx: Context) -> JSONObject {
        guard let grok = Versions.findBinary("grok", ctx) else { return ["error": "grok-missing"] }
        var status: Int32 = 0
        let output = Processes.output(grok, ["usage", "--json"], timeout: 60, includeErrors: true, status: &status)
        let start = output.firstIndex(of: "{")
        let json = start.map { String(output[$0...]) } ?? ""
        guard status == 0, let object = (try? JSON.parse(json))?.object else {
            let lower = output.lowercased()
            let login = lower.contains("sign in") || lower.contains("login") || lower.contains("not logged")
            return ["error": .string(login ? "login-needed" : "failed"), "detail": .string(output.pyStrip.scalarPrefix(200))]
        }
        guard let data = parse(object) else { return ["error": "failed", "detail": .string(json.scalarPrefix(200))] }
        return ["data": .object(data)]
    }

    @discardableResult
    public static func refresh(_ ctx: Context) -> JSONObject { CommandQuota.refresh("grok-cli", fetch, ctx) }
    static func cached(now: Double, _ ctx: Context) -> JSONObject? { CommandQuota.cached("grok-cli", fetch, now: now, ctx) }

    // 사용 한도에 걸린 기록 (StopFailure rate_limit). grok usage에는 나오지 않는 한도다
    static func limitPath(_ ctx: Context) -> String { ctx.stateHome + "/usage/grok-limit.json" }

    /// errorDetails: 'Rate limited: {"message": "You've hit your usage limit: …", "limitHit": {...}}' (1000자에서 잘릴 수 있다)
    static func limitMessage(_ details: String) -> String {
        if let regex = try? NSRegularExpression(pattern: #""message"\s*:\s*"((?:[^"\\]|\\.)*)""#),
           let match = regex.firstMatch(in: details, range: NSRange(details.startIndex..., in: details)),
           let range = Range(match.range(at: 1), in: details) {
            return String(details[range]).replacingOccurrences(of: "\\\"", with: "\"")
        }
        return details.pyLines.first?.pyStrip ?? ""
    }

    static func markLimitHit(_ message: String, _ ctx: Context) {
        try? FileManager.default.createDirectory(atPath: ctx.stateHome + "/usage", withIntermediateDirectories: true)
        try? Files.atomicWrite(limitPath(ctx), JSON.object(["at": .double(Files.now), "message": .string(message)]).dumps() + "\n")
    }

    static func clearLimitHit(_ ctx: Context) { Files.remove(limitPath(ctx)) }
}
