import Foundation

/// 설치기 (Python install.py). 에이전트 훅 설정 편집, MCP 서버 등록, 상태표시줄, 로그인 시 자동 실행, 점검.
///
/// 설치는 언제나 MacAgency.app 안에서 한다. 훅·MCP·상태표시줄 명령은 ~/Applications/MacAgency.app 안의 실행 파일을 가리킨다:
///   Contents/MacOS/macagency-hook   에이전트 훅
///   Contents/MacOS/macagency-cli    MCP 서버(macagency-cli mcp --agent …)와 상태표시줄 명령(macagency-cli statusline)
/// 설정을 바꾸기 전 원본을 <파일>.<시각>.bak으로 남기고, 다른 훅은 건드리지 않는다.
public struct Installer {
    public static let appLabel = "com.emuggie.macagency.menubar"
    static let marker = "macagency-hook"  // 이 문자열이 든 명령은 macAgency 훅으로 보고 교체·제거한다
    static let claudebar = "claudebar/permission_hook.py"
    static let mcpName = "macagency"
    public static let mcpAgents = ["claude", "codex", "copilot", "kiro", "grok"]  // 상태 훅이 있어 세션을 찾을 수 있는 에이전트
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    public var ctx: Context
    /// 훅·MCP·상태표시줄이 가리킬 앱 (보통 ~/Applications/MacAgency.app)
    public var app: String
    /// 외부 명령 실행: (인자, 시간 제한) → (종료 코드, 출력). 테스트에서 바꾼다
    public var run: ([String], Double) -> (Int32, String)
    let customRunner: Bool

    public init(ctx: Context, app: String? = nil, run: (([String], Double) -> (Int32, String))? = nil) {
        self.ctx = ctx
        self.app = app ?? ctx.home + "/Applications/MacAgency.app"
        self.customRunner = run != nil
        self.run = run ?? Installer.defaultRunner(ctx.environment)
    }

    static func defaultRunner(_ environment: [String: String]) -> ([String], Double) -> (Int32, String) {
        { args, timeout in
            var status: Int32 = -1
            let output = Processes.output(args[0], Array(args.dropFirst()), timeout: timeout, includeErrors: true,
                                          status: &status, environment: environment)
            return (status, output)
        }
    }

    public var installedApp: String { ctx.home + "/Applications/MacAgency.app" }
    public var hookPath: String { app + "/Contents/MacOS/macagency-hook" }
    public var cliPath: String { app + "/Contents/MacOS/macagency-cli" }
    var notifierApp: String { app + "/Contents/Helpers/AgentNotifier.app" }
    public var launchAgentPath: String { ctx.home + "/Library/LaunchAgents/\(Installer.appLabel).plist" }

    // MARK: - 설정 파일 편집

    static func section(_ layout: String) -> String { layout == "named" ? "macagency-notifications" : "hooks" }

    func command(_ module: HookModule, _ event: String) -> String {
        "\(shellQuote(hookPath)) --hook \(module.name) --event \(event)"
    }

    static func handler(_ layout: String, _ command: String, _ spec: EventSpec) -> JSON {
        layout == "flat"
            ? ["type": "command", "command": .string(command), "timeoutSec": .int(spec.timeout)]
            : ["type": "command", "command": .string(command), "timeout": .int(spec.timeout)]
    }

    static func entry(_ layout: String, _ command: String, _ spec: EventSpec) -> JSON {
        if layout == "flat" { return handler(layout, command, spec) }
        if layout == "kiro" { return kiroEntry("macagency", "", command, spec) }
        var group = JSONObject()
        if let matcher = spec.matcher { group["matcher"] = .string(matcher) }
        group["hooks"] = .array([handler(layout, command, spec)])
        return .object(group)
    }

    /// Kiro V3 훅 파일 항목: {"version": "v1", "hooks": [{name, trigger, matcher, action: {type, command}, timeout}]}
    static func kiroEntry(_ name: String, _ event: String, _ command: String, _ spec: EventSpec) -> JSON {
        var item: JSONObject = ["name": .string(event.isEmpty ? name : "\(name)-\(event)"), "trigger": .string(event)]
        if let matcher = spec.matcher { item["matcher"] = .string(matcher) }
        item["action"] = ["type": "command", "command": .string(command)]
        item["timeout"] = .int(spec.timeout)
        return .object(item)
    }

