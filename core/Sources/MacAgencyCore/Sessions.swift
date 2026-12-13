import Foundation

/// 세션별 마지막 상태. 고정한 세션의 아이콘에 쓴다.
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

    /// 요청이 끝난 뒤의 세션 상태를 남긴다. expired: 훅은 끝났지만 세션이 아직 기다리는 이유
    /// (timeout: 응답을 기다리다 시간이 지났다, handoff: 터미널에 있어서 에이전트 자체 프롬프트로 넘겼다)
    public static func record(_ request: Request, _ status: String, expired: String?, _ ctx: Context) {
        guard !request.session.isEmpty else { return }
        Files.locked(ctx) {
            let transcriptPath = transcript(request)
            let offset = transcriptPath.flatMap { Files.size($0) }
            let previous = read(request.agent, request.session, ctx)
            var data: JSONObject = [
                "schema": .int(schema), "agent": .string(request.agent), "session": .string(request.session),
                "status": .string(status), "updated": .double(Files.now),
                "transcript": transcriptPath.map { .string($0) } ?? .null,
                "offset": offset.map { .int($0) } ?? .null,
                "agent_pid": Processes.agentPID(ctx).map { .int($0) } ?? previous["agent_pid"] ?? .null,
                "target_bundle": previous["target_bundle"] ?? .null,
            ]
            if let candidate = previous["target_candidate"] { data["target_candidate"] = candidate }
            if let progress = carryProgress(previous, stopped: status == "stop") { data["progress"] = progress }
            if let expired, status == "permission" || status == "stop" {
                data["expired"] = .object([
                    "kind": .string(request.kind), "title": .string(request.subtitle.isEmpty ? request.title : request.subtitle),
                    "body": .string(request.body), "detail": .string(request.detail),
                    "actions": .array(request.actions.map { .string($0) }), "cwd": .string(request.cwd),
                    "project": .string(request.cwd.isEmpty ? "" : Summary.pathName(request.cwd)),
                    "target_bundle": request.targetBundle.map { .string($0) } ?? .null, "at": .double(Files.now),
                    "reason": .string(expired),
                ])
            }
            try? Files.atomicWrite(path(request.agent, request.session, ctx), JSON.object(data).dumps() + "\n")
        }
    }

    /// 상태 이벤트 훅이 부른다. ended면 기록과 고정을 지운다. process: 에이전트 PID (훅만 넘긴다)
    /// targetBundle: 사용자가 프롬프트를 보낼 때 맨 앞에 있던 앱 (없으면 이전 값 유지)
    /// prompted: 사용자가 새 지시를 보냈다 (완료 표시 없던 진행 상황은 멈춘 것으로 본다)
    public static func setStatus(_ agent: String, _ session: String, _ status: String, process: Int?,
                                 targetBundle: String? = nil, prompted: Bool = false, _ ctx: Context) {
        guard !session.isEmpty else { return }
        Files.locked(ctx) {
            let file = path(agent, session, ctx)
            if status == "ended" {
                Pins.remove(agent, session, ctx)
                Files.remove(file)
                return
            }
            let previous = read(agent, session, ctx)
            let target = adoptTarget(previous, observed: targetBundle, guess: { Processes.guessTargetBundle(ctx) })
            var data: JSONObject = [
                "schema": .int(schema), "agent": .string(agent), "session": .string(session), "status": .string(status),
                "updated": .double(Files.now), "transcript": .null, "offset": .null,
                "agent_pid": process.map { .int($0) } ?? previous["agent_pid"] ?? .null,
                "target_bundle": target.bundle,
            ]
            if let candidate = target.candidate { data["target_candidate"] = candidate }
            if let progress = carryProgress(previous, stopped: prompted || status == "stop") { data["progress"] = progress }
            try? Files.atomicWrite(file, JSON.object(data).dumps() + "\n")
        }
    }

    /// 에이전트가 MCP update_progress로 알린 진행 상황 (세션 기록의 progress).
    /// 다음 보고, 고정 해제, 세션 종료 때까지 남는다. 마지막 단계에 이르거나 done이면 완료로 본다
    public static func setProgress(_ agent: String, _ session: String, task: String, step: Int?, total: Int?, done: Bool,
                                   _ ctx: Context) {
        guard !session.isEmpty else { return }
        Files.locked(ctx) {
            var data = read(agent, session, ctx)
            if data.isEmpty {
                data = ["schema": .int(schema), "agent": .string(agent), "session": .string(session), "status": "working",
                        "updated": .double(Files.now), "transcript": .null, "offset": .null, "agent_pid": .null]
            }
            var progress: JSONObject = ["task": .string(task), "at": .double(Files.now)]
            if let step { progress["step"] = .int(step) }
            if let total { progress["total_steps"] = .int(total) }
            if done || (step != nil && total != nil && step! >= total!) { progress["done"] = true }
            data["progress"] = .object(progress)
            try? Files.atomicWrite(path(agent, session, ctx), JSON.object(data).dumps() + "\n")
        }
    }

    static func clearProgress(_ agent: String, _ session: String, _ ctx: Context) {
        Files.locked(ctx) {
            var data = read(agent, session, ctx)
            guard data["progress"] != nil else { return }
            data["progress"] = nil
            try? Files.atomicWrite(path(agent, session, ctx), JSON.object(data).dumps() + "\n")
        }
    }

    /// 기록을 새로 쓸 때 진행 상황을 넘긴다. 완료 표시 없이 작업이 끝났거나(stop) 새 지시를 받았으면 멈춘 것이다
    static func carryProgress(_ previous: JSONObject, stopped: Bool) -> JSON? {
        guard var progress = previous["progress"]?.object else { return nil }
        if stopped && progress["done"]?.bool != true { progress["stopped"] = true }
        return .object(progress)
    }

    /// menu-state용 진행 상황: state = running | done | stopped
    static func progressState(_ agent: String, _ session: String, _ ctx: Context) -> JSON {
        guard var progress = read(agent, session, ctx)["progress"]?.object else { return .null }
        let state = progress["done"]?.bool == true ? "done" : progress["stopped"]?.bool == true ? "stopped" : "running"
        progress["state"] = .string(state)
        progress["done"] = nil
        progress["stopped"] = nil
        return .object(progress)
    }

    /// 프롬프트 제출 때 맨 앞 앱이 늘 그 세션의 터미널은 아니다: 작업 중 입력해 둔 메시지는 턴이 끝난 뒤 제출되고,
    /// 예약·원격 프롬프트도 있다(2026-12-10, 대기 메시지가 Chrome을 맨 앞으로 기록해 Herdr로 돌아와도 거두지 못함).
    /// 그래서 한 번 본 다른 앱으로 바로 바꾸지 않는다. 처음 보거나, 환경 변수 추정과 같거나, 두 번 연달아 보면 바꾸고,
    /// 아니면 후보(target_candidate)로만 둔다
    static func adoptTarget(_ previous: JSONObject, observed: String?, guess: () -> String?) -> (bundle: JSON, candidate: JSON?) {
        let current = previous["target_bundle"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let candidate = previous["target_candidate"]
        guard let observed, !observed.isEmpty else { return (current.map { .string($0) } ?? .null, candidate) }
        if current == nil || observed == current || observed == guess() || candidate?.string == observed {
            return (.string(observed), nil)
        }
        return (.string(current!), .string(observed))
    }

    /// 이 세션의 터미널로 관찰한 앱 (상태 훅이 남긴다). 환경 변수로 추정한 값보다 먼저 쓴다:
    /// Herdr·tmux처럼 TERM_PROGRAM이나 조상 프로세스로는 화면을 그리는 앱을 알 수 없는 경우가 있다
    public static func observedTarget(_ agent: String, _ session: String, _ ctx: Context) -> String? {
        guard !session.isEmpty, let value = read(agent, session, ctx)["target_bundle"]?.string, !value.isEmpty else { return nil }
        return value
    }

    static let keepSeconds = 7.0 * 86400

    static func files(_ agent: String, _ ctx: Context) -> [String] {
        let directory = ctx.stateHome + "/sessions"
        return listDirectory(directory).filter { $0.hasPrefix(agent + "-") && $0.hasSuffix(".json") }.map { directory + "/" + $0 }
    }

    /// 시간이 지나 끝난 요청 중 세션이 아직 그대로 기다리는 것 (menu-state). 에이전트가 종료됐으면 뺀다
    public static func expiredRequests(_ agent: String, _ ctx: Context) -> [JSONObject] {
        var result: [JSONObject] = []
        for path in files(agent, ctx) {
            guard let data = Files.readJSON(path)?.object, data["schema"]?.int == schema,
                  var expired = data["expired"]?.object else { continue }
            guard let status = data["status"]?.string, ["permission", "stop"].contains(status),
                  Files.now - (data["updated"]?.double ?? 0) <= keepSeconds else { continue }
            if let pid = data["agent_pid"], pid.truthy, !Pending.processAlive(pid) { continue }
            expired["session"] = data["session"] ?? .null
            result.append(expired)
        }
        return result.sorted { ($0["at"]?.double ?? 0) < ($1["at"]?.double ?? 0) }
    }

    /// 메뉴의 ✕: 시간 초과 표시만 지운다 (세션 상태는 그대로)
    @discardableResult
    public static func clearExpired(_ agent: String, _ session: String, _ ctx: Context) -> Bool {
        Files.locked(ctx) {
            var data = read(agent, session, ctx)
            guard data["expired"] != nil else { return false }
            data["expired"] = nil
            do { try Files.atomicWrite(path(agent, session, ctx), JSON.object(data).dumps() + "\n") } catch { return false }
            return true
        }
    }

    /// permission | stop | working. 기록이 없거나 오래됐으면 working
    public static func current(_ agent: String, _ session: String, _ ctx: Context) -> String {
        guard let data = Files.readJSON(path(agent, session, ctx))?.object, data["schema"]?.int == schema else { return "working" }
        if Files.now - (data["updated"]?.double ?? 0) > keepSeconds { return "working" }
        let status = data["status"]?.string ?? ""
        return ["permission", "stop"].contains(status) ? status : "working"
    }

    /// 그 에이전트 프로세스에서 가장 최근에 기록된 세션 ID
    public static func findByProcess(_ agent: String, _ process: Int, _ ctx: Context) -> String? {
        var best: JSONObject?
        for path in files(agent, ctx) {
            guard let data = Files.readJSON(path)?.object, data["schema"]?.int == schema, data["agent"]?.string == agent,
                  data["agent_pid"]?.int == process, data["session"]?.truthy == true else { continue }
            if best == nil || (data["updated"]?.double ?? 0) > (best?["updated"]?.double ?? 0) { best = data }
        }
        return best?["session"]?.string
    }

    public static func prune(_ ctx: Context) {
        let directory = ctx.stateHome + "/sessions"
        for name in listDirectory(directory) where name.hasSuffix(".json") {
            let file = directory + "/" + name
            if let mtime = modificationTime(file), Files.now - mtime > keepSeconds { Files.remove(file) }
        }
    }

    /// 기록된 상태, 없으면 fallback
    public static func currentOr(_ agent: String, _ session: String, _ fallback: String, _ ctx: Context) -> String {
        if let status = read(agent, session, ctx)["status"]?.string, !status.isEmpty { return status }
        return fallback
    }
}

