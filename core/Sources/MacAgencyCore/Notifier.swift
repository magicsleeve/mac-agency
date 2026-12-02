import Foundation

/// Swift 알림 앱(AgentNotifier.app) 호출과 출력 해석.
/// v1 출력: allow | always | deny | click | dismissed | timeout | unauthorized | reply:<텍스트(줄바꿈은 \n)>
public enum Notifier {
    public static let protocolVersion = 1

    /// 알림 앱 위치: MACAGENCY_NOTIFIER, 아니면 이 실행 파일 근처
    /// (저장소: <저장소>/notifier/AgentNotifier.app, 내려받은 앱: Contents/Resources/runtime/notifier/AgentNotifier.app)
    public static func path(_ ctx: Context) -> String {
        if let configured = ctx.environment["MACAGENCY_NOTIFIER"], !configured.isEmpty { return ctx.expand(configured) }
        let binary = "AgentNotifier.app/Contents/MacOS/AgentNotifier"
        if let root = ctx.root, FileManager.default.isExecutableFile(atPath: root + "/notifier/" + binary) {
            return root + "/notifier/" + binary
        }
        var directory = URL(fileURLWithPath: ctx.executable).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            for candidate in ["notifier/" + binary, "Resources/runtime/notifier/" + binary, "Helpers/" + binary] {
                let path = directory.appendingPathComponent(candidate).path
                if FileManager.default.isExecutableFile(atPath: path) { return path }
            }
            directory.deleteLastPathComponent()
        }
        return ""
    }

    public static func available(_ ctx: Context) -> Bool {
        let path = path(ctx)
        return !path.isEmpty && access(path, X_OK) == 0
    }

    /// 알림 앱에 미리 등록된 버튼 묶음
    public static func category(_ actions: [String]) -> String {
        let key = ["allow", "always", "deny", "reply"].filter { actions.contains($0) }
        switch key {
        case []: return "none"
        case ["allow", "deny"]: return "yesno"
        case ["allow", "always", "deny"]: return "always"
        case ["reply"]: return "reply"
        default:
            if key.contains("always") { return "always" }
            if key.contains("allow") { return "yesno" }
            return key.contains("reply") ? "reply" : "none"
        }
    }

    static func arguments(_ request: Request, timeout: Double, _ ctx: Context) -> [String] {
        var args = ["--protocol", String(protocolVersion), "--id", Files.newID(),
                    "--title", request.title, "--subtitle", request.subtitle, "--body", request.body,
                    "--buttons", category(request.actions), "--timeout", String(max(1, Int(timeout))),
                    "--lang", I18n.language(ctx)]
        if let bundle = request.targetBundle, !bundle.isEmpty { args += ["--activate", bundle] }
        return args
    }

    /// 알림을 띄운다. detached면 출력을 받지 않는다 (기다리지 않는 알림)
    static func show(_ request: Request, timeout: Double, detached: Bool = false, _ ctx: Context) -> Child? {
        Child.spawn(path(ctx), arguments(request, timeout: timeout, ctx), captureOutput: !detached, newSession: detached,
                    environment: ctx.environment)
    }

    public static func parse(_ output: String) -> HookResult {
        let line = output.pyStrip.pyLines.last ?? ""
        let action: String, text: String
        if let colon = line.firstIndex(of: ":") {
            action = String(line[..<colon])
            text = String(line[line.index(after: colon)...])
        } else {
            action = line
            text = ""
        }
        if ["allow", "always", "deny", "click", "dismissed", "timeout"].contains(action) {
            return HookResult(action, source: "notification")
        }
        if action == "reply" {
            let reply = text.replacingOccurrences(of: "\\n", with: "\n").pyStrip
            return reply.isEmpty ? HookResult("dismissed", source: "notification") : HookResult("reply", text: reply, source: "notification")
        }
        if ["unauthorized", "unsupported-protocol"].contains(action) { return HookResult("error", source: "notification", reason: action) }
        if action.isEmpty { return HookResult("cancelled", source: "notification", reason: "no-output") }
        return HookResult("error", source: "notification", reason: "unknown-output:" + action.scalarPrefix(40))
    }
}
