import Foundation

/// 메뉴 막대 앱(허브)과 짧게 뜨는 프로세스(훅·상태표시줄 명령·CLI) 사이의 통신.
/// 앱이 <상태 폴더>/app.sock에서 연결을 받고, 메시지는 줄 단위 JSON이다. 모든 메시지에 "schema"가 붙는다.
/// 요청 하나에 연결 하나: 연결이 살아 있는 동안이 요청의 수명이다. 앱이 없으면(연결 실패) 관여하지 않는다.
/// 설계: docs/design/app-hub.md
public enum HubWire {
    public static let schema = 1
}

extension Context {
    /// 메뉴 막대 앱의 소켓. 유닉스 소켓 경로는 104바이트 제한이 있어 테스트는 MACAGENCY_SOCKET으로 짧은 경로를 쓴다
    public var socketPath: String {
        if let configured = environment["MACAGENCY_SOCKET"], !configured.isEmpty { return expand(configured) }
        return stateHome + "/app.sock"
    }
}

/// 줄 단위 JSON 연결 (양쪽 공용). 읽기는 한 스레드에서만, 쓰기는 어느 스레드에서나 한다
public final class HubConnection {
    public enum Received { case message(JSONObject), none, closed }

    let fd: Int32
    private var buffer = Data()
    private var eof = false
    private let writeLock = NSLock()
    private var isClosed = false

    init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: 2, tv_usec: 0)  // 상대가 읽지 않아도 쓰기가 오래 막히지 않게
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit { close() }

    /// 다른 스레드에서 연결을 끊는다 (읽던 쪽은 .closed를 받는다)
    public func shutdown() {
        writeLock.lock()
        if !isClosed { Darwin.shutdown(fd, SHUT_RDWR) }
        writeLock.unlock()
    }

    public func close() {
        writeLock.lock()
        if !isClosed {
            isClosed = true
            Darwin.close(fd)
        }
        writeLock.unlock()
    }

    @discardableResult
    public func send(_ message: JSONObject) -> Bool {
        var payload = message
        payload["schema"] = .int(HubWire.schema)
        let bytes = Array((JSON.object(payload).dumps() + "\n").utf8)
        writeLock.lock()
        defer { writeLock.unlock() }
        if isClosed { return false }
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress! + offset, bytes.count - offset) }
            if written < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += written
        }
        return true
    }

    /// 한 줄을 받는다. timeout 안에 없으면 .none, 끊기면 .closed. 해석할 수 없는 줄은 건너뛴다
    public func receive(timeout: Double) -> Received {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let index = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<index]
                buffer.removeSubrange(buffer.startIndex...index)
                if let message = (try? JSON.parse(Data(line)))?.object { return .message(message) }
                continue
            }
            if eof { return .closed }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let milliseconds = Int32(max(0, min(deadline.timeIntervalSinceNow, 86_400)) * 1000)
            let ready = poll(&descriptor, 1, milliseconds)
            if ready < 0 {
                if errno == EINTR { continue }
                eof = true
                continue
            }
            if ready == 0 { return .none }
            var chunk = [UInt8](repeating: 0, count: 65_536)
            let count = read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 {
                eof = true
                continue
            }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }
}

/// 훅·명령 쪽
public enum HubClient {
    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    /// 앱에 연결한다. 앱이 없으면(소켓 없음·듣는 쪽 없음) nil
    public static func connect(_ ctx: Context, timeout: Double = 1) -> HubConnection? {
        connect(path: ctx.socketPath, timeout: timeout)
    }

    static func connect(path: String, timeout: Double) -> HubConnection? {
        guard var address = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // 논블로킹으로 연결해, 앱이 멈춰 있어도 오래 기다리지 않는다
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if result != 0 {
            guard errno == EINPROGRESS || errno == EAGAIN else {
                Darwin.close(fd)
                return nil
            }
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var failure: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard poll(&descriptor, 1, Int32(timeout * 1000)) == 1,
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length) == 0, failure == 0 else {
                Darwin.close(fd)
                return nil
            }
        }
        _ = fcntl(fd, F_SETFL, flags)
        return HubConnection(fd: fd)
    }

    /// 앱이 떠 있는지
    public static func alive(_ ctx: Context, timeout: Double = 0.5) -> Bool {
        guard let connection = connect(ctx, timeout: timeout) else { return false }
        connection.close()
        return true
    }

    /// 보내고 잊는다 (상태표시줄 사용량·활동 신호). 앱이 없으면 아무것도 하지 않는다
    public static func fire(_ message: JSONObject, _ ctx: Context, timeout: Double = 0.2) {
        guard let connection = connect(ctx, timeout: timeout) else { return }
        connection.send(message)
        connection.close()
    }

    /// 묻고 답을 받는다 (CLI의 state·respond). 앱이 없으면 nil
    public static func ask(_ message: JSONObject, _ ctx: Context, timeout: Double = 3) -> JSONObject? {
        guard let connection = connect(ctx, timeout: timeout) else { return nil }
        defer { connection.close() }
        guard connection.send(message), case .message(let reply) = connection.receive(timeout: timeout) else { return nil }
        return reply
    }
}