/// 메뉴에 고정(핀)한 세션. 1단계는 훅이 쓰는 추가·제거만.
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
        Files.locked(ctx) {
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
    }

    /// 대기 요청이 속한 세션을 고정한다
    @discardableResult
    public static func addFromRequest(_ id: String, _ ctx: Context) throws -> JSONObject {
        guard let entry = Pending.find(id, ctx) else { throw CommandError("대기 중인 요청을 찾을 수 없습니다.") }
        guard let session = entry["session"]?.string, !session.isEmpty else {
            throw CommandError("세션 정보가 없는 요청입니다 (이전 버전 훅).")
        }
        return add(entry["agent"]?.string ?? "", session, project: entry.truthyString("project") ?? "",
                   cwd: entry.truthyString("cwd") ?? "", targetBundle: entry["target_bundle"]?.string, ctx)
    }

    /// 시간이 지난 요청 카드에서 그 세션을 고정한다
    @discardableResult
    public static func addFromExpired(_ agent: String, _ session: String, _ ctx: Context) throws -> JSONObject {
        guard let found = Sessions.expiredRequests(agent, ctx).first(where: { $0["session"]?.string == session }) else {
            throw CommandError("시간이 지난 요청을 찾을 수 없습니다.")
        }
        return add(agent, session, project: found.truthyString("project") ?? "", cwd: found.truthyString("cwd") ?? "",
                   targetBundle: found["target_bundle"]?.string, ctx)
    }

    /// 이 프로세스를 실행한 에이전트의 지금 세션 (MCP 서버에서 부른다)
    static func currentSession(_ agent: String, _ ctx: Context) throws -> String {
        guard let process = Processes.agentPID(ctx) else {
            throw CommandError("Couldn't find the \(agent) process that started this command.")
        }
        guard let session = Sessions.findByProcess(agent, process, ctx) else {
            throw CommandError("Mac Agency hasn't seen this \(agent) session yet. Its hooks record a session when you send a "
                               + "message; if Mac Agency was installed after this session started, restart the session.")
        }
        return session
    }

    /// 에이전트가 자기 세션을 고정한다 (MCP pin_session)
    public static func pinCurrent(_ agent: String, cwd: String, targetBundle: String?, _ ctx: Context) throws -> JSONObject {
        let session = try currentSession(agent, ctx)
        let targetBundle = Sessions.observedTarget(agent, session, ctx) ?? targetBundle
        var trimmed = cwd
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        let project = cwd.isEmpty ? "" : (trimmed.split(separator: "/").last.map(String.init) ?? "")
        return add(agent, session, project: project, cwd: cwd, targetBundle: targetBundle, ctx)
    }

    public static func unpinCurrent(_ agent: String, _ ctx: Context) throws -> Bool {
        remove(agent, try currentSession(agent, ctx), ctx)
    }

    /// 완료한 진행 상황은 그 세션의 터미널(대상 앱)로 돌아오면 지운다. 메뉴 막대 앱이 앱 전환을 보고 부른다. 지웠으면 true
    public static func clearDoneProgress(frontmost: String, _ ctx: Context) -> Bool {
        Files.locked(ctx) {
            var cleared = false
            for pin in load(ctx) {
                guard let agent = pin["agent"]?.string, let session = pin["session"]?.string,
                      Sessions.read(agent, session, ctx)["progress"]?["done"]?.bool == true,
                      (Sessions.observedTarget(agent, session, ctx) ?? pin["target_bundle"]?.string) == frontmost else { continue }
                Sessions.clearProgress(agent, session, ctx)
                cleared = true
            }
            return cleared
        }
    }

    /// menu-state용: 고정한 세션과 지금 상태. 승인 대기가 있으면 그것을, 없으면 답장 대기를 가리킨다
    public static func forAgent(_ agent: String, _ entries: [JSONObject], _ ctx: Context) -> [JSONObject] {
        var result: [JSONObject] = []
        for pin in load(ctx) where pin["agent"]?.string == agent {
            let session = pin["session"]?.string ?? ""
            let mine = entries.enumerated()
                .filter { $0.element["agent"]?.string == agent && $0.element["session"]?.string == session }
                .sorted {
                    let a = ($0.element["kind"]?.string != "permission", $0.element["created"]?.double ?? 0)
                    let b = ($1.element["kind"]?.string != "permission", $1.element["created"]?.double ?? 0)
                    if a.0 != b.0 { return !a.0 }
                    return a.1 == b.1 ? $0.offset < $1.offset : a.1 < b.1
                }.map { $0.element }
            let status: JSON
            if let first = mine.first {
                status = first["kind"] ?? .null
            } else {
                let current = Sessions.current(agent, session, ctx)
                status = .string(["permission", "stop"].contains(current) ? current : "none")
            }
            result.append(["session": .string(session), "project": .string(pin.truthyString("project") ?? ""),
                           "cwd": .string(pin.truthyString("cwd") ?? ""), "target_bundle": pin["target_bundle"] ?? .null,
                           "status": status, "pending_id": mine.first?["id"] ?? .null,
                           "progress": Sessions.progressState(agent, session, ctx)])
        }
        return result
    }

    @discardableResult
    public static func remove(_ agent: String, _ session: String, _ ctx: Context) -> Bool {
        Files.locked(ctx) {
            let pins = load(ctx)
            let kept = pins.filter { !($0["agent"]?.string == agent && $0["session"]?.string == session) }
            if kept.count != pins.count { save(kept, ctx) }
            Sessions.clearProgress(agent, session, ctx)  // 진행 상황은 고정한 카드에만 보인다
            return kept.count != pins.count
        }
    }
}

