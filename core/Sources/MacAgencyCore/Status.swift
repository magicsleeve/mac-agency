import Foundation

/// 설치 기록(installed.json)
public enum Manifest {
    static let schema = 1

    public static func path(_ ctx: Context) -> String { ctx.stateHome + "/installed.json" }

    public static func load(_ ctx: Context) -> JSONObject {
        guard let value = Files.readJSON(path(ctx)) else { return ["schema": .int(schema), "agents": .object([:])] }
        guard var data = value.object, data["schema"]?.int == schema else {
            return ["schema": .int(schema), "agents": .object([:]), "unreadable_schema": value.object?["schema"] ?? .null]
        }
        if data["agents"] == nil { data["agents"] = .object([:]) }
        return data
    }

    static func agents(_ ctx: Context) -> JSONObject { load(ctx)["agents"]?.object ?? [:] }

    static func save(_ data: JSONObject, _ ctx: Context) throws {
        var data = data
        data["schema"] = .int(schema)
        data["unreadable_schema"] = nil
        try Files.atomicWrite(path(ctx), JSON.object(data).dumps(indent: 2) + "\n")
    }
}

/// 에이전트 실행 파일 찾기, 버전 읽기, 업데이트 감지용 지문
public enum Versions {
    static let binaries = ["claude": "claude", "codex": "codex", "copilot": "copilot", "antigravity": "agy", "kiro": "kiro-cli", "grok": "grok"]
    static let extraPath = ["~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]

    /// "2.1.333 (Claude Code)" → [2, 1, 333]
    public static func parse(_ text: String?) -> [Int]? {
        guard let text, let range = text.range(of: #"(\d+(?:\.\d+)+)"#, options: .regularExpression) else { return nil }
        return text[range].split(separator: ".").compactMap { Int($0) }
    }

    public static func text(_ version: [Int]?) -> String { version.map { $0.map(String.init).joined(separator: ".") } ?? "?" }

    static func less(_ a: [Int], _ b: [Int]) -> Bool {
        for (x, y) in zip(a, b) where x != y { return x < y }
        return a.count < b.count
    }

    /// minimum 이상, maximum 미만 (maximum이 nil이면 상한 없음)
    public static func inRange(_ version: [Int], _ minimum: String, _ maximum: String?) -> Bool {
        if let low = parse(minimum), less(version, low) { return false }
        guard let maximum, let high = parse(maximum) else { return true }
        return less(version, high)
    }

    public static func findBinary(_ agent: String, _ ctx: Context) -> String? {
        guard let name = binaries[agent] else { return nil }
        // 테스트(MACAGENCY_FRONTMOST)에서는 이 Mac에 깔린 에이전트를 찾지 않도록 PATH만 본다
        let extra = ctx.frontmostOverride == nil ? extraPath.map { ctx.expand($0) } : []
        let search = (ctx.environment["PATH"] ?? "").split(separator: ":").map(String.init) + extra
        for directory in search where !directory.isEmpty {
            let candidate = directory + "/" + name
            if FileManager.default.isExecutableFile(atPath: candidate), !Files.isDirectory(candidate) { return candidate }
        }
        return nil
    }

    /// 실행 파일의 실제 경로·크기·수정 시각
    public static func fingerprint(_ binary: String?) -> String? {
        guard let binary else { return nil }
        let real = URL(fileURLWithPath: binary).resolvingSymlinksInPath().path
        var info = stat()
        guard stat(real, &info) == 0 else { return nil }
        return "\(real)|\(info.st_size)|\(info.st_mtimespec.tv_sec)"
    }

    static func cachePath(_ ctx: Context) -> String { ctx.stateHome + "/agent-versions.json" }

    /// 그 지문으로 확인해 둔 버전. 아직 확인하지 않았으면 nil, 확인했지만 읽지 못했으면 ""
    static func cachedVersion(_ agent: String, _ current: String, _ ctx: Context) -> String? {
        guard let entry = Files.readJSON(cachePath(ctx))?[agent]?.object, entry["fingerprint"]?.string == current else { return nil }
        return entry.truthyString("version") ?? ""
    }

    public static func detect(_ agent: String, _ ctx: Context) -> JSONObject {
        let binary = findBinary(agent, ctx)
        var info: JSONObject = ["binary": binary.map { .string($0) } ?? .null, "version": .null,
                                "fingerprint": fingerprint(binary).map { .string($0) } ?? .null]
        // node 기반 에이전트(codex, copilot)는 PATH에 node가 있어야 버전을 읽는다
        if let binary, let version = parse(Processes.output(binary, ["--version"], timeout: 20, includeErrors: true,
                                                             environment: ctx.environment)) {
            info["version"] = .string(text(version))
        }
        return info
    }

    /// 버전을 읽어 지문과 함께 기억한다
    @discardableResult
    public static func check(_ agent: String, _ ctx: Context) -> JSONObject {
        let info = detect(agent, ctx)
        var cache = Files.readJSON(cachePath(ctx))?.object ?? [:]
        cache[agent] = ["fingerprint": info["fingerprint"] ?? .null, "version": .string(info["version"]?.string ?? "")]
        try? Files.atomicWrite(cachePath(ctx), JSON.object(cache).dumps() + "\n")
        return info
    }

    /// 뒤에서 버전을 읽는다. 1분 안에 이미 시작했으면 다시 하지 않는다
    static func checkLater(_ agent: String, _ ctx: Context) {
        let lock = ctx.stateHome + "/agent-version-\(agent).lock"
        if let mtime = modificationTime(lock), Files.now - mtime < 60 { return }
        try? FileManager.default.createDirectory(atPath: ctx.stateHome, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: lock, contents: Data())
        Background.run { check(agent, ctx) }
    }
}

/// 메뉴를 막지 않도록 뒤에서 하는 일 (에이전트 버전 읽기, Copilot 한도 가져오기).
/// 메뉴 막대 앱은 계속 떠 있으므로 같은 프로세스의 스레드에서 한다
public enum Background {
    public static var run: (@escaping () -> Void) -> Void = { work in DispatchQueue.global(qos: .utility).async(execute: work) }
}

/// 메뉴 막대용 빠른 상태 점검. 파일 몇 개와 stat만, 에이전트 명령은 실행하지 않는다
public enum Health {
    static let alertReasons = ["unrecognized-payload", "protocol-error", "hook-error", "hook-missing", "no-notifier",
                               "unauthorized", "unsupported-protocol"]

    public static func warnings(_ ctx: Context) -> [String] {
        var found: [String] = []
        let lang = I18n.language(ctx)
        if !Notifier.available(ctx) { found.append(I18n.t("notifier_missing", ctx, lang: lang)) }
        let data = Manifest.load(ctx)
        if data["unreadable_schema"] != nil { found.append(I18n.t("manifest_unknown", ctx, lang: lang)) }
        let agents = data["agents"]?.object ?? [:]
        for (agent, info) in agents.pairs.sorted(by: { $0.0 < $1.0 }) {
            let hook = info["hook"]?.string ?? ""
            guard let module = Hooks.load(hook) else {
                found.append(I18n.t("hook_missing", ctx, lang: lang, ["agent": agent, "hook": hook]))
                continue
            }
            if module.protocolVersion != ProtocolV1.version {
                found.append(I18n.t("protocol_unsupported", ctx, lang: lang, ["agent": agent, "version": String(module.protocolVersion)]))
            }
            if let binary = info["binary"]?.string, !binary.isEmpty, !Files.exists(binary) {
                found.append(I18n.t("binary_missing", ctx, lang: lang, ["agent": agent]))
            }
        }
        if !agents.isEmpty, let installed = data["macagency"]?.string, !installed.isEmpty,
           installed.split(separator: ".").first != Pending.version.split(separator: ".").first {
            found.append(I18n.t("installed_by_other_version", ctx, lang: lang, ["version": installed]))
        }
        return found
    }

    static func clearedPath(_ ctx: Context) -> String { ctx.stateHome + "/cleared-warnings.json" }

    static func cleared(_ ctx: Context) -> [String: String] {
        guard let data = Files.readJSON(clearedPath(ctx))?.object else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in data.pairs { if let text = value.string { result[key] = text } }
        return result
    }

    /// 메뉴에서 ✕로 지울 수 있는 경고: 에이전트 업데이트("update:<agent>")와 훅 오류("<agent>")
    public static func dismissable(_ ctx: Context) -> [JSON] {
        let clearedValues = cleared(ctx)
        var found: [JSON] = []
        let lang = I18n.language(ctx)
        for (agent, info) in Manifest.agents(ctx).pairs.sorted(by: { $0.0 < $1.0 }) {
            let binary = info["binary"]?.string
            let current = (binary.map { !$0.isEmpty && Files.exists($0) } ?? false) ? Versions.fingerprint(binary) : nil
            let key = "update:" + agent
            guard let current, current != info["fingerprint"]?.string, clearedValues[key] != current else { continue }
            guard let version = Versions.cachedVersion(agent, current, ctx) else {
                Versions.checkLater(agent, ctx)  // 몇 초 뒤 메뉴가 다시 그릴 때 결과가 반영된다
                continue
            }
            guard let module = Hooks.load(info["hook"]?.string ?? "") else { continue }
            if let parsed = Versions.parse(version), Versions.inRange(parsed, module.minVersion, module.maxVersion) { continue }
            found.append(["key": .string(key), "value": .string(current),
                          "text": .string(I18n.t("agent_update_out_of_range", ctx, lang: lang,
                                                 ["agent": agent, "version": version.isEmpty ? "?" : version, "hook": module.name]))])
        }
        var latest = JSONObject()
        for entry in Logs.tail(limit: 80, ctx) {
            let name = entry.truthyString("agent") ?? entry.truthyString("hook") ?? "?"
            latest[name] = .object(entry)
        }
        for (name, value) in latest.pairs.sorted(by: { $0.0 < $1.0 }) {
            guard let entry = value.object else { continue }
            let when = entry["time"]?.pythonStr ?? ""
            let reason = entry["reason"]?.string ?? ""
            if alertReasons.contains(reason), !(clearedValues[name].map { when <= $0 } ?? false) {
                found.append(["key": .string(name), "value": .string(when), "text": .string("\(name): \(reason) (\(when))")])
            }
        }
        return found
    }

    /// 메뉴의 ✕. 업데이트 경고는 지금 지문을, 훅 오류 경고는 그 시각을 기억한다
    public static func clear(_ key: String, _ value: String, _ ctx: Context) throws {
        var data = Files.readJSON(clearedPath(ctx))?.object ?? [:]
        let previous = cleared(ctx)[key] ?? ""
        data[key] = .string(key.hasPrefix("update:") ? value : max(value, previous))
        try Files.atomicWrite(clearedPath(ctx), JSON.object(data).dumps() + "\n")
    }
}
