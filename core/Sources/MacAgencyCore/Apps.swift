import CoreServices
import Foundation

/// 에이전트를 띄운 앱(출처). 훅은 전역으로 설치돼 어떤 앱이 띄운 에이전트에서도 돌므로, 조상 프로세스로 누가 띄웠는지 가린다.
/// 맨 앞 앱·환경 변수는 쓰지 않는다: 터미널에서 띄운 앱이 다시 에이전트를 띄우면 환경 변수는 터미널 것을 물려받는다.
public struct AppOrigin: Equatable {
    /// 구분에 쓰는 값: 번들 id, 번들이 없으면 실행 파일(또는 스크립트) 경로, 조상을 모두 건너뛰었으면 "unknown"
    public let id: String
    /// 화면에 보이는 이름. unknown이면 빈 문자열 (화면이 "알 수 없음"으로 보인다)
    public let name: String
    public let path: String
    /// 환경 변수로 추정한 터미널을 대상 앱으로 써도 되는지. 번들 없는 실행 파일은 띄운 터미널의 환경 변수를 물려받을 뿐이라 false
    var inheritsTerminal = true

    static let unknown = AppOrigin(id: "unknown", name: "", path: "")

    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "env", "login"]
    private static let agents: Set<String> = ["claude", "codex", "copilot", "agy", "antigravity"]
    private static let agentPackages = ["/@anthropic-ai/", "/@openai/", "/@github/copilot"]
    private static let multiplexers: Set<String> = ["tmux", "screen", "zellij"]

    /// 이 훅을 돌린 에이전트의 출처. 테스트는 실제 프로세스를 뒤지지 않는다(MACAGENCY_ORIGIN으로 조상 경로 하나를 정한다)
    public static func current(_ ctx: Context) -> AppOrigin? {
        if let path = ctx.environment["MACAGENCY_ORIGIN"], !path.isEmpty { return resolve([path]) { _ in [] } }
        if ctx.frontmostOverride != nil { return nil }
        let ancestors = Processes.ancestors()
        return resolve(ancestors.map { $0.path }) { Processes.arguments(of: ancestors[$0].pid) ?? [] }
    }

    /// 조상(가까운 것부터) 중 셸·에이전트 자신을 건너뛴 첫 프로세스
    static func resolve(_ paths: [String], arguments: (Int) -> [String]) -> AppOrigin {
        for (index, path) in paths.enumerated() {
            let base = (path as NSString).lastPathComponent
            if shells.contains(base) || isAgent(path) { continue }
            // Herdr: 셸은 데몬(Herdr Core.app) 아래에서 돌고 화면은 Herdr.app이 그린다
            if path.contains("/herdr-core/") { return AppOrigin(id: "dev.herdr.app", name: "Herdr", path: path) }
            let app = outermostApp(path)
            if isInterpreter(base), app == nil || (app! as NSString).lastPathComponent == "Python.app" {
                guard let script = script(arguments(index)) else { return AppOrigin(id: path, name: base, path: path) }
                if isAgent(script) { continue }  // npm으로 설치한 에이전트
                return AppOrigin(id: script, name: "\(base) · \((script as NSString).lastPathComponent)", path: script)
            }
            if let app {
                let bundle = Bundle(path: app)
                let fallback = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
                let name = ["CFBundleDisplayName", "CFBundleName"].lazy
                    .compactMap { bundle?.object(forInfoDictionaryKey: $0) as? String }.first { !$0.isEmpty }
                return AppOrigin(id: bundle?.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 } ?? app, name: name ?? fallback, path: app)
            }
            return AppOrigin(id: path, name: base, path: path, inheritsTerminal: multiplexers.contains(base))
        }
        return unknown
    }

    static func isAgent(_ path: String) -> Bool {
        let base = ((path as NSString).lastPathComponent as NSString)
        return agents.contains(base as String) || agents.contains(base.deletingPathExtension) || base.hasPrefix("kiro-cli")
            || path.contains("/claude/versions/") || agentPackages.contains { path.contains($0) }
    }

    static func isInterpreter(_ base: String) -> Bool {
        ["node", "bun", "deno", "ruby"].contains(base) || base.lowercased().hasPrefix("python")
    }

    /// 인터프리터 인자에서 스크립트 경로. 절대 경로만 쓴다(상대 경로는 어느 폴더 것인지 모른다).
    /// 한 줄 코드(-c·-e)나 모듈(-m)이면 nil: 인자에 든 코드를 이름으로 남기지 않는다
    static func script(_ arguments: [String]) -> String? {
        for argument in arguments.dropFirst() {
            if ["-c", "-e", "-m", "-p", "--eval", "--print"].contains(argument) { return nil }
            if argument.hasPrefix("-") { continue }
            return argument.hasPrefix("/") ? argument : nil
        }
        return nil
    }

    static func outermostApp(_ path: String) -> String? {
        path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
    }
}

