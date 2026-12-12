import Foundation

/// MCP 서버 (stdio): 에이전트가 자기 세션을 메뉴 막대에 고정·해제한다 (Python macagency/mcp.py).
/// 에이전트가 세션마다 `macagency-cli mcp --agent <agent>`를 자식 프로세스로 띄운다. 서버는 세션 ID를 모르지만, 부모(에이전트)
/// PID를 알고 훅이 세션 ID와 그 PID를 함께 기록해 두므로(Sessions.findByProcess) 자기 세션을 찾을 수 있다.
/// 프로토콜: 줄 단위 JSON-RPC 2.0 (MCP stdio transport).
public enum Mcp {
    public static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let instructions = "Mac Agency shows coding-agent sessions in the macOS menu bar. When the user asks to pin, keep, "
        + "track or show this session in the menu bar, call pin_session; to stop showing it, call unpin_session. "
        + "When the user asks you to show, report or keep them updated on your progress, call update_progress whenever "
        + "the step changes, and once more with done=true when the work is finished."
    static let empty: JSON = ["type": "object", "properties": .object([:]), "additionalProperties": false]
    static let tools: JSON = [
        ["name": "pin_session", "title": "Pin this session to the menu bar",
         "description": "Pin the current agent session to the Mac Agency menu bar, so its state stays visible even when nothing is waiting: ? waiting for approval, ! waiting for the user's next instruction, - working.",
         "inputSchema": empty],
        ["name": "unpin_session", "title": "Unpin this session",
         "description": "Remove the current agent session from the Mac Agency menu bar.", "inputSchema": empty],
        ["name": "update_progress", "title": "Show progress in the menu bar",
         "description": "Show what you are working on in the Mac Agency menu bar. Pins this session and replaces the progress shown on its card; it does not send a notification. Use it when the user asks you to show or report your progress, then call it whenever the step changes, and once more with done=true when the whole task is finished.",
         "inputSchema": ["type": "object", "properties": [
            "task": ["type": "string", "description": "What you are doing now, in one or two short sentences, in the user's language."],
            "step": ["type": "integer", "minimum": 1, "description": "Current step number, starting at 1."],
            "total_steps": ["type": "integer", "minimum": 1, "description": "Expected total number of steps, if known."],
            "done": ["type": "boolean", "description": "True when the whole task is finished."],
         ], "required": ["task"], "additionalProperties": false]],
    ]
    static let taskLimit = 500

    static func text(_ text: String, error: Bool = false) -> JSON {
        var result: JSONObject = ["content": [["type": "text", "text": .string(text)]]]
        if error { result["isError"] = true }
        return .object(result)
    }

    static func call(_ agent: String, _ name: String?, _ arguments: JSONObject = [:], cwd: String, _ ctx: Context) -> JSON {
        do {
            switch name {
            case "pin_session":
                let pin = try Pins.pinCurrent(agent, cwd: cwd, targetBundle: Processes.guessTargetBundle(ctx), ctx)
                let label = pin.truthyString("project") ?? pin["session"]?.pythonStr ?? ""
                return text("Pinned this \(agent) session (\(label)) to the Mac Agency menu bar.")
            case "update_progress":
                let task = (arguments["task"]?.string ?? "").pyStrip
                if task.isEmpty { return text("task is required.", error: true) }
                let step = arguments["step"]?.int.flatMap { $0 > 0 ? $0 : nil }
                let total = arguments["total_steps"]?.int.flatMap { $0 > 0 ? $0 : nil }
                let pin = try Pins.pinCurrent(agent, cwd: cwd, targetBundle: Processes.guessTargetBundle(ctx), ctx)
                let session = pin["session"]?.string ?? ""
                Sessions.setProgress(agent, session, task: task.scalarPrefix(taskLimit), step: step, total: total,
                                     done: arguments["done"]?.bool ?? false, ctx)
                return text("Progress shown in the Mac Agency menu bar.")
            case "unpin_session":
                return text(try Pins.unpinCurrent(agent, ctx) ? "Unpinned this \(agent) session." : "This \(agent) session wasn't pinned.")
            default:
                return text("Unknown tool: \(name ?? "None")", error: true)
            }
        } catch {
            return text("\(error)", error: true)
        }
    }