    static func isOurs(_ handler: JSON, _ fragment: String = marker) -> Bool {
        if let action = handler.object?["action"] { return isOurs(action, fragment) }  // Kiro 항목
        guard let command = handler.object?["command"] else { return false }
        return command.pythonStr.contains(fragment)
    }

    /// section의 모든 이벤트에서 fragment가 든 명령을 지운다. 지운 이벤트 이름 목록을 돌려준다
    @discardableResult
    static func removeCommands(_ data: inout JSONObject, _ key: String, _ fragment: String) -> [String] {
        if let list = data[key]?.array {  // Kiro: 항목 배열
            let kept = list.filter { !isOurs($0, fragment) }
            let removed = list.filter { isOurs($0, fragment) }.compactMap { $0["trigger"]?.string }
            data[key] = .array(kept)
            return removed
        }
        guard var section = data[key]?.object else { return [] }
        var removed: [String] = []
        for (event, value) in section.pairs {
            guard let groups = value.array else { continue }
            var kept: [JSON] = []
            for group in groups {
                if var object = group.object, let handlers = object["hooks"]?.array {
                    let remaining = handlers.filter { !isOurs($0, fragment) }
                    if remaining.count != handlers.count { removed.append(event) }
                    if !remaining.isEmpty {
                        object["hooks"] = .array(remaining)
                        kept.append(.object(object))
                    }
                } else if isOurs(group, fragment) {
                    removed.append(event)
                } else {
                    kept.append(group)
                }
            }
            section[event] = kept.isEmpty ? nil : .array(kept)
        }
        data[key] = section.isEmpty ? nil : .object(section)
        return removed
    }

    func applyInstall(_ data: JSONObject, _ module: HookModule) throws -> JSONObject {
        var result = data
        if module.layout == "kiro" {
            if let existing = result["hooks"], existing.array == nil { throw CommandError("\(module.configPath)의 hooks 항목이 배열이 아닙니다") }
            Installer.removeCommands(&result, "hooks", Installer.marker)
            var list = result["hooks"]?.array ?? []
            for (event, spec) in Hooks.installedEvents(module) {
                list.append(Installer.kiroEntry("macagency", event, command(module, event), spec))
            }
            result["version"] = "v1"
            result["hooks"] = .array(list)
            return result
        }
        let key = Installer.section(module.layout)
        if let existing = result[key], existing.object == nil {
            throw CommandError("\(module.configPath)의 \(key) 항목이 객체가 아닙니다")
        }
        Installer.removeCommands(&result, key, Installer.marker)
        var section = result[key]?.object ?? [:]
        for (event, spec) in Hooks.installedEvents(module) {
            guard case .array(var list) = section[event] ?? .array([]) else { throw CommandError("\(key).\(event)가 배열이 아닙니다") }
            list.append(Installer.entry(module.layout, command(module, event), spec))
            section[event] = .array(list)
        }
        result[key] = .object(section)
        if module.layout == "flat" && result["version"] == nil { result["version"] = 1 }
        return result
    }

    static func installedCommands(_ data: JSONObject, _ layout: String) -> [String] {
        var found: [String] = []
        func walk(_ value: JSON) {
            if let object = value.object {
                if isOurs(value), let command = object["command"] { found.append(command.pythonStr) }
                object.pairs.forEach { walk($0.1) }
            } else if let items = value.array {
                items.forEach(walk)
            }
        }
        walk(data[section(layout)] ?? .null)
        return found
    }

    static func readConfig(_ path: String) throws -> JSONObject {
        guard let data = FileManager.default.contents(atPath: path) else { return [:] }
        let value: JSON
        do { value = try JSON.parse(data) } catch { throw CommandError("\(path) 읽기 실패: \(error)") }
        guard let object = value.object else { throw CommandError("\(path) 최상위 값이 객체가 아닙니다") }
        return object
    }

