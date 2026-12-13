import Foundation

/// Claude Code 2.1.x 훅 변환기.
/// PermissionRequest: 터미널 프롬프트가 훅과 동시에 뜨고, 다른 곳에서 응답해도 훅은 끝나지 않는다.
///   그래서 transcript를 감시해 응답되면 알림을 거둔다.
/// Stop: {"decision":"block","reason":...}를 내면 멈추지 않고 reason을 다음 지시로 이어간다.
public struct ClaudeV2_1: HookModule {
    public let agent = "claude"
    public let name = "claude/v2_1"
    public let minVersion = "2.1"
    public let maxVersion: String? = "3.0"
    public let verified = "2.1.333"
    public let configPath = "~/.claude/settings.json"
    public let layout = "grouped"
    public let events = [("PermissionRequest", EventSpec(1900)), ("Stop", EventSpec(1900))]
    public let statusEvents = [("SessionStart", EventSpec(10)), ("UserPromptSubmit", EventSpec(10)),
                               ("PostToolUse", EventSpec(10)), ("SessionEnd", EventSpec(10))]
    public let label = "Claude"
    /// 터미널 프롬프트가 예/아니오인 게 확실한 도구만 알림에서 승인·거부한다 (mcp__* 포함)
    static let yesNoTools: Set<String> = ["Bash", "Edit", "MultiEdit", "Write", "NotebookEdit", "Read", "Glob", "Grep",
                                          "WebFetch", "WebSearch"]

    /// Claude 데스크톱 앱 안의 세션: 앱이 승인 요청 알림을 직접 띄운다.
    /// 훅 환경에 CLAUDE_CODE_ENTRYPOINT=claude-desktop, __CFBundleIdentifier=com.anthropic.claudefordesktop이 있다
    static func inDesktopApp(_ ctx: Context) -> Bool {
        ctx.environment["CLAUDE_CODE_ENTRYPOINT"] == "claude-desktop"
            || ctx.environment["__CFBundleIdentifier"] == "com.anthropic.claudefordesktop"
    }

    public init() {}

    public func toStatus(_ event: String, _ payload: JSONObject) -> (session: String, status: String)? {
        sessionStatus(event, payload)
    }

    public func observe(_ event: String, _ payload: JSONObject, _ ctx: Context) {
        guard event == "Stop" || event == "PostToolUse", let session = payload["session_id"]?.string, !session.isEmpty else { return }
        // 사용량: 응답을 받은 세션(턴 끝·도구 실행 직후)을 메뉴 막대 앱에 알린다. 앱은 이 세션의 상태표시줄 값을 보여 준다
        HubClient.fire(["type": "activity", "agent": "claude", "session": .string(session)], ctx)
        // 승인 대기 중에 터미널에서 실행된 도구 호출 (ToolDone)
        if event == "PostToolUse", let tool = payload["tool_name"]?.string, let input = payload["tool_input"] {
            ToolDone.mark(session, tool, input, ctx)
        }
    }

    func summary(_ tool: String, _ inp: JSONObject, _ ctx: Context) -> (String, String) {
        if tool == "AskUserQuestion" {
            let first = inp["questions"]?.array?.first ?? .object([:])
            return (I18n.t("answer_question", ctx) + I18n.t("click_to_open", ctx), Summary.clip(first["question"] ?? ""))
        }
        if tool == "ExitPlanMode" {
            return (I18n.t("plan_approval", ctx) + I18n.t("click_to_open", ctx), Summary.clip(inp["plan"] ?? ""))
        }
        var (subtitle, body) = Summary.summarizeTool(tool, .object(inp), ctx)
        if !Self.yesNoTools.contains(tool) && !tool.hasPrefix("mcp__") { subtitle += I18n.t("click_to_open", ctx) }
        return (subtitle, body)
    }

