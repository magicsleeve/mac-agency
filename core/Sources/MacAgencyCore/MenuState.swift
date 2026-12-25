import Foundation

/// 메뉴 막대 앱이 그릴 화면 상태. 앱은 판단하지 않고 이것만 그린다.
public enum MenuState {
    public static let schema = 1
    static let agents = [("claude", "Claude"), ("codex", "Codex"), ("copilot", "Copilot"), ("antigravity", "Antigravity"), ("kiro", "Kiro")]

    static func pendingItem(_ entry: JSONObject) -> JSONObject {
        let known = entry["schema"]?.int == Pending.schema
        return [
            "id": entry["id"] ?? .null,
            "kind": entry["kind"] ?? .string(""),
            "title": .string(entry.truthyString("subtitle") ?? entry.truthyString("title") ?? ""),
            "subtitle": .string(entry.truthyString("title") ?? ""),
            "body": .string(entry.truthyString("body") ?? ""),
            "detail": .string(entry.truthyString("detail") ?? ""),
            "actions": known ? (entry["actions"] ?? .array([])) : .array([]),
            "created": entry["created"] ?? .null,
            "project": .string(entry.truthyString("project") ?? ""),
            "can_answer": .bool(known),
            "session": .string(entry.truthyString("session") ?? ""),
            "pinned": false,
            "target_bundle": entry["target_bundle"] ?? .null,
            "app": entry["app"] ?? .null,
        ]
    }

    public static func build(_ ctx: Context) -> JSON {
        let entries = Pending.load(ctx)
        Sessions.prune(ctx)
        Launch.prune(ctx)
        let installed = Manifest.agents(ctx)
        let values = UserSettings.load(ctx)
        var result: [JSON] = []
        // 설정에서 끈 에이전트는 메뉴에서 숨긴다 (설정 화면에는 남아 다시 켤 수 있다)
        let labels = Dictionary(uniqueKeysWithValues: agents)
        for agent in UserSettings.agentOrder(values) where values["agents.\(agent).enabled"]?.bool != false {
            let label = labels[agent] ?? agent
            var mine = entries.filter { $0["agent"]?.string == agent }.map(pendingItem)
            let pinned = Pins.forAgent(agent, entries, ctx)
            let pinnedSessions = Set(pinned.compactMap { $0["session"]?.string })
            for index in mine.indices {
                let session = mine[index]["session"]?.string ?? ""
                mine[index]["pinned"] = .bool(!session.isEmpty && pinnedSessions.contains(session))
            }
            let waiting = Set(mine.compactMap { $0["session"]?.string })
            let expired: [JSON] = Sessions.expiredRequests(agent, ctx).compactMap { entry in
                let session = entry["session"]?.string ?? ""
                guard !waiting.contains(session) else { return nil }
                var item = entry
                item["pinned"] = .bool(pinnedSessions.contains(session))
                return .object(item)
            }
            guard !mine.isEmpty || !pinned.isEmpty || installed[agent] != nil || Versions.findBinary(agent, ctx) != nil else {
                continue
            }
            let canLaunch = Launch.agents.contains(agent)
            result.append([
                "id": .string(agent),
                "label": .string(label),
                "installed": .bool(installed[agent] != nil),
                "pending_count": .int(mine.count),
                "usage": .array(Usage.forAgent(agent, ctx)),
                "pending": .array(mine.map { .object($0) }),
                "pins": .array(pinned.map { .object($0) }),
                "expired": .array(expired),
                "can_launch": .bool(canLaunch),
                "starting": .array(canLaunch ? Launch.starting(agent, ctx).map { .object($0) } : []),
            ])
        }
        return [
            "schema": .int(schema),
            "generated_at": .double(Files.now),
            "pending_count": .int(entries.count),
            "warnings": .array(Health.warnings(ctx).map { .string($0) }),
            "dismissable_warnings": .array(Health.dismissable(ctx)),
            "agents": .array(result),
            "language": .string(I18n.language(ctx)),
            "settings": UserSettings.state(ctx),
            "apps": Apps.state(ctx),
            "app_defaults": Apps.defaults(ctx),
            "recent_folders": .array(Launch.recentFolders(ctx).map { .string($0) }),
            "update": UpdateCheck.state(ctx),  // 새 버전이 있으면 {"version", "url"}
        ]
    }
}