    /// 바뀌었으면 원본을 .bak으로 남기고 쓴다. written | unchanged | would-write
    static func writeConfig(_ path: String, _ data: JSONObject, dryRun: Bool) throws -> String {
        let old = FileManager.default.contents(atPath: path)
        if let old, let parsed = try? JSON.parse(old), parsed == .object(data) { return "unchanged" }
        if dryRun { return "would-write" }
        if let old {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            try old.write(to: URL(fileURLWithPath: path + "." + formatter.string(from: Date()) + ".bak"))
        }
        try Files.atomicWrite(path, JSON.object(data).dumps(indent: 2) + "\n")
        return "written"
    }

    func configPath(_ module: HookModule) -> String { ctx.expand(module.configPath) }

    // MARK: - MCP 서버 등록 (에이전트 자체 CLI로)

    func mcpCLI(_ agent: String, _ binary: String, _ action: String) -> [String] {
        if agent == "kiro" {  // kiro-cli mcp: --name·--command·--args 옵션, get 대신 list(출력에 명령 경로)
            switch action {
            // 범위를 주지 않으면 전역 ~/.kiro/settings/mcp.json(목록의 default)에 쓴다. --scope global은 3.9.0에서도
            // 같은 파일에 썼지만 `mcp list global`에는 보이지 않았다(2026-12-08)
            case "add": return [binary, "mcp", "add", "--name", Installer.mcpName, "--command", cliPath,
                                "--args", #"["mcp", "--agent", "kiro"]"#]
            case "remove": return [binary, "mcp", "remove", "--name", Installer.mcpName]
            default: return [binary, "mcp", "list"]
            }
        }
        if agent == "grok" && action == "get" { return [binary, "mcp", "list"] }  // grok mcp엔 get이 없다 (기본 범위 user: ~/.grok/config.toml)
        let scope = agent == "claude" ? ["--scope", "user"] : []
        switch action {
        case "add": return [binary, "mcp", "add"] + scope + [Installer.mcpName, "--", cliPath, "mcp", "--agent", agent]
        case "remove": return [binary, "mcp", "remove"] + scope + [Installer.mcpName]
        default: return [binary, "mcp", "get", Installer.mcpName]
        }
    }

    func registerMCP(_ agent: String, _ binary: String?, dryRun: Bool) -> String {
        guard Installer.mcpAgents.contains(agent), let binary, !binary.isEmpty else { return "skipped" }
        let current = run(mcpCLI(agent, binary, "get"), 60)
        if current.0 == 0 && current.1.contains(cliPath) { return "unchanged" }
        if dryRun { return "would-register" }
        if current.0 == 0 { _ = run(mcpCLI(agent, binary, "remove"), 60) }  // 같은 이름이 다른 경로로 등록돼 있다 (이전 설치)
        let added = run(mcpCLI(agent, binary, "add"), 60)
        if added.0 != 0 { return "failed: " + added.1.pyStrip.pyLines.suffix(3).joined(separator: "\n") }
        return "registered"
    }

    /// 우리 것(이 앱 또는 이전 버전의 macagency-mcp)일 때만 지운다. 사용자가 같은 이름으로 등록한 다른 서버는 건드리지 않는다
    func unregisterMCP(_ agent: String, _ binary: String?, dryRun: Bool) -> String {
        guard Installer.mcpAgents.contains(agent), let binary, !binary.isEmpty else { return "skipped" }
        let current = run(mcpCLI(agent, binary, "get"), 60)
        guard current.0 == 0, current.1.contains(cliPath) || current.1.contains("macagency-mcp") else { return "absent" }
        if dryRun { return "would-remove" }
        let removed = run(mcpCLI(agent, binary, "remove"), 60)
        return removed.0 == 0 ? "removed" : "failed: " + removed.1.pyStrip.pyLines.suffix(3).joined(separator: "\n")
    }

    // MARK: - 에이전트

    public func installAgent(_ agent: String, dryRun: Bool, replaceClaudebar: Bool, hook: String? = nil) throws -> JSONObject {
        let info = Versions.detect(agent, ctx)
        let module: HookModule
        if let hook {
            guard let found = Hooks.load(hook) else { throw CommandError("등록되지 않은 훅 변환기: \(hook)") }
            guard found.agent == agent else { throw CommandError("--hook \(hook)는 \(agent)용이 아닙니다") }
            module = found
        } else {
            guard info["binary"]?.string != nil else {
                return ["agent": .string(agent), "status": "not-found",
                        "message": .string("\(Versions.binaries[agent] ?? agent) 실행 파일을 찾지 못했습니다")]
            }
            guard let found = Hooks.resolve(agent, info["version"]?.string) else {
                let ranges = Hooks.modules(agent).map { "\($0.name): \($0.minVersion) 이상 \($0.maxVersion ?? "∞") 미만" }
                return ["agent": .string(agent), "status": "unsupported-version", "version": info["version"] ?? .null,
                        "message": .string("이 버전을 다루는 변환기가 없습니다 (\(ranges.joined(separator: ", ")))")]
            }
            module = found
        }
        let path = configPath(module)
        var data = try Installer.readConfig(path)
        var removed: [String] = []
        if agent == "claude" {
            let hooks = data["hooks"]?.object ?? [:]
            let found = ["PermissionRequest", "Stop"].filter { (hooks[$0] ?? .null).dumps().contains(Installer.claudebar) }
            if !found.isEmpty && !replaceClaudebar {
                return ["agent": .string(agent), "status": "refused", "path": .string(path),
                        "message": .string("claudebar 훅(\(found.joined(separator: ", ")))과 알림이 겹칩니다. --replace-claudebar로 교체하세요")]
            }
            if !found.isEmpty { removed = Installer.removeCommands(&data, "hooks", Installer.claudebar).map { "claudebar:" + $0 } }
        }
        let status = try Installer.writeConfig(path, try applyInstall(data, module), dryRun: dryRun)
        let events = Hooks.installedEvents(module).map { $0.0 }.sorted()
        var record = Manifest.load(ctx)
        if !dryRun {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            record["macagency"] = .string(Pending.version)
            record["protocol"] = .int(ProtocolV1.current)
            var agents = record["agents"]?.object ?? [:]
            agents[agent] = ["hook": .string(module.name), "protocol": .int(module.protocolVersion), "config": .string(path),
                             "events": .array(events.map { .string($0) }), "agent_version": info["version"] ?? .null,
                             "binary": info["binary"] ?? .null, "fingerprint": info["fingerprint"] ?? .null,
                             "installed_at": .string(formatter.string(from: Date()))]
            record["agents"] = .object(agents)
            try Manifest.save(record, ctx)
        }
        let mcp = registerMCP(agent, info["binary"]?.string, dryRun: dryRun)
        if !dryRun, var agents = record["agents"]?.object, var entry = agents[agent]?.object {
            entry["mcp"] = .string(mcp)
            agents[agent] = .object(entry)
            record["agents"] = .object(agents)
            try Manifest.save(record, ctx)
        }
        return ["agent": .string(agent), "status": .string(status), "path": .string(path), "hook": .string(module.name),
                "version": info["version"] ?? .null, "verified": .string(module.verified),
                "events": .array(events.map { .string($0) }), "removed": .array(removed.map { .string($0) }), "mcp": .string(mcp)]
    }

    public func uninstallAgent(_ agent: String, dryRun: Bool) throws -> JSONObject {
        var paths = Set(Hooks.modules(agent).map(configPath))
        var record = Manifest.load(ctx)
        var agents = record["agents"]?.object ?? [:]
        let entry = agents[agent]?.object ?? [:]
        if let config = entry["config"]?.string { paths.insert(config) }
        var results: [JSON] = []
        for path in paths.sorted() {
            let data = try Installer.readConfig(path)
            var updated = data
            for key in ["hooks", "macagency-notifications"] { Installer.removeCommands(&updated, key, Installer.marker) }
            if JSON.object(updated) == ["version": 1] && (path as NSString).lastPathComponent == "macagency.json" { updated = [:] }
            // Kiro: 우리 파일에 남은 훅이 없으면 파일을 지운다 (빈 파일은 Kiro가 형식 오류로 본다)
            // Grok: 우리 훅을 지워 아무것도 남지 않았으면 파일을 지운다 (빈 파일·{}도 Grok은 받지만 남길 이유가 없다)
            let emptyHooks = updated["hooks"]?.array?.isEmpty == true || (updated.keys.isEmpty && !data.keys.isEmpty)
            if emptyHooks && (path as NSString).lastPathComponent == "macagency.json" {
                if dryRun || !Files.exists(path) {
                    results.append(["path": .string(path), "status": .string(Files.exists(path) ? "would-remove" : "absent")])
                } else {
                    Files.remove(path)
                    results.append(["path": .string(path), "status": "written"])
                }
                continue
            }
            let status = Files.exists(path) ? try Installer.writeConfig(path, updated, dryRun: dryRun) : "absent"
            results.append(["path": .string(path), "status": .string(status)])
        }
        // 설치할 때 기록한 실행 파일로 MCP 등록을 지운다 (설치 기록이 없으면 건드리지 않는다)
        let mcp = unregisterMCP(agent, entry["binary"]?.string, dryRun: dryRun)
        if !dryRun && agents[agent] != nil {
            agents[agent] = nil
            record["agents"] = .object(agents)
            try Manifest.save(record, ctx)
        }
        return ["agent": .string(agent), "results": .array(results), "mcp": .string(mcp)]
    }

    // MARK: - 상태표시줄 (Claude 사용량)

    var statuslineCommand: String { shellQuote(cliPath) + " statusline" }

    static func isOurStatusline(_ value: JSON?) -> Bool {
        guard let command = value?.object?["command"]?.pythonStr else { return false }
        return command.contains("macagency-statusline") || command.contains("macagency-cli statusline")
            || command.contains("/MacAgency.app/Contents/MacOS/")
    }

    public func statusline(_ operation: String, dryRun: Bool) throws -> JSONObject {
        let path = ctx.home + "/.claude/settings.json"
        var data = try Installer.readConfig(path)
        let current = data["statusLine"]
        let ours = Installer.isOurStatusline(current)
        if operation == "install" {
            if let current, current.truthy, !ours {
                throw CommandError("이미 다른 상태표시줄이 있습니다: \(current.dumps())")
            }
            data["statusLine"] = ["type": "command", "command": .string(statuslineCommand)]
        } else {
            guard ours else { return ["operation": .string(operation), "status": "not-installed", "path": .string(path)] }
            data["statusLine"] = nil
        }
        return ["operation": .string(operation), "status": .string(try Installer.writeConfig(path, data, dryRun: dryRun)),
                "path": .string(path)]
    }

    // MARK: - 메뉴 막대 앱 (~/Applications, 로그인 시 자동 실행)

    static func isOurApp(_ bundle: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: bundle + "/Contents/Info.plist"),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        return plist["CFBundleIdentifier"] as? String == appLabel
    }

