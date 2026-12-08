import Foundation

/// 훅(엔진)과 메뉴 막대가 공유하는 대기열.
/// 대기 항목 <id>.json 과 응답 <id>.response 는 모두 "schema" 번호를 가진다.
public enum Pending {
    public static let schema = 1
    public static let version = "0.0.2"  // 대기 항목의 "macagency"
    static let responses = ["allow", "always", "deny", "click", "reply", "dismiss", "typed"]
    /// 요청의 actions와 상관없이 언제나 쓸 수 있는 응답: 창으로 이동, 결정 없이 닫기, 대상 앱에서 키 입력
    static let alwaysAllowed = ["click", "dismiss", "typed"]

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "_" || $0 == "-" }
    }

    /// Python _process_alive: 프로세스가 살아 있는지 (권한이 없어도 살아 있는 것으로 본다)
    static func processAlive(_ pid: JSON?) -> Bool {
        guard let pid else { return false }
        let number: Int?
        switch pid {
        case .number: number = pid.int ?? pid.double.map { Int($0) }
        case .string(let text): number = Int(text.pyStrip)
        case .bool(let flag): number = flag ? 1 : 0
        default: number = nil
        }
        guard let number, number > 0, number <= Int(Int32.max) else { return false }
        if kill(pid_t(number), 0) == 0 { return true }
        return errno == EPERM
    }

    /// 살아 있는 대기 항목 (오래된 순). 주인 프로세스가 죽은 항목은 지운다
    public static func load(_ ctx: Context) -> [JSONObject] {
        let directory = ctx.pendingDirectory
        var entries: [JSONObject] = []
        for name in listDirectory(directory).filter({ $0.hasSuffix(".json") }).sorted() {
            let path = directory + "/" + name
            guard let entry = Files.readJSON(path)?.object, let id = entry["id"]?.string, validID(id) else {
                if Files.exists(path) { Files.remove(path) }
                continue
            }
            if !processAlive(entry["pid"]) {
                Files.remove(path)
                Files.remove(directory + "/\(id).response")
                continue
            }
            entries.append(entry)
        }
        return entries.enumerated().sorted {
            let a = $0.element["created"]?.double ?? 0, b = $1.element["created"]?.double ?? 0
            return a == b ? $0.offset < $1.offset : a < b
        }.map { $0.element }
    }

    public static func find(_ id: String, _ ctx: Context) -> JSONObject? {
        load(ctx).first { $0["id"]?.string == id }
    }

    public static func writeResponse(_ id: String, _ action: String, text: String = "", _ ctx: Context) throws {
        guard validID(id) else { throw CommandError("유효하지 않은 대기 요청 ID입니다.") }
        guard let entry = find(id, ctx) else { throw CommandError("대기 중인 요청을 찾을 수 없습니다.") }
        guard entry["schema"]?.int == schema else {
            throw CommandError("이 요청은 다른 버전의 MacAgency가 만들었습니다 (schema \(entry["schema"]?.pythonRepr ?? "None")).")
        }
        let actions = entry["actions"]?.array?.compactMap { $0.string } ?? []
        guard alwaysAllowed.contains(action) || actions.contains(action) else {
            throw CommandError("이 요청에서 쓸 수 없는 응답입니다: \(action)")
        }
        if action == "reply" && text.pyStrip.isEmpty { throw CommandError("답장 내용이 비어 있습니다.") }
        let path = ctx.pendingDirectory + "/\(id).response"
        if Files.exists(path) { throw CommandError("이미 응답한 요청입니다.") }
        var response: JSONObject = ["schema": .int(schema), "action": .string(action)]
        if action == "reply" { response["text"] = .string(text) }
        try Files.atomicWrite(path, JSON.object(response).dumps() + "\n")
    }

    /// 대상 앱(맨 앞 앱)에서 키 입력이 있었다(메뉴 막대 앱이 감지, 설정 keyboard.dismiss_on_typing).
    /// 그 앱을 대상으로 기다리는 요청을 결정 없이 끝내, 사용자가 에이전트 자체 프롬프트에서 답하게 한다.
    /// 막 올라온 요청(minAge초 안)은 요청 직전에 치던 입력일 수 있어 건너뛴다. 끝낸 요청 id를 돌려준다
    @discardableResult
    public static func typedIn(_ bundle: String, minAge: Double = 1.0, _ ctx: Context) -> [String] {
        guard !bundle.isEmpty else { return [] }
        var ended: [String] = []
        for entry in load(ctx) where entry["target_bundle"]?.string == bundle {
            guard let id = entry["id"]?.string, Files.now - (entry["created"]?.double ?? 0) >= minAge else { continue }
            if (try? writeResponse(id, "typed", ctx)) != nil { ended.append(id) }
        }
        return ended
    }

    /// 메뉴에서 응답한다. click이면 대상 앱을 앞으로 가져온다
    public static func respond(_ id: String, _ action: String, text: String = "", _ ctx: Context) throws {
        guard let entry = find(id, ctx) else { throw CommandError("대기 중인 요청을 찾을 수 없습니다.") }
        if action == "reply" && text.pyStrip.isEmpty { return }  // 취소
        try writeResponse(id, action, text: text, ctx)
        if action == "click", let bundle = entry["target_bundle"]?.string, !bundle.isEmpty {
            _ = Child.spawn("/usr/bin/open", ["-b", bundle], captureOutput: false, newSession: true)
        }
    }
}

