import Foundation

/// 사용자 설정. 파일: <state_home>/settings.json {"schema": 1, "values": {...}}
/// 모르는 키나 형식이 틀린 값은 무시하고 기본값을 쓴다. 1단계는 읽기(load)와 요청 반영(apply)만 옮겼다.
public enum UserSettings {
    static let schema = 1
    static let timeoutChoices: [JSON] = [5, 10, 15, 30]
    static let choices: [String: [JSON]] = [
        "language": ["auto", "ko", "en"],
        "permission.timeout_minutes": timeoutChoices,
        "stop.timeout_minutes": timeoutChoices,
        "app.width": [380, 460, 560],
        "app.max_height": [480, 620, 800, 1000],
    ]
    static let numberRanges: [String: (Double, Double)] = ["focus.return_delay_seconds": (0, 30)]
    /// 메뉴·설정의 에이전트 순서 (쉼표로 구분한 에이전트 id). 빠진 에이전트는 기본 순서대로 뒤에 붙는다
    static let orderKey = "agents.order"
    /// 메뉴 열기 단축키: "" = 없음, 아니면 "<수정키 +로 연결>:<키 코드>:<표시 글자>" (예: "ctrl+opt:46:M").
    /// 수정키는 cmd·opt·ctrl·shift이고 shift만으로는 안 된다
    static let hotkeyKey = "app.hotkey"
    public static let defaultAgentOrder = MenuState.agents.map { $0.0 }
    static let textKeys: Set<String> = ["launch.terminal", "launch.claude.command", "launch.codex.command",
                                        "launch.copilot.command", "launch.kiro.command"]

    public static let defaults: JSONObject = {
        var values: JSONObject = [
            "language": "auto",
            "app.width": 380,
            "app.max_height": 620,
            "permission.timeout_minutes": 30,
            "permission.banner": true,
            "permission.banner_in_agent_app": false,
            "stop.enabled": true,
            "stop.reply": true,
            "stop.timeout_minutes": 30,
            "stop.banner": true,
            "stop.dismiss_on_return": true,
            "stop.queue_when_focused": false,
            "focus.return_delay_seconds": 2.0,
            "keyboard.dismiss_on_typing": false,
            "app.keyboard_nav": true,
            "app.update_check": true,
            "usage.copilot_github": true,
            "usage.kiro_cli": true,
            "usage.antigravity_cli": true,
        ]
        for agent in Hooks.agents { values["agents.\(agent).enabled"] = true }
        values["launch.terminal"] = "open -a Terminal {script}"
        values["launch.claude.command"] = "claude"
        values["launch.codex.command"] = "codex"
        values["launch.copilot.command"] = "copilot"
        values["launch.kiro.command"] = "kiro-cli"
        values[orderKey] = .string(defaultAgentOrder.joined(separator: ","))
        values[hotkeyKey] = ""
        return values
    }()

    static func path(_ ctx: Context) -> String { ctx.stateHome + "/settings.json" }

    static func valid(_ key: String, _ value: JSON) -> Bool {
        guard defaults[key] != nil else { return false }
        if key == hotkeyKey {
            guard let text = value.string else { return false }
            return text.isEmpty || validHotkey(text)
        }
        if key == orderKey {
            guard let ids = value.string.map(orderIDs) else { return false }
            return !ids.isEmpty && Set(ids).count == ids.count && ids.allSatisfy(defaultAgentOrder.contains)
        }
        if let options = choices[key] {
            // Python: type(value) is type(CHOICES[key][0]) and value in CHOICES[key]
            if options[0].isInteger { return value.isInteger && options.contains(value) }
            return value.string != nil && options.contains(value)
        }
        if textKeys.contains(key) {
            guard let text = value.string else { return false }
            return !text.pyStrip.isEmpty && text.scalarCount <= 2000
        }
        if let (low, high) = numberRanges[key] {
            guard let number = value.double else { return false }
            return low <= number && number <= high
        }
        return value.bool != nil
    }

    static func validHotkey(_ text: String) -> Bool {
        let parts = text.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let code = Int(parts[1]), (0...255).contains(code),
              !parts[2].isEmpty, parts[2].count <= 8 else { return false }
        let mods = parts[0].split(separator: "+").map(String.init)
        let known: Set<String> = ["cmd", "opt", "ctrl", "shift"]
        return !mods.isEmpty && Set(mods).count == mods.count && mods.allSatisfy(known.contains) && mods.contains { $0 != "shift" }
    }

    static func orderIDs(_ text: String) -> [String] {
        text.split(separator: ",").map { String($0).pyStrip }.filter { !$0.isEmpty }
    }

    /// 설정의 에이전트 순서. 저장된 순서 뒤에 빠진 에이전트를 기본 순서대로 붙인다
    public static func agentOrder(_ values: JSONObject) -> [String] {
        var ids: [String] = []
        for id in orderIDs(values[orderKey]?.string ?? "") where defaultAgentOrder.contains(id) && !ids.contains(id) { ids.append(id) }
        return ids + defaultAgentOrder.filter { !ids.contains($0) }
    }

    public static func load(_ ctx: Context) -> JSONObject {
        var values = defaults
        guard let data = Files.readJSON(path(ctx))?.object, data["schema"]?.int == schema,
              let stored = data["values"]?.object else { return values }
        for (key, value) in stored.pairs where valid(key, value) { values[key] = value }
        return values
    }

