import Foundation

/// 에이전트와 무관한 처리: 대기열 등록, 포커스 감지, 알림, 응답 대기, 로그.
public enum Engine {
    static let pollSeconds = 0.3
    static let detachedTimeout = 600.0  // 기다리지 않는 알림이 화면에 남는 시간

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// 메뉴 막대 앱과의 연결. 앱이 앱 전환을 볼 때마다 맨 앞 앱을 알려 준다(watch-front → front).
    /// 그래서 기다리는 동안 맨 앞 앱을 확인하려고 lsappinfo를 띄우지 않는다
    final class Link {
        let connection: HubConnection
        let ctx: Context
        private var front: String?
        private var frontKnown = false

        init(_ connection: HubConnection, _ ctx: Context) {
            self.connection = connection
            self.ctx = ctx
            // 앱은 받자마자 지금 맨 앞 앱으로 답한다. 그 답을 먼저 받아 두어야 첫 포커스 확인에서 lsappinfo를 띄우지 않는다
            if connection.send(["type": "watch-front"]), case .message(let message) = connection.receive(timeout: 0.5) {
                absorb(message)
            }
        }

        private func absorb(_ message: JSONObject) {
            guard message["type"]?.string == "front" else { return }
            front = message["bundle"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            frontKnown = message["known"]?.bool ?? true
        }

        func close() { connection.close() }

        @discardableResult
        func send(_ message: JSONObject) -> Bool { connection.send(message) }

        /// 맨 앞 앱. 앱이 아직 알려 주지 않았으면(연결 직후 아주 잠깐) lsappinfo로 묻는다
        var frontmost: String? {
            if let override = ctx.frontmostOverride { return override.isEmpty ? nil : override }  // 테스트용
            return frontKnown ? front : Processes.frontmostBundle(ctx)
        }

        /// front가 아닌 메시지나 연결 끊김을 최대 timeout초 기다린다. front는 반영만 하고 넘긴다
        func receive(timeout: Double) -> HubConnection.Received {
            let deadline = Engine.now + timeout
            while true {
                let received = connection.receive(timeout: max(0, deadline - Engine.now))
                guard case .message(let message) = received, message["type"]?.string == "front" else { return received }
                absorb(message)
                if Engine.now >= deadline { return .none }
            }
        }

        /// 요청을 올리기 전(포커스 확인 구간)에 기다린다. 이때 오는 메시지는 front뿐이다
        func pause(_ seconds: Double) {
            if case .closed = receive(timeout: seconds) { Thread.sleep(forTimeInterval: seconds) }
        }
    }

    /// 기다리는 동안 맨 앞 앱이 바뀐 기록 (로그의 front: [[경과 초, 번들 id]]).
    /// "터미널로 돌아왔는데 안 거둬졌다" 같은 간헐적인 문제를 로그로 가리기 위해 남긴다. 번들 id만, 최근 30개
    final class FocusTrace {
        static let limit = 30
        let started = Engine.now
        var last: String?
        var changes: [JSON] = []
        var dropped = 0

        func note(_ front: String?) {
            let value = front ?? ""
            if last == value { return }
            last = value
            if changes.count >= Self.limit { changes.removeFirst(); dropped += 1 }
            changes.append([.double(((Engine.now - started) * 10).rounded() / 10), .string(value)])
        }

        var waited: Double { ((Engine.now - started) * 10).rounded() / 10 }
    }

    /// 사용자가 대상 앱(터미널)으로 '돌아왔는지'. 맨 앞에 focus_delay초 동안 계속 있어야 돌아온 것으로 본다
    struct Return {
        let request: Request
        let link: Link
        var since: Double?
        var trace: FocusTrace?

        mutating func check() -> Bool {
            guard let target = request.targetBundle, !target.isEmpty else { since = nil; return false }
            let front = link.frontmost
            trace?.note(front)
            guard front == target else { since = nil; return false }
            let current = Engine.now
            if since == nil { since = current }
            return current - (since ?? current) >= request.focusDelay
        }