/// 훅이 도는 동안 모은 앱 목록과 앱별 알림 방식. 파일: <상태 폴더>/apps.json
/// {"schema": 1, "defaults": {"permission"?, "stop"?, "message"?},
///  "apps": {<id>: {"name", "path", "last_seen", "permission"?, "stop"?, "message"?}}}.
/// 앱에 방식이 없으면 defaults를, defaults에도 없으면 notify를 따른다
public enum Apps {
    static let schema = 1
    /// notify: 알림과 메뉴, menu: 배너 없이 메뉴에만, ignore: 관여하지 않는다(에이전트나 그 앱이 직접 묻는다)
    public static let modes = ["notify", "menu", "ignore"]
    /// 방식을 따로 고르는 알림 종류. message는 다른 프로그램이 `macagency-cli notify`로 직접 보낸 메시지
    static let settingKinds = kinds + ["message"]
    /// 앱의 방식으로 고르면 기본값을 따른다. 앱 id 자리에 쓰면 기본값 자체를 가리킨다
    public static let inherit = "default"
    static let touchSeconds = 3600.0
    /// 방식을 바꾸지 않은 앱은 이만큼 안 보이면 목록에서 뺀다
    static let keepSeconds = 30.0 * 86400

    static func path(_ ctx: Context) -> String { ctx.stateHome + "/apps.json" }

    private static func read(_ ctx: Context) -> JSONObject {
        guard let data = Files.readJSON(path(ctx))?.object, data["schema"]?.int == schema else { return ["schema": .int(schema)] }
        return data
    }

    static func load(_ ctx: Context) -> JSONObject { read(ctx)["apps"]?.object ?? [:] }

    /// key(apps 또는 defaults)만 바꾸고 나머지는 그대로 둔다
    private static func save(_ key: String, _ value: JSONObject, _ ctx: Context) throws {
        var data = read(ctx)
        data[key] = .object(value)
        try Files.atomicWrite(path(ctx), JSON.object(data).dumps(indent: 2) + "\n")
    }

    private static func chosen(_ value: JSON?) -> String? {
        value?.string.flatMap { modes.contains($0) ? $0 : nil }
    }

    /// 본 앱을 목록에 남긴다. 요청마다 불리므로 새 앱이거나 한 시간이 지났을 때만 쓴다
    static func note(_ origin: AppOrigin, _ ctx: Context) {
        func fresh(_ apps: JSONObject) -> Bool {
            guard let known = apps[origin.id]?.object, known["name"]?.string == origin.name else { return false }
            return Files.now - (known["last_seen"]?.double ?? 0) < touchSeconds
        }
        if fresh(load(ctx)) { return }
        Files.locked(ctx) {
            var apps = load(ctx)
            if fresh(apps) { return }
            var entry = apps[origin.id]?.object ?? [:]
            entry["name"] = .string(origin.name)
            entry["path"] = .string(origin.path)
            entry["last_seen"] = .double(Files.now)
            apps[origin.id] = .object(entry)
            for (id, value) in apps.pairs where !settingKinds.contains(where: { value[$0] != nil }) {
                if Files.now - (value["last_seen"]?.double ?? 0) > keepSeconds { apps[id] = nil }
            }
            try? save("apps", apps, ctx)
        }
    }

    /// 실제로 적용할 방식: 앱에서 고른 값, 없으면 기본값
    static func mode(_ id: String, _ kind: String, _ ctx: Context) -> String {
        let data = read(ctx)
        return chosen(data["apps"]?[id]?[kind]) ?? chosen(data["defaults"]?[kind]) ?? "notify"
    }

    /// 기본값 (화면·CLI용)
    public static func defaults(_ ctx: Context) -> JSON {
        let data = read(ctx)
        var row = JSONObject()
        for kind in settingKinds { row[kind] = .string(chosen(data["defaults"]?[kind]) ?? "notify") }
        return .object(row)
    }