    /// menu-state에 싣는 형태
    public static func state(_ ctx: Context) -> JSON {
        var intChoices = JSONObject()
        for key in ["permission.timeout_minutes", "stop.timeout_minutes", "app.width", "app.max_height"] {
            intChoices[key] = .array(choices[key] ?? [])
        }
        // Python CHOICES 순서: language, permission, stop, width, height (정수만)
        return ["schema": .int(schema), "values": .object(load(ctx)), "timeout_choices": .array(timeoutChoices),
                "language_choices": .array(choices["language"] ?? []), "choices": .object(intChoices),
                "ranges": ["focus.return_delay_seconds": [.double(0), .double(30)]]]
    }

    public static func parseValue(_ key: String, _ text: String) throws -> JSON {
        guard defaults[key] != nil else { throw CommandError("모르는 설정: \(key)") }
        let value: JSON
        if let options = choices[key], options[0].isInteger {
            guard let number = Int(text.pyStrip) else { throw CommandError("\(key)는 숫자여야 합니다") }
            value = .int(number)
        } else if numberRanges[key] != nil {
            guard let number = Double(text.pyStrip) else { throw CommandError("\(key)는 숫자여야 합니다 (예: 2.0)") }
            value = .double((number * 100).rounded() / 100)
        } else if key == hotkeyKey {
            value = .string(text.pyStrip)
        } else if key == orderKey {
            value = .string(orderIDs(text).joined(separator: ","))
        } else if choices[key] != nil || textKeys.contains(key) {
            value = .string(text)
        } else if text == "true" || text == "false" {
            value = .bool(text == "true")
        } else {
            throw CommandError("\(key)는 true 또는 false여야 합니다")
        }
        guard valid(key, value) else {
            if key == hotkeyKey {
                throw CommandError("\(key)는 비우거나 \"ctrl+opt:46:M\" 형식이어야 합니다 (수정키 cmd·opt·ctrl 중 하나 이상)")
            }
            if key == orderKey {
                throw CommandError("\(key)는 쉼표로 구분한 에이전트 목록이어야 합니다 (가능: \(defaultAgentOrder.joined(separator: ", ")))")
            }
            if textKeys.contains(key) { throw CommandError("\(key)는 비어 있지 않은 명령이어야 합니다") }
            if let (low, high) = numberRanges[key] { throw CommandError("\(key)는 \(pythonFloat(low))~\(pythonFloat(high)) 사이여야 합니다") }
            let allowed = (choices[key] ?? []).map { $0.pythonStr }.joined(separator: ", ")
            throw CommandError("\(key)에 쓸 수 없는 값: \(text) (가능: \(allowed))")
        }
        return value
    }

    @discardableResult
    public static func set(_ key: String, _ text: String, _ ctx: Context) throws -> JSONObject {
        var values = load(ctx)
        values[key] = try parseValue(key, text)
        var changed = JSONObject()
        for (k, v) in values.pairs where v != defaults[k] { changed[k] = v }
        let data: JSON = ["schema": .int(schema), "values": .object(changed)]
        try Files.atomicWrite(path(ctx), data.dumps(indent: 2))
        return values
    }

    @discardableResult
    public static func reset(_ ctx: Context) throws -> JSONObject {
        try Files.atomicWrite(path(ctx), JSON.object(["schema": .int(schema), "values": .object([:])]).dumps())
        return defaults
    }

    /// 요청에 설정을 반영한다. 요청을 처리하지 않아야 하면 그 이유를 돌려준다.
    /// greeting: + 버튼으로 연 세션의 첫 완료. 메뉴에서 첫 지시를 넣는 유일한 길이라 작업 완료 끄기·답장 끄기를 따르지 않는다
    public static func apply(_ request: inout Request, _ values: JSONObject, greeting: Bool = false) -> String? {
        if values["agents.\(request.agent).enabled"]?.bool == false { return "disabled" }
        request.focusDelay = values["focus.return_delay_seconds"]?.double ?? 2
        guard kinds.contains(request.kind) else { return nil }
        let prefix = request.kind + "."
        request.timeout = min(request.timeout, Double((values[prefix + "timeout_minutes"]?.int ?? 30) * 60))
        request.banner = values[prefix + "banner"]?.bool ?? true
        // 에이전트 앱이 직접 알리는 요청: 알림이 두 번 뜨지 않게 배너를 끈다 (대기열·감시는 그대로)
        if request.kind == "permission" && request.appNotifies && values["permission.banner_in_agent_app"]?.bool != true {
            request.banner = false
        }
        if request.kind == "stop" && !greeting {
            if values["stop.enabled"]?.bool == false { return "stop-off" }
            // 답장 끄기: 알림만 띄우고 기다리지 않는다(에이전트를 붙잡지 않음, 답장은 터미널에서)
            if values["stop.reply"]?.bool == false {
                request.wait = false
                request.actions.removeAll { $0 == "reply" }
            }
        }
        if request.kind == "stop" {
            request.cancelOnFocus = values["stop.dismiss_on_return"]?.bool ?? true
            if values["stop.queue_when_focused"]?.bool == true && request.focus == "skip" { request.focus = "defer" }
        }
        return nil
    }
}