/// 새 세션(+). 1단계는 훅이 쓰는 link와 최근 폴더만.
public enum Launch {
    static let schema = 1
    static let recentLimit = 10
    public static let agents = ["claude", "codex", "copilot", "kiro"]  // 세션 시작 훅이 있는 에이전트만 (Antigravity는 없음)
    /// 고정 첫 지시를 함께 넘기는 에이전트. 짧게 답하면 작업 완료 훅이 기다리는 동안 메뉴에서 첫 지시를 입력할 수 있다.
    /// Copilot·Kiro는 훅으로 답장을 넘길 수 없어 넘기지 않는다 (터미널에서 입력)
    static let greetingAgents: Set<String> = ["claude", "codex"]
    static let startingSeconds = 120.0  // 이 시간 안에 시작 훅이 오지 않으면 "시작 중" 표시를 거둔다
    static let keepSeconds = 7.0 * 86400

    static func directory(_ ctx: Context) -> String { ctx.stateHome + "/launches" }

    static func script(_ folder: String, _ id: String, _ command: String, _ ctx: Context) -> String {
        [
            "#!/bin/sh",
            "# MacAgency 새 세션. 실행 기록: \(recordPath(id, ctx))",
            "cd \(shellQuote(folder)) || exit 1",
            "export MACAGENCY_LAUNCH=\(id)",
            // 로그인·대화형 셸이어야 사용자의 PATH(nvm, brew 등)가 잡힌다
            "exec \"${SHELL:-/bin/zsh}\" -lic \(shellQuote(command))",
            "",
        ].joined(separator: "\n")
    }

