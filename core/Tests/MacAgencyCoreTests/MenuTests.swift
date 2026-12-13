import Foundation
import Testing
@testable import MacAgencyCore

@Suite struct MenuTests {
    func entry(_ id: String, session: String, kind: String = "permission", pid: Int = Int(getpid()), created: Double) -> JSON {
        ["schema": 1, "id": .string(id), "agent": "claude", "session": .string(session), "kind": .string(kind),
         "created": .double(created), "cwd": "/w/proj", "project": "proj", "title": "Claude · proj", "subtitle": "명령 실행",
         "body": "$ ls", "detail": "", "actions": kind == "stop" ? ["reply"] : ["allow", "deny"], "pid": .int(pid),
         "target_bundle": .string(Sandbox.terminal)]
    }

    @Test func pendingIsSortedByAgeAndLeavesWhenHookEnds() {
        let box = Sandbox()
        let b = box.submit(entry("b", session: "s1", created: 20))
        let a = box.submit(entry("a", session: "s1", kind: "stop", created: 10))
        #expect(a != nil && b != nil)
        #expect(Pending.load(box.ctx).map { $0["id"]?.string } == ["a", "b"])
        // 다른 프로세스(CLI menu-state)는 소켓으로 묻는다
        #expect(HubClient.ask(["type": "state"], box.ctx)?["pending"]?.array?.count == 2)
        b?.close()  // 훅이 끝남
        #expect(box.eventually { Pending.load(box.ctx).map { $0["id"]?.string } == ["a"] })
        #expect(box.submit(["id": "../x"]) == nil)
        a?.close()
    }

    @Test func respondValidatesActions() throws {
        let box = Sandbox()
        let link = try #require(box.submit(entry("a", session: "s1", kind: "stop", created: 1)))
        let hub = try #require(box.hub)
        #expect(throws: CommandError.self) { try hub.respond("a", "allow") }
        #expect(throws: CommandError.self) { try hub.respond("a", "reply", text: "  ") }
        try Pending.respond("a", "reply", text: "", box.ctx)  // 빈 답장은 취소
        if case .message = link.receive(timeout: 0.3) { Issue.record("빈 답장은 보내지 않는다") }
        try Pending.respond("a", "reply", text: "다음", box.ctx)
        guard case .message(let response) = link.receive(timeout: 2) else {
            Issue.record("응답이 오지 않았다")
            return
        }
        #expect(response["action"] == "reply" && response["text"] == "다음" && response["source"] == "menu")
        #expect(throws: CommandError.self) { try hub.respond("a", "dismiss") }  // 이미 응답함
        link.close()
    }

    @Test func pinsShowSessionState() throws {
        let box = Sandbox()
        let a = box.submit(entry("a", session: "waiting", kind: "stop", created: 2))
        let b = box.submit(entry("b", session: "waiting", created: 3))
        defer { a?.close(); b?.close() }
        try Pins.addFromRequest("a", box.ctx)
        Pins.add("claude", "idle", project: "idle", cwd: "/w/idle", targetBundle: nil, box.ctx)
        Sessions.setStatus("claude", "idle", "stop", process: nil, box.ctx)
        Pins.add("claude", "busy", project: "", cwd: "", targetBundle: nil, box.ctx)
        let pins = Pins.forAgent("claude", Pending.load(box.ctx), box.ctx)
        #expect(pins.map { $0["status"]?.string } == ["permission", "stop", "none"])  // 승인 대기가 먼저
        #expect(pins[0]["pending_id"]?.string == "b")
        Sessions.setStatus("claude", "idle", "ended", process: nil, box.ctx)  // 세션 종료 → 고정 해제
        #expect(Pins.load(box.ctx).count == 2)
    }