    static func suggestionText(_ suggestions: [JSON]) -> String {
        var rules: [String] = []
        for suggestion in suggestions where suggestion.object != nil {
            for rule in suggestion["rules"]?.array ?? [] {
                let toolName = (rule["toolName"] ?? .null).pythonStr
                if let content = rule["ruleContent"], content.truthy {
                    rules.append("\(toolName)(\(content.pythonStr))")
                } else {
                    rules.append(rule["toolName"].map { $0.pythonStr } ?? "")
                }
            }
        }
        return rules.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    static func lastAssistantText(_ path: String) -> String {
        guard let lines = Files.tailLines(path, maxBytes: Hooks.tailBytes) else { return "" }
        for line in lines.reversed() where line.contains("\"assistant\"") {
            guard let record = (try? JSON.parse(line))?.object else { continue }
            let blocks = record["message"]?["content"]?.array ?? []
            let texts = blocks.filter { $0["type"]?.string == "text" }.map { $0["text"]?.string ?? "" }
            if record["type"]?.string == "assistant" && texts.contains(where: { !$0.isEmpty }) {
                return texts.joined(separator: "\n")
            }
        }
        return ""
    }

    /// 이번 턴에서 도구를 부르기 직전 Claude가 쓴 문장. 사용자의 새 메시지를 만나면 멈춘다
    static func turnIntent(_ path: String) -> String {
        guard let lines = Files.tailLines(path, maxBytes: Hooks.tailBytes) else { return "" }
        for line in lines.reversed() {
            guard let record = (try? JSON.parse(line))?.object else { continue }
            let content = record["message"]?["content"]
            if record["type"]?.string == "user" {
                if content?.string != nil || (content?.array ?? []).contains(where: { $0["type"]?.string == "text" }) {
                    return ""  // 사용자 메시지: 이번 턴의 시작
                }
                continue  // tool_result
            }
            if record["type"]?.string == "assistant", let blocks = content?.array {
                let texts = blocks.filter { $0["type"]?.string == "text" }.map { $0["text"]?.string ?? "" }
                if texts.contains(where: { !$0.pyStrip.isEmpty }) { return Summary.headline(texts.joined(separator: "\n"), 100) }
            }
        }
        return ""
    }

    func toolWatch(_ transcript: String, _ session: String, _ tool: String, _ inp: JSONObject, _ ctx: Context) -> JSON {
        var watch: JSONObject = ["type": "claude-transcript", "path": .string(transcript), "mode": "tool",
                                 "tool": .string(tool), "input": .object(inp)]
        // 터미널에서 승인한 명령이 이미 끝났으면 PostToolUse가 남긴 표시로 알아챈다 (ToolDone)
        if !session.isEmpty { watch["session"] = .string(session) }

        // 터미널에서 승인해 명령이 시작되면 바로 알아채도록 (ClaudeTranscript)
        if tool == "Bash", let pid = Processes.agentPID(ctx) { watch["agent_pid"] = .int(pid) }
        return .object(watch)
    }

    public func toRequest(_ event: String, _ payload: JSONObject, _ ctx: Context) throws -> JSON? {
        let cwd = (payload["cwd"].flatMap { $0.truthy ? $0.string : nil }) ?? ""
        let transcript = (payload["transcript_path"].flatMap { $0.truthy ? $0.string : nil }) ?? ""
        let session = (payload["session_id"].flatMap { $0.truthy ? $0.string : nil }) ?? ""
        if event == "PermissionRequest" {
            guard let tool = payload["tool_name"]?.string, !tool.isEmpty, let inp = payload["tool_input"]?.object else {
                throw PayloadError("PermissionRequest에 tool_name/tool_input이 없습니다")
            }
            let suggestions = (payload["permission_suggestions"].flatMap { $0.truthy ? $0.array : nil }) ?? []
            var (subtitle, body) = summary(tool, inp, ctx)
            // 서브에이전트의 요청은 훅이 끝나야 터미널 프롬프트가 뜬다(메인 에이전트는 동시에 뜬다).
            // 그래서 Codex처럼 터미널을 보고 있으면 바로 넘기고, 알림을 띄운 뒤 터미널로 돌아오면 거둔다
            let subagent = payload["agent_id"]?.truthy ?? false
            if subagent {
                let type = payload["agent_type"]?.string ?? ""
                subtitle = I18n.t("subagent", ctx) + (type.isEmpty ? "" : "(\(type))") + " · " + subtitle
            }
            if !transcript.isEmpty && !(tool == "Bash" && (inp["description"]?.truthy ?? false)) {
                let intent = Self.turnIntent(transcript)  // Bash 외 도구엔 설명이 없어, 직전에 Claude가 쓴 문장을 붙인다
                if !intent.isEmpty { body = intent + "\n" + body }
            }
            var actions: [String] = []
            if Self.yesNoTools.contains(tool) || tool.hasPrefix("mcp__") {
                actions = suggestions.isEmpty ? ["allow", "deny"] : ["allow", "always", "deny"]
                if !suggestions.isEmpty {
                    body += "\n" + I18n.t("always_allow_rule", ctx) + Summary.clip(Self.suggestionText(suggestions), 80)
                }
            }
            return permissionRequest(cwd: cwd, subtitle: subtitle, body: body, detail: Summary.toolDetail(tool, .object(inp)), [
                ("actions", .array(actions.map { .string($0) })),
                // 메인 에이전트: 터미널 프롬프트가 같이 떠 있으니, 보고 있는 동안엔 대기열에만 올리고 기다린다
                ("focus", subagent ? "skip" : "defer"), ("cancel_on_focus", .bool(subagent)), ("handoff", subagent ? true : nil),
                // Claude 데스크톱 앱이 같은 요청을 알리므로 배너를 띄우지 않는다(설정으로 켤 수 있다)
                ("app_notifies", Self.inDesktopApp(ctx) ? true : nil),
                // auto 모드: 분류기가 먼저 허용하면 알림을 띄우지 않는다
                ("grace", payload["permission_mode"]?.string == "auto" ? 2.0 : 0.0),
                ("timeout", .double(waitSeconds(event))),
                ("watch", transcript.isEmpty ? nil : toolWatch(transcript, session, tool, inp, ctx)),
                ("log", ["hook": .string(name), "tool": .string(tool)]),
                ("session", .string(session)),
            ], ctx)
        }
        if event == "Stop" {
            var message = (payload["last_assistant_message"].flatMap { $0.truthy ? $0.pythonStr : nil }) ?? ""
            if message.isEmpty { message = Self.lastAssistantText(transcript) }
            return stopRequest(cwd: cwd, message: message, [
                ("actions", ["reply"]), ("focus", "skip"), ("cancel_on_focus", true),
                ("timeout", .double(waitSeconds(event))),
                ("watch", transcript.isEmpty ? nil : ["type": "claude-transcript", "path": .string(transcript), "mode": "prompt"]),
                ("log", ["hook": .string(name), "stop_hook_active": .bool(payload["stop_hook_active"]?.truthy ?? false)]),
                ("session", .string(session)),
            ], ctx)
        }
        return nil
    }

    public func toOutput(_ event: String, _ payload: JSONObject, _ result: JSONObject, _ ctx: Context) -> JSON? {
        let outcome = result["outcome"]?.string ?? ""
        if event == "PermissionRequest" && ["allow", "always", "deny"].contains(outcome) {
            var extra: JSONObject = [:]
            if outcome == "always", let suggestions = payload["permission_suggestions"], suggestions.truthy {
                extra["updatedPermissions"] = suggestions
            }
            return decisionOutput(behavior: outcome == "deny" ? "deny" : "allow", eventName: event, extra: extra, ctx)
        }
        if event == "Stop" { return replyOutput(result) }
        // click·dismissed·cancelled 등: 결정 없이 끝내 터미널 프롬프트에서 답하게 한다
        return nil
    }
}
