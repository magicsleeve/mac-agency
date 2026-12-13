import Foundation

/// payload[key]가 참인 값이면 그 문자열, 아니면 ""
func stringField(_ payload: JSONObject, _ key: String) -> String {
    guard let value = payload[key], value.truthy else { return "" }
    return value.pythonStr
}

/// Codex CLI 0.172 훅 변환기.
/// PermissionRequest가 Codex 자체 승인 프롬프트보다 먼저 실행되는지 확인되지 않아,
/// 대상 앱을 보고 있으면 알림 없이 바로 넘기고(skip), 알림 중 돌아오면 거둔다.
public struct CodexV0_172: HookModule {
    public let agent = "codex"
    public let name = "codex/v0_172"
    public let minVersion = "0.172"
    public let maxVersion: String? = "1.0"
    public let verified = "0.172.0"
    public let configPath = "~/.codex/hooks.json"
    public let layout = "grouped"
    public let events = [("PermissionRequest", EventSpec(1800, matcher: "*")), ("Stop", EventSpec(1800, matcher: "*"))]
    public let statusEvents = [("SessionStart", EventSpec(10, matcher: "*")), ("UserPromptSubmit", EventSpec(10)),
                               ("PostToolUse", EventSpec(10, matcher: "*"))]
    public let label = "Codex"
    static let decidable = ["Bash", "apply_patch"]

    public init() {}

    public func toStatus(_ event: String, _ payload: JSONObject) -> (session: String, status: String)? {
        sessionStatus(event, payload, end: nil)
    }

    public func toRequest(_ event: String, _ payload: JSONObject, _ ctx: Context) throws -> JSON? {
        let cwd = stringField(payload, "cwd")
        let common: [(String, JSON?)] = [("session", .string(stringField(payload, "session_id"))), ("focus", "skip"),
                                         ("cancel_on_focus", true), ("timeout", .double(waitSeconds(event)))]
        if event == "PermissionRequest" {
            guard let tool = payload["tool_name"]?.string, !tool.isEmpty, let input = payload["tool_input"] else {
                throw PayloadError("PermissionRequest에 tool_name/tool_input이 없습니다")
            }
            let (subtitle, body) = Summary.summarizeTool(tool, input, ctx)
            let actions = Self.decidable.contains(tool) || tool.hasPrefix("mcp__") ? ["allow", "deny"] : []
            return permissionRequest(cwd: cwd, subtitle: subtitle, body: body, detail: Summary.toolDetail(tool, input), [
                ("actions", .array(actions.map { .string($0) })), ("log", ["hook": .string(name), "tool": .string(tool)]),
            ] + common, ctx)
        }
        if event == "Stop" {
            return stopRequest(cwd: cwd, message: stringField(payload, "last_assistant_message"), [
                ("actions", ["reply"]), ("log", ["hook": .string(name)]),
            ] + common, ctx)
        }
        return nil
    }

    public func toOutput(_ event: String, _ payload: JSONObject, _ result: JSONObject, _ ctx: Context) -> JSON? {
        let outcome = result["outcome"]?.string ?? ""
        if event == "PermissionRequest" && (outcome == "allow" || outcome == "deny") {
            return decisionOutput(behavior: outcome, eventName: event, ctx)
        }
        return event == "Stop" ? replyOutput(result) : nil
    }
}

/// GitHub Copilot CLI 1.0.x 훅 변환기 (알림 전용).
/// 결정 응답 형식이 문서화돼 있지 않아 알림만 띄우고 기다리지 않는다.
public struct CopilotV1_0: HookModule {
    public let agent = "copilot"
    public let name = "copilot/v1_0"
    public let minVersion = "1.0"
    public let maxVersion: String? = "2.0"
    public let verified = "1.0.117"
    public let configPath = "~/.copilot/hooks/macagency.json"
    public let layout = "flat"
    public let events = [("permissionRequest", EventSpec(30)), ("agentStop", EventSpec(30))]
    public let statusEvents = [("sessionStart", EventSpec(10)), ("userPromptSubmitted", EventSpec(10)),
                               ("postToolUse", EventSpec(10)), ("sessionEnd", EventSpec(10))]
    public let label = "Copilot"

