import Foundation

/// 훅(엔진)과 메뉴 막대가 공유하는 대기열. 메뉴 막대 앱의 허브(Hub)가 메모리에 들고 있다.
/// 같은 프로세스(앱)면 허브를 바로 부르고, 다른 프로세스(CLI·훅)면 소켓으로 묻는다. 앱이 없으면 대기열도 없다.
/// 대기 항목은 "schema" 번호를 가진다 (모르는 schema는 메뉴에서 응답 불가로 보인다).
public enum Pending {
    public static let schema = 1
    public static let version = "0.2.0"  // 대기 항목의 "macagency"
    static let responses = ["allow", "always", "accept_edits", "deny", "click", "reply", "dismiss", "typed"]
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

    /// 요청을 대기 항목으로 (허브에 보내는 형식)
    static func entry(_ request: Request, id: String) -> JSONObject {
        var entry = base(request, id: id)
        if let name = request.origin?.name, !name.isEmpty { entry["app"] = .string(name) }
        return entry
    }

    private static func base(_ request: Request, id: String) -> JSONObject {
        [
            "schema": .int(schema),
            "macagency": .string(version),
            "id": .string(id),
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
    }

    /// 기다리는 요청 (오래된 순). MACAGENCY_DEMO_PENDING 폴더가 있으면 그 안의 *.json (README 스크린샷용 데모)
    public static func load(_ ctx: Context) -> [JSONObject] {
        if let demo = ctx.environment["MACAGENCY_DEMO_PENDING"], !demo.isEmpty {
            let folder = ctx.expand(demo)
            return listDirectory(folder).filter { $0.hasSuffix(".json") }.sorted()
                .compactMap { Files.readJSON(folder + "/" + $0)?.object }
                .sorted { ($0["created"]?.double ?? 0) < ($1["created"]?.double ?? 0) }
        }
        if let hub = Hub.local(ctx) { return hub.entries() }
        guard let reply = HubClient.ask(["type": "state"], ctx), let list = reply["pending"]?.array else { return [] }
        return list.compactMap { $0.object }
    }

    public static func find(_ id: String, _ ctx: Context) -> JSONObject? {
        load(ctx).first { $0["id"]?.string == id }
    }

    /// 메뉴에서 응답한다. 빈 답장은 취소. click이면 대상 앱을 앞으로 가져온다
    public static func respond(_ id: String, _ action: String, text: String = "", _ ctx: Context) throws {
        guard validID(id), let entry = find(id, ctx) else { throw CommandError("대기 중인 요청을 찾을 수 없습니다.") }
        if action == "reply" && text.pyStrip.isEmpty { return }
        if let hub = Hub.local(ctx) {
            try hub.respond(id, action, text: text)
        } else {
            guard let reply = HubClient.ask(["type": "respond", "id": .string(id), "action": .string(action), "text": .string(text)], ctx) else {
                throw CommandError("메뉴 막대 앱이 실행 중이 아닙니다.")
            }
            if reply["type"]?.string != "ok" { throw CommandError(reply["message"]?.string ?? "응답하지 못했습니다.") }
        }
        if action == "click", let bundle = entry["target_bundle"]?.string, !bundle.isEmpty {
            Child.detach("/usr/bin/open", ["-b", bundle])
        }
    }

    /// 대상 앱(맨 앞 앱)에서 키 입력이 있었다 (메뉴 막대 앱이 감지). 앱 안에서만 의미가 있다
    @discardableResult
    public static func typedIn(_ bundle: String, minAge: Double = 1.0, _ ctx: Context) -> [String] {
        Hub.local(ctx)?.typedIn(bundle, minAge: minAge) ?? []
    }
}