        /// 지금 맨 앞이면 머무는지 끝까지 지켜본다 (최대 focus_delay초). 맨 앞이 아니면 바로 false
        mutating func settle() -> Bool {
            while true {
                if check() { return true }
                if since == nil { return false }
                link.pause(Engine.pollSeconds)
            }
        }
    }

    /// 훅이 끝났지만 세션은 아직 기다리는 요청: 시간 초과, 또는 터미널로 넘김(handoff)
    static func expiredReason(_ request: Request, _ result: HookResult) -> String? {
        if result.outcome == "timeout" { return "timeout" }
        if request.handoff && ["target-focused", "returned-to-app", "typed-in-app"].contains(result.reason) { return "handoff" }
        return nil
    }

    static func log(_ request: Request, _ result: HookResult, _ ctx: Context, trace: FocusTrace? = nil,
                    banner: Bool? = nil) -> HookResult {
        Sessions.record(request, Sessions.statusAfter(request, result), expired: expiredReason(request, result), ctx)
        var record: JSONObject = [
            "agent": .string(request.agent),
            "session": .string(request.session.scalarPrefix(8)),
            "kind": .string(request.kind),
            "project": .string(request.cwd.isEmpty ? "" : Summary.pathName(request.cwd)),
            "actions": .array(request.actions.map { .string($0) }),
            "outcome": .string(result.outcome),
            "source": .string(result.source),
            "reason": .string(result.reason),
        ]
        if let origin = request.origin { record["app"] = .string(origin.id) }
        record.merge(request.log)
        if let trace {
            record["target"] = request.targetBundle.map { .string($0) } ?? .null
            record["waited"] = .double(trace.waited)
            record["front"] = .array(trace.changes)
            if trace.dropped > 0 { record["front_dropped"] = .int(trace.dropped) }
        }
        if let banner { record["banner"] = .bool(banner) }
        Logs.write(record, ctx)
        return result
    }

    /// 허브(메뉴 막대 앱)의 응답·연결 끊김·감시를 본다. 최대 wait초 기다린다
    static func check(_ link: Link, _ watcher: inout Watcher?, wait: Double) -> HookResult? {
        switch link.receive(timeout: wait) {
        case .closed:
            // 메뉴 막대 앱이 꺼졌다: 결정 없이 끝내 에이전트 자체 프롬프트로 넘긴다
            return HookResult("cancelled", source: "app", reason: "app-gone")
        case .message(let message) where message["type"]?.string == "response":
            let action = message["action"]?.string ?? ""
            let source = message["source"]?.string ?? "menu"
            if action == "dismiss" { return HookResult("dismissed", source: source) }  // 메뉴의 ✕, 알림 닫기
            // 대상 앱에서 키 입력: 사용자가 에이전트 자체 프롬프트에서 답하는 중
            if action == "typed" { return HookResult("cancelled", source: "keyboard", reason: "typed-in-app") }
            if action == "reply" {
                let text = (message["text"]?.string ?? "").pyStrip
                return text.isEmpty ? HookResult("dismissed", source: source) : HookResult("reply", text: text, source: source)
            }
            if ["allow", "always", "accept_edits", "deny", "click"].contains(action) { return HookResult(action, source: source) }
        default:
            break
        }
        if var active = watcher {
            let reason = active.poll()
            watcher = active
            if let reason { return HookResult("cancelled", source: "watch", reason: reason) }
        }
        return nil
    }