    public init() {}

    public func toStatus(_ event: String, _ payload: JSONObject) -> (session: String, status: String)? {
        sessionStatus(event, payload, sessionKey: "sessionId", start: "sessionStart", end: "sessionEnd")
    }

    static func arguments(_ value: JSON?) -> JSON? {
        if let text = value?.string { return (try? JSON.parse(text)) ?? value }  // toolArgs가 JSON 문자열로 올 수 있다
        return value
    }

    static func eventsPath(_ payload: JSONObject, _ ctx: Context) -> String {
        if let path = payload["transcriptPath"]?.string, !path.isEmpty { return path }
        guard let session = payload["sessionId"]?.string, !session.isEmpty, !session.contains("/"), !session.hasPrefix(".") else {
            return ""
        }
        let home = ctx.environment["COPILOT_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? ctx.home + "/.copilot"
        return home + "/session-state/\(session)/events.jsonl"
    }

    /// 이번 사용자 메시지 이후의 기록을 최근 것부터
    static func thisTurn(_ path: String) -> [(String?, JSONObject)] {
        guard let lines = Files.tailLines(path, maxBytes: Hooks.tailBytes) else { return [] }
        var records: [(String?, JSONObject)] = []
        for line in lines.reversed() {
            guard let record = (try? JSON.parse(line))?.object else { continue }
            if record["type"]?.string == "user.message" { break }
            records.append((record["type"]?.string, record["data"].flatMap { $0.truthy ? $0.object : nil } ?? [:]))
        }
        return records
    }

    /// 같은 도구·같은 입력으로 시작된 실행 기록의 description
    static func toolDescription(_ path: String, _ tool: String, _ input: JSONObject) -> String {
        guard !path.isEmpty else { return "" }
        for (kind, data) in thisTurn(path) {
            guard kind == "tool.execution_start", data["toolName"]?.string == tool, let arguments = data["arguments"]?.object else {
                continue
            }
            if input.pairs.allSatisfy({ key, value in (arguments[key] ?? .null) == value }) {
                return arguments["description"].flatMap { $0.truthy ? $0.pythonStr : nil } ?? ""
            }
        }
        return ""
    }

    static func lastMessage(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        for (kind, data) in thisTurn(path) {
            if kind == "assistant.message", let content = data["content"]?.string, !content.pyStrip.isEmpty { return content }
        }
        return ""
    }

    public func toRequest(_ event: String, _ payload: JSONObject, _ ctx: Context) throws -> JSON? {
        let cwd = stringField(payload, "cwd")
        let common: [(String, JSON?)] = [("session", .string(stringField(payload, "sessionId"))), ("focus", "skip"), ("wait", false)]
        if event == "permissionRequest" {
            guard let tool = payload["toolName"]?.string, !tool.isEmpty else { throw PayloadError("permissionRequest에 toolName이 없습니다") }
            // 실제 입력은 toolInput. 문서의 toolArgs(JSON 문자열일 수 있음)도 받는다
            let raw = payload["toolInput"] != nil ? payload["toolInput"] : Self.arguments(payload["toolArgs"])
            guard var input = raw?.object else { throw PayloadError("permissionRequest에 toolInput이 없습니다") }
            if !(input["description"]?.truthy ?? false) {
                let description = Self.toolDescription(Self.eventsPath(payload, ctx), tool, input)
                if !description.isEmpty { input["description"] = .string(description) }
            }
            let (subtitle, body) = Summary.summarizeTool(tool, .object(input), ctx)
            return permissionRequest(cwd: cwd, subtitle: subtitle + I18n.t("click_to_open", ctx), body: body,
                                     detail: Summary.toolDetail(tool, .object(input)),
                                     [("log", ["hook": .string(name), "tool": .string(tool)])] + common, ctx)
        }
        if event == "agentStop" {
            var message = stringField(payload, "lastAssistantMessage")
            if message.isEmpty { message = Self.lastMessage(Self.eventsPath(payload, ctx)) }
            return stopRequest(cwd: cwd, message: message, [("log", ["hook": .string(name)])] + common, ctx)
        }
        return nil
    }

    public func toOutput(_ event: String, _ payload: JSONObject, _ result: JSONObject, _ ctx: Context) -> JSON? { nil }
}

/// Kiro CLI 3.x(V3 엔진) 훅 변환기. 훅은 ~/.kiro/hooks/macagency.json 파일 하나에 둔다(layout "kiro").
/// PermissionRequest(3.4+)는 정책상 승인이 필요한 호출에만 실행되고, Kiro 자체 승인 프롬프트는 훅이 끝난 뒤에 뜬다
/// (2026-12-08, 3.8.1 실측: 훅 종료 0.02초 뒤 프롬프트). 그래서 터미널을 보고 있으면 바로 넘기고(skip),
/// 알림 중 돌아오면 거두고 넘긴다(handoff). 결정 형식은 문서 기준: hookSpecificOutput.decision.behavior allow|deny.
/// Stop 입력에는 마지막 메시지가 없다(session_id·cwd·running_jobs). Kiro가 훅보다 먼저 남기는
/// ~/.kiro/sessions/<작업공간>/<session_id>/messages.jsonl의 마지막 assistant 기록에서 읽는다.
/// 답장은 {"decision":"block","reason":…}로 넘긴다(문서엔 SubagentStop만 있어 실측으로 확인 중).
public struct KiroV3: HookModule {
    public let agent = "kiro"
    public let name = "kiro/v3"
    public let minVersion = "3.4"
    public let maxVersion: String? = "4.0"
    public let verified = "3.8.1"
    public let configPath = "~/.kiro/hooks/macagency.json"
    public let layout = "kiro"
    public let events = [("PermissionRequest", EventSpec(1800, matcher: "*")), ("Stop", EventSpec(1800))]
    public let statusEvents = [("SessionStart", EventSpec(10)), ("UserPromptSubmit", EventSpec(10)),
                               ("PostToolUse", EventSpec(10, matcher: "*")), ("SessionEnd", EventSpec(10))]
    public let label = "Kiro"