    @Test func expiredRequestsWaitUntilSessionMovesOn() {
        let box = Sandbox()
        var asked = request()
        asked.session = "s-exp"
        Sessions.record(asked, "permission", expired: "timeout", box.ctx)
        #expect(Sessions.expiredRequests("codex", box.ctx).map { $0["session"]?.string } == ["s-exp"])
        Sessions.setStatus("codex", "s-exp", "working", process: nil, box.ctx)  // 상태 훅이 기록을 새로 쓴다
        #expect(Sessions.expiredRequests("codex", box.ctx).isEmpty)
    }

    @Test func agentOrderFromSettings() throws {
        let box = Sandbox()
        #expect(UserSettings.agentOrder(UserSettings.load(box.ctx)) == UserSettings.defaultAgentOrder)
        try UserSettings.set("agents.order", "kiro, codex", box.ctx)
        let values = UserSettings.load(box.ctx)
        #expect(values["agents.order"] == "kiro,codex")
        #expect(UserSettings.agentOrder(values) == ["kiro", "codex", "claude", "copilot", "antigravity"])  // 빠진 건 뒤에
        #expect(throws: CommandError.self) { try UserSettings.set("agents.order", "codex,grok", box.ctx) }
        #expect(throws: CommandError.self) { try UserSettings.set("agents.order", "codex,codex", box.ctx) }
        // 메뉴도 같은 순서
        let a = box.submit(entry("a", session: "s1", created: 1))
        var other = entry("b", session: "s2", created: 2).object!
        other["agent"] = "kiro"
        let b = box.submit(.object(other))
        defer { a?.close(); b?.close() }
        let ids = (MenuState.build(box.ctx).object?["agents"]?.array ?? []).compactMap { $0.object?["id"]?.string }
        #expect(ids.firstIndex(of: "kiro")! < ids.firstIndex(of: "claude")!)
    }

    @Test func menuHotkeySetting() throws {
        let box = Sandbox()
        #expect(UserSettings.load(box.ctx)["app.hotkey"] == "")
        #expect(try UserSettings.set("app.hotkey", "ctrl+opt:46:M", box.ctx)["app.hotkey"] == "ctrl+opt:46:M")
        #expect(try UserSettings.set("app.hotkey", "", box.ctx)["app.hotkey"] == "")
        for bad in ["shift:46:M", "ctrl:46", "ctrl+ctrl:46:M", "hyper:46:M", "ctrl:999:M"] {
            #expect(throws: CommandError.self) { try UserSettings.set("app.hotkey", bad, box.ctx) }
        }
    }

    @Test func settingsValidateAndReset() throws {
        let box = Sandbox()
        #expect(try UserSettings.set("app.width", "460", box.ctx)["app.width"] == 460)
        #expect(throws: CommandError.self) { try UserSettings.set("app.width", "500", box.ctx) }
        #expect(throws: CommandError.self) { try UserSettings.set("nope", "1", box.ctx) }
        #expect(throws: CommandError.self) { try UserSettings.set("launch.terminal", "  ", box.ctx) }
        #expect(try UserSettings.set("focus.return_delay_seconds", "2.345", box.ctx)["focus.return_delay_seconds"] == 2.35)
        #expect(box.read("home/settings.json")?["values"]?.object?.keys.sorted() == ["app.width", "focus.return_delay_seconds"])
        try UserSettings.reset(box.ctx)
        #expect(UserSettings.load(box.ctx)["app.width"] == 380)
    }

    @Test func usageFromLocalFiles() {
        let box = Sandbox(["CODEX_HOME": "", "COPILOT_HOME": ""])
        box.write("home/usage/claude.json", ["captured_at": 100, "rate_limits": [
            "five_hour": ["used_percentage": 12.5, "resets_at": 1_796_110_000],
            "seven_day": ["used_percentage": 40, "resets_at": "2026-12-05T00:00:00Z"]]])
        let claude = Usage.forAgent("claude", box.ctx)
        #expect(claude.map { $0["label"]?.string } == ["세션", "주간"])
        #expect(claude[1]["resets_at"]?.double == 1_796_428_800)
        box.write("user/.codex/sessions/2026/12/01/rollout-1.jsonl", ["timestamp": "2026-12-01T09:00:00.123Z",
            "payload": ["rate_limits": ["primary": ["used_percent": 7, "window_minutes": 300], "secondary": ["used_percent": 33, "window_minutes": 600]]]])
        #expect(Usage.forAgent("codex", box.ctx).map { $0["label"]?.string } == ["세션", "10시간"])
        _ = try? UserSettings.set("usage.copilot_github", "false", box.ctx)
        box.write("user/.copilot/session-state/one/events.jsonl", ["data": ["accountingSnapshot": ["totalPremiumRequests": 5.5]]])
        #expect(Usage.forAgent("copilot", box.ctx).first?["value"]?.string == "이번 달 5.5회")
    }