    public static func ask(_ original: Request, _ ctx: Context) -> HookResult {
        var request = original
        // + 버튼으로 연 세션의 첫 완료(고정 첫 지시에 대한 답): 터미널을 보고 있어도 메뉴에 올려 첫 지시를 받는다
        let greeting = request.kind == "stop" && request.focus == "skip" && Launch.takeGreeting(request.agent, request.session, ctx)
        if let disabled = UserSettings.apply(&request, UserSettings.load(ctx), greeting: greeting) {
            return log(request, HookResult("skipped", source: "settings", reason: disabled), ctx)
        }
        if request.origin == nil { request.origin = AppOrigin.current(ctx) }
        if let ignored = Apps.apply(&request, greeting: greeting, ctx) {
            return log(request, HookResult("skipped", source: "settings", reason: ignored), ctx)
        }
        if request.targetBundle == nil {
            request.targetBundle = Sessions.observedTarget(request.agent, request.session, ctx)
                ?? (request.origin?.inheritsTerminal == false ? nil : Processes.guessTargetBundle(ctx))
        }
        if greeting { request.focus = "defer" }
        // 메뉴 막대 앱이 꺼져 있으면 관여하지 않는다 (알림·대기열 모두 앱이 맡는다)
        guard let connection = HubClient.connect(ctx) else {
            return log(request, HookResult("skipped", source: "engine", reason: "app-off"), ctx)
        }
        let link = Link(connection, ctx)
        defer { link.close() }
        let trace = FocusTrace()
        var settle = Return(request: request, link: link, trace: trace)
        if request.focus == "skip" && settle.settle() {
            return log(request, HookResult("skipped", source: "focus", reason: "target-focused"), ctx, trace: trace)
        }
        let id = Files.newID()
        let entry = Pending.entry(request, id: id)
        if !request.wait {
            if !request.banner { return log(request, HookResult("skipped", source: "settings", reason: "banner-off"), ctx) }
            link.send(["type": "notify", "entry": .object(entry), "timeout": .double(detachedTimeout)])
            return log(request, HookResult("skipped", source: "engine", reason: "notify-only"), ctx)
        }

        var watcher = Watchers.create(request.watch, ctx)
        let started = now
        let deadline = started + request.timeout
        guard link.send(["type": "request", "entry": .object(entry)]), case .message(let ack) = link.receive(timeout: 3),
              ack["type"]?.string == "ok" else {
            return log(request, HookResult("skipped", source: "engine", reason: "app-unavailable"), ctx)
        }
        // 알림 없이 대기열에만 올려둔 채 기다리는 구간: 유예 시간, 그리고 대상 앱을 보고 있는 동안(defer)
        while true {
            let current = now
            if current >= deadline {
                return log(request, HookResult("timeout", source: "engine", reason: "timeout-before-notification"), ctx,
                           trace: trace, banner: false)
            }
            if current - started >= request.grace && !(request.focus == "defer" && focusedNoting(request, trace, link)) { break }
            if let result = check(link, &watcher, wait: pollSeconds) { return log(request, result, ctx, trace: trace, banner: false) }
        }
        if request.banner { link.send(["type": "banner", "id": .string(id), "timeout": .double(deadline - now)]) }
        let result = wait(link, request, &watcher, deadline, trace)
        link.send(["type": "end", "id": .string(id)])
        return log(request, result, ctx, trace: trace, banner: request.banner)
    }

    /// defer 대기 구간: 맨 앞인지 보면서 기록도 남긴다
    static func focusedNoting(_ request: Request, _ trace: FocusTrace, _ link: Link) -> Bool {
        guard let target = request.targetBundle, !target.isEmpty else { return false }
        let front = link.frontmost
        trace.note(front)
        return front == target
    }

    static func wait(_ link: Link, _ request: Request, _ watcher: inout Watcher?, _ deadline: Double,
                     _ trace: FocusTrace) -> HookResult {
        var returned = Return(request: request, link: link, trace: trace)
        var nextSample = 0.0
        while true {
            if now >= deadline { return HookResult("timeout", source: "engine", reason: "timeout") }
            if let result = check(link, &watcher, wait: pollSeconds) { return result }
            if request.cancelOnFocus {
                if returned.check() { return HookResult("cancelled", source: "focus", reason: "returned-to-app") }
            } else if now >= nextSample {
                // 포커스로 끝내지 않는 요청도 로그용으로 1초마다 맨 앞 앱을 기록한다
                nextSample = now + 1
                trace.note(link.frontmost)
            }
        }
    }
}