/// 앱 쪽 소켓 서버. 연결마다 스레드 하나
final class HubServer {
    let path: String
    private let fd: Int32
    private let lock = NSLock()
    private var stopped = false

    /// 다른 앱이 이미 듣고 있으면 뺏지 않고 nil
    init?(path: String, onConnection: @escaping (HubConnection) -> Void) {
        if let other = HubClient.connect(path: path, timeout: 0.5) {
            other.close()
            return nil
        }
        guard var address = HubClient.address(path) else { return nil }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(path)  // 지난 실행이 남긴 소켓 파일
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 32) == 0 else {
            Darwin.close(fd)
            return nil
        }
        chmod(path, 0o600)  // 이 사용자만
        self.path = path
        self.fd = fd
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(fd, nil, nil)
                // 멈출 때는 stop()이 스스로 연결해 깨운다. 듣는 소켓은 이 스레드가 닫는다
                // (다른 스레드에서 닫으면 accept가 깨지 않고, 같은 번호가 다른 소켓에 다시 쓰이면 그 연결을 가로챈다)
                if self.isStopped {
                    if client >= 0 { Darwin.close(client) }
                    Darwin.close(fd)
                    return
                }
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    Thread.sleep(forTimeInterval: 0.05)
                    continue
                }
                let connection = HubConnection(fd: client)
                Thread.detachNewThread { onConnection(connection) }
            }
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    func stop() {
        lock.lock()
        let first = !stopped
        stopped = true
        lock.unlock()
        guard first else { return }
        HubClient.connect(path: path, timeout: 0.5)?.close()  // accept 중인 스레드를 깨운다
        unlink(path)
    }
}

/// 알림 하나 (앱이 UNUserNotificationCenter로 띄운다)
public struct Banner {
    public let id: String
    public let title: String
    public let subtitle: String
    public let body: String
    /// none | yesno | always | edits | reply
    public let buttons: String
    public let timeout: Double
    /// 눌렀을 때 앞으로 가져올 앱 (대상 앱)
    public let activate: String?
    public let language: String
    /// 기다리지 않는 알림 (응답을 돌려줄 곳이 없다)
    public let detached: Bool
}

/// 알림을 실제로 띄우는 쪽 (앱: UNUserNotificationCenter, 테스트: 가짜)
public protocol BannerPresenter: AnyObject {
    func show(_ banner: Banner, _ hub: Hub)
    func remove(_ id: String)
}

/// 메뉴 막대 앱 안의 허브: 기다리는 요청(메모리), 알림, Claude 사용량
public final class Hub {
    public let ctx: Context
    public var presenter: BannerPresenter?
    /// 대기열·사용량이 바뀜 (아무 스레드에서나 불린다)
    public var onChange: (() -> Void)?

    private final class Waiting {
        let entry: JSONObject
        let connection: HubConnection
        var answered = false
        init(_ entry: JSONObject, _ connection: HubConnection) {
            self.entry = entry
            self.connection = connection
        }
    }

    private let lock = NSLock()
    private var server: HubServer?
    private var waiting: [String: Waiting] = [:]
    private var order: [String] = []
    private var usage: ClaudeUsage
    /// 직접 보낸 메시지를 띄운 시각 (보낸 쪽별, 최근 1분)
    private var messageTimes: [String: [Double]] = [:]
    /// 한 곳에서 1분에 띄울 수 있는 메시지 수. 반복문에서 잘못 부른 프로그램이 알림을 도배하지 않게
    static let messagesPerMinute = 10
    /// 맨 앞 앱 (앱이 setFrontmost로 알려 준다). 바깥 nil은 아직 모름
    private var front: String??
    /// 맨 앞 앱이 바뀌면 알려 줄 연결 (watch-front를 보낸 훅)
    private var frontWatchers: [ObjectIdentifier: HubConnection] = [:]
    /// front 메시지를 보내는 큐: 앱 전환 알림(메인 스레드)이 소켓 쓰기에 막히지 않고, 보내는 순서는 지킨다
    private let frontQueue = DispatchQueue(label: "macagency.hub.front")