    @Test func menuStateCarriesWarningsAndAgents() {
        let box = Sandbox()
        let a = box.submit(entry("a", session: "s1", created: 1))
        defer { a?.close() }
        box.write("home/installed.json", ["schema": 1, "macagency": "1.0.0", "agents": ["claude": ["hook": "claude/v9_9"]]])
        let state = MenuState.build(box.ctx)
        #expect(state["schema"] == 1 && state["pending_count"] == 1)
        let warnings = state["warnings"]?.array?.compactMap { $0.string } ?? []
        #expect(warnings.contains { $0.contains("claude/v9_9") })
        #expect(warnings.contains { $0.contains("MacAgency 1.0.0") })
        #expect(state["agents"]?.array?.first?["pending"]?.array?.first?["title"] == "명령 실행")
    }

    /// 설정에서 끈 에이전트는 메뉴에서 숨긴다
    @Test func disabledAgentIsHidden() throws {
        let box = Sandbox()
        box.write("home/installed.json", ["schema": 1, "agents": ["claude": ["hook": "claude/v2_1"], "codex": ["hook": "codex/v0_172"]]])
        func ids() -> [String] { MenuState.build(box.ctx)["agents"]?.array?.compactMap { $0["id"]?.string } ?? [] }
        #expect(ids().contains("claude"))
        _ = try UserSettings.set("agents.claude.enabled", "false", box.ctx)
        #expect(!ids().contains("claude"))
        #expect(ids().contains("codex"))
    }

    @Test func launchWritesScriptAndRunsTerminalCommand() throws {
        let box = Sandbox()
        let folder = box.base + "/work dir"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        _ = try UserSettings.set("launch.terminal", "printf '%s|' {agent} {command} {folder} > " + shellQuote(box.base + "/launched.txt"), box.ctx)
        let record = try Launch.launch("codex", folder, box.ctx)
        let deadline = Date().addingTimeInterval(5)
        while !Files.exists(box.base + "/launched.txt") && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        Thread.sleep(forTimeInterval: 0.1)
        let greeting = I18n.t("launch_greeting", box.ctx)
        #expect((try? String(contentsOfFile: box.base + "/launched.txt", encoding: .utf8)) == "codex|codex \(shellQuote(greeting))|\(folder)|")
        #expect(Launch.starting("codex", box.ctx).map { $0["id"] } == [record["id"] ?? .null])
        #expect(throws: CommandError.self) { try Launch.launch("antigravity", folder, box.ctx) }
        // 세션 시작 훅이 연결한다
        var linked = box.ctx
        linked.environment["MACAGENCY_LAUNCH"] = record["id"]?.string
        #expect(Launch.link("codex", "new-session", targetBundle: nil, linked))
        #expect(Pins.load(box.ctx).first?["session"] == "new-session")
        #expect(Sessions.current("codex", "new-session", box.ctx) == "working")  // 첫 지시에 답하는 중
        // 그 답의 완료만 한 번, 터미널을 보고 있어도 메뉴에 올린다
        #expect(Launch.takeGreeting("codex", "new-session", box.ctx))
        #expect(!Launch.takeGreeting("codex", "new-session", box.ctx))
        #expect(!Launch.takeGreeting("codex", "other-session", box.ctx))
    }
}

