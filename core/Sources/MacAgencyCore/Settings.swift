import Foundation

/// 사용자 설정 (Python macagency/settings.py). 파일: <state_home>/settings.json {"schema": 1, "values": {...}}
/// 모르는 키나 형식이 틀린 값은 무시하고 기본값을 쓴다. 1단계는 읽기(load)와 요청 반영(apply)만 옮겼다.
public enum Settings {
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
    static let textKeys: Set<String> = ["launch.terminal", "launch.claude.command", "launch.codex.command",
                                        "launch.copilot.command"]

    public static let defaults: JSONObject = {
        var values: JSONObject = [
            "language": "auto",
            "app.width": 380,
            "app.max_height": 620,
            "permission.timeout_minutes": 30,
            "permission.banner": true,
            "stop.timeout_minutes": 30,
            "stop.banner": true,
            "stop.dismiss_on_return": true,
            "stop.queue_when_focused": false,
            "focus.return_delay_seconds": 2.0,
            "usage.copilot_github": true,
        ]
        for agent in Hooks.agents { values["agents.\(agent).enabled"] = true }
        values["launch.terminal"] = "open -a Terminal {script}"
        values["launch.claude.command"] = "claude"
        values["launch.codex.command"] = "codex"
        values["launch.copilot.command"] = "copilot"
        return values
    }()

    static func path(_ ctx: Context) -> String { ctx.stateHome + "/settings.json" }

    static func valid(_ key: String, _ value: JSON) -> Bool {
        guard defaults[key] != nil else { return false }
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

    public static func load(_ ctx: Context) -> JSONObject {
        var values = defaults
        guard let data = Files.readJSON(path(ctx))?.object, data["schema"]?.int == schema,
              let stored = data["values"]?.object else { return values }
        for (key, value) in stored.pairs where valid(key, value) { values[key] = value }
        return values
    }

    /// 요청에 설정을 반영한다. 요청을 처리하지 않아야 하면 그 이유를 돌려준다
    public static func apply(_ request: inout Request, _ values: JSONObject) -> String? {
        if values["agents.\(request.agent).enabled"]?.bool == false { return "disabled" }
        request.focusDelay = values["focus.return_delay_seconds"]?.double ?? 2
        guard kinds.contains(request.kind) else { return nil }
        let prefix = request.kind + "."
        request.timeout = min(request.timeout, Double((values[prefix + "timeout_minutes"]?.int ?? 30) * 60))
        request.banner = values[prefix + "banner"]?.bool ?? true
        if request.kind == "stop" {
            request.cancelOnFocus = values["stop.dismiss_on_return"]?.bool ?? true
            if values["stop.queue_when_focused"]?.bool == true && request.focus == "skip" { request.focus = "defer" }
        }
        return nil
    }
}