    public init() {}

    public func toStatus(_ event: String, _ payload: JSONObject) -> (session: String, status: String)? {
        sessionStatus(event, payload)
    }

    /// 세션 기록 파일. 작업 공간 폴더 이름(해시)을 몰라 sessions 아래 폴더마다 찾는다
    static func messagesPath(_ session: String, _ ctx: Context) -> String? {
        guard !session.isEmpty, !session.contains("/"), !session.hasPrefix(".") else { return nil }
        let root = ctx.home + "/.kiro/sessions"
        for folder in listDirectory(root) {
            let path = root + "/" + folder + "/" + session + "/messages.jsonl"
            if Files.exists(path) { return path }
        }
        return nil
    }

    /// 마지막 assistant 기록의 내용: {"payload": {"type": "assistant", "content": "…", "operationType": "Say"}}
    static func lastMessage(_ path: String?) -> String {
        guard let path, let lines = Files.tailLines(path, maxBytes: Hooks.tailBytes) else { return "" }
        for line in lines.reversed() where line.contains("\"assistant\"") {
            guard let payload = (try? JSON.parse(line))?["payload"]?.object, payload["type"]?.string == "assistant",
                  let content = payload["content"]?.string, !content.pyStrip.isEmpty else { continue }
            return content
        }
        return ""
    }