    /// 새 터미널에서 에이전트를 실행한다. 세션 시작 훅이 link()로 그 세션을 고정한다
    @discardableResult
    public static func launch(_ agent: String, _ folder: String, _ ctx: Context) throws -> JSONObject {
        guard agents.contains(agent) else { throw CommandError("새 세션을 지원하지 않는 에이전트: \(agent)") }
        let folder = ctx.expand(folder)
        guard Files.isDirectory(folder) else { throw CommandError("폴더가 없습니다: \(folder)") }
        let values = UserSettings.load(ctx)
        let greeting = greetingAgents.contains(agent)
        var command = values["launch.\(agent).command"]?.string ?? agent
        if greeting { command += " " + shellQuote(I18n.t("launch_greeting", ctx)) }
        let id = Files.newID()
        let scriptPath = directory(ctx) + "/\(id).command"
        try Files.atomicWrite(scriptPath, script(folder, id, command, ctx))
        chmod(scriptPath, 0o700)
        let record: JSONObject = ["schema": .int(schema), "id": .string(id), "agent": .string(agent), "folder": .string(folder),
                                  "project": .string(Summary.pathName(folder)), "created": .double(Files.now), "session": .null,
                                  "greeting": .bool(greeting)]
        try Files.atomicWrite(recordPath(id, ctx), JSON.object(record).dumps() + "\n")
        rememberFolder(folder, ctx)
        let fields = ["script": scriptPath, "folder": folder, "agent": agent, "command": command, "launch": id]
        var line = values["launch.terminal"]?.string ?? "open -a Terminal {script}"
        // 자리표시자를 한 번에 바꾼다 (바꾼 값 안의 {…}는 다시 바꾸지 않는다)
        let pattern = try NSRegularExpression(pattern: "\\{(script|folder|agent|command|launch)\\}")
        var output = ""
        var last = line.startIndex
        for match in pattern.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard let whole = Range(match.range, in: line), let name = Range(match.range(at: 1), in: line) else { continue }
            output += line[last..<whole.lowerBound] + shellQuote(fields[String(line[name])] ?? "")
            last = whole.upperBound
        }
        line = output + line[last...]
        Child.detach("/bin/sh", ["-c", line], directory: folder)
        return record
    }

    /// 아직 세션 시작 훅이 오지 않은 실행 (메뉴의 '…' 아이콘)
    public static func starting(_ agent: String, now: Double? = nil, _ ctx: Context) -> [JSONObject] {
        let now = now ?? Files.now
        var found: [JSONObject] = []
        for name in listDirectory(directory(ctx)).filter({ $0.hasSuffix(".json") }).sorted() {
            guard let record = load(String(name.dropLast(5)), ctx), record["agent"]?.string == agent,
                  !(record["session"]?.truthy ?? false), now - (record["created"]?.double ?? 0) < startingSeconds else { continue }
            found.append(["id": record["id"] ?? .null, "project": .string(record.truthyString("project") ?? ""),
                          "folder": record["folder"] ?? .null, "created": record["created"] ?? .null])
        }
        return found
    }

    public static func prune(now: Double? = nil, _ ctx: Context) {
        let now = now ?? Files.now
        for name in listDirectory(directory(ctx)) {
            let file = directory(ctx) + "/" + name
            if let mtime = modificationTime(file), now - mtime > keepSeconds { Files.remove(file) }
        }
    }

    static func recordPath(_ id: String, _ ctx: Context) -> String { ctx.stateHome + "/launches/\(id).json" }

    static func load(_ id: String, _ ctx: Context) -> JSONObject? {
        guard id.count == 32, id.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        guard let data = Files.readJSON(recordPath(id, ctx))?.object, data["schema"]?.int == schema else { return nil }
        return data
    }

    /// 세션 시작 훅: MACAGENCY_LAUNCH가 가리키는 실행 기록이 있으면 세션을 고정하고 '!'로 둔다
    @discardableResult
    public static func link(_ agent: String, _ session: String, targetBundle: String?, _ ctx: Context) -> Bool {
        Files.locked(ctx) {
            guard var record = load(ctx.environment["MACAGENCY_LAUNCH"] ?? "", ctx), record["agent"]?.string == agent,
                  !session.isEmpty, let id = record["id"]?.string else { return false }
            Pins.add(agent, session, project: record["project"]?.string ?? "", cwd: record["folder"]?.string ?? "",
                     targetBundle: targetBundle, launch: id, ctx)
            // 첫 지시를 함께 넘겼으면 그 답을 쓰는 중(–), 아니면 첫 지시 대기(!)
            Sessions.setStatus(agent, session, record["greeting"]?.bool == true ? "working" : "stop", process: nil, ctx)
            record["session"] = .string(session)
            record["linked"] = .double(Files.now)
            try? Files.atomicWrite(recordPath(id, ctx), JSON.object(record).dumps() + "\n")
            return true
        }
    }

    /// 고정 첫 지시에 답한 첫 작업 완료인지. 맞으면 표시하고 true (한 번만).
    /// 새 터미널이 맨 앞에 떠 있으니, 이 완료는 터미널을 보고 있어도 메뉴에 올려 첫 지시를 받는다
    public static func takeGreeting(_ agent: String, _ session: String, _ ctx: Context) -> Bool {
        guard !session.isEmpty else { return false }
        return Files.locked(ctx) {
            for name in listDirectory(directory(ctx)).filter({ $0.hasSuffix(".json") }) {
                guard var record = load(String(name.dropLast(5)), ctx), record["agent"]?.string == agent,
                      record["session"]?.string == session, record["greeting"]?.bool == true,
                      record["greeted"] == nil, let id = record["id"]?.string else { continue }
                record["greeted"] = .double(Files.now)
                try? Files.atomicWrite(recordPath(id, ctx), JSON.object(record).dumps() + "\n")
                return true
            }
            return false
        }
    }

    static func recentPath(_ ctx: Context) -> String { ctx.stateHome + "/recent_folders.json" }

    public static func recentFolders(_ ctx: Context) -> [String] {
        guard let folders = Files.readJSON(recentPath(ctx))?["folders"]?.array else { return [] }
        let existing = folders.compactMap { $0.string }.filter(Files.isDirectory)
        // 예전에는 요청마다 cwd를 넣어 하위 폴더(build/…, .local/…)가 쌓였다: 목록의 다른 폴더 안에 있는 것은 뺀다
        let roots = existing.filter { folder in !existing.contains { $0 != folder && folder.hasPrefix($0 + "/") } }
        return Array(roots.prefix(recentLimit))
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

/// 결과를 JSON lines로 남긴다. 메뉴 막대가 최근 결과와 오류를 읽는다.
public enum Logs {
    /// 로그 회전: 쓰고 나서 이 크기를 넘으면 hook.log → hook.log.1로 바꾼다(이전 .1은 지운다). 최대 약 2배를 쓴다
    static let rotateBytes: UInt64 = 2 * 1024 * 1024

    /// 최근 기록 (끝 maxBytes에서 limit줄)
    public static func tail(limit: Int = 50, maxBytes: Int = 32 * 1024, _ ctx: Context) -> [JSONObject] {
        guard let lines = Files.tailLines(ctx.logFile, maxBytes: maxBytes) else { return [] }
        return lines.suffix(limit).compactMap { (try? JSON.parse($0))?.object }
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    public static func write(_ record: JSONObject, _ ctx: Context) {
        var entry: JSONObject = ["time": .string(formatter.string(from: Date()))]
        entry.merge(record)
        let line = JSON.object(entry).dumps() + "\n"
        let path = ctx.logFile
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        // O_APPEND: 훅 여러 개가 동시에 써도 한 번의 write는 파일 끝에 붙어 서로 덮지 않는다
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            FileHandle.standardError.write(Data("macagency: 로그를 기록하지 못했습니다\n".utf8))
            return
        }
        defer { close(fd) }
        let bytes = Array(line.utf8)
        _ = bytes.withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count) }
        var mine = stat()
        guard fstat(fd, &mine) == 0, UInt64(mine.st_size) > rotateBytes else { return }
        // 회전은 그 파일에 잠금을 걸고 한 번만: 다른 훅이 먼저 바꿨으면(경로가 다른 파일을 가리킴) 그대로 둔다.
        // 막지 않으면 둘째 훅이 방금 넘긴 .1을 지운다. 바꾸는 순간 열려 있던 핸들은 .1에 마저 쓴다
        while flock(fd, LOCK_EX) != 0 && errno == EINTR {}
        var current = stat()
        guard stat(path, &current) == 0, current.st_ino == mine.st_ino, current.st_dev == mine.st_dev else { return }
        rename(path, path + ".1")  // 이전 .1은 덮어쓴다
    }
}