    private static let registryLock = NSLock()
    private static var registry: [String: Hub] = [:]

    /// 같은 프로세스에서 돌고 있는 허브 (앱 안, 테스트)
    public static func local(_ ctx: Context) -> Hub? {
        registryLock.lock()
        defer { registryLock.unlock() }
        return registry[ctx.socketPath]
    }

    init(_ ctx: Context, presenter: BannerPresenter?) {
        self.ctx = ctx
        self.presenter = presenter
        usage = ClaudeUsage(path: ctx.stateHome + "/usage/claude.json")
    }

    /// 소켓을 열고 연결을 받기 시작한다. 다른 앱이 이미 떠 있으면 nil
    public static func start(_ ctx: Context, presenter: BannerPresenter?) -> Hub? {
        let hub = Hub(ctx, presenter: presenter)
        guard let server = HubServer(path: ctx.socketPath, onConnection: { [weak hub] connection in
            guard let hub else { return connection.close() }
            hub.serve(connection)
        }) else { return nil }
        hub.server = server
        registryLock.lock()
        registry[ctx.socketPath] = hub
        registryLock.unlock()
        return hub
    }

    public func stop() {
        Self.registryLock.lock()
        if Self.registry[ctx.socketPath] === self { Self.registry[ctx.socketPath] = nil }
        Self.registryLock.unlock()
        server?.stop()
        lock.lock()
        let connections = waiting.values.map { $0.connection }
        lock.unlock()
        connections.forEach { $0.shutdown() }
    }

    // MARK: 맨 앞 앱

    /// 맨 앞 앱이 바뀌었다 (앱이 didActivateApplicationNotification을 보고 부른다). 기다리는 훅에 알린다
    public func setFrontmost(_ bundle: String?) {
        lock.lock()
        front = .some(bundle)
        pushFront(bundle, to: Array(frontWatchers.values))
        lock.unlock()
    }

    /// lock 안에서 부른다: 큐에 넣는 순서가 front를 바꾼 순서와 같아야 한다
    private func pushFront(_ bundle: String?, to targets: [HubConnection], known: Bool = true) {
        guard !targets.isEmpty else { return }
        var message: JSONObject = ["type": "front", "bundle": bundle.map { .string($0) } ?? .null]
        if !known { message["known"] = .bool(false) }
        frontQueue.async { targets.forEach { $0.send(message) } }
    }

    // MARK: 대기열

    /// 기다리는 요청 (오래된 순)
    public func entries() -> [JSONObject] {
        lock.lock()
        let list = order.compactMap { waiting[$0]?.entry }
        lock.unlock()
        return list.enumerated().sorted {
            let a = $0.element["created"]?.double ?? 0, b = $1.element["created"]?.double ?? 0
            return a == b ? $0.offset < $1.offset : a < b
        }.map { $0.element }
    }

    /// 메뉴·알림·키 입력의 응답을 그 요청의 훅에 보낸다
    public func respond(_ id: String, _ action: String, text: String = "", source: String = "menu") throws {
        lock.lock()
        guard let item = waiting[id] else {
            lock.unlock()
            throw CommandError("대기 중인 요청을 찾을 수 없습니다.")
        }
        let actions = item.entry["actions"]?.array?.compactMap { $0.string } ?? []
        guard Pending.responses.contains(action), Pending.alwaysAllowed.contains(action) || actions.contains(action) else {
            lock.unlock()
            throw CommandError("이 요청에서 쓸 수 없는 응답입니다: \(action)")
        }
        if action == "reply" && text.pyStrip.isEmpty {
            lock.unlock()
            throw CommandError("답장 내용이 비어 있습니다.")
        }
        guard !item.answered else {
            lock.unlock()
            throw CommandError("이미 응답한 요청입니다.")
        }
        item.answered = true
        lock.unlock()
        presenter?.remove(id)
        var message: JSONObject = ["type": "response", "id": .string(id), "action": .string(action), "source": .string(source)]
        if action == "reply" { message["text"] = .string(text) }
        guard item.connection.send(message) else { throw CommandError("요청이 이미 끝났습니다.") }
    }

