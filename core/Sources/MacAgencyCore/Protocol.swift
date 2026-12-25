import Foundation

/// macAgency 프로토콜 v1. 요청·결과의 wire 형식.
public enum ProtocolV1 {
    public static let version = 1
    public static let current = 1
    static let watchTypes = ["claude-transcript": ["tool", "prompt"]]
    static let fields: Set<String> = [
        "protocol", "kind", "agent", "title", "body", "subtitle", "detail", "cwd", "session", "actions", "focus",
        "cancel_on_focus", "wait", "grace", "timeout", "watch", "log", "handoff", "app_notifies",
    ]

    /// 훅 변환기용 요청 생성기. 값이 nil(null)인 필드는 넣지 않는다
    public static func request(_ kind: String, _ agent: String, _ title: String, _ body: String,
                               _ fields: [(String, JSON?)]) -> JSON {
        var data: JSONObject = ["protocol": .int(version), "kind": .string(kind), "agent": .string(agent),
                                "title": .string(title), "body": .string(body)]
        for (key, value) in fields { if let value, !value.isNull { data[key] = value } }  // Python: None인 필드는 넣지 않는다
        return .object(data)
    }

    static func string(_ data: JSONObject, _ key: String, required: Bool = false) throws -> String {
        let value = data[key] ?? .string("")
        if value.isNull { return "" }
        guard let text = value.string, !(required && text.isEmpty) else {
            throw ProtocolError("v1 요청의 \(key)는 \(required ? "비어 있지 않은" : "") 문자열이어야 합니다")
        }
        return text
    }

    static func number(_ data: JSONObject, _ key: String, _ fallback: Double) throws -> Double {
        guard let value = data[key] else { return fallback }
        guard let number = value.double, number >= 0 else { throw ProtocolError("v1 요청의 \(key)는 0 이상의 숫자여야 합니다") }
        return number
    }

    static func boolean(_ data: JSONObject, _ key: String, _ fallback: Bool) throws -> Bool {
        guard let value = data[key] else { return fallback }
        guard let flag = value.bool else { throw ProtocolError("v1 요청의 \(key)는 true/false여야 합니다") }
        return flag
    }

    public static func decode(_ wire: JSON) throws -> Request {
        guard let data = wire.object else { throw ProtocolError("요청은 JSON 객체여야 합니다") }
        guard let version = data["protocol"]?.int, version == 1 else {
            throw ProtocolError("지원하지 않는 macAgency 프로토콜 버전: \(data["protocol"]?.pythonRepr ?? "None") (지원: [1])")
        }
        let unknown = Set(data.keys).subtracting(fields)
        if !unknown.isEmpty { throw ProtocolError("v1 요청에 알 수 없는 필드: \(unknown.sorted().joined(separator: ", "))") }
        guard let kind = data["kind"]?.string, kinds.contains(kind) else {
            throw ProtocolError("v1 요청의 kind는 ('permission', 'stop') 중 하나여야 합니다")
        }
        let focus = data["focus"] ?? .string("skip")
        guard let focusText = focus.string, focusPolicies.contains(focusText) else {
            throw ProtocolError("v1 요청의 focus는 ('defer', 'skip') 중 하나여야 합니다")
        }
        let log = data["log"] ?? .object(JSONObject())
        guard let logObject = log.object else { throw ProtocolError("v1 요청의 log는 객체여야 합니다") }
        var request = Request(kind: kind, agent: try string(data, "agent", required: true),
                              title: try string(data, "title", required: true), body: try string(data, "body"))
        request.subtitle = try string(data, "subtitle")
        request.detail = try string(data, "detail")
        request.cwd = try string(data, "cwd")
        request.session = try string(data, "session")
        let actions = data["actions"] ?? .array([])
        guard let list = actions.array, list.allSatisfy({ allActions.contains($0.string ?? "") }) else {
            throw ProtocolError("v1 요청의 actions는 ('allow', 'always', 'accept_edits', 'deny', 'reply') 중에서 골라야 합니다")
        }
        let chosen = Set(list.compactMap { $0.string })
        request.actions = allActions.filter { chosen.contains($0) }
        request.focus = focusText
        request.cancelOnFocus = try boolean(data, "cancel_on_focus", true)
        request.handoff = try boolean(data, "handoff", false)
        request.appNotifies = try boolean(data, "app_notifies", false)
        request.wait = try boolean(data, "wait", true)
        request.grace = try number(data, "grace", 0)
        request.timeout = try number(data, "timeout", 1800)
        request.watch = try decodeWatch(data["watch"])
        request.log = logObject
        return request
    }

    static func decodeWatch(_ value: JSON?) throws -> Watch? {
        guard let value, !value.isNull else { return nil }
        guard let watch = value.object, let type = watch["type"]?.string, let modes = watchTypes[type] else {
            throw ProtocolError("v1 요청의 watch.type은 ['claude-transcript'] 중 하나여야 합니다")
        }
        guard let mode = watch["mode"]?.string, modes.contains(mode) else {
            throw ProtocolError("watch.mode가 올바르지 않습니다: \(watch["mode"]?.pythonRepr ?? "None")")
        }
        guard let path = watch["path"]?.string, !path.isEmpty else { throw ProtocolError("watch.path가 필요합니다") }
        var params = watch
        params["type"] = nil
        return Watch(type: type, params: params)
    }

    public static func encode(_ result: HookResult) throws -> JSON {
        guard outcomes.contains(result.outcome) else { throw ProtocolError("알 수 없는 결과: '\(result.outcome)'") }
        return ["protocol": .int(version), "outcome": .string(result.outcome), "text": .string(result.text),
                "source": .string(result.source), "reason": .string(result.reason)]
    }
}