    /// 요청 하나에 대한 응답. 알림(id 없음)이면 nil
    public static func handle(_ agent: String, _ message: JSONObject, cwd: String, _ ctx: Context) -> JSON? {
        guard let id = message["id"] else { return nil }
        var reply: JSONObject = ["jsonrpc": "2.0", "id": id]
        let params = message["params"]?.object ?? [:]
        switch message["method"]?.string {
        case "initialize":
            let requested = params["protocolVersion"]?.string ?? ""
            reply["result"] = ["protocolVersion": .string(supportedVersions.contains(requested) ? requested : supportedVersions[0]),
                               "capabilities": ["tools": .object([:])],
                               "serverInfo": ["name": "macagency", "version": .string(Pending.version)],
                               "instructions": .string(instructions)]
        case "ping":
            reply["result"] = .object([:])
        case "tools/list":
            reply["result"] = ["tools": tools]
        case "tools/call":
            reply["result"] = call(agent, params["name"]?.string, params["arguments"]?.object ?? [:], cwd: cwd, ctx)
        default:
            reply["error"] = ["code": -32601, "message": .string("Method not found: \(message["method"]?.pythonStr ?? "None")")]
        }
        return .object(reply)
    }

    /// 한 줄씩 읽어 답한다 (입력이 끝날 때까지)
    public static func serve(_ agent: String, _ ctx: Context, readLine: () -> String?, write: (String) -> Void) {
        let cwd = FileManager.default.currentDirectoryPath
        while let raw = readLine() {
            let line = raw.pyStrip
            if line.isEmpty { continue }
            let reply: JSON?
            if let message = (try? JSON.parse(line))?.object {
                reply = handle(agent, message, cwd: cwd, ctx)
            } else {
                reply = ["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "Parse error"]]
            }
            if let reply { write(reply.dumps() + "\n") }
        }
    }
}

/// Claude Code 상태표시줄 명령 (Python bin/macagency-statusline). stdin 상태 JSON의 rate_limits를 저장하고 짧게 보여 준다.
/// 메뉴 막대 앱은 이 파일(usage/claude.json)만 읽는다 (키체인·네트워크 없음)
public enum Statusline {
    public static func run(_ input: Data, _ ctx: Context) -> String? {
        guard let value = try? JSON.parse(input) else { return nil }
        let data = value.object ?? [:]
        var parts: [String] = []
        if let incoming = data["rate_limits"]?.object, !incoming.isEmpty {
            let path = ctx.stateHome + "/usage/claude.json"
            let stored = Files.readJSON(path)?.object ?? [:]
            // 이 값을 보낸 세션이 마지막으로 활동한 시각: transcript 수정 시각 (없으면 비교하지 않는다)
            let activity = data["transcript_path"]?.string.flatMap { $0.isEmpty ? nil : modificationTime($0) }
            let (limits, activities) = merge(stored["rate_limits"]?.object ?? [:], incoming,
                                             storedActivity: stored["activity"]?.object ?? [:], activity: activity)
            let record: JSON = ["captured_at": .double(Files.now), "rate_limits": .object(limits), "activity": .object(activities)]
            try? Files.atomicWrite(path, record.dumps() + "\n")
            for (key, label) in [("five_hour", "5h"), ("seven_day", "7d")] {
                if let used = limits[key]?.object?["used_percentage"]?.double {
                    parts.append("\(label) \(Int(used.rounded(.toNearestOrEven)))%")
                }
            }
        }
        let model = data["model"]?.object?.truthyString("display_name") ?? ""
        return ([model] + parts).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 세션마다 마지막으로 받은 값을 가지고 있어, 오래 쉰 세션의 상태표시줄이 예전 값으로 덮어쓸 수 있다.
    /// 창(five_hour·seven_day)마다: 새 값의 기간이 더 나중이면(초기화됨) 새 값, 더 이르면(지난 기간의 오래된 값) 기존 값.
    /// 같은 기간(resets_at 같음)이면 더 최근에 활동한 세션(transcript 수정 시각)의 값. 초기화 쿠폰은 기간은 그대로 두고
    /// 사용량만 내리므로 "큰 값"으로 고르면 안 된다(2026-12-12). 활동 시각을 모르면 예전처럼 큰 값
    static func merge(_ stored: JSONObject, _ incoming: JSONObject, storedActivity: JSONObject = [:],
                      activity: Double? = nil) -> (JSONObject, JSONObject) {
        var result = stored
        var activities = storedActivity
        func take(_ key: String, _ value: JSON) {
            result[key] = value
            activities[key] = activity.map { .double($0) } ?? .null
        }
        for (key, value) in incoming.pairs {
            guard let new = value.object, let old = stored[key]?.object,
                  let newReset = new["resets_at"]?.double, let oldReset = old["resets_at"]?.double else {
                take(key, value)
                continue
            }
            if newReset < oldReset { continue }
            if newReset > oldReset { take(key, value); continue }
            if let activity, let previous = storedActivity[key]?.double {
                if activity >= previous { take(key, value) }
            } else if (new["used_percentage"]?.double ?? 0) >= (old["used_percentage"]?.double ?? 0) {
                take(key, value)
            }
        }
        return (result, activities)
    }
}
