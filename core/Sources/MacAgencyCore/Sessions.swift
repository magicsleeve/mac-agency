import Foundation

/// 세션별 마지막 상태 (Python macagency/sessions.py). 고정한 세션의 아이콘에 쓴다.
/// 파일: <state_home>/sessions/<agent>-<세션 해시>.json
public enum Sessions {
    static let schema = 1

    static func path(_ agent: String, _ session: String, _ ctx: Context) -> String {
        ctx.stateHome + "/sessions/\(agent)-\(Files.sha1Hex(session).prefix(16)).json"
    }

    static func transcript(_ request: Request) -> String? {
        guard let watch = request.watch, watch.type == "claude-transcript",
              let path = watch.params["path"]?.string, !path.isEmpty else { return nil }
        return path
    }

    /// 요청이 끝난 뒤 세션이 무엇을 기다리는지
    public static func statusAfter(_ request: Request, _ result: HookResult) -> String {
        if !request.wait { return kinds.contains(request.kind) ? request.kind : "working" }
        if request.kind == "permission" {
            let answered = ["allow", "always", "deny"].contains(result.outcome) || result.reason == "resolved-elsewhere"
            return answered ? "working" : "permission"
        }
        if request.kind == "stop" {
            let continued = result.outcome == "reply" || result.reason == "prompted"
            return continued ? "working" : "stop"
        }
        return "working"
    }

    static func read(_ agent: String, _ session: String, _ ctx: Context) -> JSONObject {
        guard let data = Files.readJSON(path(agent, session, ctx))?.object, data["schema"]?.int == schema else { return [:] }
        return data
    }

    /// 요청이 끝난 뒤의 세션 상태를 남긴다. expired: 응답을 기다리다 시간이 지났다
    public static func record(_ request: Request, _ status: String, expired: Bool, _ ctx: Context) {
        guard !request.session.isEmpty else { return }
        let transcriptPath = transcript(request)
        let offset = transcriptPath.flatMap { Files.size($0) }
        let previous = read(request.agent, request.session, ctx)
        var data: JSONObject = [
            "schema": .int(schema), "agent": .string(request.agent), "session": .string(request.session),
            "status": .string(status), "updated": .double(Files.now),
            "transcript": transcriptPath.map { .string($0) } ?? .null,
            "offset": offset.map { .int($0) } ?? .null,
            "agent_pid": Processes.agentPID(ctx).map { .int($0) } ?? previous["agent_pid"] ?? .null,
        ]
        if expired && (status == "permission" || status == "stop") {
            data["expired"] = .object([
                "kind": .string(request.kind), "title": .string(request.subtitle.isEmpty ? request.title : request.subtitle),
                "body": .string(request.body), "detail": .string(request.detail),
                "actions": .array(request.actions.map { .string($0) }), "cwd": .string(request.cwd),
                "project": .string(request.cwd.isEmpty ? "" : Text.pathName(request.cwd)),
                "target_bundle": request.targetBundle.map { .string($0) } ?? .null, "at": .double(Files.now),
            ])
        }
        try? Files.atomicWrite(path(request.agent, request.session, ctx), JSON.object(data).dumps() + "\n")
    }

    /// 상태 이벤트 훅이 부른다. ended면 기록과 고정을 지운다. process: 에이전트 PID (훅만 넘긴다)
    public static func setStatus(_ agent: String, _ session: String, _ status: String, process: Int?, _ ctx: Context) {
        guard !session.isEmpty else { return }
        let file = path(agent, session, ctx)
        if status == "ended" {
            Pins.remove(agent, session, ctx)
            Files.remove(file)
            return
        }
        let previous = read(agent, session, ctx)
        let data: JSONObject = [
            "schema": .int(schema), "agent": .string(agent), "session": .string(session), "status": .string(status),
            "updated": .double(Files.now), "transcript": .null, "offset": .null,
            "agent_pid": process.map { .int($0) } ?? previous["agent_pid"] ?? .null,
        ]
        try? Files.atomicWrite(file, JSON.object(data).dumps() + "\n")
    }

    /// 기록된 상태, 없으면 fallback
    public static func currentOr(_ agent: String, _ session: String, _ fallback: String, _ ctx: Context) -> String {
        if let status = read(agent, session, ctx)["status"]?.string, !status.isEmpty { return status }
        return fallback
    }
}

/// 메뉴에 고정(핀)한 세션 (Python macagency/pins.py). 1단계는 훅이 쓰는 추가·제거만.
public enum Pins {
    static let schema = 1

    static func path(_ ctx: Context) -> String { ctx.stateHome + "/pins.json" }

