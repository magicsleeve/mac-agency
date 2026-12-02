import Foundation

/// 훅(엔진)과 메뉴 막대가 공유하는 대기열 (Python macagency/pending.py).
/// 대기 항목 <id>.json 과 응답 <id>.response 는 모두 "schema" 번호를 가진다.
public enum Pending {
    public static let schema = 1
    public static let version = "2.0.0"  // 대기 항목의 "macagency" (Python macagency.__version__)
    static let responses = ["allow", "always", "deny", "click", "reply", "dismiss"]
    /// 요청의 actions와 상관없이 언제나 쓸 수 있는 응답: 창으로 이동, 결정 없이 닫기
    static let alwaysAllowed = ["click", "dismiss"]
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
            "project": .string(request.cwd.isEmpty ? "" : Text.pathName(request.cwd)),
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