    /// 알림에서 누른 결과 (BannerPresenter가 부른다). dismissed는 결정 없이 끝낸다
    public func answered(banner id: String, _ action: String, text: String = "") {
        let mapped = action == "dismissed" ? "dismiss" : action
        if mapped == "reply" && text.pyStrip.isEmpty {
            try? respond(id, "dismiss", source: "notification")
            return
        }
        try? respond(id, mapped, text: text, source: "notification")
    }

    /// 대상 앱(맨 앞 앱)에서 키 입력이 있었다(설정 keyboard.dismiss_on_typing). 그 앱을 기다리는 요청을 결정 없이 끝낸다.
    /// 막 올라온 요청(minAge초 안)은 요청 직전에 치던 입력일 수 있어 건너뛴다. 끝낸 요청 id를 돌려준다
    public func typedIn(_ bundle: String, minAge: Double = 1.0) -> [String] {
        guard !bundle.isEmpty else { return [] }
        var ended: [String] = []
        for entry in entries() where entry["target_bundle"]?.string == bundle {
            guard let id = entry["id"]?.string, Files.now - (entry["created"]?.double ?? 0) >= minAge else { continue }
            if (try? respond(id, "typed", source: "keyboard")) != nil { ended.append(id) }
        }
        return ended
    }

    private func finish(_ id: String) {
        lock.lock()
        let removed = waiting.removeValue(forKey: id) != nil
        order.removeAll { $0 == id }
        lock.unlock()
        if removed {
            presenter?.remove(id)
            onChange?()
        }
    }

    static func buttons(_ actions: [String]) -> String {
        let key = ["allow", "always", "accept_edits", "deny", "reply"].filter { actions.contains($0) }
        if key.contains("always") { return "always" }
        if key.contains("accept_edits") { return "edits" }
        if key.contains("allow") || key.contains("deny") { return "yesno" }
        return key.contains("reply") ? "reply" : "none"
    }

    func banner(_ entry: JSONObject, timeout: Double, detached: Bool) -> Banner {
        Banner(id: entry["id"]?.string ?? Files.newID(), title: entry["title"]?.string ?? "",
               subtitle: entry["subtitle"]?.string ?? "", body: entry["body"]?.string ?? "",
               buttons: Self.buttons(entry["actions"]?.array?.compactMap { $0.string } ?? []),
               timeout: timeout, activate: entry["target_bundle"]?.string.flatMap { $0.isEmpty ? nil : $0 },
               language: I18n.language(ctx), detached: detached)
    }

    // MARK: 직접 보낸 메시지

    /// 다른 프로그램이 `macagency-cli notify`로 보낸 메시지를 배너로 띄운다. 대기열에는 올리지 않는다.
    /// 로그에는 보낸 쪽과 결과만 남기고 내용은 남기지 않는다
    func message(_ message: JSONObject) -> JSONObject {
        func text(_ key: String) -> String { (message[key]?.string ?? "").pyStrip }
        func failure(_ reason: String, _ text: String) -> JSONObject {
            ["type": "error", "reason": .string(reason), "message": .string(text)]
        }
        let from = text("from"), title = Summary.clip(text("title"), 100), body = text("message"), activate = text("activate")
        guard !from.isEmpty, !title.isEmpty, !body.isEmpty else {
            return failure("invalid-message", "title, message, from이 모두 있어야 합니다.")
        }
        // "default"는 앱별 알림에서 기본값 자체를 가리키는 이름이다
        guard from != Apps.inherit, from.scalarCount <= 200 else { return failure("invalid-from", "쓸 수 없는 from입니다.") }
        func log(_ outcome: String, _ reason: String) {
            Logs.write(["kind": "message", "app": .string(from), "outcome": .string(outcome), "reason": .string(reason)], ctx)
        }
        let sender = Apps.sender(from, ctx)
        Apps.note(sender, ctx)
        if Apps.mode(from, "message", ctx) == "ignore" {
            log("skipped", "app-ignored")
            return ["type": "ok", "shown": .bool(false)]
        }
        let now = Files.now
        lock.lock()
        messageTimes = messageTimes.mapValues { $0.filter { now - $0 < 60 } }.filter { !$0.value.isEmpty }
        let allowed = (messageTimes[from]?.count ?? 0) < Self.messagesPerMinute
        if allowed { messageTimes[from, default: []].append(now) }
        lock.unlock()
        guard allowed else {
            log("skipped", "rate-limited")
            return failure("rate-limited", "메시지가 너무 잦습니다 (1분에 \(Self.messagesPerMinute)건까지).")
        }
        // 누르면 activate 앱을, 없으면 보낸 앱(from이 설치된 앱의 번들 id일 때)을 연다
        let target = activate.isEmpty ? from : activate
        let found = Apps.installed(target) != nil
        presenter?.show(Banner(id: Files.newID(), title: title, subtitle: sender.name,
                               body: body.scalarCount <= 500 ? body : body.scalarPrefix(499) + "…", buttons: "none",
                               timeout: Engine.detachedTimeout, activate: found ? target : nil,
                               language: I18n.language(ctx), detached: true), self)
        log("shown", "message")
        var reply: JSONObject = ["type": "ok", "shown": .bool(true)]
        if !activate.isEmpty && !found { reply["warning"] = .string("설치된 앱이 아니라 눌러도 열리지 않습니다: \(activate)") }
        return reply
    }