/// 요청을 기다리는 동안 대기열에 올려두고, 어떤 경로로 끝나든 지운다
final class PendingRequest {
    let requestID = Files.newID()
    let path: String
    let responsePath: String
    let actions: [String]
    private var signalSource: DispatchSourceSignal?

    init(_ request: Request, _ ctx: Context) throws {
        path = ctx.pendingDirectory + "/\(requestID).json"
        responsePath = ctx.pendingDirectory + "/\(requestID).response"
        actions = request.actions
        let entry: JSONObject = [
            "schema": .int(Pending.schema),
            "macagency": .string(Pending.version),
            "id": .string(requestID),
            "agent": .string(request.agent),
            "session": .string(request.session),
            "kind": .string(request.kind),
            "created": .double(Files.now),
            "cwd": .string(request.cwd),
            "project": .string(request.cwd.isEmpty ? "" : Summary.pathName(request.cwd)),
            "title": .string(request.title),
            "subtitle": .string(request.subtitle),
            "body": .string(request.body),
            "detail": .string(request.detail),
            "actions": .array(request.actions.map { .string($0) }),
            "pid": .int(Int(getpid())),
            "target_bundle": request.targetBundle.map { .string($0) } ?? .null,
        ]
        try Files.atomicWrite(path, JSON.object(entry).dumps() + "\n")
        // SIGTERM(훅 timeout)에서도 대기 항목을 지우고 끝낸다
        let paths = [path, responsePath]
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler {
            paths.forEach(Files.remove)
            exit(128 + SIGTERM)
        }
        source.resume()
        signalSource = source
    }

    func takeResponse() -> (action: String, text: String)? {
        guard let data = FileManager.default.contents(atPath: responsePath) else { return nil }
        Files.remove(responsePath)
        guard let response = (try? JSON.parse(data))?.object, response["schema"]?.int == Pending.schema,
              let action = response["action"]?.string, Pending.responses.contains(action) else { return nil }
        let text = response["text"] ?? .string("")
        guard let textValue = text.string else { return nil }
        if !Pending.alwaysAllowed.contains(action) && !actions.contains(action) { return nil }
        return (action, textValue)
    }

    func close() {
        Files.remove(path)
        Files.remove(responsePath)
        signalSource?.cancel()
        signalSource = nil
        signal(SIGTERM, SIG_DFL)
    }
}