@Suite struct McpAndStatuslineTests {
    func rpc(_ agent: String, _ messages: [JSON], _ ctx: Context) -> [JSON] {
        var lines = messages.map { $0.dumps() }
        var output: [JSON] = []
        Mcp.serve(agent, ctx, readLine: { lines.isEmpty ? nil : lines.removeFirst() }, write: { text in
            if let reply = try? JSON.parse(text) { output.append(reply) }
        })
        return output
    }

    @Test func handshakeAndTools() {
        let box = Sandbox()
        let replies = rpc("claude", [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-03-26"]],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list"],
            ["jsonrpc": "2.0", "id": 3, "method": "nope"],
            ["jsonrpc": "2.0", "id": 4, "method": "initialize", "params": ["protocolVersion": "1999"]],
        ], box.ctx)
        #expect(replies.map { $0["id"] } == [1, 2, 3, 4])  // 알림에는 답하지 않는다
        #expect(replies[0]["result"]?["protocolVersion"] == "2025-03-26")
        #expect(replies[1]["result"]?["tools"]?.array?.map { $0["name"] } == ["pin_session", "unpin_session", "update_progress"])
        #expect(replies[2]["error"]?["code"] == -32601)
        #expect(replies[3]["result"]?["protocolVersion"] == .string(Mcp.supportedVersions[0]))
    }

    @Test func pinFindsSessionByAgentProcess() {
        let box = Sandbox(["MACAGENCY_AGENT_PID": "4242"])
        Sessions.setStatus("claude", "old", "working", process: 4242, box.ctx)
        Sessions.setStatus("claude", "other", "working", process: 999, box.ctx)
        Thread.sleep(forTimeInterval: 0.01)
        Sessions.setStatus("claude", "new", "stop", process: 4242, box.ctx)  // /clear 뒤 같은 프로세스의 새 세션
        let pinned = Mcp.handle("claude", ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "pin_session"]],
                                cwd: "/code/blog", box.ctx)
        #expect(pinned?["result"]?["isError"] == nil)
        #expect(Pins.load(box.ctx).map { [$0["session"], $0["project"], $0["target_bundle"]] } == [["new", "blog", .string(Sandbox.terminal)]])
        let unpinned = Mcp.handle("claude", ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "unpin_session"]],
                                  cwd: "/code/blog", box.ctx)
        #expect(unpinned?["result"]?["content"]?.array?.first?["text"]?.string?.hasPrefix("Unpinned") == true)
        let unknown = Mcp.handle("codex", ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "pin_session"]],
                                 cwd: "/", box.ctx)
        #expect(unknown?["result"]?["isError"] == true)
    }

    @Test func updateProgressPinsAndKeepsProgress() {
        let box = Sandbox(["MACAGENCY_AGENT_PID": "4242"])
        Sessions.setStatus("claude", "s1", "working", process: 4242, box.ctx)
        func call(_ arguments: JSON) -> JSON? {
            Mcp.handle("claude", ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                  "params": ["name": "update_progress", "arguments": arguments]], cwd: "/code/blog", box.ctx)
        }
        func progress() -> JSON? { Pins.forAgent("claude", [], box.ctx).first?["progress"] }

        #expect(call(["step": 1])?["result"]?["isError"] == true)  // task 필수
        #expect(Pins.load(box.ctx).isEmpty)
        #expect(call(["task": "테스트 작성", "step": 2, "total_steps": 5])?["result"]?["isError"] == nil)
        #expect(Pins.load(box.ctx).map { $0["session"] } == ["s1"])  // 고정한다
        #expect(progress()?["task"] == "테스트 작성" && progress()?["step"] == 2 && progress()?["total_steps"] == 5)
        #expect(progress()?["state"] == "running")

        // 다른 기록이 덮어써도 남고, 완료 표시 없이 작업이 끝나면 멈춤
        Sessions.setStatus("claude", "s1", "working", process: nil, box.ctx)
        #expect(progress()?["state"] == "running")
        Sessions.record(request("stop", agent: "claude"), "stop", expired: nil, box.ctx)  // request()의 세션은 s1
        #expect(progress()?["state"] == "stopped")

        // 마지막 단계면 완료, 완료는 새 지시를 받아도 그대로 남는다
        _ = call(["task": "끝", "step": 5, "total_steps": 5])
        #expect(progress()?["state"] == "done")
        Sessions.setStatus("claude", "s1", "working", process: nil, prompted: true, box.ctx)
        #expect(progress()?["state"] == "done")
        _ = call(["task": "다음 작업"])
        Sessions.setStatus("claude", "s1", "working", process: nil, prompted: true, box.ctx)
        #expect(progress()?["state"] == "stopped")

        // 완료한 진행 상황은 그 세션의 터미널로 돌아오면 지운다 (다른 앱이면 그대로)
        _ = call(["task": "끝", "done": true])
        #expect(!Pins.clearDoneProgress(frontmost: "com.other.app", box.ctx))
        #expect(progress()?["state"] == "done")
        #expect(Pins.clearDoneProgress(frontmost: Sandbox.terminal, box.ctx))
        #expect(progress() == .null)
        _ = call(["task": "진행 중"])
        #expect(!Pins.clearDoneProgress(frontmost: Sandbox.terminal, box.ctx))  // 완료가 아니면 지우지 않는다

        // 고정을 풀면 진행 상황도 지운다
        Pins.remove("claude", "s1", box.ctx)
        #expect(Sessions.read("claude", "s1", box.ctx)["progress"] == nil)
    }

    @Test func statuslineSendsLimitsToApp() {
        let box = Sandbox()
        let input = #"{"session_id": "a", "model": {"display_name": "Opus"}, "rate_limits": {"five_hour": {"used_percentage": 12.5}, "seven_day": {"used_percentage": 40.6}}}"#
        #expect(Statusline.run(Data(input.utf8), box.ctx) == "Opus · 5h 12% · 7d 41%")
        #expect(box.eventually { box.read("home/usage/claude.json")?["rate_limits"]?["five_hour"]?["used_percentage"] == 12.5 })
        #expect(Statusline.run(Data("not json".utf8), box.ctx) == nil)
        // 앱이 꺼져 있으면 버린다 (상태표시줄 글자는 그대로)
        let off = Sandbox(app: false)
        #expect(Statusline.run(Data(input.utf8), off.ctx) == "Opus · 5h 12% · 7d 41%")
        #expect(off.read("home/usage/claude.json") == nil)
    }

    /// 메뉴는 마지막으로 응답을 받은 세션(Stop·PostToolUse 활동 신호)의 값을 보여 준다.
    /// 쉬던 세션이 상태표시줄을 다시 그리며 예전 값을 보내도 무시한다
    @Test func usageFollowsLastActiveSession() {
        let box = Sandbox()
        func send(_ used: Int, _ session: String) {
            let input = #"{"session_id": "\#(session)", "rate_limits": {"seven_day": {"used_percentage": \#(used), "resets_at": 4000000000}}}"#
            _ = Statusline.run(Data(input.utf8), box.ctx)
        }
        func shown() -> JSON? { box.read("home/usage/claude.json")?["rate_limits"]?["seven_day"]?["used_percentage"] }
        func toolDone(_ session: String) {
            let payload: JSON = ["session_id": .string(session), "cwd": "/w", "tool_name": "Bash", "tool_input": ["command": "ls"]]
            _ = HookRunner.run(hook: "claude/v2_1", event: "PostToolUse", input: Data(payload.dumps().utf8), box.ctx)
        }
        send(50, "idle")
        #expect(box.eventually { shown() == 50 })  // 활동 신호가 아직 없으면 가장 최근 값
        send(8, "active")
        toolDone("active")
        #expect(box.eventually { shown() == 8 })
        send(54, "idle")  // 쉬던 세션이 예전 값을 다시 보냄
        Thread.sleep(forTimeInterval: 0.3)
        #expect(shown() == 8)
        send(9, "active")
        #expect(box.eventually { shown() == 9 })
        toolDone("idle")  // 쉬던 세션도 응답을 받으면 그 세션의 새 값
        send(60, "idle")
        #expect(box.eventually { shown() == 60 })
        // 상태표시줄이 없는 세션(claude -p 하위 프로세스)의 신호는 값을 멈추지 않는다
        toolDone("subprocess")
        toolDone("active")
        send(61, "active")
        #expect(box.eventually { shown() == 61 })
        toolDone("subprocess")
        send(62, "active")
        #expect(box.eventually { shown() == 62 })
    }

    /// 초기화 시각이 지나 Claude Code가 뺀 창은 새 값이 올 때까지 남긴다 ("초기화됨"으로 보인다)
    @Test func droppedResetWindowIsKept() {
        let box = Sandbox()
        func send(_ limits: String) {
            _ = Statusline.run(Data(#"{"session_id": "s1", "rate_limits": {\#(limits)}}"#.utf8), box.ctx)
        }
        func window(_ key: String) -> JSON? { box.read("home/usage/claude.json")?["rate_limits"]?[key] }
        send(#""five_hour": {"used_percentage": 100, "resets_at": 100}, "seven_day": {"used_percentage": 40, "resets_at": 4000000000}"#)
        #expect(box.eventually { window("five_hour")?["used_percentage"] == 100 })
        send(#""seven_day": {"used_percentage": 41, "resets_at": 4000000000}"#)
        #expect(box.eventually { window("seven_day")?["used_percentage"] == 41 })
        #expect(window("five_hour")?["resets_at"] == 100)
        #expect(Usage.claude(box.ctx).first?["note"] == "초기화됨")
        send(#""five_hour": {"used_percentage": 3, "resets_at": 4000000000}, "seven_day": {"used_percentage": 41, "resets_at": 4000000000}"#)
        #expect(box.eventually { window("five_hour")?["used_percentage"] == 3 })
    }

    /// 초기화 시각이 지난 값은 0과 "초기화됨"으로 보여 준다
    @Test func passedResetShowsZero() {
        let box = Sandbox()
        box.write("home/usage/claude.json", ["captured_at": 1, "rate_limits": ["five_hour": ["used_percentage": 80, "resets_at": 100]]])
        let rows = Usage.claude(box.ctx)
        #expect(rows.first?["percent"] == 0.0)
        #expect(rows.first?["note"] == "초기화됨")
    }
}

/// 여러 곳(훅·MCP·앱)이 동시에 고쳐 써도 고정이 사라지지 않는다 (상태 폴더 잠금)
@Test func concurrentPinsAreAllKept() {
    let box = Sandbox()
    let count = 24
    let group = DispatchGroup()
    for index in 0..<count {
        group.enter()
        let ctx = box.ctx
        Thread.detachNewThread {
            Pins.add("claude", "s\(index)", project: "p", cwd: "/tmp", targetBundle: nil, ctx)
            Sessions.setProgress("claude", "s\(index)", task: "t", step: 1, total: 2, done: false, ctx)
            group.leave()
        }
    }
    #expect(group.wait(timeout: .now() + 10) == .success)
    #expect(Pins.load(box.ctx).count == count)
    #expect((0..<count).allSatisfy { Sessions.read("claude", "s\($0)", box.ctx)["progress"] != nil })
}

/// 로그를 동시에 써도 줄이 섞이거나 빠지지 않는다 (O_APPEND)
@Test func concurrentLogLinesAreAllKept() {
    let box = Sandbox()
    let count = 40
    let group = DispatchGroup()
    for index in 0..<count {
        group.enter()
        let ctx = box.ctx
        Thread.detachNewThread {
            Logs.write(["outcome": .string("n\(index)"), "pad": .string(String(repeating: "x", count: 2000))], ctx)
            group.leave()
        }
    }
    #expect(group.wait(timeout: .now() + 10) == .success)
    #expect(Set(box.log.compactMap { $0["outcome"]?.string }).count == count)
}