    // MARK: 연결 처리

    func serve(_ connection: HubConnection) {
        var mine: [String] = []
        loop: while true {
            switch connection.receive(timeout: 3600) {
            case .none: continue
            case .closed: break loop
            case .message(let message):
                guard message["schema"]?.int == HubWire.schema else {
                    connection.send(["type": "error", "reason": "schema", "message": "지원하지 않는 메시지 형식입니다."])
                    break loop
                }
                if !handle(message, connection, &mine) { break loop }
            }
        }
        // 훅이 끝났거나(정상·시간 초과·죽음) 연결이 끊겼다: 카드와 알림을 거둔다
        lock.lock()
        frontWatchers[ObjectIdentifier(connection)] = nil
        lock.unlock()
        for id in mine { finish(id) }
        connection.close()
    }

    /// false면 연결을 닫는다
    private func handle(_ message: JSONObject, _ connection: HubConnection, _ mine: inout [String]) -> Bool {
        switch message["type"]?.string ?? "" {
        case "request":
            guard let entry = message["entry"]?.object, let id = entry["id"]?.string, Pending.validID(id) else {
                connection.send(["type": "error", "reason": "invalid-request"])
                return false
            }
            // ok를 먼저 보낸다: 응답(response)이 ok보다 먼저 가지 않게
            connection.send(["type": "ok"])
            lock.lock()
            waiting[id] = Waiting(entry, connection)
            order.append(id)
            lock.unlock()
            mine.append(id)
            onChange?()
        case "watch-front":
            lock.lock()
            frontWatchers[ObjectIdentifier(connection)] = connection
            // 모르면 모른다고 바로 답한다: 훅이 첫 답을 기다리느라 늦어지지 않게
            if let known = front { pushFront(known, to: [connection]) } else { pushFront(nil, to: [connection], known: false) }
            lock.unlock()
        case "banner":
            guard let id = message["id"]?.string, mine.contains(id) else { return true }
            lock.lock()
            let item = waiting[id]
            let answered = item?.answered ?? true
            lock.unlock()
            if let item, !answered {
                presenter?.show(banner(item.entry, timeout: message["timeout"]?.double ?? 1800, detached: false), self)
            }
        case "end":
            if let id = message["id"]?.string, mine.contains(id) {
                mine.removeAll { $0 == id }
                finish(id)
            }
        case "notify":
            if let entry = message["entry"]?.object {
                presenter?.show(banner(entry, timeout: message["timeout"]?.double ?? 600, detached: true), self)
            }
            return false
        case "message":
            connection.send(self.message(message))
            return false
        case "usage":
            guard message["agent"]?.string == "claude", let session = message["session"]?.string, !session.isEmpty,
                  let limits = message["rate_limits"]?.object else { return false }
            lock.lock()
            let changed = usage.receive(session, limits, now: Files.now)
            lock.unlock()
            if changed { onChange?() }
            return false
        case "activity":
            guard message["agent"]?.string == "claude", let session = message["session"]?.string, !session.isEmpty else { return false }
            lock.lock()
            let changed = usage.activity(session, now: Files.now)
            lock.unlock()
            if changed { onChange?() }
            return false
        case "state":
            connection.send(["type": "state", "pending": .array(entries().map { .object($0) })])
            return false
        case "respond":
            do {
                try respond(message["id"]?.string ?? "", message["action"]?.string ?? "", text: message["text"]?.string ?? "")
                connection.send(["type": "ok"])
            } catch {
                connection.send(["type": "error", "message": .string("\(error)")])
            }
            return false
        default:
            connection.send(["type": "error", "reason": "unknown-type"])
            return false
        }
        return true
    }
}