    static func load(_ ctx: Context) -> [JSONObject] {
        guard let data = Files.readJSON(path(ctx))?.object, data["schema"]?.int == schema,
              let pins = data["pins"]?.array else { return [] }
        return pins.compactMap { $0.object }.filter { ($0["agent"]?.truthy ?? false) && ($0["session"]?.truthy ?? false) }
    }

    static func save(_ pins: [JSONObject], _ ctx: Context) {
        let data: JSON = ["schema": .int(schema), "pins": .array(pins.map { .object($0) })]
        try? Files.atomicWrite(path(ctx), data.dumps(indent: 2) + "\n")
    }

    @discardableResult
    static func add(_ agent: String, _ session: String, project: String, cwd: String, targetBundle: String?,
                    launch: String? = nil, _ ctx: Context) -> JSONObject {
        let pins = load(ctx)
        if let existing = pins.first(where: { $0["agent"]?.string == agent && $0["session"]?.string == session }) {
            return existing
        }
        var pin: JSONObject = ["agent": .string(agent), "session": .string(session), "project": .string(project),
                               "cwd": .string(cwd), "target_bundle": targetBundle.map { .string($0) } ?? .null,
                               "pinned_at": .double(Files.now)]
        if let launch, !launch.isEmpty { pin["launch"] = .string(launch) }
        save(pins + [pin], ctx)
        return pin
    }

    @discardableResult
    static func remove(_ agent: String, _ session: String, _ ctx: Context) -> Bool {
        let pins = load(ctx)
        let kept = pins.filter { !($0["agent"]?.string == agent && $0["session"]?.string == session) }
        if kept.count != pins.count { save(kept, ctx) }
        return kept.count != pins.count
    }
}

/// 새 세션(+) (Python macagency/launch.py). 1단계는 훅이 쓰는 link와 최근 폴더만.
public enum Launch {
    static let schema = 1
    static let recentLimit = 10

    static func recordPath(_ id: String, _ ctx: Context) -> String { ctx.stateHome + "/launches/\(id).json" }

    static func load(_ id: String, _ ctx: Context) -> JSONObject? {
        guard id.count == 32, id.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        guard let data = Files.readJSON(recordPath(id, ctx))?.object, data["schema"]?.int == schema else { return nil }
        return data
    }

    /// 세션 시작 훅: MACAGENCY_LAUNCH가 가리키는 실행 기록이 있으면 세션을 고정하고 '!'로 둔다
    @discardableResult
    public static func link(_ agent: String, _ session: String, targetBundle: String?, _ ctx: Context) -> Bool {
        guard var record = load(ctx.environment["MACAGENCY_LAUNCH"] ?? "", ctx), record["agent"]?.string == agent,
              !session.isEmpty, let id = record["id"]?.string else { return false }
        Pins.add(agent, session, project: record["project"]?.string ?? "", cwd: record["folder"]?.string ?? "",
                 targetBundle: targetBundle, launch: id, ctx)
        Sessions.setStatus(agent, session, "stop", process: nil, ctx)
        record["session"] = .string(session)
        record["linked"] = .double(Files.now)
        try? Files.atomicWrite(recordPath(id, ctx), JSON.object(record).dumps() + "\n")
        return true
    }

    static func recentPath(_ ctx: Context) -> String { ctx.stateHome + "/recent_folders.json" }

    public static func recentFolders(_ ctx: Context) -> [String] {
        guard let folders = Files.readJSON(recentPath(ctx))?["folders"]?.array else { return [] }
        return Array(folders.compactMap { $0.string }.filter(Files.isDirectory).prefix(recentLimit))
    }

    public static func rememberFolder(_ folder: String, _ ctx: Context) {
        guard !folder.isEmpty, Files.isDirectory(folder) else { return }
        let current = recentFolders(ctx)
        if current.first == folder { return }
        let folders = [folder] + current.filter { $0 != folder }
        let data: JSON = ["schema": .int(schema), "folders": .array(folders.prefix(recentLimit).map { .string($0) })]
        try? Files.atomicWrite(recentPath(ctx), data.dumps() + "\n")
    }
}

/// 결과를 JSON lines로 남긴다 (Python macagency/logs.py). 메뉴 막대가 최근 결과와 오류를 읽는다.
public enum Logs {
    public static func write(_ record: JSONObject, _ ctx: Context) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var entry: JSONObject = ["time": .string(formatter.string(from: Date()))]
        entry.merge(record)
        let line = JSON.object(entry).dumps() + "\n"
        let path = ctx.logFile
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        if let handle = FileHandle(forWritingAtPath: path) ?? {
            FileManager.default.createFile(atPath: path, contents: nil)
            return FileHandle(forWritingAtPath: path)
        }() {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            FileHandle.standardError.write(Data("macagency: 로그를 기록하지 못했습니다\n".utf8))
        }
    }
}
