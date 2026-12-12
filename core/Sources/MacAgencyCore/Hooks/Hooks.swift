import Foundation

/// 이벤트 설치 정보: 훅 timeout(초)과 matcher
public struct EventSpec {
    public let timeout: Int
    public let matcher: String?
    public init(_ timeout: Int, matcher: String? = nil) {
        self.timeout = timeout
        self.matcher = matcher
    }
}

/// 에이전트별·버전별 훅 변환기. 에이전트 입력 ↔ macAgency 프로토콜 변환만 한다.
public protocol HookModule {
    var agent: String { get }
    var name: String { get }
    var minVersion: String { get }
    var maxVersion: String? { get }
    var verified: String { get }
    var protocolVersion: Int { get }
    var configPath: String { get }
    var layout: String { get }
    /// 알림 이벤트
    var events: [(String, EventSpec)] { get }
    /// 알림 없이 세션 상태만 기록하는 이벤트
    var statusEvents: [(String, EventSpec)] { get }

    func toStatus(_ event: String, _ payload: JSONObject) -> (session: String, status: String)?
    /// 모르는 형식이면 PayloadError
    func toRequest(_ event: String, _ payload: JSONObject, _ ctx: Context) throws -> JSON?
    func toOutput(_ event: String, _ payload: JSONObject, _ result: JSONObject, _ ctx: Context) -> JSON?
}

extension HookModule {
    public var protocolVersion: Int { 1 }
    public var statusEvents: [(String, EventSpec)] { [] }
    public func toStatus(_ event: String, _ payload: JSONObject) -> (session: String, status: String)? { nil }

    func timeout(_ event: String) -> Double {
        Double(events.first { $0.0 == event }?.1.timeout ?? 1800)
    }
}

public enum Hooks {
    public static let registry: [String: [HookModule]] = [
        "claude": [ClaudeV2_1()],
        "codex": [CodexV0_172()],
        "copilot": [CopilotV1_0()],
        "antigravity": [AntigravityV1_5()],
        "kiro": [KiroV3()],
    ]
    public static let agents = ["claude", "codex", "copilot", "antigravity", "kiro"]

    /// 'codex/v0_172' 형식의 이름으로 변환기를 찾는다
    public static func load(_ name: String) -> HookModule? {
        let agent = name.split(separator: "/").first.map(String.init) ?? ""
        return registry[agent]?.first { $0.name == name }
    }

    public static func modules(_ agent: String) -> [HookModule] { registry[agent] ?? [] }

    /// 설치된 에이전트 버전을 다루는 변환기. 없으면 nil
    public static func resolve(_ agent: String, _ version: String?) -> HookModule? {
        guard let parsed = Versions.parse(version) else { return nil }
        return modules(agent).first { Versions.inRange(parsed, $0.minVersion, $0.maxVersion) }
    }

    /// 설치할 이벤트 전체: 알림 이벤트 + 상태 이벤트
    public static func installedEvents(_ module: HookModule) -> [(String, EventSpec)] {
        module.events + module.statusEvents.filter { status in !module.events.contains { $0.0 == status.0 } }
    }
}

/// 훅 진입점. 어떤 오류가 나도 결정 없이 끝낸다(fail-open).
public enum HookRunner {
    static let captureKeep = 20

    /// 실제 훅 입력을 저장한다 (state_home/capture 파일이 있을 때만)
    static func capture(_ hook: String, _ event: String, _ payload: JSON, _ ctx: Context) {
        guard Files.exists(ctx.stateHome + "/capture") else { return }
        let directory = ctx.stateHome + "/captures/" + hook.replacingOccurrences(of: "/", with: "-")
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        try? payload.dumps(indent: 2).write(toFile: directory + "/\(event)-\(formatter.string(from: Date())).json",
                                           atomically: true, encoding: .utf8)
        let mine = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
            .filter { $0.hasPrefix(event + "-") && $0.hasSuffix(".json") }.sorted()
        for old in mine.dropLast(captureKeep) { Files.remove(directory + "/" + old) }
    }