    static func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    /// source 앱을 ~/Applications로 복사한다. 그 자리에 다른 앱이 있으면 덮어쓰지 않는다
    func copyApp(from source: String) throws {
        let target = installedApp
        if Installer.resolved(source) == Installer.resolved(target) { return }
        if Files.exists(target) && !Installer.isOurApp(target) {
            throw CommandError("\(target)에 다른 앱이 있습니다 — 옮긴 뒤 다시 실행")
        }
        if Files.exists(target) { try FileManager.default.removeItem(atPath: target) }
        try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // ditto: 코드 서명·확장 속성을 그대로 복사한다
        let copied = run(["/usr/bin/ditto", source, target], 120)
        if copied.0 != 0 { throw CommandError("앱을 복사하지 못했습니다: \(copied.1.pyStrip)") }
    }

    func removeApp() {
        if Files.exists(installedApp) && Installer.isOurApp(installedApp) { try? FileManager.default.removeItem(atPath: installedApp) }
    }

    var launchAgentPlist: String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(Installer.appLabel)</string>
            <key>ProgramArguments</key><array><string>\(installedApp)/Contents/MacOS/MacAgency</string></array>
            <key>RunAtLoad</key><true/>
            <key>LimitLoadToSessionType</key><string>Aqua</string>
        </dict>
        </plist>