/// Claude 사용량. 상태표시줄 명령이 세션마다 그 세션이 마지막으로 받은 값을 보내온다(응답이 없어도 다시 그릴 때마다).
/// 그래서 "가장 최근에 받은 값"이 아니라 "가장 최근에 응답을 받은 세션(Stop·PostToolUse 활동 신호)"의 값을 보여 준다.
/// 보여 주는 값이 바뀔 때만 usage/claude.json에 쓴다 (앱 재시작 직후·CLI menu-state가 읽는다)
struct ClaudeUsage {
    static let keepSeconds = 8.0 * 86_400
    /// 활동 신호 앞뒤로 이만큼 안에 받은 값만 그 세션의 최신 값으로 본다 (신호보다 상태표시줄이 조금 늦거나 이를 수 있다)
    static let activitySlack = 10.0
    /// 값이 그대로여도 받은 시각("N분 전 기준")은 이 간격으로만 다시 쓴다
    static let rewriteSeconds = 60.0

    let path: String
    var sessions: [String: (limits: JSONObject, received: Double)] = [:]
    /// 세션별 마지막 활동 신호 시각
    var activity: [String: Double] = [:]
    var shown: (session: String, limits: JSONObject, received: Double)?

    init(path: String) { self.path = path }

    mutating func receive(_ session: String, _ limits: JSONObject, now: Double) -> Bool {
        sessions[session] = (limits, now)
        return choose(now: now)
    }

    mutating func activity(_ session: String, now: Double) -> Bool {
        activity[session] = now
        return choose(now: now)
    }

    mutating func choose(now: Double) -> Bool {
        sessions = sessions.filter { now - $0.value.received < Self.keepSeconds }
        activity = activity.filter { now - $0.value < Self.keepSeconds }
        // 활동 신호 무렵 이후에 값을 보낸 세션 중 가장 최근에 응답을 받은 세션의 값.
        // 상태표시줄이 없는 세션(claude -p·Agent SDK로 띄운 하위 프로세스)은 신호만 보내고 값은 보내지 않는다.
        // 예전엔 마지막 신호의 세션만 봐서, 그런 세션이 신호를 보내면 다른 세션의 새 값을 계속 무시했다(2026-12-14)
        let fresh = activity.compactMap { session, at -> (session: String, at: Double)? in
            guard let value = sessions[session], value.received >= at - Self.activitySlack else { return nil }
            return (session, at)
        }
        var next = shown
        if let best = fresh.max(by: { $0.at < $1.at }), let value = sessions[best.session] {
            next = (best.session, value.limits, value.received)
        } else if !activity.keys.contains(where: { sessions[$0] != nil }),
                  let latest = sessions.max(by: { $0.value.received < $1.value.received }) {
            // 값을 보내는 세션의 활동 신호를 아직 못 받았으면(앱을 막 켬, 하위 프로세스만 신호를 보냄) 가장 최근에 받은 값.
            // 그런 세션의 신호는 있는데 신호 무렵의 값이 아직 없으면 지금 값을 그대로 둔다
            next = (latest.key, latest.value.limits, latest.value.received)
        }
        guard var next else { return false }
        next.limits = Self.keepingResetWindows(next.limits, previous: shown?.limits, now: now)
        let changed = shown == nil || shown!.session != next.session || JSON.object(shown!.limits) != JSON.object(next.limits)
        if changed || next.received - (shown?.received ?? 0) >= Self.rewriteSeconds {
            shown = next
            let record: JSON = ["captured_at": .double(next.received), "rate_limits": .object(next.limits),
                                "session": .string(next.session)]
            try? Files.atomicWrite(path, record.dumps() + "\n")
            return true
        }
        return false
    }

    /// Claude Code는 초기화 시각이 지난 창(five_hour 등)을 rate_limits에서 뺀다. 한도에 걸려 요청을 못 보내는 동안엔
    /// 새 값도 없다. 그대로 따르면 메뉴에서 그 창이 사라지므로, 지난 창은 새 값이 올 때까지 남겨 "초기화됨"으로 보인다
    static func keepingResetWindows(_ limits: JSONObject, previous: JSONObject?, now: Double) -> JSONObject {
        guard let previous else { return limits }
        var merged = limits
        for (key, window) in previous.pairs where merged[key] == nil {
            if let resets = window["resets_at"]?.double, resets <= now { merged[key] = window }
        }
        return merged
    }
}