    /// stdin 입력을 처리하고 stdout에 낼 내용을 돌려준다 (없으면 nil)
    public static func run(hook: String, event: String, input: Data, _ ctx: Context) -> String? {
        var base: JSONObject = ["hook": .string(hook), "event": .string(event), "outcome": "error", "source": "hook"]
        guard let module = Hooks.load(hook) else {
            base["reason"] = "hook-missing"
            base["detail"] = .string("등록되지 않은 훅 변환기: \(hook)")
            Logs.write(base, ctx)
            return nil
        }
        base["agent"] = .string(module.agent)
        let payload: JSONObject
        do {
            guard let object = try JSON.parse(input).object else { throw JSONParseError(description: "최상위 값이 객체가 아님") }
            payload = object
        } catch {
            base["reason"] = "invalid-json"
            base["detail"] = .string("\(error)")
            Logs.write(base, ctx)
            return nil
        }
        capture(hook, event, .object(payload), ctx)
        // Claude 사용량: 응답을 받은 세션(턴 끝·도구 실행 직후)을 메뉴 막대 앱에 알린다. 앱은 이 세션의 상태표시줄 값을 보여 준다
        if module.agent == "claude", ["stop", "posttooluse"].contains(event.lowercased()),
           let session = payload["session_id"]?.string, !session.isEmpty {
            HubClient.fire(["type": "activity", "agent": "claude", "session": .string(session)], ctx)
        }
        do {
            if module.statusEvents.contains(where: { $0.0 == event }) {
                // 알림 없이 세션 상태만 기록하고 바로 끝낸다 (도구 호출마다 실행될 수 있어 가볍게)
                guard let update = module.toStatus(event, payload) else { return nil }
                let observed = Processes.observedTerminal(event, payload, ctx)
                if update.status == "started" {
                    // + 버튼의 최근 폴더: 세션을 시작한 작업 공간만 (요청의 cwd는 에이전트가 들어간 하위 폴더일 수 있다)
                    if let cwd = payload["cwd"]?.string { Launch.rememberFolder(cwd, ctx) }
                    Launch.link(module.agent, update.session, targetBundle: observed ?? Processes.guessTargetBundle(ctx), ctx)
                    // 에이전트 PID도 기록한다: MCP 서버(pin_session)가 PID로 이 세션을 찾는다. 새 세션은 첫 지시 대기(!)
                    Sessions.setStatus(module.agent, update.session,
                                       Sessions.currentOr(module.agent, update.session, "stop", ctx),
                                       process: Processes.agentPID(ctx), targetBundle: observed, ctx)
                } else {
                    // 도구 호출마다 오는 PostToolUse는 가볍게 넘긴다(PID를 찾지 않음)
                    let light = event.lowercased() == "posttooluse"
                    if light && module.agent == "claude", let tool = payload["tool_name"]?.string, let input = payload["tool_input"] {
                        ToolDone.mark(update.session, tool, input, ctx)  // 승인 대기 중에 터미널에서 실행된 도구 호출
                    }
                    Sessions.setStatus(module.agent, update.session, update.status,
                                       process: light ? nil : Processes.agentPID(ctx), targetBundle: observed,
                                       prompted: event.lowercased().hasPrefix("userprompt"), ctx)
                }
                return nil
            }
            guard let wire = try module.toRequest(event, payload, ctx) else { return nil }
            let request = try ProtocolV1.decode(wire)
            let result = Engine.ask(request, ctx)
            guard let encoded = try ProtocolV1.encode(result).object,
                  let output = module.toOutput(event, payload, encoded, ctx) else { return nil }
            return output.dumps() + "\n"
        } catch let error as PayloadError {
            // 에이전트가 업데이트돼 입력 형식이 바뀌었을 수 있다. 메뉴 막대가 이 기록을 경고로 보여준다
            base["reason"] = "unrecognized-payload"
            base["detail"] = .string(error.description)
            base["keys"] = .array(payload.keys.sorted().prefix(40).map { .string($0) })
        } catch let error as ProtocolError {
            base["reason"] = "protocol-error"
            base["detail"] = .string(error.description)
        } catch {
            base["reason"] = "hook-error"
            base["detail"] = .string("\(type(of: error)): \(error)")
        }
        Logs.write(base, ctx)
        return nil
    }
}