        """
    }

    var domain: String { "gui/\(getuid())" }

    /// LaunchAgent를 내렸다가 다시 올린다(앱 재시작). kickstart -k는 쓰지 않는다: launchd가 등록 때의 ad-hoc 서명을
    /// 기억하고 있어 새로 빌드한 앱의 첫 실행이 Launch Constraint Violation으로 막힌다
    func reload() -> Bool {
        _ = run(["/bin/launchctl", "bootout", "\(domain)/\(Installer.appLabel)"], 30)
        for _ in 0..<10 {  // bootout이 끝나기 전엔 bootstrap이 실패할 수 있다
            if run(["/bin/launchctl", "bootstrap", domain, launchAgentPath], 30).0 == 0 { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return false
    }

    /// 메뉴 막대 앱을 ~/Applications에 복사하고, 로그인 시 자동 실행하고, 지금 실행한다
    public func appOperation(_ operation: String, dryRun: Bool, source: String? = nil) throws -> JSONObject {
        let path = launchAgentPath
        func result(_ status: String) -> JSONObject { ["operation": .string(operation), "status": .string(status), "path": .string(path)] }
        let source = source ?? app
        switch operation {
        case "restart":
            guard Files.exists(path) else { return result("not-installed") }
            if dryRun { return result("would-restart") }
            try copyApp(from: source)
            return result(reload() ? "restarted" : "failed")
        case "install":
            guard Files.exists(source + "/Contents/MacOS/MacAgency") else { throw CommandError("앱이 없습니다: \(source)") }
            let content = launchAgentPlist
            if (try? String(contentsOfFile: path, encoding: .utf8)) == content && Files.exists(installedApp)
                && Installer.resolved(source) == Installer.resolved(installedApp) {
                return result("unchanged")
            }
            if dryRun { return result("would-write") }
            try copyApp(from: source)
            try Files.atomicWrite(path, content)
            _ = reload()
            return result("installed")
        default:
            guard Files.exists(path) else { return result("not-installed") }
            if dryRun { return result("would-remove") }
            _ = run(["/bin/launchctl", "bootout", "\(domain)/\(Installer.appLabel)"], 30)
            Files.remove(path)
            removeApp()
            return result("removed")
        }
    }

    // MARK: - 한 번에 설치 (앱의 [설치], macagency setup)

    static let mcpText = ["registered": "등록함", "unchanged": "이미 등록됨", "would-register": "등록 예정"]
    static let statusText = ["written": "설치함", "unchanged": "이미 설치됨", "would-write": "설치 예정",
                             "installed": "설치하고 실행함", "restarted": "다시 시작함"]

    /// GUI 앱에서 실행되면 PATH가 짧아 node 기반 에이전트(codex, copilot)의 --version·mcp 명령이 실패한다.
    /// 사용자의 로그인 셸 PATH를 가져와 쓴다
    mutating func useLoginPath() {
        let shell = ctx.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let found = run([shell, "-lic", "printf \"__PATH__%s\" \"$PATH\""], 15).1
        guard let range = found.range(of: "__PATH__", options: .backwards) else { return }
        let login = String(found[range.upperBound...]).pyStrip
        if !login.isEmpty {
            ctx.environment["PATH"] = login + ":" + (ctx.environment["PATH"] ?? "")
            if !customRunner { run = Installer.defaultRunner(ctx.environment) }  // 에이전트 명령도 이 PATH로
        }
    }

    /// 내려받은 앱(source)을 ~/Applications에 복사하고 훅·MCP·자동 실행·(Claude 사용량)을 설치한 뒤 점검한다.
    /// 이미 설치된 앱에서 다시 실행하면 업데이트(자동 실행이 있으면 새 앱으로 다시 시작)다. 모두 성공하면 true
    public mutating func setup(from source: String, statusline withStatusline: Bool, emit: (String) -> Void) -> Bool {
        func step(_ mark: String, _ subject: String, _ message: String) {
            emit("\(mark) \(subject.padding(toLength: max(10, subject.count), withPad: " ", startingAt: 0)) \(message)")
        }
        app = installedApp
        do {
            try copyApp(from: source)
            // 사용자가 이미 [그래도 열기]로 허용한 앱이다. 안의 알림 앱이 따로 막히지 않게 "인터넷에서 받음" 표시를 지운다
            _ = run(["/usr/bin/xattr", "-dr", "com.apple.quarantine", installedApp], 60)
            step("✓", "앱 복사", installedApp)
        } catch {
            step("✗", "앱 복사", "\(error)")
            return false
        }
        useLoginPath()
        _ = run([Installer.lsregister, "-f", notifierApp], 30)  // 알림 센터가 앱 이름·아이콘을 읽게
        let operation = Files.exists(launchAgentPath) ? "restart" : "install"
        return installSteps(statusline: withStatusline, appOperation: operation, step: step, emit: emit)
    }

    func installSteps(statusline withStatusline: Bool, appOperation operation: String, step: (String, String, String) -> Void,
                      emit: (String) -> Void) -> Bool {
        var ok = true
        var found = false
        for agent in Hooks.agents {
            let result: JSONObject
            do {
                result = try installAgent(agent, dryRun: false, replaceClaudebar: false)
            } catch {
                ok = false
                step("✗", agent, "\(error)")
                continue
            }
            let status = result["status"]?.string ?? ""
            if status == "not-found" {
                step("·", agent, "설치돼 있지 않아 건너뜀")
                continue
            }
            found = true
            if status == "refused" || status == "unsupported-version" {
                ok = false
                step("✗", agent, result["message"]?.string ?? status)
                continue
            }
            step("✓", agent, "\(result["version"]?.pythonStr ?? "?"), 변환기 \(result["hook"]?.pythonStr ?? "") — \(Installer.statusText[status] ?? status)")
            let mcp = result["mcp"]?.string ?? "skipped"
            if mcp.hasPrefix("failed") {
                step("⚠", agent, "MCP 서버(세션 고정) 등록 실패 — " + mcp.dropFirst("failed: ".count))
            } else if mcp != "skipped" {
                step("✓", agent, "MCP 서버(세션 고정) — \(Installer.mcpText[mcp] ?? mcp)")
            }
        }
        if !found {
            ok = false
            step("✗", "에이전트", "지원하는 에이전트를 찾지 못했습니다 (Claude Code, Codex CLI, Copilot CLI, Antigravity CLI, Kiro CLI, Grok CLI)")
        }
        do {
            let status = try appOperation(operation, dryRun: false, source: installedApp)["status"]?.string ?? ""
            step("✓", "메뉴 막대", Installer.statusText[status] ?? status)
        } catch {
            ok = false
            step("✗", "메뉴 막대", "\(error)")
        }
        if withStatusline {
            do {
                let status = try statusline("install", dryRun: false)["status"]?.string ?? ""
                step("✓", "Claude 사용량", "상태표시줄 " + (Installer.statusText[status] ?? status))
            } catch {
                step("⚠", "Claude 사용량", "\(error)")  // 다른 상태표시줄이 있으면 건드리지 않고 넘어간다
            }
        } else {
            step("·", "Claude 사용량", "건너뜀")
        }
        let marks = ["ok": "✓", "info": "·", "warn": "⚠", "error": "✗"]
        for check in doctor() where ["warn", "error"].contains(check.level) {
            step(marks[check.level] ?? "·", check.subject, check.message)
            if check.level == "error" { ok = false }
        }
        if ok {
            emit("")
            emit("끝났습니다. 첫 알림이 뜨면 AgentNotifier 알림을 허용하고, 시스템 설정 → 알림 → AgentNotifier에서")
            emit("스타일을 '알림'으로 바꾸세요. 이미 실행 중인 에이전트 세션은 다시 시작해야 적용됩니다.")
        }
        return ok
    }

    /// 설치한 것을 모두 지운다: 훅·MCP, (우리 것이면) 상태표시줄, 자동 실행, ~/Applications의 앱. 설정·기록은 남긴다
    public mutating func remove(emit: (String) -> Void) {
        useLoginPath()
        for agent in Hooks.agents {
            guard let result = try? uninstallAgent(agent, dryRun: false) else { continue }
            let changed = (result["results"]?.array ?? []).filter { $0["status"]?.string == "written" }.compactMap { $0["path"]?.string }
            if !changed.isEmpty { emit("✓ \(agent) 훅 제거 (\(changed.joined(separator: ", ")))") }
        }
        if (try? statusline("uninstall", dryRun: false))?["status"]?.string == "written" { emit("✓ Claude 사용량 상태표시줄 연결 해제") }
        // 이 명령을 부른 메뉴 막대 앱이 자동 실행(launchd)으로 떠 있을 수 있다. 파일을 먼저 지우고 마지막에 내린다
        Files.remove(launchAgentPath)
        removeApp()
        emit("✓ 메뉴 막대 자동 실행과 ~/Applications의 앱 제거")
        _ = run(["/bin/launchctl", "bootout", "\(domain)/\(Installer.appLabel)"], 30)
    }

    // MARK: - 점검

    public struct Check {
        public let level: String  // ok | info | warn | error
        public let subject: String
        public let message: String
    }

    public func doctor() -> [Check] {
        var checks: [Check] = []
        func add(_ level: String, _ subject: String, _ message: String) { checks.append(Check(level: level, subject: subject, message: message)) }
        let notifier = notifierApp + "/Contents/MacOS/AgentNotifier"
        if FileManager.default.isExecutableFile(atPath: notifier) {
            let out = run([notifier, "--protocol-info"], 5).1.pyStrip
            if out == String(Notifier.protocolVersion) {
                add("ok", "알림 앱", "프로토콜 v\(out)")
            } else {
                add("error", "알림 앱", "프로토콜이 맞지 않습니다('\(out)', 필요 v\(Notifier.protocolVersion)) — MacAgency를 다시 설치")
            }
        } else {
            add("error", "알림 앱", "없음 (\(notifierApp)) — MacAgency를 다시 설치")
        }
        let record = Manifest.load(ctx)
        if let installed = record["macagency"]?.string, installed != Pending.version {
            add("warn", "macAgency", "설치 기록은 \(installed), 현재 \(Pending.version) — 다시 설치 권장")
        }
        let agents = record["agents"]?.object ?? [:]
        for agent in Hooks.agents {
            let info = Versions.detect(agent, ctx)
            guard let entry = agents[agent]?.object else {
                if let version = info["version"]?.string ?? (info["binary"]?.string != nil ? "?" : nil) {
                    add("info", agent, "미설치 (현재 \(version), 맞는 변환기: \(Hooks.resolve(agent, version)?.name ?? "없음"))")
                }
                continue
            }
            guard let module = Hooks.load(entry["hook"]?.string ?? "") else {
                add("error", agent, "변환기 \(entry["hook"]?.pythonStr ?? "")가 없습니다 — 다시 설치")
                continue
            }
            let config = (try? Installer.readConfig(entry["config"]?.string ?? configPath(module))) ?? [:]
            let commands = Installer.installedCommands(config, module.layout)
            let missing = Hooks.installedEvents(module).map { $0.0 }.filter { !commands.contains(command(module, $0)) }
            if !missing.isEmpty { add("error", agent, "설정에 훅이 없습니다: \(missing.joined(separator: ", ")) — 다시 설치") }
            guard info["binary"]?.string != nil else {
                add("warn", agent, "실행 파일을 찾지 못했습니다")
                continue
            }
            let version = info["version"]?.string
            if let parsed = Versions.parse(version) {
                if !Versions.inRange(parsed, module.minVersion, module.maxVersion) {
                    let better = Hooks.resolve(agent, version)
                    add("error", agent, "현재 \(version ?? "?")는 \(module.name) 범위(\(module.minVersion) 이상 \(module.maxVersion ?? "∞") 미만) 밖입니다 — "
                        + (better.map { "다시 설치하면 \($0.name)로 바뀝니다" } ?? "형식 확인 후 새 변환기 추가 필요"))
                } else if version != module.verified {
                    add("warn", agent, "현재 \(version ?? "?"), 변환기는 \(module.verified)에서 확인됨 — 범위 안이지만 실제 동작 확인 권장")
                } else {
                    add("ok", agent, "\(version ?? "?"), 변환기 \(module.name) (확인된 버전)")
                }
            } else {
                add("warn", agent, "버전을 읽지 못했습니다")
            }
            if info["fingerprint"] != entry["fingerprint"] && info["version"] == entry["agent_version"] {
                add("info", agent, "실행 파일이 바뀌었지만 버전은 같습니다 — 다시 설치하면 경고가 사라집니다")
            }
        }
        add(Files.exists(launchAgentPath) ? "ok" : "info", "메뉴 막대",
            Files.exists(launchAgentPath) ? "로그인 시 자동 실행 등록됨" : "미설치")
        let statusLine = (try? Installer.readConfig(ctx.home + "/.claude/settings.json"))?["statusLine"]
        add(Installer.isOurStatusline(statusLine) ? "ok" : "info", "Claude 사용량",
            Installer.isOurStatusline(statusLine) ? "상태표시줄 연결됨" : "미연결")
        return checks
    }
}