    public func toRequest(_ event: String, _ payload: JSONObject, _ ctx: Context) throws -> JSON? {
        let cwd = stringField(payload, "cwd")
        let session = stringField(payload, "session_id")
        let common: [(String, JSON?)] = [("session", .string(session)), ("focus", "skip"), ("cancel_on_focus", true),
                                         ("timeout", .double(waitSeconds(event)))]
        if event == "PermissionRequest" {
            guard let tool = payload["tool_name"]?.string, !tool.isEmpty, let input = payload["tool_input"] else {
                throw PayloadError("PermissionRequest에 tool_name/tool_input이 없습니다")
            }
            let (subtitle, body) = Summary.summarizeTool(tool, input, ctx)
            return permissionRequest(cwd: cwd, subtitle: subtitle, body: body, detail: Summary.toolDetail(tool, input), [
                ("actions", ["allow", "deny"]),
                // 훅이 끝나야 Kiro 프롬프트가 뜬다: 넘길 때 메뉴에 "터미널에서 답하세요" 카드를 남긴다
                ("handoff", true),
                ("log", ["hook": .string(name), "tool": .string(tool),
                         "capability": payload["permission"]?["capability"] ?? .null]),
            ] + common, ctx)
        }
        if event == "Stop" {
            return stopRequest(cwd: cwd, message: Self.lastMessage(Self.messagesPath(session, ctx)), [
                ("actions", ["reply"]), ("log", ["hook": .string(name)]),
            ] + common, ctx)
        }
        return nil
    }

    public func toOutput(_ event: String, _ payload: JSONObject, _ result: JSONObject, _ ctx: Context) -> JSON? {
        let outcome = result["outcome"]?.string ?? ""
        if event == "Stop" { return replyOutput(result) }
        guard event == "PermissionRequest", outcome == "allow" || outcome == "deny" else { return nil }
        return decisionOutput(behavior: outcome, eventName: nil, ctx)  // Kiro 문서 형식엔 hookEventName이 없다
    }
}

/// Antigravity CLI(agy) 1.5.x 훅 변환기.
/// PreToolUse는 권한이 필요 없는 호출에도 매번 실행돼 등록하지 않는다(events에 없음). 변환만 지원한다.
public struct AntigravityV1_5: HookModule {
    public let agent = "antigravity"
    public let name = "antigravity/v1_5"
    public let minVersion = "1.5"
    public let maxVersion: String? = "2.0"
    public let verified = "1.5.18"
    public let configPath = "~/.gemini/config/hooks.json"
    public let layout = "named"
    public let events = [("Stop", EventSpec(1800))]
    public let label = "Antigravity"

    public init() {}

    static func cwd(_ payload: JSONObject) -> String {
        guard let paths = payload["workspacePaths"], paths.truthy else { return "" }
        return paths.array?.first?.string ?? ""
    }

    public func toRequest(_ event: String, _ payload: JSONObject, _ ctx: Context) throws -> JSON? {
        let cwd = Self.cwd(payload)
        let common: [(String, JSON?)] = [("session", .string(stringField(payload, "conversationId"))),
                                         ("focus", "skip"), ("cancel_on_focus", true), ("timeout", .double(waitSeconds(event)))]
        if event == "PreToolUse" {
            guard let call = payload["toolCall"]?.object, let tool = call["name"]?.string else {
                throw PayloadError("PreToolUse에 toolCall.name이 없습니다")
            }
            let arguments = call["args"].flatMap { $0.truthy ? $0 : nil } ?? .object([:])
            let (subtitle, body) = Summary.summarizeTool(tool, arguments, ctx)
            return permissionRequest(cwd: cwd, subtitle: subtitle, body: body, detail: Summary.toolDetail(tool, arguments), [
                ("actions", ["allow", "deny"]), ("log", ["hook": .string(name), "tool": .string(tool)]),
            ] + common, ctx)
        }
        if event == "Stop" {
            // 입력에 마지막 메시지가 없다
            return ProtocolV1.request("stop", agent, Summary.title(label, cwd, I18n.t("task_done", ctx)), I18n.t("finished", ctx), [
                ("subtitle", .string(I18n.t("task_done", ctx))), ("actions", ["reply"]), ("cwd", .string(cwd)),
                ("log", ["hook": .string(name)]),
            ] + common)
        }
        return nil
    }

    public func toOutput(_ event: String, _ payload: JSONObject, _ result: JSONObject, _ ctx: Context) -> JSON? {
        let outcome = result["outcome"]?.string ?? ""
        if event == "PreToolUse" && outcome == "allow" { return ["decision": "auto_approve"] }
        if event == "PreToolUse" && outcome == "deny" {
            return ["decision": "deny", "reason": .string(I18n.t("denied_by_user", ctx))]
        }
        return event == "Stop" ? replyOutput(result, decision: "continue") : nil
    }
}