    /// id가 "default"면 기본값을 바꾼다. 앱의 방식을 "default"로 하면 기본값을 따른다
    public static func set(_ id: String, _ kind: String, _ mode: String, _ ctx: Context) throws {
        guard settingKinds.contains(kind) else {
            throw CommandError("알림 종류는 \(settingKinds.joined(separator: ", ")) 중 하나여야 합니다: \(kind)")
        }
        // 직접 보낸 메시지는 대기열에 올리지 않으므로 "메뉴에만"이 없다
        let choices = kind == "message" ? modes.filter { $0 != "menu" } : modes
        let allowed = id == inherit ? choices : [inherit] + choices
        guard allowed.contains(mode) else { throw CommandError("방식은 \(allowed.joined(separator: ", ")) 중 하나여야 합니다: \(mode)") }
        try Files.locked(ctx) {
            if id == inherit {
                var values = read(ctx)["defaults"]?.object ?? [:]
                values[kind] = .string(mode)
                return try save("defaults", values, ctx)
            }
            var apps = load(ctx)
            guard var entry = apps[id]?.object else { throw CommandError("목록에 없는 앱입니다: \(id)") }
            entry[kind] = mode == inherit ? nil : .string(mode)
            apps[id] = .object(entry)
            try save("apps", apps, ctx)
        }
    }

    /// 목록에서 지운다. 그 앱의 훅이 다시 돌면 기본값으로 다시 생긴다
    @discardableResult
    public static func forget(_ id: String, _ ctx: Context) throws -> Bool {
        try Files.locked(ctx) {
            var apps = load(ctx)
            guard apps[id] != nil else { return false }
            apps[id] = nil
            try save("apps", apps, ctx)
            return true
        }
    }

    /// 화면·CLI용 목록 (이름순, 알 수 없음은 맨 뒤)
    public static func state(_ ctx: Context) -> JSON {
        let rows = load(ctx).pairs.map { id, value -> (name: String, id: String, row: JSON) in
            let name = value["name"]?.string ?? ""
            var row: JSONObject = ["id": .string(id), "name": .string(name), "path": value["path"] ?? .string(""),
                                   "last_seen": value["last_seen"] ?? .null]
            for kind in settingKinds {
                row[kind] = .string(chosen(value[kind]) ?? inherit)
            }
            return (name, id, .object(row))
        }
        return .array(rows.sorted {
            if $0.name.isEmpty != $1.name.isEmpty { return $1.name.isEmpty }
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }.map { $0.row })
    }

    /// 번들 id로 설치된 앱의 경로
    static func installed(_ bundle: String) -> String? {
        let urls = LSCopyApplicationURLsForBundleIdentifier(bundle as CFString, nil)?.takeRetainedValue() as? [URL]
        return urls?.first?.path
    }

    /// `notify --from`으로 밝힌 보낸 쪽. 이미 목록에 있으면 그 이름을, 설치된 앱의 번들 id면 앱 이름을 쓴다
    static func sender(_ id: String, _ ctx: Context) -> AppOrigin {
        if let known = load(ctx)[id]?.object {
            return AppOrigin(id: id, name: known["name"]?.string ?? "", path: known["path"]?.string ?? "")
        }
        if let app = installed(id) {
            let found = AppOrigin.resolve([app + "/Contents/MacOS/app"]) { _ in [] }
            return AppOrigin(id: id, name: found.name, path: found.path)
        }
        return AppOrigin(id: id, name: id.hasPrefix("/") ? (id as NSString).lastPathComponent : id, path: "")
    }

    /// 요청에 앱별 방식을 반영한다. 관여하지 않아야 하면 그 이유를 돌려준다.
    /// greeting: + 버튼으로 연 세션의 첫 완료는 메뉴에서 첫 지시를 넣는 유일한 길이라 무시하지 않는다
    static func apply(_ request: inout Request, greeting: Bool, _ ctx: Context) -> String? {
        guard let origin = request.origin else { return nil }
        note(origin, ctx)
        switch mode(origin.id, request.kind, ctx) {
        case "ignore" where !greeting: return "app-ignored"
        case "menu": request.banner = false
        default: break
        }
        return nil
    }
}
